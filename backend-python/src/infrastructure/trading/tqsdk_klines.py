"""K 线行情常驻会话：直连天勤订阅 K 线，供模拟页行情区显示。

独立于交易引擎与记录监听：纯行情会话（不挂交易账户，只有 TqAuth 行情权限），
凭据来自模拟账户配置。客户端只取 K 线原始数据，不做任何指标计算。
"""

import copy
import logging
import math
import threading
import time
from typing import Callable, Optional

_logger = logging.getLogger("tqsdk.klines")

# 界面周期档位 → TqSdk duration_seconds（秒）
DURATIONS: dict[str, int] = {
    "1d": 86400,
    "1h": 3600,
    "30m": 1800,
    "15m": 900,
    "5m": 300,
}
DEFAULT_DURATION = "15m"

# K 线根数：常驻订阅的历史窗口。取 4000 根是为了让跳转/平移能回看到逐笔成交
# 的历史区间（最细 5 分钟周期约 51 个交易日，15 分钟约 154 个交易日）；
# TqSdk 单订阅上限 8964 根，首次订阅全量返回、之后事件只带尾部两根
KLINE_COUNT = 4000

# 换月后旧合约 K 线继续叠加显示多久（秒）：1 个月（按 30 天，与服务端 0.4.122 同口径）
OLD_CONTRACT_KEEP_SECONDS = 30 * 24 * 3600
# 主连换月检查间隔（秒）：不必每轮行情都拉主连表
_OLD_CHECK_INTERVAL = 60.0

# 裸品种码 → 天勤规范品种码（按交易所分组：上期/能源/大商/广期小写，郑商/中金大写）。
# 服务器品种列表下发裸码（如 SA），直接喂给天勤会报 non-existent instrument，
# 必须拼上交易所变成主连 KQ.m@CZCE.SA 才是可订阅的行情符号。
_VARIETY_GROUPS: dict[str, str] = {
    "SHFE": "cu al zn pb ni sn au ag rb hc ss fu bu ru ao br",
    "INE": "sc lu nr bc ec",
    "DCE": "a b m y p c cs jd eg eb pg l v pp rr lh fb bb jm j i lg",
    "GFEX": "si lc ps",
    "CZCE": "SR CF TA MA FG RM OI AP CJ UR PF PK SA SH PX CA PR",
    "CFFEX": "IF IH IC IM TS TF T MO TL",
}
# 键统一大写便于查找；值保留天勤规范大小写，拼符号时原样使用
_MAIN_CONTINUOUS_BY_UPPER: dict[str, tuple[str, str]] = {
    code.upper(): (exchange, code)
    for exchange, codes in _VARIETY_GROUPS.items()
    for code in codes.split()
}


def to_kline_symbol(symbol: str) -> str:
    """把订阅目标规范化为天勤可识别的行情符号。

    - 已带交易所前缀（SHFE.rb）或主连/指数（KQ.m@…）原样返回；
    - 裸品种码（SA / rb）查表拼主连，大小写不敏感；
    - 查不到的（非国内期货品种码）原样返回，由天勤报错，不猜交易所。
    """
    s = symbol.strip()
    if not s or s.startswith("KQ.") or "." in s:
        return s
    resolved = _MAIN_CONTINUOUS_BY_UPPER.get(s.upper())
    if resolved is None:
        return s
    exchange, code = resolved
    return f"KQ.m@{exchange}.{code}"

# 增量推送节流：wait_update 变化后至少间隔该秒数才再广播一次
_PUSH_INTERVAL = 1.0


def _num(value) -> Optional[float]:
    """DataFrame 单元格 → float；NaN / 无穷返回 None。"""
    try:
        f = float(value)
    except (TypeError, ValueError):
        return None
    if math.isnan(f) or math.isinf(f):
        return None
    return f


def trading_time_dict(quote) -> dict:
    """quote.trading_time（tqsdk Entity 或普通 dict）→ JSON 安全的纯 dict。

    形如 {"day": [["09:00:00", "10:15:00"], ...], "night": [[...]]}：只保留
    合法 [起, 止] 对，空侧省略。拿不到或未就绪时返回 {}（壳端时间条显示为全红）。
    """
    if quote is None:
        return {}
    try:
        raw = (
            quote.get("trading_time")
            if hasattr(quote, "get")
            else getattr(quote, "trading_time", None)
        )
    except Exception:
        return {}
    if not raw:
        return {}
    out: dict = {}
    for side in ("day", "night"):
        try:
            periods = raw.get(side) if hasattr(raw, "get") else getattr(raw, side, None)
        except Exception:
            continue
        if not periods:
            continue
        cleaned = []
        for period in periods:
            if isinstance(period, (list, tuple)) and len(period) >= 2:
                cleaned.append([str(period[0]), str(period[1])])
        if cleaned:
            out[side] = cleaned
    return out


def bars_from_frame(klines) -> list[dict]:
    """TqSdk K 线 DataFrame → JSON 行数组。

    datetime 列是纳秒时间戳，转毫秒整数，与成交记录的时间口径对齐；
    未就绪的行（NaN）原样保留字段为 None，由界面按需过滤。
    """
    bars: list[dict] = []
    for row in klines.itertuples(index=False):
        dt = _num(getattr(row, "datetime"))
        if dt is None:
            continue
        bars.append(
            {
                "datetime": int(dt / 1_000_000),  # 纳秒 → 毫秒
                "open": _num(getattr(row, "open")),
                "high": _num(getattr(row, "high")),
                "low": _num(getattr(row, "low")),
                "close": _num(getattr(row, "close")),
                "volume": _num(getattr(row, "volume")),
            }
        )
    return bars


def _rollover_boundary_ms(prev_day, day, trading_time: dict) -> int:
    """换月交易日 → 换月点毫秒（真实 epoch，与服务端 effective_time 同口径）。

    主连日历的 date 列是交易日零点（无时区的 pd.Timestamp，按东八区理解为该日
    00:00）。主连在换月交易日所属的交易时段开始时切到新主力：有夜盘的品种在
    前一交易日 21:00（北京时间，夜盘归属下一交易日）切换，无夜盘的品种在当日
    09:00 切换。tqsdk 主连 K 线的 datetime 是真实 UTC epoch 纳秒，这里产出
    真实 epoch 毫秒。
    """

    def bj_midnight_ms(ts) -> int:
        # pd.Timestamp.value 把「朴素时间」当 UTC 毫秒；北京时间的零点比它早 8 小时
        return int(ts.value // 1_000_000) - 8 * 3600 * 1000

    if trading_time.get("night"):
        # 换月交易日的夜盘从前一交易日 21:00 开始（周一的夜盘在周五晚）
        return bj_midnight_ms(prev_day) + 21 * 3600 * 1000
    # 无夜盘：当日 09:00（北京时间）
    return bj_midnight_ms(day) + 9 * 3600 * 1000


def old_contract_for(
    api, symbol: str, now_ms: int, trading_time: dict, n: int = 40,
) -> tuple[str, int]:
    """主连最近一次换月（近 1 个月内）的旧合约与换月点毫秒；没有返回 ("", 0)。

    用 tqsdk 的 query_his_cont_quotes 拉主连日历（交易日 → 主合约映射），
    取末尾相邻两行映射变化处：倒数第二行的主合约即换月前旧合约，最后一行
    为新主力。只在换月点距今 1 个月内返回——与服务器 0.4.122 同口径，
    更早的换月不再叠加显示。

    只支持主连（KQ.m@…）符号：具体合约（CZCE.SA701）没有「旧合约」概念。
    任何异常（拉不到日历、字段缺失）都返回 ("", 0)：旧合约叠加是展示增强，
    失败不能让主图报错。
    """
    if not symbol.startswith("KQ.m@"):
        return "", 0
    try:
        cont = api.query_his_cont_quotes(symbol, n=n)
    except Exception as e:
        _logger.warning("主连日历查询失败 (%s): %s", symbol, e)
        return "", 0
    if cont is None or len(cont) < 2 or symbol not in cont.columns:
        return "", 0
    # 最后一行是当前主力；往前找最后一次映射变化
    try:
        last = str(cont[symbol].iloc[-1]).strip()
    except Exception:
        return "", 0
    if not last:
        return "", 0
    idx = len(cont) - 1
    while idx > 0 and str(cont[symbol].iloc[idx - 1]).strip() == last:
        idx -= 1
    if idx == 0:
        return "", 0  # 整个窗口都是同一主力：窗口内没有换月
    old_contract = str(cont[symbol].iloc[idx - 1]).strip()
    if not old_contract:
        return "", 0
    try:
        boundary_ms = _rollover_boundary_ms(cont["date"].iloc[idx - 1], cont["date"].iloc[idx], trading_time)
    except Exception:
        return "", 0
    if boundary_ms <= 0 or now_ms - boundary_ms > OLD_CONTRACT_KEEP_SECONDS * 1000:
        return "", 0
    return old_contract, boundary_ms


def _filter_after(bars: list[dict], boundary_ms: int) -> list[dict]:
    """旧合约 K 线只保留换月点之后的段（换月前旧合约就是主连本身）。"""
    if boundary_ms <= 0:
        return bars
    return [b for b in bars if b["datetime"] >= boundary_ms]


def _subscribe_old_contract(
    api, contract: str, duration: str, data_length: int,
):
    """订阅旧合约 K 线；失败返回 None（旧合约叠加是展示增强，不影响主图）。"""
    try:
        return api.get_kline_serial(
            contract,
            DURATIONS.get(duration, DURATIONS[DEFAULT_DURATION]),
            data_length=data_length,
        )
    except Exception as e:
        _logger.warning("旧合约 K 线订阅失败 (%s): %s", contract, e)
        return None


class KlineWatcher:
    """单个订阅请求的 K 线常驻监听会话。

    独占一个守护线程运行 TqApi.wait_update()：
    - 内存中维护当前品种 + 周期的 K 线序列；
    - 有变化时节流广播（on_update 回调），每次带最后两根（覆盖当前根更新与新根出现）；
    - 品种 / 周期切换由 set_request 记录新请求，线程检测到后重建会话；
    - 断线后台退避重试，不影响主流程；
    - 换月旧合约叠加：主连换月后（近 1 个月内）额外订阅旧合约 K 线，
      只下发换月点之后的段（与服务端 0.4.122 同口径）。
    """

    def __init__(
        self,
        auth: tuple[str, str],
        on_update: Optional[Callable[[dict], None]] = None,
    ):
        self._auth = (auth[0], auth[1])
        self._on_update = on_update
        self._stopped = False

        self._request_lock = threading.Lock()
        self._symbol = ""
        self._duration = DEFAULT_DURATION
        # 会话代际：请求变化时递增，线程据此重建订阅
        self._generation = 0
        # 唤醒线程处理新请求（与「首截面就绪」分开，避免 ready 态被订阅动作污染）
        self._wake_event = threading.Event()

        self._ready_event = threading.Event()
        self._snapshot_lock = threading.Lock()
        self._snapshot: Optional[dict] = None
        self._error = ""
        # 换月旧合约叠加：主连换月后（近 1 个月内）旧合约 K 线继续叠加显示。
        # 只在守护线程内读写，发布到快照时才持 _snapshot_lock。
        self._old_contract: str = ""
        self._old_start_ms: int = 0
        self._old_checked_at: float = 0.0
        self._old_bars: list[dict] = []
        self._old_frame = None  # 旧合约 K 线序列（tqsdk DataFrame），无换月时为 None

        self._thread = threading.Thread(target=self._run, name="kline-watcher", daemon=True)

    @property
    def fingerprint(self) -> tuple:
        return self._auth

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        self._stopped = True
        self._ready_event.set()
        self._wake_event.set()

    def set_request(self, symbol: str, duration: str) -> None:
        """切换订阅目标；与当前不一致时唤醒线程重建会话。"""
        with self._request_lock:
            changed = symbol != self._symbol or duration != self._duration
            self._symbol = symbol
            self._duration = duration
            if changed:
                self._generation += 1
        if changed:
            # 旧快照属于上一个请求：立即作废，让 get_snapshot 等新截面
            # 而不是把旧品种数据当响应返回（否则壳端以为没反应）
            with self._snapshot_lock:
                self._snapshot = None
            # 旧合约叠加跟着请求走：上一品种的换月信息作废，重建会话时重查
            self._old_contract = ""
            self._old_start_ms = 0
            self._old_bars = []
            self._old_frame = None
            self._old_checked_at = 0.0
            self._ready_event.clear()
            self._wake_event.set()

    def current_request(self) -> tuple[str, str]:
        with self._request_lock:
            return self._symbol, self._duration

    def get_snapshot(self, wait_timeout: float = 2.0) -> dict:
        """获取最新 K 线快照；尚未就绪时最多等待 wait_timeout 秒。"""
        if not self._ready_event.is_set():
            self._ready_event.wait(timeout=wait_timeout)
        with self._snapshot_lock:
            if self._snapshot is not None:
                return copy.deepcopy(self._snapshot)
            symbol, duration = self.current_request()
            return {
                "symbol": symbol,
                "duration": duration,
                "bars": [],
                "trading_time": {},
                "error": self._error or "正在连接天勤获取行情…",
                "old_contract": "",
                "old_bars": [],
            }

    # -------- 守护线程 --------

    def _run(self) -> None:
        from tqsdk import TqApi
        from .tqsdk_records import get_shared_auth

        while not self._stopped:
            api = None
            switched = False
            symbol = ""
            duration = ""
            try:
                with self._request_lock:
                    symbol = self._symbol
                    duration = self._duration
                    generation = self._generation
                if not symbol:
                    # 还没有订阅请求，等待 set_request 唤醒
                    self._wake_event.wait(timeout=1.0)
                    self._wake_event.clear()
                    continue

                auth_obj = get_shared_auth(self._auth[0], self._auth[1])
                api = TqApi(auth=auth_obj, debug=False)
                klines = api.get_kline_serial(
                    symbol, DURATIONS.get(duration, DURATIONS[DEFAULT_DURATION]),
                    data_length=KLINE_COUNT,
                )
                # 同一会话顺带订阅 quote：只取 trading_time（品种级交易时段）给
                # 状态栏时间条用，不参与任何策略计算
                quote = api.get_quote(symbol)

                # 等待首截面：至少出现一根有效 K 线
                deadline = time.time() + 20.0
                while not self._stopped and time.time() < deadline:
                    rows = bars_from_frame(klines.tail(1))
                    if rows and rows[-1]["close"] is not None:
                        break
                    api.wait_update(deadline=min(deadline, time.time() + 1.0))
                if self._stopped:
                    break

                # 首帧先发主连（不等旧合约探测：query_his_cont_quotes 是网络请求，
                # 不能拖慢图打开）；探测成功后带旧合约再发一次增量
                self._error = ""
                self._publish(
                    symbol, duration, bars_from_frame(klines),
                    full=True, trading_time=trading_time_dict(quote),
                )
                self._ready_event.set()

                # 换月旧合约叠加：按主连日历发现最近换月（1 个月内），额外订阅
                # 旧合约 K 线，只下发换月点之后的段。发现失败不影响主图。
                self._old_contract = ""
                self._old_start_ms = 0
                self._old_bars = []
                self._old_frame = None
                self._old_checked_at = time.time()
                try:
                    self._sync_old_contract(
                        api, symbol, duration, trading_time_dict(quote),
                    )
                except Exception as e:
                    _logger.warning("旧合约换月探测失败 (%s): %s", symbol, e)
                if self._old_contract:
                    # 增量发布：主连只带尾部两根（快照已建立），旧合约段全量带出
                    self._publish(
                        symbol, duration, bars_from_frame(klines.tail(2)),
                        trading_time=trading_time_dict(quote),
                        old_contract=self._old_contract,
                        old_bars=self._old_bars,
                    )

                # 常驻收包推进循环：有变化时节流广播
                last_push = 0.0
                while not self._stopped:
                    with self._request_lock:
                        request_changed = (
                            generation != self._generation
                        )
                    if request_changed:
                        switched = True
                        break  # 重建会话以切换订阅
                    changed = api.wait_update(deadline=time.time() + _PUSH_INTERVAL)
                    now = time.time()
                    if changed and now - last_push >= _PUSH_INTERVAL:
                        last_push = now
                        # 主连换月可能在会话中途发生：按 _OLD_CHECK_INTERVAL 轮询重查
                        # （服务端同样节流查 contract_rollovers）；发现同一合约不重订
                        if now - self._old_checked_at >= _OLD_CHECK_INTERVAL:
                            self._old_checked_at = now
                            try:
                                self._sync_old_contract(
                                    api, symbol, duration, trading_time_dict(quote),
                                )
                            except Exception as e:
                                _logger.debug("旧合约重查失败: %s", e)
                        old_bars = self._old_bars
                        if self._old_frame is not None:
                            try:
                                old_bars = self._read_old_bars()
                                self._old_bars = old_bars
                            except Exception as e:
                                _logger.debug("旧合约 K 线读取失败: %s", e)
                        # 最后两根：覆盖「当前根更新」与「刚出现的新根」两种情形
                        self._publish(
                            symbol, duration, bars_from_frame(klines.tail(2)),
                            trading_time=trading_time_dict(quote),
                            old_contract=self._old_contract,
                            old_bars=old_bars,
                        )

            except Exception as e:
                _logger.warning("K 线行情监听异常 (%s %s): %s", symbol, duration, e)
                self._error = str(e)
                self._ready_event.set()
            finally:
                if api is not None:
                    try:
                        api.close()
                    except Exception:
                        pass

            if self._stopped:
                break
            if switched:
                # 切换订阅立即重建；只有异常才退避，否则换品种要白等 5 秒
                continue
            for _ in range(10):
                if self._stopped:
                    break
                time.sleep(0.5)

    # -------- 换月旧合约叠加（主连换月后底层淡色显示 1 个月，与服务端 0.4.122 同口径） --------

    def _sync_old_contract(self, api, symbol: str, duration: str, trading_time: dict) -> None:
        """按主连日历发现最近一次换月（1 个月内）并订阅旧合约 K 线。

        只在守护线程里调用。任何失败都只记日志并保持「无旧合约」，
        不能影响主连 K 线的发布。会话中途按 60s 重查：旧合约与换月点都没变
        时直接返回，保留已有订阅与序列（不重复发 set_chart）。
        """
        if not symbol.startswith("KQ.m@"):
            return
        now_ms = int(time.time() * 1000)
        old_contract, boundary_ms = old_contract_for(
            api, symbol, now_ms, trading_time,
        )
        if old_contract == self._old_contract and boundary_ms == self._old_start_ms:
            return  # 同名同点：保留已有订阅与序列
        # 换月点变了（或刚发现 / 过期失效）：清掉旧订阅，按新合约重建
        self._old_contract = old_contract
        self._old_start_ms = boundary_ms
        self._old_frame = None
        self._old_bars = []
        if not old_contract:
            return
        old_frame = _subscribe_old_contract(api, old_contract, duration, KLINE_COUNT)
        if old_frame is None:
            # 订阅失败：当作「没有旧合约」，下次重查会重新尝试
            self._old_contract = ""
            self._old_start_ms = 0
            return
        self._old_frame = old_frame
        self._old_bars = self._filter_old(bars_from_frame(old_frame))

    def _filter_old(self, bars: list[dict]) -> list[dict]:
        """旧合约 K 线只保留换月点之后的段（换月前旧合约就是主连本身）。"""
        return _filter_after(bars, self._old_start_ms)

    def _read_old_bars(self) -> list[dict]:
        """读取当前旧合约订阅的 K 线（换月点之后），无订阅时返回空列表。"""
        if self._old_frame is None:
            return []
        return self._filter_old(bars_from_frame(self._old_frame))

    def _publish(
        self,
        symbol: str,
        duration: str,
        bars: list[dict],
        full: bool = False,
        trading_time: Optional[dict] = None,
        old_contract: str = "",
        old_bars: Optional[list[dict]] = None,
    ) -> None:
        """更新内存快照并触发广播回调。"""
        if (symbol, duration) != self.current_request():
            # 请求已切换：旧会话（含首截面 full）的迟到发布直接丢弃，
            # 不覆盖新请求的快照（品种与周期都要一致，防跨周期混入）
            return
        if trading_time is None:
            trading_time = {}
        if old_bars is None:
            old_bars = []
        with self._snapshot_lock:
            if full:
                self._snapshot = {
                    "symbol": symbol,
                    "duration": duration,
                    "bars": bars,
                    "trading_time": trading_time,
                    "error": "",
                    "old_contract": old_contract,
                    "old_bars": old_bars,
                }
            else:
                # 增量广播只带尾部两根（按时间递增），直接替换快照末尾，
                # 无需每轮重建 4000 根的 dict 再全量排序
                snapshot = self._snapshot
                if snapshot is not None and snapshot["symbol"] == symbol and bars:
                    existing = snapshot["bars"]
                    start = bars[0]["datetime"]
                    idx = len(existing)
                    while idx > 0 and existing[idx - 1]["datetime"] >= start:
                        idx -= 1
                    snapshot["bars"] = (existing[:idx] + bars)[-KLINE_COUNT:]
                    snapshot["trading_time"] = trading_time
                    snapshot["error"] = ""
                    snapshot["old_contract"] = old_contract
                    snapshot["old_bars"] = old_bars

        if self._on_update is not None and not self._stopped:
            try:
                self._on_update({
                    "symbol": symbol,
                    "duration": duration,
                    "full": full,
                    "bars": bars,
                    "trading_time": trading_time,
                    "old_contract": old_contract,
                    "old_bars": old_bars,
                })
            except Exception as e:
                _logger.error("K 线更新广播回调异常: %s", e)
