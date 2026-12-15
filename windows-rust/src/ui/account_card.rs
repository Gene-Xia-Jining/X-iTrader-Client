//! 实盘账户卡表单：对齐 AccountCard.xaml。
//! 卡片圆角18 Padding16,14 Spacing10；字段：账户名/启用/删除 + 期货公司分组单选 +
//! 资金账号/交易密码/快期账号/快期密码 + 品种/策略胶囊 + 仓位乘数 + 保存。

use gpui_kit::prelude::*;
use gpui_kit::{div, px, IntoElement, SharedString};

use crate::app_state::AppState;
use crate::theme::Palette;
use crate::ui::metrics::*;
use crate::ui_state::UiState;

use super::inputs::Inputs;

/// 期货公司分组（与 mac BROKER_GROUPS / WinUI AccountCard 一致）。
pub const BROKER_GROUPS: &[(&str, &[&str])] = &[
    ("天勤免费版", &["宏源期货", "徽商期货", "银河期货"]),
    ("天勤专业版", &["东方汇金", "光大期货", "国泰君安"]),
];

/// 渲染新建实盘账户草稿卡（保存后由宿主移除）。
pub fn render(state: &AppState, ui: &UiState, inputs: &Inputs, dark: bool) -> impl IntoElement {
    let p = Palette::for_dark(dark);
    let broker = ui.field("broker");
    let symbols = state.with_data(|d| d.server_symbols.clone());
    let strategies = state.with_data(|d| d.server_strategies.clone());
    let sel_symbol = ui.with(|s| s.selected_symbol.clone());
    let sel_strategy = ui.with(|s| s.selected_strategy.clone());

    // 期货公司分组单选
    let mut brokers = div().flex().flex_col().gap(px(6.));
    for (group, list) in BROKER_GROUPS {
        let mut row = div().flex().flex_wrap().gap(px(8.)).items_center();
        row = row.child(div().text_size(px_v(FS_12)).text_color(p.dim).child(format!("{group}：")));
        for b in *list {
            let active = broker == *b;
            let u = ui.clone();
            let bk = (*b).to_string();
            row = row.child(
                div().id(format!("broker-{b}")).h(px(26.)).px(px(10.)).rounded(px(6.))
                    .border_1().border_color(p.hairline)
                    .bg(if active { p.sidebar_hover } else { p.canvas })
                    .flex().items_center().text_size(px_v(FS_12))
                    .text_color(if active { p.primary } else { p.ink })
                    .on_click(move |_e, w, _c| { u.set_field("broker", bk.clone()); w.refresh(); })
                    .child(*b),
            );
        }
        brokers = brokers.child(row);
    }

    // 品种胶囊（WrapPanel Spacing 10，单选）
    let mut symbol_chips = div().flex().flex_wrap().gap(px(10.));
    for sym in symbols.iter().take(40) {
        let active = sel_symbol == *sym;
        let u = ui.clone();
        let s = sym.clone();
        symbol_chips = symbol_chips.child(
            div().id(format!("ac-sym-{sym}")).h(px(30.)).px(px(14.)).rounded(px(15.))
                .border_1().border_color(p.hairline)
                .bg(if active { p.sidebar_hover } else { p.canvas })
                .flex().items_center().text_size(px_v(FS_12))
                .text_color(if active { p.primary } else { p.ink })
                .on_click(move |_e, w, _c| { u.set_field("selected_symbol", s.clone()); w.refresh(); })
                .child(state.display_symbol(sym)),
        );
    }

    // 策略胶囊
    let mut strategy_chips = div().flex().flex_wrap().gap(px(10.));
    for strat in strategies.iter().take(40) {
        let active = sel_strategy == strat.alias;
        let u = ui.clone();
        let s = strat.alias.clone();
        strategy_chips = strategy_chips.child(
            div().id(format!("ac-strat-{}", strat.id)).h(px(30.)).px(px(14.)).rounded(px(15.))
                .border_1().border_color(p.hairline)
                .bg(if active { p.sidebar_hover } else { p.canvas })
                .flex().items_center().text_size(px_v(FS_12))
                .text_color(if active { p.primary } else { p.ink })
                .on_click(move |_e, w, _c| { u.set_field("selected_strategy", s.clone()); w.refresh(); })
                .child(strat.alias.clone()),
        );
    }



    let st = state.clone();
    let u_save = ui.clone();

    div().w_full().bg(p.card).border_1().border_color(p.hairline)
        .rounded(px_v(CARD_CORNER)).px(px_v(ACCOUNT_CARD_PAD_X)).py(px_v(ACCOUNT_CARD_PAD_Y))
        .flex().flex_col().gap(px_v(ACCOUNT_CARD_SPACING))
        // 标题行：账户名 + 启用 + 删除
        .child(div().flex().items_center().gap(px(10.))
            .child(div().flex_1().child(super::inputs::input_view(&inputs.account_label, p.hairline, p.input_bg, 36., None)))
            .child(div().text_size(px_v(FS_12)).text_color(p.ink).child("启用"))
            .child(div().id("ac-delete").text_size(px_v(FS_12)).text_color(crate::theme::hex(0xE3342F)).child("删除")))
        .child(brokers)
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).child("资金账号:"))
        .child(super::inputs::input_view(&inputs.trade_account, p.hairline, p.input_bg, 36., None))
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).child("交易密码:"))
        .child(super::inputs::input_view(&inputs.trade_password, p.hairline, p.input_bg, 36., None))
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).child("快期账号:"))
        .child(super::inputs::input_view(&inputs.tq_account, p.hairline, p.input_bg, 36., None))
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).child("快期密码:"))
        .child(super::inputs::input_view(&inputs.tq_password, p.hairline, p.input_bg, 36., None))
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).child("交易品种:"))
        .child(symbol_chips)
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).child("交易策略:"))
        .child(strategy_chips)
        .child(div().text_size(px_v(FS_12)).text_color(p.ink).child("仓位乘数:"))
        .child(super::inputs::input_view(&inputs.lot_multiplier, p.hairline, p.input_bg, 36., None))
        .child(div().flex().justify_end()
            .child(div().id("ac-save").min_h(px(32.)).px(px(16.)).rounded(px(4.))
                .border_1().border_color(p.hairline).flex().items_center()
                .text_size(px_v(FS_12)).text_color(p.ink)
                .on_click({
                    let tl = inputs.account_label.clone();
                    let ta = inputs.trade_account.clone();
                    let tp = inputs.trade_password.clone();
                    let qa = inputs.tq_account.clone();
                    let qp = inputs.tq_password.clone();
                    let lm = inputs.lot_multiplier.clone();
                    move |_e, w, cx| {
                        let label = tl.read(cx).value().to_string();
                        let trade_account = ta.read(cx).value().to_string();
                        let trade_password = tp.read(cx).value().to_string();
                        let tq_account = qa.read(cx).value().to_string();
                        let tq_password = qp.read(cx).value().to_string();
                        let lot = lm.read(cx).value().to_string().parse::<i32>().unwrap_or(0);
                        let broker = u_save.field("broker");
                        let symbol = u_save.field("selected_symbol");
                        let strategy = u_save.field("selected_strategy");
                        let mut params = serde_json::Map::new();
                        params.insert("kind".into(), serde_json::Value::String("live".into()));
                        params.insert("label".into(), serde_json::Value::String(label));
                        params.insert("broker".into(), serde_json::Value::String(broker));
                        params.insert("trade_account".into(), serde_json::Value::String(trade_account));
                        params.insert("trade_password".into(), serde_json::Value::String(trade_password));
                        params.insert("tq_account".into(), serde_json::Value::String(tq_account));
                        params.insert("tq_password".into(), serde_json::Value::String(tq_password));
                        params.insert("symbols".into(), serde_json::Value::String(symbol));
                        params.insert("strategy".into(), serde_json::Value::String(strategy));
                        params.insert("lot_multiplier".into(), serde_json::Value::Number(lot.into()));
                        let st = st.clone();
                        let u = u_save.clone();
                        tokio::spawn(async move {
                            if let Err(e) = st.save_account(params).await {
                                u.set_field("account_error", e);
                                st.bump();
                            }
                        });
                        w.refresh();
                    }
                })
                .child("保存")))
}
