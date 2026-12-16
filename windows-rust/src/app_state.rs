//! 应用状态单一来源（对应原 AppState.cs）。
//! 负责后端进程生命周期、RPC 连接与重连、事件分发、配置与更新流程。

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{Map, Value};

use crate::backend::{self, BackendProcess};
use crate::env_installer::{EnvPhase, EnvironmentInstaller};
use crate::models::*;
use crate::rpc::{params, RpcClient, RpcError};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ConnState {
    Starting,
    Connected,
    Disconnected,
    Stopped,
}

#[derive(Debug, Clone)]
pub enum UpdatePhase {
    Idle,
    Checking,
    Available(String),
    Latest(String),
    RateLimited { message: String, download_url: String },
    Downloading,
    Ready(String),
    Failed(String),
}
impl UpdatePhase {
    pub fn is_busy(&self) -> bool {
        matches!(self, UpdatePhase::Checking | UpdatePhase::Downloading | UpdatePhase::Ready(_))
    }
    pub fn badge_visible(&self) -> bool {
        matches!(self, UpdatePhase::Available(_))
    }
}

/// 「测试连接」验证通过的凭据（只存摘要，不存明文）。
#[derive(Debug, Clone)]
pub struct VerifiedTqCredentials {
    pub account: String,
    pub password_digest: String,
}
impl VerifiedTqCredentials {
    pub fn new(account: &str, password: &str) -> Self {
        Self { account: account.trim().to_string(), password_digest: digest(password) }
    }
    pub fn matches(&self, account: &str, password: &str) -> bool {
        self.account == account.trim() && self.password_digest == digest(password)
    }
    pub fn load() -> Option<Self> {
        let raw = crate::prefs::get("sim.verifiedTqCredentials")?;
        let (account, digest) = raw.split_once('|')?;
        if account.is_empty() { return None; }
        Some(Self { account: account.to_string(), password_digest: digest.to_string() })
    }
    pub fn save(&self) {
        crate::prefs::set("sim.verifiedTqCredentials", &format!("{}|{}", self.account, self.password_digest));
    }
    pub fn clear() {
        crate::prefs::set("sim.verifiedTqCredentials", "");
    }
}
fn digest(s: &str) -> String {
    use sha2::{Digest, Sha256};
    let mut h = Sha256::new();
    h.update(s.as_bytes());
    hex::encode(h.finalize())
}

/// 状态数据（可变部分集中在 Mutex 内，GPUI 渲染时读取快照）。
#[derive(Default)]
pub struct Data {
    pub conn_state: ConnState,
    pub backend_version: String,
    pub logs: Vec<LogLine>,
    pub engine: EngineStatus,
    pub accounts: Vec<AccountInfo>,
    pub config: ConfigInfo,
    pub server_symbols: Vec<String>,
    pub server_symbol_names: HashMap<String, String>,
    symbols_message: String,
    pub symbols_fetching: bool,
    pub server_strategies: Vec<StrategyInfo>,
    strategies_message: String,
    pub strategies_fetching: bool,
    pub token_status: String,
    pub token_records: Vec<TokenRecord>,
    active_token_id: Option<String>,
    cached_token_ids: Vec<String>,
    start_blocked_issues: Vec<String>,
    pub start_checking: bool,
    pub start_progress_text: String,
    pub start_progress_pct: i32,
    pub verified_tq_credentials: Option<VerifiedTqCredentials>,
    pub update_phase: UpdatePhase,
    update_progress: i32,
    update_installing: bool,
    pub last_action_error: String,
    pub cached_records: HashMap<String, Vec<AccountRecords>>,
    // K 线
    pub kline_symbol: String,
    pub kline_duration: String,
    pub kline_bars: Vec<KlineBar>,
    kline_error: String,
    kline_loading: bool,
    pub sim_trade_history: Vec<TradeRecord>,
    pub sim_float_profit: Option<f64>,
    /// 当前页面（"sim"/"live"/"log"）与主题，供顶栏按钮共享切换。
    pub ui_page: String,
    pub is_dark: bool,
}

impl Default for ConnState {
    fn default() -> Self { ConnState::Starting }
}
impl Default for UpdatePhase {
    fn default() -> Self { UpdatePhase::Idle }
}

/// AppState 句柄（跨线程共享）。
#[derive(Clone)]
pub struct AppState {
    data: Arc<Mutex<Data>>,
    rpc: Arc<Mutex<Option<RpcClient>>>,
    backend: Arc<BackendProcess>,
    pub environment: EnvironmentInstaller,
    /// UI 交互状态（弹窗、输入值、选择项）
    pub ui: crate::ui_state::UiState,
    /// 版本号递增，UI 据此判断是否需要重绘（GPUI 没有 PropertyChanged）。
    revision: Arc<std::sync::atomic::AtomicU64>,
    lifetime: Arc<tokio::sync::Notify>,
    shutdown: Arc<std::sync::atomic::AtomicBool>,
    /// 连接循环是否已启动（环境就绪后只触发一次）
    connect_started: Arc<std::sync::atomic::AtomicBool>,
}

impl AppState {
    pub fn new() -> Self {
        let mut data = Data::default();
        data.kline_symbol = crate::prefs::get("kline.symbol").unwrap_or_else(|| DEFAULT_KLINE_SYMBOL.into());
        data.kline_duration = crate::prefs::get("kline.duration").unwrap_or_else(|| DEFAULT_KLINE_DURATION.into());
        data.verified_tq_credentials = VerifiedTqCredentials::load();
        data.ui_page = "sim".into();
        data.is_dark = crate::prefs::get("window.theme")
            .map(|v| v == "1" || v.eq_ignore_ascii_case("true")).unwrap_or(false);
        let environment = EnvironmentInstaller::new();
        // 环境安装的进度/阶段变化也驱动 UI 重绘：共用同一个 revision 计数。
        let revision = environment.revision_handle();
        Self {
            data: Arc::new(Mutex::new(data)),
            rpc: Arc::new(Mutex::new(None)),
            backend: Arc::new(BackendProcess::new()),
            environment,
            ui: crate::ui_state::UiState::new(),
            revision,
            lifetime: Arc::new(tokio::sync::Notify::new()),
            shutdown: Arc::new(std::sync::atomic::AtomicBool::new(false)),
            connect_started: Arc::new(std::sync::atomic::AtomicBool::new(false)),
        }
    }

    pub fn revision(&self) -> u64 {
        self.revision.load(std::sync::atomic::Ordering::Relaxed)
    }
    pub fn bump(&self) {
        self.revision.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    }

    /// 数据快照读取助手。
    pub fn with_data<R>(&self, f: impl FnOnce(&Data) -> R) -> R {
        f(&self.data.lock().unwrap())
    }

    // -------- 启动 / 重连 --------

    pub fn start(&self) {
        let state = self.clone();
        tokio::spawn(async move {
            state.environment.check().await;
            // 环境检查会更新 EnvironmentInstaller.phase，但不经过 AppState；
            // 这里 bump 一次让 UI 从「正在检查」切到就绪/安装遮罩。
            state.bump();
            loop {
                match state.environment.phase() {
                    EnvPhase::Ready => break,
                    EnvPhase::Failed(_) | EnvPhase::NeedsSetup { .. } => {
                        // 等用户确认后再由 UI 调 start_after_environment_ready
                        return;
                    }
                    _ => tokio::time::sleep(Duration::from_millis(200)).await,
                }
            }
            state.start_after_environment_ready();
        });
    }

    /// 环境就绪后触发后端连接（首启装完运行环境后由 UI 调用）。
    /// 幂等：连接循环只起一个（用 atomic 标志占坑），重复调用直接忽略。
    pub fn start_after_environment_ready(&self) {
        if self.connect_started.swap(true, std::sync::atomic::Ordering::SeqCst) {
            return;
        }
        self.start_reconnect();
    }

    fn start_reconnect(&self) {
        let state = self.clone();
        tokio::spawn(async move { state.connect_loop().await; });
    }

    async fn connect_loop(&self) {
        loop {
            if self.shutdown.load(std::sync::atomic::Ordering::Relaxed) {
                return;
            }
            match self.backend.connect_or_start() {
                Ok(info) => {
                    let rpc = RpcClient::new(&info);
                    {
                        let state = self.clone();
                        rpc.on_event(move |name, data| state.handle_event(name, data));
                    }
                    {
                        let state = self.clone();
                        rpc.on_disconnect(move || state.handle_disconnect());
                    }
                    if let Err(e) = rpc.connect().await {
                        self.append_log("ERROR", &format!("连接后端失败: {e}，3 秒后重试"));
                    } else {
                        *self.rpc.lock().unwrap() = Some(rpc);
                        {
                            let mut d = self.data.lock().unwrap();
                            d.conn_state = ConnState::Connected;
                            d.backend_version = info.version.clone();
                            d.logs.push(LogLine {
                                time: now_time(), level: "SUCCESS".into(),
                                message: format!("已连接后端 {} (pid {})", info.version, info.pid),
                            });
                            trim_logs(&mut d.logs);
                        }
                        self.bump();
                        self.refresh_all().await;
                        self.fetch_symbols(true);
                        self.fetch_strategies();
                        return; // 连接成功后循环结束；断连会重新启动
                    }
                }
                Err(e) => {
                    self.append_log("ERROR", &format!("连接后端失败: {e}，3 秒后重试"));
                }
            }
            tokio::time::sleep(Duration::from_secs(3)).await;
        }
    }

    fn handle_disconnect(&self) {
        *self.rpc.lock().unwrap() = None;
        {
            let mut d = self.data.lock().unwrap();
            if d.conn_state == ConnState::Stopped { return; }
            d.conn_state = ConnState::Disconnected;
            d.logs.push(LogLine { time: now_time(), level: "WARNING".into(), message: "与后端断开，正在重连…".into() });
            trim_logs(&mut d.logs);
        }
        self.bump();
        self.start_reconnect();
    }

    pub fn shutdown(&self) {
        self.shutdown.store(true, std::sync::atomic::Ordering::Relaxed);
        let rpc = self.rpc.lock().unwrap().clone();
        if let Some(rpc) = rpc {
            let _ = tokio::runtime::Handle::try_current().map(|h| {
                h.block_on(async {
                    let _ = tokio::time::timeout(Duration::from_secs(2), rpc.call("app.quit", None)).await;
                });
            });
        }
        self.backend.terminate();
    }

    // -------- RPC --------

    pub async fn call(&self, method: &str, parameters: Option<Map<String, Value>>) -> Result<Map<String, Value>, RpcError> {
        let rpc = self.rpc.lock().unwrap().clone().ok_or_else(|| RpcError::new("与后端的连接已断开"))?;
        rpc.call(method, parameters).await
    }

    pub fn call_spawn(&self, method: &str, parameters: Option<Map<String, Value>>) {
        let state = self.clone();
        let method = method.to_string();
        tokio::spawn(async move {
            if let Err(e) = state.call(&method, parameters).await {
                state.append_log("ERROR", &format!("{method} 失败: {}", e.display()));
                state.data.lock().unwrap().last_action_error = e.display();
                state.bump();
            }
        });
    }

    async fn refresh_all(&self) {
        match self.call("app.status", None).await {
            Ok(status) => {
                let mut d = self.data.lock().unwrap();
                let version = as_str(status.get("version"));
                if !version.is_empty() { d.backend_version = version.to_string(); }
                if let Some(cfg) = status.get("config").and_then(Value::as_object) {
                    d.config = ConfigInfo::from(cfg);
                }
                d.accounts = object_array(status.get("accounts")).into_iter()
                    .filter_map(AccountInfo::from).collect();
                if let Some(engines) = status.get("engines").and_then(Value::as_object) {
                    d.engine = EngineStatus::from(engines);
                }
            }
            Err(e) => self.append_log("ERROR", &format!("刷新状态失败: {}", e.display())),
        }
        self.bump();
    }

    // -------- 事件处理 --------

    fn handle_event(&self, name: &str, data: &Map<String, Value>) {
        match name {
            "log" => self.append_log(as_str(data.get("level")), as_str(data.get("message"))),
            "status" => {
                let mut d = self.data.lock().unwrap();
                if let Some(v) = data.get("trading_active").and_then(Value::as_bool) { d.engine.trading_active = v; }
                if let Some(v) = data.get("server_online").and_then(Value::as_bool) { d.engine.server_online = v; }
                if let Some(v) = data.get("server_error").and_then(Value::as_str) { d.engine.server_error = v.to_string(); }
                if let Some(id) = data.get("account_id").and_then(Value::as_str) {
                    if let Some(acc) = d.engine.accounts.iter_mut().find(|a| a.id == id) {
                        acc.server_connected = as_bool(data.get("server_connected"));
                    }
                }
            }
            "trading_started" | "trading_stopped" | "config_changed" => {
                let state = self.clone();
                tokio::spawn(async move { state.refresh_all().await; });
            }
            "token_status" => self.apply_token_status(data),
            "signal_received" => {
                if let Some(signal) = data.get("signal").and_then(Value::as_object) {
                    self.append_log("INFO", &format!("收到信号: {} 目标仓位 {}",
                        as_str(signal.get("symbol")), as_i64(signal.get("target_position"))));
                }
            }
            "trade_executed" => self.append_log("SUCCESS", &format!("交易已执行: {} 仓位 {}",
                as_str(data.get("symbol")), as_i64(data.get("target_position")))),
            "trade_failed" => self.append_log("ERROR", &format!("交易失败: {} {}",
                as_str(data.get("symbol")), as_str(data.get("error")))),
            "klines" => self.handle_klines_event(data),
            "trading_records_updated" => {
                let kind = as_str(data.get("kind")).to_string();
                if let Some(rec) = data.get("record").and_then(Value::as_object).and_then(AccountRecords::from) {
                    let mut d = self.data.lock().unwrap();
                    let list = d.cached_records.entry(kind).or_default();
                    if let Some(idx) = list.iter().position(|r| r.id == rec.id) {
                        list[idx] = rec;
                    } else {
                        list.push(rec);
                    }
                }
            }
            "update_progress" => {
                self.data.lock().unwrap().update_progress = as_i32(data.get("pct"));
            }
            "engine_start_progress" => {
                let mut d = self.data.lock().unwrap();
                if d.start_checking {
                    d.start_progress_text = as_str(data.get("text")).to_string();
                    d.start_progress_pct = as_i32(data.get("pct"));
                }
            }
            "update_ready" => {
                {
                    let mut d = self.data.lock().unwrap();
                    d.update_progress = -1;
                    d.update_phase = UpdatePhase::Ready(as_str(data.get("kind")).to_string());
                }
                if self.with_data(|d| d.update_installing || matches!(d.update_phase, UpdatePhase::Downloading)) {
                    self.apply_update();
                }
            }
            "update_failed" => {
                let mut d = self.data.lock().unwrap();
                d.update_progress = -1;
                d.update_phase = UpdatePhase::Failed(as_str(data.get("message")).to_string());
            }
            "update_cancelled" => {
                let mut d = self.data.lock().unwrap();
                d.update_progress = -1;
                d.update_phase = UpdatePhase::Idle;
            }
            "backend_stopping" => {
                self.append_log("WARNING", &format!("后端正在退出（{}）", as_str(data.get("reason"))));
                self.data.lock().unwrap().conn_state = ConnState::Stopped;
            }
            _ => {}
        }
        self.bump();
    }

    fn apply_token_status(&self, data: &Map<String, Value>) {
        let mut d = self.data.lock().unwrap();
        d.token_status = as_str(data.get("status")).to_string();
        d.token_records = object_array(data.get("records")).into_iter().filter_map(TokenRecord::from).collect();
        let active = as_str(data.get("active_token_id"));
        d.active_token_id = if active.is_empty() { None } else { Some(active.to_string()) };
        d.cached_token_ids = string_array(data.get("cached_token_ids"));
    }

    fn handle_klines_event(&self, data: &Map<String, Value>) {
        let symbol = as_str(data.get("symbol"));
        let duration = as_str(data.get("duration"));
        let (current_symbol, current_duration) = {
            let d = self.data.lock().unwrap();
            (d.kline_symbol.clone(), d.kline_duration.clone())
        };
        if variety(symbol) != variety(&current_symbol) || duration != current_duration {
            return;
        }
        let bars: Vec<KlineBar> = object_array(data.get("bars")).into_iter().filter_map(KlineBar::from).collect();
        let mut d = self.data.lock().unwrap();
        if as_bool(data.get("full")) {
            d.kline_bars = bars;
        } else if !bars.is_empty() {
            let start = bars[0].datetime;
            let mut idx = d.kline_bars.len();
            while idx > 0 && d.kline_bars[idx - 1].datetime >= start { idx -= 1; }
            d.kline_bars.truncate(idx);
            d.kline_bars.extend(bars);
            if d.kline_bars.len() > 4000 {
                let len = d.kline_bars.len();
                d.kline_bars.drain(0..len - 4000);
            }
        }
        d.kline_error.clear();
    }

    pub fn append_log(&self, level: &str, message: &str) {
        {
            let mut d = self.data.lock().unwrap();
            d.logs.push(LogLine {
                time: now_time(), level: level.to_string(), message: message.to_string(),
            });
            trim_logs(&mut d.logs);
        }
        self.bump();
    }

    // -------- 业务动作 --------

    pub fn toggle_trading(&self, on: bool, kind: Option<&str>) {
        {
            let mut d = self.data.lock().unwrap();
            if d.start_checking { return; }
            d.start_checking = true;
            d.start_blocked_issues.clear();
            d.start_progress_text.clear();
            d.start_progress_pct = -1;
        }
        self.bump();
        let state = self.clone();
        let kind_owned = kind.map(str::to_string);
        let mut parameters = Map::new();
        if let Some(kind) = &kind_owned {
            parameters.insert("kind".into(), Value::String(kind.clone()));
        }
        let method = if on { "engine.start" } else { "engine.stop" };
        tokio::spawn(async move {
            match state.call(method, Some(parameters)).await {
                Err(e) if !e.issues.is_empty() => {
                    state.data.lock().unwrap().start_blocked_issues = e.issues.clone();
                    let label = match kind_owned.as_deref() { Some("sim") => "模拟", Some("live") => "实盘", _ => "" };
                    state.append_log("WARNING", &format!("{label}自动交易未启动：共 {} 项检查未通过", e.issues.len()));
                }
                Err(e) => {
                    state.data.lock().unwrap().last_action_error = e.display();
                    state.append_log("ERROR", &format!("{method} 失败: {}", e.display()));
                }
                Ok(_) => {}
            }
            {
                let mut d = state.data.lock().unwrap();
                d.start_checking = false;
                d.start_progress_text.clear();
                d.start_progress_pct = -1;
            }
            state.bump();
            state.refresh_all().await;
        });
    }

    pub fn set_auto_trade(&self, value: bool) {
        self.call_spawn("engine.set_auto_trade", Some(params(vec![("value", Value::Bool(value))])));
    }

    pub fn save_config(&self, server_url: Option<&str>, proxy_url: Option<&str>) {
        let mut p = Map::new();
        if let Some(v) = server_url {
            p.insert("server_url".into(), Value::String(v.to_string()));
        }
        if let Some(v) = proxy_url {
            p.insert("proxy_url".into(), Value::String(v.to_string()));
        }
        self.call_spawn("config.save", Some(p));
    }

    pub fn fetch_symbols(&self, force: bool) {
        {
            let mut d = self.data.lock().unwrap();
            if d.symbols_fetching { return; }
            d.symbols_fetching = true;
        }
        self.bump();
        let state = self.clone();
        tokio::spawn(async move {
            let mut p = Map::new();
            if force { p.insert("force".into(), Value::Bool(true)); }
            match state.call("symbols.fetch", Some(p)).await {
                Ok(resp) => {
                    let mut symbols = Vec::new();
                    let mut names = HashMap::new();
                    for item in object_array(resp.get("symbols")) {
                        if let Some(symbol) = item.get("symbol").and_then(Value::as_str) {
                            if symbol.is_empty() { continue; }
                            symbols.push(symbol.to_string());
                            if let Some(name) = item.get("name").and_then(Value::as_str) {
                                if !name.is_empty() { names.insert(symbol.to_string(), name.to_string()); }
                            }
                        } else if let Some(legacy) = item.get("symbol").and_then(Value::as_str) {
                            symbols.push(legacy.to_string());
                        }
                    }
                    let mut d = state.data.lock().unwrap();
                    d.server_symbols = symbols;
                    d.server_symbol_names = names;
                    d.symbols_message = as_str(resp.get("message")).to_string();
                }
                Err(e) => state.data.lock().unwrap().symbols_message = format!("获取失败: {}", e.display()),
            }
            state.data.lock().unwrap().symbols_fetching = false;
            state.bump();
        });
    }

    pub fn fetch_strategies(&self) {
        {
            let mut d = self.data.lock().unwrap();
            if d.strategies_fetching { return; }
            d.strategies_fetching = true;
        }
        self.bump();
        let state = self.clone();
        tokio::spawn(async move {
            match state.call("strategies.fetch", None).await {
                Ok(resp) => {
                    let list = object_array(resp.get("strategies")).into_iter().filter_map(|item| {
                        let id = as_str(item.get("id"));
                        if id.is_empty() { return None; }
                        let name = as_str(item.get("name"));
                        let alias = as_str(item.get("alias"));
                        Some(StrategyInfo {
                            id: id.to_string(),
                            name: if name.is_empty() { alias.to_string() } else { name.to_string() },
                            alias: if alias.is_empty() { name.to_string() } else { alias.to_string() },
                            description: as_str(item.get("description")).to_string(),
                        })
                    }).collect();
                    let mut d = state.data.lock().unwrap();
                    d.server_strategies = list;
                    d.strategies_message = as_str(resp.get("message")).to_string();
                }
                Err(e) => {
                    let mut d = state.data.lock().unwrap();
                    d.server_strategies.clear();
                    d.strategies_message = format!("获取失败: {}", e.display());
                }
            }
            state.data.lock().unwrap().strategies_fetching = false;
            state.bump();
        });
    }

    /// 品种显示文本：有中文名时「代码｜中文」，否则纯代码。
    pub fn display_symbol(&self, symbol: &str) -> String {
        self.with_data(|d| match d.server_symbol_names.get(symbol) {
            Some(name) if !name.is_empty() => format!("{symbol}｜{name}"),
            _ => symbol.to_string(),
        })
    }

    // -------- K 线 --------

    pub fn set_kline_request(&self, symbol: Option<&str>, duration: Option<&str>) {
        {
            let mut d = self.data.lock().unwrap();
            if let Some(s) = symbol {
                d.kline_symbol = s.to_string();
                crate::prefs::set("kline.symbol", s);
            }
            if let Some(dur) = duration {
                d.kline_duration = dur.to_string();
                crate::prefs::set("kline.duration", dur);
            }
            d.kline_bars.clear();
            d.kline_error.clear();
        }
        self.bump();
        self.subscribe_klines();
    }

    pub fn subscribe_klines(&self) {
        let (symbol, duration, connected) = {
            let d = self.data.lock().unwrap();
            (d.kline_symbol.clone(), d.kline_duration.clone(), d.conn_state == ConnState::Connected)
        };
        if symbol.is_empty() || !connected { return; }
        {
            self.data.lock().unwrap().kline_loading = true;
            self.bump();
        }
        let state = self.clone();
        tokio::spawn(async move {
            let p = params(vec![
                ("symbol", Value::String(symbol.clone())),
                ("duration", Value::String(duration.clone())),
            ]);
            match state.call("klines.subscribe", Some(p)).await {
                Ok(resp) => {
                    let s = as_str(resp.get("symbol"));
                    let dur = as_str(resp.get("duration"));
                    if variety(s) != variety(&symbol) || dur != duration { return; }
                    let bars = object_array(resp.get("bars")).into_iter().filter_map(KlineBar::from).collect();
                    let mut d = state.data.lock().unwrap();
                    d.kline_bars = bars;
                    d.kline_error = as_str(resp.get("error")).to_string();
                }
                Err(e) => {
                    let mut d = state.data.lock().unwrap();
                    d.kline_bars.clear();
                    d.kline_error = e.display();
                }
            }
            state.data.lock().unwrap().kline_loading = false;
            state.bump();
        });
    }

    /// 拉取模拟账户全部历史成交（含当日账户快照的浮动盈亏）。
    pub fn fetch_sim_trade_history(&self) {
        let state = self.clone();
        tokio::spawn(async move {
            let p = params(vec![
                ("kind", Value::String("sim".into())),
                ("date_range", Value::String("all".into())),
            ]);
            if let Ok(resp) = state.call("trading.records", Some(p)).await {
                let accounts = object_array(resp.get("accounts"));
                let mut trades = accounts.first()
                    .map(|a| object_array(a.get("trades")).into_iter().filter_map(TradeRecord::from).collect::<Vec<_>>())
                    .unwrap_or_default();
                trades.sort_by(|a, b| a.trade_time.cmp(&b.trade_time));
                let float_profit = accounts.first()
                    .and_then(|a| a.get("account").and_then(Value::as_object))
                    .and_then(|a| as_f64(a.get("float_profit")));
                let mut d = state.data.lock().unwrap();
                d.sim_trade_history = trades;
                d.sim_float_profit = float_profit;
                state.bump();
            }
        });
    }

    // -------- 账户 / Token 动作 --------

    pub async fn test_tq_auth(&self, account: &str, password: &str, account_id: Option<&str>) -> String {
        let mut p = Map::new();
        p.insert("account".into(), Value::String(account.to_string()));
        p.insert("password".into(), Value::String(password.to_string()));
        if let Some(id) = account_id {
            p.insert("account_id".into(), Value::String(id.to_string()));
        }
        match self.call("accounts.test_tq_auth", Some(p)).await {
            Ok(resp) => {
                let verified = VerifiedTqCredentials::new(account, password);
                verified.save();
                self.data.lock().unwrap().verified_tq_credentials = Some(verified);
                self.bump();
                let message = as_str(resp.get("message"));
                if message.is_empty() { "连接成功".into() } else { message.to_string() }
            }
            Err(e) => {
                VerifiedTqCredentials::clear();
                self.data.lock().unwrap().verified_tq_credentials = None;
                self.bump();
                format!("连接失败: {}", e.display())
            }
        }
    }

    pub async fn save_account(&self, p: Map<String, Value>) -> Result<(), String> {
        self.call("accounts.save", Some(p)).await.map(|_| ()).map_err(|e| e.display())
    }
    pub async fn delete_account(&self, id: &str) -> Result<(), String> {
        self.call("accounts.delete", Some(params(vec![("account_id", Value::String(id.into()))])))
            .await.map(|_| ()).map_err(|e| e.display())
    }
    pub async fn test_server(&self, url: Option<&str>) -> String {
        let mut p = Map::new();
        if let Some(url) = url {
            p.insert("server_url".into(), Value::String(url.to_string()));
        }
        match self.call("server.test", Some(p)).await {
            Ok(resp) => {
                let m = as_str(resp.get("message"));
                if m.is_empty() { "连接成功".into() } else { m.to_string() }
            }
            Err(e) => format!("连接失败: {}", e.display()),
        }
    }
    pub async fn get_account_password(&self, account_id: Option<&str>, kind: Option<&str>, field: &str) -> String {
        let mut p = Map::new();
        p.insert("field".into(), Value::String(field.to_string()));
        if let Some(id) = account_id { p.insert("account_id".into(), Value::String(id.to_string())); }
        if let Some(k) = kind { p.insert("kind".into(), Value::String(k.to_string())); }
        self.call("accounts.get_password", Some(p)).await
            .ok().and_then(|r| r.get("password").and_then(Value::as_str).map(str::to_string))
            .unwrap_or_default()
    }

    pub fn refresh_token_status(&self) {
        let state = self.clone();
        tokio::spawn(async move {
            if let Ok(resp) = state.call("tokens.status", None).await {
                state.apply_token_status(&resp);
                state.bump();
            }
        });
    }
    pub fn request_token(&self, description: &str) {
        self.call_spawn("tokens.request", Some(params(vec![("description", Value::String(description.into()))])));
    }
    pub async fn request_token_result(&self, description: &str) -> String {
        match self.call("tokens.request", Some(params(vec![("description", Value::String(description.into()))]))).await {
            Ok(resp) => {
                let status = as_str(resp.get("status"));
                if status.is_empty() { "已提交申请".into() } else { status.to_string() }
            }
            Err(e) => format!("申请失败: {}", e.display()),
        }
    }
    pub async fn delete_token_record(&self, token_id: &str) -> Result<(), String> {
        match self.call("tokens.delete", Some(params(vec![("token_id", Value::String(token_id.into()))]))).await {
            Ok(resp) => { self.apply_token_status(&resp); Ok(()) }
            Err(e) => Err(e.display()),
        }
    }
    pub async fn switch_token(&self, token_id: &str) -> Result<(), String> {
        match self.call("tokens.switch", Some(params(vec![("token_id", Value::String(token_id.into()))]))).await {
            Ok(resp) => { self.apply_token_status(&resp); Ok(()) }
            Err(e) => Err(e.display()),
        }
    }

    // -------- 更新流程 --------

    pub fn check_update(&self) {
        {
            let mut d = self.data.lock().unwrap();
            d.update_phase = UpdatePhase::Checking;
        }
        self.bump();
        let state = self.clone();
        tokio::spawn(async move {
            match state.call("update.check", None).await {
                Ok(resp) => {
                    let phase = match as_str(resp.get("status")) {
                        "available" => UpdatePhase::Available(as_str(resp.get("version")).to_string()),
                        "rate_limited" => UpdatePhase::RateLimited {
                            message: as_str(resp.get("message")).to_string(),
                            download_url: as_str(resp.get("download_url")).to_string(),
                        },
                        "latest" => UpdatePhase::Latest(as_str(resp.get("message")).to_string()),
                        other => UpdatePhase::Failed(if other.is_empty() { "未找到可用更新".into() } else { as_str(resp.get("message")).to_string() }),
                    };
                    state.data.lock().unwrap().update_phase = phase;
                }
                Err(e) => state.data.lock().unwrap().update_phase = UpdatePhase::Failed(e.display()),
            }
            state.bump();
        });
    }

    pub fn confirm_update(&self) { self.start_download(); }

    fn start_download(&self) {
        {
            let mut d = self.data.lock().unwrap();
            d.update_progress = -1;
            d.update_phase = UpdatePhase::Downloading;
        }
        self.bump();
        self.call_spawn("update.download", None);
    }

    pub fn cancel_update(&self) {
        {
            let mut d = self.data.lock().unwrap();
            d.update_progress = -1;
            d.update_phase = UpdatePhase::Idle;
        }
        self.bump();
        self.call_spawn("update.cancel", None);
    }

    pub fn apply_update(&self) {
        {
            self.data.lock().unwrap().update_installing = true;
        }
        self.bump();
        let state = self.clone();
        tokio::spawn(async move {
            if let Err(e) = state.call("update.apply", None).await {
                let mut d = state.data.lock().unwrap();
                d.update_installing = false;
                d.update_phase = UpdatePhase::Failed(format!("安装更新失败：{}", e.display()));
                state.bump();
            }
        });
    }

    // -------- 展示助手 --------

    // -------- UI 共享状态 --------

    pub fn set_page(&self, page: &str) {
        self.data.lock().unwrap().ui_page = page.to_string();
        self.bump();
    }
    pub fn page(&self) -> String { self.data.lock().unwrap().ui_page.clone() }
    pub fn toggle_theme(&self) {
        {
            let mut d = self.data.lock().unwrap();
            d.is_dark = !d.is_dark;
            crate::prefs::set("window.theme", if d.is_dark { "1" } else { "0" });
        }
        self.bump();
    }
    pub fn is_dark(&self) -> bool { self.data.lock().unwrap().is_dark }

    /// 策略别名：服务器策略目录匹配 id/name/alias 后取 alias，兜底 supertrend → 1003。
    pub fn strategy_alias(&self, key: &str) -> String {
        let trimmed = key.trim();
        if trimmed.is_empty() { return String::new(); }
        self.with_data(|d| {
            if let Some(matched) = d.server_strategies.iter().find(|s| {
                s.id.eq_ignore_ascii_case(trimmed) || s.name.eq_ignore_ascii_case(trimmed) || s.alias.eq_ignore_ascii_case(trimmed)
            }) {
                if !matched.alias.is_empty() { return matched.alias.clone(); }
                if !matched.name.is_empty() && !matched.name.eq_ignore_ascii_case(&matched.id) { return matched.name.clone(); }
                return matched.id.clone();
            }
            if trimmed.eq_ignore_ascii_case("supertrend") { return "1003".into(); }
            trimmed.to_string()
        })
    }

    /// 来源显示：策略｜1003 格式，手动显示为 手动。
    pub fn display_source(&self, source: &str, kind: &str) -> String {
        let trimmed = source.trim();
        if trimmed.is_empty() || trimmed == "手动/外部" || trimmed == "手动" { return "手动".into(); }
        if let Some(rest) = trimmed.strip_prefix("策略｜").or_else(|| trimmed.strip_prefix("策略|")).or_else(|| trimmed.strip_prefix("策略 | ")) {
            return format!("策略｜{}", self.strategy_alias(rest));
        }
        if trimmed == "智能信号" {
            return self.with_data(|d| {
                if let Some(acc) = d.accounts.iter().find(|a| a.kind == kind) {
                    if !acc.strategy.is_empty() {
                        return format!("策略｜{}", self.strategy_alias(&acc.strategy));
                    }
                }
                if let Some(first) = d.server_strategies.first() {
                    if !first.alias.is_empty() { return format!("策略｜{}", first.alias); }
                    if !first.name.is_empty() { return format!("策略｜{}", first.name); }
                }
                "策略｜智能信号".into()
            });
        }
        format!("策略｜{}", self.strategy_alias(trimmed))
    }
}

fn now_time() -> String {
    // 本地时间（HH:MM:SS），仅用于日志显示。
    let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs();
    let h = (secs / 3600) % 24;
    let m = (secs / 60) % 60;
    let s = secs % 60;
    format!("{h:02}:{m:02}:{s:02}")
}

fn trim_logs(logs: &mut Vec<LogLine>) {
    while logs.len() > 500 { logs.remove(0); }
}
