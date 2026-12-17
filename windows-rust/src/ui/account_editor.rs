//! 账号编辑弹窗：手机号 + 密码（掩码 + 眼睛）+ 测试连接。
//! 对齐 SimulationPage.BuildAccountEditor：ContentDialog Title「填入快期/天勤用户信息」，
//! 内容宽 400 Spacing 12，字段标签宽 62 右对齐，密码框高36 圆角8，眼睛按钮 40 宽。

use gpui_kit::prelude::*;
use gpui_kit::{div, px, Hsla, IntoElement};

use crate::app_state::AppState;
use crate::theme::Palette;
use crate::ui::metrics::*;
use crate::ui_state::UiState;

use super::inputs::Inputs;

/// 渲染账号编辑弹窗。
pub fn render(state: &AppState, ui: &UiState, inputs: &Inputs, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let ui_close = ui.clone();
    let ui_test = ui.clone();
    let st_test = state.clone();
    let shown = ui.with(|s| s.password_shown);

    // 字段标签（宽 62 右对齐）
    let label = |text: &'static str| {
        div().w(px(62.)).flex().items_center().justify_end()
            .text_size(px_v(FS_12)).text_color(p.ink).child(text)
    };

    let phone_row = div().flex().items_center().gap(px(8.))
        .child(label("手机号："))
        .child(
            div().flex_1().h(px(36.)).border_1().border_color(p.hairline).bg(p.input_bg)
                .rounded(px(4.)).px(px(12.))
                .child(super::inputs::input_view(&inputs.phone, p.hairline, p.input_bg, 36., None)),
        );

    // 密码框：外层边框 + 内层输入 + 眼睛按钮（40 宽）
    let password_frame = div().flex_1().min_h(px(36.)).rounded(px(8.))
        .border_1().border_color(p.hairline).flex().items_center()
        .child(
            div().flex_1().h(px(34.)).px(px(12.))
                .child(super::inputs::input_view(&inputs.password, transparent(), p.input_bg, 34., None)),
        )
        .child(
            div().id("ae-eye").w(px(40.)).min_w(px(40.)).h(px(36.))
                .flex().items_center().justify_center()
                .text_size(px_v(FS_12)).text_color(p.dim)
                .on_click({
                    let ui = ui.clone();
                    move |_e, w, cx| { let _ = cx; ui.update(|s| s.password_shown = !s.password_shown); w.refresh(); }
                })
                .child(if shown { "隐藏" } else { "显示" }),
        );
    let password_row = div().flex().items_center().gap(px(8.))
        .child(label("密码："))
        .child(password_frame);

    // 测试结果提示（点击测试后显示）
    let test_hint = ui.field("account_test_hint");

    let content = div().w(px(400.)).flex().flex_col().gap(px(12.))
        .child(div().h(px(1.)).bg(p.divider))
        .child(phone_row)
        .child(password_row)
        .when(!test_hint.is_empty(), |el| el.child(div().text_size(px_v(FS_12)).text_color(p.dim).child(test_hint)));

    let card = div().mt(px(24.)).mb(px(24.))
        .border_1().border_color(p.hairline).rounded(px_v(DIALOG_CORNER)).bg(p.canvas).p(px_v(DIALOG_PAD))
        .flex().flex_col().gap(px(12.))
        .child(div().text_size(px_v(DIALOG_TITLE_FS)).text_color(p.ink).child("填入快期/天勤用户信息"))
        .child(crate::ui::common::divider(p.divider))
        .child(content)
        .child(div().flex().justify_end().gap(px(8.))
            .child(div().id("ae-test").min_h(px(32.)).px(px(14.)).rounded(px(4.))
                .border_1().border_color(p.hairline).flex().items_center()
                .text_size(px_v(FS_12)).text_color(p.ink)
                .on_click({
                    let phone_entity = inputs.phone.clone();
                    let password_entity = inputs.password.clone();
                    move |_e, w, cx| {
                    let phone = phone_entity.read(cx).value().to_string();
                    let password = password_entity.read(cx).value().to_string();
                    let st = st_test.clone();
                    let u = ui_test.clone();
                    tokio::spawn(async move {
                        let msg = st.test_tq_auth(&phone, &password, None).await;
                        u.set_field("phone", phone);
                        u.set_field("account_test_hint", msg);
                        st.bump();
                    });
                    w.refresh();
                    }
                })
                .child("测试连接"))
            .child(div().id("ae-close").min_h(px(32.)).px(px(14.)).rounded(px(4.))
                .border_1().border_color(p.hairline).flex().items_center()
                .text_size(px_v(FS_12)).text_color(p.ink)
                .on_click(move |_e, _w, _c| ui_close.close_dialog()).child("关闭")));

    div().id("account-editor-overlay").absolute().inset_0()
        .bg(crate::theme::rgba(0x000000, if dark { 0.45 } else { 0.2 }))
        .flex().items_center().justify_center().child(card)
}

fn transparent() -> Hsla { let mut c = crate::theme::hex(0x000000); c.a = 0.0; c }
