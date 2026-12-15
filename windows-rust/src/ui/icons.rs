//! 图标映射：原 WinUI 壳用 Segoe MDL2 Assets 字体字形（FontIcon.Glyph），
//! GPUI 用 GPUI Kit 打包的 Lucide 图标。MDL2 字体字形无法在 GPUI 复刻，
//! 这里按语义等价替换，尺寸与原壳一致（顶栏/入口 12px，状态栏 11px）。

use gpui_kit::prelude::*;
use gpui_kit::assets::IconName;
use gpui_kit::{div, IntoElement};
use crate::ui::metrics::{FS_11, FS_12};

/// 渲染一个图标，字号对齐原壳 FontIcon。
pub fn icon(name: IconName, size: f32, color: gpui_kit::Hsla) -> gpui_kit::AnyElement {
    div().child(name).text_size(crate::ui::metrics::px_v(size))
        .text_color(color).into_any_element()
}

/// 顶栏图标（12px，颜色由调用方通过 text_color 覆盖）。
pub fn topbar(name: IconName, color: gpui_kit::Hsla) -> impl IntoElement { icon(name, FS_12, color) }
/// 状态栏图标（11px）。
pub fn status(name: IconName, color: gpui_kit::Hsla) -> impl IntoElement { icon(name, FS_11, color) }
/// 入口胶囊图标（12px）。
pub fn entry(name: IconName, color: gpui_kit::Hsla) -> impl IntoElement { icon(name, FS_12, color) }

// ---- 顶栏与状态栏映射（对应原壳 Glyph）----
pub const IC_QUIT: IconName = IconName::Power;
pub const IC_MORE: IconName = IconName::List;
pub const IC_AUTO_TRADE: IconName = IconName::Activity;
pub const IC_THEME_SUN: IconName = IconName::Sun;
pub const IC_THEME_MOON: IconName = IconName::Moon;
pub const IC_VERSION: IconName = IconName::Bell;
pub const IC_SERVER_STATUS: IconName = IconName::Server;
pub const IC_SERVER_LINK: IconName = IconName::Terminal;
pub const IC_VERSION_STATUS: IconName = IconName::Bell;

// ---- 模拟页入口映射 ----
pub const IC_START: IconName = IconName::Wallet;
pub const IC_SYMBOL: IconName = IconName::Coins;
pub const IC_TRADE_DETAIL: IconName = IconName::Table;
pub const IC_ACCOUNT: IconName = IconName::UserRound;
pub const IC_TRADES: IconName = IconName::ArrowDown;
pub const IC_SHOW_TRADE: IconName = IconName::Eye;
pub const IC_FAQ: IconName = IconName::CircleDot;

// ---- 操作图标 ----
pub const IC_DOWNLOAD: IconName = IconName::Download;
pub const IC_TEST: IconName = IconName::Check;
pub const IC_ADD: IconName = IconName::Plus;
pub const IC_MINUS: IconName = IconName::Minus;
pub const IC_REFRESH: IconName = IconName::RefreshCw;
pub const IC_CLOSE: IconName = IconName::ArrowLeft;
pub const IC_SAVE: IconName = IconName::Save;
pub const IC_TRASH: IconName = IconName::Trash;
pub const IC_SEARCH: IconName = IconName::Search;
pub const IC_HELP: IconName = IconName::CircleDot;
pub const IC_EDIT: IconName = IconName::Key;
