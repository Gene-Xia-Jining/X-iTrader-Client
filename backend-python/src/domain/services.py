from abc import ABC, abstractmethod
from typing import Callable, Optional

from .entities import PositionChange, StrategySignal


class TradingExecutor(ABC):
    @abstractmethod
    async def set_target_position(
        self, symbol: str, target_position: int, account_id: str = "",
        rollover_mode: str = "",
    ) -> PositionChange:
        """把账户在 symbol 上的持仓调到 target_position。

        rollover_mode 是服务器绑定的移仓模式：空串 / auto_migrate = 自动移仓
        （主连调仓前先平非主力残仓），natural_close = 自然结束（有老合约持仓时
        继续调老合约，不迁移）。未知模式抛异常，不猜行为。
        """
        ...

    @abstractmethod
    async def close(self) -> None: ...

    async def current_position(self, symbol: str, account_id: str = "") -> int:
        """读取该账户在 symbol 上的当前净持仓（正多负空，0 空仓）。

        引擎用它判断信号是不是反手（反手要先平旧仓、结算，再用结算后的 U
        开新仓）。读不到时应抛异常而不是返回 0：把未知持仓当空仓会绕过
        反手的结算步骤。默认返回 0 只照顾测试桩，真实执行器必须覆盖。
        """
        return 0

    def trading_time(self, symbol: str, account_id: str = "") -> Optional[dict]:
        """取该合约的交易时段表（形如 {"day": [...], "night": [...]}）。

        返回 None 表示该实现拿不到时段表，调用方应放行而不是拦截：宁可偶尔
        漏拦（执行器自身有成交确认与超时兜底），也不要把开盘期间的正常调仓
        全部误拦。同步阻塞实现由调用方放到线程里执行。
        """
        return None

    async def float_profit(self, symbol: str, account_id: str = "") -> Optional[float]:
        """当前持仓的浮动盈亏（相对开仓价），无持仓或拿不到时返回 None。

        供「持仓保本平仓重开」策略逐 tick 判定「累计已实现 + 浮盈 ≥ 高水位」：
        返回 None 时调用方不做判定（不把未知浮盈当成 0 去触发平仓）。默认实现
        只照顾测试桩，真实执行器覆盖。
        """
        return None

    def start_quote_watch(
        self, account_id: str, symbols, on_float: Callable[[str, Optional[float]], None],
        interval: float = 0.5,
    ) -> None:
        """常驻行情推进（保本平仓重开的逐 tick 驱动）。

        实现方周期性地推进行情（如 tqsdk 的 wait_update），浮盈变化时回调
        on_float(symbol, float_profit)。回调可能在实现方的线程里调用，调用方自行
        切到自己的事件循环。默认空实现（测试桩不驱动行情，靠显式巡检）。
        """
        return None

    def stop_quote_watch(self, account_id: str) -> None:
        """停掉该账户的常驻行情推进（幂等）；默认空实现。"""
        return None

