import asyncio
import logging
import math
import threading
import time
from dataclasses import dataclass, field
from typing import Optional

from ...domain.entities import Account, PositionChange
from ...domain.services import TradingExecutor

logger = logging.getLogger(__name__)


def test_tq_auth_connection(account: str, password: str) -> None:
    """验证快期权限账户能否登录：构造 TqApi 完成 auth 握手后立即关闭。

    阻塞调用（TqApi 构造会等待连接建立），需在工作线程中执行。
    失败时抛出 tqsdk 异常（如 TqAuthError 密码错误、TqConnectionError 网络不通）。
    """
    from tqsdk import TqApi, TqAuth

    api = TqApi(auth=TqAuth(account, password), debug=False)
    api.close()


class TradingGatewayUnavailableError(RuntimeError):
    """交易柜台网关明确拒绝了连接，属于天勤服务端侧故障。

    单独成类是为了让上层把责任方说清楚：tqsdk 自己只会抛
    TqTimeoutError("接收数据超时，请检查客户端及网络是否正常")，会让用户
    往自己的网络方向排查。
    """


# 快期模拟账户在快期配置里的 broker id（与 TqKq 内部一致）
_SIM_BROKER_ID = "快期模拟"


def _lookup_trading_gateway(broker_id: str, timeout: float = 3.0) -> Optional[str]:
    """从快期配置文件取该 broker 的交易网关地址。

    该文件由 tqsdk 自己用来解析网关（见 TqAuth._get_td_url），这里复用同一
    来源，避免与 tqsdk 走两条不同的地址。查不到时返回 None 而不是抛错：
    这是纯辅助信息，地址解析的失败应交给 tqsdk 原流程去报错。

    用 urllib 而非 requests：后者不在 requirements 里（只是 tqsdk 的间接
    依赖），不为一次探测新增直接依赖。代理行为与 tqsdk 可能不同（本模块
    只设置 NO_PROXY/WSS_PROXY），查不到时按「跳过预探测」降级即可。
    """
    import json
    import urllib.parse
    import urllib.request

    url = "https://files.shinnytech.com/" + urllib.parse.quote(broker_id) + ".json"
    try:
        with urllib.request.urlopen(url, timeout=timeout) as resp:
            data = json.load(resp)
    except (OSError, ValueError):
        # URLError/HTTPError 都是 OSError；JSON 解析失败是 ValueError
        return None
    entry = data.get(broker_id)
    if not isinstance(entry, dict):
        return None
    gateway = entry.get("url")
    return gateway if isinstance(gateway, str) else None


def _login_auth(auth: tuple[str, str]):
    """登录快期权限账户，返回已完成 auth.login 的 TqAuth 实例。

    探测交易网关必须带认证头：网关对不带 token 的握手一律回 HTTP 500
    （body 为 {"error":"websocket: bad handshake"}），裸握手根本区分不出
    「网关故障」和「正常拒客」，会把可用网关误判成服务端故障。

    返回的实例还要交给后面的 TqApi 复用，所以这里让 login() 幂等：TqApi
    构造时会无条件再调一次 init + login，跳过它能省掉一次约 1 秒的取 token。
    """
    from tqsdk import TqAuth

    class _LoggedInAuth(TqAuth):
        """登录过就不再重复取 token 的 TqAuth。

        只跳过重复的 token 请求；init/login 的其余副作用都由第一次调用完成，
        因此 TqApi 拿到的 _grants/_auth_id 与原生流程一致。
        """

        _already_logged_in = False

        def login(self) -> None:
            if self._already_logged_in:
                return
            super().login()
            self._already_logged_in = True

    auth_obj = _LoggedInAuth(auth[0], auth[1])
    auth_obj.init(mode="real")
    auth_obj.login()
    return auth_obj


def _auth_headers(auth_obj) -> dict:
    """取 tqsdk 建连时携带的请求头（UA + Bearer token），供探测复用。

    tqsdk 没有公开的 header 接口，但 TqConnect 建连时用的就是这份
    _base_headers，探测照抄才能与服务端的判定口径一致。
    """
    return dict(auth_obj._base_headers)


def _check_trading_gateway(
    td_url: str, headers: Optional[dict] = None, timeout: float = 5.0
) -> None:
    """对交易网关做一次带认证头的握手探测（只握手，不发 req_login）。

    只有网关自身故障（HTTP 5xx）才抛 TradingGatewayUnavailableError。
    其余情况一律放行：
    - 4xx（实盘网关对无权限账户返回 401 等）说明网关本身活着并且在正常
      拒客，这是预期行为，不能当成故障；
    - 超时、DNS 失败等模糊情况可能是本地瞬时抖动，探测没有足够证据下结论。

    headers 为空时不做探测：没登录就拿不到 token，裸握手必然被 500 拒掉。
    """
    if not headers:
        return

    from websockets.exceptions import InvalidStatus, WebSocketException
    from websockets.sync.client import connect

    try:
        with connect(td_url, open_timeout=timeout, additional_headers=headers):
            return
    except InvalidStatus as exc:
        status = exc.response.status_code
        if status < 500:
            # 4xx = 网关在工作，只是拒绝了这次握手
            return
        body = bytes(exc.response.body or b"").decode("utf-8", "replace").strip()
        detail = f"：{body[:80]}" if body else ""
        raise TradingGatewayUnavailableError(
            f"天勤交易柜台暂时不可用（{td_url} 返回 HTTP {status}{detail}），"
            "这是天勤服务端故障，不是本地网络问题，请稍后重试"
        ) from exc
    except (OSError, TimeoutError, WebSocketException):
        # 探测只是辅助判断：握手没完成不代表网关有问题（可能是本地一时抖动），
        # 交给 tqsdk 主流程去处理，不在这里阻断启动
        return


def _preflight_trading_gateway(account: Account, headers: Optional[dict] = None) -> None:
    """启动前先确认交易网关可用，不可用则立刻失败而不是等 tqsdk 的 60 秒兜底。

    模拟账户的 broker id 固定；实盘用账户里保存的期货公司名（与传给 TqAccount
    的值一致）。地址解析失败即视为「不掌握该 broker 的网关地址」，直接跳过。
    """
    broker_id = account.broker if account.kind == "live" else _SIM_BROKER_ID
    if not broker_id:
        return
    td_url = _lookup_trading_gateway(broker_id)
    if td_url:
        _check_trading_gateway(td_url, headers=headers)


def test_account_session(account: Account, auth: tuple[Optional[str], Optional[str]]) -> None:
    """验证某账户的完整 TqApi 会话能否建立（auth + 账户对象）。

    与 _start_session 同样的构造路径：实盘走 TqAccount、模拟走 TqKq，
    构造中 tqsdk 会同步完成 auth.login 与账户权限校验，任一步失败都抛
    异常。握手成功后立即 close，不留长连接。供 engine_start 的启动前预检
    与 accounts.test_tq_auth 使用，能发现实盘期货公司/资金账号配置错误
    以及模拟交易网关不可用（tqsdk 在构造时即校验账户授权）。

    另做一次交易网关预探测：tqsdk 在交易柜台连不上时会一直重试到 60 秒
    超时，最后只报「请检查客户端及网络」，既慢又指向错误方向。探测要带
    认证头，所以先登录一次快期账户，登录结果直接交给后面的 TqApi 复用。

    阻塞调用，需在工作线程中执行。
    """
    from tqsdk import TqAccount, TqApi, TqKq, TqTimeoutError

    auth_obj = _login_auth(auth) if auth[0] and auth[1] else None
    if auth_obj is not None:
        _preflight_trading_gateway(account, headers=_auth_headers(auth_obj))

    if account.kind == "live":
        account_obj = TqAccount(account.broker, account.trade_account, account.trade_password)
    else:
        # 模拟账户全局仅一个（快期多模拟账户需专业版，暂不支持），用主模拟账号
        account_obj = TqKq()

    try:
        api = TqApi(account_obj, auth=auth_obj, debug=False)
    except TqTimeoutError as exc:
        # tqsdk 走到这里时已解析出网关地址（auth 与名称服务都通过了），
        # 补一次探测把「网关挂了」与「确实只是数据慢」区分开
        td_url = getattr(account_obj, "_td_url", None)
        if td_url:
            _check_trading_gateway(
                td_url, headers=_auth_headers(auth_obj) if auth_obj else None
            )
            raise TqTimeoutError(
                f"{exc}（交易网关 {td_url} 握手正常，可能是行情或账户数据延迟）"
            ) from exc
        raise
    api.close()


@dataclass
class _AccountSession:
    """单个账户的 TqApi 会话，独占一个守护线程与事件循环。"""

    account_id: str
    account_obj: object
    api: object
    loop: asyncio.AbstractEventLoop
    thread: threading.Thread
    _tasks: dict[str, object] = field(default_factory=dict)
    # 同一账户上的调仓 / 换月巡检 / 行情推进串行化：巡检 roll 与信号调仓并发动手
    # 会对同一品种的 TargetPosTask 相互撤单重下；行情推进（常驻 wait_update）与
    # 调仓覆盖等待也共用同一个 api，必须排队推进
    op_lock: threading.Lock = field(default_factory=threading.Lock)
    # 常驻行情推进（保本平仓重开的逐 tick 驱动）：watch_stop 置位则循环退出；
    # _watch_float_by_symbol 记各品种上次回调的浮盈，变化才回调（去重）
    watch_stop: threading.Event = field(default_factory=threading.Event)
    _watch_float_by_symbol: dict = field(default_factory=dict)
    _watch_thread: Optional[threading.Thread] = None


# 服务器绑定的移仓模式（目录在服务器 sizing_strategies）。空串按自动移仓处理，
# 兼容旧服务器（下发里没有该字段）。新增模式客户端要加实现并发版。
ROLLOVER_AUTO_MIGRATE = "auto_migrate"
ROLLOVER_NATURAL_CLOSE = "natural_close"


def _variety_of(symbol: str) -> str:
    """合约代码 → 品种码（小写）：SHFE.rb2701 / KQ.m@SHFE.rb → rb。

    与 tqsdk_records._extract_variety 同规则；独立放一份避免跨模块私有依赖。
    """
    code = symbol.split(".")[-1]
    letters = []
    for ch in code:
        if ch.isalpha():
            letters.append(ch)
        elif letters:
            break
    return "".join(letters).lower()


def _int_field(obj, name: str) -> int:
    """手数字段：tqsdk 未就绪时可能是 nan/None，统一落 0。"""
    value = getattr(obj, name, 0)
    try:
        number = float(value)
    except (TypeError, ValueError):
        return 0
    if math.isnan(number) or math.isinf(number):
        return 0
    return int(number)


def _float_field(obj, name: str) -> float:
    """浮盈字段：tqsdk 未就绪时可能是 nan/None，统一落 0.0。"""
    value = getattr(obj, name, 0.0)
    try:
        number = float(value)
    except (TypeError, ValueError):
        return 0.0
    if math.isnan(number) or math.isinf(number):
        return 0.0
    return number


class TqSdkTradingExecutor(TradingExecutor):
    """多账户交易执行器。

    每个账户持有独立的 TqApi 与守护线程：模拟账户用 TqKq（快期模拟，与快期
    客户端/APP/专业版互通），实盘账户用 TqAccount。

    隔离理由：TqApi 每个实例自建 asyncio.SelectorEventLoop（baseApi.py:25），
    且 wait_update 会 _set_running_loop(None)（Python 3.14 下额外 swap current
    task），并发交错行为未验证。TqApi docstring 亦明确「一个线程中应该只有一
    个 TqApi 实例」。官方推荐的共享单 TqApi + TqMultiAccount 要求所有账户共享
    同一快期权限账户；这里各账户可独立权限账户，故按线程隔离。
    """

    def __init__(
        self,
        accounts: list[Account],
        auths: dict[str, tuple[str, str]],
        close_timeout: float = 10.0,
        fill_timeout: float = 60.0,
        trading_time_wait: float = 5.0,
    ):
        self._close_timeout = close_timeout
        # 调仓等成交的上限：TargetPosTask 是追价下单，活跃时段通常几秒内成交；
        # 超时即判失败而不是静默成功（非交易时段、行情断开都会落在这里）
        self._fill_timeout = fill_timeout
        # 查交易时段表时最多等多久让 quote 落地（门控用，见 trading_time）
        self._trading_time_wait = trading_time_wait
        # 先建会话，避免调用方在会话未就绪时投递到已关闭的 loop
        self._sessions: dict[str, _AccountSession] = {
            account.id: self._start_session(account, auths.get(account.id, (None, None)))
            for account in accounts
        }
        self._closed = False
        self._closing = False

    def ensure_session(
        self, account: Account, auth: tuple[Optional[str], Optional[str]]
    ) -> _AccountSession:
        """确保该账户会话已就绪，未初始化则在此创建（支持多账户按需启动）。"""
        if self._closed:
            raise RuntimeError("执行器已关闭")
        session = self._sessions.get(account.id)
        if session is not None:
            return session
        session = self._start_session(account, auth)
        self._sessions[account.id] = session
        return session

    def _stop_session(self, session: _AccountSession) -> None:
        """停掉账户专属守护线程与事件循环，避免每次停启残留一个线程/loop。

        必须先让 loop 中 api.close() 的任务跑完，再 call_soon_threadsafe(stop)：
        loop.stop() 若排在同一批回调前面，会让在途调仓/关闭任务来不及执行。
        """
        loop = getattr(session, "loop", None)
        thread = getattr(session, "thread", None)
        if loop is None:
            return
        try:
            if not loop.is_closed():
                loop.call_soon_threadsafe(loop.stop)
        except RuntimeError:
            pass
        if thread is not None and thread.is_alive() and thread is not threading.current_thread():
            thread.join(timeout=self._close_timeout)
        if not loop.is_closed() and not loop.is_running():
            loop.close()

    def close_session(self, account_id: str) -> None:
        """关闭单个账户的会话（支持多账户按需停止）。"""
        session = self._sessions.get(account_id)
        if session is None:
            return
        # 先停常驻行情推进，否则它仍在拿 op_lock 调 wait_update，api.close() 会排队等
        self.stop_quote_watch(account_id)
        try:
            # 必须在移除会话之前投递：_submit 是按 account_id 查 _sessions 取
            # loop 的，先 pop 会让它抛「未知账户」，api.close() 静默不执行，
            # 旧 TqApi 连接（含登录态）就永远留着。
            self._submit(
                account_id,
                lambda api=session.api: api.close(),
                timeout=self._close_timeout,
            )
        except Exception:
            pass
        finally:
            self._sessions.pop(account_id, None)
            self._stop_session(session)

    def start_quote_watch(
        self, account_id: str, symbols, on_float, interval: float = 1.0,
    ) -> None:
        """常驻行情推进（逐笔行情驱动）：wait_update 一返回就推进下一轮、回调浮盈变化。

        保本平仓重开的逐 tick 驱动。tqsdk 的持仓浮盈只在 wait_update 时从服务端
        刷新。这里起一个守护线程反复调 wait_update(deadline=now+interval)：
        - 收到任何行情/账户数据更新（返回 True）→ 立即进入下一轮，不等固定间隔；
          与服务器 tq_hub 每轮行情分发就触发 _check_breakeven 同一语义。
        - 无行情超时返回 False → 短暂退避（stop.wait），让调仓/读持仓有机会拿到
          op_lock，避免在锁外紧循环空转。
        单次 wait_update 带超时上界 interval（默认 1s）才返回，调仓不会被无限期卡住。
        回调在守护线程里调用（释放 op_lock 后），不在持锁期间做网络判定。

        symbols: 要监视的品种（主连规范键，如 KQ.m@CZCE.SA）。
        on_float(symbol, float_profit): 回调；浮盈与上次相同则不重复回调。
        失败只记日志、不退出循环（行情异常不应停掉推送）；会话关闭时自动停止。
        """
        session = self._sessions.get(account_id)
        if session is None:
            return
        self.stop_quote_watch(account_id)
        stop = threading.Event()
        session.watch_stop = stop
        session._watch_float_by_symbol = {}
        idle_wait = min(0.2, interval)

        def run() -> None:
            while not stop.is_set() and not self._closed:
                try:
                    def _tick():
                        api = session.api
                        updated = api.wait_update(deadline=time.time() + interval)
                        result = {}
                        for symbol in symbols:
                            try:
                                result[symbol] = self._float_profit_for(
                                    api, symbol
                                )
                            except Exception:
                                continue
                        return updated, result

                    updated, profits = self._submit(
                        account_id, _tick, timeout=max(60.0, interval * 10)
                    )
                    if not updated:
                        # 无新行情（超时返回 False）：退避一下再拿 op_lock，让调仓优先
                        stop.wait(idle_wait)
                except Exception:
                    # 会话已关闭 / 未知账户 / 行情异常：退避后重试，不退出
                    if stop.is_set() or self._closed:
                        return
                    stop.wait(1.0)
                    continue
                for symbol, value in (profits or {}).items():
                    if session._watch_float_by_symbol.get(symbol) == value:
                        continue
                    session._watch_float_by_symbol[symbol] = value
                    try:
                        on_float(symbol, value)
                    except Exception:
                        logger.exception(
                            "quote_watch_callback_failed account=%s symbol=%s",
                            account_id, symbol,
                        )

        thread = threading.Thread(
            target=run, name=f"tq-quote-watch-{account_id}", daemon=True
        )
        session._watch_thread = thread
        thread.start()

    def stop_quote_watch(self, account_id: str) -> None:
        """停掉该账户的常驻行情推进线程（幂等）。"""
        session = self._sessions.get(account_id)
        if session is None:
            return
        stop = getattr(session, "watch_stop", None)
        if stop is not None:
            stop.set()
        thread = getattr(session, "_watch_thread", None)
        if thread is not None and thread.is_alive() and thread is not threading.current_thread():
            thread.join(timeout=self._close_timeout)
        session._watch_thread = None
        if hasattr(session, "_watch_float_by_symbol"):
            session._watch_float_by_symbol = {}

    @staticmethod
    def _float_profit_for(api, symbol: str) -> Optional[float]:
        """读某品种当前持仓浮盈（主连按品种汇总，实际合约只看自身）。"""
        order_symbol = TqSdkTradingExecutor._tradable_symbol(api, symbol)
        if not symbol.startswith("KQ."):
            pos_obj = api.get_position(order_symbol)
            return TqSdkTradingExecutor._position_float_profit(pos_obj)
        variety = _variety_of(order_symbol or symbol)
        positions = api.get_position()
        total: Optional[float] = None
        for contract_symbol in list(positions.keys()):
            if _variety_of(contract_symbol) != variety:
                continue
            profit = TqSdkTradingExecutor._position_float_profit(positions[contract_symbol])
            if profit is not None:
                total = (total or 0.0) + profit
        return total

    def _start_session(
        self, account: Account, auth: tuple[Optional[str], Optional[str]]
    ) -> _AccountSession:
        """在独立守护线程中初始化该账户的 TqApi。

        会话未就绪会抛异常（不静默降级），异常发生在调用方线程，调用方可据此
        终止本次启动并给出明确提示。
        """
        from concurrent.futures import Future
        from tqsdk import TqAccount, TqApi, TqAuth, TqKq

        if account.kind == "live":
            account_obj = TqAccount(account.broker, account.trade_account, account.trade_password)
        else:
            # 模拟账户全局仅一个（快期多模拟账户需专业版，暂不支持），用主模拟账号
            account_obj = TqKq()

        future: Future = Future()
        loop = asyncio.new_event_loop()

        def run() -> None:
            asyncio.set_event_loop(loop)
            try:
                api = TqApi(
                    account_obj,
                    auth=TqAuth(auth[0], auth[1]) if auth[0] and auth[1] else None,
                    debug=False,
                )
                future.set_result(
                    _AccountSession(account.id, account_obj, api, loop, threading.current_thread())
                )
            except Exception as e:
                # 初始化失败时 loop 从未 run_forever，直接返回让线程退出，
                # 由调用方 join 并 close loop，不能永久驻留
                future.set_exception(e)
                return
            loop.run_forever()

        thread = threading.Thread(target=run, name=f"tq-{account.id}", daemon=True)
        thread.start()
        try:
            session = future.result()
        except Exception:
            thread.join(timeout=self._close_timeout)
            if not loop.is_closed() and not loop.is_running():
                loop.close()
            raise
        return session

    def _submit(self, account_id: str, fn, timeout: Optional[float] = None):
        """把调用投递到该账户 TqApi 的守护线程执行并等待返回。

        必须走该账户专属线程：TqApi.wait_update 会改动当前线程的 running loop，
        跨线程共享会互相破坏。
        """
        if self._closed:
            raise RuntimeError("执行器已关闭")
        session = self._sessions.get(account_id)
        if session is None:
            raise ValueError(f"未知账户: {account_id}")

        def run() -> object:
            # 同一账户上的调仓 / 换月巡检 / 读持仓串行执行：巡检 roll 与信号
            # 调仓并发会同时对同一品种的 TargetPosTask 撤单重下，必须排队
            with session.op_lock:
                return fn()

        future = asyncio.run_coroutine_threadsafe(asyncio.to_thread(run), session.loop)
        return future.result(timeout)

    def _get_task(self, session: _AccountSession, symbol: str, order_symbol: str) -> object:
        """取 (账户, 品种) 的调仓任务，按实际合约绑定；主力换月时重建。

        必须用实际合约（SHFE.rb2701）而不是主连（KQ.m@SHFE.rb）构造 TargetPosTask：
        持仓记在实际合约上，用主连构造会让任务内部读到的持仓恒为 0，每次调仓都
        重复开仓，永远到不了目标。

        主力换月后 underlying_symbol 变化，旧任务仍绑着旧合约，必须撤掉重绑，
        否则新信号会继续下到已经不再主力（甚至临近交割）的合约上。
        """
        from tqsdk import TargetPosTask

        cached = session._tasks.get(symbol)
        if cached is not None:
            task, bound_symbol = cached
            if bound_symbol != order_symbol:
                task.cancel()
                session._tasks.pop(symbol, None)
            else:
                return task

        task = TargetPosTask(session.api, order_symbol, account=session.account_obj, price="ACTIVE")
        session._tasks[symbol] = (task, order_symbol)
        return task

    @staticmethod
    def _tradable_symbol(api, symbol: str) -> str:
        """把主力连续合约（KQ.m@SHFE.rb）换成可下单的实际合约（SHFE.rb2701）。

        主连/指数合约（KQ.m@、KQ.i@）只提供行情：TqApi.insert_order 会把它拆成
        exchange_id="KQ"，快期模拟与实盘都不受理——委托发出去后既无成交也无错单
        回执，永远停在 ALIVE。行情对象上的 underlying_symbol 就是当前主力合约。

        拿不到 underlying_symbol 时保持原样：由 tqsdk 自己报错，比静默改写下单
        标的更安全。
        """
        if not symbol.startswith("KQ."):
            return symbol
        underlying = getattr(api.get_quote(symbol), "underlying_symbol", "") or ""
        return underlying or symbol

    async def set_target_position(
        self, symbol: str, target_position: int, account_id: str = "",
        rollover_mode: str = "",
    ) -> PositionChange:
        """把账户在 symbol 上的持仓调到 target_position，并等到真正成交。

        tqsdk 的 TargetPosTask 只在每次 wait_update 时推进一步（报单、追价、撤单
        重下都在那一步里发生），单次 wait_update 并不代表下单成功。这里持续推进
        直到持仓到位、委托报错或超时，任何一个非成功结局都抛异常，交由上层把
        信号记为失败——否则界面会显示「交易执行成功」而账户里根本没有单子。

        返回值：本次调仓的实际持仓影响 PositionChange（含平仓盈亏与平仓手数），
        供上层仓位管理状态机结算一单。若本次未平仓（开仓/同向调仓/已到位），
        closed_profit 为 None。
        """
        if not account_id:
            raise ValueError("account_id 不能为空")
        mode = rollover_mode or ROLLOVER_AUTO_MIGRATE
        if mode not in (ROLLOVER_AUTO_MIGRATE, ROLLOVER_NATURAL_CLOSE):
            raise ValueError(f"不支持的移仓模式: {mode}")

        def _set() -> PositionChange:
            session = self._sessions[account_id]
            api = session.api
            order_symbol = self._tradable_symbol(api, symbol)
            roll_change = PositionChange()
            # 自然结束模式离场时平掉的老合约：那是本单的持仓，平仓即本单结束，
            # 盈亏并进 closed_profit 参与结算（不是换月迁移，不进 roll_*）
            stale_close = PositionChange()
            if mode == ROLLOVER_AUTO_MIGRATE:
                # 换月迁移：主连调仓时先把该品种其余合约（旧主力残仓等）全部平到 0，
                # 终态是「品种总净仓 == target 且全部落在当前主力合约上」。用户确认
                # 清理范围为品种下所有非主力合约，成功判定沿用同一套成交确认超时；
                # 旧合约平不掉就整次失败，交由上层重试（绝对目标，重试幂等）。
                roll_change = self._roll_stale_contracts(session, symbol, order_symbol)
            elif symbol.startswith("KQ."):
                # 自然结束：不迁移，继续在老合约上调仓（同向调仓 / 离场 / 反手第一步
                # 都作用在老合约上）；老合约平到 0 后下一次自然回到主力合约。
                # 离场（目标 0）时把全部非主力合约一并平掉，否则会留下别的老合约。
                stale = self._stale_contracts(api, symbol, order_symbol)
                if stale and target_position == 0:
                    stale_close = self._roll_stale_contracts(session, symbol, order_symbol)
                elif stale:
                    order_symbol = max(
                        stale,
                        key=lambda c: abs(_int_field(api.get_position(c), "pos")),
                    )

            # 记下调仓前已存在的委托号：拒单判定只看本次新产生的委托，
            # 否则同一账户同一合约上的历史错单会让每次都调仓都误判失败
            seen_orders = {
                oid
                for oid in api.get_order(account=session.account_obj)
                if not oid.startswith("_")
            }

            # 调仓前快照：用于判断本次调仓是否平掉了持仓、平仓盈亏是多少。
            # 必须在 set_target_volume 之前读，否则报单后价格变动会改变浮盈
            pos_obj = api.get_position(order_symbol)
            init_pos = int(getattr(pos_obj, "pos", 0) or 0)
            init_profit: Optional[float] = None
            closed_vol = 0
            if init_pos > 0 and target_position <= 0:
                # 多头被平掉（平仓到 0 或反手为空）：取旧多头相对开仓价的浮动盈亏
                init_profit = _float_field(pos_obj, "float_profit_long")
                closed_vol = _int_field(pos_obj, "pos_long")
                if closed_vol <= 0:
                    closed_vol = init_pos
            elif init_pos < 0 and target_position >= 0:
                # 空头被平掉（平仓到 0 或反手为多）：取旧空头相对开仓价的浮动盈亏
                init_profit = _float_field(pos_obj, "float_profit_short")
                closed_vol = _int_field(pos_obj, "pos_short")
                if closed_vol <= 0:
                    closed_vol = -init_pos

            task = self._get_task(session, symbol, order_symbol)
            task.set_target_volume(target_position)

            # 断线基线：tqsdk 的断线/恢复写在 api._data["notify"] 里（code
            # 2019112911=断开、2019112902=重连恢复）。等成交期间只看「本次新增」
            # 的通知——调仓前就存在的历史断线记录不能让这次调仓一开始就判失败。
            # 不传 _debug=False 时这些通知只会打日志，不会有人读；不读它就只能
            # 白等 60 秒再把原因猜成「可能是非交易时段」。
            seen_notify = self._notify_snapshot(api)

            deadline = time.time() + self._fill_timeout
            try:
                while True:
                    api.wait_update(deadline=min(deadline, time.time() + 1))
                    # 先看持仓：已到位就不必再管委托
                    if self._position_reached(api, order_symbol, target_position):
                        # 自然结束离场时平掉的老合约盈亏并进本单平仓结果
                        total_closed_vol = closed_vol + stale_close.closed_volume
                        total_closed_profit: Optional[float] = None
                        if total_closed_vol > 0:
                            total_closed_profit = (init_profit or 0.0) + (
                                stale_close.closed_profit or 0.0
                            )
                        return PositionChange(
                            closed_profit=total_closed_profit,
                            closed_volume=total_closed_vol,
                            final_position=target_position,
                            roll_profit=roll_change.closed_profit,
                            roll_volume=roll_change.closed_volume,
                        )
                    error = self._order_error(
                        api, session.account_obj, order_symbol, seen_orders
                    )
                    if error:
                        raise RuntimeError(error)
                    # 断线了就不可能再报单成交：直接判失败并撤单，不要白等到超时。
                    # 断线状态（断开多于恢复）才是判据——刚恢复的这一次仍有新通知，
                    # 但它已经连上了，继续等是合理的。
                    if self._disconnected(api, seen_notify):
                        raise RuntimeError(
                            f"{symbol}（{order_symbol}）调仓至 {target_position} 手失败："
                            "天勤交易连接已断开，委托无法报出。"
                            "连接恢复后可在 K 线失败标记上点击补单"
                        )
                    if time.time() >= deadline:
                        raise TimeoutError(
                            f"{symbol}（{order_symbol}）调仓至 {target_position} 手未在 "
                            f"{self._fill_timeout:.0f} 秒内完成"
                            f"（实际持仓 {self._current_position(api, order_symbol)} 手）。"
                            "可能是非交易时段、委托未成交或行情中断，请到快期确认后重试"
                        )
            except Exception:
                # 判失败就必须撤掉自己挂的单：留着 ALIVE 委托的话，它可能在界面已显示
                # 「执行失败」之后成交，造成数据库记录与账户持仓长期不一致
                self._cancel_task(session, symbol, task, api)
                raise

        # _submit 同步等结果，放线程里避免阻塞后端事件循环
        return await asyncio.to_thread(self._submit, account_id, _set, self._fill_timeout + 30)

    def _stale_contracts(self, api, symbol: str, order_symbol: str) -> list[str]:
        """该品种下除当前主力外仍有净持仓的合约（换月残仓 / 历史遗留多合约仓位）。

        只有主连（KQ.）才展开多合约：用户显式指定实际合约时只操作该合约，
        保持原有语义不变。
        """
        if not symbol.startswith("KQ."):
            return []
        variety = _variety_of(order_symbol or symbol)
        stale: list[str] = []
        positions = api.get_position()
        for contract_symbol in list(positions.keys()):
            if contract_symbol == order_symbol:
                continue
            if _variety_of(contract_symbol) != variety:
                continue
            pos = positions[contract_symbol]
            if _int_field(pos, "pos") != 0:
                stale.append(contract_symbol)
        return stale

    def _roll_stale_contracts(
        self, session: _AccountSession, symbol: str, order_symbol: str
    ) -> PositionChange:
        """把品种下所有非主力合约平到 0，返回这些平仓的盈亏合计与手数。

        在账户专属线程内同步执行（由 set_target_position 的 _set 调用），
        每个旧合约用独立且不受主连缓存键冲突的 TargetPosTask 键
        （_get_task 的 symbol 参数是「任务缓存键」，用实际合约名避免与主连
        绑定的任务互相 cancel）。平仓确认沿用同一套成交确认循环；
        平不掉直接抛异常，让整次调仓判失败重试。
        """
        stale = self._stale_contracts(session.api, symbol, order_symbol)
        total_profit: Optional[float] = None
        total_volume = 0
        for contract in stale:
            api = session.api
            task_key = f"{symbol}#roll#{contract}"
            pos_obj = api.get_position(contract)
            init_pos = _int_field(pos_obj, "pos")
            profit: Optional[float] = None
            volume = 0
            if init_pos > 0:
                profit = _float_field(pos_obj, "float_profit_long")
                volume = _int_field(pos_obj, "pos_long") or init_pos
            elif init_pos < 0:
                profit = _float_field(pos_obj, "float_profit_short")
                volume = _int_field(pos_obj, "pos_short") or -init_pos
            if profit is not None:
                total_profit = (total_profit or 0.0) + profit
                total_volume += volume
            task = self._get_task(session, task_key, contract)
            task.set_target_volume(0)
            deadline = time.time() + self._fill_timeout
            try:
                while True:
                    api.wait_update(deadline=min(deadline, time.time() + 1))
                    if self._current_position(api, contract) == 0:
                        break
                    if time.time() >= deadline:
                        raise TimeoutError(
                            f"换月迁移：旧合约 {contract} 平仓至 0 手未在 "
                            f"{self._fill_timeout:.0f} 秒内完成"
                            f"（实际持仓 {self._current_position(api, contract)} 手）"
                        )
            except Exception:
                self._cancel_task(session, task_key, task, api)
                raise
            # 到 0 后收掉旧合约的任务，避免残留在会话任务表里长期占用
            self._cancel_task(session, task_key, task, api)
        if total_profit is None:
            return PositionChange()
        return PositionChange(closed_profit=total_profit, closed_volume=total_volume)

    def _cancel_task(self, session: _AccountSession, symbol: str, task, api) -> None:
        """撤掉调仓任务及其未成交委托；清理失败不能掩盖原始错误，故只吞自己的异常。"""
        try:
            task.cancel()
            for _ in range(10):
                if task.is_finished():
                    break
                api.wait_update(deadline=time.time() + 1)
        except Exception:
            # 撤单/任务收尾失败不改变「本次执行失败」的结论，交由上层记录原始原因
            pass
        finally:
            session._tasks.pop(symbol, None)

    @staticmethod
    def _current_position(api, symbol: str) -> int:
        return int(api.get_position(symbol).pos)

    @classmethod
    def _position_reached(cls, api, symbol: str, target_position: int) -> bool:
        return cls._current_position(api, symbol) == target_position

    @staticmethod
    def _order_error(api, account_obj, symbol: str, seen_orders: set) -> str:
        """返回本次调仓新产生的错单原因（无错单返回空串）。

        错单（is_error）是交易所明确拒单，重试也不会成功，必须立刻失败；
        ALIVE 的挂单不算错误，由上层超时兜底。

        只认本次调仓新出现的委托（seen_orders 之外的）：同一账户同一合约上
        历史错单会一直留在委托列表里，若一并扫描，之后每次调仓都会被旧错单
        判成失败。
        """
        instrument = symbol.split(".", 1)[-1]
        for order_id, order in api.get_order(account=account_obj).items():
            if order_id.startswith("_") or order_id in seen_orders:
                continue
            if getattr(order, "instrument_id", "") != instrument:
                continue
            if not order.is_error:
                continue
            return (
                f"交易所拒绝委托（{symbol} {getattr(order, 'direction', '')} "
                f"{getattr(order, 'volume_orign', '')} 手）："
                f"{order.last_msg or '未返回原因'}"
            )
        return ""

    # tqsdk 连接通知 code（见 tqsdk/connect.py）：断开与重连恢复各一条。
    # 只认这两个：其它通知（运维时段、登录成功）与「能否报单」无关
    _NOTIFY_DISCONNECT = 2019112911
    _NOTIFY_RECONNECTED = 2019112902

    @classmethod
    def _notify_snapshot(cls, api) -> set:
        """当前已收到的连接通知 id 集合（用于只看「本次调仓之后新增的」）。

        tqsdk 没有公开的连接状态 API，断线/恢复只体现为 notify 条目。
        私有结构读不到就返回空集合，退化为「不做断线判断」——预检只是让失败
        原因更准确、少白等 60 秒，读不到不该影响调仓本身。
        """
        try:
            data = getattr(api, "_data", None)
            if data is None:
                return set()
            notify = data.get("notify")
            if not notify:
                return set()
            return {k for k in notify if not k.startswith("_")}
        except Exception:
            return set()

    @classmethod
    def _disconnected(cls, api, seen: set) -> bool:
        """本次调仓期间新增的连接通知里，断开是否多于恢复（即当前处于断线）。

        只看新增通知：调仓前就断着的连接在快照里已存在，不会因它误判；而
        「断开 → 恢复 → 断开」这种抖动会被正确判为当前断线。
        """
        try:
            data = getattr(api, "_data", None)
            if data is None:
                return False
            entries = data.get("notify") or {}
            down = up = 0
            for key, item in entries.items():
                if key.startswith("_") or key in seen:
                    continue
                code = item.get("code") if hasattr(item, "get") else None
                if code == cls._NOTIFY_DISCONNECT:
                    down += 1
                elif code == cls._NOTIFY_RECONNECTED:
                    up += 1
            return down > up
        except Exception:
            return False

    async def current_position(self, symbol: str, account_id: str = "") -> int:
        """读取该账户在 symbol 上的当前净持仓（正多负空），供引擎判断反手。

        与调仓一样走账户专属线程。主连（KQ.）按品种汇总所有合约的净持仓
        （换月后旧合约残仓也计入），实际合约只看该合约本身。读不到（未知账户 /
        执行器已关闭）直接抛异常，由引擎把信号记失败——不能静默返回 0，
        否则反手会跳过「先平旧仓结算」。
        """
        if not account_id:
            raise ValueError("account_id 不能为空")

        def _read() -> int:
            session = self._sessions[account_id]
            api = session.api
            order_symbol = self._tradable_symbol(api, symbol)
            if not symbol.startswith("KQ."):
                return int(api.get_position(order_symbol).pos or 0)
            variety = _variety_of(order_symbol or symbol)
            positions = api.get_position()
            total = 0
            for contract_symbol in list(positions.keys()):
                if _variety_of(contract_symbol) != variety:
                    continue
                total += _int_field(positions[contract_symbol], "pos")
            return total

        return await asyncio.to_thread(self._submit, account_id, _read, 10)

    async def stale_contracts(self, symbol: str, account_id: str = "") -> list[str]:
        """该品种下除当前主力外仍有净持仓的合约（换月巡检用）。

        只对主连（KQ.）有意义；用户显式指定实际合约时返回空列表。
        """
        if not account_id:
            raise ValueError("account_id 不能为空")

        def _read() -> list[str]:
            session = self._sessions[account_id]
            api = session.api
            order_symbol = self._tradable_symbol(api, symbol)
            return self._stale_contracts(api, symbol, order_symbol)

        return await asyncio.to_thread(self._submit, account_id, _read, 10)

    async def float_profit(self, symbol: str, account_id: str = "") -> Optional[float]:
        """当前持仓的浮动盈亏（相对开仓价），供持仓保本平仓重开策略判定。

        与 current_position 同口径：主连按品种汇总所有合约（含换月残仓），
        实际合约只看该合约本身。读多头用 float_profit_long、空头用
        float_profit_short（tqsdk 的 float_profit 即「相对开仓价」的盈亏，
        与平仓时记 closed_profit 同一口径）。无持仓返回 None；读不到（未知账户 /
        执行器已关闭）抛异常，由调用方跳过本轮判定（不把未知当成 0 触发平仓）。
        """
        if not account_id:
            raise ValueError("account_id 不能为空")

        def _read() -> Optional[float]:
            session = self._sessions[account_id]
            return self._float_profit_for(session.api, symbol)

        return await asyncio.to_thread(self._submit, account_id, _read, 10)

    @staticmethod
    def _position_float_profit(pos_obj) -> Optional[float]:
        """一个持仓对象的浮动盈亏：有净多头取 float_profit_long、净空头取
        float_profit_short，无持仓返回 None。"""
        pos = _int_field(pos_obj, "pos")
        if pos > 0:
            return _float_field(pos_obj, "float_profit_long")
        if pos < 0:
            return _float_field(pos_obj, "float_profit_short")
        return None

    def trading_time(self, symbol: str, account_id: str = "") -> Optional[dict]:
        """取该合约的交易时段表，供上层做非交易时段门控。

        复用该账户已建立的 TqApi 会话。执行器的会话平时只在调仓时推进，行情
        可能尚未推送到位，所以这里主动等一小会儿让 quote 落地——信号处理是
        串行的（TradingEngine 里 async for 逐个 await），不会与调仓任务争抢
        同一次 wait_update。

        超时仍拿不到就返回 None：门控只是兜底，不能因为查不到时段表就挡住
        调仓，剩下的交给执行器自身的成交确认与超时。
        """
        session = self._sessions.get(account_id)
        if session is None:
            return None

        def _read():
            api = session.api
            quote = api.get_quote(symbol)
            deadline = time.time() + self._trading_time_wait
            while time.time() < deadline:
                trading_time = getattr(quote, "trading_time", None)
                if trading_time:
                    # TradingTime 是 MutableMapping，转成普通 dict 便于跨线程传递
                    return {
                        key: [list(period) for period in periods]
                        for key, periods in trading_time.items()
                    }
                api.wait_update(deadline=min(deadline, time.time() + 0.5))
            return None

        try:
            return self._submit(account_id, _read, timeout=self._trading_time_wait + 5)
        except Exception:
            # 拿不到时段表不是错误：门控只是兜底，不能因为查不到就挡住调仓
            return None

    def close(self) -> None:
        """关闭全部账户的 TqApi 会话。幂等；单个账户失败不影响其余账户。

        _closed 必须在投递完成后才置位：_submit 会拒绝已关闭执行器的调用，
        先置位会让 close 自身抛「执行器已关闭」，会话实际从未被释放。
        这里用独立的 _closing 标记防止重入。
        """
        if self._closed or self._closing:
            return
        self._closing = True
        try:
            for session in list(self._sessions.values()):
                try:
                    self._submit(
                        session.account_id,
                        lambda api=session.api: api.close(),
                        timeout=self._close_timeout,
                    )
                except Exception:
                    # 单账户关闭失败不阻断其余账户
                    pass
                finally:
                    self._stop_session(session)
            self._sessions.clear()
        finally:
            self._closed = True
            self._closing = False
