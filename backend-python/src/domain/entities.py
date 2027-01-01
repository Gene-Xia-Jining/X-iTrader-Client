from enum import Enum
from dataclasses import dataclass, field
from typing import Optional

class TradeCommandStatus(str, Enum):
    PENDING = "pending"
    EXECUTING = "executing"
    EXECUTED = "executed"
    FAILED = "failed"


class AccountKind(str, Enum):
    SIM = "sim"
    LIVE = "live"


@dataclass
class Account:
    """一个可独立运行的交易账户。

    kind="sim" 使用快期模拟账户（TqKq），kind="live" 使用期货公司实盘账户（TqAccount）。
    tq_account/tq_password 是快期权限账户（TqAuth），两种 kind 都要。
    symbols 是账户级品种（模拟与实盘各自独立选择）。
    strategy 是账户选择的交易策略 id（服务器 /api/strategies 目录中的 id，空 = 未选择）。

    模拟账户全局仅一个（快期多模拟账户需专业版，暂不支持）；
    实盘账户可多个，每个独立 TqApi 会话运行。
    """

    id: str
    kind: str
    label: str
    tq_account: str
    tq_password: str
    broker: str = ""
    trade_account: str = ""
    trade_password: str = ""
    symbols: list[str] = field(default_factory=list)
    strategy: str = ""
    enabled: bool = True
    # 仓位乘数：实际手数 = 单位数 × 本值，最小 1。仓位管理不可关闭——手数规则
    # （什么时候加仓、什么时候回到一个单位）在服务器，按账户所选交易策略绑定的
    # 仓位管理策略计算，客户端只提供自己的情况（单位数 / 累计盈亏 / 本单盈亏 / 乘数）
    lot_multiplier: int = 1


@dataclass
class StrategySignal:
    """服务器 /api/stream 推送的交易信号。

    字段名必须与服务器 payload 一致（target_position，不是 position）：
    服务器是最初的定义方，客户端跟着它走，避免两边各自命名后反复错位。
    """

    id: str
    symbol: str
    side: Optional[str]
    price: float
    target_position: int
    updated_at: int
    strategy_id: str = ""
    # 收盘确认策略（supertrend / 海龟 / MA 交叉）的成交定位：服务器按 iloc[-2] 收盘价
    # 判定信号、下一根开盘成交，exec_time 是那根「可成交」K 线的起点、exec_price 是
    # 它的开盘价。逐 tick 策略（1006 包络 / 比价回归）盘中即成交、不带这两个字段。
    exec_price: Optional[float] = None
    exec_time: Optional[int] = None


@dataclass
class TradeCommand:
    account_id: str
    id: str
    symbol: str
    side: Optional[str]
    price: float
    target_position: int
    received_at: int
    status: TradeCommandStatus = TradeCommandStatus.PENDING
    executed_at: Optional[int] = None
    order_id: Optional[str] = None
    error: Optional[str] = None
    # 实际下发的目标手数（含符号）：信号里的 target_position 是服务器的方向基准，
    # 开启仓位乘数后两者不再相等，留痕便于事后核对
    actual_target: Optional[int] = None
    # 成交定位（信号 exec_time / exec_price 的原样落库）：失败信号要在 K 线上标出
    # 是哪一根、什么价位。重启后仍能标，所以必须持久化而不是只放内存事件里。
    exec_time: Optional[int] = None
    exec_price: Optional[float] = None


@dataclass
class PositionState:
    """一个（账户, 品种）的仓位管理状态。

    units 是当前单位倍数（初值 1，永不小于 1），total_profit 是从启用本功能起
    累计的已实现盈亏（只在平仓 / 反手结算时更新）。high_water 是高水位（最高余额，
    初始 0、只增不减）：结算后累计 ≥ 高水位才算「总体盈利」——回本、恰好回到前高
    也算；移仓盈亏计入累计并同步抬高它，但不推进 / 不复位单位数。都必须持久化：
    重启丢失会让规则失效，且无法从柜台数据反推（close_profit 按日重置、成交无
    单笔盈亏字段）。

    规则本身在服务器：客户端每次把自己的情况（单位数 / 累计盈亏 / 高水位 / 本单
    盈亏 / 乘数）传上去，由服务器按交易策略绑定的仓位管理策略结算并返回手数。
    """

    account_id: str
    symbol: str
    units: int = 1
    total_profit: float = 0.0
    high_water: float = 0.0
    updated_at: int = 0
    # 已平仓但还没结算成的盈亏，逐笔保存：平仓后向服务器取手数失败时留在这里，
    # 下一次取手数时一并补结算。逐笔而不是相加——连亏两单在「亏损加仓」下要加
    # 两个单位，合成一笔只会加一个
    pending_profits: list[float] = field(default_factory=list)


@dataclass(frozen=True)
class SizingResult:
    """服务器按仓位管理策略算出的结果；客户端不含规则，只认这个。

    units / total_profit / high_water 是结算后应写回的状态，lots 是下一单的手数
    （不带符号）。target_position / signal_id 是该品种在该策略上的当前方向与信号
    id（服务器没有信号过为 None），供容错巡检核对自己有没有错过信号。
    """

    units: int
    total_profit: float
    lots: int
    action: str
    sizing_id: str
    sizing_name: str
    fault_tolerance_id: str
    fault_tolerance_name: str
    rollover_mode_id: str = ""
    rollover_mode_name: str = ""
    # 该策略绑定的仓位策略是否开启「持仓保本平仓重开」：引擎据此决定要不要做
    # 持仓浮盈巡检（服务器规则本体仍不下发，只传这一个开关）
    breakeven_reopen: bool = False
    # 结算后的高水位（最高余额，只增不减）；旧服务器不返回时按 0（判据退化为累计 ≥ 0）
    high_water: float = 0.0
    target_position: Optional[int] = None
    signal_id: Optional[str] = None
    # 逐笔结算的说明文本，只用于日志与留痕
    settlements: tuple = ()


@dataclass(frozen=True)
class CurrentSignal:
    """服务器上某品种在某策略的当前信号（绝对仓位状态，方向 ∈ {+1, 0, -1}）。"""

    symbol: str
    target_position: int
    signal_id: str
    signal_updated_at: int = 0
    side: Optional[str] = None
    price: float = 0.0


@dataclass(frozen=True)
class CurrentSignals:
    """一次「查当前方向」的结果：各品种的当前信号 + 该策略生效的绑定。

    服务器方向不变不重推、SSE 新连接没有初始快照，所以容错巡检必须以这里的
    方向为准，不能只看本地信号表。
    """

    signals: dict[str, CurrentSignal]
    sizing_id: str = ""
    sizing_name: str = ""
    breakeven_reopen: bool = False
    fault_tolerance_id: str = ""
    fault_tolerance_name: str = ""
    rollover_mode_id: str = ""
    rollover_mode_name: str = ""


@dataclass
class PositionChange:
    """一次调仓对持仓的实际影响，供上层判断是否结算一单。

    closed_profit 只在本次平掉了持仓时有值：取调仓前该方向持仓的开仓价口径
    浮动盈亏（TqSdk 的 float_profit，定义即「相对于开仓价的盈亏」）。柜台的
    Trade 不带盈亏字段、Account.close_profit 按日重置且跨日持仓匹配不到开仓价，
    故只能用平仓前最后一刻的浮动盈亏作为这一单的结果。

    换月迁移（主连调仓时先平掉该品种所有非主力旧合约）的信息单列在
    roll_profit / roll_volume：那笔平仓是同一单的合约迁移、不是一单结束，
    上层通常只把它计入累计盈亏、不推进单位数（方案 A）。
    """

    closed_profit: Optional[float] = None
    closed_volume: int = 0
    final_position: int = 0
    roll_profit: Optional[float] = None
    roll_volume: int = 0


@dataclass
class TradingConfiguration:
    """全局配置（与账户无关的项）。账户本身在 accounts 表中，见 Account。"""

    server_url: str
    auto_trade: bool
    proxy_url: str = ""
    database_path: str = "data/client.db"
