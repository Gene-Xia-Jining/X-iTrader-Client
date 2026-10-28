"""TradingEngine 仓位管理与手数换算的集成测试。

覆盖 doc/POSITION-SIZING.md 定义的执行链路：
- 乘数 0 = 关闭，原样执行且不写 position_state
- target=0（离场）落成 0 手，不放大
- 换算手数正确下发给执行器，并落库 trade_commands.actual_target
- 调仓成功且平掉持仓时，按本单浮盈推进 position_state（亏损中本单赚加码、总盈利复位）
- 调仓失败时不更新 position_state
- 未平仓（同向调仓/已到位）时不推进单位数
"""
import asyncio
import datetime
import tempfile
import unittest

from src.application.trading_engine import TradingEngine, TradingEngineDeps
from src.domain.entities import (
    PositionChange,
    PositionState,
    StrategySignal,
    TradeCommandStatus,
    TradingConfiguration,
)
from src.domain.events import EventBus
from src.domain.services import TradingExecutor
from src.infrastructure.db.repositories import (
    SQLitePositionStateRepository,
    SQLiteTradeCommandRepository,
)


class _StubExecutor(TradingExecutor):
    def __init__(self, change=None, fail=False):
        self.calls = []
        self._change = change or PositionChange()
        self._fail = fail

    async def set_target_position(self, symbol, target_position, account_id=""):
        self.calls.append((symbol, target_position, account_id))
        if self._fail:
            raise RuntimeError("柜台报错")
        return self._change

    async def close(self):
        pass

    def trading_time(self, symbol, account_id=""):
        # 始终可交易
        return {"day": [["00:00:00", "23:59:59"]], "night": []}


class _EmptyStream:
    async def stream(self):
        if False:
            yield None


def _signal(signal_id="sig-1", symbol="KQ.m@CZCE.SA", target=1):
    return StrategySignal(
        id=signal_id,
        symbol=symbol,
        side="long" if target > 0 else "short",
        price=980.0,
        target_position=target,
        updated_at=1793106000,
    )


class EnginePositionSizingTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.db_path = f"{self._tmp.name}/client.db"
        self.trade_repo = SQLiteTradeCommandRepository(self.db_path)
        self.state_repo = SQLitePositionStateRepository(self.db_path)
        asyncio.run(self.trade_repo.init())
        asyncio.run(self.state_repo.init())

    def tearDown(self):
        self._tmp.cleanup()

    def _engine(self, executor, multiplier=2):
        deps = TradingEngineDeps(
            config=TradingConfiguration(server_url="http://fake", auto_trade=True),
            account_id="acc",
            trade_repo=self.trade_repo,
            stream_client=_EmptyStream(),
            trading_executor=executor,
            event_bus=EventBus(),
            auto_trade=True,
            lot_multiplier=multiplier,
            position_state_repo=self.state_repo,
        )
        return TradingEngine(deps=deps)

    def test_multiplier_zero_passes_through(self):
        """乘数 0：直接按下发 1 手，且不碰状态表。"""
        executor = _StubExecutor()
        engine = self._engine(executor, multiplier=0)
        asyncio.run(engine._handle_signal(_signal(target=1)))
        self.assertEqual(executor.calls, [("KQ.m@CZCE.SA", 1, "acc")])
        cmd = asyncio.run(self.trade_repo.get("acc", "sig-1"))
        self.assertEqual(cmd.actual_target, 1)

    def test_multiplier_scales_order_volume(self):
        """乘数 2，初值 1 单位 → 下单 2 手。"""
        executor = _StubExecutor()
        engine = self._engine(executor, multiplier=2)
        asyncio.run(engine._handle_signal(_signal(target=1)))
        self.assertEqual(executor.calls, [("KQ.m@CZCE.SA", 2, "acc")])
        cmd = asyncio.run(self.trade_repo.get("acc", "sig-1"))
        self.assertEqual(cmd.actual_target, 2)

    def test_exit_signal_is_zero_not_multiplied(self):
        """0 信号必须落成 0，不能被放大。"""
        executor = _StubExecutor()
        engine = self._engine(executor, multiplier=3)
        asyncio.run(engine._handle_signal(_signal(target=0)))
        self.assertEqual(executor.calls, [("KQ.m@CZCE.SA", 0, "acc")])

    def test_closed_loss_keeps_units_in_loss_state(self):
        """首单平仓亏损 200 → 累计 -200，units 保持 1。"""
        change = PositionChange(closed_profit=-200.0, closed_volume=1, final_position=0)
        executor = _StubExecutor(change=change)
        engine = self._engine(executor, multiplier=2)
        asyncio.run(engine._handle_signal(_signal(target=0)))

        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 1)
        self.assertAlmostEqual(state.total_profit, -200.0)

    def test_closed_win_while_in_loss_increments_units(self):
        """已在亏损状态（累计 -200）中，本单盈利 50 → units 升至 2，下一单应下 4 手。"""
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", "KQ.m@CZCE.SA", units=1, total_profit=-200.0)
            )
        )
        change = PositionChange(closed_profit=50.0, closed_volume=1, final_position=-4)
        executor = _StubExecutor(change=change)
        engine = self._engine(executor, multiplier=2)

        # 调仓时使用已有 units=1，下发 -2 手；平仓后结算 units 升至 2
        asyncio.run(engine._handle_signal(_signal(target=-1)))
        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 2)
        self.assertAlmostEqual(state.total_profit, -150.0)

        # 下一单使用新 units=2，下发 +4 手
        asyncio.run(engine._handle_signal(_signal(signal_id="sig-2", target=1)))
        self.assertEqual(executor.calls[-1], ("KQ.m@CZCE.SA", 4, "acc"))

    def test_closed_win_reaching_positive_resets_units(self):
        """亏损状态下本单大幅盈利转为总盈利 → units 立即复位到 1。"""
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", "KQ.m@CZCE.SA", units=4, total_profit=-300.0)
            )
        )
        change = PositionChange(closed_profit=500.0, closed_volume=4, final_position=0)
        executor = _StubExecutor(change=change)
        engine = self._engine(executor, multiplier=2)

        asyncio.run(engine._handle_signal(_signal(target=0)))
        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 1)
        self.assertAlmostEqual(state.total_profit, 200.0)

    def test_unclosed_trade_does_not_advance_state(self):
        """同向调仓（未平仓）不推进状态。"""
        change = PositionChange(closed_profit=None, closed_volume=0, final_position=2)
        executor = _StubExecutor(change=change)
        engine = self._engine(executor, multiplier=2)

        asyncio.run(engine._handle_signal(_signal(target=1)))
        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        # 初始未读写
        self.assertEqual(state.units, 1)
        self.assertEqual(state.total_profit, 0.0)

    def test_execution_failure_does_not_modify_state(self):
        """调仓失败不改变仓位状态。"""
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", "KQ.m@CZCE.SA", units=2, total_profit=-100.0)
            )
        )
        executor = _StubExecutor(fail=True)
        engine = self._engine(executor, multiplier=2)

        asyncio.run(engine._handle_signal(_signal(target=1)))
        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 2)
        self.assertEqual(state.total_profit, -100.0)
        cmd = asyncio.run(self.trade_repo.get("acc", "sig-1"))
        self.assertEqual(cmd.status, TradeCommandStatus.FAILED)


if __name__ == "__main__":
    unittest.main()
