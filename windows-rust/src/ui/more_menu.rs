//! 顶栏「⋯」菜单：设置、系统日志、用户手册、系统设计、移到显示器。
//! 对齐 MainWindow.xaml.cs 的 OnMoreClick 菜单项。

use gpui_kit::prelude::*;
use gpui_kit::{div, px, App, IntoElement, Window};

use crate::app_state::AppState;
use crate::theme::{Palette, icon_settings, icon_manual, icon_design, icon_log, icon_dashboard};
use crate::ui::metrics::*;
use crate::ui_state::{Dialog, UiState};

/// 菜单行：彩色图标 + 文字（对齐 mac/server 菜单项）。
fn menu_row(id: &'static str, icon: gpui_kit::assets::IconName, label: &'static str, color: gpui_kit::Hsla,
            on_click: impl Fn(&mut Window, &mut App) + 'static) -> impl IntoElement {
    div().id(id).w_full().h(px(36.)).px(px(12.))
        .rounded(px(6.)).flex().items_center().gap(px(10.))
        .text_size(px_v(FS_13)).text_color(crate::theme::hex(0x1A1A1A))
        .hover(|s| s.bg(crate::theme::hex(0xECE5D3)))
        .on_click(move |_e, w, cx| on_click(w, cx))
        .child(crate::ui::icons::topbar(icon, color))
        .child(label)
}

/// 渲染「⋯」下拉菜单（锚在顶栏下方，弹出层浮在内容上）。
pub fn render(state: &AppState, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let ui = state.ui.clone();
    let ui_set = ui.clone();
    let ui_manual = ui.clone();
    let ui_design = ui.clone();
    let ui_log = ui.clone();
    let st_log = state.clone();
    let ui_close = ui.clone();

    let card = div().w(px(240.)).mt(px(8.))
        .border_1().border_color(p.hairline).rounded(px(10.)).bg(p.card)
        .p(px(8.)).flex().flex_col().gap(px(2.))
        .child(menu_row("more-settings", gpui_kit::assets::IconName::Settings,
            "设置…", icon_settings(dark), move |_w, _cx| {
                ui_set.update(|s| { s.dialog = Dialog::Settings; s.settings_tab = 0; });
            }))
        .child(menu_row("more-log", gpui_kit::assets::IconName::List,
            "系统日志", icon_log(dark), move |_w, _cx| {
                ui_log.update(|s| { s.dialog = Dialog::None; s.more_menu_open = false; });
                st_log.set_page("log");
            }))
        .child(div().w_full().h(px(1.)).bg(p.divider))
        .child(menu_row("more-manual", gpui_kit::assets::IconName::BookOpen,
            "用户手册", icon_manual(dark), move |_w, _cx| {
                ui_manual.update(|s| { s.dialog = Dialog::Doc(false); s.doc_design = false; s.doc_topic = 0; s.doc_item = 0; });
            }))
        .child(menu_row("more-design", gpui_kit::assets::IconName::BookMarked,
            "系统设计", icon_design(dark), move |_w, _cx| {
                ui_design.update(|s| { s.dialog = Dialog::Doc(true); s.doc_design = true; s.doc_topic = 0; s.doc_item = 0; });
            }));

    let _ = &ui_close;
    div().id("more-menu-overlay").absolute().inset_0().flex().flex_col()
        .items_end().justify_start()
        .child(div().mr(px(16.)).child(card))
}
