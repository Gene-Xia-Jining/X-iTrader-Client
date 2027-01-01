from abc import ABC, abstractmethod
from typing import Optional

from .entities import (
    CurrentSignals,
    PositionState,
    SizingResult,
    TradeCommand,
    TradeCommandStatus,
)

class TradeCommandRepository(ABC):
    @abstractmethod
    async def exists(self, account_id: str, command_id: str) -> bool: ...

    @abstractmethod
    async def add(self, command: TradeCommand) -> None: ...

    @abstractmethod
    async def get(self, account_id: str, command_id: str) -> Optional[TradeCommand]: ...

    async def latest_executed(self, account_id: str, symbol: str) -> Optional[TradeCommand]:
        """该账户该品种最近一条已执行（executed）的信号，供换月对账取目标手数。

        默认返回 None（测试桩不必实现）；真实仓储覆盖。
        """
        return None

    async def failed_recent(
        self, account_id: str, symbols: list[str], limit: int = 50
    ) -> list[TradeCommand]:
        """该账户在指定品种上失败的信号（按 received_at 升序），供 K 线失败标记与重试。

        默认返回空列表（测试桩不必实现）；真实仓储覆盖。
        """
        return []

    @abstractmethod
    async def set_status(
        self,
        account_id: str,
        command_id: str,
        status: TradeCommandStatus,
        error: Optional[str] = None,
        order_id: Optional[str] = None,
    ) -> None: ...

class TokenStore(ABC):
    @abstractmethod
    def have_token(self) -> bool: ...

    @abstractmethod
    def load_token(self) -> Optional[str]: ...

    @abstractmethod
    def save_token(self, token: str) -> None: ...

    @abstractmethod
    def delete_token(self) -> None: ...

class StrategyStreamClient(ABC):
    @abstractmethod
    async def stream(self): ...


class TradeHistoryRepository(ABC):
    @abstractmethod
    def save_trades(self, account_id: str, trades: list[dict]) -> None: ...

    @abstractmethod
    def query_trades(
        self, account_id: str, date_range: str = "today", limit: int = 500
    ) -> list[dict]: ...


class PositionStateRepository(ABC):
    """仓位管理状态（units / total_profit / 待结算盈亏）持久化仓储。"""

    @abstractmethod
    async def get(self, account_id: str, symbol: str) -> PositionState: ...

    @abstractmethod
    async def save(self, state: PositionState) -> None: ...


class SizingResolver(ABC):
    """向服务器取手数、查当前方向。

    仓位规则在服务器（交易策略绑定的仓位管理策略），客户端不含规则：
    开仓前把自己的情况传上去换回手数；容错巡检查服务器当前方向。
    """

    @abstractmethod
    async def resolve(
        self, strategy_id: str, symbol: str, state: PositionState, multiplier: int,
        float_profit: Optional[float] = None,
    ) -> SizingResult:
        """按 state（含待结算盈亏）结算并返回下一单手数；拿不到就抛异常，不回落。

        float_profit 是持仓期间的当前浮动盈亏（可选，用于「保本平仓重开」策略）：
        非 None 且策略绑定了该触发时，服务器可能返回 action=close_reopen（应
        平掉当前仓后同向按 1 单位重开；此时 units/lots 已复位为 1）。
        """

    async def current_targets(self, strategy_id: str, symbols: tuple[str, ...]) -> CurrentSignals:
        """查各品种在该策略上的当前方向。测试桩不必实现；真实实现覆盖。"""
        return CurrentSignals(signals={})

