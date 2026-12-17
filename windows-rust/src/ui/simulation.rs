//! 模拟交易页：逐像素对齐 SimulationPage.xaml。
//! 布局：入口工具条（左栏顶部）+ K 线图（左栏）+ 明细表（右栏 660）+
//! 7 步弹窗 + 品种弹层 + K线品种弹层 + FAQ。

use gpui_kit::prelude::*;
use gpui_kit::component::input::InputState;
use gpui_kit::assets::IconName;
use gpui_kit::{div, px, App, Hsla, IntoElement, SharedString, StatefulInteractiveElement, Window, ClickEvent};

use crate::app_state::AppState;
use crate::theme::{self, ChartPalette, Palette};
use crate::ui::icons as ic;
use crate::ui::metrics::*;
use crate::ui_state::{Dialog, UiState};

use super::kline_chart;

/// 入口项键（与 XAML Tag / mac SimEntryItem 一致）。
/// 顺序对齐 mac 默认分区：左「快速开始/常见问题」、中「账户信息/历史成交/显示交易」、右「行情品种/成交明细」。
const ENTRIES: [(&str, IconName, &str); 7] = [
    ("start", ic::IC_START, "快速开始"),
    ("faq", ic::IC_FAQ, "常见问题"),
    ("account", ic::IC_ACCOUNT, "账户信息"),
    ("trades", ic::IC_TRADES, "历史成交"),
    ("showTrade", ic::IC_SHOW_TRADE, "显示交易"),
    ("symbol", ic::IC_SYMBOL, ""),
    ("detail", ic::IC_TRADE_DETAIL, "成交明细"),
];

/// 渲染模拟页主体（不含弹窗，弹窗在 render 末尾叠加）。
pub fn render(state: &AppState, ui: &UiState, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);

    // 左栏：入口条（Row 0）+ K 线（Row 1）
    let left = div().flex().flex_col().gap(px(8.)).flex_1().min_w(px(0.))
        .child(
            div().id("entry-row").flex().flex_wrap().gap(px_v(ENTRY_ROW_GAP))
                .child(build_entry_row(state, ui, &p, dark)),
        )
        .child(
            div().id("kline-host").flex_1().min_h(px(0.)).w_full()
                .border_1().border_color(p.hairline).rounded(px_v(KLINE_CORNER))
                .child(kline_chart::render(state, ui, dark)),
        );

    // 右栏：明细表（顶对齐，底边距 12）
    let right = div().w(px_v(TRADE_DETAIL_COL_W)).mb(px_v(TRADE_DETAIL_MARGIN_BOTTOM))
        .flex().flex_col().gap(px(12.))
        .child(
            div().h(px_v(FILTER_ROW_H)).flex().items_center()
                .child(div().text_sm().text_color(p.dim).child(format!("日期：{}  ·  最新在前", ui.with(|s| s.date_range.clone())))),
        )
        .child(
            div().border_1().border_color(p.hairline).rounded(px_v(KLINE_CORNER))
                .p(px(12.)).flex().flex_col()
                .child(detail_summary(state, &p))
                .child(detail_table(state, &p)),
        );

    // 市场区：Margin 24,16,24,4，两列水平排列；在页面 flex 列中吃满剩余高度，
    // K 线图（左栏）由 kline-host 的 flex_1 填充，右栏明细按内容顶对齐。
    div().w_full().flex_1().min_h(px(0.))
        .mx(px_v(MARKET_MARGIN.0)).mt(px_v(MARKET_MARGIN.1))
        .mb(px_v(MARKET_MARGIN.3)).mr(px_v(MARKET_MARGIN.2))
        .flex().gap(px_v(MARKET_COLS_GAP))
        .child(left)
        .child(right)
}

/// 入口胶囊图标辨识色，与 mac SimEntryItem.tint / AppTheme.icon* 一一对应。
fn entry_icon_tint(key: &str, dark: bool) -> Hsla {
    match key {
        "start" => theme::icon_sim(dark),          // 绿
        "faq" => theme::icon_theme(dark),          // 金
        "account" => theme::icon_live(dark),       // 橙
        "trades" => theme::icon_log(dark),         // 紫
        "showTrade" => theme::icon_manual(dark),   // 青
        "symbol" => theme::icon_dashboard(dark),   // 蓝
        "detail" => theme::icon_design(dark),      // 靛
        _ => theme::icon_settings(dark),
    }
}

/// 入口工具条（CornerRadius=18 MinHeight=36 Padding=20,0，图标12+文字12，间距6）。
/// 对齐 mac PillStrip 的 lead/center/trailing 三区：左靠左、中居中、右靠右。
fn build_entry_row(state: &AppState, ui: &UiState, p: &Palette, dark: bool) -> impl IntoElement {
    let symbol = state.with_data(|d| d.kline_symbol.clone());
    let ui = ui.clone();
    // gpui 的 div 默认 display 非 flex；每组必须显式 flex，否则子胶囊会块级纵向堆叠。
    let mut lead = div().flex().gap(px_v(ENTRY_ROW_GAP));
    let mut center = div().flex().gap(px_v(ENTRY_ROW_GAP));
    let mut trailing = div().flex().gap(px_v(ENTRY_ROW_GAP));
    for (key, icon, label) in ENTRIES {
        // 彩色图标：对齐 mac SimEntryItem.tint —— 每项一个辨识色。
        let tint = entry_icon_tint(key, dark);
        let inner = if key == "symbol" {
            let text: SharedString = SharedString::from(symbol.clone());
            div().flex().items_center().gap(px(6.))
                .text_size(px_v(FS_12)).text_color(p.ink)
                .child(ic::entry(icon, tint)).child(text)
        } else if key == "showTrade" {
            // 显示交易开关：图标保持辨识色，文字随开关状态变色（照 mac ShowTradeCapsule）。
            let on = ui.with(|s| s.show_trade_marks);
            let fg = if on { p.primary } else { p.dim };
            div().flex().items_center().gap(px(6.))
                .text_size(px_v(FS_12)).text_color(fg)
                .child(ic::entry(icon, tint)).child(SharedString::from("显示交易"))
        } else {
            div().flex().items_center().gap(px(6.))
                .text_size(px_v(FS_12)).text_color(p.ink)
                .child(ic::entry(icon, tint)).child(SharedString::from(label))
        };
        let action: Box<dyn Fn(&ClickEvent, &mut Window, &mut App)> = match key {
            "start" => Box::new({ let ui = ui.clone(); move |_e, _w, _c| ui.set_dialog(Dialog::QuickStart) }),
            "symbol" => Box::new({ let ui = ui.clone(); move |_e, w, _c| { ui.set_dialog(Dialog::KlineSymbolPicker); w.refresh(); } }),
            "account" => Box::new({ let ui = ui.clone(); move |_e, _w, _c| ui.set_dialog(Dialog::AccountInfo) }),
            "trades" => Box::new({ let ui = ui.clone(); move |_e, _w, _c| ui.set_dialog(Dialog::Trades) }),
            "showTrade" => Box::new({ let ui = ui.clone(); move |_e, w, _c| {
                ui.update(|s| s.show_trade_marks = !s.show_trade_marks);
                w.refresh();
            }}),
            "faq" => Box::new({ let ui = ui.clone(); move |_e, _w, _c| ui.set_dialog(Dialog::Faq) }),
            "detail" => Box::new({ let ui = ui.clone(); move |_e, w, _c| {
                ui.update(|s| s.detail_revealed = !s.detail_revealed);
                w.refresh();
            }}),
            _ => Box::new(|_e, _w, _c| {}),
        };
        let capsule = div().id(format!("entry-{key}"))
            .min_h(px_v(CAPSULE_MIN_H)).px(px_v(CAPSULE_PAD_X)).rounded(px_v(CAPSULE_CORNER))
            .border_1().border_color(p.hairline).bg(p.canvas)
            .flex().items_center().justify_center()
            .on_click(move |e, w, c| action(e, w, c))
            .child(inner);
        match key {
            "start" | "faq" => lead = lead.child(capsule),
            "account" | "trades" | "showTrade" => center = center.child(capsule),
            _ => trailing = trailing.child(capsule),
        }
    }
    // 整行三区靠 justify_between 分散：lead 贴左、center 居中、trailing 贴右。
    div().w_full().flex().items_center().justify_between()
        .child(lead).child(center).child(trailing)
}

fn detail_summary(state: &AppState, p: &Palette) -> impl IntoElement {
    let profit = state.with_data(|d| d.sim_float_profit);
    div().flex().justify_between()
        .child(div().text_sm().text_color(p.dim).child("浮动盈亏"))
        .child(div().text_sm().text_color(match profit {
            Some(v) if v >= 0.0 => ChartPalette::up(),
            Some(_) => ChartPalette::down(),
            None => p.dim,
        }).child(match profit { Some(v) => format!("{:+.2}", v), None => "—".into() }))
}

fn detail_table(state: &AppState, p: &Palette) -> impl IntoElement {
    // 表头列宽对齐 mac TradeDetailTable.columns（策略70/合约60/类型44/日期84/时间88/价格56/盈亏56），
    // gpui 默认 div 非 flex 且文本按内容宽，若不固定列宽会挤在一起。
    let headers = [
        ("策略", 70.), ("合约", 60.), ("类型", 44.), ("日期", 84.),
        ("时间", 88.), ("价格", 56.), ("盈亏", 56.),
    ];
    let mut row = div().flex().gap(px(8.));
    for (label, width) in headers {
        row = row.child(div().w(px(width)).child(label));
    }
    div().flex().flex_col()
        .child(row.text_size(px_v(FS_12)).text_color(p.dim))
}

/// 7 步弹窗（DialogOverlay：#33000000 遮罩，卡片 860×700）。
pub fn quick_start_dialog(state: &AppState, ui: &UiState, inputs: &super::inputs::Inputs, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let close_ui = ui.clone();
    let card = div().w(px_v(DIALOG_W)).max_h(px_v(DIALOG_MAX_H))
        .mt(px_v(DIALOG_MARGIN_TOP)).mb(px_v(DIALOG_MARGIN_BOTTOM))
        .border_1().border_color(p.hairline).rounded(px_v(DIALOG_CORNER))
        .bg(p.canvas)
        .p(px_v(DIALOG_PAD))
        .flex().flex_col().gap(px_v(DIALOG_SPACING))
        .child(
            div().flex().justify_between()
                .child(div().text_size(px_v(DIALOG_TITLE_FS)).text_color(p.ink).child("快速开始"))
                .child(
                    div().id("qs-close").min_h(px_v(DIALOG_CLOSE_MIN_H)).px(px_v(DIALOG_CLOSE_PAD_X))
                        .rounded(px(8.)).border_1().border_color(p.hairline)
                        .flex().items_center().text_size(px_v(FS_12)).text_color(p.ink)
                        .on_click(move |_e, _w, _c| close_ui.close_dialog())
                        .child("关闭"),
                ),
        )
        .child(crate::ui::common::divider(p.divider))
        .child(quick_start_card(state, &ui, inputs, &p));
    // 遮罩 alpha 对齐 mac：深色 0.45、浅色 0.2。卡片自带实色背景，不受遮罩透明度影响。
    overlay_scrim(card, crate::theme::rgba(0x000000, if dark { 0.45 } else { 0.2 }))
}

/// 7 步卡片（Border CornerRadius=18 Padding=20，内层 StackPanel Spacing=12）。
fn quick_start_card(state: &AppState, ui: &UiState, inputs: &super::inputs::Inputs, p: &Palette) -> impl IntoElement {
    div().flex().flex_col().gap(px(12.))
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).child(crate::ui::content::INTRO))
        .child(
            div().flex().items_center().gap(px_v(STEP_GAP))
                .child(div().text_size(px_v(FS_12)).text_color(p.ink).child(crate::ui::content::STEP1))
                .child(
                    div().id("qs-download").h(px_v(STEP_CAPSULE_MIN_H)).px(px_v(STEP_CAPSULE_PAD_X))
                        .rounded(px_v(STEP_CAPSULE_CORNER)).border_1().border_color(p.hairline)
                        .flex().items_center().text_size(px_v(FS_12)).text_color(p.ink)
                        .on_click({ let u = ui.clone(); move |_e, _w, _c| u.set_dialog(Dialog::Download) })
                        .child("下载"),
                ),
        )
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).child(crate::ui::content::STEP2))
        .child(
            div().flex().items_center().gap(px_v(STEP_GAP))
                .child(div().text_size(px_v(FS_12)).text_color(p.ink).child(crate::ui::content::STEP3))
                .child(
                    div().id("qs-account").h(px_v(STEP_CAPSULE_MIN_H)).px(px_v(STEP_CAPSULE_PAD_X)).pr(px(8.))
                        .rounded(px_v(STEP_CAPSULE_CORNER)).border_1().border_color(p.hairline)
                        .flex().items_center().gap(px(6.))
                        .on_click({ let u = ui.clone(); move |_e, w, _c| { u.set_dialog(Dialog::AccountEditor); w.refresh(); } })
                        .child(div().px(px(2.)).text_size(px_v(FS_12)).text_color(p.ink).child({
                            let phone = ui.field("phone");
                            if phone.is_empty() { "填入快期/天勤用户信息".to_string() } else { format!("当前用户：{}", phone) }
                        }))
                        .child(crate::ui::common::help_ring("qs-acc-help", p.hairline, p.ink)),
                ),
        )
        .child(
            div().flex().items_center().gap(px_v(STEP_GAP))
                .child(div().text_size(px_v(FS_12)).text_color(p.ink).child(crate::ui::content::STEP4))
                .child(
                    div().id("qs-server").w(px(380.))
                        .child(super::inputs::input_view(&inputs.server_url, p.hairline, p.input_bg, 36., Some(380.))),
                )
                .child(
                    div().id("qs-test").min_h(px(32.)).px(px(14.)).rounded(px(4.))
                        .border_1().border_color(p.hairline)
                        .flex().items_center().text_sm().text_color(p.ink).child("测试连接"),
                )
                .child(crate::ui::common::help_ring("qs-server-help", p.hairline, p.ink)),
        )
        .child(
            div().flex().items_center().gap(px_v(STEP_GAP))
                .child(div().text_size(px_v(FS_12)).text_color(p.ink).child(crate::ui::content::STEP5))
                .child(
                    div().id("qs-token").h(px_v(STEP_CAPSULE_MIN_H)).px(px_v(STEP_CAPSULE_PAD_X)).pr(px(8.))
                        .rounded(px_v(STEP_CAPSULE_CORNER)).border_1().border_color(p.hairline)
                        .flex().items_center().gap(px(6.))
                        .child(div().px(px(2.)).text_size(px_v(FS_12)).text_color(p.ink).child("申请 Token"))
                        .child(crate::ui::common::help_ring("qs-token-help", p.hairline, p.ink)),
                ),
        )
        .child(
            div().flex().items_center().gap(px_v(STEP_GAP))
                .child(div().text_size(px_v(FS_12)).text_color(p.ink).child(crate::ui::content::STEP6))
                .child(
                    div().id("qs-symbol").h(px_v(STEP_CAPSULE_MIN_H)).px(px_v(STEP_CAPSULE_PAD_X)).pr(px(8.))
                        .rounded(px_v(STEP_CAPSULE_CORNER)).border_1().border_color(p.hairline)
                        .flex().items_center().gap(px(6.))
                        .child(div().px(px(2.)).text_size(px_v(FS_12)).text_color(p.ink).child("选择交易品种"))
                        .child(crate::ui::common::help_ring("qs-symbol-help", p.hairline, p.ink)),
                ),
        )
        .child(
            div().flex().flex_col().gap(px(6.))
                .child(div().flex().items_center().gap(px(8.))
                    .child(div().text_size(px_v(FS_12)).text_color(p.ink).mt(px(5.)).child(crate::ui::content::STEP7)))
                .child(strategy_chips(state, &p)),
        )
        .child(
            div().flex().items_center().gap(px_v(STEP_GAP))
                .child(div().text_size(px_v(FS_12)).text_color(p.ink).child(crate::ui::content::STEP8))
                .child(
                    div().id("qs-lot").h(px_v(STEPPER_FRAME_MIN_H)).rounded(px_v(STEPPER_FRAME_CORNER))
                        .border_1().border_color(p.hairline)
                        .flex().items_center()
                        .child(
                            div().id("qs-lot-minus").w(px_v(STEPPER_W)).h(px_v(STEPPER_H))
                                .rounded(px_v(STEPPER_CORNER))
                                .border_1().border_color(p.hairline)
                                .flex().items_center().justify_center()
                                .text_size(px_v(FS_12)).text_color(p.ink)
                                .on_click({ let u = ui.clone(); move |_e, w, _c| { u.update(|s| s.lot_multiplier = (s.lot_multiplier - 1).max(0)); w.refresh(); } })
                                .child("−"),
                        )
                        .child(
                            div().w(px_v(STEPPER_BOX_W)).h(px(34.))
                                .flex().items_center().justify_center()
                                .text_sm().text_color(p.ink).child(format!("{}", ui.with(|s| s.lot_multiplier))),
                        )
                        .child(
                            div().id("qs-lot-plus").w(px_v(STEPPER_W)).h(px_v(STEPPER_H))
                                .rounded(px_v(STEPPER_CORNER))
                                .border_1().border_color(p.hairline)
                                .flex().items_center().justify_center()
                                .text_size(px_v(FS_12)).text_color(p.ink)
                                .on_click({ let u = ui.clone(); move |_e, w, _c| { u.update(|s| s.lot_multiplier += 1); w.refresh(); } })
                                .child("+"),
                        ),
                )
                .child(crate::ui::common::help_ring("qs-lot-help", p.hairline, p.ink)),
        )
}

/// 策略胶囊（WrapPanel Spacing=10，MinHeight=30）。
fn strategy_chips(state: &AppState, p: &Palette) -> impl IntoElement {
    let strategies = state.with_data(|d| d.server_strategies.clone());
    let sel = state.ui.with(|s| s.selected_strategy.clone());
    let mut wrap = div().flex().flex_wrap().gap(px(10.));
    if strategies.is_empty() {
        wrap = wrap.child(div().text_size(px_v(FS_12)).text_color(p.dim).child("（暂无策略）"));
    } else {
        for s in strategies {
            let active = s.alias == sel;
            wrap = wrap.child(
                div().id(format!("strat-{}", s.id)).h(px(30.)).px(px(14.)).rounded(px(15.))
                    .border_1().border_color(p.hairline).bg(if active { p.sidebar_hover } else { p.canvas })
                    .flex().items_center().text_size(px_v(FS_12)).text_color(if active { p.primary } else { p.dim })
                    .child(s.alias.clone()),
            );
        }
    }
    wrap
}

/// 遮罩 + 卡片（点击空白关闭）。
/// 注意：alpha 必须设在遮罩背景色上，不能用容器 .opacity()——后者会把卡片连同
/// 文字一起整体半透明化，导致弹窗发灰、透出后面的 K 线而看不清。
fn overlay_scrim(card: impl IntoElement, scrim: Hsla) -> impl IntoElement {
    div().id("dialog-overlay").absolute().inset_0().bg(scrim)
        .flex().items_center().justify_center()
        .child(card)
}
