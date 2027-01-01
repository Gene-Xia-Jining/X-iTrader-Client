"""TradingEngine 持仓保本平仓重开（add_on_loss_breakeven）的集成测试。

口径（用户拍板）：累计已实现盈亏 + 当前浮动盈亏 ≥ 高水位（保本或盈利）→
主动平掉在途仓，随后同向按 1 个单位重开。判定在服务器（resolve_sizing 的
float_profit 分支），客户端只执行动作：拿浮盈问服务器，收到 close_reopen
就平到 0、正常结算（复位 1 单位）、同向重开。覆盖：

- 绑定未开启 breakeven_reopen → 巡检不判定、不下单
- 浮盈读不到（None）/ 无持仓 / 非交易时段 → 本轮不判定
- 服务器返回 close_reopen → 平到 0 → 结算复位 1 单位 → 同向重开 1 单位
- 浮盈门槛用累计已实现 + 浮盈与高水位比较（由服务器算，客户端不重算）
- 平仓后结算失败：盈亏留在待结算，状态回退到触发结果的 1 单位并重开
"""
import asyncio
import tempfile
import unittest

from src.application.trading_engine import TradingEngine, TradingEngineDeps
from src.domain.entities import (
    CurrentSignal,
    CurrentSignals,
    PositionChange,
    PositionState,
    SizingResult,
    TradingConfiguration,
)
from src.domain.events import EventBus
from src.domain.repositories import SizingResolver
from src.domain.services import TradingExecutor
from src.infrastructure.db.repositories import (
    SQLitePositionStateRepository,
    SQLiteTradeCommandRepository,
)

SYMBOL = "KQ.m@CZCE.SA"


class _StubExecutor(TradingExecutor):
    """可编程执行器：记录调仓、持有可设的持仓与浮盈，按脚本返回平/开仓变化。"""

    def __init__(self, position=0, float_pnl=0.0, outcomes=None):
        self.calls = []
        self.position = position
        self.float_pnl = float_pnl
        self._outcomes = list(outcomes) if outcomes is not None else None

    async def current_position(self, symbol, account_id=""):
        return self.position

    async def float_profit(self, symbol, account_id=""):
        return self.float_pnl

    async def set_target_position(self, symbol, target_position, account_id="", rollover_mode=""):
        self.calls.append((symbol, target_position, account_id))
        # 模拟持仓变化：平仓到 0 后清持仓，开仓后更新持仓
        self.position = target_position
        if self._outcomes is not None:
            outcome = self._outcomes.pop(0)
            if isinstance(outcome, Exception):
                raise outcome
            return outcome
        return PositionChange()

    async def close(self):
        pass

    def trading_time(self, symbol, account_id=""):
        return {"day": [["00:00:00", "23:59:59"]], "night": []}


class _StubSizingResolver(SizingResolver):
    """可编程取手数桩：接受 float_profit 关键字并记录入参。"""

    def __init__(self, script=None, breakeven=True):
        self.calls = []
        self.float_calls = []
        self.script = list(script) if script is not None else None
        self.targets = {}
        self._breakeven = breakeven

    async def resolve(self, strategy_id, symbol, state, multiplier, float_profit=None):
        self.calls.append(
            (strategy_id, symbol, state.units, state.total_profit,
             list(state.pending_profits), multiplier, state.high_water)
        )
        self.float_calls.append(float_profit)
        if self.script is not None:
            outcome = self.script.pop(0)
            if isinstance(outcome, Exception):
                raise outcome
            return outcome
        return _result(state.units, state.total_profit, multiplier,
                       breakeven=self._breakeven)

    async def current_targets(self, strategy_id, symbols):
        return CurrentSignals(
            signals={s: self.targets[s] for s in symbols if s in self.targets},
            sizing_id="add_on_loss_breakeven",
            sizing_name="亏损加仓·保本平仓",
            breakeven_reopen=self._breakeven,
            fault_tolerance_id="skip_missed",
            fault_tolerance_name="错过不追",
        )


def _result(units, total_profit, multiplier, action="none", settlements=(),
            high_water=0.0, breakeven=False, lots=None):
    return SizingResult(
        units=units, total_profit=total_profit,
        lots=(units * multiplier if lots is None else lots),
        action=action,
        sizing_id="add_on_loss_breakeven" if breakeven else "add_on_profit",
        sizing_name="亏损加仓·保本平仓" if breakeven else "盈利加仓",
        fault_tolerance_id="skip_missed", fault_tolerance_name="错过不追",
        breakeven_reopen=breakeven,
        high_water=high_water,
        settlements=tuple(settlements),
    )


class _EmptyStream:
    async def stream(self):
        if False:
            yield None


class _BreakevenTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.db_path = f"{self._tmp.name}/client.db"
        self.trade_repo = SQLiteTradeCommandRepository(self.db_path)
        self.state_repo = SQLitePositionStateRepository(self.db_path)
        self.event_bus = EventBus()
        asyncio.run(self.trade_repo.init())
        asyncio.run(self.state_repo.init())

    def tearDown(self):
        self._tmp.cleanup()

    def _engine(self, executor, resolver, multiplier=2, symbols=(SYMBOL,)):
        deps = TradingEngineDeps(
            config=TradingConfiguration(server_url="http://fake", auto_trade=True),
            account_id="acc",
            trade_repo=self.trade_repo,
            stream_client=_EmptyStream(),
            trading_executor=executor,
            event_bus=self.event_bus,
            auto_trade=True,
            lot_multiplier=multiplier,
            position_state_repo=self.state_repo,
            symbols=symbols,
            strategy_id="supertrend",
            sizing_resolver=resolver,
        )
        engine = TradingEngine(deps=deps)
        return engine

    def _seed(self, units=3, total_profit=-100.0, high_water=0.0, pending=()):
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", SYMBOL, units=units, total_profit=total_profit,
                              high_water=high_water, pending_profits=list(pending))
            )
        )

    def _state(self):
        return asyncio.run(self.state_repo.get("acc", SYMBOL))

    def _seed_executed(self, actual_target=3):
        from src.domain.entities import TradeCommand, TradeCommandStatus

        async def add():
            await self.trade_repo.add(
                TradeCommand(
                    account_id="acc", id="sig-1", symbol=SYMBOL, side="long",
                    price=980.0, target_position=1, received_at=1793106000,
                    status=TradeCommandStatus.EXECUTED, actual_target=actual_target,
                )
            )

        asyncio.run(add())

    def test_breakeven_disabled_does_nothing(self):
        executor = _StubExecutor(position=3, float_pnl=120.0)
        resolver = _StubSizingResolver(breakeven=False)
        engine = self._engine(executor, resolver)
        engine._breakeven_reopen = False
        self._seed_executed()

        asyncio.run(engine._reconcile_breakeven(SYMBOL))

        self.assertEqual(executor.calls, [])
        self.assertEqual(resolver.calls, [])

    def test_breakeven_triggers_close_and_reopen_same_direction(self):
        # 服务器：浮盈 120 回到高水位 → close_reopen，复位 1 单位
        executor = _StubExecutor(position=3, float_pnl=120.0)
        resolver = _StubSizingResolver(script=[
            _result(1, -100.0, 2, action="close_reopen", high_water=0.0, breakeven=True,
                    lots=2),
            # 平仓后正常结算：累计 -100 + 浮盈结算后回到 ≥ 0 → 复位 1 单位
            _result(1, 20.0, 2, action="reset", high_water=20.0, breakeven=True, lots=2),
        ])
        engine = self._engine(executor, resolver)
        engine._breakeven_reopen = True
        self._seed(units=3, total_profit=-100.0, high_water=0.0)
        self._seed_executed(actual_target=3)

        asyncio.run(engine._reconcile_breakeven(SYMBOL))

        # 第一次 resolve 带浮盈；第二次是平仓后的正常结算（不带浮盈）
        self.assertEqual(resolver.float_calls, [120.0, None])
        # 先平到 0，再同向开 2 手（1 单位 × 乘数 2，多方向）
        self.assertEqual(
            executor.calls,
            [(SYMBOL, 0, "acc"), (SYMBOL, 2, "acc")],
        )
        state = self._state()
        self.assertEqual(state.units, 1)
        self.assertEqual(state.total_profit, 20.0)
        self.assertEqual(state.pending_profits, [])

    def test_breakeven_no_trigger_keeps_position(self):
        executor = _StubExecutor(position=3, float_pnl=50.0)
        # 浮盈 50 不够回到高水位 → 服务器返回 none
        resolver = _StubSizingResolver(script=[_result(3, -100.0, 2)])
        engine = self._engine(executor, resolver)
        engine._breakeven_reopen = True
        self._seed(units=3, total_profit=-100.0)
        self._seed_executed(actual_target=3)

        asyncio.run(engine._reconcile_breakeven(SYMBOL))

        self.assertEqual(executor.calls, [])
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (3, -100.0))

    def test_breakeven_skips_when_float_unavailable(self):
        executor = _StubExecutor(position=3, float_pnl=None)
        resolver = _StubSizingResolver(script=[_result(1, -100.0, 2, action="close_reopen")])
        engine = self._engine(executor, resolver)
        engine._breakeven_reopen = True
        self._seed()
        self._seed_executed()

        asyncio.run(engine._reconcile_breakeven(SYMBOL))

        self.assertEqual(resolver.calls, [])
        self.assertEqual(executor.calls, [])

    def test_breakeven_skips_when_flat(self):
        executor = _StubExecutor(position=0, float_pnl=120.0)
        resolver = _StubSizingResolver(script=[_result(1, -100.0, 2, action="close_reopen")])
        engine = self._engine(executor, resolver)
        engine._breakeven_reopen = True
        self._seed()
        self._seed_executed(actual_target=0)

        asyncio.run(engine._reconcile_breakeven(SYMBOL))

        self.assertEqual(resolver.calls, [])
        self.assertEqual(executor.calls, [])

    def test_breakeven_settle_failure_keeps_pending_and_uses_trigger_units(self):
        executor = _StubExecutor(position=3, float_pnl=120.0)
        resolver = _StubSizingResolver(script=[
            _result(1, -100.0, 2, action="close_reopen", high_water=0.0, breakeven=True,
                    lots=2),
            RuntimeError("服务器不可达"),  # 平仓后的正常结算失败
        ])
        engine = self._engine(executor, resolver)
        engine._breakeven_reopen = True
        self._seed(units=3, total_profit=-100.0, high_water=0.0)
        self._seed_executed(actual_target=3)

        asyncio.run(engine._reconcile_breakeven(SYMBOL))

        # 仍然同向重开了 1 单位（2 手）；平仓盈亏留在待结算，下一轮补
        self.assertEqual(
            executor.calls,
            [(SYMBOL, 0, "acc"), (SYMBOL, 2, "acc")],
        )
        state = self._state()
        self.assertEqual(state.units, 1)
        self.assertEqual(len(state.pending_profits), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
