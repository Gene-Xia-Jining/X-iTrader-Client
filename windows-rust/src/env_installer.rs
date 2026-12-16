//! 运行环境准备：检测 → 一键安装（运行时 + 依赖）→ 就绪。
//! 对应原 EnvironmentInstaller.cs / PipRunner.cs / RuntimeDiscovery.cs。

use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use serde_json::Value;

use crate::paths;
use crate::runtime_env;

const PYPI_INDEX: &str = "https://pypi.tuna.tsinghua.edu.cn/simple";

#[derive(Debug, Clone)]
pub enum EnvPhase {
    Idle,
    Checking(String),
    NeedsSetup { detail: String, runtime_bytes: Option<i64>, unmet: Vec<UnmetItem> },
    Installing { detail: String, progress: Option<f32> },
    Ready,
    Failed(String),
}

#[derive(Debug, Clone)]
pub struct UnmetItem {
    pub id: String,
    pub kind: String,
    pub name: String,
    pub minimum: String,
    pub current: String,
    pub note: String,
}

#[derive(Clone)]
pub struct EnvironmentInstaller {
    state: Arc<Mutex<State>>,
    /// 与 AppState 共享的 UI 重绘计数：进度/阶段变化时自增，UI 轮询它触发重绘。
    revision: Arc<std::sync::atomic::AtomicU64>,
}

struct State {
    phase: EnvPhase,
    python_path: Option<PathBuf>,
    latest_runtime: Option<RuntimePlanEntrySafe>,
}

#[derive(Debug, Clone)]
struct RuntimePlanEntrySafe {
    version: String,
    url: String,
    sha256: String,
    bytes: i64,
    top_level: String,
}

impl EnvironmentInstaller {
    pub fn new() -> Self {
        Self {
            state: Arc::new(Mutex::new(State {
                phase: EnvPhase::Idle,
                python_path: None,
                latest_runtime: None,
            })),
            revision: Arc::new(std::sync::atomic::AtomicU64::new(0)),
        }
    }

    /// 与 AppState 共享 revision（AppState::new 里绑定同一个 AtomicU64）。
    pub fn revision_handle(&self) -> Arc<std::sync::atomic::AtomicU64> {
        self.revision.clone()
    }

    fn bump(&self) {
        self.revision.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    }

    pub fn phase(&self) -> EnvPhase {
        self.state.lock().unwrap().phase.clone()
    }

    /// 启动检查：探测运行时 → 检查依赖。结果发布到 state，UI 轮询或订阅。
    pub async fn check(&self) {
        {
            let mut s = self.state.lock().unwrap();
            s.phase = EnvPhase::Checking("正在检查运行环境…".into());
        }
        self.bump();
        let plan = match runtime_env::load_plan() {
            Some(p) => p,
            None => {
                let mut s = self.state.lock().unwrap();
                s.phase = EnvPhase::Failed("包内缺少运行时清单（backend\\runtime-plan.json），安装包可能不完整。".into());
                return;
            }
        };

        // 在线发现最新运行时（失败则回退包内清单）
        if self.state.lock().unwrap().latest_runtime.is_none() {
            if let Some(entry) = discover_latest_runtime(runtime_env::PYTHON_VERSION).await {
                self.state.lock().unwrap().latest_runtime = Some(entry.clone());
            }
        }

        let python = runtime_env::python_path();
        {
            let mut s = self.state.lock().unwrap();
            s.python_path = python.clone();
        }
        let Some(python) = python else {
            // 注意：必须在持锁前取齐 latest_runtime 的衍生值。
            // 同一个 Mutex 不可重入——曾在持有 lock 时二次 lock 造成死锁，
            // 表现就是首启永远停在「正在检查运行环境…」。
            let latest = self.state.lock().unwrap().latest_runtime.clone();
            let runtime_bytes = latest.as_ref().map(|r| r.bytes).or(Some(plan.python.bytes));
            let note = latest.as_ref().map(|r| format!("最新 {}", r.version)).unwrap_or_default();
            let mut s = self.state.lock().unwrap();
            s.phase = EnvPhase::NeedsSetup {
                detail: "未安装 Python 运行时".into(),
                runtime_bytes,
                unmet: vec![UnmetItem {
                    id: "python".into(), kind: "runtime".into(), name: "Python".into(),
                    minimum: runtime_env::PYTHON_VERSION.into(), current: "".into(),
                    note,
                }],
            };
            return;
        };

        self.inspect_dependencies(&python).await;
    }

    async fn inspect_dependencies(&self, python: &PathBuf) {
        {
            let mut s = self.state.lock().unwrap();
            s.phase = EnvPhase::Checking("正在检查依赖…".into());
        }
        let requirements = paths::backend_root().join(runtime_env::REQUIREMENTS_NAME);
        if !requirements.exists() {
            let mut s = self.state.lock().unwrap();
            s.phase = EnvPhase::Failed("包内缺少依赖清单（backend\\requirements.txt），安装包可能不完整。".into());
            return;
        }
        match missing_packages(python, &requirements).await {
            Ok(missing) if missing.is_empty() => {
                let mut s = self.state.lock().unwrap();
                s.phase = EnvPhase::Ready;
            }
            Ok(missing) => {
                let names = missing.iter().map(|(n, _, _)| n.as_str()).collect::<Vec<_>>();
                let summary = if names.len() <= 3 { names.join("、") } else { format!("{} 等 {} 个包", names[..3].join("、"), names.len()) };
                let reqs = load_requirements();
                let installed = scan_installed();
                let unmet = names.iter().filter_map(|name| {
                    let canonical = canonical_name(name);
                    let minimum = reqs.iter().find(|r| r.0 == canonical).map(|(_, _, low, _, _)| low.clone()).unwrap_or("—".into());
                    let current = installed.iter().find(|(n, _)| canonical_name(n) == canonical).map(|(_, v)| v.clone()).unwrap_or_default();
                    Some(UnmetItem {
                        id: canonical.clone(), kind: "dependency".into(), name: name.to_string(),
                        minimum, current, note: String::new(),
                    })
                }).collect::<Vec<_>>();
                let bytes = missing.iter().map(|(_, _, b)| *b).sum::<i64>();
                let mut s = self.state.lock().unwrap();
                s.phase = EnvPhase::NeedsSetup {
                    detail: format!("缺少 {} 个依赖", names.len()),
                    runtime_bytes: None,
                    unmet,
                };
                let _ = bytes;
            }
            Err(e) => {
                let mut s = self.state.lock().unwrap();
                s.phase = EnvPhase::Failed(format!("依赖检测失败：{e}"));
            }
        }
    }

    /// 一键安装：运行时（若缺）→ 依赖（若缺）→ 导入探针。
    pub async fn install_all(&self, exact: bool) {
        // 先切到 Installing 状态，让点击后立即有视觉反馈（否则下载期间界面仍显示 NeedsSetup）。
        {
            let mut s = self.state.lock().unwrap();
            s.phase = EnvPhase::Installing { detail: "正在准备安装…".into(), progress: Some(0.0) };
        }
        self.bump();
        let plan = match runtime_env::load_plan() {
            Some(p) => p,
            None => {
                let mut s = self.state.lock().unwrap();
                s.phase = EnvPhase::Failed("包内缺少运行时清单（backend\\runtime-plan.json），安装包可能不完整。".into());
                return;
            }
        };

        // 运行时
        let need_runtime = runtime_env::python_path().is_none();
        if need_runtime {
            let entry = {
                self.state.lock().unwrap().latest_runtime.clone()
                    .unwrap_or_else(|| RuntimePlanEntrySafe {
                        version: plan.python.version.clone(),
                        url: plan.python.url.clone(),
                        sha256: plan.python.sha256.clone(),
                        bytes: plan.python.bytes,
                        top_level: plan.python.top_level.clone(),
                    })
            };
            let st_cb = self.clone();
            let on_progress = move |pct: f32, detail: &str| {
                {
                    let mut s = st_cb.state.lock().unwrap();
                    s.phase = EnvPhase::Installing {
                        detail: detail.to_string(), progress: Some(pct),
                    };
                }
                st_cb.bump();
            };
            if let Err(e) = download_runtime(&entry, on_progress).await {
                let mut s = self.state.lock().unwrap();
                s.phase = EnvPhase::Failed(format!("运行环境安装失败：{e}"));
                return;
            }
        }

        // 依赖
        let python = runtime_env::python_path().expect("运行时已装");
        let req_file = if exact { runtime_env::LOCK_NAME } else { runtime_env::REQUIREMENTS_NAME };
        let req_path = paths::backend_root().join(req_file);
        if !req_path.exists() {
            let mut s = self.state.lock().unwrap();
            s.phase = EnvPhase::Failed(format!("包内缺少依赖清单（backend\\{req_file}）"));
            return;
        }
        let req = paths::backend_root().join(req_file);
        {
            let mut s = self.state.lock().unwrap();
            s.phase = EnvPhase::Installing { detail: "正在安装依赖…".into(), progress: Some(0.95) };
        }
        self.bump();
        let st_deps = self.clone();
        let deps_cb = move |pct: f32, detail: &str| {
            {
                let mut s = st_deps.state.lock().unwrap();
                s.phase = EnvPhase::Installing { detail: detail.to_string(), progress: Some(pct) };
            }
            st_deps.bump();
        };
        if let Err(e) = install_deps(&python, &req, exact, deps_cb).await {
            let mut s = self.state.lock().unwrap();
            s.phase = EnvPhase::Failed(format!("运行环境安装失败：{e}"));
            return;
        }

        // 导入探针
        {
            let mut s = self.state.lock().unwrap();
            s.phase = EnvPhase::Installing { detail: "正在验证依赖…".into(), progress: Some(0.99) };
        }
        self.bump();
        if let Err(e) = verify_imports(&python).await {
            let mut s = self.state.lock().unwrap();
            s.phase = EnvPhase::Failed(format!("运行环境安装失败：{e}"));
            return;
        }

        self.check().await;
    }
}

// -------- 运行时发现与下载 --------

async fn discover_latest_runtime(minimum: &str) -> Option<RuntimePlanEntrySafe> {
    // 简化版：查询 python-build-standalone 的 latest release 302 重定向拿 tag
    let client = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::limited(1))
        .timeout(std::time::Duration::from_secs(10))
        .build().ok()?;
    let resp = client.get("https://github.com/astral-sh/python-build-standalone/releases/latest").send().await.ok()?;
    let location = resp.headers().get("location")?.to_str().ok()?;
    let tag = location.trim_end_matches('/').rsplit('/').next()?;
    if tag == "latest" { return None; }

    // 取 SHA256SUMS
    let sums_url = format!("https://github.com/astral-sh/python-build-standalone/releases/download/{tag}/SHA256SUMS");
    let sums_text = client.get(&sums_url).send().await.ok()?.text().await.ok()?;
    let platform = if cfg!(target_os = "windows") && cfg!(target_pointer_width = "64") { "x86_64-pc-windows-msvc" } else { return None };
    let minor = minimum.split('.').take(2).collect::<Vec<_>>().join(".");
    let mut best: Option<(String, String, String)> = None; // (version, sha, asset)
    for line in sums_text.lines() {
        let parts: Vec<&str> = line.split_whitespace().collect();
        if parts.len() != 2 { continue; }
        let sha = parts[0];
        let asset = parts[1];
        // 资产名：cpython-<ver>+<hash>-<platform>-install_only.tar.gz
        let Some(rest) = asset.strip_prefix("cpython-") else { continue };
        let ver_seg = rest.split('+').next().unwrap_or("");
        if !ver_seg.starts_with(&minor) { continue; }
        if !asset.ends_with(&format!("-{platform}-install_only.tar.gz")) { continue; }
        if let Some((bv, _, _)) = &best {
            if cmp_version(ver_seg, bv) <= 0 { continue; }
        }
        best = Some((ver_seg.to_string(), sha.to_string(), asset.to_string()));
    }
    let (version, sha, asset) = best?;
    if cmp_version(&version, minimum) < 0 { return None; }
    let url = format!("https://github.com/astral-sh/python-build-standalone/releases/download/{tag}/{asset}");
    let bytes = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(10))
        .build().ok()?
        .head(&url).send().await.ok()?
        .headers().get(reqwest::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.parse::<i64>().ok())
        .unwrap_or(0);
    Some(RuntimePlanEntrySafe { version, url, sha256: sha, bytes, top_level: "python".into() })
}

async fn download_runtime(
    entry: &RuntimePlanEntrySafe,
    on_progress: impl Fn(f32, &str) + Send + Sync,
) -> Result<(), String> {
    use sha2::{Digest, Sha256};
    let client = reqwest::Client::builder().build().map_err(|e| e.to_string())?;
    let tmp = std::env::temp_dir().join(format!("xtrader-runtime-{}", uuid_ish()));
    std::fs::create_dir_all(&tmp).map_err(|e| e.to_string())?;
    let archive = tmp.join("runtime.zip");
    let mut resp = client.get(&entry.url).send().await.map_err(|e| e.to_string())?;
    if !resp.status().is_success() {
        return Err(format!("下载运行时失败，HTTP {}", resp.status()));
    }
    let total = resp.content_length().unwrap_or(entry.bytes as u64) as f32;
    let mut file = std::fs::File::create(&archive).map_err(|e| e.to_string())?;
    use futures::StreamExt;
    let mut stream = resp.bytes_stream();
    let mut received = 0u64;
    let mut last_pct = -1.0f32;
    while let Some(chunk) = stream.next().await {
        let chunk = chunk.map_err(|e| e.to_string())?;
        std::io::Write::write_all(&mut file, &chunk).map_err(|e| e.to_string())?;
        received += chunk.len() as u64;
        if total > 0.0 {
            // 下载阶段占 0-85%；每次约 1% 上报一次，更新平滑但不刷爆。
            let pct = ((received as f64 / total as f64) * 85.0).min(85.0) as f32;
            if pct - last_pct >= 1.0 {
                last_pct = pct;
                on_progress(pct / 100.0, &format!("正在下载运行时（{:.1} / {:.1} MB）",
                    received as f64 / 1_048_576.0, total as f64 / 1_048_576.0));
            }
        }
    }
    use std::io::Write;
    file.flush().map_err(|e| e.to_string())?;

    let actual = {
        let mut f = std::fs::File::open(&archive).map_err(|e| e.to_string())?;
        let mut hasher = Sha256::new();
        std::io::copy(&mut f, &mut hasher).map_err(|e| e.to_string())?;
        hex::encode(hasher.finalize())
    };
    if !actual.eq_ignore_ascii_case(&entry.sha256) {
        return Err("下载文件校验失败（sha256 不匹配），请重试或检查网络".into());
    }

    on_progress(0.88, "正在解压运行时…");
    // install_only 包是 tar.gz，顶层是 python/；直接解压到最终目录（不经过
    // tmp→rename：Windows 上把目录 rename 到另一个已存在目录旁容易只留下一部分，
    // 曾导致解压后 DLLs 少了 20 多个文件、pip 报 ModuleNotFoundError）。
    let target = runtime_env::runtime_directory_for(&entry.version);
    if target.exists() {
        std::fs::remove_dir_all(&target).map_err(|e| e.to_string())?;
    }
    std::fs::create_dir_all(&target).map_err(|e| e.to_string())?;
    {
        let file = std::fs::File::open(&archive).map_err(|e| e.to_string())?;
        let decoder = flate2::read::GzDecoder::new(file);
        let mut archive_tar = tar::Archive::new(decoder);
        let mut count = 0usize;
        const EXTRACT_START: f32 = 0.85;
        const EXTRACT_SPAN: f32 = 0.10;
        // 只解出 python/ 子树，避免 tar 里的绝对路径/越界路径。
        for entry in archive_tar.entries().map_err(|e| e.to_string())? {
            let mut entry = entry.map_err(|e| e.to_string())?;
            let path = entry.path().map_err(|e| e.to_string())?.into_owned();
            let relative = match path.strip_prefix("python") {
                Ok(r) => r.to_path_buf(),
                Err(_) => continue,
            };
            if relative.as_os_str().is_empty() {
                continue;
            }
            let out = target.join(&relative);
            if let Some(parent) = out.parent() {
                std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
            }
            entry.unpack(&out).map_err(|e| e.to_string())?;
            count += 1;
            if count % 200 == 0 {
                // 解压总条目约 3000+，用 4000 作预估分母，平滑推进到 95%
                let frac = (count as f32 / 4000.0).min(1.0);
                on_progress(EXTRACT_START + EXTRACT_SPAN * frac, "正在解压运行时…");
            }
        }
        if count < 100 {
            return Err(format!("解压运行时失败：只解出 {count} 个文件，安装包可能损坏"));
        }
    }
    on_progress(0.95, "正在整理运行时…");

    // 浮动链接：仅在不存在时补建（Windows 目录 junction / Unix 符号链接）。
    let link = runtime_env::floating_link();
    if !link.exists() && !link.is_symlink() {
        #[cfg(windows)]
        {
            let _ = std::os::windows::fs::symlink_dir(&target, &link);
        }
        #[cfg(unix)]
        {
            let _ = std::os::unix::fs::symlink(&target, &link);
        }
    }
    let _ = std::fs::remove_dir_all(&tmp);
    Ok(())
}

// -------- pip --------

async fn missing_packages(python: &PathBuf, requirements: &std::path::Path) -> Result<Vec<(String, String, i64)>, String> {
    let report = std::env::temp_dir().join(format!("xtrader-dep-{}.json", uuid_ish()));
    let pip_args = vec!["install".to_string(), "--dry-run".to_string(), "--no-deps".to_string(),
        "--report".to_string(), report.to_str().unwrap().to_string(),
        "--disable-pip-version-check".to_string(), "--index-url".to_string(), PYPI_INDEX.to_string(),
        "-r".to_string(), requirements.to_str().unwrap().to_string()];
    let (code, stderr) = run_pip(python, &pip_args).await;
    if !stderr.is_empty() && !report.exists() {
        return Err("依赖检测报告缺失，pip 可能未正常运行".into());
    }
    let text = std::fs::read_to_string(&report).map_err(|e| e.to_string())?;
    let val: Value = serde_json::from_str(&text).map_err(|e| e.to_string())?;
    let install = val.get("install").and_then(Value::as_array).cloned().unwrap_or_default();
    let names: Vec<(String, String, i64)> = install.iter().filter_map(|item| {
        item.get("metadata").and_then(|m| m.get("name")).and_then(Value::as_str)
            .map(|n| (n.to_string(), "".into(), 1_500_000))
    }).collect();
    let _ = code;
    let _ = std::fs::remove_file(report);
    Ok(names)
}

async fn install_deps(
    python: &PathBuf,
    requirements: &std::path::Path,
    exact: bool,
    on_progress: impl Fn(f32, &str) + Send + Sync + 'static,
) -> Result<(), String> {
    let mut args = vec!["install".to_string(), "--user".to_string(), "--break-system-packages".to_string(),
        "--no-deps".to_string(), "--disable-pip-version-check".to_string(), "--progress-bar".to_string(), "off".to_string(),
        "--no-warn-script-location".to_string(), "--index-url".to_string(), PYPI_INDEX.to_string(),
        "-r".to_string(), requirements.to_str().unwrap().to_string()];
    // 注意：不要用 --force-reinstall。Windows 上 site-packages 里的 DLL
    // （如 numpy.libs/libscipy_openblas*.dll）常被已运行的 Python 进程占用，
    // 强制重装会 WinError 5 拒绝访问。精确版清单里已装且版本匹配的包 pip 会
    // 自然跳过；只需 --upgrade 补齐全新的即可。
    args.insert(1, "--upgrade".to_string());
    // pip 输出逐行解析：用「Collecting / Installing / Successfully」推进进度（95%→99%）
    let total_hint = 48.0f32;
    let done = std::sync::atomic::AtomicUsize::new(0);
    let on_progress = std::sync::Arc::new(on_progress);
    let cb = on_progress.clone();
    let (code, stderr) = run_pip_stream(python, &args, move |line| {
        let trimmed = line.trim();
        if trimmed.starts_with("Collecting ") {
            let name = trimmed.trim_start_matches("Collecting ").split_whitespace().next().unwrap_or("");
            let n = done.fetch_add(1, std::sync::atomic::Ordering::Relaxed) + 1;
            let pct = 0.95 + (n as f32 / total_hint).min(1.0) * 0.04;
            cb(pct.min(0.99), &format!("正在安装依赖：{name}"));
        } else if trimmed.contains("Installing collected packages") {
            cb(0.98, "正在安装依赖…");
        } else if trimmed.starts_with("Successfully installed") {
            cb(0.99, "依赖安装完成");
        }
    }).await;
    if code != 0 {
        return Err(format!("pip 退出码 {code}\n{stderr}"));
    }
    Ok(())
}

/// 逐行读取 pip 输出的版本（stdout+stderr 合并流向回调），返回 (退出码, stderr 全文)。
async fn run_pip_stream(
    python: &PathBuf,
    args: &[String],
    mut on_line: impl FnMut(&str) + Send + 'static,
) -> (i32, String) {
    let mut full = vec!["-m".to_string(), "pip".to_string()];
    full.extend_from_slice(args);
    let mut cmd = tokio::process::Command::new(python);
    cmd.args(&full).stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::piped());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    let mut child = match cmd.spawn() {
        Err(e) => return (-1, format!("启动解释器失败: {e}")),
        Ok(c) => c,
    };
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();
    let (tx, mut rx) = tokio::sync::mpsc::channel::<String>(128);
    if let Some(out) = stdout {
        let tx = tx.clone();
        tokio::spawn(async move {
            use tokio::io::AsyncBufReadExt;
            let mut lines = tokio::io::BufReader::new(out).lines();
            while let Ok(Some(line)) = lines.next_line().await { let _ = tx.send(line).await; }
        });
    }
    let mut stderr_buf = String::new();
    if let Some(err) = stderr {
        let tx = tx.clone();
        tokio::spawn(async move {
            use tokio::io::AsyncBufReadExt;
            let mut lines = tokio::io::BufReader::new(err).lines();
            while let Ok(Some(line)) = lines.next_line().await { let _ = tx.send(line).await; }
        });
    }
    drop(tx);
    while let Some(line) = rx.recv().await {
        on_line(&line);
        stderr_buf.push_str(&line);
        stderr_buf.push('\n');
    }
    let code = child.wait().await.map(|s| s.code().unwrap_or(-1)).unwrap_or(-1);
    (code, stderr_buf)
}

async fn verify_imports(python: &PathBuf) -> Result<(), String> {
    let code = paths::backend_root().join("code");
    if !code.exists() {
        return Err("包内缺少后端源码（backend\\code）".into());
    }
    // 关键：验证完立即 os._exit(0)。tqsdk 会启动后台线程，普通 return 会让进程
    // 滞留数秒甚至不退，占用 numpy/*.pyd，导致随后 pip 安装/重装 WinError 5。
    let script = "import sys, os\nsys.path.insert(0, sys.argv[1])\nfrom src import entry as app_entry\napp_entry.install_scipy_stub()\nimport src.backend.__main__\nimport tqsdk\nassert 'scipy' in sys.modules\nprint('ok', flush=True)\nos._exit(0)";
    let (code, output) = run_python_probe(python, &code, script).await;
    if code != 0 {
        return Err(format!("依赖安装完成但后端无法导入，最新版可能与当前应用不兼容。建议改用「安装已验证版本」。\n{}", truncate(&output, 600)));
    }
    Ok(())
}

async fn run_pip(python: &PathBuf, args: &[String]) -> (i32, String) {
    let mut full = vec!["-m".to_string(), "pip".to_string()];
    full.extend_from_slice(args);
    run_python(python, &full, false).await
}

async fn run_python_probe(python: &PathBuf, code_arg: &std::path::Path, script: &str) -> (i32, String) {
    let script_path = std::env::temp_dir().join(format!("xtrader-probe-{}.py", uuid_ish()));
    let _ = std::fs::write(&script_path, script);
    let (code, out) = run_python(python, &["-E".to_string(), "-X".to_string(), "utf8".to_string(), script_path.to_str().unwrap().to_string(), code_arg.to_str().unwrap().to_string()], true).await;
    let _ = std::fs::remove_file(script_path);
    (code, out)
}

async fn run_python(python: &PathBuf, args: &[String], capture: bool) -> (i32, String) {
    use tokio::io::AsyncReadExt;
    let mut cmd = tokio::process::Command::new(python);
    cmd.args(args).stdin(std::process::Stdio::null());
    if capture {
        cmd.stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::piped());
    } else {
        cmd.stdout(std::process::Stdio::null()).stderr(std::process::Stdio::piped());
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    let mut child = cmd.spawn();
    match child {
        Err(e) => return (-1, format!("启动解释器失败: {e}")),
        Ok(mut child) => {
            let out_handle = child.stdout.take();
            let err_handle = child.stderr.take();
            let (tx, mut rx) = tokio::sync::mpsc::channel::<String>(64);
            if let Some(out) = out_handle {
                let tx = tx.clone();
                tokio::spawn(async move { let _ = read_lines(out, tx); });
            }
            if let Some(err) = err_handle {
                let tx = tx.clone();
                tokio::spawn(async move { let _ = read_lines(err, tx); });
            }
            // 必须 drop 原始 tx：否则 rx.recv() 在读取任务结束后仍等不到 None，
            // capture 分支会永久挂起，界面停在旧的错误信息。
            drop(tx);
            let mut output = String::new();
            while let Some(line) = rx.recv().await {
                output.push_str(&line);
                output.push('\n');
            }
            let code = child.wait().await.map(|s| s.code().unwrap_or(-1)).unwrap_or(-1);
            (code, output)
        }
    }
}

async fn read_lines<R: tokio::io::AsyncRead + Unpin>(mut reader: R, tx: tokio::sync::mpsc::Sender<String>) {
    use tokio::io::AsyncReadExt;
    let mut buf = vec![0u8; 8192];
    loop {
        match reader.read(&mut buf).await {
            Ok(0) | Err(_) => break,
            Ok(n) => {
                let text = String::from_utf8_lossy(&buf[..n]);
                let _ = tx.send(text.to_string()).await;
            }
        }
    }
}

fn truncate(s: &str, n: usize) -> String {
    if s.len() <= n { s.to_string() } else { s[s.len()-n..].to_string() }
}

// -------- 版本与名规范化 --------

fn canonical_name(name: &str) -> String {
    let mut out = String::new();
    let mut last_sep = false;
    for ch in name.to_lowercase().chars() {
        if ch == '-' || ch == '_' || ch == '.' {
            if !last_sep { out.push('-'); }
            last_sep = true;
        } else {
            out.push(ch);
            last_sep = false;
        }
    }
    out
}

fn cmp_version(a: &str, b: &str) -> i32 {
    let sa = a.split('.');
    let sb = b.split('.');
    let sb: Vec<&str> = sb.collect();
    let sa: Vec<&str> = sa.collect();
    let n = sa.len().max(sb.len());
    for i in 0..n {
        let va = sa.get(i).copied().unwrap_or("");
        let vb = sb.get(i).copied().unwrap_or("");
        let ha = va.parse::<i64>().is_ok();
        let hb = vb.parse::<i64>().is_ok();
        if ha && hb {
            let ia: i64 = va.parse().unwrap_or(0);
            let ib: i64 = vb.parse().unwrap_or(0);
            if ia != ib { return if ia < ib { -1 } else { 1 }; }
        } else if ha || hb {
            return if ha { 1 } else { -1 };
        } else if va != vb {
            return if va < vb { -1 } else { 1 };
        }
    }
    0
}

fn load_requirements() -> Vec<(String, String, String, String, String)> {
    let path = paths::backend_root().join(runtime_env::REQUIREMENTS_NAME);
    let Ok(text) = std::fs::read_to_string(&path) else { return vec![] };
    let mut out = vec![];
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') { continue; }
        let mut it = line.splitn(2, char::is_whitespace);
        let name = it.next().unwrap_or("").to_string();
        let spec = it.next().unwrap_or("").to_string();
        let (lower, upper, exact) = parse_spec(&spec);
        out.push((canonical_name(&name), spec, lower, upper, exact));
    }
    out
}

fn parse_spec(s: &str) -> (String, String, String) {
    let mut lower = String::new();
    let mut upper = String::new();
    let mut exact = String::new();
    let b = s.as_bytes();
    let mut i = 0;
    while i < b.len() {
        let c = b[i];
        if c == b'>' {
            let start = if i + 1 < b.len() && b[i + 1] == b'=' { i + 2 } else { i + 1 };
            if c == b'>' { lower = after_eq(s, start); }
            i = start;
        } else if c == b'<' {
            let start = if i + 1 < b.len() && b[i + 1] == b'=' { i + 2 } else { i + 1 };
            upper = after_eq(s, start);
            i = start;
        } else if c == b'=' || c == b'~' {
            exact = after_eq(s, i + 1);
            i += 1;
        } else {
            i += 1;
        }
    }
    (lower, upper, exact)
}
fn after_eq(s: &str, i: usize) -> String {
    s[i..].split(',').next().unwrap_or("").trim().to_string()
}

fn scan_installed() -> Vec<(String, String)> {
    let site = runtime_env::user_site_root();
    let mut out = vec![];
    let Ok(entries) = std::fs::read_dir(&site) else { return out };
    for e in entries.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if name.ends_with(".dist-info") {
            let dir = name.strip_suffix(".dist-info").unwrap().to_string();
            let meta = std::fs::read_to_string(e.path().join("METADATA")).ok();
            if let Some(text) = meta {
                for line in text.lines() {
                    if line.starts_with("Version:") {
                        let ver = line["Version:".len()..].trim().to_string();
                        out.push((dir, ver));
                        break;
                    }
                }
            }
        }
    }
    out
}

fn uuid_ish() -> String {
    use std::time::{SystemTime, UNIX_EPOCH};
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNT: AtomicU64 = AtomicU64::new(0);
    let n = COUNT.fetch_add(1, Ordering::Relaxed);
    let t = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    format!("{:x}{:x}", t, n)
}
