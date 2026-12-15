//! 行情 K 线图：逐像素对齐 KlineChart.cs。
//! 用 GPUI canvas 自绘蜡烛+成交量+网格+成交标记；工具条周期圆弧居中、缩放移左价格区。
//! 尺寸：AxisWidth=58、TimeAxisHeight=12、LeftInset=8、RightInset=8、DefaultCandleWidth=4.343。

use gpui_kit::prelude::*;
use gpui_kit::{canvas, div, px, point, App, Bounds, IntoElement, PathBuilder, Window, StatefulInteractiveElement};

use crate::app_state::AppState;
use crate::models::{global_bar_index, marks_from, variety, KlineBar, KlineDuration};
use crate::theme::{ChartPalette, Palette};
use crate::ui::metrics::{px_v, FS_11, FS_12, KLINE_CORNER};
use crate::ui_state::UiState;

pub fn render(state: &AppState, ui: &UiState, dark: bool) -> impl IntoElement {
    let bars = state.with_data(|d| d.kline_bars.clone());
    let trades = state.with_data(|d| d.sim_trade_history.clone());
    let symbol = state.with_data(|d| d.kline_symbol.clone());
    let duration = state.with_data(|d| d.kline_duration.clone());
    let profit = state.with_data(|d| d.sim_float_profit);
    let secs = KlineDuration::ALL.iter().find(|d| d.code == duration).map(|d| d.seconds).unwrap_or(900);

    // 工具条：周期圆弧居中
    let periods = ["5m", "15m", "30m", "1h", "1d"];
    let mut pills = div().flex().items_center().gap(px(2.));
    for period in periods {
        let active = period == duration;
        pills = pills.child(
            div().h(px(24.)).px(px(10.)).rounded_full()
                .bg(if active { Palette::for_dark(dark).sidebar_hover } else { Palette::for_dark(dark).canvas })
                .flex().items_center().text_size(px_v(FS_11)).text_color(if active { Palette::for_dark(dark).primary } else { Palette::for_dark(dark).dim })
                .child(period),
        );
    }
    let period_row = div().h(px(32.)).flex().items_center().justify_center().child(pills);
    let p = Palette::for_dark(dark);
    let ui_zoom_in = ui.clone();
    let ui_zoom_out = ui.clone();
    let ui_reset = ui.clone();
    // 缩放圆钮：位于左侧价格区（对齐原壳 zoom 按钮堆）
    let zoom = div().absolute().left(px(6.)).top(px(48.)).flex().flex_col().gap(px(4.))
        .child(
            div().id("kl-zoom-in").w(px(22.)).h(px(22.)).rounded(px(11.))
                .bg(ChartPalette::zoom_button_fill(dark, false))
                .flex().items_center().justify_center().text_size(px_v(FS_12)).text_color(p.ink)
                .on_click({ let u=ui_zoom_in.clone(); move |_e,w,_c| { let cw=u.with(|s|s.candle_width)*1.4; u.update(|s|s.candle_width=cw.min(16.0)); w.refresh(); } })
                .child("+"),
        )
        .child(
            div().id("kl-zoom-out").w(px(22.)).h(px(22.)).rounded(px(11.))
                .bg(ChartPalette::zoom_button_fill(dark, false))
                .flex().items_center().justify_center().text_size(px_v(FS_12)).text_color(p.ink)
                .on_click({ let u=ui_zoom_out.clone(); move |_e,w,_c| { let cw=u.with(|s|s.candle_width)/1.4; u.update(|s|s.candle_width=cw.max(0.2)); w.refresh(); } })
                .child("−"),
        )
        .child(
            div().id("kl-reset").w(px(22.)).h(px(22.)).rounded(px(11.))
                .bg(ChartPalette::zoom_button_fill(dark, false))
                .flex().items_center().justify_center().text_size(px_v(FS_11)).text_color(p.ink)
                .on_click({ let u=ui_reset.clone(); move |_e,w,_c| { u.update(|s| { s.candle_width=4.343; s.end_offset=0; s.crosshair=None; }); w.refresh(); } })
                .child("⟳"),
        );
    let _ = (&ui_zoom_in, &ui_zoom_out, &ui_reset);

    div().h(px(360.)).w_full().flex().flex_col()
        .child(
            div().flex().items_center().justify_between()
                .child(div().text_size(px_v(FS_12)).text_color(Palette::for_dark(dark).dim).child(symbol.clone()))
                .child(period_row)
                .child(div().text_size(px_v(FS_11)).text_color(match profit {
                    Some(v) if v >= 0.0 => ChartPalette::up(),
                    Some(_) => ChartPalette::down(),
                    None => Palette::for_dark(dark).dim,
                }).child(match profit { Some(v) => format!("{:+.2}", v), None => "—".into() })),
        )
        .child(
            div().flex_1().min_h(px(0.)).w_full()
                .border_1().border_color(Palette::for_dark(dark).hairline).rounded(px_v(KLINE_CORNER))
                .relative()
                .id("kline-canvas")
                .on_mouse_move({
                    let ui = ui.clone();
                    move |e: &gpui_kit::MouseMoveEvent, w: &mut Window, _c: &mut App| {
                        let pos = e.position;
                        ui.update(|s| s.crosshair = Some((pos.x.as_f32(), pos.y.as_f32())));
                        w.refresh();
                    }
                })
                .tab_index(0)
                .on_key_down({
                    let ui = ui.clone();
                    move |e: &gpui_kit::KeyDownEvent, w: &mut Window, _c: &mut App| {
                        let k = e.keystroke.key.as_str();
                        let left = k == "left" || k == "arrowleft";
                        let right = k == "right" || k == "arrowright";
                        if !(left || right) { return; }
                        let (cx, anchor) = ui.with(|s| (s.crosshair.unwrap_or((100., 100.)), s.anchor_index));
                        let x = if left { cx.0 - 20.0 } else { cx.0 + 20.0 };
                        ui.update(|s| {
                            if s.crosshair.is_none() { s.anchor_index = 0; }
                            s.crosshair = Some((x, cx.1));
                        });
                        let _ = anchor;
                        w.refresh();
                    }
                })
                .child(canvas(
                    {
                        let ui = ui.clone();
                        move |_bounds: Bounds<gpui_kit::Pixels>, _window: &mut Window, _app: &mut App| {
                            let (cw, off, cross) = ui.with(|s| (s.candle_width, s.end_offset, s.crosshair));
                            (bars, trades, symbol, secs, dark, cw, off, cross)
                        }
                    },
                    move |bounds, data, window, _app| {
                        let (bars, trades, symbol, secs, dark, cw, off, cross) = data;
                        paint(bounds, &bars, &trades, &symbol, secs, dark, cw, off, cross, window);
                    },
                ))
                .child(zoom)
        )
}

fn paint(
    bounds: Bounds<gpui_kit::Pixels>,
    bars: &[KlineBar],
    trades: &[crate::models::TradeRecord],
    symbol: &str,
    _secs: i64,
    dark: bool,
    candle_width: f32,
    end_offset: usize,
    crosshair: Option<(f32, f32)>,
    window: &mut Window,
) {
    if bars.is_empty() { return; }
    const AXIS_W: f32 = 58.0;
    const TIME_AXIS_H: f32 = 12.0;
    const LEFT_INSET: f32 = 8.0;
    const RIGHT_INSET: f32 = 8.0;
    let w = bounds.size.width.as_f32();
    let h = bounds.size.height.as_f32();
    let left = AXIS_W;
    let right = w - AXIS_W - RIGHT_INSET;
    let top = 8.0f32;
    let vol_bottom = h - TIME_AXIS_H - 4.0;
    let price_bottom = vol_bottom - (h - TIME_AXIS_H - 8.0) * 0.24f32;
    let plot_h = price_bottom - top;
    let n = bars.len().min(400);
    if right <= left || plot_h <= 0.0 { return; }

    let mut hi = f64::NEG_INFINITY;
    let mut lo = f64::INFINITY;
    let mut vol_max = 0.0f64;
    for bar in &bars[bars.len() - n..] {
        if let Some(v) = bar.high { hi = hi.max(v); }
        if let Some(v) = bar.low { lo = lo.min(v); }
        if let Some(v) = bar.volume { vol_max = vol_max.max(v); }
    }
    if !hi.is_finite() || !lo.is_finite() || hi <= lo { return; }
    let price_y = |price: f64| -> f32 { (top as f64 + (hi - price) / (hi - lo) * plot_h as f64) as f32 };
    let _ = (candle_width, end_offset);
    let step = ((right - left) / n as f32) as f64;
    let body_w = (step.max(1.0) * 0.7) as f32;

    // 网格线
    let mut grid = PathBuilder::stroke(px(1.0));
    for i in 0..=4 {
        let y = top + plot_h * i as f32 / 4.0;
        grid.move_to(point(px(left), px(y)));
        grid.line_to(point(px(right), px(y)));
    }
    if let Ok(path) = grid.build() { window.paint_path(path, ChartPalette::grid(dark)); }

    let (up, down) = (ChartPalette::up(), ChartPalette::down());
    let start = bars.len() - n;
    for (i, bar) in bars[start..].iter().enumerate() {
        let (Some(o), Some(c), Some(hh), Some(ll)) = (bar.open, bar.close, bar.high, bar.low) else { continue };
        let x = left + i as f32 * step as f32 + step as f32 / 2.0;
        let color = if c >= o { up } else { down };
        // 影线
        let mut wick = PathBuilder::stroke(px(1.0));
        wick.move_to(point(px(x), px(price_y(hh))));
        wick.line_to(point(px(x), px(price_y(ll))));
        if let Ok(path) = wick.build() { window.paint_path(path, color); }
        // 实体
        let y1 = price_y(o.max(c));
        let y2 = price_y(o.min(c));
        let mut body = PathBuilder::fill();
        body.move_to(point(px(x - body_w / 2.0), px(y1)));
        body.line_to(point(px(x + body_w / 2.0), px(y1)));
        body.line_to(point(px(x + body_w / 2.0), px(y2.max(y1 + 1.0))));
        body.line_to(point(px(x - body_w / 2.0), px(y2.max(y1 + 1.0))));
        body.close();
        if let Ok(path) = body.build() { window.paint_path(path, color); }
        // 成交量
        if let Some(v) = bar.volume {
            if vol_max > 0.0 {
                let vh = (v / vol_max * (vol_bottom - price_bottom - 4.0) as f64) as f32;
                let mut vol = PathBuilder::fill();
                vol.move_to(point(px(x - body_w / 2.0), px(vol_bottom)));
                vol.line_to(point(px(x + body_w / 2.0), px(vol_bottom)));
                vol.line_to(point(px(x + body_w / 2.0), px(vol_bottom - vh.max(1.0))));
                vol.line_to(point(px(x - body_w / 2.0), px(vol_bottom - vh.max(1.0))));
                vol.close();
                if let Ok(path) = vol.build() { window.paint_path(path, color); }
            }
        }
    }

    // 成交标记
    let marks = marks_from(trades, &variety(symbol));
    for mark in marks {
        let idx = global_bar_index(bars, mark.time_ms);
        if idx < start || idx >= bars.len() { continue; }
        let x = left + (idx - start) as f32 * step as f32 + step as f32 / 2.0;
        if x < left || x > right { continue; }
        let y = price_y(mark.price);
        let r = 3.0f32;
        let mut dot = PathBuilder::fill();
        dot.move_to(point(px(x), px(y - r)));
        dot.line_to(point(px(x + r), px(y)));
        dot.line_to(point(px(x), px(y + r)));
        dot.line_to(point(px(x - r), px(y)));
        dot.close();
        let color = if mark.is_long { up } else { down };
        if let Ok(path) = dot.build() { window.paint_path(path, color); }
    }

    // 十字光标：垂直/水平虚线（对齐 KlineChart.cs 的 crossPath）
    if let Some((cx, cy)) = crosshair {
        let mut cross = PathBuilder::stroke(px(1.0)).dash_array(&[px(3.0), px(3.0)]);
        cross.move_to(point(px(cx), px(top)));
        cross.line_to(point(px(cx), px(vol_bottom)));
        cross.move_to(point(px(left), px(cy)));
        cross.line_to(point(px(right), px(cy)));
        if let Ok(path) = cross.build() { window.paint_path(path, ChartPalette::axis_text(dark)); }
    }
}
