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


class KlineWatcher:
    """单个订阅请求的 K 线常驻监听会话。

    独占一个守护线程运行 TqApi.wait_update()：
    - 内存中维护当前品种 + 周期的 K 线序列；
    - 有变化时节流广播（on_update 回调），每次带最后两根（覆盖当前根更新与新根出现）；
    - 品种 / 周期切换由 set_request 记录新请求，线程检测到后重建会话；
    - 断线后台退避重试，不影响主流程。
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
            }

    # -------- 守护线程 --------

    def _run(self) -> None:
        from tqsdk import TqApi
        from .tqsdk_records import get_shared_auth

        while not self._stopped:
            api = None
            switched = False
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

                self._error = ""
                self._publish(
                    symbol, duration, bars_from_frame(klines),
                    full=True, trading_time=trading_time_dict(quote),
                )
                self._ready_event.set()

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
                        # 最后两根：覆盖「当前根更新」与「刚出现的新根」两种情形
                        self._publish(
                            symbol, duration, bars_from_frame(klines.tail(2)),
                            trading_time=trading_time_dict(quote),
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

    def _publish(
        self,
        symbol: str,
        duration: str,
        bars: list[dict],
        full: bool = False,
        trading_time: Optional[dict] = None,
    ) -> None:
        """更新内存快照并触发广播回调。"""
        if (symbol, duration) != self.current_request():
            # 请求已切换：旧会话（含首截面 full）的迟到发布直接丢弃，
            # 不覆盖新请求的快照（品种与周期都要一致，防跨周期混入）
            return
        if trading_time is None:
            trading_time = {}
        with self._snapshot_lock:
            if full:
                self._snapshot = {
                    "symbol": symbol,
                    "duration": duration,
                    "bars": bars,
                    "trading_time": trading_time,
                    "error": "",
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

        if self._on_update is not None and not self._stopped:
            try:
                self._on_update({
                    "symbol": symbol,
                    "duration": duration,
                    "full": full,
                    "bars": bars,
                    "trading_time": trading_time,
                })
            except Exception as e:
                _logger.error("K 线更新广播回调异常: %s", e)
