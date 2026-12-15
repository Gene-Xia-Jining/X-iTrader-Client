//! 运行环境落点与清单（对应原 RuntimeEnvironment.cs / RuntimePlan）。
//!
//! 产物只带壳与源码，Python 解释器与依赖都在包外：
//! - 解释器：uv 的标准位置 %APPDATA%\uv\python\cpython-<版本>-windows-x86_64-none\
//! - 依赖：该解释器的标准 user site。

use std::path::PathBuf;

pub const PYTHON_VERSION: &str = "3.14.3";
pub const PYTHON_MINOR: &str = "3.14";
pub const MANIFEST_NAME: &str = "runtime-plan.json";
pub const REQUIREMENTS_NAME: &str = "requirements.txt";
pub const LOCK_NAME: &str = "requirements.lock";

#[derive(Debug, Clone, serde::Deserialize, serde::Serialize)]
pub struct RuntimePlan {
    #[serde(default)]
    pub python: RuntimePlanEntry,
}

#[derive(Debug, Clone, Default, serde::Deserialize, serde::Serialize)]
pub struct RuntimePlanEntry {
    #[serde(default)]
    pub version: String,
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub sha256: String,
    #[serde(default)]
    pub bytes: i64,
    #[serde(default = "default_top_level")]
    pub top_level: String,
}
fn default_top_level() -> String { "python".into() }

/// uv 的 Python 目录。
pub fn uv_python_root() -> PathBuf {
    appdata().join("uv").join("python")
}

fn appdata() -> PathBuf {
    #[cfg(windows)]
    {
        std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("."))
    }
    #[cfg(not(windows))]
    {
        std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".local").join("share"))
            .unwrap_or_else(|| PathBuf::from("."))
    }
}

/// 指定版本的运行时目录。
pub fn runtime_directory_for(version: &str) -> PathBuf {
    uv_python_root().join(format!("cpython-{version}-windows-x86_64-none"))
}

pub fn runtime_directory() -> PathBuf {
    runtime_directory_for(PYTHON_VERSION)
}

/// uv 浮动软链（3.14 → 具体版本目录）。
pub fn floating_link() -> PathBuf {
    uv_python_root().join(format!("cpython-{PYTHON_MINOR}-windows-x86_64-none"))
}

/// 解释器实体。运行时未装时返回 None。
pub fn python_path() -> Option<PathBuf> {
    for candidate in discovery_candidates() {
        let exe = candidate.join(if cfg!(windows) { "python.exe" } else { "bin/python3" });
        if exe.exists() {
            return Some(exe);
        }
    }
    None
}

/// 候选运行时目录，按优先级排列（含 uv 管理的同 minor 更高补丁版）。
pub fn discovery_candidates() -> Vec<PathBuf> {
    let mut candidates = vec![floating_link(), runtime_directory()];
    let root = uv_python_root();
    if let Ok(entries) = std::fs::read_dir(&root) {
        let mut names: Vec<String> = entries.filter_map(|e| e.ok())
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|n| n.starts_with(&format!("cpython-{PYTHON_MINOR}.")))
            .collect();
        names.sort();
        for name in names {
            candidates.push(root.join(name));
        }
    }
    candidates
}

/// 依赖安装位置（该解释器的标准 user site）。
pub fn user_site_root() -> PathBuf {
    appdata().join("Python").join(format!("Python{}", PYTHON_MINOR.replace('.', ""))).join("site-packages")
}

pub fn load_plan() -> Option<RuntimePlan> {
    let path = crate::paths::backend_root().join(MANIFEST_NAME);
    let text = std::fs::read_to_string(path).ok()?;
    serde_json::from_str(&text).ok()
}
