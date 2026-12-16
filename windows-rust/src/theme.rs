//! 设计令牌（对应原 ThemeTokens.cs / ChartPalette.cs，与 mac 壳 Theme.swift 对齐）。
//! 浅色=暖羊皮卷、深色=蓝灰石板；红涨绿跌为固定色。
//! 注意：GPUI 壳不使用窗口毛玻璃，骨架层一律用不透明实色。

use gpui_kit::Hsla;

/// 十六进制 sRGB → Hsla（不透明）。
pub fn hex(value: u32) -> Hsla {
    gpui_kit::rgb(value).into()
}

/// 带 alpha 的十六进制 sRGB → Hsla。
pub fn rgba(value: u32, alpha: f32) -> Hsla {
    let mut c: Hsla = gpui_kit::rgb(value).into();
    c.a = alpha;
    c
}

#[derive(Debug, Clone)]
pub struct Palette {
    pub canvas: Hsla,
    pub title_bar: Hsla,
    pub chrome: Hsla,
    pub top_bar: Hsla,
    pub card: Hsla,
    pub hairline: Hsla,
    pub divider: Hsla,
    pub ink: Hsla,
    pub dim: Hsla,
    pub primary: Hsla,
    pub primary_foreground: Hsla,
    pub primary_hover: Hsla,
    pub danger: Hsla,
    pub success: Hsla,
    pub success_hover: Hsla,
    pub input_bg: Hsla,
    pub sidebar_hover: Hsla,
    pub sidebar_selected: Hsla,
    pub log_bg: Hsla,
    pub soft: Hsla,
    pub warning: Hsla,
}

impl Palette {
    pub fn light() -> Self {
        Self {
            canvas: hex(0xF7F2E4),
            title_bar: hex(0xD4CAB3),
            chrome: hex(0xE0D8C3),
            top_bar: hex(0xE0D8C3),
            card: hex(0xFBF8EF),
            hairline: hex(0xD8D0BE),
            divider: hex(0xD8D0BE),
            ink: hex(0x171512),
            dim: hex(0x6E6860),
            primary: hex(0x242019),
            primary_foreground: hex(0xF4F1EB),
            primary_hover: hex(0x39352D),
            danger: hex(0xDB2624),
            success: hex(0x218C54),
            success_hover: hex(0x369662),
            input_bg: hex(0xFBF8EF),
            sidebar_hover: hex(0xECE5D3),
            sidebar_selected: hex(0x242019),
            log_bg: hex(0xECE5D3),
            soft: hex(0xECE5D3),
            warning: hex(0xE59E0A),
        }
    }

    pub fn dark() -> Self {
        Self {
            canvas: hex(0x474D59),
            title_bar: hex(0x1A1E25),
            chrome: hex(0x2E333E),
            top_bar: hex(0x2E333E),
            card: hex(0x505662),
            hairline: rgba(0xFFFFFF, 0.10),
            divider: rgba(0xFFFFFF, 0.10),
            ink: hex(0xD8DADE),
            dim: hex(0xA4A8AC),
            primary: hex(0xDEE2E8),
            primary_foreground: hex(0x1E2126),
            primary_hover: hex(0xCFD3DA),
            danger: hex(0xE16F6F),
            success: hex(0x4AC975),
            success_hover: hex(0x4ABD72),
            input_bg: hex(0x505662),
            sidebar_hover: hex(0x3C424E),
            sidebar_selected: hex(0xDEE2E8),
            log_bg: hex(0x3C424E),
            soft: hex(0x3C424E),
            warning: hex(0xFACC4A),
        }
    }

    pub fn for_dark(dark: bool) -> Self {
        if dark { Self::dark() } else { Self::light() }
    }
}

/// 窗控三枚药丸的灯色，与 mac HUDTheme.trafficRed/Yellow/Green 同值，
/// 深浅色下固定不变（顶栏「退出·最小化·全屏」）。
pub fn traffic_red() -> Hsla { hex(0xFF5F57) }
pub fn traffic_yellow() -> Hsla { hex(0xFEBC2E) }
pub fn traffic_green() -> Hsla { hex(0x28C840) }

/// 固定语义色与彩色图标。
pub fn status_green() -> Hsla { hex(0x2ECC71) }
pub fn status_red() -> Hsla { hex(0xE74C3C) }
pub fn progress_blue(dark: bool) -> Hsla { if dark { hex(0x5B8DEF) } else { hex(0x2A6BC4) } }
pub fn icon_dashboard(dark: bool) -> Hsla { if dark { hex(0x5B8DEF) } else { hex(0x2A6BC4) } }
pub fn icon_sim(dark: bool) -> Hsla { if dark { hex(0x2ECC71) } else { hex(0x1E7A46) } }
pub fn icon_live(dark: bool) -> Hsla { if dark { hex(0xF0913C) } else { hex(0xB0540F) } }
pub fn icon_log(dark: bool) -> Hsla { if dark { hex(0xA78BFA) } else { hex(0x7350C8) } }
pub fn icon_theme(dark: bool) -> Hsla { if dark { hex(0xF5C044) } else { hex(0x9A6805) } }
pub fn icon_manual(dark: bool) -> Hsla { if dark { hex(0x22B8CF) } else { hex(0x0E7490) } }
pub fn icon_design(dark: bool) -> Hsla { if dark { hex(0x818CF8) } else { hex(0x4338CA) } }
pub fn icon_settings(dark: bool) -> Hsla { if dark { hex(0x94A3B8) } else { hex(0x475569) } }

/// 图表配色。
pub struct ChartPalette;
impl ChartPalette {
    pub fn up() -> Hsla { hex(0xE0524D) }
    pub fn down() -> Hsla { hex(0x4EB87A) }
    pub fn background(dark: bool) -> Hsla { if dark { hex(0x2A2E39) } else { Palette::light().card } }
    pub fn info_text(dark: bool) -> Hsla { if dark { hex(0xD8DCE6) } else { Palette::light().ink } }
    pub fn dim_text(dark: bool) -> Hsla { if dark { hex(0x8A919E) } else { Palette::light().dim } }
    pub fn axis_text(dark: bool) -> Hsla { if dark { hex(0x9AA1AC) } else { hex(0x4A443A) } }
    pub fn grid(dark: bool) -> Hsla { if dark { rgba(0xFFFFFF, 0.07) } else { rgba(0x242019, 0.30) } }
    pub fn header_fill(dark: bool) -> Hsla { if dark { rgba(0xFFFFFF, 0.04) } else { rgba(0x242019, 0.02) } }
    pub fn row_fill(dark: bool, selected: bool) -> Hsla {
        if dark { rgba(0xFFFFFF, if selected { 0.08 } else { 0.02 }) }
        else { rgba(0x242019, if selected { 0.06 } else { 0.01 }) }
    }
    pub fn separator(dark: bool) -> Hsla { if dark { rgba(0xFFFFFF, 0.06) } else { hex(0xD8D0BE) } }
    pub fn chip_fill(dark: bool) -> Hsla { if dark { rgba(0xDEE2E8, 0.06) } else { rgba(0x242019, 0.04) } }
    pub fn zoom_button_fill(dark: bool, hovering: bool) -> Hsla {
        rgba(if dark { 0xDEE2E8 } else { 0x242019 }, if hovering { 0.16 } else { 0.08 })
    }
}
