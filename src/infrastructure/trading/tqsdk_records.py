"""账户交易数据快照（当日资金 / 持仓 / 委托 / 成交）。

提供两种模式：
1. AccountRecordsManager / AccountRecordsWatcher：常驻只读会话守护，保持 TqApi 长连接并监听
   柜台 WebSocket 推送，维护内存快照并向 UI 广播实时更新（毫秒级查询，推拉结合）。
2. fetch_account_records：单次临时会话查询（用于单元测试或管理器未就绪时的降级路径）。

认证凭据统一经 get_shared_auth 缓存复用，避免每次新建连接重复向 ShinnyTech 发起 HTTP 取 token。
"""

import copy
import logging
import math
import threading
import time
from datetime import datetime, timedelta, timezone
from typing import Callable, Optional

from ...domain.entities import Account
from ...domain.repositories import TradeHistoryRepository

_logger = logging.getLogger("tqsdk.records")

# 交易时间固定按北京时间展示：期货交易时段不随运行机器的本地时区变化。
# 中国无夏令时，用固定偏移而非 zoneinfo（Windows 没有系统 tz 数据库）。
_BEIJING = timezone(timedelta(hours=8))

_DIRECTION_TEXT = {"BUY": "买", "SELL": "卖"}
_OFFSET_TEXT = {
    "OPEN": "开仓",
    "CLOSE": "平仓",
    "CLOSETODAY": "平今",
    "CLOSEYESTERDAY": "平昨",
}
_ORDER_STATUS_TEXT = {"ALIVE": "已报", "FINISHED": "已完"}


# -------- 第三层：快期认证凭据缓存复用 --------

_auth_cache_lock = threading.Lock()
_auth_cache: dict[tuple[str, str], object] = {}


def get_shared_auth(account: Optional[str], password: Optional[str]) -> Optional[object]:
    """获取已登录的 TqAuth 实例（进程生命周期内缓存）。

    TqAuth.login() 每次调用都会打 ShinnyTech 的 HTTPS 网关取 token（耗时 1.1~1.3s）。
    这里包装为幂等单例，避免重复取 token。
    """
    if not account or not password:
        return None
    key = (account, password)
    with _auth_cache_lock:
        cached = _auth_cache.get(key)
        if cached is not None:
            return cached

        from tqsdk import TqAuth

        class _LoggedInAuth(TqAuth):
            _already_logged_in = False

            def login(self) -> None:
                if self._already_logged_in:
                    return
                super().login()
                self._already_logged_in = True

        auth_obj = _LoggedInAuth(account, password)
        auth_obj.init(mode="real")
        auth_obj.login()
        _auth_cache[key] = auth_obj
        return auth_obj


def clear_auth_cache() -> None:
    """清除凭据缓存（在配置彻底重置或凭据失效时调用）。"""
    with _auth_cache_lock:
        _auth_cache.clear()


def _number(value) -> Optional[float]:
    """tqsdk 未就绪的字段是 nan；JSON 不允许 NaN，统一转 None。"""
    if value is None:
        return None
    try:
        number = float(value)
    except (TypeError, ValueError):
        return None
    if math.isnan(number) or math.isinf(number):
        return None
    return number


def _text(value) -> str:
    return "" if value is None else str(value)


def _int(value, default: int = 0) -> int:
    """手数类字段：tqsdk 初始值可能是 nan/None，统一落到 default。"""
    number = _number(value)
    return default if number is None else int(number)


def _time_text(nanoseconds) -> Optional[str]:
    """tqsdk 时间字段是 unix 纳秒，转北京时间可读文本（精确到毫秒，客户端直接展示）。"""
    number = _number(nanoseconds)
    if not number:
        return None
    dt = datetime.fromtimestamp(number / 1e9, _BEIJING)
    return dt.strftime("%Y-%m-%d %H:%M:%S.%f")[:-3]


def _symbol(exchange_id: str, instrument_id: str) -> str:
    if exchange_id and instrument_id:
        return f"{exchange_id}.{instrument_id}"
    return instrument_id or exchange_id


def _account_snapshot(account_obj) -> dict:
    acc = account_obj
    return {
        "balance": _number(acc.balance),
        "available": _number(acc.available),
        "margin": _number(acc.margin),
        "float_profit": _number(acc.float_profit),
        "position_profit": _number(acc.position_profit),
        "close_profit": _number(acc.close_profit),
        "commission": _number(acc.commission),
        "risk_ratio": _number(acc.risk_ratio),
        "pre_balance": _number(acc.pre_balance),
        "static_balance": _number(acc.static_balance),
    }


def _position_rows(positions, api=None, trades=None) -> list[dict]:
    """一个合约的多空各成一行（与快期持仓列表一致），无持仓方向不输出。"""
    rows: list[dict] = []
    quotes_cache: dict[str, Any] = {}

    # 统计当日开仓成交手续费 (symbol, "BUY"/"SELL") -> (total_volume, total_commission)
    open_comm_map: dict[tuple[str, str], tuple[int, float]] = {}
    if trades:
        trade_items = trades.values() if hasattr(trades, "values") else trades
        for t in trade_items:
            t_offset = _text(getattr(t, "offset", None) or (t.get("offset") if isinstance(t, dict) else ""))
            if t_offset in ("OPEN", ""):
                t_ex = _text(getattr(t, "exchange_id", None) or (t.get("exchange_id") if isinstance(t, dict) else ""))
                t_ins = _text(getattr(t, "instrument_id", None) or (t.get("instrument_id") if isinstance(t, dict) else ""))
                t_sym = _symbol(t_ex, t_ins)
                if not t_sym and isinstance(t, dict):
                    t_sym = t.get("symbol", "")
                t_dir = _text(getattr(t, "direction", None) or (t.get("direction") if isinstance(t, dict) else ""))
                t_vol = _int(getattr(t, "volume", None) or (t.get("volume") if isinstance(t, dict) else 0))
                t_comm = _number(getattr(t, "commission", None) or (t.get("commission") if isinstance(t, dict) else None))
                if t_vol > 0 and t_comm is not None:
                    curr_vol, curr_comm = open_comm_map.get((t_sym, t_dir), (0, 0.0))
                    open_comm_map[(t_sym, t_dir)] = (curr_vol + t_vol, curr_comm + t_comm)

    for symbol, pos in positions.items():
        exchange_id = _text(pos.exchange_id) or symbol.split(".", 1)[0]
        instrument_id = _text(pos.instrument_id) or (symbol.split(".", 1)[-1] if "." in symbol else symbol)
        base = _symbol(exchange_id, instrument_id)

        last_price_from_quote = None
        if api is not None:
            if base not in quotes_cache:
                try:
                    quotes_cache[base] = api.get_quote(base)
                except Exception:
                    quotes_cache[base] = None
            quote_obj = quotes_cache.get(base)
            if quote_obj is not None:
                last_price_from_quote = _number(getattr(quote_obj, "last_price", None))

        for direction, volume, open_price, position_price, float_profit, margin in (
            (
                "多",
                pos.pos_long,
                pos.open_price_long,
                pos.position_price_long,
                pos.float_profit_long,
                pos.margin_long,
            ),
            (
                "空",
                pos.pos_short,
                pos.open_price_short,
                pos.position_price_short,
                pos.float_profit_short,
                pos.margin_short,
            ),
        ):
            if not volume:
                continue

            num_vol = _int(volume)
            num_open = _number(open_price)
            num_float_profit = _number(float_profit)

            # 确定当前价：优先 quote.last_price；若未就绪则尝试根据浮动盈亏反推
            calc_last_price = last_price_from_quote
            if calc_last_price is None and num_vol > 0 and num_open is not None and num_float_profit is not None:
                multiplier = _get_multiplier(api, base)
                if multiplier > 0:
                    diff = num_float_profit / (num_vol * multiplier)
                    calc_last_price = round(num_open + diff if direction == "多" else num_open - diff, 4)

            # 持仓手续费：按当日开仓成交按手数等比分摊
            pos_comm = None
            target_dir = "BUY" if direction == "多" else "SELL"
            if (base, target_dir) in open_comm_map:
                t_vol, t_comm = open_comm_map[(base, target_dir)]
                if t_vol > 0:
                    pos_comm = round((t_comm / t_vol) * num_vol, 2)

            rows.append(
                {
                    "symbol": base,
                    "direction": direction,
                    "volume": num_vol,
                    "open_price": num_open,
                    "position_price": _number(position_price),
                    "last_price": _number(calc_last_price),
                    "float_profit": num_float_profit,
                    "commission": pos_comm,
                    "margin": _number(margin),
                }
            )
    rows.sort(key=lambda row: (row["symbol"], row["direction"]))
    return rows


_COMMODITY_MULTIPLIERS = {
    "rb": 10, "hc": 10, "i": 100, "j": 100, "jm": 60,
    "cu": 5, "al": 5, "zn": 5, "ni": 1, "sn": 1, "au": 1000, "ag": 15,
    "m": 10, "y": 10, "p": 10, "c": 10, "cs": 10, "a": 10, "b": 10,
    "ta": 5, "ma": 10, "eg": 10, "eb": 5, "sa": 20, "ur": 20, "fg": 20,
    "if": 300, "ih": 300, "ic": 200, "im": 200, "t": 10000, "tf": 10000,
}


def _extract_variety(symbol: str) -> str:
    """从合约代码（如 SHFE.rb2501、KQ.m@DCE.i）提取品种小写前缀（如 rb、i）。"""
    code = symbol.split(".")[-1]
    letters = []
    for ch in code:
        if ch.isalpha():
            letters.append(ch)
        elif letters:
            break
    return "".join(letters).lower()


def _get_multiplier(api, symbol: str) -> float:
    """获取合约乘数：优先读 quote.volume_multiple，兜底查常见品种速查表，最终为 1.0。"""
    if api is not None:
        try:
            quote = api.get_quote(symbol)
            vm = _number(getattr(quote, "volume_multiple", None))
            if vm and vm > 0:
                return float(vm)
        except Exception:
            pass
    variety = _extract_variety(symbol)
    return float(_COMMODITY_MULTIPLIERS.get(variety, 1.0))


def _source_label(account: Account, symbol: str) -> str:
    """根据账户策略配置与品种标记来源：策略品种标为策略名或智能信号，否则标为手动/外部。"""
    configured_symbols = account.symbols or []
    is_strategy_symbol = False
    for s in configured_symbols:
        if symbol == s or symbol.startswith(s + ".") or s.startswith(symbol + "."):
            is_strategy_symbol = True
            break
        # 兼容主连/实际合约的映射判断
        if _extract_variety(symbol) == _extract_variety(s):
            is_strategy_symbol = True
            break
    if is_strategy_symbol:
        return account.strategy if account.strategy else "智能信号"
    return "手动/外部"


def _order_rows(orders, account: Optional[Account] = None) -> list[dict]:
    rows = []
    for order in orders.values():
        sym = _symbol(_text(order.exchange_id), _text(order.instrument_id))
        source = _source_label(account, sym) if account else "智能信号"
        rows.append(
            {
                "order_id": _text(order.order_id),
                "symbol": sym,
                "direction": _text(order.direction),
                "direction_text": _DIRECTION_TEXT.get(_text(order.direction), _text(order.direction)),
                "offset": _text(order.offset),
                "offset_text": _OFFSET_TEXT.get(_text(order.offset), _text(order.offset)),
                "volume_orign": _int(order.volume_orign),
                "volume_left": _int(order.volume_left),
                "limit_price": _number(order.limit_price),
                "trade_price": _number(order.trade_price),
                "status": _text(order.status),
                "status_text": _ORDER_STATUS_TEXT.get(_text(order.status), _text(order.status)),
                "last_msg": _text(order.last_msg),
                "insert_time": _time_text(order.insert_date_time),
                "source": source,
            }
        )
    # 新委托在前：insert_date_time 是纳秒，直接按字符串时间倒序等价于时间倒序
    rows.sort(key=lambda row: row["insert_time"] or "", reverse=True)
    return rows


def _trade_rows(
    trades,
    account: Optional[Account] = None,
    api=None,
    history_trades: Optional[list[dict]] = None,
) -> list[dict]:
    # 先按时间升序排序以进行 FIFO 平仓盈亏匹配
    raw_list = []
    for trade in trades.values():
        sym = _symbol(_text(trade.exchange_id), _text(trade.instrument_id))
        source = _source_label(account, sym) if account else "智能信号"
        raw_list.append(
            {
                "trade_id": _text(trade.trade_id),
                "order_id": _text(trade.order_id),
                "symbol": sym,
                "direction": _text(trade.direction),
                "direction_text": _DIRECTION_TEXT.get(_text(trade.direction), _text(trade.direction)),
                "offset": _text(trade.offset),
                "offset_text": _OFFSET_TEXT.get(_text(trade.offset), _text(trade.offset)),
                "price": _number(trade.price),
                "volume": _int(trade.volume),
                "trade_time": _time_text(trade.trade_date_time),
                "commission": _number(getattr(trade, "commission", None)),
                "source": source,
                "_raw_time": getattr(trade, "trade_date_time", 0) or 0,
            }
        )
    raw_list.sort(key=lambda x: x["_raw_time"])

    # 计算单笔平仓盈亏
    open_pools: dict[str, dict[str, list[dict]]] = {}  # symbol -> {"BUY": [...], "SELL": [...]}
    multipliers_cache: dict[str, float] = {}

    # 平昨仓的开仓成本不在当日成交里（tqsdk 只给当日数据）：先把跨日历史按时间
    # 升序重放进 FIFO 池，历史平仓先行消耗历史开仓，剩余部分即昨仓，当日平仓在
    # 其上继续配对。不能用"当前持仓开仓价"兜底——反手后当前持仓已是另一笔仓，
    # 会把盈亏算错甚至随持仓漂移。
    if history_trades:
        for t in sorted(history_trades, key=lambda r: r.get("trade_time") or ""):
            h_sym = t.get("symbol") or ""
            h_offset = t.get("offset") or ""
            h_direction = t.get("direction") or ""
            if not h_sym or h_direction not in ("BUY", "SELL"):
                continue
            if h_sym not in open_pools:
                open_pools[h_sym] = {"BUY": [], "SELL": []}
            if h_offset == "OPEN":
                h_price = _number(t.get("price"))
                h_vol = int(t.get("volume") or 0)
                if h_price is not None and h_vol > 0:
                    open_pools[h_sym][h_direction].append({"price": h_price, "volume": h_vol, "time": t.get("trade_time") or ""})
            elif h_offset in ("CLOSE", "CLOSETODAY", "CLOSEYESTERDAY"):
                pool = open_pools[h_sym]["BUY" if h_direction == "SELL" else "SELL"]
                remaining = int(t.get("volume") or 0)
                while pool and remaining > 0:
                    head = pool[0]
                    take = min(head["volume"], remaining)
                    head["volume"] -= take
                    remaining -= take
                    if head["volume"] <= 0:
                        pool.pop(0)

    for row in raw_list:
        sym = row["symbol"]
        offset = row["offset"]
        direction = row["direction"]
        price = row["price"]
        vol = row["volume"]

        if sym not in multipliers_cache:
            multipliers_cache[sym] = _get_multiplier(api, sym)
        multiplier = multipliers_cache[sym]

        if sym not in open_pools:
            open_pools[sym] = {"BUY": [], "SELL": []}

        if offset == "OPEN":
            row["realized_profit"] = None
            if price is not None and vol > 0:
                open_pools[sym][direction].append({"price": price, "volume": vol, "time": row["trade_time"]})
        elif offset in ("CLOSE", "CLOSETODAY", "CLOSEYESTERDAY"):
            # 平多（SELL）平的是之前的 BUY；平空（BUY）平的是之前的 SELL
            target_direction = "BUY" if direction == "SELL" else "SELL"
            pool = open_pools[sym][target_direction]
            remaining_to_close = vol
            matched_cost = 0.0
            matched_volume = 0
            first_open_time = None

            while pool and remaining_to_close > 0:
                head = pool[0]
                if first_open_time is None:
                    first_open_time = head.get("time") or None
                matched_vol = min(head["volume"], remaining_to_close)
                matched_cost += head["price"] * matched_vol
                matched_volume += matched_vol
                head["volume"] -= matched_vol
                remaining_to_close -= matched_vol
                if head["volume"] <= 0:
                    pool.pop(0)

            # 开仓池配不满（历史记录缺失的平昨仓）时保持 None：宁可显示为空，
            # 也不能拿不相干的价格硬算出误导用户的盈亏。
            if matched_volume > 0 and price is not None:
                avg_open_price = matched_cost / matched_volume
                # 平多：(平仓价 - 开仓价) * 手数 * 乘数
                # 平空：(开仓价 - 平仓价) * 手数 * 乘数
                point_diff = (price - avg_open_price) if direction == "SELL" else (avg_open_price - price)
                profit = point_diff * matched_volume * multiplier
                row["realized_profit"] = round(profit, 2)
                # 配对结果随行输出：壳端 K 线连线/三角形直接使用，保证图与账本一致
                # （配对开仓可能来自跨日历史，壳端只有当日成交、无法自行重放）
                row["open_price"] = round(avg_open_price, 2)
                row["open_time"] = first_open_time
            else:
                row["realized_profit"] = None
        else:
            row["realized_profit"] = None

        row.pop("_raw_time", None)

    # 最终输出按成交时间倒序
    raw_list.sort(key=lambda r: r["trade_time"] or "", reverse=True)
    return raw_list


def _load_history_for_replay(
    history_repo, account_id: str, trade_map
) -> Optional[list[dict]]:
    """读取跨日历史成交（排除当日 trade_id），供 _trade_rows 的 FIFO 池预热。

    当日成交按 trade_id 排除而非按日期切分：夜盘翻日时同一笔成交会同时
    出现在库与 get_trade() 里，按日期切会重复计入。查询失败返回 None，
    退化为只按当日成交配对（当日开平仍然正确）。
    """
    if history_repo is None or not account_id:
        return None
    day_trades = list(trade_map.values()) if trade_map else []
    if not day_trades:
        return None
    try:
        day_ids = {_text(t.trade_id) for t in day_trades}
        all_rows = history_repo.query_trades(account_id, date_range="all", limit=100000)
        return [r for r in all_rows if r.get("trade_id") not in day_ids]
    except Exception as e:
        _logger.warning("加载历史成交用于平仓盈亏回放失败: %s", e)
        return None


def _build_snapshot_dict(
    account: Account, api, acc, history_trades: Optional[list[dict]] = None
) -> dict:
    pos_map = api.get_position()
    trade_map = api.get_trade()
    return {
        "account_id": account.id,
        "kind": account.kind,
        "label": account.label or account.id,
        "account": _account_snapshot(acc),
        "positions": _position_rows(pos_map, api=api, trades=trade_map),
        "orders": _order_rows(api.get_order(), account=account),
        "trades": _trade_rows(trade_map, account=account, api=api, history_trades=history_trades),
    }



def fetch_account_records(
    account: Account,
    auth: tuple[Optional[str], Optional[str]],
    timeout: float = 20.0,
    history_repo: Optional[TradeHistoryRepository] = None,
) -> dict:
    """查询单个账户的当日资金、持仓、委托与成交（单次临时会话）。

    账户尚未连接成功时字段可能是空值；等待 account.balance 就绪（最多 timeout
    秒）后返回当时能拿到的数据，而不是无限等待。
    """
    from tqsdk import TqAccount, TqApi, TqKq

    auth_obj = get_shared_auth(auth[0], auth[1])

    if account.kind == "live":
        account_obj = TqAccount(account.broker, account.trade_account, account.trade_password)
    else:
        account_obj = TqKq()

    api = TqApi(account_obj, auth=auth_obj, _debug=False)
    try:
        deadline = time.time() + timeout
        acc = api.get_account()
        while _number(acc.balance) is None and time.time() < deadline:
            api.wait_update(deadline=deadline)

        snapshot = _build_snapshot_dict(
            account,
            api,
            acc,
            history_trades=_load_history_for_replay(history_repo, account.id, api.get_trade()),
        )
        if history_repo is not None and snapshot.get("trades"):
            try:
                history_repo.save_trades(account.id, snapshot["trades"])
            except Exception as e:
                _logger.warning("历史成交持久化异常: %s", e)
        return snapshot
    finally:
        try:
            api.close()
        except Exception:
            pass



# -------- 第二层：常驻只读会话守护与实时更新管理器 --------


class AccountRecordsWatcher:
    """单个账户的交易记录常驻监听会话。

    独占一个守护线程持续运行 TqApi.wait_update()：
    - 内存中维护最新的资金、持仓、委托、成交快照；
    - 当快期推送数据变更时，重新抽取快照并触发 on_update 回调；
    - 查询时从内存快照直接返回（0 毫秒响应）；
    - 若网络中断或凭据异常，捕获并在后台退避重试，不影响主流程。
    """

    def __init__(
        self,
        account: Account,
        on_update: Optional[Callable[[str, str, dict], None]] = None,
        history_repo: Optional[TradeHistoryRepository] = None,
    ):
        self.account = account
        self._on_update = on_update
        self._history_repo = history_repo
        self._stopped = False

        self._ready_event = threading.Event()
        self._snapshot_lock = threading.Lock()
        self._snapshot: Optional[dict] = None
        self._error: str = ""
        self._fingerprint = self._calc_fingerprint(account)
        # 跨日历史成交缓存：快照每次数据变化都重建，而历史集合只在交易日
        # 翻面（当日成交重置）时才变化，按当日最早成交的 trade_id 做缓存键。
        self._history_cache: Optional[list[dict]] = None
        self._history_cache_key: Optional[str] = None
        # 上次已持久化的成交快照：资金/持仓/委托变化不应触发成交全量 upsert
        self._persisted_trades: Optional[list[dict]] = None
        self._thread = threading.Thread(
            target=self._run,
            name=f"records-watcher-{account.id}",
            daemon=True,
        )

    @staticmethod
    def _calc_fingerprint(account: Account) -> tuple:
        return (
            account.id,
            account.kind,
            account.enabled,
            account.tq_account,
            account.tq_password,
            account.broker,
            account.trade_account,
            account.trade_password,
        )

    @property
    def is_configured(self) -> bool:
        """检查账户是否有最基本的凭据以建立会话。"""
        if not self.account.enabled:
            return False
        if not self.account.tq_account or not self.account.tq_password:
            return False
        if self.account.kind == "live":
            if not self.account.broker or not self.account.trade_account or not self.account.trade_password:
                return False
        return True

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        self._stopped = True
        self._ready_event.set()

    def get_snapshot(self, wait_timeout: float = 0.5) -> dict:
        """获取最新快照。若尚未 ready，最多等待 wait_timeout 秒。"""
        if not self._ready_event.is_set():
            self._ready_event.wait(timeout=wait_timeout)
        with self._snapshot_lock:
            if self._snapshot is not None:
                return copy.deepcopy(self._snapshot)
            return {
                "account_id": self.account.id,
                "kind": self.account.kind,
                "label": self.account.label or self.account.id,
                "error": self._error or ("正在连接快期获取数据…" if self.is_configured else "账户尚未配置完整"),
                "account": {},
                "positions": [],
                "orders": [],
                "trades": [],
            }

    def _run(self) -> None:
        if not self.is_configured:
            self._error = "账户尚未配置完整或已停用"
            self._ready_event.set()
            return

        from tqsdk import TqAccount, TqApi, TqKq

        while not self._stopped:
            api = None
            try:
                auth_obj = get_shared_auth(self.account.tq_account, self.account.tq_password)
                if self.account.kind == "live":
                    account_obj = TqAccount(
                        self.account.broker,
                        self.account.trade_account,
                        self.account.trade_password,
                    )
                else:
                    account_obj = TqKq()

                api = TqApi(account_obj, auth=auth_obj, _debug=False)
                acc = api.get_account()

                # 等待首次数据截面同步就绪
                deadline = time.time() + 20.0
                while _number(acc.balance) is None and time.time() < deadline and not self._stopped:
                    api.wait_update(deadline=min(deadline, time.time() + 1.0))

                if self._stopped:
                    break

                # 初始快照就绪
                self._error = ""
                self._refresh_and_notify(api, acc)
                self._ready_event.set()

                # 常驻收包推进循环：有数据变化时更新快照并广播
                while not self._stopped:
                    changed = api.wait_update(deadline=time.time() + 1.0)
                    if changed and not self._stopped:
                        self._refresh_and_notify(api, acc)

            except Exception as e:
                _logger.warning("账户 %s 交易记录监听异常: %s", self.account.id, e)
                self._error = str(e)
                self._ready_event.set()
            finally:
                if api is not None:
                    try:
                        api.close()
                    except Exception:
                        pass

            # 异常断线后休眠 15 秒（可被 stop 打断）后重试
            for _ in range(30):
                if self._stopped:
                    break
                time.sleep(0.5)

    def _cached_history(self, trade_map) -> Optional[list[dict]]:
        """带缓存的 _load_history_for_replay。

        查询失败不更新缓存键，下个刷新周期自动重试，避免把瞬时异常缓存一整天。
        """
        if self._history_repo is None:
            return None
        day_trades = list(trade_map.values())
        if not day_trades:
            return None
        first = min(day_trades, key=lambda t: getattr(t, "trade_date_time", 0) or 0)
        key = _text(getattr(first, "trade_id", None))
        if key and key != self._history_cache_key:
            loaded = _load_history_for_replay(self._history_repo, self.account.id, trade_map)
            if loaded is not None:
                self._history_cache = loaded
                self._history_cache_key = key
        return self._history_cache

    def _refresh_and_notify(self, api, acc) -> None:
        new_snapshot = _build_snapshot_dict(
            self.account, api, acc, history_trades=self._cached_history(api.get_trade())
        )
        with self._snapshot_lock:
            old_snapshot = self._snapshot
            if old_snapshot == new_snapshot:
                return
            self._snapshot = new_snapshot

        if self._history_repo is not None and new_snapshot.get("trades"):
            # 快照变化常来自资金/持仓/委托的跳动，成交本身没变时不必全量 upsert
            trades = new_snapshot["trades"]
            if trades != self._persisted_trades:
                try:
                    self._history_repo.save_trades(self.account.id, trades)
                    self._persisted_trades = [dict(t) for t in trades]
                except Exception as e:
                    _logger.warning("历史成交自动持久化异常: %s", e)

        if self._on_update is not None and not self._stopped:
            try:
                self._on_update(self.account.id, self.account.kind, new_snapshot)
            except Exception as e:
                _logger.error("记录更新广播回调异常: %s", e)



class AccountRecordsManager:
    """管理所有账户的记录监听会话。"""

    def __init__(
        self,
        on_update: Optional[Callable[[str, str, dict], None]] = None,
        history_repo: Optional[TradeHistoryRepository] = None,
    ):
        self._on_update = on_update
        self._history_repo = history_repo
        self._watchers: dict[str, AccountRecordsWatcher] = {}
        self._lock = threading.Lock()

    def sync_accounts(self, accounts: list[Account]) -> None:
        """根据最新账户列表同步 watcher 会话（增/删/凭据变更重连）。"""
        account_map = {a.id: a for a in accounts}
        with self._lock:
            # 清理已删除的账户
            for acc_id, watcher in list(self._watchers.items()):
                if acc_id not in account_map:
                    watcher.stop()
                    del self._watchers[acc_id]
                else:
                    new_acc = account_map[acc_id]
                    if watcher._fingerprint != AccountRecordsWatcher._calc_fingerprint(new_acc):
                        watcher.stop()
                        del self._watchers[acc_id]

            # 启动新增或变更的账户
            for acc_id, acc in account_map.items():
                if acc_id not in self._watchers:
                    watcher = AccountRecordsWatcher(
                        acc,
                        on_update=self._on_update,
                        history_repo=self._history_repo,
                    )
                    self._watchers[acc_id] = watcher
                    watcher.start()

    def get_records(
        self,
        accounts: list[Account],
        wait_timeout: float = 0.5,
        date_range: str = "today",
    ) -> list[dict]:
        """按账户列表获取快照数据（毫秒级）。支持 date_range 历史范围筛选。"""
        records: list[dict] = []
        with self._lock:
            watchers = dict(self._watchers)

        for acc in accounts:
            watcher = watchers.get(acc.id)
            if watcher is not None:
                snapshot = watcher.get_snapshot(wait_timeout=wait_timeout)
            else:
                snapshot = {
                    "account_id": acc.id,
                    "kind": acc.kind,
                    "label": acc.label or acc.id,
                    "error": "未启动监听会话",
                    "account": {},
                    "positions": [],
                    "orders": [],
                    "trades": [],
                }

            # 跨日或全部历史查询：若指定了非 today，从 SQLite 历史库中提取对应时间区间的成交
            if date_range != "today" and self._history_repo is not None:
                try:
                    historical_trades = self._history_repo.query_trades(
                        acc.id, date_range=date_range
                    )
                    snapshot["trades"] = historical_trades
                except Exception as e:
                    _logger.warning("查询历史成交异常: %s", e)

            records.append(snapshot)
        return records


    def close(self) -> None:
        """释放所有常驻会话。"""
        with self._lock:
            for watcher in self._watchers.values():
                watcher.stop()
            self._watchers.clear()
        clear_auth_cache()

