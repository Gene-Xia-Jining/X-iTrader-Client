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
    # 仓位乘数：实际手数 = 单位数 × 本值。0 = 关闭仓位管理，按服务器目标仓位 1:1 执行
    lot_multiplier: int = 0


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


@dataclass
class PositionState:
    """一个（账户, 品种）的仓位管理状态。

    units 是当前单位倍数（初值 1，永不小于 1），total_profit 是从启用本功能起
    累计的已实现盈亏。两者都必须持久化：重启丢失会让规则失效，且无法从柜台
    数据反推（close_profit 按日重置、成交无单笔盈亏字段）。
    """

    account_id: str
    symbol: str
    units: int = 1
    total_profit: float = 0.0
    updated_at: int = 0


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
