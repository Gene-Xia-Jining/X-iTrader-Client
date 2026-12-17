//! 应用内文档浏览器：三栏（主题 + 条目 + 正文），对齐 DocDialog.cs。
//! 内容来自 doc_content.rs（与 DocContent.cs 逐字一致）。

use gpui_kit::prelude::*;
use gpui_kit::{div, px, IntoElement, SharedString};

use crate::theme::Palette;
use crate::ui::doc_content as dc;
use crate::ui::metrics::*;
use crate::ui_state::UiState;

/// 主题：true=系统设计 false=用户手册。
type Topic = (&'static str, &'static [dc::DocItem]);
static HELP_TOPICS: &[Topic] = &[
    ("开始使用", dc::HELPSTART), ("行情图", dc::HELPCHART),
    ("账户与成交", dc::HELPACCOUNT), ("自动交易", dc::HELPAUTOTRADE),
    ("设置与更新", dc::HELPSETTINGS), ("期货知识", dc::HELPKNOWLEDGE),
    ("常见问题", dc::HELPFAQ),
];
static DESIGN_TOPICS: &[Topic] = &[
    ("总览", dc::DESIGNOVERVIEW), ("分层", dc::DESIGNLAYERS),
    ("信号与执行", dc::DESIGNEXECUTION), ("仓位管理", dc::DESIGNSIZING),
    ("数据与存储", dc::DESIGNSTORAGE), ("RPC 协议", dc::DESIGNRPC),
    ("更新与打包", dc::DESIGNRELEASE), ("设计边界", dc::DESIGNBOUNDARY),
];

fn topics(design: bool) -> &'static [Topic] {
    if design { DESIGN_TOPICS } else { HELP_TOPICS }
}

/// 渲染文档弹窗（960 宽，正文区高 560）。
pub fn render(ui: &UiState, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let (design, topic_idx, item_idx) = ui.with(|s| (s.doc_design, s.doc_topic, s.doc_item));
    let ui_topic = ui.clone();
    let ui_item = ui.clone();
    let ui_close = ui.clone();
    let topics = topics(design);
    let topic = topic_idx.min(topics.len() - 1);
    let items = topics[topic].1;
    let item = item_idx.min(items.len().saturating_sub(1));

    // 主题栏（宽 152）
    let mut topic_col = div().w(px(152.)).flex().flex_col().gap(px(2.)).p(px(8.));
    for (i, (name, _)) in topics.iter().enumerate() {
        let active = i == topic;
        let u = ui_topic.clone();
        topic_col = topic_col.child(
            div().id(format!("doc-topic-{i}")).w_full().h(px(30.)).px(px(10.))
                .rounded(px(6.)).bg(if active { p.sidebar_hover } else { p.canvas })
                .flex().items_center().text_size(px_v(FS_12))
                .text_color(if active { p.primary } else { p.dim })
                .on_click(move |_e, w, _c| { u.update(|s| { s.doc_topic = i; s.doc_item = 0; }); w.refresh(); })
                .child(*name),
        );
    }

    // 条目栏（宽 148，Spacing 2 Padding 8）
    let mut item_col = div().w(px(148.)).flex().flex_col().gap(px(2.)).p(px(8.))
        .border_r_1().border_color(p.hairline);
    for (i, entry) in items.iter().enumerate() {
        let active = i == item;
        let u = ui_item.clone();
        item_col = item_col.child(
            div().id(format!("doc-item-{i}")).w_full().px(px(8.)).py(px(6.))
                .rounded(px(6.)).bg(if active { p.sidebar_hover } else { p.canvas })
                .text_size(px_v(FS_12)).text_color(if active { p.primary } else { p.ink })
                .on_click(move |_e, w, _c| { u.update(|s| s.doc_item = i); w.refresh(); })
                .child(entry.title),
        );
    }

    // 正文栏：标题 15 SemiBold + 分隔线 + 正文（默认行距），支持 markdown 表格原文展示
    let body_text = if let Some(entry) = items.get(item) { entry.body } else { "" };
    let detail = div().flex_1().min_h(px(0.)).flex().flex_col().gap(px(10.)).p(px(16.))
        .child(div().text_size(px(15.)).font_weight(gpui_kit::FontWeight::SEMIBOLD)
            .text_color(p.ink).child(items.get(item).map(|e| e.title).unwrap_or("")))
        .child(crate::ui::common::divider(p.divider))
        .child(div().text_size(px_v(FS_12)).text_color(p.ink)
            .line_height(px(24.)).child(SharedString::from(body_text)));

    let card = div().w(px(960.)).max_h(px(820.)).mt(px(24.)).mb(px(24.))
        .border_1().border_color(p.hairline).rounded(px_v(DIALOG_CORNER)).bg(p.canvas)
        .flex().flex_col()
        .child(
            div().h(px(48.)).px(px(20.)).border_b_1().border_color(p.hairline)
                .flex().items_center().justify_between()
                .child(div().text_size(px_v(FS_16)).text_color(p.ink)
                    .child(if design { "系统设计" } else { "用户手册" }))
                .child(div().id("doc-close").min_h(px(32.)).px(px(14.)).rounded(px(8.))
                    .border_1().border_color(p.hairline).flex().items_center()
                    .text_size(px_v(FS_12)).text_color(p.ink)
                    .on_click(move |_e, _w, _c| ui_close.close_dialog()).child("关闭")),
        )
        .child(div().h(px(560.)).flex()
            .child(topic_col)
            .border_r_1().border_color(p.hairline)
            .child(item_col)
            .child(detail));

    div().id("doc-overlay").absolute().inset_0()
        .bg(crate::theme::rgba(0x000000, if dark { 0.45 } else { 0.2 }))
        .flex().items_center().justify_center().child(card)
}
