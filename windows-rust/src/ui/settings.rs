//! 设置弹窗：三分类（通用 / 运行环境 / 应用图标），对齐 SettingsDialog.cs。
//! 宽度 720~760，左栏导航 + 右栏内容。

use gpui_kit::prelude::*;
use gpui_kit::{div, px, IntoElement};

use crate::app_state::AppState;
use crate::theme::Palette;
use crate::ui::metrics::*;
use crate::ui_state::UiState;

/// 代理说明文案（与 SettingsDialog.cs 逐字一致）。
const PROXY_HINT: &str = "仅影响天勤行情/交易连接，iTrader 服务器始终直连；直连会忽略系统代理。socks5 代理需安装 python-socks";

pub fn render(state: &AppState, inputs: &super::inputs::Inputs, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let ui = state.ui.clone();
    let tab = state.ui.with(|s| s.settings_tab);

    // 左栏导航（宽 148，Spacing 2 Margin 0,16）。
    let mut nav = div().w(px(148.)).flex().flex_col().gap(px(2.)).mt(px(16.));
    for (i, label) in ["通用", "运行环境", "应用图标"].iter().enumerate() {
        let u = ui.clone();
        let active = tab == i;
        nav = nav.child(
            div().id(format!("set-nav-{i}")).h(px(36.)).px(px(12.)).rounded(px(6.))
                .bg(if active { p.sidebar_hover } else { p.canvas })
                .flex().items_center().text_size(px_v(FS_13))
                .text_color(if active { p.primary } else { p.dim })
                .on_click(move |_e, w, _c| { u.update(|s| s.settings_tab = i); w.refresh(); })
                .child(*label),
        );
    }

    // 右栏内容
    let content: gpui_kit::AnyElement = match tab {
        0 => general_tab(state, &p).into_any_element(),
        1 => environment_tab(state, &p).into_any_element(),
        _ => app_icon_tab(&p).into_any_element(),
    };

    let ui_close = ui.clone();
    let card = div().w(px(740.)).max_h(px(760.)).mt(px(24.)).mb(px(24.))
        .border_1().border_color(p.hairline).rounded(px_v(DIALOG_CORNER)).bg(p.canvas)
        .flex().flex_col()
        .child(
            div().h(px(48.)).px(px(20.)).border_b_1().border_color(p.hairline)
                .flex().items_center().justify_between()
                .child(div().text_size(px_v(FS_16)).text_color(p.ink).child("设置"))
                .child(div().id("set-close").min_h(px(32.)).px(px(14.)).rounded(px(8.))
                    .border_1().border_color(p.hairline).flex().items_center()
                    .text_size(px_v(FS_12)).text_color(p.ink)
                    .on_click(move |_e, _w, _c| ui_close.close_dialog()).child("关闭")),
        )
        .child(div().h(px(500.)).flex().child(nav).border_r_1().border_color(p.hairline)
            .child(div().flex_1().min_h(px(0.)).p(px(20.)).overflow_hidden().child(content)));

    div().id("settings-overlay").absolute().inset_0()
        .bg(crate::theme::rgba(0x000000, if dark { 0.45 } else { 0.2 }))
        .flex().items_center().justify_center().child(card)
}

/// 通用：代理表单（Radio 直连/系统代理/自定义 + 服务器输入 + 说明）。
fn general_tab(state: &AppState, p: &Palette) -> impl IntoElement {
    let proxy = state.with_data(|d| d.config.proxy_url.clone());
    div().w(px(520.)).flex().flex_col().gap(px(14.))
        .child(div().flex().gap(px(16.))
            .child(radio("直连", true))
            .child(radio("系统代理", false))
            .child(radio("自定义", !proxy.is_empty())))
        .child(
            div().flex().items_center().gap(px(12.))
                .child(div().text_size(px_v(FS_12)).text_color(p.ink).child("代理服务器:"))
                .child(div().w(px(320.)).h(px(36.)).border_1().border_color(p.hairline).bg(p.input_bg)
                    .rounded(px(4.)).px(px(12.)).flex().items_center()
                    .text_size(px_v(FS_12)).text_color(p.dim)
                    .child(if proxy.is_empty() { "http://host:port".into() } else { proxy })),
        )
        .child(div().text_size(px_v(FS_12)).text_color(p.dim).child(PROXY_HINT))
}

fn radio(label: &'static str, selected: bool) -> impl IntoElement {
    let p = Palette::for_dark(false);
    div().id(format!("proxy-{label}")).flex().items_center().gap(px(6.))
        .text_size(px_v(FS_13)).text_color(p.ink)
        .child(div().w(px(14.)).h(px(14.)).rounded(px(7.))
            .border_1().border_color(p.primary)
            .bg(if selected { p.primary } else { p.canvas }))
        .child(label)
}

/// 运行环境：解释器与依赖清单（只读）。
fn environment_tab(state: &AppState, p: &Palette) -> impl IntoElement {
    let version = state.with_data(|d| d.backend_version.clone());
    div().flex().flex_col().gap(px(12.))
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).child("运行环境"))
        .child(div().text_size(px_v(FS_12)).text_color(p.dim).child(format!("Python 3.14.3（包外共享运行时）")))
        .child(div().text_size(px_v(FS_12)).text_color(p.dim).child(format!("后端版本：{version}")))
        .child(div().text_size(px_v(FS_12)).text_color(p.dim).child("依赖：tqsdk、pandas、numpy 等（按 requirements.txt 安装）"))
}

/// 应用图标：20 枚候选网格 + 说明。
fn app_icon_tab(p: &Palette) -> impl IntoElement {
    let ids = ["candlestick","coins","balance","moneybag","rocket","calculator","ledger","passbook",
               "trophy","key","bulb","hourglass","calendar","chartboard","creditcard","vault",
               "gavel","telescope","anchor","lighthouse"];
    let titles = ["K线","金币","天平","钱袋","火箭","计算","账簿","存折","奖杯","密钥","灵感","沙漏",
                  "日历","图表","银行卡","保险箱","锤子","望远镜","锚","灯塔"];
    let mut grid = div().flex().flex_wrap().gap(px(12.));
    for (id, title) in ids.iter().zip(titles.iter()) {
        grid = grid.child(
            div().id(format!("icon-{id}")).w(px(104.)).py(px(10.))
                .flex().flex_col().items_center().gap(px(6.))
                .border_1().border_color(p.hairline).rounded(px(8.))
                .child(div().w(px(52.)).h(px(52.)).rounded(px(8.)).bg(p.soft)
                    .flex().items_center().justify_center()
                    .text_size(px_v(FS_11)).text_color(p.dim).child("◈"))
                .child(div().text_size(px_v(FS_11)).text_color(p.ink).child(*title)),
        );
    }
    div().flex().flex_col().gap(px(12.))
        .child(div().text_size(px_v(FS_13)).font_weight(gpui_kit::FontWeight::SEMIBOLD).text_color(p.ink).child("选择应用图标"))
        .child(div().text_size(px_v(FS_12)).text_color(p.dim).child("选中后立即生效，任务栏与系统托盘同步切换。"))
        .child(grid)
}
