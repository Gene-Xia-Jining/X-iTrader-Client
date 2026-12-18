"""TradingEngine 仓位管理与手数换算的集成测试。

覆盖应用内文档「系统设计 → 仓位管理」定义的执行链路：
- 乘数 0 = 关闭，原样执行且不写 position_state
- target=0（离场）落成 0 手，不放大
- 换算手数正确下发给执行器，并落库 trade_commands.actual_target
- 调仓成功且平掉持仓时，按本单浮盈推进 position_state（亏损中本单赚加码、总盈利复位）
- 反手（实际持仓方向与信号相反）：先平旧仓结算，再用结算后的 U 开反向仓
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
    TradeCommand,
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
    def __init__(self, change=None, fail=False, position=0, outcomes=None, stale=None):
        self.calls = []
        self._change = change or PositionChange()
        self._fail = fail
        # 当前实际净持仓（正多负空），反手判断读它，由用例显式设置
        self.position = position
        # 非空时按调用顺序逐次返回（Exception 实例表示该步抛错），
        # 用于反手「平旧仓 → 开新仓」两步拿到不同结果的场景
        self._outcomes = list(outcomes) if outcomes is not None else None
        # 换月残仓合约列表（stale_contracts 的返回值）
        self.stale = list(stale) if stale is not None else []

    async def current_position(self, symbol, account_id=""):
        return self.position

    async def set_target_position(self, symbol, target_position, account_id=""):
        self.calls.append((symbol, target_position, account_id))
        if self._outcomes is not None:
            outcome = self._outcomes.pop(0)
            if isinstance(outcome, Exception):
                raise outcome
            return outcome
        if self._fail:
            raise RuntimeError("柜台报错")
        return self._change

    async def stale_contracts(self, symbol, account_id=""):
        return list(self.stale)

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

    def _engine(self, executor, multiplier=2, symbols=()):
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
            symbols=symbols,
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

    def test_reversal_closes_old_then_opens_with_incremented_units(self):
        """反手：先平旧仓结算（亏损中本单盈利 → U+1），再用新 U 开反向仓。"""
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", "KQ.m@CZCE.SA", units=1, total_profit=-200.0)
            )
        )
        executor = _StubExecutor(
            position=2,  # 实际持有多头 2 手（1 单位 × 乘数 2）
            outcomes=[
                PositionChange(closed_profit=50.0, closed_volume=2, final_position=0),
                PositionChange(closed_profit=None, closed_volume=0, final_position=-4),
            ],
        )
        engine = self._engine(executor, multiplier=2)
        asyncio.run(engine._handle_signal(_signal(target=-1)))

        # 第一步平到 0，第二步按结算后的 2 单位 → -4 手开空（不是旧 U 的 -2）
        self.assertEqual(
            executor.calls,
            [("KQ.m@CZCE.SA", 0, "acc"), ("KQ.m@CZCE.SA", -4, "acc")],
        )
        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 2)
        self.assertAlmostEqual(state.total_profit, -150.0)
        cmd = asyncio.run(self.trade_repo.get("acc", "sig-1"))
        self.assertEqual(cmd.status, TradeCommandStatus.EXECUTED)
        self.assertEqual(cmd.actual_target, -4)

    def test_reversal_after_recovery_resets_units_before_open(self):
        """反手平旧仓后累计回到 >= 0 → U 复位 1，新仓按 1×M 开。"""
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", "KQ.m@CZCE.SA", units=3, total_profit=-500.0)
            )
        )
        executor = _StubExecutor(
            position=-6,
            outcomes=[
                PositionChange(closed_profit=500.0, closed_volume=6, final_position=0),
                PositionChange(closed_profit=None, closed_volume=0, final_position=2),
            ],
        )
        engine = self._engine(executor, multiplier=2)
        asyncio.run(engine._handle_signal(_signal(target=1)))

        self.assertEqual(
            executor.calls,
            [("KQ.m@CZCE.SA", 0, "acc"), ("KQ.m@CZCE.SA", 2, "acc")],
        )
        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 1)
        self.assertAlmostEqual(state.total_profit, 0.0)

    def test_reversal_close_failure_keeps_state(self):
        """反手第一步平旧仓失败：不结算、状态不变，不继续开新仓。"""
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", "KQ.m@CZCE.SA", units=2, total_profit=-100.0)
            )
        )
        executor = _StubExecutor(position=4, outcomes=[RuntimeError("拒单")])
        engine = self._engine(executor, multiplier=2)
        asyncio.run(engine._handle_signal(_signal(target=-1)))

        self.assertEqual(executor.calls, [("KQ.m@CZCE.SA", 0, "acc")])
        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 2)
        self.assertAlmostEqual(state.total_profit, -100.0)
        cmd = asyncio.run(self.trade_repo.get("acc", "sig-1"))
        self.assertEqual(cmd.status, TradeCommandStatus.FAILED)

    def test_reversal_open_failure_retry_opens_with_settled_units_without_resettle(self):
        """平旧成功、开新失败：状态已推进；重试时持仓为 0 只补开新仓，不二次结算。"""
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", "KQ.m@CZCE.SA", units=1, total_profit=-200.0)
            )
        )
        executor = _StubExecutor(
            position=2,
            outcomes=[
                PositionChange(closed_profit=50.0, closed_volume=2, final_position=0),
                RuntimeError("开仓超时"),
            ],
        )
        engine = self._engine(executor, multiplier=2)
        asyncio.run(engine._handle_signal(_signal(target=-1)))

        # 结算已落库（U=2、累计 -150），但信号失败
        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 2)
        self.assertAlmostEqual(state.total_profit, -150.0)
        cmd = asyncio.run(self.trade_repo.get("acc", "sig-1"))
        self.assertEqual(cmd.status, TradeCommandStatus.FAILED)
        self.assertEqual(
            executor.calls,
            [("KQ.m@CZCE.SA", 0, "acc"), ("KQ.m@CZCE.SA", -4, "acc")],
        )

        # 重试：旧仓已平，实际持仓为 0 → 不再走反手，直接按 U=2 开 -4 手
        executor.position = 0
        executor._outcomes = [
            PositionChange(closed_profit=None, closed_volume=0, final_position=-4)
        ]
        asyncio.run(engine._handle_signal(_signal(target=-1)))
        self.assertEqual(executor.calls[-1], ("KQ.m@CZCE.SA", -4, "acc"))
        self.assertEqual(len(executor.calls), 3)
        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 2)
        self.assertAlmostEqual(state.total_profit, -150.0)
        cmd = asyncio.run(self.trade_repo.get("acc", "sig-1"))
        self.assertEqual(cmd.status, TradeCommandStatus.EXECUTED)


class RolloverAccountingTest(unittest.TestCase):
    """换月迁移记账（方案 A）：旧合约平仓盈亏计入累计 but 不推进单位数 U。"""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.db_path = f"{self._tmp.name}/client.db"
        self.trade_repo = SQLiteTradeCommandRepository(self.db_path)
        self.state_repo = SQLitePositionStateRepository(self.db_path)
        asyncio.run(self.trade_repo.init())
        asyncio.run(self.state_repo.init())

    def tearDown(self):
        self._tmp.cleanup()

    def _engine(self, executor, multiplier=2, symbols=("KQ.m@CZCE.SA",)):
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
            symbols=symbols,
        )
        return TradingEngine(deps=deps)

    def test_signal_roll_profit_goes_to_total_without_changing_units(self):
        """信号调仓顺带 roll：roll_profit 计入 total_profit，U 不动（仍是 2）。"""
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", "KQ.m@CZCE.SA", units=2, total_profit=-300.0)
            )
        )
        change = PositionChange(
            closed_profit=None, closed_volume=0, final_position=2,
            roll_profit=560.0, roll_volume=1,
        )
        executor = _StubExecutor(change=change)
        engine = self._engine(executor, multiplier=2)
        asyncio.run(engine._handle_signal(_signal(target=1)))

        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 2)  # U 不被 roll 推进
        self.assertAlmostEqual(state.total_profit, 260.0)  # -300 + 560

    def test_signal_roll_profit_combined_with_real_close_settlement(self):
        """同时发生真实平仓结算（closed_volume>0）与 roll：先记 roll 再按规则结算。"""
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", "KQ.m@CZCE.SA", units=1, total_profit=-300.0)
            )
        )
        change = PositionChange(
            closed_profit=50.0, closed_volume=2, final_position=0,
            roll_profit=200.0, roll_volume=1,
        )
        executor = _StubExecutor(change=change)
        engine = self._engine(executor, multiplier=2)
        asyncio.run(engine._handle_signal(_signal(target=0)))

        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        # 先 roll：-300 + 200 = -100（仍亏）；再结算本单 +50 → 累计 -50，
        # 处于亏损且本单赚 → U+1 = 2
        self.assertEqual(state.units, 2)
        self.assertAlmostEqual(state.total_profit, -50.0)

    def test_reconcile_migrates_with_latest_executed_target(self):
        """换月对账：有残仓时按最近一条 executed 信号的 actual_target 迁移。"""
        # 历史信号：最近一条 executed 的 actual_target = 1（维持 1 手）
        cmd = TradeCommand(
            account_id="acc", id="sig-last", symbol="KQ.m@CZCE.SA", side="long",
            price=994.0, target_position=1, received_at=1797512686,
            status=TradeCommandStatus.EXECUTED, actual_target=1,
        )
        asyncio.run(self.trade_repo.add(cmd))
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", "KQ.m@CZCE.SA", units=1, total_profit=0.0)
            )
        )
        change = PositionChange(
            closed_profit=None, closed_volume=0, final_position=1,
            roll_profit=560.0, roll_volume=1,
        )
        executor = _StubExecutor(change=change, stale=["CZCE.SA701"])
        engine = self._engine(executor)

        asyncio.run(engine._reconcile_symbol("KQ.m@CZCE.SA"))

        # 迁移调用：按最近 executed 的 actual_target=1 调仓
        self.assertEqual(executor.calls, [("KQ.m@CZCE.SA", 1, "acc")])
        # 方案 A：roll 盈亏计入累计、U 不变
        state = asyncio.run(self.state_repo.get("acc", "KQ.m@CZCE.SA"))
        self.assertEqual(state.units, 1)
        self.assertAlmostEqual(state.total_profit, 560.0)

    def test_reconcile_skipped_when_no_executed_history(self):
        """没有 executed 历史（可能用户手动持仓）时不自动迁移。"""
        executor = _StubExecutor(change=PositionChange(roll_profit=100.0, roll_volume=1),
                                 stale=["CZCE.SA701"])
        engine = self._engine(executor)

        asyncio.run(engine._reconcile_symbol("KQ.m@CZCE.SA"))
        self.assertEqual(executor.calls, [])

    def test_reconcile_noop_without_stale_contracts(self):
        """无非主力残仓时不调用调仓。"""
        executor = _StubExecutor(stale=[])
        engine = self._engine(executor)
        asyncio.run(engine._reconcile_symbol("KQ.m@CZCE.SA"))
        self.assertEqual(executor.calls, [])


if __name__ == "__main__":
    unittest.main()
