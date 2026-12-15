//! 输入框集合：视图持有的 InputState Entity（GPUI 内置 IME，支持中文）。
//! InputState 绑定视图线程，不能放 AppState，故集中在 MainWindow 里持有。
//! 对应原壳各 TextBox / PasswordBox。

use gpui_kit::prelude::*;
use gpui_kit::component::input::InputState;
use gpui_kit::{px, App, Entity, Hsla, IntoElement, Window};

use crate::app_state::AppState;
use crate::ui::metrics::{px_v, FS_12};

/// 所有可编辑输入框（在 MainWindow 构造时创建，随视图生命周期存活）。
pub struct Inputs {
    /// 账号编辑：手机号
    pub phone: Entity<InputState>,
    /// 账号编辑：密码（掩码）
    pub password: Entity<InputState>,
    /// 步骤4：服务器地址
    pub server_url: Entity<InputState>,
    /// 步骤5：Token 申请说明
    pub token_desc: Entity<InputState>,
    /// 实盘账户卡草稿：账户名称
    pub account_label: Entity<InputState>,
    /// 实盘账户卡草稿：资金账号
    pub trade_account: Entity<InputState>,
    /// 实盘账户卡草稿：交易密码
    pub trade_password: Entity<InputState>,
    /// 实盘账户卡草稿：快期账号
    pub tq_account: Entity<InputState>,
    /// 实盘账户卡草稿：快期密码
    pub tq_password: Entity<InputState>,
    /// 实盘账户卡草稿：仓位乘数
    pub lot_multiplier: Entity<InputState>,
    /// 密码是否显示（眼睛）
    pub password_shown: bool,
}

impl Inputs {
    pub fn new(window: &mut Window, cx: &mut App, state: &AppState) -> Self {
        let server_url = state.with_data(|d| d.config.server_url.clone());
        let phone = state.with_data(|d| d.accounts.first().map(|a| a.tq_account.clone()).unwrap_or_default());
        let mut mk = |initial: &str, placeholder: &str| {
            cx.new(|cx| {
                let mut st = InputState::new(window, cx).placeholder(placeholder.to_string());
                if !initial.is_empty() { st.set_value(initial.to_string(), window, cx); }
                st
            })
        };
        Self {
            phone: mk(&phone, "手机号"),
            password: mk("", "密码"),
            server_url: mk(&server_url, crate::ui::content::DEFAULT_SERVER),
            token_desc: mk("", "例如：iTrader 智能交易系统"),
            account_label: mk("", "账户名称（如：光大-主力）"),
            trade_account: mk("", "资金账号 (实盘必填)"),
            trade_password: mk("", "交易密码 (实盘必填)"),
            tq_account: mk("", "快期账号"),
            tq_password: mk("", "快期密码"),
            lot_multiplier: mk("1", "0 = 关闭（按服务器目标仓位执行），输入正整数启用"),
            password_shown: false,
        }
    }

    pub fn value(&self, which: &str, cx: &App) -> String {
        let e = match which {
            "phone" => &self.phone,
            "password" => &self.password,
            "server_url" => &self.server_url,
            "token_desc" => &self.token_desc,
            "account_label" => &self.account_label,
            "trade_account" => &self.trade_account,
            "trade_password" => &self.trade_password,
            "tq_account" => &self.tq_account,
            "tq_password" => &self.tq_password,
            "lot_multiplier" => &self.lot_multiplier,
            _ => return String::new(),
        };
        e.read(cx).value().to_string()
    }
}

/// 渲染一个输入框（外观对齐 XAML：MinHeight 36、圆角4、发丝描边、12号字）。
pub fn input_view(
    state: &Entity<InputState>,
    border: Hsla,
    bg: Hsla,
    height: f32,
    width: Option<f32>,
) -> impl IntoElement {
    let input = gpui_kit::component::input::Input::new(state)
        .h(px_v(height))
        .bordered(false)
        .appearance(false)
        .bg(bg)
        .border_1().border_color(border)
        .rounded(px(4.))
        .text_size(px_v(FS_12))
        .px(px(12.));
    match width {
        Some(w) => input.w(px_v(w)).into_any_element(),
        None => input.w_full().into_any_element(),
    }
}
