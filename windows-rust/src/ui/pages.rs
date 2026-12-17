//! 页面容器与各页面（模拟 / 实盘 / 日志 / 账户 / Token）。
//! 逐像素对齐各 Page XAML。

use gpui_kit::prelude::*;
use gpui_kit::{div, px, App, Hsla, IntoElement, SharedString, StatefulInteractiveElement, Window, ClickEvent};

use crate::app_state::AppState;
use crate::theme::Palette;
use crate::ui::metrics::*;
use crate::ui_state::Dialog;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Page {
    Simulation,
    Live,
    Log,
    Account,
    Token,
}

pub fn page_label(page: Page) -> &'static str {
    match page {
        Page::Simulation => "模拟交易",
        Page::Live => "实盘交易",
        Page::Log => "系统日志",
        Page::Account => "账户信息",
        Page::Token => "Token",
    }
}

/// 全部页面：内容 + 弹窗覆盖层。
pub fn render(page: Page, state: &AppState, inputs: &super::inputs::Inputs, dark: bool) -> impl IntoElement {
    let ui = state.ui.clone();
    let p = Palette::for_dark(dark);
    let body = match page {
        Page::Simulation => super::simulation::render(state, &ui, dark).into_any_element(),
        Page::Live => live_page(state, inputs, &p).into_any_element(),
        Page::Log => log_page(state, dark, &p).into_any_element(),
        Page::Account => account_page(state, &p).into_any_element(),
        Page::Token => token_page(state, &p).into_any_element(),
    };

    div().size_full().flex().flex_col().bg(p.canvas).text_color(p.ink)
        .child(body)
        .children(dialog_overlay(state, &ui, inputs, dark))
}

/// 弹窗覆盖层（按当前 dialog 类型）。
fn dialog_overlay(state: &AppState, ui: &crate::ui_state::UiState, inputs: &super::inputs::Inputs, dark: bool) -> Vec<gpui_kit::AnyElement> {
    let dialog = ui.dialog();
    let mut out: Vec<gpui_kit::AnyElement> = vec![];
    match dialog {
        Dialog::QuickStart => out.push(super::simulation::quick_start_dialog(state, ui, inputs, dark).into_any_element()),
        Dialog::Faq => out.push(faq_dialog(state, ui, dark).into_any_element()),
        Dialog::Doc(_) => out.push(super::doc_browser::render(ui, dark).into_any_element()),
        Dialog::FaqDetail(i) => out.push(faq_detail(ui, dark, i).into_any_element()),
        Dialog::Settings => out.push(super::settings::render(state, inputs, dark).into_any_element()),
        Dialog::AccountEditor => out.push(super::account_editor::render(state, ui, inputs, dark).into_any_element()),
        Dialog::SymbolPicker => out.push(super::symbol_picker::render(state, ui, dark).into_any_element()),
        Dialog::Download => out.push(super::download_dialog::render(ui, dark).into_any_element()),
        Dialog::KlineSymbolPicker => out.push(super::symbol_picker::render_kline(state, ui, dark).into_any_element()),
        _ => {}
    }
    out
}

/// FAQ 弹窗（FaqScroll + FaqBody，问题列表）。
fn faq_dialog(state: &AppState, ui: &crate::ui_state::UiState, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let ui2 = ui.clone();
    let mut body = div().flex().flex_col();
    for (i, item) in super::content::FAQ_ITEMS.iter().enumerate() {
        let ui3 = ui.clone();
        body = body.child(
            div().id(format!("faq-row-{i}")).w_full().py(px(8.)).px(px(8.))
                .rounded(px(8.))
                .on_click(move |_e, w, _c| { ui3.set_dialog(Dialog::FaqDetail(i)); w.refresh(); })
                .child(div().flex().justify_between()
                    .child(div().text_size(px_v(FS_12)).text_color(p.ink).child(item.question))
                    .child(div().text_size(px_v(FS_11)).text_color(p.dim).child("›"))),
        );
    }
    let card = div().w(px_v(DIALOG_W)).max_h(px_v(DIALOG_MAX_H))
        .mt(px_v(DIALOG_MARGIN_TOP)).mb(px_v(DIALOG_MARGIN_BOTTOM))
        .border_1().border_color(p.hairline).rounded(px_v(DIALOG_CORNER)).p(px_v(DIALOG_PAD))
        .flex().flex_col().gap(px_v(DIALOG_SPACING))
        .child(div().flex().justify_between()
            .child(div().text_size(px_v(DIALOG_TITLE_FS)).text_color(p.ink).child("常见问题"))
            .child(div().id("faq-close").min_h(px_v(DIALOG_CLOSE_MIN_H)).px(px_v(DIALOG_CLOSE_PAD_X))
                .rounded(px(8.)).border_1().border_color(p.hairline)
                .flex().items_center().text_size(px_v(FS_12)).text_color(p.ink)
                .on_click(move |_e, _w, _c| ui2.close_dialog()).child("关闭")))
        .child(crate::ui::common::divider(p.divider))
        .child(div().max_h(px(540.)).overflow_hidden().child(body));
    div().id("faq-overlay").absolute().inset_0()
        .bg(crate::theme::rgba(0x000000, if dark { 0.45 } else { 0.2 }))
        .flex().items_center().justify_center().child(card)
}

/// FAQ 详情弹窗（问题 + 答案，LineHeight=26）。
fn faq_detail(ui: &crate::ui_state::UiState, dark: bool, i: usize) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let item = super::content::FAQ_ITEMS.get(i).unwrap_or(&super::content::FAQ_ITEMS[0]);
    let ui2 = ui.clone();
    let card = div().w(px(460.)).max_h(px(700.)).mt(px(24.)).mb(px(24.))
        .border_1().border_color(p.hairline).rounded(px_v(DIALOG_CORNER)).bg(p.canvas).p(px_v(DIALOG_PAD))
        .flex().flex_col().gap(px(12.))
        .child(div().flex().justify_between()
            .child(div().text_size(px_v(FS_12)).text_color(p.ink).child(item.question))
            .child(div().id("faqd-close").min_h(px(32.)).px(px(14.)).rounded(px(8.))
                .border_1().border_color(p.hairline).flex().items_center()
                .text_size(px_v(FS_12)).text_color(p.ink)
                .on_click(move |_e, _w, _c| ui2.close_dialog()).child("关闭")))
        .child(crate::ui::common::divider(p.divider))
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).line_height(px(26.)).child(item.answer));
    div().id("faqd-overlay").absolute().inset_0()
        .bg(crate::theme::rgba(0x000000, if dark { 0.45 } else { 0.2 }))
        .flex().items_center().justify_center().child(card)
}

/// 实盘页（对齐 LiveAccountPage.xaml：Padding 24 Spacing 16，标题16 SemiBold + 副标题 + tab + 卡片）。
fn live_page(state: &AppState, inputs: &super::inputs::Inputs, p: &Palette) -> impl IntoElement {
    let accounts = state.with_data(|d| d.accounts.clone());
    let live: Vec<_> = accounts.iter().filter(|a| !a.is_sim()).collect();
    let mut list = div().flex().flex_col().gap(px(10.));
    if live.is_empty() {
        list = list.child(div().text_sm().text_color(p.dim).child("尚未配置实盘账户"));
    } else {
        for acc in live {
            list = list.child(
                div().w_full().bg(p.card).border_1().border_color(p.hairline)
                    .rounded(px_v(CARD_CORNER)).p(px(16.))
                    .flex().justify_between()
                    .child(div().text_sm().text_color(p.ink).child(acc.label.clone()))
                    .child(div().text_sm().text_color(p.dim).child(if acc.enabled { "已启用" } else { "已停用" })),
            );
        }
    }
    div().size_full().overflow_hidden().p(px_v(PAGE_PAD))
        .child(div().flex().flex_col().gap(px_v(PAGE_SPACING))
            .child(div().flex().flex_col().gap(px(4.))
                .child(div().text_size(px_v(FS_16)).font_weight(gpui_kit::FontWeight::SEMIBOLD).text_color(p.ink).child("实盘交易"))
                .child(div().text_sm().text_color(p.dim).child("添加多个实盘账户，每个账户独立选择期货公司与品种，保存后即时生效。")))
            .child(div().flex().gap(px(10.))
                .child(tab("start", "快速开始", p, true))
                .child(tab("records", "账户信息", p, false))
                .child(tab("trades", "历史成交", p, false)))
            .child(div().w_full().bg(p.card).border_1().border_color(p.hairline)
                .rounded(px_v(CARD_CORNER)).p(px_v(CARD_PAD))
                .child(div().flex().flex_col().gap(px(12.))
                    .child(div().id("add-live").min_h(px(32.)).px(px(12.)).rounded(px(4.))
                        .border_1().border_color(p.hairline).text_sm().text_color(p.ink).child("＋ 添加实盘账户"))
                    .child(list)
                    .child(super::account_card::render(state, &state.ui, inputs, state.is_dark())))))
}

fn tab(id: &'static str, label: &'static str, p: &Palette, active: bool) -> impl IntoElement {
    div().id(id).min_h(px(34.)).px(px(20.)).rounded(px(17.))
        .border_1().border_color(p.hairline)
        .bg(if active { p.sidebar_hover } else { p.canvas })
        .flex().items_center().text_sm().text_color(if active { p.primary } else { p.dim })
        .child(label)
}

/// 日志页（对齐 TradingLogPage.xaml：Padding 24 RowSpacing 16，右上按钮 + RichTextBlock Consolas 12）。
fn log_page(state: &AppState, dark: bool, p: &Palette) -> impl IntoElement {
    let logs = state.with_data(|d| d.logs.clone());
    let ui = state.ui.clone();
    let mut list = div().flex().flex_col().gap(px(2.));
    for line in logs.iter().rev().take(200) {
        list = list.child(
            div().flex().gap(px(8.)).text_size(px_v(LOG_FONT_SIZE)).font_family("Consolas")
                .child(div().text_color(p.dim).child(line.time.clone()))
                .child(div().text_color(crate::theme::hex(parse_hex(line.color(dark)))).child(line.message.clone())),
        );
    }
    div().size_full().p(px_v(LOG_PAGE_PAD)).flex().flex_col().gap(px_v(LOG_PAGE_ROW_GAP))
        .child(div().flex().justify_end().gap(px(8.))
            .child(div().id("log-order").min_h(px(32.)).px(px(12.)).rounded(px(4.)).border_1().border_color(p.hairline)
                .flex().items_center().text_sm().text_color(p.ink).child("最新在前"))
            .child(div().id("log-clear").min_h(px(32.)).px(px(12.)).rounded(px(4.)).border_1().border_color(p.hairline)
                .flex().items_center().text_sm().text_color(p.ink)
                .on_click({ let u = ui.clone(); move |_e, w, _c| { u.update(|s| s.log_newest_first = s.log_newest_first); w.refresh(); } })
                .child("清空日志")))
        .child(div().flex_1().min_h(px(0.)).border_1().border_color(p.hairline)
            .rounded(px_v(LOG_SCROLL_CORNER)).p(px_v(LOG_SCROLL_PAD)).overflow_hidden().child(list))
}

fn parse_hex(s: &str) -> u32 { s.trim_start_matches('#').parse::<u32>().unwrap_or(0x888888) }

/// 账户信息页（对齐 AccountInfoView）。
fn account_page(state: &AppState, p: &Palette) -> impl IntoElement {
    let records = state.with_data(|d| d.cached_records.get("sim").cloned().unwrap_or_default());
    let mut list = div().flex().flex_col().gap(px_v(PAGE_SPACING));
    list = list.child(div().flex().justify_between()
        .child(div().text_sm().text_color(p.dim).child("账户信息"))
        .child(div().id("acct-refresh").min_h(px_v(PAGE_BUTTON_MIN_H)).px(px_v(PAGE_BUTTON_PAD_X))
            .rounded(px_v(PAGE_BUTTON_CORNER)).border_1().border_color(p.hairline)
            .flex().items_center().text_sm().text_color(p.ink).child("刷新")));
    if records.is_empty() {
        list = list.child(div().text_sm().text_color(p.dim).child("暂无账户数据"));
    } else {
        for rec in records {
            let balance = rec.account.balance.map(|v| format!("{:.2}", v)).unwrap_or("—".into());
            let profit = rec.account.float_profit.map(|v| format!("{:+.2}", v)).unwrap_or("—".into());
            list = list.child(div().w_full().bg(p.card).border_1().border_color(p.hairline)
                .rounded(px_v(CARD_CORNER)).p(px_v(CARD_PAD))
                .flex().justify_between()
                .child(div().text_sm().text_color(p.ink).child(rec.label))
                .child(div().text_sm().text_color(p.dim).child(format!("权益 {balance}　浮动 {profit}"))));
        }
    }
    div().size_full().p(px_v(PAGE_PAD)).child(list)
}

/// Token 页（对齐 TokenManagePage.xaml）。
fn token_page(state: &AppState, p: &Palette) -> impl IntoElement {
    let (status, records) = state.with_data(|d| (d.token_status.clone(), d.token_records.clone()));
    let mut list = div().flex().flex_col().gap(px(6.));
    for rec in records {
        list = list.child(div().flex().justify_between().py(px(4.))
            .child(div().text_sm().text_color(p.ink).child(rec.description.clone()))
            .child(div().text_sm().text_color(p.dim).child(rec.status_text().to_string())));
    }
    div().size_full().overflow_hidden().p(px_v(PAGE_PAD))
        .child(div().flex().flex_col().gap(px_v(PAGE_SPACING))
            .child(div().flex().flex_col().gap(px(4.))
                .child(div().text_size(px_v(FS_16)).font_weight(gpui_kit::FontWeight::SEMIBOLD).text_color(p.ink).child("Token 管理"))
                .child(div().text_sm().text_color(p.dim).child("申请、刷新并查看服务器审批状态。")))
            .child(div().w_full().bg(p.card).border_1().border_color(p.hairline)
                .rounded(px_v(CARD_CORNER)).p(px_v(CARD_PAD))
                .child(div().flex().flex_col().gap(px(12.))
                    .child(div().flex().gap(px(10.))
                        .child(div().id("token-request").min_h(px(32.)).px(px(12.)).rounded(px(4.)).border_1().border_color(p.hairline).flex().items_center().text_sm().text_color(p.ink).child("申请 Token"))
                        .child(div().id("token-refresh").min_h(px(32.)).px(px(12.)).rounded(px(4.)).border_1().border_color(p.hairline).flex().items_center().text_sm().text_color(p.ink).child("刷新状态")))
                    .child(div().text_sm().text_color(p.ink).child(format!("审批状态：{status}")))
                    .child(list))))
}
