//! 后端进程管理：定位启动命令、spawn、等待发现文件、复用存活实例、终止。
//! 对应原 BackendProcess.cs。

use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::models::BackendInfo;
use crate::paths;
use crate::runtime_env;

#[derive(Debug)]
pub struct BackendError(pub String);
impl std::fmt::Display for BackendError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

/// 后端进程句柄，可跨线程共享。
#[derive(Clone)]
pub struct BackendProcess {
    inner: Arc<Mutex<Inner>>,
}

struct Inner {
    child: Option<Child>,
    work_dir: PathBuf,
    /// 最近若干行输出（stdout+stderr），启动失败时展示真正原因。
    output: Vec<String>,
}

const OUTPUT_TAIL_LINES: usize = 20;

impl BackendProcess {
    pub fn new() -> Self {
        let work_dir = paths::data_root();
        let _ = std::fs::create_dir_all(&work_dir);
        Self {
            inner: Arc::new(Mutex::new(Inner {
                child: None,
                work_dir,
                output: Vec::new(),
            })),
        }
    }

    pub fn output_tail(&self) -> String {
        self.inner.lock().unwrap().output.join("\n")
    }

    /// 已有后端在运行（backend.json 中 pid 存活）时直接复用，不 spawn。
    pub fn connect_or_start(&self) -> Result<BackendInfo, BackendError> {
        if let Some(existing) = read_info() {
            if is_pid_alive(existing.pid) {
                return Ok(existing);
            }
        }
        self.start()
    }

    pub fn start(&self) -> Result<BackendInfo, BackendError> {
        let info_file = paths::backend_info_file();
        let _ = std::fs::remove_file(&info_file);

        // 组装启动命令
        let (program, args) = launch_plan()?;
        let work_dir = self.inner.lock().unwrap().work_dir.clone();

        let mut cmd = Command::new(&program);
        cmd.current_dir(&work_dir);
        cmd.args(&args);
        cmd.stdin(Stdio::null());
        // 后端日志默认丢弃；ITRADER_BACKEND_VERBOSE=1 时继承输出便于排障
        let verbose = std::env::var_os("ITRADER_BACKEND_VERBOSE").is_some();
        if !verbose {
            cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
        }
        #[cfg(windows)]
        {
            // 后端是 console=True 的可执行文件，避免弹出黑窗
            use std::os::windows::process::CommandExt;
            const CREATE_NO_WINDOW: u32 = 0x08000000;
            cmd.creation_flags(CREATE_NO_WINDOW);
        }

        let mut child = cmd.spawn().map_err(|e| {
            BackendError(format!("启动后端失败: {e}（命令: {}）", program.display()))
        })?;

        // 后台消费输出，避免管道写满阻塞后端，同时留存末尾若干行用于排障。
        if !verbose {
            if let Some(out) = child.stdout.take() {
                spawn_output_reader(out, self.inner.clone());
            }
            if let Some(err) = child.stderr.take() {
                spawn_output_reader(err, self.inner.clone());
            }
        }
        self.inner.lock().unwrap().child = Some(child);

        // 等待 backend.json 出现
        let deadline = Instant::now() + Duration::from_secs(15);
        while Instant::now() < deadline {
            if let Some(info) = read_info() {
                self.inner.lock().unwrap().child.as_mut().unwrap()
                    .try_wait().ok().flatten(); // 刷新子进程状态
                return Ok(info);
            }
            std::thread::sleep(Duration::from_millis(200));
        }

        let tail = self.output_tail();
        let msg = if tail.is_empty() {
            format!("等待 {} 超时，后端可能启动失败（后端无输出）", info_file.display())
        } else {
            format!("等待 {} 超时，后端启动失败：\n{}", info_file.display(), tail)
        };
        Err(BackendError(msg))
    }

    /// 兜底强杀（优雅退出走 app.quit RPC）。
    pub fn terminate(&self) {
        let mut guard = self.inner.lock().unwrap();
        if let Some(child) = guard.child.as_mut() {
            let _ = child.kill();
            let _ = child.wait();
        }
        guard.child = None;
    }
}

#[cfg(unix)]
fn spawn_output_reader<R: std::io::Read + Send + 'static>(reader: R, inner: Arc<Mutex<Inner>>) {
    std::thread::spawn(move || {
        use std::io::BufRead;
        for line in std::io::BufReader::new(reader).lines() {
            if let Ok(line) = line {
                capture(line, &inner);
            }
        }
    });
}

#[cfg(windows)]
fn spawn_output_reader<R: std::io::Read + Send + 'static>(reader: R, inner: Arc<Mutex<Inner>>) {
    std::thread::spawn(move || {
        use std::io::BufRead;
        for line in std::io::BufReader::new(reader).lines() {
            if let Ok(line) = line {
                capture(line, &inner);
            }
        }
    });
}

fn capture(line: String, inner: &Arc<Mutex<Inner>>) {
    if line.trim().is_empty() {
        return;
    }
    let mut guard = inner.lock().unwrap();
    guard.output.push(line);
    while guard.output.len() > OUTPUT_TAIL_LINES {
        guard.output.remove(0);
    }
}

/// 探测启动方式：发布包（backend/code/backend_entry.py + 包外运行时）或开发态。
fn launch_plan() -> Result<(PathBuf, Vec<String>), BackendError> {
    // 1) 发布包
    let backend_root = paths::backend_root();
    let entry = backend_root.join("code").join("backend_entry.py");
    if entry.exists() {
        // Windows 上解释器是 python.exe；非 Windows 交叉开发时兼容 python3。
        let python = runtime_env::python_path()
            .unwrap_or_else(|| PathBuf::from(if cfg!(windows) { "python.exe" } else { "python3" }));
        // -E 隔离 PYTHON* 环境变量；不带 -s（依赖在标准 user site）。
        let args = vec!["-E".to_string(), entry.to_string_lossy().into_owned()];
        return Ok((python, args));
    }

    // 2) 开发态：ITRADER_PYTHON + ITRADER_REPO_ROOT（以 python -m src.backend 启动）
    if let Ok(root) = std::env::var("ITRADER_REPO_ROOT") {
        let python = std::env::var("ITRADER_PYTHON")
            .map(PathBuf::from)
            .unwrap_or_else(|_| PathBuf::from(&root).join(".venv").join("bin").join("python"));
        return Ok((python, vec!["-m".into(), "src.backend".into()]));
    }

    Err(BackendError(format!(
        "未找到后端。已尝试：{}",
        entry.display()
    )))
}

pub fn read_info() -> Option<BackendInfo> {
    let path = paths::backend_info_file();
    let text = std::fs::read_to_string(path).ok()?;
    serde_json::from_str(&text).ok()
}

/// pid 存活检测。
pub fn is_pid_alive(pid: u32) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::process::*;
        // OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION=0x1000, FALSE, pid)
        unsafe extern "system" {
            fn OpenProcess(desired_access: u32, inherit_handle: i32, process_id: u32) -> *mut std::ffi::c_void;
            fn CloseHandle(handle: *mut std::ffi::c_void) -> i32;
            fn GetExitCodeProcess(handle: *mut std::ffi::c_void, exit_code: *mut u32) -> i32;
        }
        const STILL_ACTIVE: u32 = 259;
        unsafe {
            let h = OpenProcess(0x1000, 0, pid);
            if h.is_null() {
                return false;
            }
            let mut code = 0u32;
            let ok = GetExitCodeProcess(h, &mut code) != 0;
            CloseHandle(h);
            ok && code == STILL_ACTIVE
        }
    }
    #[cfg(not(windows))]
    {
        // 本地开发：发信号 0 探测
        std::process::Command::new("kill")
            .arg("-0")
            .arg(pid.to_string())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map(|s| s.success())
            .unwrap_or(false)
    }
}
