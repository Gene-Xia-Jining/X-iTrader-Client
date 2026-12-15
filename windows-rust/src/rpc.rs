//! 本地 RPC 客户端：127.0.0.1 TCP + NDJSON，协议见 src/backend/PROTOCOL.md。
//!
//! 响应与事件共用一条连接：按「有 event 键 → 事件；有 id 键 → 响应」分派。

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use serde_json::{Map, Value};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

use crate::models::BackendInfo;

#[derive(Debug, Clone)]
pub struct RpcError {
    pub message: String,
    pub server_type: String,
    pub issues: Vec<String>,
}

impl RpcError {
    pub fn new(message: impl Into<String>) -> Self {
        Self { message: message.into(), server_type: "Error".into(), issues: vec![] }
    }
    /// 对应 C# RpcException.DisplayMessage。
    pub fn display(&self) -> String {
        match self.server_type.as_str() {
            "RuntimeError" | "ValueError" => self.message.clone(),
            _ => format!("{}: {}", self.server_type, self.message),
        }
    }
}

impl std::fmt::Display for RpcError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.display())
    }
}

type EventHandler = Box<dyn Fn(&str, &Map<String, Value>) + Send + Sync>;
type DisconnectHandler = Box<dyn Fn() + Send + Sync>;

/// RPC 客户端的共享句柄，可跨线程克隆调用。
#[derive(Clone)]
pub struct RpcClient {
    inner: Arc<ClientInner>,
}

struct ClientInner {
    port: u16,
    token: String,
    writer: Mutex<Option<tokio::sync::mpsc::UnboundedSender<Vec<u8>>>>,
    pending: Mutex<HashMap<u64, oneshot::Sender<Result<Map<String, Value>, RpcError>>>>,
    next_id: AtomicU64,
    event_handlers: Mutex<Vec<EventHandler>>,
    disconnect_handlers: Mutex<Vec<DisconnectHandler>>,
    closed: Mutex<bool>,
}

impl RpcClient {
    pub fn new(info: &BackendInfo) -> Self {
        Self {
            inner: Arc::new(ClientInner {
                port: info.port,
                token: info.token.clone(),
                writer: Mutex::new(None),
                pending: Mutex::new(HashMap::new()),
                next_id: AtomicU64::new(1),
                event_handlers: Mutex::new(Vec::new()),
                disconnect_handlers: Mutex::new(Vec::new()),
                closed: Mutex::new(false),
            }),
        }
    }

    pub fn on_event(&self, handler: impl Fn(&str, &Map<String, Value>) + Send + Sync + 'static) {
        self.inner.event_handlers.lock().unwrap().push(Box::new(handler));
    }

    pub fn on_disconnect(&self, handler: impl Fn() + Send + Sync + 'static) {
        self.inner.disconnect_handlers.lock().unwrap().push(Box::new(handler));
    }

    /// 连接并完成握手；失败返回错误。成功后常驻读取循环在后台运行。
    pub async fn connect(&self) -> Result<(), RpcError> {
        let stream = TcpStream::connect(("127.0.0.1", self.inner.port)).await
            .map_err(|e| RpcError::new(format!("连接后端失败: {e}")))?;
        let (reader, mut writer) = stream.into_split();

        // 握手：首行 v/token，等服务端回 ok
        let handshake = serde_json::json!({"v": 1, "token": self.inner.token});
        let mut line = serde_json::to_string(&handshake).unwrap();
        line.push('\n');
        writer.write_all(line.as_bytes()).await
            .map_err(|e| RpcError::new(format!("握手发送失败: {e}")))?;

        let mut reader = BufReader::new(reader);
        let mut response = String::new();
        let n = reader.read_line(&mut response).await
            .map_err(|e| RpcError::new(format!("握手读取失败: {e}")))?;
        if n == 0 {
            return Err(RpcError::new("后端握手无响应，连接已关闭"));
        }
        let obj: Value = serde_json::from_str(response.trim())
            .map_err(|e| RpcError::new(format!("握手响应无效: {e}")))?;
        if obj.get("ok").and_then(Value::as_bool) != Some(true) {
            let err = obj.get("error").and_then(Value::as_str).unwrap_or("未知错误");
            return Err(RpcError::new(format!("后端握手失败: {err}")));
        }

        // 写线程：从 mpsc 收字节写 socket
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<Vec<u8>>();
        *self.inner.writer.lock().unwrap() = Some(tx);
        tokio::spawn(async move {
            while let Some(bytes) = rx.recv().await {
                if writer.write_all(&bytes).await.is_err() || writer.flush().await.is_err() {
                    break;
                }
            }
        });

        // 读循环
        let inner = self.inner.clone();
        tokio::spawn(async move {
            let mut buf = String::new();
            loop {
                buf.clear();
                match reader.read_line(&mut buf).await {
                    Ok(0) | Err(_) => break,
                    Ok(_) => inner.handle_line(buf.trim_end()),
                }
            }
            inner.close();
            for h in inner.disconnect_handlers.lock().unwrap().iter() {
                h();
            }
        });

        Ok(())
    }

    /// 发起请求并等待响应。
    pub async fn call(
        &self,
        method: &str,
        params: Option<Map<String, Value>>,
    ) -> Result<Map<String, Value>, RpcError> {
        if *self.inner.closed.lock().unwrap() {
            return Err(RpcError::new("与后端的连接已断开"));
        }
        let id = self.inner.next_id.fetch_add(1, Ordering::Relaxed);
        let (tx, rx) = oneshot::channel();
        self.inner.pending.lock().unwrap().insert(id, tx);

        let payload = serde_json::json!({
            "id": id,
            "method": method,
            "params": params.map(Value::Object).unwrap_or_else(|| Value::Object(Map::new())),
        });
        let mut bytes = serde_json::to_vec(&payload).unwrap();
        bytes.push(b'\n');

        let send_result = {
            let guard = self.inner.writer.lock().unwrap();
            guard.as_ref().map(|tx| tx.send(bytes))
        };
        match send_result {
            Some(Ok(())) => {}
            other => {
                self.inner.pending.lock().unwrap().remove(&id);
                let reason = match other {
                    None => "与后端的连接已断开".to_string(),
                    Some(Err(e)) => format!("发送请求失败: {e}"),
                    _ => unreachable!(),
                };
                return Err(RpcError::new(reason));
            }
        }

        match rx.await {
            Ok(result) => result,
            Err(_) => Err(RpcError::new("请求被取消：连接已断开")),
        }
    }

    pub fn close(&self) {
        self.inner.close();
    }
}

impl ClientInner {
    fn handle_line(&self, line: &str) {
        if line.is_empty() {
            return;
        }
        let Ok(value) = serde_json::from_str::<Value>(line) else { return };
        let Some(obj) = value.as_object() else { return };

        // 事件优先（无 id）
        if let Some(name) = obj.get("event").and_then(Value::as_str) {
            let data = obj.get("data").and_then(Value::as_object).cloned().unwrap_or_default();
            for h in self.event_handlers.lock().unwrap().iter() {
                h(name, &data);
            }
            return;
        }

        // 响应（按 id 匹配）
        let Some(id) = obj.get("id").and_then(Value::as_f64).map(|n| n as u64) else { return };
        let Some(tx) = self.pending.lock().unwrap().remove(&id) else { return };
        if obj.get("ok").and_then(Value::as_bool) == Some(true) {
            let result = obj.get("result").and_then(Value::as_object).cloned().unwrap_or_default();
            let _ = tx.send(Ok(result));
        } else {
            let message = obj.get("error").and_then(Value::as_str).unwrap_or("未知错误").to_owned();
            let server_type = obj.get("type").and_then(Value::as_str).unwrap_or("Error").to_owned();
            let issues = if server_type == "EngineStartBlockedError" {
                obj.get("data").and_then(|d| d.get("issues"))
                    .and_then(Value::as_array)
                    .map(|a| a.iter().filter_map(Value::as_str).map(str::to_owned).collect())
                    .unwrap_or_default()
            } else {
                vec![]
            };
            let _ = tx.send(Err(RpcError { message, server_type, issues }));
        }
    }

    fn close(&self) {
        *self.closed.lock().unwrap() = true;
        *self.writer.lock().unwrap() = None;
        let pending: Vec<_> = self.pending.lock().unwrap().drain().map(|(_, tx)| tx).collect();
        for tx in pending {
            let _ = tx.send(Err(RpcError::new("与后端的连接已断开")));
        }
    }
}

/// 便捷构造参数对象。
pub fn params(pairs: Vec<(&str, Value)>) -> Map<String, Value> {
    pairs.into_iter().map(|(k, v)| (k.to_owned(), v)).collect()
}
