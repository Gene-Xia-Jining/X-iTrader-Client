//! 逐像素对齐基准：集中原 WinUI 壳 XAML 里的所有尺寸、字号、圆角、间距、文案。
//! 所有 UI 文件从这里取常量，保证与原壳逐像素一致。

use gpui_kit::px;

// ---- 顶栏（MainWindow.xaml）----
/// 顶栏内边距（XAML Padding="16,10"）
pub const TOPBAR_PAD_X: f32 = 16.;
pub const TOPBAR_PAD_Y: f32 = 10.;
/// 顶栏上/下边框（XAML BorderThickness="0,1,0,1"）
pub const TOPBAR_BORDER: (f32, f32, f32, f32) = (0., 1., 0., 1.);

// ---- 胶囊通用（App.xaml 样式 + SimulationPage）----
pub const CAPSULE_MIN_H: f32 = 36.;
pub const CAPSULE_CORNER: f32 = 18.;
pub const CAPSULE_PAD_X: f32 = 20.;
/// 顶栏普通按钮内边距（App.xaml TopBarButtonStyle Padding="11,5"）
pub const TOPBAR_BUTTON_PAD_X: f32 = 11.;
pub const TOPBAR_BUTTON_PAD_Y: f32 = 5.;
pub const TOPBAR_BUTTON_MIN_H: f32 = 32.;
pub const TOPBAR_BUTTON_CORNER: f32 = 4.;
/// 页面级次要按钮（App.xaml PageButtonStyle：高 36、圆角 18、Padding 22,0）
pub const PAGE_BUTTON_PAD_X: f32 = 22.;
pub const PAGE_BUTTON_MIN_H: f32 = 36.;
pub const PAGE_BUTTON_CORNER: f32 = 8.;

// ---- 顶栏分隔胶囊间距 ----
pub const TOPBAR_GAP: f32 = 10.;

// ---- 字号 ----
pub const FS_11: f32 = 11.;
pub const FS_12: f32 = 12.;
pub const FS_13: f32 = 13.;
pub const FS_14: f32 = 14.;
pub const FS_15: f32 = 15.;
pub const FS_16: f32 = 16.;
pub const FS_17: f32 = 17.;

// ---- 状态栏（MainWindow.xaml）----
pub const STATUSBAR_PAD_X: f32 = 14.;
pub const STATUSBAR_BORDER: (f32, f32, f32, f32) = (0., 1., 0., 0.);

// ---- 页面 padding ----
pub const PAGE_PAD: f32 = 24.;
pub const PAGE_SPACING: f32 = 16.;

// ---- 卡片（多处使用）----
pub const CARD_PAD: f32 = 20.;
pub const CARD_CORNER: f32 = 18.;
pub const CARD_BORDER: f32 = 1.;
/// 账户卡内边距（AccountCard.xaml Padding="16,14"）
pub const ACCOUNT_CARD_PAD_X: f32 = 16.;
pub const ACCOUNT_CARD_PAD_Y: f32 = 14.;
pub const ACCOUNT_CARD_SPACING: f32 = 10.;

// ---- 弹窗（SimulationPage DialogOverlay）----
pub const DIALOG_OVERLAY_BG: f32 = 0.2; // #33000000 → alpha 0x33/0xFF
pub const DIALOG_W: f32 = 860.;
pub const DIALOG_MAX_H: f32 = 700.;
pub const DIALOG_MARGIN_TOP: f32 = 24.;
pub const DIALOG_MARGIN_BOTTOM: f32 = 24.;
pub const DIALOG_PAD: f32 = 20.;
pub const DIALOG_CORNER: f32 = 14.;
pub const DIALOG_SPACING: f32 = 12.;
pub const DIALOG_TITLE_FS: f32 = 16.;
pub const DIALOG_CLOSE_PAD_X: f32 = 14.;
pub const DIALOG_CLOSE_MIN_H: f32 = 32.;

// ---- 步进胶囊（步骤 1-7 里的下载/申请/选品种胶囊）----
pub const STEP_CAPSULE_PAD_X: f32 = 12.;
pub const STEP_CAPSULE_CORNER: f32 = 15.;
pub const STEP_CAPSULE_MIN_H: f32 = 30.;
pub const STEP_GAP: f32 = 8.;

// ---- 仓位乘数步进框（步骤 8）----
pub const STEPPER_W: f32 = 32.;
pub const STEPPER_H: f32 = 34.;
pub const STEPPER_CORNER: f32 = 8.;
pub const STEPPER_BOX_W: f32 = 46.;
pub const STEPPER_FRAME_CORNER: f32 = 8.;
pub const STEPPER_FRAME_MIN_H: f32 = 36.;

// ---- K 线区（SimulationPage）----
pub const KLINE_BORDER: f32 = 1.;
pub const KLINE_CORNER: f32 = 14.;
pub const ENTRY_ROW_GAP: f32 = 10.;
pub const MARKET_MARGIN: (f32, f32, f32, f32) = (24., 16., 24., 4.);
pub const MARKET_COLS_GAP: f32 = 12.;
pub const TRADE_DETAIL_COL_W: f32 = 660.;
pub const TRADE_DETAIL_MARGIN_BOTTOM: f32 = 12.;
pub const FILTER_ROW_H: f32 = 34.;

// ---- 品种/K线品种弹层 ----
pub const SYMBOL_DIALOG_W: f32 = 620.;
pub const SYMBOL_DIALOG_BODY_MAX_H: f32 = 460.;
pub const KLINE_SYMBOL_DIALOG_W: f32 = 640.;
pub const KLINE_SYMBOL_DIALOG_H: f32 = 480.;

// ---- 日志页（TradingLogPage.xaml）----
pub const LOG_PAGE_PAD: f32 = 24.;
pub const LOG_PAGE_ROW_GAP: f32 = 16.;
pub const LOG_SCROLL_CORNER: f32 = 11.;
pub const LOG_SCROLL_PAD: f32 = 12.;
pub const LOG_FONT_SIZE: f32 = 12.;

// ---- Token 页 ----
pub const TOKEN_FORM_LABEL_W: f32 = 64.;

// ---- 工具函数 ----
#[inline]
pub fn px_v(v: f32) -> gpui_kit::Pixels { px(v) }
