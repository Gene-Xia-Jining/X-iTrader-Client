//! 主窗口：逐像素对齐 MainWindow.xaml。
//! 顶栏三区（padding 16,10 / 上下发丝线）、导航、状态栏、环境遮罩。
//! 去毛玻璃：骨架一律不透明实色。交互通过 Div.id + on_click。

use gpui_kit::prelude::*;
use gpui_kit::assets::IconName;
use gpui_kit::{div, px, App, Bounds, Context, Hsla, IntoElement, SharedString, StatefulInteractiveElement, Window, WindowControlArea, WindowOptions};

use crate::app_state::{AppState, ConnState, UpdatePhase};
use crate::env_installer::EnvPhase;
use crate::theme::Palette;
use crate::top_bar_order::{TopBarOrder, TopBarZone};
use crate::ui::icons as ic;
use crate::ui::metrics::*;

use super::inputs::Inputs;
use super::pages::{self, Page};

pub struct MainWindow {
    state: AppState,
    order: TopBarOrder,
    last_revision: u64,
    /// 视图持有的输入框（含 IME 的 InputState Entity）
    pub inputs: Inputs,
    /// K线交互状态
    pub candle_width: f64,
    pub end_offset: usize,
    pub crosshair: Option<(f32, f32)>,
    pub anchor_index: usize,
    /// 顶栏拖拽：正在拖动的 key 与目标区域
    pub dragging_key: Option<String>,
    pub drag_zone: Option<TopBarZone>,
}

impl MainWindow {
    /// 拖动结束：把 key 落到目标区（简化为追加到该区尾部），保存存档。
    fn finish_topbar_drag(&mut self) {
        if let (Some(key), Some(zone)) = (self.dragging_key.take(), self.drag_zone.take()) {
            let visible = self.order.visible_in(zone);
            self.order.move_item(&key, zone, visible.len(), &visible);
            self.order.save();
        }
    }
    fn finish_topbar_drag_and_refresh(&mut self, window: &mut Window) {
        self.finish_topbar_drag();
        window.refresh();
    }
}

impl MainWindow {
    pub fn new(state: AppState, window: &mut Window, cx: &mut App) -> Self {
        let inputs = Inputs::new(window, cx, &state);
        Self {
            state, order: TopBarOrder::load(), last_revision: 0, inputs,
            candle_width: 4.343, end_offset: 0, crosshair: None, anchor_index: 0,
            dragging_key: None, drag_zone: None,
        }
    }

    pub fn open(state: AppState, cx: &mut App) {
        gpui_kit::open_window(
            WindowOptions {
                // 默认最大化打开；Bounds 作为用户手动还原时的尺寸。
                window_bounds: Some(gpui_kit::WindowBounds::Maximized(Bounds::centered(
                    None, gpui_kit::size(px(1080.), px(780.)), cx,
                ))),
                window_min_size: Some(gpui_kit::Size { width: px(900.), height: px(600.) }),
                // 隐藏系统标题栏：窗控改成自绘的「退出·最小化·全屏」三枚药丸，
                // 与 mac 壳一致。窗口拖动/边缘缩放由 GPUI 的命中测试接管。
                titlebar: Some(gpui_kit::TitlebarOptions {
                    appears_transparent: true,
                    ..Default::default()
                }),
                ..Default::default()
            },
            cx,
            move |window, cx| {
                let entity = cx.new(|cx| MainWindow::new(state.clone(), window, cx));
                // AppState/环境安装的变更发生在 GPUI 事件循环之外，render 不会自动重跑。
                // 每 250ms 比对 revision，变化就 notify 触发重绘。
                let view = entity.clone();
                let observed_rev = view.read(cx).state.revision();
                window.spawn(cx, async move |cx| {
                    let mut last = observed_rev;
                    loop {
                        tokio::time::sleep(std::time::Duration::from_millis(250)).await;
                        let rev = view.update(cx, |v, _cx| v.state.revision());
                        if rev != last {
                            last = rev;
                            view.update(cx, |_, cx| cx.notify());
                        }
                    }
                }).detach();
                entity
            },
        ).detach_and_log_err(cx);
    }

    fn palette(&self) -> Palette { Palette::for_dark(self.state.is_dark()) }

    /// 顶栏普通按钮（App.xaml TopBarButtonStyle：高32 圆角4 Padding 11,5 字号14）。
    fn top_button(&self, id: &'static str, icon: IconName, text: SharedString, fg: Hsla,
                  on_click: impl Fn(&mut Window, &mut App) + 'static) -> impl IntoElement {
        div().id(id)
            .min_h(px_v(TOPBAR_BUTTON_MIN_H)).px(px_v(TOPBAR_BUTTON_PAD_X)).py(px_v(TOPBAR_BUTTON_PAD_Y))
            .rounded(px_v(TOPBAR_BUTTON_CORNER))
            .flex().items_center().gap(px(6.))
            .text_size(px_v(FS_14)).text_color(fg)
            .on_click(move |_e, w, cx| on_click(w, cx))
            .child(ic::topbar(icon, fg)).child(text)
    }

    /// 窗控药丸（对应 mac BarPill：实心圆点 + 文字，高32，圆点取红黄绿灯色）。
    /// 不设 window_control_area：三个动作由 GPUI 窗口 API 完成，避免被系统当成拖窗命中。
    fn window_pill(&self, id: &'static str, text: &'static str, color: Hsla,
                   on_click: impl Fn(&mut Window, &mut App) + 'static) -> impl IntoElement {
        div().id(id)
            .min_h(px_v(TOPBAR_BUTTON_MIN_H)).px(px(13.)).py(px_v(TOPBAR_BUTTON_PAD_Y))
            .rounded_full()
            .flex().items_center().gap(px(6.))
            .text_size(px_v(FS_12))
            .on_click(move |_e, w, cx| on_click(w, cx))
            // mac 用 systemImage circle.fill；lucide 的 Circle 是空心的，这里直接画实心圆点。
            .child(div().w(px(10.)).h(px(10.)).rounded_full().bg(color))
            .child(div().text_color(self.palette().ink).child(text))
    }

    /// 胶囊（高36 圆角18 描边1 发丝），可点。
    fn pill(&self, id: &'static str, child: impl IntoElement, border: Hsla, bg: Hsla,
            on_click: impl Fn(&mut Window, &mut App) + 'static) -> impl IntoElement {
        div().id(id)
            .min_h(px_v(CAPSULE_MIN_H)).rounded(px_v(CAPSULE_CORNER))
            .border_1().border_color(border).bg(bg)
            .flex().items_center().justify_center()
            .on_click(move |_e, w, cx| on_click(w, cx))
            .child(child)
    }

    fn top_bar_item(&self, key: &str, p: &Palette) -> gpui_kit::AnyElement {
        let state = self.state.clone();
        match key {
            "quit" => {
                let st = state.clone();
                self.window_pill("tb-quit", "退出", crate::theme::traffic_red(),
                    move |w, _cx| { st.shutdown(); w.remove_window(); })
                    .into_any_element()
            }
            "minimize" => self.window_pill("tb-minimize", "最小化", crate::theme::traffic_yellow(),
                |w, _cx| w.minimize_window()).into_any_element(),
            "zoom" => self.window_pill("tb-zoom", "全屏", crate::theme::traffic_green(),
                |w, _cx| w.zoom_window()).into_any_element(),
            "more" => {
                let dim = p.dim;
                let st = state.clone();
                self.pill("tb-more", div().w(px(36.)).h(px(36.)).flex().items_center().justify_center()
                    .text_size(px_v(FS_12)).text_color(dim).child(ic::topbar(ic::IC_MORE, dim)),
                    p.hairline, p.canvas, move |w, _cx| {
                        st.ui.update(|s| s.more_menu_open = !s.more_menu_open);
                        w.refresh();
                    })
                    .into_any_element()
            }
            "sim" => self.nav_pill(Page::Simulation, p).into_any_element(),
            "live" => self.nav_pill(Page::Live, p).into_any_element(),
            // 系统日志已收进「⋯」菜单，不再显示药丸（旧档遗留的隐藏键，
            // 保留 case 以免旧存档解码失败）
            "log" => div().into_any_element(),
            "autoTrade" => {
                let (label, fg) = self.auto_trade_info(p);
                let st = state.clone();
                let inner = div().px(px(18.)).flex().items_center().gap(px(6.))
                    .text_size(px_v(FS_12)).text_color(fg)
                    .child(ic::topbar(ic::IC_AUTO_TRADE, fg)).child(label);
                self.pill("tb-autotrade", inner, p.hairline, p.canvas,
                    move |w, _cx| {
                        let on = st.with_data(|d| d.engine.auto_trade);
                        st.set_auto_trade(!on);
                        w.refresh();
                    }).into_any_element()
            }
            "server" => {
                let label = SharedString::from(self.with_conn_label());
                let dim = p.dim;
                let inner = div().px(px(22.)).flex().items_center()
                    .text_size(px_v(FS_12)).text_color(dim).child(label);
                self.pill("tb-server", inner, p.hairline, p.canvas, |_w, _cx| {}).into_any_element()
            }
            "theme" => {
                let label: SharedString = if self.state.is_dark() { "深色".into() } else { "浅色".into() };
                let icon = if self.state.is_dark() { ic::IC_THEME_MOON } else { ic::IC_THEME_SUN };
                let st = state.clone();
                self.top_button("tb-theme", icon, label, p.dim,
                    move |w, _cx| { st.toggle_theme(); w.refresh(); })
                    .into_any_element()
            }
            "version" => {
                let label = SharedString::from(self.with_version_label());
                let dim = p.dim;
                let inner = div().px(px(14.)).flex().items_center().gap(px(6.))
                    .text_size(px_v(FS_12)).text_color(dim)
                    .child(label)
                    .when(self.state.with_data(|d| d.update_phase.badge_visible()), |el| {
                        el.child(div().w(px(7.)).h(px(7.)).rounded(px(4.)).bg(p.danger))
                    });
                let st = state.clone();
                self.pill("tb-version", inner, p.hairline, p.canvas,
                    move |w, _cx| { st.check_update(); w.refresh(); })
                    .into_any_element()
            }
            _ => div().into_any_element(),
        }
    }

    /// 导航项（App.xaml SidebarNavItemStyle：高32 圆角16 Padding 13,0 字号12）。
    fn nav_pill(&self, target: Page, p: &Palette) -> impl IntoElement {
        let (label, active) = (pages::page_label(target), self.page() == target);
        let fg = if active { p.primary } else { p.dim };
        let bg = if active { p.sidebar_hover } else { p.canvas };
        let st = self.state.clone();
        let page_key = match target { Page::Simulation => "sim", Page::Live => "live", Page::Log => "log", _ => "sim" };
        div().id(format!("nav-{page_key}"))
            .h(px_v(32.)).px(px(13.)).rounded(px(16.))
            .border_1().border_color(p.hairline).bg(bg)
            .flex().items_center().justify_center()
            .text_size(px_v(FS_12)).text_color(fg)
            .on_click(move |_e, w, _cx| { st.set_page(page_key); w.refresh(); })
            .child(label)
    }

    fn page(&self) -> Page {
        match self.state.page().as_str() { "live" => Page::Live, "log" => Page::Log, _ => Page::Simulation }
    }

    fn auto_trade_info(&self, p: &Palette) -> (SharedString, Hsla) {
        let (checking, auto, active) = self.state.with_data(|d| (d.start_checking, d.engine.auto_trade, d.engine.trading_active));
        if checking { ("检查中".into(), p.warning) }
        else if auto && active { ("自动交易·开".into(), p.success) }
        else { ("自动交易·关".into(), p.danger) }
    }

    fn with_conn_label(&self) -> String {
        let (online, error) = self.state.with_data(|d| (d.engine.server_online, d.engine.server_error.clone()));
        if online { "服务器：已连接".into() }
        else if error.is_empty() { "服务器：未连接".into() }
        else { format!("服务器：{error}") }
    }

    fn with_version_label(&self) -> String {
        let phase = self.state.with_data(|d| d.update_phase.clone());
        let version = self.state.with_data(|d| d.backend_version.clone());
        match phase {
            UpdatePhase::Available(_) => "发现新版本".into(),
            UpdatePhase::Checking => "检查中".into(),
            UpdatePhase::Downloading => "下载中".into(),
            UpdatePhase::Ready(_) => "更新就绪".into(),
            _ => if version.is_empty() { "-".into() } else { version },
        }
    }

    /// 状态栏（MainWindow.xaml Padding 14,0 上下1线）：左=服务器+地址，右=后端版本。
    fn status_bar(&self, p: &Palette) -> impl IntoElement {
        let (conn, version) = self.state.with_data(|d| (d.conn_state.clone(), d.backend_version.clone()));
        let conn_text = match conn {
            ConnState::Connected => "已连接", ConnState::Starting => "启动中",
            ConnState::Disconnected => "未连接", ConnState::Stopped => "已停止",
        };
        let color = if conn == ConnState::Connected { p.success } else { p.dim };
        let url = self.state.with_data(|d| d.config.server_url.clone());
        div().h(px(28.)).w_full().flex().items_center().justify_between()
            .px(px_v(STATUSBAR_PAD_X)).border_t_1().border_color(p.divider).bg(p.title_bar)
            .child(div().flex().items_center().gap(px(12.))
                .child(div().flex().items_center().gap(px(5.))
                    .child(ic::status(ic::IC_SERVER_STATUS, color))
                    .child(div().text_size(px_v(FS_12)).text_color(p.dim).child("服务器"))
                    .child(div().text_size(px_v(FS_12)).text_color(color).child(conn_text)))
                .child(div().w(px(1.)).h(px(12.)).bg(p.hairline))
                .child(div().flex().items_center().gap(px(5.))
                    .child(ic::status(ic::IC_SERVER_LINK, p.dim))
                    .child(div().text_size(px_v(FS_12)).text_color(p.dim).child(url).max_w(px(420.)).overflow_hidden())))
            .child(div().flex().items_center().gap(px(5.))
                .child(ic::status(ic::IC_VERSION_STATUS, p.dim))
                .child(div().text_size(px_v(FS_12)).text_color(p.dim).child(format!("后端 {version}"))))
    }

    fn environment_overlay(&self, p: &Palette) -> Option<impl IntoElement> {
        let phase = self.state.environment.phase();
        match phase {
            EnvPhase::Ready | EnvPhase::Idle => None,
            other => {
                let (title, detail, show_actions) = match &other {
                    EnvPhase::Checking(text) => (text.clone(), String::new(), false),
                    EnvPhase::Installing { detail, .. } => ("正在安装运行环境…".into(), detail.clone(), false),
                    EnvPhase::NeedsSetup { detail, unmet, .. } => {
                        let list = unmet.iter().map(|i| format!("{}　最低 {}　当前 {}", i.name, i.minimum,
                            if i.current.is_empty() { "未安装" } else { &i.current }))
                            .collect::<Vec<_>>().join("\n");
                        ("需要安装运行环境".into(), format!("{detail}\n{list}"), true)
                    }
                    EnvPhase::Failed(msg) => (msg.clone(), String::new(), true),
                    _ => (String::new(), String::new(), false),
                };
                // 安装阶段带进度百分比时画进度条（对齐原 WinUI 壳的 ProgressBar）
                let progress = match &other {
                    EnvPhase::Installing { progress, .. } => *progress,
                    _ => None,
                };
                let st_latest = self.state.clone();
                let st_exact = self.state.clone();
                Some(div().absolute().inset_0().bg(p.canvas).flex().items_center().justify_center()
                    .child(div().w(px(520.)).flex().flex_col().items_center().gap(px(14.))
                        .child(div().text_size(px_v(FS_17)).font_weight(gpui_kit::FontWeight::SEMIBOLD).text_color(p.ink).child("X-iTrader-Client"))
                        .child(div().text_size(px_v(FS_13)).text_color(p.ink).child(title))
                        .when(progress.is_some(), |el| {
                            let pct = progress.unwrap_or(0.0).clamp(0.0, 1.0);
                            el.child(
                                div().w(px(320.)).h(px(6.)).rounded(px(3.)).bg(p.hairline)
                                    .flex().items_start().justify_start().overflow_hidden()
                                    .when(pct > 0.0, |bar| bar.child(
                                        div().h(px(6.)).rounded(px(3.)).bg(crate::theme::progress_blue(self.state.is_dark()))
                                            .w(px(320.0 * pct))
                                    ))
                            )
                            .child(div().text_size(px_v(FS_11)).text_color(p.dim)
                                .child(format!("{}%", (pct * 100.0).round() as i32)))
                        })
                        .child(div().text_size(px_v(FS_12)).text_color(p.dim).child(detail))
                        .when(show_actions, |el| el.child(div().flex().gap(px(10.))
                            .child(div().id("env-install-latest").px(px(16.)).h(px(32.)).rounded_full().border_1().border_color(p.hairline).text_sm().text_color(p.ink)
                                .on_click(move |_e, w, _c| {
                                    let st = st_latest.clone();
                                    tokio::spawn(async move {
                                        st.environment.install_all(false).await;
                                        st.bump();
                                        // 安装完成且环境就绪：启动后端连接（否则界面永远停在未连接/遮罩）
                                        if matches!(st.environment.phase(), EnvPhase::Ready) {
                                            st.start_after_environment_ready();
                                        }
                                    });
                                    w.refresh();
                                })
                                .child("安装最新版本"))
                            .child(div().id("env-install-exact").px(px(16.)).h(px(32.)).rounded_full().border_1().border_color(p.hairline).text_sm().text_color(p.ink)
                                .on_click(move |_e, w, _c| {
                                    let st = st_exact.clone();
                                    tokio::spawn(async move {
                                        st.environment.install_all(true).await;
                                        st.bump();
                                        // 安装完成且环境就绪：启动后端连接（否则界面永远停在未连接/遮罩）
                                        if matches!(st.environment.phase(), EnvPhase::Ready) {
                                            st.start_after_environment_ready();
                                        }
                                    });
                                    w.refresh();
                                })
                                .child("安装已验证版本"))))
                    ))
            }
        }
    }
}

impl Render for MainWindow {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = self.palette();
        let revision = self.state.revision();
        if revision != self.last_revision { self.last_revision = revision; window.refresh(); }

        let mut lead = div().flex().items_center().gap(px_v(TOPBAR_GAP));
        let mut center = div().flex().items_center().gap(px_v(TOPBAR_GAP));
        let mut trailing = div().flex().items_center().gap(px_v(TOPBAR_GAP));
        let this = cx.entity();
        for key in self.order.order.clone() {
            if crate::top_bar_order::LEGACY_KEYS.contains(&key.as_str()) { continue; }
            let k = key.clone();
            let item = div().id(format!("drag-{key}"))
                .on_mouse_down(
                    gpui_kit::MouseButton::Left,
                    window.listener_for(&this, move |view: &mut Self, _e, _w, _cx| {
                        view.dragging_key = Some(k.clone());
                    }),
                )
                .child(self.top_bar_item(&key, &p));
            match self.order.zone_of(&key) {
                TopBarZone::Lead => lead = lead.child(item),
                TopBarZone::Center => center = center.child(item),
                TopBarZone::Trailing => trailing = trailing.child(item),
            }
        }
        // 三区容器：hover 记录目标区，松开落到该区
        lead = lead.on_mouse_move(window.listener_for(&this, |v: &mut Self, _e, _w, _c| {
            if v.dragging_key.is_some() { v.drag_zone = Some(TopBarZone::Lead); }
        })).on_mouse_up(gpui_kit::MouseButton::Left, window.listener_for(&this, |v: &mut Self, _e, w, _c| v.finish_topbar_drag_and_refresh(w)));
        center = center.on_mouse_move(window.listener_for(&this, |v: &mut Self, _e, _w, _c| {
            if v.dragging_key.is_some() { v.drag_zone = Some(TopBarZone::Center); }
        })).on_mouse_up(gpui_kit::MouseButton::Left, window.listener_for(&this, |v: &mut Self, _e, w, _c| v.finish_topbar_drag_and_refresh(w)));
        trailing = trailing.on_mouse_move(window.listener_for(&this, |v: &mut Self, _e, _w, _c| {
            if v.dragging_key.is_some() { v.drag_zone = Some(TopBarZone::Trailing); }
        })).on_mouse_up(gpui_kit::MouseButton::Left, window.listener_for(&this, |v: &mut Self, _e, w, _c| v.finish_topbar_drag_and_refresh(w)));

        let body = pages::render(self.page(), &self.state, &self.inputs, self.state.is_dark());
        // 系统标题栏已隐藏，顶栏空白承担拖窗：Drag 只标在两枚不含按钮的 spacer 上，
        // 不标在 lead/center/trailing 容器上，否则其 hitbox 覆盖子按钮会把点击判成拖窗。
        let drag_gap = || div().flex_1().h(px_v(TOPBAR_BUTTON_MIN_H)).window_control_area(WindowControlArea::Drag);
        div().size_full().flex().flex_col().bg(p.canvas).text_color(p.ink)
            .child(div().w_full().px(px_v(TOPBAR_PAD_X)).py(px_v(TOPBAR_PAD_Y)).bg(p.title_bar)
                .border_b_1().border_color(p.divider)
                .flex().items_center()
                .child(lead).child(drag_gap()).child(center).child(drag_gap()).child(trailing))
            .child(div().flex_1().min_h(px(0.)).w_full().child(body))
            .child(self.status_bar(&p))
            .children(self.environment_overlay(&p))
            .when(self.state.ui.with(|s| s.more_menu_open), |el| {
                el.child(super::more_menu::render(&self.state, self.state.is_dark()))
            })
    }
}
