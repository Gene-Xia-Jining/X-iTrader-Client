import asyncio
import datetime
import math
import threading
import time
from dataclasses import dataclass
from typing import Callable, Optional

from ..domain.entities import (
    CurrentSignal,
    CurrentSignals,
    PositionState,
    SizingResult,
    StrategySignal,
    TradeCommand,
    TradeCommandStatus,
    TradingConfiguration,
)
from ..domain.events import (
    EventBus,
    LogEvent,
    LogLevel,
    SignalReceivedEvent,
    StatusChangedEvent,
    TradeExecutedEvent,
    TradeFailedEvent,
    TradingStartedEvent,
    TradingStoppedEvent,
)
from ..domain.repositories import (
    PositionStateRepository,
    SizingResolver,
    StrategyStreamClient,
    TradeCommandRepository,
)
from ..domain.services import TradingExecutor
from ..domain.trading_hours import beijing_now, in_trading_period
from .position_sizing import apply_sizing_result, signed_volume

# 客户端已实现的容错模式。服务器下发的绑定是别的 id，说明那种模式本版本还没实现：
# 巡检不动手并记日志，而不是猜一个行为。模式目录在服务器（sizing_strategies）
FAULT_TOLERANCE_SKIP_MISSED = "skip_missed"

# 客户端已实现的移仓模式（目录在服务器 sizing_strategies）。空串按自动移仓处理，
# 兼容旧服务器（绑定下发里没有该字段）
ROLLOVER_AUTO_MIGRATE = "auto_migrate"
ROLLOVER_NATURAL_CLOSE = "natural_close"

# 查当前方向连续失败时的退避：30s 起翻倍，封顶 5 分钟。服务器不可达时既不刷屏，
# 恢复后也能在一轮之内接上
_DIRECTION_BACKOFF_BASE = 30.0
_DIRECTION_BACKOFF_MAX = 300.0


@dataclass
class TradingEngineDeps:
    config: TradingConfiguration
    account_id: str
    trade_repo: TradeCommandRepository
    stream_client: StrategyStreamClient
    trading_executor: TradingExecutor
    event_bus: EventBus
    auto_trade: bool = False
    # 交易时段门控的时钟；默认北京时间当前时刻，测试可注入固定时刻
    clock: Callable[[], datetime.datetime] = beijing_now
    # 每单位手数（≥1）：传给服务器，与结算后的单位数相乘得到手数
    lot_multiplier: int = 1
    position_state_repo: Optional[PositionStateRepository] = None
    # 账户配置的品种（规范化后的主连符号）：换月巡检 / 容错对账按它遍历
    symbols: tuple[str, ...] = ()
    # 巡检间隔（秒）：容错对账与换月对账共用；测试可调小
    rollover_check_interval: float = 30.0
    # 账户所选交易策略：取手数、查当前方向都按它
    strategy_id: str = ""
    # 向服务器取手数 / 查当前方向。没有它无法开仓（信号记 failed），巡检只做换月
    sizing_resolver: Optional[SizingResolver] = None
    # 还没向服务器取过手数时，账户所选策略的绑定（装配方从策略列表带入），只用于展示与日志
    fault_tolerance_id: str = ""
    fault_tolerance_name: str = ""
    rollover_mode_id: str = ""
    rollover_mode_name: str = ""
    sizing_name: str = ""
    # 装配方从策略目录带入的「保本平仓重开」开关初值（取手数 / 查方向时会以服务器
    # 返回刷新）；启动后第一轮巡检前也能知道是否要做持仓保本判定
    breakeven_reopen: bool = False


class TradingEngine:
    def __init__(self, deps: TradingEngineDeps):
        self.config = deps.config
        self.account_id = deps.account_id
        self.trade_repo = deps.trade_repo
        self.stream_client = deps.stream_client
        self.trading_executor = deps.trading_executor
        self.event_bus = deps.event_bus
        self.auto_trade = deps.auto_trade
        self._running = False
        self._server_connected = False
        # 交易时段判断用的时钟，测试可替换（生产用北京时间当前时刻）
        self._clock = deps.clock
        # 仓位管理：乘数与持久化状态。规则在服务器，客户端只保存单位数 / 累计盈亏
        self._lot_multiplier = max(1, int(deps.lot_multiplier))
        self._position_state_repo = deps.position_state_repo
        # 巡检的目标品种（规范化主连）
        self._symbols = tuple(deps.symbols)
        self._rollover_check_interval = deps.rollover_check_interval
        self._rollover_task: Optional[asyncio.Task] = None
        self._rollover_wake = asyncio.Event()
        self._signal_lock = asyncio.Lock()
        # 交易策略与取手数通道
        self._strategy_id = deps.strategy_id
        self._sizing_resolver = deps.sizing_resolver
        # 该策略生效的绑定（仓位管理策略 / 容错模式），每次向服务器取手数或查方向后更新
        self._sizing_name = deps.sizing_name
        self._fault_tolerance_id = deps.fault_tolerance_id
        self._fault_tolerance_name = deps.fault_tolerance_name
        self._rollover_mode_id = deps.rollover_mode_id
        self._rollover_mode_name = deps.rollover_mode_name
        # 该策略绑定的仓位策略是否开启持仓保本平仓重开（来自服务器绑定下发）
        self._breakeven_reopen = bool(deps.breakeven_reopen)
        # 常驻行情推进（保本逐 tick 驱动）投递到引擎事件循环用的 loop；无则不注册
        self._loop: Optional[asyncio.AbstractEventLoop] = None
        # 保本回调的最新浮盈与「判定任务在跑」标记（推进线程与事件循环共享，用锁
        # 保护）：每笔行情到达都立即投递，判定期间再来行情只覆盖最新值、不积压队列。
        self._breakeven_latest_float: dict = {}
        self._breakeven_judging: set[str] = set()
        self._breakeven_cb_lock = threading.Lock()
        # 查当前方向连续失败的退避
        self._direction_failures = 0
        self._direction_retry_at = 0.0

    @property
    def is_running(self) -> bool:
        return self._running

    @property
    def server_connected(self) -> bool:
        return self._server_connected

    def set_auto_trade(self, value: bool) -> None:
        self.auto_trade = value
        self._log(f"自动交易 {'开启' if value else '关闭'}", LogLevel.INFO)
        if value:
            # 开启自动交易时立刻做一次巡检（容错对账 + 换月对账），不等巡检周期
            try:
                self._rollover_wake.set()
            except Exception:
                pass

    def _log(self, message: str, level: LogLevel = LogLevel.INFO) -> None:
        self.event_bus.publish(LogEvent(message=message, level=level))

    def _publish_status(self) -> None:
        self.event_bus.publish(
            StatusChangedEvent(
                trading_active=self._running,
                server_connected=self._server_connected,
                account_id=self.account_id,
            )
        )

    async def start(self) -> None:
        if self._running:
            return
        self._running = True
        self.event_bus.publish(TradingStartedEvent(account_id=self.account_id))
        self._log("自动交易已启动", LogLevel.INFO)
        self._publish_status()
        # 巡检：启动时立即按「最近一次有效信号的目标」对账一次（历史残仓如 SA701
        # 会被自动清掉），并做一次容错对账；之后周期巡检
        if self._symbols:
            self._rollover_wake.set()
            self._rollover_task = asyncio.create_task(self._rollover_loop())
        self._start_quote_watch()
        try:
            await self._run_loop()
        finally:
            await self._shutdown()

    async def stop(self) -> None:
        self._running = False
        if self._rollover_task is not None:
            self._rollover_task.cancel()
            self._rollover_task = None
        self._stop_quote_watch()

    async def _shutdown(self) -> None:
        self._running = False
        self._server_connected = False
        if self._rollover_task is not None:
            self._rollover_task.cancel()
            self._rollover_task = None
        self._stop_quote_watch()
        self.event_bus.publish(TradingStoppedEvent(account_id=self.account_id))
        self._log("自动交易已停止", LogLevel.INFO)
        self._publish_status()

    def _start_quote_watch(self) -> None:
        """开启常驻行情推进（保本平仓重开的逐 tick 驱动）。

        只有绑定了保本平仓重开策略、且有品种时才开启：靠 tqsdk 的常驻
        wait_update 让持仓浮盈随行情刷新，浮盈一变就回调做保本判定（不必等
        30 秒巡检周期）。执行器不支持该方法时静默跳过（退回周期巡检）。
        """
        if not self._breakeven_reopen or not self._symbols:
            return
        starter = getattr(self.trading_executor, "start_quote_watch", None)
        if starter is None:
            return
        try:
            self._loop = asyncio.get_running_loop()
            starter(self.account_id, self._symbols, self._on_float_profit)
        except Exception as e:
            self._loop = None
            self._log(f"开启保本行情推进失败（退回周期巡检）: {e}", LogLevel.WARNING)

    def _stop_quote_watch(self) -> None:
        stopper = getattr(self.trading_executor, "stop_quote_watch", None)
        if stopper is not None:
            try:
                stopper(self.account_id)
            except Exception:
                pass
        self._loop = None

    def _on_float_profit(self, symbol: str, float_profit: Optional[float]) -> None:
        """常驻行情推进的浮盈变化回调（在推进线程里调用，每收到一笔行情且浮盈变化即触发）。

        立即投递到引擎事件循环做保本判定（与服务器 tq_hub 每轮分发即判 _check_breakeven
        同口径）。判定本身要走网络（读状态 + 问服务器 resolve_sizing），耗时可能超过
        行情间隔：这里按品种「单任务 + 最新值覆盖」，正在判定时来的新浮盈只记录最新值，
        当前这轮结束后立刻用最新值再判，既紧跟每笔行情又不会把 HTTP 请求排队积压。
        引擎不在运行 / 无 loop 时直接忽略。
        """
        loop = self._loop
        if loop is None or loop.is_closed() or not self._running:
            return
        with self._breakeven_cb_lock:
            self._breakeven_latest_float[symbol] = float_profit
            if symbol in self._breakeven_judging:
                return
            self._breakeven_judging.add(symbol)

        async def _judge() -> None:
            try:
                while self._running:
                    with self._breakeven_cb_lock:
                        if symbol not in self._breakeven_latest_float:
                            break
                        latest = self._breakeven_latest_float.pop(symbol)
                    try:
                        await self._reconcile_breakeven(symbol, float_profit=latest)
                    except Exception as e:
                        self._log(f"保本判定失败 {symbol}: {e}", LogLevel.WARNING)
            finally:
                with self._breakeven_cb_lock:
                    self._breakeven_judging.discard(symbol)

        try:
            asyncio.run_coroutine_threadsafe(_judge(), loop)
        except RuntimeError:
            with self._breakeven_cb_lock:
                self._breakeven_judging.discard(symbol)

    async def _rollover_loop(self) -> None:
        """周期巡检：容错对账（持仓与策略方向不一致就平仓）+ 换月残仓迁移。

        只在自动交易开启时动手：关闭状态下用户手动持仓 / 手动调的仓不应被碰。
        每个品种单独 try/except：一个品种失败不影响其余品种。
        """
        while self._running:
            try:
                if self.auto_trade:
                    for symbol in self._symbols:
                        if not self._running:
                            break
                        try:
                            await self._reconcile_symbol(symbol)
                        except Exception as e:
                            self._log(f"巡检失败 {symbol}: {e}", LogLevel.WARNING)
            except Exception as e:
                self._log(f"巡检异常: {e}", LogLevel.WARNING)
            try:
                await asyncio.wait_for(
                    self._rollover_wake.wait(), timeout=self._rollover_check_interval
                )
                self._rollover_wake.clear()
            except asyncio.TimeoutError:
                pass
            except asyncio.CancelledError:
                raise

    async def _reconcile_symbol(self, symbol: str) -> None:
        """一个品种的一轮巡检：先对方向，再对合约，最后看持仓保本平仓重开。"""
        await self._reconcile_direction(symbol)
        await self._reconcile_rollover(symbol)
        await self._reconcile_breakeven(symbol)

    async def _reconcile_breakeven(
        self, symbol: str, float_profit: Optional[float] = None
    ) -> None:
        """持仓保本平仓重开：绑定「亏损加仓·保本平仓」策略时，按浮盈判定。

        口径（用户拍板）：累计已实现盈亏 + 当前浮动盈亏 ≥ 高水位（保本或盈利）→
        主动平掉当前在途仓，随后同向按 1 个单位重开（先保命、再重新加码）。
        判定在服务器（resolve_sizing 的 float_profit 分支），客户端只执行动作：
        - 仅在该策略绑定开启了 breakeven_reopen 时执行；
        - 无持仓 / 浮盈读不到（None）/ 非交易时段 → 本轮不判定；
        - 服务器返回 action == close_reopen → 平到 0，再用返回的 1 单位同向重开。
        判定与动作都在 _signal_lock 内，避免与信号执行 / 容错对账互相撤单。

        float_profit 非 None 时直接用这个浮盈（常驻行情推进的回调路径已带最新值，
        不再走执行器读一次）；None 时自己读（周期巡检路径）。

        回调路径先做本地预筛（与服务器 breakeven_reopen_reached 同一不等式）：
        累计 + 当前浮盈还没回到高水位时不碰锁、不发 HTTP——这样「每笔行情都判」
        的成本只是一次本地 SQLite 读（亚毫秒），只有接近/回到保本线才真正请求服务器。
        """
        if not self._breakeven_reopen:
            return
        if self._sizing_resolver is None or not self._strategy_id:
            return
        if not hasattr(self.trading_executor, "float_profit"):
            return
        if float_profit is not None:
            if not math.isfinite(float_profit):
                return
            pre = await self._position_state_repo.get(self.account_id, symbol)
            if pre.pending_profits:
                return
            if not (
                pre.total_profit < pre.high_water
                and pre.total_profit + float_profit >= pre.high_water
            ):
                return
        # 纯手动、从未被策略交易过的品种不碰（与容错 / 换月对账同一个保护）
        if await self.trade_repo.latest_executed(self.account_id, symbol) is None:
            return
        async with self._signal_lock:
            held = await self.trading_executor.current_position(symbol, self.account_id)
            if held == 0:
                return
            if float_profit is None:
                try:
                    float_pnl = await self.trading_executor.float_profit(
                        symbol, self.account_id
                    )
                except Exception as e:
                    self._log(
                        f"保本巡检读取浮盈失败，跳过本轮: {symbol} {e}", LogLevel.WARNING
                    )
                    return
            else:
                float_pnl = float_profit
            if float_pnl is None:
                return
            if not await self._in_trading_period(symbol):
                return
            state = await self._position_state_repo.get(self.account_id, symbol)
            try:
                result = await self._resolve(symbol, state, float_profit=float_pnl)
            except Exception as e:
                # 查询失败（服务器不可达等）：本轮跳过，下一轮再试，不刷屏
                self._log(
                    f"保本巡检取手数失败，跳过本轮: {symbol} {e}", LogLevel.WARNING
                )
                return
            if result.action != "close_reopen":
                return
            signal = await self._current_signal_for(symbol)
            command_id = await self._record_breakeven_command(signal)
            self._log(
                f"持仓保本平仓重开: {symbol} 浮盈 {float_pnl:+.2f} 回到高水位"
                f"（累计 {state.total_profit:+.2f} / 高水位 {state.high_water:+.2f}），"
                f"平掉 {held} 手后同向按 1 单位重开",
                LogLevel.SUCCESS,
            )
            # 1) 平掉当前在途仓（不动方向）
            close_change = await self.trading_executor.set_target_position(
                symbol, 0, self.account_id, self._rollover_mode_id
            )
            # 2) 平仓盈亏进待结算：executor 未回报时用触发判定时的浮盈兜底（同价口径）
            closed = (
                close_change.closed_profit
                if close_change is not None and close_change.closed_profit is not None
                else float_pnl
            )
            state.pending_profits.append(float(closed))
            await self._save_state(state)
            # 3) 正常结算：平仓后累计 ≥ 高水位 → 复位 1 单位、高水位抬升
            #    （结算失败则盈亏留在待结算，下次补；用触发结果给的单位数重开兜底）
            reopen_lots = result.lots
            try:
                settle_result = await self._resolve(symbol, state)
                apply_sizing_result(state, settle_result)
                await self._save_state(state)
                reopen_lots = settle_result.lots
            except Exception as e:
                self._log(
                    f"保本平仓后结算未完成（盈亏已留存，下一轮补结算）: {e}",
                    LogLevel.WARNING,
                )
                state.units = result.units
                state.high_water = max(state.high_water, result.high_water)
                await self._save_state(state)
            # 4) 同向按结算后的单位数重开（保本复位后即 1 单位）
            direction = 1 if held > 0 else -1
            reopen_target = signed_volume(reopen_lots, direction)
            open_change = await self.trading_executor.set_target_position(
                symbol, reopen_target, self.account_id, self._rollover_mode_id
            )
            await self.trade_repo.set_status(
                self.account_id, command_id, TradeCommandStatus.EXECUTED,
                actual_target=reopen_target,
            )
            self.event_bus.publish(
                TradeExecutedEvent(symbol=symbol, target_position=reopen_target)
            )
            self._log(
                f"保本平仓重开完成: {symbol} 已同向重开 {reopen_target} 手"
                f"（{reopen_lots} 单位 × 乘数 {self._lot_multiplier}）",
                LogLevel.SUCCESS,
            )
            await self._record_roll(symbol, state, open_change)

    async def _current_signal_for(self, symbol: str) -> Optional[CurrentSignal]:
        """取该品种在策略上的当前信号（保本重开留痕用）；查询失败返回 None。"""
        if self._sizing_resolver is None or not self._strategy_id:
            return None
        try:
            current = await self._sizing_resolver.current_targets(
                self._strategy_id, (symbol,)
            )
        except Exception:
            return None
        self._remember_bindings(current)
        return current.signals.get(symbol)

    async def _record_breakeven_command(self, signal: Optional[CurrentSignal]) -> str:
        """保本重开留痕：以当前信号 id 落一条记录（或新建一条），动作是平后重开。

        与容错平仓留痕同一思路：本地已有该信号（上次没执行成）沿用同一条；
        没有则新起一条（保本重开可能发生在一根 K 线之内，那时没有新信号）。
        """
        if signal is not None and signal.signal_id:
            command_id = signal.signal_id
        else:
            command_id = f"breakeven-{self._strategy_id}-{int(time.time())}"
        existing = await self.trade_repo.get(self.account_id, command_id)
        if existing is None:
            await self.trade_repo.add(
                TradeCommand(
                    account_id=self.account_id,
                    id=command_id,
                    symbol=signal.symbol if signal else "",
                    side=signal.side if signal else None,
                    price=signal.price if signal else 0.0,
                    target_position=signal.target_position if signal else 0,
                    received_at=(
                        (signal.signal_updated_at if signal else 0) or int(time.time())
                    ),
                    status=TradeCommandStatus.EXECUTING,
                )
            )
        else:
            await self.trade_repo.set_status(
                self.account_id, command_id, TradeCommandStatus.EXECUTING
            )
        return command_id

    async def _reconcile_direction(self, symbol: str) -> None:
        """容错对账。查询失败（服务器不可达、旧服务器没有该接口）时按 30 秒起翻倍、
        封顶 5 分钟退避，成功一次即恢复每轮都查。

        只吞**查询**失败：拿到方向之后的动作（平仓等）抛异常照常向上传播，交给
        _rollover_loop 记日志并在下一轮重试——那是真实的执行错误，不能在退避里
        悄悄吞掉。
        """
        if time.monotonic() < self._direction_retry_at:
            return
        self._direction_failures = 0
        self._direction_retry_at = 0.0
        await self._reconcile_direction_now(symbol)

    async def _reconcile_direction_now(self, symbol: str) -> None:
        """容错模式「错过不追」：持仓与策略当前方向不一致就立即平仓，不做反手。

        - 空仓：错过开仓就不做，等下一次信号；
        - 有单且同向：不动（不改手数）；
        - 有单且方向不一致（策略已离场或翻向）：立即平仓到 0，不开新方向。

        以服务器当前方向为准：服务器方向不变不重推、SSE 新连接没有初始快照，
        只看本地信号表会漏掉断线期间的信号。查询放在信号锁里——查到方向之后、
        平仓之前若恰好有新信号执行完，会把刚开的新仓平掉。
        """
        if self._sizing_resolver is None or not self._strategy_id:
            return
        if not hasattr(self.trading_executor, "current_position"):
            return
        # 纯手动、从未被策略交易过的品种不碰（与换月对账同一个保护）
        if await self.trade_repo.latest_executed(self.account_id, symbol) is None:
            return
        async with self._signal_lock:
            held = await self.trading_executor.current_position(symbol, self.account_id)
            if held == 0:
                return
            try:
                current = await self._sizing_resolver.current_targets(
                    self._strategy_id, (symbol,)
                )
            except Exception as e:
                # 查询失败才退避：记一条原因，把下一轮查方向推迟到退避之后，
                # 免得服务器不可达时每 30 秒刷一条同样的告警
                self._direction_failures += 1
                delay = min(
                    _DIRECTION_BACKOFF_MAX,
                    _DIRECTION_BACKOFF_BASE * (2 ** min(self._direction_failures - 1, 4)),
                )
                self._direction_retry_at = time.monotonic() + delay
                self._log(
                    f"容错对账查询方向失败，{delay:.0f} 秒后重试: {e}",
                    LogLevel.WARNING,
                )
                return
            self._remember_bindings(current)

            if self._fault_tolerance_id != FAULT_TOLERANCE_SKIP_MISSED:
                if self._fault_tolerance_id:
                    self._log(
                        f"容错模式「{self._fault_tolerance_name or self._fault_tolerance_id}」"
                        f"本版本未实现，巡检不动手",
                        LogLevel.WARNING,
                    )
                return
            signal = current.signals.get(symbol)
            if signal is None:
                # 服务器上这个品种还没有信号，无从判断方向，不动
                return
            target = signal.target_position
            if target != 0 and (target > 0) == (held > 0):
                return
            if not await self._in_trading_period(symbol):
                self._log(
                    f"容错对账推迟到交易时段: {symbol} 持有 {held} 手，策略当前方向 {target}",
                    LogLevel.WARNING,
                )
                return
            self._log(
                f"容错对账: {symbol} 持有 {held} 手，策略当前方向 {target}"
                f"（错过信号，不追反手），立即平仓",
                LogLevel.WARNING,
            )
            state = await self._position_state_repo.get(self.account_id, symbol)
            command_id = await self._record_reconcile_command(signal)
            change = await self.trading_executor.set_target_position(
                symbol, 0, self.account_id, self._rollover_mode_id
            )
            await self.trade_repo.set_status(
                self.account_id, command_id, TradeCommandStatus.EXECUTED, actual_target=0
            )
            self.event_bus.publish(
                TradeExecutedEvent(symbol=symbol, target_position=0)
            )
            self._log(f"容错对账完成: {symbol} 已平仓", LogLevel.SUCCESS)
            await self._record_close(symbol, state, change)
            await self._settle_quietly(symbol, state)

    async def _record_reconcile_command(self, signal: CurrentSignal) -> str:
        """容错平仓留痕：以服务器当前信号 id 落一条信号记录，实际目标记 0（只平不开）。

        本地已有这条信号（上次没执行成）就沿用同一条，不另起一条。
        """
        command_id = signal.signal_id or f"reconcile-{signal.symbol}-{int(time.time())}"
        existing = await self.trade_repo.get(self.account_id, command_id)
        if existing is None:
            await self.trade_repo.add(
                TradeCommand(
                    account_id=self.account_id,
                    id=command_id,
                    symbol=signal.symbol,
                    side=signal.side,
                    price=signal.price,
                    target_position=signal.target_position,
                    received_at=signal.signal_updated_at or int(time.time()),
                    status=TradeCommandStatus.EXECUTING,
                    actual_target=0,
                )
            )
        else:
            await self.trade_repo.set_status(
                self.account_id, command_id, TradeCommandStatus.EXECUTING, actual_target=0
            )
        return command_id

    async def _reconcile_rollover(self, symbol: str) -> None:
        """换月对账：若该品种存在非主力合约的净持仓，按「最近一次有效信号的目标」
        把仓位迁到当前主力合约（平旧 + 主力调到目标），总仓不变。

        目标取 trade_commands 里该品种最近一条 executed 的 actual_target；
        没有历史信号（例如用户手动持仓）则不自动迁移，避免误平手动仓。
        方向对账排在前面：方向已经不对的仓位直接平掉，不再为它做迁移。
        """
        if not hasattr(self.trading_executor, "stale_contracts"):
            return
        # 移仓模式分派：自然结束不主动迁移；未知模式不动手并告警（不猜行为）
        mode = self._rollover_mode_id or ROLLOVER_AUTO_MIGRATE
        if mode == ROLLOVER_NATURAL_CLOSE:
            return
        if mode != ROLLOVER_AUTO_MIGRATE:
            self._log(
                f"移仓模式「{self._rollover_mode_name or self._rollover_mode_id}」"
                f"本版本未实现，换月巡检不动手",
                LogLevel.WARNING,
            )
            return
        async with self._signal_lock:
            stale = await self.trading_executor.stale_contracts(symbol, self.account_id)
            if not stale:
                return
            if not await self._in_trading_period(symbol):
                self._log(f"换月对账跳过（非交易时段）: {symbol} 残仓 {stale}", LogLevel.WARNING)
                return
            latest = await self.trade_repo.latest_executed(self.account_id, symbol)
            if latest is None:
                self._log(
                    f"换月对账跳过（无历史执行信号，不自动处理手动仓位）: {symbol} 残仓 {stale}",
                    LogLevel.WARNING,
                )
                return
            target = latest.actual_target if latest.actual_target is not None else latest.target_position
            self._log(
                f"检测到换月残仓: {symbol} 旧合约 {stale}，按最近信号目标 {target} 手迁移",
                LogLevel.INFO,
            )
            state = await self._position_state_repo.get(self.account_id, symbol)
            change = await self.trading_executor.set_target_position(
                symbol, target, self.account_id, self._rollover_mode_id
            )
        self._log(
            f"换月迁移完成: {symbol} → 主力合约 {target} 手"
            f"（旧合约平仓 {change.roll_volume} 手，盈亏 {change.roll_profit or 0.0:+.2f}）",
            LogLevel.SUCCESS,
        )
        # 旧合约平仓盈亏计入累计盈亏，但不参与结算——同一单换个合约不是一单结束
        await self._record_roll(symbol, state, change)

    async def _run_loop(self) -> None:
        while self._running:
            try:
                self._server_connected = True
                self._publish_status()
                self._log(f"连接到服务器: {self.config.server_url}", LogLevel.INFO)
                async for signal in self.stream_client.stream():
                    if not self._running:
                        break
                    await self._handle_signal(signal)
                # async for 正常结束 = 服务器优雅关闭 SSE。必须退避，否则
                # while 会无间隔重连，形成 CPU/网络风暴（异常分支已有 5s）。
                if self._running:
                    self._server_connected = False
                    self._publish_status()
                    await asyncio.sleep(5)
            except Exception as e:
                self._server_connected = False
                self._publish_status()
                if self._running:
                    self._log(f"连接错误: {e}", LogLevel.ERROR)
                    await asyncio.sleep(5)

    async def _in_trading_period(self, symbol: str) -> bool:
        """该品种当前是否可交易；拿不到时段表时放行（返回 True）。

        执行器查询是阻塞调用（要进 TqApi 的守护线程），放线程池避免卡住事件循环。
        时钟通过 in_trading_period 的 now 参数注入，便于测试覆盖各时段。
        """
        try:
            trading_time = await asyncio.to_thread(
                self.trading_executor.trading_time, symbol, self.account_id
            )
        except Exception as e:
            self._log(f"交易时段查询失败，按可交易处理: {e}", LogLevel.WARNING)
            return True
        return in_trading_period(trading_time, now=self._clock())

    async def _handle_signal(self, signal: StrategySignal) -> None:
        self.event_bus.publish(SignalReceivedEvent(signal=signal))
        self._log(
            f"收到策略结果: {signal.symbol} 价位 {signal.price} 仓位 {signal.target_position}",
            LogLevel.INFO,
        )
        # 信号到达即唤醒巡检：服务器换月后的第一条信号往往就是识别
        # 旧合约残仓的时机，不必等下一个巡检周期
        self._rollover_wake.set()

        existing = await self.trade_repo.get(self.account_id, signal.id)
        if existing is None:
            await self.trade_repo.add(
                TradeCommand(
                    account_id=self.account_id,
                    id=signal.id,
                    symbol=signal.symbol,
                    side=signal.side,
                    price=signal.price,
                    target_position=signal.target_position,
                    received_at=signal.updated_at,
                    status=TradeCommandStatus.PENDING,
                    # 成交定位随信号一起落库：失败后要在 K 线上标出是哪一根、什么价位
                    exec_time=signal.exec_time,
                    exec_price=signal.exec_price,
                )
            )
        elif existing.status == TradeCommandStatus.EXECUTED:
            self._log(f"已执行过: {signal.id}", LogLevel.WARNING)
            return
        else:
            # 上次失败的（超时、拒单、没取到手数）允许重试：服务器对同一根 K 线
            # 不会重发信号，直接跳过等于永久丢弃这次调仓
            await self.trade_repo.set_status(
                self.account_id, signal.id, TradeCommandStatus.PENDING
            )
            self._log(f"重试上次失败的信号: {signal.id}", LogLevel.INFO)

        if not self.auto_trade:
            self._log("自动交易关闭", LogLevel.INFO)
            return

        await self._run_signal(signal)

    async def _run_signal(self, signal: StrategySignal, manual: bool = False) -> None:
        """信号的实际执行：时段门控 → 串行执行 → 失败留痕。

        manual=True 是用户点 K 线失败标记手动重试：调用方已校验过服务器方向，
        但仍要过时段门控（非交易时段报单不会成交）与信号锁。
        """
        # 非交易时段不下单：服务器已做了时段门控，这里是第二道防线。快期模拟
        # 柜台在非交易时段也会照常撮合，漏下来就是账户里一笔莫名其妙的持仓。
        # 信号停在 pending（不记失败），等服务器下一笔交易时段的信号再执行；
        # 同一信号重投时上面的分支会把它重新置为 pending 并走正常流程。
        if not await self._in_trading_period(signal.symbol):
            self._log(
                f"非交易时段，暂不执行: {signal.symbol} 仓位 {signal.target_position}",
                LogLevel.WARNING,
            )
            if manual:
                raise RuntimeError("当前不在交易时段，无法补单")
            return

        # 与巡检串行：两者都操作同一账户同一品种的 TargetPosTask，必须排队，
        # 否则会互相撤单重下
        async with self._signal_lock:
            try:
                await self._execute_signal(signal)
            except Exception as e:
                await self.trade_repo.set_status(
                    self.account_id, signal.id, TradeCommandStatus.FAILED, error=str(e)
                )
                self.event_bus.publish(
                    TradeFailedEvent(
                        symbol=signal.symbol,
                        error=str(e),
                        signal_id=signal.id,
                        target_position=signal.target_position,
                        side=signal.side,
                        exec_time=signal.exec_time,
                        exec_price=signal.exec_price,
                        received_at=signal.updated_at,
                    )
                )
                self._log(f"交易执行失败: {e}", LogLevel.ERROR)
                # 手动重试的失败要回给调用方（RPC 要带原因），自动路径维持原样
                if manual:
                    raise

    async def _execute_signal(self, signal: StrategySignal) -> None:
        """按信号调仓。开仓的手数来自服务器；平仓不依赖服务器。

        反手拆成「先平旧仓 → 向服务器结算并取手数 → 开新仓」：
        - 平旧仓成功、取手数失败：停在空仓，这一单的盈亏已进待结算，信号记
          failed；容错巡检看到空仓就不动，下一单开仓时补结算；
        - 结算已落库、开新仓失败：重试时持仓为 0，走普通开仓，不会二次结算。
        """
        symbol = signal.symbol
        direction = signal.target_position
        state = await self._position_state_repo.get(self.account_id, symbol)
        held = await self.trading_executor.current_position(symbol, self.account_id)
        reversing = held != 0 and direction != 0 and (held > 0) != (direction > 0)

        if reversing:
            # 平旧仓不等服务器：这一步只减风险，拿不到手数时账户已经离场
            await self.trade_repo.set_status(
                self.account_id, signal.id, TradeCommandStatus.EXECUTING, actual_target=0
            )
            close_change = await self.trading_executor.set_target_position(
                symbol, 0, self.account_id, self._rollover_mode_id
            )
            self._log(f"反手: {symbol} 已平旧仓 {held} 手", LogLevel.INFO)
            await self._record_close(symbol, state, close_change)

        if direction == 0:
            # 离场：必须真平仓到 0，不需要手数。空仓时也走一遍执行器——
            # 换月残仓（旧合约）正是在这一步被一并清掉
            await self.trade_repo.set_status(
                self.account_id, signal.id, TradeCommandStatus.EXECUTING, actual_target=0
            )
            change = await self.trading_executor.set_target_position(
                symbol, 0, self.account_id, self._rollover_mode_id
            )
            await self.trade_repo.set_status(
                self.account_id, signal.id, TradeCommandStatus.EXECUTED, actual_target=0
            )
            self.event_bus.publish(
                TradeExecutedEvent(symbol=symbol, target_position=0)
            )
            self._log(f"交易执行成功: {symbol} 已离场", LogLevel.SUCCESS)
            await self._record_close(symbol, state, change)
            # 平仓后结算，推进单位数与累计盈亏（供界面展示与下一单使用）。失败不影响
            # 已完成的平仓：盈亏留在待结算里，下一单开仓时补上
            await self._settle_quietly(symbol, state)
            return

        # 开仓（反手的第二步也是它）：向服务器取手数。拿不到就抛出 → 信号记 failed、
        # 不动手。不回落到任何本地规则或默认手数
        result = await self._resolve(symbol, state)
        # 结算必须先落库再开仓：之后开仓失败重试时用的是已推进的状态，不会二次结算
        apply_sizing_result(state, result)
        await self._save_state(state)
        actual_target = signed_volume(result.lots, direction)
        if reversing:
            self._log(
                f"反手: {symbol} 按结算后的 {result.units} 单位开新仓 {actual_target} 手"
                f"（仓位管理策略：{self._sizing_name or result.sizing_id}）",
                LogLevel.INFO,
            )
        else:
            self._log(
                f"仓位换算: 信号 {direction} → 实际 {actual_target} 手"
                f"（{result.units} 单位 × 乘数 {self._lot_multiplier}｜"
                f"仓位管理策略：{self._sizing_name or result.sizing_id}）",
                LogLevel.INFO,
            )
        await self.trade_repo.set_status(
            self.account_id, signal.id, TradeCommandStatus.EXECUTING, actual_target=actual_target
        )
        open_change = await self.trading_executor.set_target_position(
            symbol, actual_target, self.account_id, self._rollover_mode_id
        )
        await self.trade_repo.set_status(
            self.account_id, signal.id, TradeCommandStatus.EXECUTED, actual_target=actual_target
        )
        self.event_bus.publish(
            TradeExecutedEvent(symbol=symbol, target_position=actual_target)
        )
        self._log(f"交易执行成功: {symbol} 仓位 {actual_target}", LogLevel.SUCCESS)
        # 开仓 / 调仓也可能顺带迁移旧合约残仓
        await self._record_roll(symbol, state, open_change)

    async def _resolve(
        self, symbol: str, state: PositionState, float_profit: Optional[float] = None
    ) -> SizingResult:
        """向服务器取手数：传自己的情况，换回结算后的状态与下一单手数。

        float_profit 非 None 时用于持仓保本平仓重开判定（服务器据此可能返回
        action=close_reopen）；取手数 / 开仓时传 None，不做该判定。
        """
        if self._sizing_resolver is None or not self._strategy_id:
            raise RuntimeError("未选择交易策略或取手数通道不可用，无法确定手数")
        if float_profit is None:
            result = await self._sizing_resolver.resolve(
                self._strategy_id, symbol, state, self._lot_multiplier
            )
        else:
            result = await self._sizing_resolver.resolve(
                self._strategy_id, symbol, state, self._lot_multiplier,
                float_profit=float_profit,
            )
        self._remember_bindings(result)
        for item in result.settlements:
            self._log(
                f"本单结算: {symbol} 盈亏 {float(item.get('closed_profit', 0.0)):+.2f}"
                f"｜{item.get('reason', '')}，下一单 {item.get('units')} 单位",
                LogLevel.INFO,
            )
        return result

    def _remember_bindings(self, source) -> None:
        """记下该交易策略在服务器上生效的绑定（仓位管理策略 / 容错模式 / 移仓模式）。"""
        if getattr(source, "fault_tolerance_id", ""):
            self._fault_tolerance_id = source.fault_tolerance_id
            self._fault_tolerance_name = source.fault_tolerance_name
        if getattr(source, "rollover_mode_id", ""):
            self._rollover_mode_id = source.rollover_mode_id
            self._rollover_mode_name = source.rollover_mode_name
        if getattr(source, "sizing_id", ""):
            self._sizing_name = source.sizing_name
        # 保本平仓重开开关：每次取手数 / 查方向都刷新（管理页改绑后自动生效）
        if hasattr(source, "breakeven_reopen"):
            self._breakeven_reopen = bool(source.breakeven_reopen)

    async def _save_state(self, state: PositionState) -> None:
        await self._position_state_repo.save(state)

    async def _record_close(
        self, symbol: str, state: PositionState, change
    ) -> None:
        """一次平仓后的本地记账：迁移盈亏计入累计；本单盈亏进待结算（随后结算）。"""
        await self._record_roll(symbol, state, change)
        if change is not None and change.closed_volume and change.closed_profit is not None:
            state.pending_profits.append(float(change.closed_profit))
            await self._save_state(state)

    async def _record_roll(self, symbol: str, state: PositionState, change) -> None:
        """旧合约迁移平仓的盈亏计入累计盈亏并同步抬高高水位、不参与结算。

        换月迁移只是同一单换个合约，不是一单结束，所以不进待结算、也不推进 / 不复位
        单位数；但它是真实的已实现盈亏，不记累计就少一笔。高水位（最高余额）取
        max(旧值, 新累计)——移仓创新高照样抬高高水位（服务端结算按它判总体盈亏）。
        失败只记日志（不把已成功的迁移改判失败）。
        """
        if change is None or not change.roll_volume:
            return
        profit = change.roll_profit if change.roll_profit is not None else 0.0
        state.total_profit += profit
        state.high_water = max(state.high_water, state.total_profit)
        try:
            await self._save_state(state)
            self._log(
                f"换月迁移记账: {symbol} 旧合约平仓盈亏 {profit:+.2f}"
                f"（{change.roll_volume} 手）计入累计，高水位 {state.high_water:+.2f}；"
                f"仓位单位保持 {state.units}",
                LogLevel.INFO,
            )
        except Exception as e:
            self._log(f"换月迁移记账失败: {e}", LogLevel.ERROR)

    async def _settle_quietly(self, symbol: str, state: PositionState) -> None:
        """平仓后向服务器结算。失败不影响已完成的平仓：盈亏留在待结算，下一单补。"""
        if not state.pending_profits:
            return
        try:
            result = await self._resolve(symbol, state)
            apply_sizing_result(state, result)
            await self._save_state(state)
        except Exception as e:
            self._log(
                f"仓位结算未完成（本单盈亏已留存，下一单开仓时补结算）: {e}",
                LogLevel.WARNING,
            )

    async def failed_commands(self, symbols: Optional[list[str]] = None) -> list[TradeCommand]:
        """当前仍「有效」的失败信号（供 K 线失败标记与重试入口）。

        过滤两条：
        - 同一品种之后已有 executed 信号（更晚 received_at）→ 那次调仓已经落地，
          旧失败不再有意义，留着会在图上多画一个红标；
        - 服务器当前方向已经变了 → 该失败信号作废（「错过不追」的反面：方向都变了
          再补就是按过期方向开仓）。查询失败时保守保留，由重试入口再做二次校验。
        """
        wanted = tuple(symbols or self._symbols)
        if not wanted:
            return []
        rows = await self.trade_repo.failed_recent(self.account_id, list(wanted))
        if not rows:
            return []
        latest_executed: dict[str, TradeCommand] = {}
        for symbol in wanted:
            latest = await self.trade_repo.latest_executed(self.account_id, symbol)
            if latest is not None:
                latest_executed[symbol] = latest
        current: dict[str, int] = {}
        if self._sizing_resolver is not None and self._strategy_id:
            try:
                targets = await self._sizing_resolver.current_targets(
                    self._strategy_id, tuple(wanted)
                )
                current = {
                    symbol: sig.target_position for symbol, sig in targets.signals.items()
                }
            except Exception as e:
                # 查不到就只按「之后有没有 executed」过滤，不因服务器抖动把标记全清空
                self._log(f"失败信号筛选：查询服务器方向失败（先不过滤方向）: {e}", LogLevel.WARNING)
        out: list[TradeCommand] = []
        for row in rows:
            done = latest_executed.get(row.symbol)
            if done is not None and done.received_at >= row.received_at:
                continue
            if row.symbol in current and current[row.symbol] != row.target_position:
                continue
            out.append(row)
        return out

    async def retry_failed(self, signal_id: str) -> TradeCommand:
        """手动补单：校验服务器当前方向仍等于该失败信号的目标后重新执行一次。

        为什么不直接按 trade_commands 里的 target_position 下单：服务器可能已经
        推了新信号（甚至已离场），按旧方向补就是逆着当前策略开仓。容错模式是
        「错过不追」，补单也必须是「方向还对才补」，这里就是那道闸。
        """
        row = await self.trade_repo.get(self.account_id, signal_id)
        if row is None:
            raise ValueError(f"未知信号: {signal_id}")
        if row.status == TradeCommandStatus.EXECUTED:
            raise RuntimeError("该信号已执行，无需补单")
        if row.status == TradeCommandStatus.EXECUTING:
            raise RuntimeError("该信号正在执行，请稍后查看结果")
        if self._sizing_resolver is None or not self._strategy_id:
            raise RuntimeError("未选择交易策略或取手数通道不可用，无法补单")
        targets = await self._sizing_resolver.current_targets(
            self._strategy_id, (row.symbol,)
        )
        current = targets.signals.get(row.symbol)
        if current is None:
            raise RuntimeError("服务器上该品种已无当前信号，无法补单")
        if current.target_position != row.target_position:
            raise RuntimeError(
                f"服务器方向已变为 {current.target_position}，与失败信号的 "
                f"{row.target_position} 不一致，本次信号作废（不按过期方向补单）"
            )
        if not self.auto_trade:
            raise RuntimeError("自动交易已关闭，请先开启自动交易再补单")

        signal = StrategySignal(
            id=row.id,
            symbol=row.symbol,
            side=row.side,
            price=row.price,
            target_position=row.target_position,
            updated_at=row.received_at,
            strategy_id=self._strategy_id,
            exec_price=row.exec_price,
            exec_time=row.exec_time,
        )
        await self.trade_repo.set_status(
            self.account_id, row.id, TradeCommandStatus.PENDING
        )
        self._log(
            f"手动补单: {row.symbol} 目标 {row.target_position} 手（信号 {row.id}）",
            LogLevel.INFO,
        )
        try:
            await self._run_signal(signal, manual=True)
        except Exception:
            # 时段门控在 _run_signal 的 try 之前，不会自己落 failed；
            # 统一在这里兜底，避免记录停在 pending 让入口一直显示「执行中」
            latest = await self.trade_repo.get(self.account_id, row.id)
            if latest is not None and latest.status == TradeCommandStatus.PENDING:
                await self.trade_repo.set_status(
                    self.account_id, row.id, TradeCommandStatus.FAILED,
                    error=latest.error or "补单未执行",
                )
            raise
        result = await self.trade_repo.get(self.account_id, row.id)
        if result is None or result.status != TradeCommandStatus.EXECUTED:
            raise RuntimeError(f"补单未成功: {result.error if result else '记录丢失'}")
        return result
