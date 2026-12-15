//! 通用 UI 构件：精确复刻原 WinUI 壳 XAML 的胶囊、卡片、文本、按钮等。
//! 尺寸/字号/圆角/间距全部取自 metrics.rs（XAML 基准）。

use gpui_kit::prelude::*;
use gpui_kit::{div, px, Hsla, IntoElement, SharedString, StatefulInteractiveElement};
use crate::ui::metrics::*;

/// 透明底 + 发丝描边的胶囊（对应 App.xaml CapsuleButtonStyle）。
pub fn capsule(
    id: &'static str,
    label: SharedString,
    min_h: f32,
    corner: f32,
    pad_x: f32,
    border: Hsla,
    foreground: Hsla,
    bg: Hsla,
) -> impl IntoElement {
    div().id(id)
        .h(px_v(min_h)).px(px_v(pad_x)).rounded(px_v(corner))
        .border_1().border_color(border).bg(bg)
        .flex().items_center().justify_center()
        .whitespace_nowrap()
        .text_sm().text_color(foreground)
        .child(label)
}

/// 图标+文字胶囊（对应入口按钮 StackPanel Spacing=6，FontIcon 12 + TextBlock 12）。
pub fn icon_capsule(
    id: &'static str,
    icon: impl IntoElement,
    label: SharedString,
    min_h: f32,
    corner: f32,
    pad_x: f32,
    border: Hsla,
    foreground: Hsla,
    bg: Hsla,
) -> impl IntoElement {
    div().id(id)
        .h(px_v(min_h)).px(px_v(pad_x)).rounded(px_v(corner))
        .border_1().border_color(border).bg(bg)
        .flex().items_center().gap(px(6.))
        .whitespace_nowrap().text_sm().text_color(foreground)
        .child(icon).child(label)
}

/// 卡片容器（对应 Border CornerRadius=18 Padding=20 BorderThickness=1）。
pub fn card(inner: impl IntoElement, bg: Hsla, border: Hsla) -> impl IntoElement {
    div().w_full().bg(bg)
        .border_1().border_color(border)
        .rounded(px_v(CARD_CORNER))
        .p(px_v(CARD_PAD))
        .child(inner)
}

/// 发丝分隔线。
pub fn divider(color: Hsla) -> impl IntoElement {
    div().w_full().h(px(1.)).bg(color)
}

/// 标题文本（FontSize=16 SemiBold）。
pub fn title(text: SharedString, color: Hsla) -> impl IntoElement {
    div().text_size(px_v(FS_16)).font_weight(gpui_kit::FontWeight::SEMIBOLD)
        .text_color(color).child(text)
}

/// 副标题/说明文本。
pub fn muted(text: SharedString, color: Hsla) -> impl IntoElement {
    div().text_sm().text_color(color).child(text)
}

/// 12px 文本（步骤标签等）。
pub fn text12(text: SharedString, color: Hsla) -> impl IntoElement {
    div().text_size(px_v(FS_12)).text_color(color).child(text)
}

/// 步进胶囊（步骤里的下载/申请/选品种胶囊：CornerRadius=15 Padding=12,0 MinHeight=30）。
pub fn step_capsule(id: &'static str, label: SharedString, border: Hsla, fg: Hsla, bg: Hsla) -> impl IntoElement {
    div().id(id).h(px_v(STEP_CAPSULE_MIN_H)).px(px_v(STEP_CAPSULE_PAD_X))
        .rounded(px_v(STEP_CAPSULE_CORNER)).border_1().border_color(border).bg(bg)
        .flex().items_center().whitespace_nowrap()
        .text_size(px_v(FS_12)).text_color(fg).child(label)
}

/// 问号帮助环（Width=20 Height=20 CornerRadius=10 BorderThickness=1）。
pub fn help_ring(id: &'static str, border: Hsla, fg: Hsla) -> impl IntoElement {
    div().id(id).w(px(20.)).h(px(20.)).rounded(px(10.))
        .border_1().border_color(border)
        .flex().items_center().justify_center()
        .text_size(px(11.)).font_weight(gpui_kit::FontWeight::SEMIBOLD)
        .text_color(fg).child("?")
}
