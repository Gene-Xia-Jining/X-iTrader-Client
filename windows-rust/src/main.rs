//! iTrader Windows 壳（Rust + GPUI Kit）。
//! 职责：后端进程管理 + RPC 通信 + 界面，不含交易逻辑。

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
    // 单实例保护：同机只允许一个壳 + 一个后端。
    let _guard = match platform::single_instance::acquire() {
        Some(guard) => guard,
        None => return, // 已有实例：对方已被唤到前台，本进程退出
    };

    let app_state = app_state::AppState::new();
    app_state.start();

    gpui_kit::application()
        .with_assets(gpui_kit::assets::Assets)
        .run(move |cx| {
            gpui_kit::init(cx);
            ui::main_window::MainWindow::open(app_state, cx);
        });
}
