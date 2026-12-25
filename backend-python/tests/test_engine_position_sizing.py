"""TradingEngine 的仓位管理与容错对账的集成测试。

仓位规则在服务器：客户端开仓前把自己的情况传上去换回手数（SizingResolver），
平仓不依赖服务器；持仓与策略当前方向不一致时按容错模式处理。覆盖：

- 开仓手数来自服务器；拿不到手数就不开仓，不回落
- 离场必须真平仓到 0，不需要手数；平仓后结算失败不影响已完成的平仓
- 反手：先平旧仓（不等服务器）→ 结算并取手数 → 开新仓；取手数失败停在空仓
- 待结算盈亏逐笔补结算；换月迁移盈亏计入累计、不参与结算
- 容错模式「错过不追」：空仓不动、同向不动、方向不一致立即平仓且不做反手
- 对账查询与信号执行互斥；查方向失败退避；纯手动品种不碰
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
    StrategySignal,
    TradeCommand,
    TradeCommandStatus,
    TradingConfiguration,
)
from src.domain.events import EventBus
from src.domain.repositories import SizingResolver
from src.domain.services import TradingExecutor
from src.infrastructure.api.client import SizingResolveError
from src.infrastructure.db.repositories import (
    SQLitePositionStateRepository,
    SQLiteTradeCommandRepository,
)

SYMBOL = "KQ.m@CZCE.SA"


class _StubExecutor(TradingExecutor):
    def __init__(self, change=None, fail=False, position=0, outcomes=None, stale=None):
        self.calls = []
        self.rollover_modes = []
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

    async def set_target_position(self, symbol, target_position, account_id="", rollover_mode=""):
        self.calls.append((symbol, target_position, account_id))
        self.rollover_modes.append(rollover_mode)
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


class _StubSizingResolver(SizingResolver):
    """可编程的取手数桩：记下入参，按脚本返回结果 / 抛错。

    默认「原样返回」：不结算、单位数与累计盈亏不变，手数 = 单位数 × 乘数。
    """

    def __init__(self, script=None, fault_id="skip_missed", fault_name="错过不追"):
        # 每次 resolve 收到的 (strategy_id, symbol, units, total_profit, pending_profits, multiplier, high_water)
        self.calls = []
        # 每项是 SizingResult 或 Exception，按调用顺序消费
        self.script = list(script) if script is not None else None
        self.target_calls = []
        self.targets = {}
        self.target_error = None
        self._fault_id = fault_id
        self._fault_name = fault_name

    async def resolve(self, strategy_id, symbol, state, multiplier):
        self.calls.append(
            (strategy_id, symbol, state.units, state.total_profit,
             list(state.pending_profits), multiplier, state.high_water)
        )
        if self.script is not None:
            outcome = self.script.pop(0)
            if isinstance(outcome, Exception):
                raise outcome
            return outcome
        return _result(state.units, state.total_profit, multiplier, fault=self._fault_name,
                       high_water=state.high_water)

    async def current_targets(self, strategy_id, symbols):
        self.target_calls.append((strategy_id, tuple(symbols)))
        if self.target_error is not None:
            raise self.target_error
        return CurrentSignals(
            signals={s: self.targets[s] for s in symbols if s in self.targets},
            sizing_id="add_on_profit",
            sizing_name="盈利加仓",
            fault_tolerance_id=self._fault_id,
            fault_tolerance_name=self._fault_name,
        )


def _result(units, total_profit, multiplier, action="none", settlements=(), fault="错过不追",
            high_water=0.0):
    return SizingResult(
        units=units, total_profit=total_profit, lots=units * multiplier, action=action,
        sizing_id="add_on_profit", sizing_name="盈利加仓",
        fault_tolerance_id="skip_missed", fault_tolerance_name=fault,
        high_water=high_water,
        settlements=tuple(settlements),
    )


def _server_signal(target, signal_id="srv-1"):
    side = None if target == 0 else ("long" if target > 0 else "short")
    return CurrentSignal(
        symbol=SYMBOL, target_position=target, signal_id=signal_id,
        signal_updated_at=1797512686, side=side, price=980.0,
    )


def _make_slow_targets(original, queried, release):
    """包一层慢查询：先告知「查到了」，再挂住等放行——用来验证对账持着信号锁。"""

    async def slow_targets(strategy_id, symbols):
        queried.set()
        await release.wait()
        return await original(strategy_id, symbols)

    return slow_targets


class _EmptyStream:
    async def stream(self):
        if False:
            yield None


def _signal(signal_id="sig-1", symbol=SYMBOL, target=1):
    return StrategySignal(
        id=signal_id,
        symbol=symbol,
        side="long" if target > 0 else "short",
        price=980.0,
        target_position=target,
        updated_at=1793106000,
    )


def _closed(profit, volume, final_position=0, roll_profit=None, roll_volume=0):
    return PositionChange(
        closed_profit=profit, closed_volume=volume, final_position=final_position,
        roll_profit=roll_profit, roll_volume=roll_volume,
    )


class _EngineTestCase(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.db_path = f"{self._tmp.name}/client.db"
        self.trade_repo = SQLiteTradeCommandRepository(self.db_path)
        self.state_repo = SQLitePositionStateRepository(self.db_path)
        asyncio.run(self.trade_repo.init())
        asyncio.run(self.state_repo.init())

    def tearDown(self):
        self._tmp.cleanup()

    def _engine(self, executor, resolver, multiplier=2, symbols=(), strategy_id="supertrend"):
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
            strategy_id=strategy_id,
            sizing_resolver=resolver,
        )
        return TradingEngine(deps=deps)

    def _state(self, symbol=SYMBOL):
        return asyncio.run(self.state_repo.get("acc", symbol))

    def _seed(self, units=1, total_profit=0.0, pending=(), high_water=0.0):
        asyncio.run(
            self.state_repo.save(
                PositionState("acc", SYMBOL, units=units, total_profit=total_profit,
                              high_water=high_water, pending_profits=list(pending))
            )
        )

    def _command(self, signal_id="sig-1"):
        return asyncio.run(self.trade_repo.get("acc", signal_id))


class OpenAndCloseTest(_EngineTestCase):
    def test_open_uses_lots_from_server(self):
        """开仓手数来自服务器：传自己的情况上去，按返回的 lots 带方向下单。"""
        resolver = _StubSizingResolver(script=[_result(3, -120.0, 2)])
        executor = _StubExecutor()
        engine = self._engine(executor, resolver, multiplier=2)

        asyncio.run(engine._handle_signal(_signal(target=-1)))

        self.assertEqual(resolver.calls, [("supertrend", SYMBOL, 1, 0.0, [], 2, 0.0)])
        self.assertEqual(executor.calls, [(SYMBOL, -6, "acc")])
        cmd = self._command()
        self.assertEqual((cmd.status, cmd.actual_target), (TradeCommandStatus.EXECUTED, -6))
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (3, -120.0))

    def test_multiplier_is_forwarded_and_never_below_one(self):
        """乘数原样传给服务器；小于 1 的乘数按 1 处理（仓位管理不可关闭）。"""
        resolver = _StubSizingResolver()
        executor = _StubExecutor()
        engine = self._engine(executor, resolver, multiplier=0)

        asyncio.run(engine._handle_signal(_signal(target=1)))

        self.assertEqual(resolver.calls[0][5], 1)
        self.assertEqual(executor.calls, [(SYMBOL, 1, "acc")])

    def test_open_without_lots_is_not_executed(self):
        """拿不到手数就不开仓：不回落到任何本地规则或默认手数，信号记 failed。"""
        resolver = _StubSizingResolver(script=[SizingResolveError("HTTP 502")])
        executor = _StubExecutor()
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=1)))

        self.assertEqual(executor.calls, [])
        cmd = self._command()
        self.assertEqual(cmd.status, TradeCommandStatus.FAILED)
        self.assertIn("HTTP 502", cmd.error)
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (1, 0.0))

    def test_open_without_resolver_or_strategy_is_rejected(self):
        """没选策略或没有取手数通道：开仓直接失败并说明原因。"""
        executor = _StubExecutor()
        engine = self._engine(executor, _StubSizingResolver(), strategy_id="")
        asyncio.run(engine._handle_signal(_signal(target=1)))
        self.assertEqual(executor.calls, [])
        self.assertIn("未选择交易策略", self._command().error)

    def test_exit_closes_without_server(self):
        """离场必须真平仓到 0，不需要手数：没有取手数通道也照平。"""
        executor = _StubExecutor(change=_closed(120.0, 2))
        engine = self._engine(executor, None)

        asyncio.run(engine._handle_signal(_signal(target=0)))

        self.assertEqual(executor.calls, [(SYMBOL, 0, "acc")])
        cmd = self._command()
        self.assertEqual((cmd.status, cmd.actual_target), (TradeCommandStatus.EXECUTED, 0))

    def test_exit_settlement_failure_keeps_the_close_and_the_profit(self):
        """平仓后结算失败：平仓照常成功，本单盈亏留在待结算里，下一单补。"""
        self._seed(units=1, total_profit=-200.0)
        resolver = _StubSizingResolver(script=[SizingResolveError("HTTP 502")])
        executor = _StubExecutor(change=_closed(50.0, 2))
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=0)))

        cmd = self._command()
        self.assertEqual(cmd.status, TradeCommandStatus.EXECUTED)
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (1, -200.0))
        self.assertEqual(state.pending_profits, [50.0])

    def test_next_open_settles_pending_profits_per_trade(self):
        """下一单开仓时把待结算盈亏逐笔补上，并按服务器返回写回。"""
        self._seed(units=1, total_profit=-200.0, pending=[50.0, -20.0])
        resolver = _StubSizingResolver(script=[_result(2, -170.0, 2)])
        executor = _StubExecutor()
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=1)))

        self.assertEqual(resolver.calls[0][3:5], (-200.0, [50.0, -20.0]))
        self.assertEqual(executor.calls, [(SYMBOL, 4, "acc")])
        state = self._state()
        self.assertEqual((state.units, state.total_profit, state.pending_profits), (2, -170.0, []))

    def test_exit_without_pending_profit_does_not_call_server(self):
        """空仓收到离场信号（没有盈亏要结算）：不去打扰服务器。"""
        resolver = _StubSizingResolver()
        executor = _StubExecutor()
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=0)))

        self.assertEqual(resolver.calls, [])
        self.assertEqual(self._command().status, TradeCommandStatus.EXECUTED)

    def test_execution_failure_keeps_settled_state(self):
        """开仓前结算已落库：之后执行失败不改状态，重试时不会二次结算。"""
        self._seed(units=2, total_profit=-100.0)
        executor = _StubExecutor(fail=True)
        engine = self._engine(executor, _StubSizingResolver())

        asyncio.run(engine._handle_signal(_signal(target=1)))

        state = self._state()
        self.assertEqual((state.units, state.total_profit), (2, -100.0))
        self.assertEqual(self._command().status, TradeCommandStatus.FAILED)

    def test_signal_failure_is_recorded_with_reason(self):
        resolver = _StubSizingResolver(script=[ValueError("入参不合法")])
        executor = _StubExecutor()
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=1)))

        cmd = self._command()
        self.assertEqual(cmd.status, TradeCommandStatus.FAILED)
        self.assertEqual(cmd.error, "入参不合法")


class ReversalTest(_EngineTestCase):
    def test_reversal_closes_first_then_opens_with_server_lots(self):
        """反手：先平旧仓 → 带着本单盈亏向服务器结算并取手数 → 按新手数开反向仓。"""
        self._seed(units=1, total_profit=-200.0)
        resolver = _StubSizingResolver(script=[_result(2, -150.0, 2)])
        executor = _StubExecutor(
            position=2,
            outcomes=[_closed(50.0, 2), PositionChange(final_position=-4)],
        )
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=-1)))

        self.assertEqual(executor.calls, [(SYMBOL, 0, "acc"), (SYMBOL, -4, "acc")])
        self.assertEqual(resolver.calls[0][2:5], (1, -200.0, [50.0]))
        state = self._state()
        self.assertEqual((state.units, state.total_profit, state.pending_profits), (2, -150.0, []))
        cmd = self._command()
        self.assertEqual((cmd.status, cmd.actual_target), (TradeCommandStatus.EXECUTED, -4))

    def test_reversal_after_recovery_opens_with_reset_units(self):
        """服务器判定总体已回本 → 新仓按回到 1 单位的手数开。"""
        self._seed(units=3, total_profit=-500.0)
        resolver = _StubSizingResolver(script=[_result(1, 0.0, 2, action="reset")])
        executor = _StubExecutor(
            position=-6, outcomes=[_closed(500.0, 6), PositionChange(final_position=2)],
        )
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=1)))

        self.assertEqual(executor.calls, [(SYMBOL, 0, "acc"), (SYMBOL, 2, "acc")])
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (1, 0.0))

    def test_reversal_stops_flat_when_lots_unavailable(self):
        """旧仓已平、取手数失败：停在空仓（信号 failed），盈亏进待结算、状态不推进。"""
        self._seed(units=1, total_profit=-200.0)
        resolver = _StubSizingResolver(script=[SizingResolveError("HTTP 503")])
        executor = _StubExecutor(position=2, outcomes=[_closed(50.0, 2)])
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=-1)))

        self.assertEqual(executor.calls, [(SYMBOL, 0, "acc")])
        cmd = self._command()
        self.assertEqual(cmd.status, TradeCommandStatus.FAILED)
        self.assertIn("HTTP 503", cmd.error)
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (1, -200.0))
        self.assertEqual(state.pending_profits, [50.0])

    def test_reversal_close_failure_keeps_state(self):
        """反手第一步平旧仓失败：不结算、不取手数、状态不变。"""
        self._seed(units=2, total_profit=-100.0)
        resolver = _StubSizingResolver()
        executor = _StubExecutor(position=4, outcomes=[RuntimeError("拒单")])
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=-1)))

        self.assertEqual(executor.calls, [(SYMBOL, 0, "acc")])
        self.assertEqual(resolver.calls, [])
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (2, -100.0))
        self.assertEqual(self._command().status, TradeCommandStatus.FAILED)

    def test_reversal_open_failure_retry_opens_without_resettle(self):
        """平旧成功、开新失败：结算已落库；重试时持仓为 0，只补开新仓、不再结算。"""
        self._seed(units=1, total_profit=-200.0)
        resolver = _StubSizingResolver(script=[
            _result(2, -150.0, 2), _result(2, -150.0, 2),
        ])
        executor = _StubExecutor(
            position=2,
            outcomes=[_closed(50.0, 2), RuntimeError("开仓超时")],
        )
        engine = self._engine(executor, resolver)
        asyncio.run(engine._handle_signal(_signal(target=-1)))

        state = self._state()
        self.assertEqual((state.units, state.total_profit), (2, -150.0))
        self.assertEqual(self._command().status, TradeCommandStatus.FAILED)

        executor.position = 0
        executor._outcomes = [PositionChange(final_position=-4)]
        asyncio.run(engine._handle_signal(_signal(target=-1)))

        self.assertEqual(
            executor.calls, [(SYMBOL, 0, "acc"), (SYMBOL, -4, "acc"), (SYMBOL, -4, "acc")],
        )
        # 第二次取手数时待结算已清空：没有二次结算
        self.assertEqual(resolver.calls[1][3:5], (-150.0, []))
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (2, -150.0))
        self.assertEqual(self._command().status, TradeCommandStatus.EXECUTED)

    def test_stopped_flat_reversal_is_picked_up_by_next_open(self):
        """取手数失败停在空仓后：下一笔开仓信号补结算上一单的盈亏。"""
        self._seed(units=1, total_profit=-200.0, pending=[50.0])
        resolver = _StubSizingResolver(script=[_result(2, -150.0, 2)])
        executor = _StubExecutor()
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(signal_id="sig-2", target=1)))

        self.assertEqual(resolver.calls[0][3:5], (-200.0, [50.0]))
        self.assertEqual(executor.calls, [(SYMBOL, 4, "acc")])


class RolloverAccountingTest(_EngineTestCase):
    """换月迁移记账：旧合约平仓盈亏计入累计，但不参与结算（同一单换合约不是一单结束）。"""

    def test_signal_roll_profit_goes_to_total_without_changing_units(self):
        self._seed(units=2, total_profit=-300.0, high_water=100.0)
        resolver = _StubSizingResolver()
        executor = _StubExecutor(
            change=PositionChange(final_position=4, roll_profit=560.0, roll_volume=1)
        )
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=1)))

        state = self._state()
        self.assertEqual(state.units, 2)
        self.assertAlmostEqual(state.total_profit, 260.0)
        # 移仓创新高：高水位同步抬高到新累计（260 > 100）
        self.assertAlmostEqual(state.high_water, 260.0)

    def test_roll_below_high_water_keeps_high_water(self):
        """移仓没有创出新高：累计增加但高水位不动，单位数也不动。"""
        self._seed(units=2, total_profit=100.0, high_water=500.0)
        resolver = _StubSizingResolver()
        executor = _StubExecutor(
            change=PositionChange(final_position=4, roll_profit=50.0, roll_volume=1)
        )
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=1)))

        state = self._state()
        self.assertEqual(state.units, 2)
        self.assertAlmostEqual(state.total_profit, 150.0)
        self.assertAlmostEqual(state.high_water, 500.0)

    def test_roll_profit_is_passed_to_next_settlement(self):
        """移仓后的下一单结算：取手数时带上更新后的累计与高水位。"""
        self._seed(units=1, total_profit=700.0, high_water=700.0)
        resolver = _StubSizingResolver(
            script=[_result(2, 6440.0, 2, action="add", high_water=6440.0, fault="追单")]
        )
        executor = _StubExecutor(change=_closed(840.0, 2, roll_profit=320.0, roll_volume=1))
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=0)))

        # 移仓先记入累计（700+320=1020）并抬高水位，本单 +840 再结算 → 6440 创新高
        self.assertEqual(resolver.calls[0][3:5], (1020.0, [840.0]))
        self.assertEqual(resolver.calls[0][6], 1020.0)
        state = self._state()
        self.assertEqual((state.units, state.total_profit, state.high_water), (2, 6440.0, 6440.0))

    def test_settlement_below_high_water_keeps_high_water(self):
        """结算后累计没到前高（总体亏损）：服务端返回的高水位保持，客户端原样落库。"""
        self._seed(units=1, total_profit=5800.0, high_water=5800.0, pending=[-140.0])
        resolver = _StubSizingResolver(
            script=[_result(2, 5660.0, 2, action="add", high_water=5800.0)]
        )
        executor = _StubExecutor()
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=1)))

        self.assertEqual(resolver.calls[0][3:5], (5800.0, [-140.0]))
        self.assertEqual(resolver.calls[0][6], 5800.0)
        state = self._state()
        self.assertEqual((state.units, state.total_profit, state.high_water), (2, 5660.0, 5800.0))
        self.assertEqual(state.pending_profits, [])
        self.assertEqual(executor.calls, [(SYMBOL, 4, "acc")])

    def test_exit_records_roll_before_settlement(self):
        """离场同时发生迁移盈亏与本单盈亏：先记迁移（进累计），再把本单盈亏拿去结算。"""
        self._seed(units=1, total_profit=-300.0)
        resolver = _StubSizingResolver(script=[_result(2, -50.0, 2)])
        executor = _StubExecutor(change=_closed(50.0, 2, roll_profit=200.0, roll_volume=1))
        engine = self._engine(executor, resolver)

        asyncio.run(engine._handle_signal(_signal(target=0)))

        self.assertEqual(resolver.calls[0][3:5], (-100.0, [50.0]))
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (2, -50.0))

    def test_reconcile_migrates_with_latest_executed_target(self):
        """换月对账：有残仓时按最近一条 executed 信号的 actual_target 迁移。"""
        asyncio.run(self.trade_repo.add(TradeCommand(
            account_id="acc", id="sig-last", symbol=SYMBOL, side="long",
            price=994.0, target_position=1, received_at=1797512686,
            status=TradeCommandStatus.EXECUTED, actual_target=1,
        )))
        executor = _StubExecutor(
            change=PositionChange(final_position=1, roll_profit=560.0, roll_volume=1),
            stale=["CZCE.SA701"],
        )
        engine = self._engine(executor, None, symbols=(SYMBOL,))

        asyncio.run(engine._reconcile_symbol(SYMBOL))

        self.assertEqual(executor.calls, [(SYMBOL, 1, "acc")])
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (1, 560.0))

    def test_reconcile_skipped_when_no_executed_history(self):
        """没有 executed 历史（可能用户手动持仓）时不自动迁移。"""
        executor = _StubExecutor(stale=["CZCE.SA701"])
        engine = self._engine(executor, None, symbols=(SYMBOL,))

        asyncio.run(engine._reconcile_symbol(SYMBOL))
        self.assertEqual(executor.calls, [])

    def test_reconcile_noop_without_stale_contracts(self):
        executor = _StubExecutor(stale=[])
        engine = self._engine(executor, None, symbols=(SYMBOL,))
        asyncio.run(engine._reconcile_symbol(SYMBOL))
        self.assertEqual(executor.calls, [])

    def test_natural_close_skips_reconcile_migration(self):
        """移仓模式「自然结束」：巡检不主动迁移，老合约继续持有。"""
        asyncio.run(self.trade_repo.add(TradeCommand(
            account_id="acc", id="sig-last", symbol=SYMBOL, side="long",
            price=994.0, target_position=1, received_at=1797512686,
            status=TradeCommandStatus.EXECUTED, actual_target=1,
        )))
        executor = _StubExecutor(stale=["CZCE.SA701"])
        engine = self._engine(executor, None, symbols=(SYMBOL,))
        engine._rollover_mode_id = "natural_close"

        asyncio.run(engine._reconcile_symbol(SYMBOL))

        self.assertEqual(executor.calls, [])

    def test_unknown_rollover_mode_does_nothing(self):
        """未知移仓模式：不动手，不猜行为。"""
        asyncio.run(self.trade_repo.add(TradeCommand(
            account_id="acc", id="sig-last", symbol=SYMBOL, side="long",
            price=994.0, target_position=1, received_at=1797512686,
            status=TradeCommandStatus.EXECUTED, actual_target=1,
        )))
        executor = _StubExecutor(stale=["CZCE.SA701"])
        engine = self._engine(executor, None, symbols=(SYMBOL,))
        engine._rollover_mode_id = "expire_before_delivery"

        asyncio.run(engine._reconcile_symbol(SYMBOL))

        self.assertEqual(executor.calls, [])

    def test_rollover_mode_passed_to_executor(self):
        """移仓模式随每次调仓传给执行器（信号路径同样按绑定执行）。"""
        resolver = _StubSizingResolver()
        executor = _StubExecutor()
        engine = self._engine(executor, resolver)
        engine._rollover_mode_id = "natural_close"

        asyncio.run(engine._handle_signal(_signal(target=1)))

        self.assertEqual(executor.rollover_modes, ["natural_close"])


class FaultToleranceReconcileTest(_EngineTestCase):
    """容错模式「错过不追」：常态巡检里对方向——只平不开。"""

    def setUp(self):
        super().setUp()
        # 该品种被策略交易过（否则视为纯手动品种，不碰）
        asyncio.run(self.trade_repo.add(TradeCommand(
            account_id="acc", id="sig-last", symbol=SYMBOL, side="long",
            price=994.0, target_position=1, received_at=1797512686,
            status=TradeCommandStatus.EXECUTED, actual_target=2,
        )))

    def _reconcile(self, engine):
        asyncio.run(engine._reconcile_symbol(SYMBOL))

    def test_flat_position_is_left_alone(self):
        """空仓时错过开仓就不做：不去问服务器，也不下单。"""
        resolver = _StubSizingResolver()
        executor = _StubExecutor(position=0)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)

        self.assertEqual(resolver.target_calls, [])
        self.assertEqual(executor.calls, [])

    def test_same_direction_is_kept(self):
        """持仓与策略方向一致：不动，也不改手数。"""
        resolver = _StubSizingResolver()
        resolver.targets[SYMBOL] = _server_signal(1)
        executor = _StubExecutor(position=2)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)

        self.assertEqual(resolver.target_calls, [("supertrend", (SYMBOL,))])
        self.assertEqual(executor.calls, [])

    def test_opposite_direction_closes_without_reversing(self):
        """方向不一致（策略已翻向）：立即平仓，不开新方向；盈亏拿去结算并留痕。"""
        self._seed(units=1, total_profit=-200.0)
        resolver = _StubSizingResolver(script=[_result(2, -150.0, 2)])
        resolver.targets[SYMBOL] = _server_signal(-1)
        executor = _StubExecutor(position=2, change=_closed(50.0, 2))
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)

        self.assertEqual(executor.calls, [(SYMBOL, 0, "acc")])
        self.assertEqual(resolver.calls[0][3:5], (-200.0, [50.0]))
        state = self._state()
        self.assertEqual((state.units, state.total_profit), (2, -150.0))
        # 留痕：以服务器当前信号 id 落一条记录，信号目标是 -1、实际执行 0（只平不开）
        cmd = self._command("srv-1")
        self.assertEqual((cmd.status, cmd.target_position, cmd.actual_target),
                         (TradeCommandStatus.EXECUTED, -1, 0))

    def test_server_flat_closes_position(self):
        """策略已离场而账户还持有：平仓。"""
        resolver = _StubSizingResolver()
        resolver.targets[SYMBOL] = _server_signal(0)
        executor = _StubExecutor(position=-2)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)

        self.assertEqual(executor.calls, [(SYMBOL, 0, "acc")])

    def test_missing_server_direction_is_left_alone(self):
        """服务器上这个品种还没有信号：无从判断，不动。"""
        resolver = _StubSizingResolver()
        executor = _StubExecutor(position=2)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)

        self.assertEqual(executor.calls, [])

    def test_manual_only_symbol_is_skipped(self):
        """纯手动、从未被策略交易过的品种：不查方向、不碰仓位。"""
        asyncio.run(self.trade_repo.set_status("acc", "sig-last", TradeCommandStatus.FAILED, error="x"))
        resolver = _StubSizingResolver()
        executor = _StubExecutor(position=5)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)

        self.assertEqual(resolver.target_calls, [])
        self.assertEqual(executor.calls, [])

    def test_unimplemented_fault_mode_does_nothing(self):
        """服务器绑定的容错模式本版本没实现：不动手，不猜行为。"""
        resolver = _StubSizingResolver(fault_id="enter_on_recover", fault_name="恢复后补做")
        resolver.targets[SYMBOL] = _server_signal(-1)
        executor = _StubExecutor(position=2)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)

        self.assertEqual(executor.calls, [])

    def test_reconcile_deferred_outside_trading_hours(self):
        """非交易时段无法成交：推迟到下一轮，不下单。"""

        class _ClosedExecutor(_StubExecutor):
            def trading_time(self, symbol, account_id=""):
                return {"day": [["00:00:00", "00:00:00"]], "night": []}

        resolver = _StubSizingResolver()
        resolver.targets[SYMBOL] = _server_signal(0)
        executor = _ClosedExecutor(position=2)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)

        self.assertEqual(executor.calls, [])

    def test_direction_failure_backs_off(self):
        """查方向失败（服务器不可达 / 旧服务器没有该接口）：退避期间不再查，也不抛错。"""
        resolver = _StubSizingResolver()
        resolver.target_error = SizingResolveError("HTTP 404")
        executor = _StubExecutor(position=2)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)
        self._reconcile(engine)

        self.assertEqual(len(resolver.target_calls), 1)
        self.assertEqual(executor.calls, [])
        # 退避只挡住「查方向」，换月对账照常进行
        asyncio.run(engine._reconcile_rollover(SYMBOL))

    def test_direction_query_success_clears_the_backoff(self):
        """退避之后查询成功：恢复每轮都查。"""
        resolver = _StubSizingResolver()
        resolver.target_error = SizingResolveError("HTTP 503")
        executor = _StubExecutor(position=2)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)
        engine._direction_retry_at = 0.0   # 模拟退避期满
        resolver.target_error = None
        resolver.targets[SYMBOL] = _server_signal(1)
        self._reconcile(engine)
        self._reconcile(engine)
        self.assertEqual(len(resolver.target_calls), 3)

    def test_settlement_failure_after_reconcile_close_keeps_pending(self):
        """容错平仓后结算失败：平仓已完成，盈亏留在待结算。"""
        resolver = _StubSizingResolver(script=[SizingResolveError("HTTP 502")])
        resolver.targets[SYMBOL] = _server_signal(0)
        executor = _StubExecutor(position=2, change=_closed(30.0, 2))
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)

        self.assertEqual(executor.calls, [(SYMBOL, 0, "acc")])
        state = self._state()
        self.assertEqual(state.pending_profits, [30.0])
        self.assertEqual(self._command("srv-1").status, TradeCommandStatus.EXECUTED)

    def test_reconcile_reuses_existing_failed_record(self):
        """本地已有这条服务器信号（上次没执行成）：沿用同一条记录，不另起一条。"""
        asyncio.run(self.trade_repo.add(TradeCommand(
            account_id="acc", id="srv-1", symbol=SYMBOL, side="short",
            price=980.0, target_position=-1, received_at=1797512686,
            status=TradeCommandStatus.FAILED, error="HTTP 502",
        )))
        resolver = _StubSizingResolver()
        resolver.targets[SYMBOL] = _server_signal(-1)
        executor = _StubExecutor(position=2)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))

        self._reconcile(engine)

        cmd = self._command("srv-1")
        self.assertEqual((cmd.status, cmd.actual_target), (TradeCommandStatus.EXECUTED, 0))
        rows = asyncio.run(self.trade_repo.latest_executed("acc", SYMBOL))
        self.assertEqual(rows.id, "srv-1")

    def test_direction_query_holds_the_signal_lock(self):
        """对账查询与信号执行互斥：查到方向之后、平仓之前不能插入一次信号执行，
        否则会把刚开的新仓平掉。"""
        resolver = _StubSizingResolver()
        executor = _StubExecutor(position=2)
        engine = self._engine(executor, resolver, symbols=(SYMBOL,))
        queried = asyncio.Event()
        release = asyncio.Event()
        original = resolver.current_targets
        resolver.current_targets = _make_slow_targets(original, queried, release)

        async def scenario():
            resolver.targets[SYMBOL] = _server_signal(1)
            reconcile = asyncio.create_task(engine._reconcile_symbol(SYMBOL))
            await queried.wait()
            signal = asyncio.create_task(engine._handle_signal(_signal(target=-1)))
            await asyncio.sleep(0.01)
            # 对账还握着锁：信号处理只能停在取锁之前，没有下过任何单
            self.assertEqual(executor.calls, [])
            release.set()
            await asyncio.gather(reconcile, signal)

        asyncio.run(scenario())

        cmd = self._command()
        self.assertEqual(cmd.status, TradeCommandStatus.EXECUTED)
        self.assertEqual(executor.calls, [(SYMBOL, 0, "acc"), (SYMBOL, -2, "acc")])


if __name__ == "__main__":
    unittest.main()
