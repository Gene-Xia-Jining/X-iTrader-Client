//! UI 交互状态（对应原壳各页面的 _activeDialog / 输入值 / 选择项）。
//! 集中放在共享 Mutex 里，视图点击后修改并 bump revision 触发重绘。
//! 输入控件的文本通过 InputState 同步到这里的字符串字段。

use std::sync::{Arc, Mutex};
use std::collections::HashMap;

/// 弹窗类型（Page 内的覆盖层）。
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub enum Dialog {
    #[default]
    None,
    /// 快速开始（7 步引导）
    QuickStart,
    /// 账户信息（弹窗）
    AccountInfo,
    /// 历史成交（弹窗）
    Trades,
    /// 常见问题
    Faq,
    /// 品种选择弹层
    SymbolPicker,
    /// K线品种选择弹层
    KlineSymbolPicker,
    /// 账号编辑（快期手机号/密码）
    AccountEditor,
    /// 下载链接
    Download,
    /// FAQ 详情
    FaqDetail(usize),
    /// 成交详情
    TradeDetail(usize),
    /// 帮助说明（标题, 正文）
    Help(String, String),
    /// 设置
    Settings,
    /// 用户手册 / 系统设计
    Doc(bool),
}

#[derive(Debug, Clone, Default)]
pub struct UiStateInner {
    pub dialog: Dialog,
    /// 快速开始：服务器地址输入
    pub server_url: String,
    /// 账号编辑：手机号 / 密码
    pub phone: String,
    pub password: String,
    /// Token 申请说明
    pub token_desc: String,
    /// 仓位乘数
    pub lot_multiplier: i32,
    /// 已选品种 / 策略（模拟账户）
    pub selected_symbol: String,
    pub selected_strategy: String,
    /// 明细表日期切片 / 排序
    pub date_range: String,
    pub newest_first: bool,
    /// 显示交易标记
    pub show_trade_marks: bool,
    /// 日志排序
    pub log_newest_first: bool,
    /// 明细表浮层是否展开（内置屏）
    pub detail_revealed: bool,
    /// 文档浏览器：true=系统设计 false=用户手册
    pub doc_design: bool,
    pub doc_topic: usize,
    pub doc_item: usize,
    /// 设置弹窗分类 0=通用 1=运行环境 2=应用图标
    pub settings_tab: usize,
    pub more_menu_open: bool,
    pub password_shown: bool,
    pub symbol_filter: usize,
    /// K线交互：蜡烛宽度/右端偏移/十字光标位置(px)/锚点索引/显示交易标记
    pub candle_width: f32,
    pub end_offset: usize,
    pub crosshair: Option<(f32, f32)>,
    pub anchor_index: usize,
    /// 所有输入框的值（key → text），由 InputState 的 Change 事件同步
    pub fields: HashMap<String, String>,
}

#[derive(Clone)]
pub struct UiState(Arc<Mutex<UiStateInner>>);

impl UiState {
    pub fn new() -> Self {
        Self(Arc::new(Mutex::new(UiStateInner {
            server_url: String::new(),
            date_range: "all".into(),
            newest_first: true,
            log_newest_first: true,
            show_trade_marks: true,
            lot_multiplier: 1,
            doc_design: false,
            doc_topic: 0,
            doc_item: 0,
            settings_tab: 0,
            more_menu_open: false,
            password_shown: false,
            symbol_filter: 0,
            candle_width: 4.343,
            end_offset: 0,
            crosshair: None,
            anchor_index: 0,
            fields: HashMap::new(),
            ..Default::default()
        })))
    }

    pub fn with<R>(&self, f: impl FnOnce(&UiStateInner) -> R) -> R {
        f(&self.0.lock().unwrap())
    }
    pub fn update(&self, f: impl FnOnce(&mut UiStateInner)) {
        f(&mut self.0.lock().unwrap());
    }
    pub fn dialog(&self) -> Dialog { self.with(|s| s.dialog.clone()) }
    pub fn set_dialog(&self, d: Dialog) { self.update(|s| s.dialog = d); }
    pub fn close_dialog(&self) { self.set_dialog(Dialog::None); }
    pub fn field(&self, key: &str) -> String { self.with(|s| s.fields.get(key).cloned().unwrap_or_default()) }
    pub fn set_field(&self, key: &str, value: String) { self.update(|s| { s.fields.insert(key.to_string(), value); }); }
}
