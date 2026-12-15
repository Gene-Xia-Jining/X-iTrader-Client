//! 壳自身的界面偏好（对应原 ShellPrefs.cs）。
//!
//! 与业务数据分开存放在数据根目录下：后端只认 data/ 与 runtime/，
//! 壳的偏好不参与后端读写，也不会被全量更新覆盖。

use std::sync::Mutex;

use serde_json::{Map, Value};

use crate::paths;

/// 进程内偏好缓存：读一次后常驻，写时同步落盘。
static CACHE: Mutex<Option<Value>> = Mutex::new(None);

fn load() -> Map<String, Value> {
    let path = paths::shell_prefs_file();
    let Ok(text) = std::fs::read_to_string(path) else {
        return Map::new();
    };
    serde_json::from_str::<Value>(&text)
        .ok()
        .and_then(|v| v.as_object().cloned())
        .unwrap_or_default()
}

fn with_map<R>(f: impl FnOnce(&mut Map<String, Value>) -> R) -> R {
    let mut guard = CACHE.lock().unwrap_or_else(|e| e.into_inner());
    if guard.is_none() {
        *guard = Some(Value::Object(load()));
    }
    let value = guard.as_mut().expect("cache initialized");
    if !value.is_object() {
        *value = Value::Object(Map::new());
    }
    f(value.as_object_mut().expect("object"))
}

fn persist(map: &Map<String, Value>) {
    let path = paths::shell_prefs_file();
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let text = serde_json::to_string_pretty(map).unwrap_or_default();
    let _ = std::fs::write(path, text);
}

/// 读一个字符串偏好；文件缺失或损坏时返回 None（按默认值处理）。
pub fn get(key: &str) -> Option<String> {
    with_map(|m| m.get(key).and_then(|v| v.as_str()).map(str::to_owned))
}

/// 写入一个字符串偏好。写失败只影响 UI 记忆，不向调用方抛。
pub fn set(key: &str, value: &str) {
    with_map(|m| {
        m.insert(key.to_owned(), Value::String(value.to_owned()));
        persist(m);
    });
}

/// 删除若干已废弃的偏好键。
pub fn remove(keys: &[&str]) {
    with_map(|m| {
        let mut changed = false;
        for key in keys {
            changed |= m.remove(*key).is_some();
        }
        if changed {
            persist(m);
        }
    });
}
