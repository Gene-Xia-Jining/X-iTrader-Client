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
import time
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
        # 常驻行情推进注册记录：[(account_id, symbols, on_float)]
        self.watch_starts = []
        self.watch_stops = []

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

    def start_quote_watch(self, account_id, symbols, on_float, interval=0.5):
        self.watch_starts.append((account_id, tuple(symbols), on_float))

    def stop_quote_watch(self, account_id):
        self.watch_stops.append(account_id)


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

    def test_breakeven_accepts_explicit_float_profit(self):
        """回调路径传入浮盈：不再走执行器再读一次（float_profit 方法不被调用）。"""
        executor = _StubExecutor(position=3, float_pnl=None)  # 执行器读不到浮盈
        resolver = _StubSizingResolver(script=[
            _result(1, -100.0, 2, action="close_reopen", high_water=0.0, breakeven=True,
                    lots=2),
            _result(1, 20.0, 2, action="reset", high_water=20.0, breakeven=True, lots=2),
        ])
        engine = self._engine(executor, resolver)
        engine._breakeven_reopen = True
        self._seed(units=3, total_profit=-100.0, high_water=0.0)
        self._seed_executed(actual_target=3)

        asyncio.run(engine._reconcile_breakeven(SYMBOL, float_profit=120.0))

        self.assertEqual(resolver.float_calls[0], 120.0)
        self.assertEqual(executor.calls, [(SYMBOL, 0, "acc"), (SYMBOL, 2, "acc")])

    def test_quote_watch_registered_only_when_breakeven_enabled(self):
        """常驻行情推进：只有绑定保本策略时才注册，停掉时注销。"""
        async def scenario():
            executor = _StubExecutor(position=3, float_pnl=120.0)
            resolver = _StubSizingResolver()
            engine = self._engine(executor, resolver)

            engine._breakeven_reopen = True
            engine._start_quote_watch()
            self.assertEqual(len(executor.watch_starts), 1)
            self.assertEqual(executor.watch_starts[0][0], "acc")
            self.assertEqual(executor.watch_starts[0][1], (SYMBOL,))
            engine._stop_quote_watch()
            self.assertEqual(executor.watch_stops, ["acc"])

            executor2 = _StubExecutor(position=3, float_pnl=120.0)
            engine2 = self._engine(executor2, resolver)
            engine2._breakeven_reopen = False
            engine2._start_quote_watch()
            self.assertEqual(executor2.watch_starts, [], "未绑定保本策略不开启常驻推进")

        asyncio.run(scenario())

    def test_quote_watch_float_callback_triggers_breakeven(self):
        """常驻行情推进的浮盈回调投到引擎循环做保本判定（逐 tick 驱动）。"""
        executor = _StubExecutor(position=3, float_pnl=120.0)
        resolver = _StubSizingResolver(script=[
            _result(1, -100.0, 2, action="close_reopen", high_water=0.0, breakeven=True,
                    lots=2),
            _result(1, 20.0, 2, action="reset", high_water=20.0, breakeven=True, lots=2),
        ])
        engine = self._engine(executor, resolver)
        engine._breakeven_reopen = True
        self._seed(units=3, total_profit=-100.0, high_water=0.0)
        self._seed_executed(actual_target=3)

        async def scenario():
            engine._running = True
            engine._loop = asyncio.get_running_loop()
            # 模拟推进线程回调：浮盈 120 回到高水位
            engine._on_float_profit(SYMBOL, 120.0)
            # 等投递的任务跑完（含异步 SQLite 读写）
            deadline = asyncio.get_running_loop().time() + 2.0
            while len(executor.calls) < 2 and asyncio.get_running_loop().time() < deadline:
                await asyncio.sleep(0.02)
            engine._running = False

        asyncio.run(scenario())

        self.assertEqual(
            executor.calls,
            [(SYMBOL, 0, "acc"), (SYMBOL, 2, "acc")],
        )
        self.assertEqual(resolver.float_calls[0], 120.0)

    def test_quote_watch_callback_prefilters_below_high_water_locally(self):
        """回调每笔行情都投递，但本地预筛未回高水位的浮盈不发 HTTP、不碰调仓。"""
        executor = _StubExecutor(position=3, float_pnl=50.0)
        resolver = _StubSizingResolver(script=[_result(3, -100.0, 2)])
        engine = self._engine(executor, resolver)
        engine._breakeven_reopen = True
        self._seed(units=3, total_profit=-100.0, high_water=0.0)
        self._seed_executed(actual_target=3)

        async def scenario():
            engine._running = True
            engine._loop = asyncio.get_running_loop()
            for value in (50.0, 50.0, 99.99):  # 累计 -100 + 浮盈均 < 高水位 0
                engine._on_float_profit(SYMBOL, value)
                await asyncio.sleep(0.02)
            engine._on_float_profit(SYMBOL, 100.0)  # 恰好回到高水位
            deadline = asyncio.get_running_loop().time() + 2.0
            while not resolver.float_calls and asyncio.get_running_loop().time() < deadline:
                await asyncio.sleep(0.02)
            engine._running = False

        asyncio.run(scenario())

        self.assertEqual(resolver.float_calls, [100.0], "只有回到高水位的浮盈才问服务器")
        self.assertEqual(executor.calls, [], "预筛未命中不触发平仓重开")

    def test_quote_watch_callback_coalesces_to_latest_without_backlog(self):
        """判定在跑时连来多笔行情：不排队积压，判完立刻用最新一笔浮盈再判。"""
        executor = _StubExecutor(position=3, float_pnl=120.0)
        resolver = _StubSizingResolver()
        engine = self._engine(executor, resolver)
        engine._breakeven_reopen = True
        self._seed(units=3, total_profit=-100.0, high_water=0.0)
        self._seed_executed(actual_target=3)

        async def slow_resolve(strategy_id, symbol, state, multiplier, float_profit=None):
            resolver.float_calls.append(float_profit)
            if len(resolver.float_calls) == 1:
                await asyncio.sleep(0.15)
            return _result(3, -100.0, 2, breakeven=True, high_water=0.0)

        resolver.resolve = slow_resolve

        async def scenario():
            engine._running = True
            engine._loop = asyncio.get_running_loop()
            engine._on_float_profit(SYMBOL, 100.0)
            await asyncio.sleep(0.02)
            for value in (105.0, 110.0, 120.0):  # 第一轮判定尚未结束时连来
                engine._on_float_profit(SYMBOL, value)
            deadline = asyncio.get_running_loop().time() + 2.0
            while len(resolver.float_calls) < 2 and asyncio.get_running_loop().time() < deadline:
                await asyncio.sleep(0.01)
            await asyncio.sleep(0.1)
            engine._running = False

        asyncio.run(scenario())

        self.assertEqual(resolver.float_calls, [100.0, 120.0],
                         "中间值被合并，判完第一轮立即用最新值判第二轮，共 2 次而非 4 次")


class _FakeQuoteApi:
    """假 TqApi：wait_update 每次推进一格浮盈；script 中 None 代表超时返回 False。"""

    def __init__(self, script):
        self.script = list(script)
        self.index = -1
        self.updates = 0
        self._profit = 0.0

    def get_quote(self, symbol):
        return type("Q", (), {"underlying_symbol": "CZCE.SA705"})()

    def wait_update(self, deadline=None):
        self.updates += 1
        nxt = min(self.index + 1, len(self.script) - 1)
        item = self.script[nxt]
        if item is None:
            return False  # 无行情更新（超时返回 False）：浮盈不动
        self.index = nxt
        self._profit = self.script[self.index]
        return True

    def get_position(self, symbol=None):
        pos = type("P", (), {})()
        pos.pos = 3
        pos.float_profit_long = self._profit
        pos.float_profit_short = 0.0
        if symbol is None:
            return {"CZCE.SA705": pos}
        return pos


class QuoteWatchExecutorTest(unittest.TestCase):
    """执行器常驻行情推进：推进 wait_update、浮盈变化才回调、stop 会停掉。"""

    def test_start_and_stop_quote_watch(self):
        import threading

        from src.infrastructure.trading.tqsdk_executor import (
            TqSdkTradingExecutor, _AccountSession,
        )

        api = _FakeQuoteApi(script=[100.0, 120.0, 120.0, 150.0])
        loop = asyncio.new_event_loop()

        def run_loop():
            asyncio.set_event_loop(loop)
            loop.run_forever()

        loop_thread = threading.Thread(target=run_loop, daemon=True)
        loop_thread.start()
        session = _AccountSession(
            account_id="acc", account_obj=object(), api=api, loop=loop,
            thread=loop_thread,
        )
        executor = TqSdkTradingExecutor.__new__(TqSdkTradingExecutor)
        executor._close_timeout = 2.0
        executor._closed = False
        executor._closing = False
        executor._sessions = {"acc": session}
        received = []
        try:
            executor.start_quote_watch("acc", [SYMBOL], lambda s, v: received.append(v),
                                       interval=0.02)
            deadline = time.time() + 2.0
            while time.time() < deadline and 150.0 not in received:
                time.sleep(0.02)
            executor.stop_quote_watch("acc")
            self.assertIn(100.0, received)
            self.assertIn(120.0, received)
            self.assertIn(150.0, received)
            self.assertEqual(received.count(120.0), 1, "浮盈不变不重复回调")
            self.assertGreaterEqual(api.updates, 4)
            count_after_stop = len(received)
            time.sleep(0.2)
            self.assertEqual(len(received), count_after_stop, "停止后不再回调")
        finally:
            loop.call_soon_threadsafe(loop.stop)
            loop_thread.join(timeout=2)

    def test_quote_watch_drains_pending_updates_without_sleeping(self):
        """有行情（wait_update 返回 True）时连续推进不等超时，无行情返回 False 才退避。"""
        import threading

        from src.infrastructure.trading.tqsdk_executor import (
            TqSdkTradingExecutor, _AccountSession,
        )

        # 先给 4 笔有数据更新，再一直返回 False（无行情）；若 4 笔都靠超时推进，
        # interval=1s 下 0.5s 内绝不可能收满 4 笔不同浮盈。
        api = _FakeQuoteApi(script=[100.0, 101.0, 102.0, 103.0] + [None] * 100000)
        loop = asyncio.new_event_loop()

        def run_loop():
            asyncio.set_event_loop(loop)
            loop.run_forever()

        loop_thread = threading.Thread(target=run_loop, daemon=True)
        loop_thread.start()
        session = _AccountSession(
            account_id="acc", account_obj=object(), api=api, loop=loop,
            thread=loop_thread,
        )
        executor = TqSdkTradingExecutor.__new__(TqSdkTradingExecutor)
        executor._close_timeout = 2.0
        executor._closed = False
        executor._closing = False
        executor._sessions = {"acc": session}
        received = []
        try:
            start = time.time()
            executor.start_quote_watch("acc", [SYMBOL], lambda s, v: received.append(v),
                                       interval=1.0)
            deadline = time.time() + 0.5
            while time.time() < deadline and len(received) < 4:
                time.sleep(0.005)
            elapsed = time.time() - start
            executor.stop_quote_watch("acc")
            self.assertEqual(received[:4], [100.0, 101.0, 102.0, 103.0])
            self.assertLess(elapsed, 0.4, "有行情更新应立即连续推进，不等 interval 超时")
        finally:
            loop.call_soon_threadsafe(loop.stop)
            loop_thread.join(timeout=2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
