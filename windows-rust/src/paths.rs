//! 应用目录布局（与 Python 侧 src/infrastructure/paths.py 及原 WinUI 壳 AppPaths 一致）。
//!
//! 打包态下所有可写数据集中在用户主目录下的 `.X-iTrader-Client/data/`，
//! 与程序安装位置无关。程序目录只带壳与后端源码，Python 运行时与依赖在包外。

use std::path::PathBuf;

/// 数据根目录名（位于用户主目录下）。
const APP_DIR_NAME: &str = ".X-iTrader-Client";

/// 数据根目录（打包态后端的 workdir）。
pub fn data_root() -> PathBuf {
    home_dir().join(APP_DIR_NAME)
}

/// 业务数据目录（backend.json、SQLite、token 等）。
pub fn data_dir() -> PathBuf {
    data_root().join("data")
}

/// 后端发现文件：后端启动后写入，壳据此连接。
pub fn backend_info_file() -> PathBuf {
    data_dir().join("backend.json")
}

/// 后端日志文件（由后端自己写入，轮转）。
pub fn backend_log_file() -> PathBuf {
    data_dir().join("logs").join("backend.log")
}

/// 壳偏好文件（与原 ShellPrefs 同位置，跨版本沿用既有存档）。
pub fn shell_prefs_file() -> PathBuf {
    data_root().join("shell-prefs.json")
}

/// 壳崩溃日志文件。
pub fn shell_crash_log() -> PathBuf {
    data_dir().join("logs").join("shell-crash.log")
}

/// 当前可执行文件所在目录（发布包根）。
pub fn exe_dir() -> PathBuf {
    std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|d| d.to_path_buf()))
        .unwrap_or_else(|| PathBuf::from("."))
}

/// 程序目录下的 backend 根（含 code/ 与两份清单）。
pub fn backend_root() -> PathBuf {
    exe_dir().join("backend")
}

/// 用户主目录：优先 USERPROFILE（Windows），其次 HOME。
fn home_dir() -> PathBuf {
    #[cfg(windows)]
    {
        if let Ok(v) = std::env::var("USERPROFILE") {
            if !v.is_empty() {
                return PathBuf::from(v);
            }
        }
    }
    std::env::var("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from("."))
}
