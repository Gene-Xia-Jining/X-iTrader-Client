import asyncio
import datetime
from dataclasses import dataclass
from typing import Callable, Optional

from ..domain.entities import (
    PositionState,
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
    StrategyStreamClient,
    TradeCommandRepository,
)
from ..domain.services import TradingExecutor
from ..domain.trading_hours import beijing_now, in_trading_period
from .position_sizing import SizingDecision, next_units, target_volume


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
    # 仓位管理：乘数 0 = 关闭（按服务器目标仓位 1:1 执行）
    lot_multiplier: int = 0
    position_state_repo: Optional[PositionStateRepository] = None
    # 账户配置的品种（规范化后的主连符号）：换月巡检 / 启动对账按它遍历
    symbols: tuple[str, ...] = ()
    # 换月巡检间隔（秒）；测试可调小
    rollover_check_interval: float = 30.0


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
        # 仓位管理：乘数与持久化状态。乘数为 0 时整条路径跳过，行为与改动前一致
        self._lot_multiplier = deps.lot_multiplier
        self._position_state_repo = deps.position_state_repo
        # 换月巡检 / 启动对账的目标品种（规范化主连）
        self._symbols = tuple(deps.symbols)
        self._rollover_check_interval = deps.rollover_check_interval
        self._rollover_task: Optional[asyncio.Task] = None
        self._rollover_wake = asyncio.Event()
        self._signal_lock = asyncio.Lock()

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
            # 开启自动交易时立刻做一次换月对账，不等巡检周期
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
        # 启动对账 + 换月巡检：立即按「最近一次有效信号的目标」对账一次
        # （历史残仓如 SA701 会被自动清掉），之后周期检查换月并立即 roll
        if self._symbols:
            self._rollover_wake.set()
            self._rollover_task = asyncio.create_task(self._rollover_loop())
        try:
            await self._run_loop()
        finally:
            await self._shutdown()

    async def stop(self) -> None:
        self._running = False
        if self._rollover_task is not None:
            self._rollover_task.cancel()
            self._rollover_task = None

    async def _shutdown(self) -> None:
        self._running = False
        self._server_connected = False
        if self._rollover_task is not None:
            self._rollover_task.cancel()
            self._rollover_task = None
        self.event_bus.publish(TradingStoppedEvent(account_id=self.account_id))
        self._log("自动交易已停止", LogLevel.INFO)
        self._publish_status()

    async def _rollover_loop(self) -> None:
        """周期巡检换月残仓；启动时立即跑一次对账。

        只在自动交易开启时动手：关闭状态下用户手动持仓/手动调的仓不应被碰。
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
                            self._log(f"换月对账失败 {symbol}: {e}", LogLevel.WARNING)
            except Exception as e:
                self._log(f"换月巡检异常: {e}", LogLevel.WARNING)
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
        """换月对账：若该品种存在非主力合约的净持仓，按「最近一次有效信号的目标」
        把仓位迁到当前主力合约（平旧 + 主力调到目标），总仓不变。

        目标取 trade_commands 里该品种最近一条 executed 的 actual_target；
        没有历史信号（例如用户手动持仓）则不自动迁移，避免误平手动仓。
        """
        if not hasattr(self.trading_executor, "stale_contracts"):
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
            state: Optional[PositionState] = None
            if self._lot_multiplier > 0 and self._position_state_repo is not None:
                state = await self._position_state_repo.get(self.account_id, symbol)
            change = await self.trading_executor.set_target_position(
                symbol, target, self.account_id
            )
        self._log(
            f"换月迁移完成: {symbol} → 主力合约 {target} 手"
            f"（旧合约平仓 {change.roll_volume} 手，盈亏 {change.roll_profit or 0.0:+.2f}）",
            LogLevel.SUCCESS,
        )
        # 方案 A：旧合约平仓盈亏计入 total_profit，但不推进单位数 U
        await self._apply_roll_profit(symbol, state, change)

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
        # 信号到达即唤醒换月巡检：服务器换月后的第一条信号往往就是识别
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
                )
            )
        elif existing.status == TradeCommandStatus.EXECUTED:
            self._log(f"已执行过: {signal.id}", LogLevel.WARNING)
            return
        else:
            # 上次失败的（超时、拒单、非交易时段）允许重试：服务器对同一根 K 线
            # 不会重发信号，直接跳过等于永久丢弃这次调仓
            await self.trade_repo.set_status(
                self.account_id, signal.id, TradeCommandStatus.PENDING
            )
            self._log(f"重试上次失败的信号: {signal.id}", LogLevel.INFO)

        if not self.auto_trade:
            self._log("自动交易关闭", LogLevel.INFO)
            return

        # 非交易时段不下单：服务器已做了时段门控，这里是第二道防线。快期模拟
        # 柜台在非交易时段也会照常撮合，漏下来就是账户里一笔莫名其妙的持仓。
        # 信号停在 pending（不记失败），等服务器下一笔交易时段的信号再执行；
        # 同一信号重投时上面的分支会把它重新置为 pending 并走正常流程。
        if not await self._in_trading_period(signal.symbol):
            self._log(
                f"非交易时段，暂不执行: {signal.symbol} 仓位 {signal.target_position}",
                LogLevel.WARNING,
            )
            return

        # 仓位管理：把服务器的方向基准换算成实际手数。乘数为 0 时原样透传，
        # 与未开启本功能完全一致（含 0 = 平仓）。
        state: Optional[PositionState] = None
        # 与换月巡检串行：巡检 roll 与信号调仓都操作同一账户同一品种的
        # TargetPosTask，必须排队，否则会互相撤单重下
        async with self._signal_lock:
            try:
                if self._lot_multiplier > 0 and self._position_state_repo is not None:
                    state = await self._position_state_repo.get(self.account_id, signal.symbol)
                    # 反手（实际持仓非 0 且方向与信号相反）：不能一次净翻过去，要拆成
                    # 「先平旧仓 → 结算得到新 U → 按新 U 开反向仓」，否则新仓用的是
                    # 结算前的旧 U（见系统设计「方向翻转 → 新单用结算后的 U」）。
                    if signal.target_position != 0:
                        held = await self.trading_executor.current_position(
                            signal.symbol, self.account_id
                        )
                        if held != 0 and (held > 0) != (signal.target_position > 0):
                            await self._reverse_position(signal, state, held)
                            return
                    actual_target = target_volume(
                        signal.target_position, state.units, self._lot_multiplier
                    )
                    if actual_target != signal.target_position:
                        self._log(
                            f"仓位换算: 信号 {signal.target_position} → 实际 {actual_target} 手"
                            f"（{state.units} 单位 × 乘数 {self._lot_multiplier}）",
                            LogLevel.INFO,
                        )
                else:
                    actual_target = signal.target_position

                await self.trade_repo.set_status(
                    self.account_id,
                    signal.id,
                    TradeCommandStatus.EXECUTING,
                    actual_target=actual_target,
                )
                change = await self.trading_executor.set_target_position(
                    signal.symbol, actual_target, self.account_id
                )
                await self.trade_repo.set_status(
                    self.account_id,
                    signal.id,
                    TradeCommandStatus.EXECUTED,
                    actual_target=actual_target,
                )
                self.event_bus.publish(
                    TradeExecutedEvent(
                        symbol=signal.symbol, target_position=actual_target
                    )
                )
                self._log(
                    f"交易执行成功: {signal.symbol} 仓位 {actual_target}",
                    LogLevel.SUCCESS,
                )
                # 先记换月迁移（旧合约平仓盈亏计入累计），再结算本单——
                # 两者都改 total_profit，顺序反了会互相覆盖
                await self._apply_roll_profit(signal.symbol, state, change)
                # 只有真正平掉了持仓才算一单结束：同向调仓、加仓、以及持仓早已到位
                # 都不会推进单位数，否则一次没平仓的调仓会把仓位白涨一格
                await self._settle_if_closed(signal, state, change)
            except Exception as e:
                await self.trade_repo.set_status(
                    self.account_id, signal.id, TradeCommandStatus.FAILED, error=str(e)
                )
                self.event_bus.publish(TradeFailedEvent(symbol=signal.symbol, error=str(e)))
                self._log(f"交易执行失败: {e}", LogLevel.ERROR)

    async def _reverse_position(
        self, signal: StrategySignal, state: PositionState, held: int
    ) -> None:
        """反手：先平旧仓 → 用平仓盈亏结算（得到新 U）→ 按新 U 开反向仓。

        分两步调仓而不是一次净翻，是为了让新仓手数用上本单结算后的单位数 U。
        任一步抛异常都由 _handle_signal 统一记 failed：
        - 平旧仓失败：状态未动，重试时持仓仍在旧方向，仍走本分支；
        - 平旧仓成功、开新仓失败：结算已落库，重试时实际持仓为 0，不命中反手
          分支，直接按推进后的 U 开新仓，不会二次结算。
        """
        await self.trade_repo.set_status(
            self.account_id, signal.id, TradeCommandStatus.EXECUTING, actual_target=0
        )
        close_change = await self.trading_executor.set_target_position(
            signal.symbol, 0, self.account_id
        )
        # 平旧仓这一步也可能顺带触发换月迁移（旧合约残仓），先按方案 A 记账
        # （计入累计、不动 U），再做本单结算；就地更新 state 供后者使用
        await self._apply_roll_profit(signal.symbol, state, close_change)
        # 结算必须在开新仓之前落库成功：写库失败还按旧 U 开新仓，之后永远少一格。
        # raise_on_error=True 让写库失败抛出去中止本次执行，信号记 failed。
        decision = await self._settle_if_closed(
            signal, state, close_change, raise_on_error=True
        )
        if decision is not None:
            state.units = decision.units
            state.total_profit = decision.total_profit
        units = decision.units if decision is not None else state.units
        actual_target = target_volume(signal.target_position, units, self._lot_multiplier)
        self._log(
            f"反手: {signal.symbol} 平旧仓 {held} 手 → 新仓 {actual_target} 手"
            f"（{units} 单位 × 乘数 {self._lot_multiplier}）",
            LogLevel.INFO,
        )
        await self.trade_repo.set_status(
            self.account_id,
            signal.id,
            TradeCommandStatus.EXECUTING,
            actual_target=actual_target,
        )
        open_change = await self.trading_executor.set_target_position(
            signal.symbol, actual_target, self.account_id
        )
        await self._apply_roll_profit(signal.symbol, state, open_change)
        await self.trade_repo.set_status(
            self.account_id,
            signal.id,
            TradeCommandStatus.EXECUTED,
            actual_target=actual_target,
        )
        self.event_bus.publish(
            TradeExecutedEvent(symbol=signal.symbol, target_position=actual_target)
        )
        self._log(f"交易执行成功: {signal.symbol} 仓位 {actual_target}", LogLevel.SUCCESS)

    async def _settle_if_closed(
        self, signal, state, change, raise_on_error: bool = False
    ) -> Optional[SizingDecision]:
        """平仓后按累计盈亏推进单位数；未平仓则什么都不做。

        默认（raise_on_error=False）结算失败只记日志不抛——非反手路径上单子
        确实已成交，不能让结算异常把已成功的交易改判失败；反手路径在开新仓前
        结算，必须传 True 让写库失败中止后续开仓。

        换月迁移（roll_profit）单独处理：它只计入累计盈亏、不推进单位数——
        同一单换了合约不是一单结束。见 _apply_roll_profit。
        """
        if state is None or change is None or not change.closed_volume:
            return None
        try:
            decision = next_units(state.units, state.total_profit, change.closed_profit)
            await self._position_state_repo.save(
                PositionState(
                    account_id=self.account_id,
                    symbol=signal.symbol,
                    units=decision.units,
                    total_profit=decision.total_profit,
                    updated_at=0,
                )
            )
            self._log(
                f"本单结算: {signal.symbol} 盈亏 {change.closed_profit:+.2f}"
                f"（{change.closed_volume} 手）｜{decision.reason}"
                f"，下一单 {decision.units} 单位",
                LogLevel.INFO,
            )
            return decision
        except Exception as e:
            self._log(f"仓位状态结算失败: {e}", LogLevel.ERROR)
            if raise_on_error:
                raise
            return None

    async def _apply_roll_profit(
        self, symbol: str, state: Optional[PositionState], change
    ) -> None:
        """方案 A：旧合约迁移平仓的盈亏计入 total_profit、不动单位数 U。

        U 只在「一单结束」时按规则推进；换月迁移只是同一单换个合约，
        推进 U 会让下一单手数莫名变化。但旧合约平仓是真实的已实现盈亏，
        不记 total_profit 累计盈亏就少一笔。失败只记日志（不把已成功的
        迁移改判失败）。

        就地更新传入的 state.total_profit：紧随其后的 _settle_if_closed 用
        同一份 state 结算（两者都改累计盈亏，不就地更新会互相覆盖）。
        """
        if state is None or change is None or not change.roll_volume:
            return
        profit = change.roll_profit if change.roll_profit is not None else 0.0
        state.total_profit += profit
        try:
            await self._position_state_repo.save(
                PositionState(
                    account_id=self.account_id,
                    symbol=symbol,
                    units=state.units,
                    total_profit=state.total_profit,
                    updated_at=0,
                )
            )
            self._log(
                f"换月迁移记账: {symbol} 旧合约平仓盈亏 {profit:+.2f}"
                f"（{change.roll_volume} 手）计入累计；仓位单位保持 {state.units}",
                LogLevel.INFO,
            )
        except Exception as e:
            self._log(f"换月迁移记账失败: {e}", LogLevel.ERROR)
