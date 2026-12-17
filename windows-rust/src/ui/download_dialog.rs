//! 下载链接弹窗：手机端 / App Store / Windows，对齐 SimulationPage.BuildDownloadLinks。

use gpui_kit::prelude::*;
use gpui_kit::{div, px, IntoElement};

use crate::theme::Palette;
use crate::ui::metrics::*;
use crate::ui_state::UiState;

const URL_MOBILE: &str = "https://www.shinnytech.com/products/app";
const URL_APPSTORE: &str = "https://itunes.apple.com/us/app/快期小q/id1187762307?l=zh&ls=1&mt=8";
const URL_WINDOWS: &str = "https://www.shinnytech.com/products/q73";

pub fn render(ui: &UiState, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let ui_close = ui.clone();
    let link_color = crate::theme::hex(0x2A6BC4);

    let link = |id: &'static str, label: &'static str, url: &'static str| {
        div().id(id).text_size(px_v(FS_12)).text_color(link_color)
            .on_click(move |_e, _w, cx| cx.open_url(url))
            .child(label)
    };

    let card = div().w(px(460.)).mt(px(24.)).mb(px(24.))
        .border_1().border_color(p.hairline).rounded(px_v(DIALOG_CORNER)).bg(p.canvas).p(px_v(DIALOG_PAD))
        .flex().flex_col().gap(px(12.))
        .child(div().flex().justify_between()
            .child(div().text_size(px_v(DIALOG_TITLE_FS)).text_color(p.ink).child("下载快期客户端"))
            .child(div().id("dl-close").min_h(px(32.)).px(px(14.)).rounded(px(8.))
                .border_1().border_color(p.hairline).flex().items_center()
                .text_size(px_v(FS_12)).text_color(p.ink)
                .on_click(move |_e, _w, _c| ui_close.close_dialog()).child("关闭")))
        .child(crate::ui::common::divider(p.divider))
        .child(div().flex().flex_col().gap(px(8.))
            .child(link("dl-mobile", "手机端：https://www.shinnytech.com/products/app", URL_MOBILE))
            .child(link("dl-appstore", "    App Store：快期小Q", URL_APPSTORE))
            .child(link("dl-windows", "Windows：https://www.shinnytech.com/products/q73", URL_WINDOWS)));

    div().id("download-overlay").absolute().inset_0()
        .bg(crate::theme::rgba(0x000000, if dark { 0.45 } else { 0.2 }))
        .flex().items_center().justify_center().child(card)
}
