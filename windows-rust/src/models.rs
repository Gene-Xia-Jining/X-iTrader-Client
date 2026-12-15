//! 协议数据模型（字段见 src/backend/PROTOCOL.md，对应原 AppState.cs / AccountRecords.cs）。

use serde::{Deserialize, Serialize};
use serde_json::Value;

// -------- 通用取值helpers --------

pub fn as_str(v: Option<&Value>) -> &str {
    v.and_then(Value::as_str).unwrap_or("")
}
pub fn as_bool(v: Option<&Value>) -> bool {
    v.and_then(Value::as_bool).unwrap_or(false)
}
pub fn as_f64(v: Option<&Value>) -> Option<f64> {
    v.and_then(Value::as_f64)
}
pub fn as_i64(v: Option<&Value>) -> i64 {
    as_f64(v).map(|n| n as i64).unwrap_or(0)
}
pub fn as_i32(v: Option<&Value>) -> i32 {
    as_i64(v) as i32
}
pub fn object_array(v: Option<&Value>) -> Vec<&serde_json::Map<String, Value>> {
    v.and_then(Value::as_array)
        .map(|a| a.iter().filter_map(Value::as_object).collect())
        .unwrap_or_default()
}
pub fn string_array(v: Option<&Value>) -> Vec<String> {
    v.and_then(Value::as_array)
        .map(|a| a.iter().filter_map(Value::as_str).map(str::to_owned).collect())
        .unwrap_or_default()
}

// -------- 后端发现 --------

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct BackendInfo {
    pub port: u16,
    pub token: String,
    pub pid: u32,
    #[serde(default)]
    pub version: String,
}

// -------- 日志 --------

#[derive(Debug, Clone)]
pub struct LogLine {
    pub time: String,
    pub level: String,
    pub message: String,
}

impl LogLine {
    pub fn color(&self, dark: bool) -> &'static str {
        match self.level.as_str() {
            "ERROR" => if dark { "#FF453A" } else { "#C5241F" },
            "WARNING" => if dark { "#FFD60A" } else { "#B8780A" },
            "SUCCESS" => if dark { "#30D158" } else { "#1D9552" },
            _ => if dark { "#FFFFFF" } else { "#1D1D1F" },
        }
    }
}

// -------- 账户/配置 --------

#[derive(Debug, Clone, Default)]
pub struct AccountInfo {
    pub id: String,
    pub kind: String,
    pub label: String,
    pub tq_account: String,
    pub broker: String,
    pub trade_account: String,
    pub symbols: Vec<String>,
    pub strategy: String,
    pub enabled: bool,
    pub has_tq_password: bool,
    pub has_trade_password: bool,
    pub tq_password_length: i32,
    pub trade_password_length: i32,
    pub lot_multiplier: i32,
}

impl AccountInfo {
    pub fn from(v: &serde_json::Map<String, Value>) -> Option<Self> {
        let id = as_str(v.get("id"));
        if id.is_empty() {
            return None;
        }
        Some(Self {
            id: id.to_owned(),
            kind: nonempty_or(as_str(v.get("kind")), "live").to_owned(),
            label: as_str(v.get("label")).to_owned(),
            tq_account: as_str(v.get("tq_account")).to_owned(),
            broker: as_str(v.get("broker")).to_owned(),
            trade_account: as_str(v.get("trade_account")).to_owned(),
            symbols: string_array(v.get("symbols")),
            strategy: as_str(v.get("strategy")).to_owned(),
            enabled: v.get("enabled").and_then(Value::as_bool).unwrap_or(true),
            has_tq_password: as_bool(v.get("has_tq_password")),
            has_trade_password: as_bool(v.get("has_trade_password")),
            tq_password_length: as_i32(v.get("tq_password_length")),
            trade_password_length: as_i32(v.get("trade_password_length")),
            lot_multiplier: as_i32(v.get("lot_multiplier")),
        })
    }
    pub fn is_sim(&self) -> bool {
        self.kind == "sim"
    }
}

fn nonempty_or<'a>(s: &'a str, fallback: &'a str) -> &'a str {
    if s.is_empty() { fallback } else { s }
}

#[derive(Debug, Clone, Default)]
pub struct ConfigInfo {
    pub server_url: String,
    pub proxy_url: String,
}
impl ConfigInfo {
    pub fn from(v: &serde_json::Map<String, Value>) -> Self {
        Self {
            server_url: as_str(v.get("server_url")).to_owned(),
            proxy_url: as_str(v.get("proxy_url")).to_owned(),
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct AccountRuntime {
    pub id: String,
    pub running: bool,
    pub server_connected: bool,
}

#[derive(Debug, Clone, Default)]
pub struct EngineStatus {
    pub auto_trade: bool,
    pub trading_active: bool,
    pub server_online: bool,
    pub server_error: String,
    pub accounts: Vec<AccountRuntime>,
}
impl EngineStatus {
    pub fn from(v: &serde_json::Map<String, Value>) -> Self {
        let accounts = object_array(v.get("accounts"))
            .into_iter()
            .filter_map(|o| {
                let id = as_str(o.get("account_id"));
                if id.is_empty() {
                    return None;
                }
                Some(AccountRuntime {
                    id: id.to_owned(),
                    running: as_bool(o.get("running")),
                    server_connected: as_bool(o.get("server_connected")),
                })
            })
            .collect();
        Self {
            auto_trade: as_bool(v.get("auto_trade")),
            trading_active: as_bool(v.get("trading_active")),
            server_online: as_bool(v.get("server_online")),
            server_error: as_str(v.get("server_error")).to_owned(),
            accounts,
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct StrategyInfo {
    pub id: String,
    pub name: String,
    pub alias: String,
    pub description: String,
}

#[derive(Debug, Clone)]
pub struct TokenRecord {
    pub id: String,
    pub description: String,
    pub status: String,
    pub created_at: Option<i64>,
    pub expires_at: Option<i64>,
    pub use_count: i32,
    pub claimable: bool,
}
impl TokenRecord {
    pub fn status_text(&self) -> &str {
        match self.status.as_str() {
            "pending" => "待审核",
            "approved" => "已通过",
            "rejected" => "已拒绝",
            other => other,
        }
    }
    pub fn from(v: &serde_json::Map<String, Value>) -> Option<Self> {
        let id = as_str(v.get("token_id"));
        if id.is_empty() {
            return None;
        }
        Some(Self {
            id: id.to_owned(),
            description: as_str(v.get("description")).to_owned(),
            status: nonempty_or(as_str(v.get("status")), "pending").to_owned(),
            created_at: as_f64(v.get("created_at")).map(|d| d as i64),
            expires_at: as_f64(v.get("expires_at")).map(|d| d as i64),
            use_count: as_i32(v.get("use_count")),
            claimable: as_bool(v.get("claimable")),
        })
    }
}

// -------- 交易记录 --------

#[derive(Debug, Clone, Default)]
pub struct AccountSnapshot {
    pub balance: Option<f64>,
    pub available: Option<f64>,
    pub margin: Option<f64>,
    pub float_profit: Option<f64>,
    pub position_profit: Option<f64>,
    pub close_profit: Option<f64>,
    pub commission: Option<f64>,
    pub risk_ratio: Option<f64>,
    pub pre_balance: Option<f64>,
    pub static_balance: Option<f64>,
}
impl AccountSnapshot {
    pub fn from(v: Option<&serde_json::Map<String, Value>>) -> Self {
        let Some(v) = v else { return Self::default() };
        Self {
            balance: as_f64(v.get("balance")),
            available: as_f64(v.get("available")),
            margin: as_f64(v.get("margin")),
            float_profit: as_f64(v.get("float_profit")),
            position_profit: as_f64(v.get("position_profit")),
            close_profit: as_f64(v.get("close_profit")),
            commission: as_f64(v.get("commission")),
            risk_ratio: as_f64(v.get("risk_ratio")),
            pre_balance: as_f64(v.get("pre_balance")),
            static_balance: as_f64(v.get("static_balance")),
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct PositionRecord {
    pub symbol: String,
    pub direction: String,
    pub volume: i32,
    pub open_price: Option<f64>,
    pub position_price: Option<f64>,
    pub last_price: Option<f64>,
    pub float_profit: Option<f64>,
    pub commission: Option<f64>,
    pub margin: Option<f64>,
}
impl PositionRecord {
    pub fn from(v: &serde_json::Map<String, Value>) -> Option<Self> {
        let symbol = as_str(v.get("symbol"));
        if symbol.is_empty() {
            return None;
        }
        Some(Self {
            symbol: symbol.to_owned(),
            direction: as_str(v.get("direction")).to_owned(),
            volume: as_i32(v.get("volume")),
            open_price: as_f64(v.get("open_price")),
            position_price: as_f64(v.get("position_price")),
            last_price: as_f64(v.get("last_price")),
            float_profit: as_f64(v.get("float_profit")),
            commission: as_f64(v.get("commission")),
            margin: as_f64(v.get("margin")),
        })
    }
}

#[derive(Debug, Clone, Default)]
pub struct OrderRecord {
    pub id: String,
    pub symbol: String,
    pub direction_text: String,
    pub offset_text: String,
    pub volume_origin: i32,
    pub volume_left: i32,
    pub limit_price: Option<f64>,
    pub trade_price: Option<f64>,
    pub status_text: String,
    pub last_msg: String,
    pub insert_time: String,
    pub source: String,
}
impl OrderRecord {
    pub fn from(v: &serde_json::Map<String, Value>) -> Option<Self> {
        let id = as_str(v.get("order_id"));
        if id.is_empty() {
            return None;
        }
        Some(Self {
            id: id.to_owned(),
            symbol: as_str(v.get("symbol")).to_owned(),
            direction_text: as_str(v.get("direction_text")).to_owned(),
            offset_text: as_str(v.get("offset_text")).to_owned(),
            volume_origin: as_i32(v.get("volume_orign")),
            volume_left: as_i32(v.get("volume_left")),
            limit_price: as_f64(v.get("limit_price")),
            trade_price: as_f64(v.get("trade_price")),
            status_text: as_str(v.get("status_text")).to_owned(),
            last_msg: as_str(v.get("last_msg")).to_owned(),
            insert_time: as_str(v.get("insert_time")).to_owned(),
            source: nonempty_or(as_str(v.get("source")), "智能信号").to_owned(),
        })
    }
}

#[derive(Debug, Clone, Default)]
pub struct TradeRecord {
    pub id: String,
    pub order_id: String,
    pub symbol: String,
    pub direction_text: String,
    pub offset_text: String,
    pub price: Option<f64>,
    pub volume: i32,
    pub trade_time: String,
    pub realized_profit: Option<f64>,
    pub commission: Option<f64>,
    pub open_price: Option<f64>,
    pub open_time: String,
    pub source: String,
}
impl TradeRecord {
    pub fn from(v: &serde_json::Map<String, Value>) -> Option<Self> {
        let id = as_str(v.get("trade_id"));
        if id.is_empty() {
            return None;
        }
        Some(Self {
            id: id.to_owned(),
            order_id: as_str(v.get("order_id")).to_owned(),
            symbol: as_str(v.get("symbol")).to_owned(),
            direction_text: as_str(v.get("direction_text")).to_owned(),
            offset_text: as_str(v.get("offset_text")).to_owned(),
            price: as_f64(v.get("price")),
            volume: as_i32(v.get("volume")),
            trade_time: as_str(v.get("trade_time")).to_owned(),
            realized_profit: as_f64(v.get("realized_profit")),
            commission: as_f64(v.get("commission")),
            open_price: as_f64(v.get("open_price")),
            open_time: as_str(v.get("open_time")).to_owned(),
            source: nonempty_or(as_str(v.get("source")), "智能信号").to_owned(),
        })
    }
}

#[derive(Debug, Clone, Default)]
pub struct AccountRecords {
    pub id: String,
    pub kind: String,
    pub label: String,
    pub error: String,
    pub account: AccountSnapshot,
    pub positions: Vec<PositionRecord>,
    pub orders: Vec<OrderRecord>,
    pub trades: Vec<TradeRecord>,
}
impl AccountRecords {
    pub fn from(v: &serde_json::Map<String, Value>) -> Option<Self> {
        let id = as_str(v.get("account_id"));
        if id.is_empty() {
            return None;
        }
        Some(Self {
            id: id.to_owned(),
            kind: as_str(v.get("kind")).to_owned(),
            label: nonempty_or(as_str(v.get("label")), id).to_owned(),
            error: as_str(v.get("error")).to_owned(),
            account: AccountSnapshot::from(v.get("account").and_then(Value::as_object)),
            positions: object_array(v.get("positions"))
                .into_iter().filter_map(PositionRecord::from).collect(),
            orders: object_array(v.get("orders"))
                .into_iter().filter_map(OrderRecord::from).collect(),
            trades: object_array(v.get("trades"))
                .into_iter().filter_map(TradeRecord::from).collect(),
        })
    }
}

// -------- K 线 --------

#[derive(Debug, Clone, Default)]
pub struct KlineBar {
    pub datetime: i64,
    pub open: Option<f64>,
    pub high: Option<f64>,
    pub low: Option<f64>,
    pub close: Option<f64>,
    pub volume: Option<f64>,
}
impl KlineBar {
    pub fn from(v: &serde_json::Map<String, Value>) -> Option<Self> {
        let datetime = as_f64(v.get("datetime"))? as i64;
        Some(Self {
            datetime,
            open: as_f64(v.get("open")),
            high: as_f64(v.get("high")),
            low: as_f64(v.get("low")),
            close: as_f64(v.get("close")),
            volume: as_f64(v.get("volume")),
        })
    }
}

pub const KLINE_DURATIONS: &[(&str, i64)] = &[
    ("5m", 300), ("15m", 900), ("30m", 1800), ("1h", 3600), ("1d", 86400),
];
pub const DEFAULT_KLINE_SYMBOL: &str = "KQ.m@CFFEX.IH";
pub const DEFAULT_KLINE_DURATION: &str = "15m";

/// 品种码归一：KQ.m@CZCE.SA / CZCE.SA505 / SA → SA。
pub fn variety(symbol: &str) -> String {
    let code = symbol.rsplit('.').next().unwrap_or(symbol);
    let mut letters = String::new();
    for ch in code.chars() {
        if ch.is_ascii_alphabetic() {
            letters.push(ch);
        } else if !letters.is_empty() {
            break;
        }
    }
    letters
}

/// 成交类型文案：开多 / 开空 / 平多 / 平空（多=红、空=绿）。
pub fn trade_type(direction_text: &str, offset_text: &str) -> (String, bool) {
    let is_buy = direction_text.contains('买');
    let is_open = offset_text.contains('开');
    let is_long = if is_open { is_buy } else { !is_buy };
    (format!("{}{}", if is_open { "开" } else { "平" }, if is_long { "多" } else { "空" }), is_long)
}

/// 成交时间（yyyy-MM-dd HH:mm:ss[.FFF]，北京时间，无夏令时）→ 毫秒时间戳。
pub fn parse_trade_time(text: &str) -> Option<i64> {
    // 手写解析，固定 +08:00，不依赖系统时区，也不引入 chrono 的 tz 依赖。
    let bytes = text.as_bytes();
    if bytes.len() < 19 {
        return None;
    }
    let num = |a: usize, b: usize| -> Option<i64> {
        text.get(a..b)?.parse::<i64>().ok()
    };
    let year = num(0, 4)?;
    let month = num(5, 7)?;
    let day = num(8, 10)?;
    let hour = num(11, 13)?;
    let minute = num(14, 16)?;
    let second = num(17, 19)?;
    let millis = if bytes.len() >= 23 && bytes[19] == b'.' {
        num(20, 23)?
    } else {
        0
    };
    // 由于固定 UTC+8，这里用 days_from_civil 算法直接算 UTC 毫秒。
    let days = days_from_civil(year, month, day);
    Some((days * 86400 + hour * 3600 + minute * 60 + second - 8 * 3600) * 1000 + millis)
}

/// Howard Hinnant 的 days_from_civil（返回距 1970-01-01 的天数）。
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = m + if m > 2 { -3 } else { 9 };
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146097 + doe - 719468
}

/// K 线图上本账户成交标记。
#[derive(Debug, Clone)]
pub struct ChartTradeMark {
    pub time_ms: i64,
    pub is_open: bool,
    pub is_long: bool,
    pub price: f64,
    pub volume: i32,
    pub profit: Option<f64>,
}

pub fn marks_from(trades: &[TradeRecord], variety_code: &str) -> Vec<ChartTradeMark> {
    let mut marks: Vec<ChartTradeMark> = trades.iter().filter_map(|t| {
        if variety(&t.symbol) != variety_code {
            return None;
        }
        let price = t.price?;
        let time_ms = parse_trade_time(&t.trade_time)?;
        let (text, is_long) = trade_type(&t.direction_text, &t.offset_text);
        Some(ChartTradeMark {
            time_ms,
            is_open: text.starts_with('开'),
            is_long,
            price,
            volume: t.volume,
            profit: t.realized_profit,
        })
    }).collect();
    marks.sort_by_key(|m| m.time_ms);
    marks
}

/// timeMs 所在 K 线下标：最后一个 datetime <= timeMs 的位置，越界钳制到两端。
pub fn global_bar_index(bars: &[KlineBar], time_ms: i64) -> usize {
    if bars.is_empty() {
        return 0;
    }
    if time_ms < bars[0].datetime {
        return 0;
    }
    if time_ms >= bars[bars.len() - 1].datetime {
        return bars.len() - 1;
    }
    let mut lo = 0usize;
    let mut hi = bars.len() - 1;
    while lo < hi {
        let mid = (lo + hi + 1) / 2;
        if bars[mid].datetime <= time_ms {
            lo = mid;
        } else {
            hi = mid - 1;
        }
    }
    lo
}

/// 行情周期档位。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KlineDuration { pub code: &'static str, pub seconds: i64 }
impl KlineDuration {
    pub const ALL: &'static [KlineDuration] = &[
        KlineDuration { code: "5m", seconds: 300 },
        KlineDuration { code: "15m", seconds: 900 },
        KlineDuration { code: "30m", seconds: 1800 },
        KlineDuration { code: "1h", seconds: 3600 },
        KlineDuration { code: "1d", seconds: 86400 },
    ];
}

/// 品种分类过滤（对应原壳 SymbolFilter：全部/国内商品/股指/国债）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SymbolFilter { All, Commodity, Index, Bond }
impl SymbolFilter {
    pub const ALL: [SymbolFilter; 4] = [Self::All, Self::Commodity, Self::Index, Self::Bond];
    pub fn title(self) -> &'static str {
        match self { Self::All => "全部品种", Self::Commodity => "国内商品", Self::Index => "股指", Self::Bond => "国债" }
    }
    /// 中金所 IF/IH/IC/IM 股指，T/TF/TS/TL 国债，其余国内商品。
    pub fn matches(self, symbol: &str) -> bool {
        if self == Self::All { return true; }
        let code = variety(symbol).to_ascii_uppercase();
        let is_index = matches!(code.as_str(), "IF"|"IH"|"IC"|"IM");
        let is_bond = matches!(code.as_str(), "T"|"TF"|"TS"|"TL");
        match self { Self::Commodity => !is_index && !is_bond, Self::Index => is_index, Self::Bond => is_bond, _ => true }
    }
    pub fn count(self, symbols: &[String]) -> usize { symbols.iter().filter(|s| self.matches(s)).count() }
}
