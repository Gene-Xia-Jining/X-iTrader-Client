//! 品种选择弹层：4 分类过滤（全部/国内商品/股指/国债）+ 单选胶囊。
//! 对齐 SimulationPage.SymbolOverlay：卡片宽620 Padding20 圆角14，列表 MaxHeight460，
//! 过滤胶囊高30 圆角15 Padding14,0 字号12，选中态 SidebarHover + Dim 描边 + SemiBold。

use gpui_kit::prelude::*;
use gpui_kit::{div, px, IntoElement};

use crate::app_state::AppState;
use crate::models::SymbolFilter;
use crate::theme::Palette;
use crate::ui::metrics::*;
use crate::ui_state::UiState;

/// 渲染品种弹层（交易品种第6步）。
pub fn render(state: &AppState, ui: &UiState, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let symbols = state.with_data(|d| d.server_symbols.clone());
    let filter_idx = ui.with(|s| s.symbol_filter);
    let filter = SymbolFilter::ALL.get(filter_idx).copied().unwrap_or(SymbolFilter::All);
    let selected = state.ui.with(|s| s.selected_symbol.clone());

    // 过滤胶囊条
    let mut filter_bar = div().flex().items_center().gap(px(10.));
    for (i, f) in SymbolFilter::ALL.iter().enumerate() {
        let active = *f == filter;
        let u = ui.clone();
        let text = format!("{} {}", f.title(), f.count(&symbols));
        filter_bar = filter_bar.child(
            div().id(format!("sym-filter-{i}")).h(px(30.)).px(px(14.))
                .rounded(px(15.)).border_1()
                .border_color(if active { p.dim } else { p.hairline })
                .bg(if active { p.sidebar_hover } else { p.canvas })
                .flex().items_center().text_size(px_v(FS_12)).text_color(p.ink)
                .font_weight(if active { gpui_kit::FontWeight::SEMIBOLD } else { gpui_kit::FontWeight::NORMAL })
                .on_click(move |_e, w, _c| { u.update(|s| s.symbol_filter = i); w.refresh(); })
                .child(text),
        );
    }

    // 品种胶囊列表（WrapPanel Spacing 10，MaxHeight 460）
    let mut list = div().flex().flex_wrap().gap(px(10.)).max_h(px_v(SYMBOL_DIALOG_BODY_MAX_H));
    let any = symbols.iter().any(|s| filter.matches(s));
    for sym in symbols.iter().filter(|s| filter.matches(s)) {
        let active = selected == *sym;
        let label = state.display_symbol(sym);
        let u = ui.clone();
        let sym = sym.clone();
        let st = state.clone();
        list = list.child(
            div().id(format!("sym-{}", sym)).h(px(30.)).px(px(14.))
                .rounded(px(15.)).border_1().border_color(p.hairline)
                .bg(if active { p.sidebar_hover } else { p.canvas })
                .flex().items_center().text_size(px_v(FS_12))
                .text_color(if active { p.primary } else { p.ink })
                .on_click(move |_e, w, _c| {
                    u.update(|s| { s.selected_symbol = sym.clone(); });
                    st.set_kline_request(None, None);
                    u.close_dialog();
                    w.refresh();
                })
                .child(label),
        );
    }
    if !any {
        list = list.child(div().text_size(px_v(FS_12)).text_color(p.dim).child("（该分类下暂无品种）"));
    }

    let ui_close = ui.clone();
    let card = div().w(px_v(SYMBOL_DIALOG_W)).max_w(px(900.)).mt(px(24.)).mb(px(24.))
        .border_1().border_color(p.hairline).rounded(px_v(DIALOG_CORNER)).bg(p.canvas).p(px_v(DIALOG_PAD))
        .flex().flex_col().gap(px(12.))
        .child(div().flex().justify_between()
            .child(filter_bar)
            .child(div().id("sym-close").min_h(px(32.)).px(px(14.)).rounded(px(8.))
                .border_1().border_color(p.hairline).flex().items_center()
                .text_size(px_v(FS_12)).text_color(p.ink)
                .on_click(move |_e, _w, _c| ui_close.close_dialog()).child("关闭")))
        .child(div().h(px(1.)).bg(p.divider))
        .child(list);

    div().id("symbol-overlay").absolute().inset_0()
        .bg(crate::theme::rgba(0x000000, if dark { 0.45 } else { 0.2 }))
        .flex().items_center().justify_center().child(card)
}

/// 渲染 K线品种弹层（订阅切换）。
pub fn render_kline(state: &AppState, ui: &UiState, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let mut symbols = state.with_data(|d| {
        let mut v = Vec::new();
        let cur = d.kline_symbol.clone();
        if !d.server_symbols.contains(&cur) { v.push(cur); }
        v.extend(d.server_symbols.clone());
        v
    });
    let current = state.with_data(|d| d.kline_symbol.clone());
    let mut list = div().flex().flex_wrap().gap(px(10.));
    for sym in symbols.drain(..) {
        let active = sym == current;
        let label = state.display_symbol(&sym);
        let u = ui.clone();
        let st = state.clone();
        let sym2 = sym.clone();
        list = list.child(
            div().id(format!("kl-sym-{}", sym)).h(px(30.)).px(px(14.))
                .rounded(px(15.)).border_1().border_color(p.hairline)
                .bg(if active { p.sidebar_hover } else { p.canvas })
                .flex().items_center().text_size(px_v(FS_12))
                .text_color(if active { p.primary } else { p.ink })
                .on_click(move |_e, w, _c| {
                    st.set_kline_request(Some(&sym2), None);
                    u.close_dialog();
                    w.refresh();
                })
                .child(label),
        );
    }
    let ui_close = ui.clone();
    let card = div().w(px_v(KLINE_SYMBOL_DIALOG_W)).h(px_v(KLINE_SYMBOL_DIALOG_H))
        .mt(px(24.)).ml(px(24.))
        .border_1().border_color(p.hairline).rounded(px_v(DIALOG_CORNER)).bg(p.canvas).p(px_v(DIALOG_PAD))
        .flex().flex_col().gap(px(12.))
        .child(div().flex().justify_between()
            .child(div().text_size(px_v(FS_13)).text_color(p.ink).child("选择行情品种"))
            .child(div().id("kl-sym-close").min_h(px(32.)).px(px(14.)).rounded(px(8.))
                .border_1().border_color(p.hairline).flex().items_center()
                .text_size(px_v(FS_12)).text_color(p.ink)
                .on_click(move |_e, _w, _c| ui_close.close_dialog()).child("关闭")))
        .child(div().h(px(1.)).bg(p.divider))
        .child(list);
    div().id("kline-symbol-overlay").absolute().inset_0()
        .bg(crate::theme::rgba(0x000000, if dark { 0.45 } else { 0.2 }))
        .flex().items_start().justify_start().child(card)
}
