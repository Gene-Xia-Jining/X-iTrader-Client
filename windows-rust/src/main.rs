//! iTrader Windows 壳（Rust + GPUI Kit）。
//! 职责：后端进程管理 + RPC 通信 + 界面，不含交易逻辑。

// Windows 下用 GUI 子系统：双击不弹黑色控制台窗口；启动日志写文件而非 stdout。
#![cfg_attr(windows, windows_subsystem = "windows")]

mod app_state;
mod backend;
mod env_installer;
mod models;
mod paths;
mod platform;
mod prefs;
mod rpc;
mod runtime_env;
mod theme;
mod top_bar_order;
mod ui;
mod ui_state;

fn main() {
    // GPUI 在 Windows 默认走 D3D11 + DirectComposition 呈现，在虚拟 GPU（如
    // Parallels VM）等场景偶发设备丢失，GPUI 内部直接 panic 导致进程 abort
    // （0xc000009a，崩溃落盘 shell-crash.log 记为 "Device lost"）。这里在
    // GPUI 初始化前强制关掉 DirectComposition、改走传统 swap chain，规避该
    // 崩溃；对本项目纯色 GPUI 控件界面无视觉影响。需在 application() 之前设，
    // GPUI 在 WindowsPlatform::new() 时才读取该变量。
    #[cfg(windows)]
    unsafe {
        std::env::set_var("GPUI_DISABLE_DIRECT_COMPOSITION", "1");
    }

    // GUI 子系统下没有控制台，panic 默认写到 stderr 会直接消失；
    // 落到数据根日志，便于闪退时定位（原 WinUI 壳同样有 shell-crash.log）。
    #[cfg(windows)]
    {
        std::panic::set_hook(Box::new(|info| {
            let msg = format!("[{}] {}\n", local_time(), info);
            let path = crate::paths::shell_crash_log();
            if let Some(parent) = path.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            use std::io::Write;
            if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
                let _ = f.write_all(msg.as_bytes());
            }
        }));
    }

    // 单实例保护：同机只允许一个壳 + 一个后端。
    let _guard = match platform::single_instance::acquire() {
        Some(guard) => guard,
        None => return, // 已有实例：对方已被唤到前台，本进程退出
    };

    // AppState / RpcClient / 环境安装器内部用 tokio::spawn 跑后台任务，
    // 而 GPUI 的 application().run() 使用自己的执行器，不会建立 Tokio runtime。
    // 这里建一个多线程 runtime 并 enter()，让本线程后续所有 tokio::spawn
    // 都有 runtime 上下文，否则启动即 panic（"there is no reactor running"）。
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .expect("创建 Tokio runtime 失败");
    let _rt_guard = runtime.enter();

    let app_state = app_state::AppState::new();
    app_state.start();

    gpui_kit::application()
        // 必须用全量图标目录：默认 Assets 只含组件自带图标，入口/顶栏用到的
        // Wallet/Coins/Table/UserRound/CircleDot/Power/List/Activity/Server/Terminal 等
        // 都不在其中，SVG 加载失败会静默不显示（图标空白）。
        .with_assets(gpui_kit::assets::AllAssets)
        .run(move |cx| {
            gpui_kit::init(cx);
            ui::main_window::MainWindow::open(app_state, cx);
        });
}

fn local_time() -> String {
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let (h, m, sec) = ((secs / 3600) % 24, (secs / 60) % 60, secs % 60);
    format!("{h:02}:{m:02}:{sec:02}")
}
