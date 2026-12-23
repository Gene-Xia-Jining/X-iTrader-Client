"""K 线行情会话与 klines.subscribe 契约测试（不连真实天勤）。"""

import asyncio
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from src.backend.service import BackendService
from src.domain.entities import Account
from src.infrastructure.trading.tqsdk_klines import (
    DEFAULT_DURATION,
    KlineWatcher,
    bars_from_frame,
    trading_time_dict,
)


class _Row:
    """模拟 K 线 DataFrame 的一行（itertuples 产出的 namedtuple 的鸭子类型替身）。"""

    def __init__(self, dt, o, h, l, c, v):
        self.datetime = dt
        self.open = o
        self.high = h
        self.low = l
        self.close = c
        self.volume = v


class _Frame:
    def __init__(self, rows):
        self._rows = rows

    def itertuples(self, index=False):
        return iter(self._rows)

    def tail(self, n):
        return _Frame(self._rows[-n:])


class BarsFromFrameTest(unittest.TestCase):
    def test_nanosecond_datetime_to_millisecond(self):
        frame = _Frame([
            _Row(1_700_000_000_000_000_000, 100.0, 110.0, 90.0, 105.0, 1234.0),
        ])
        bars = bars_from_frame(frame)
        self.assertEqual(bars[0]["datetime"], 1_700_000_000_000)
        self.assertEqual(bars[0]["close"], 105.0)
        self.assertEqual(bars[0]["volume"], 1234.0)

    def test_nan_and_invalid_become_none(self):
        frame = _Frame([
            # datetime 为 NaN 的整行丢弃（未就绪的空行）
            _Row(float("nan"), float("nan"), float("nan"), float("nan"), float("nan"), float("nan")),
            _Row(1_700_000_000_000_000_000, None, "x", 90.0, float("inf"), 0.0),
        ])
        bars = bars_from_frame(frame)
        self.assertEqual(len(bars), 1)
        self.assertIsNone(bars[0]["open"])
        self.assertIsNone(bars[0]["high"])
        self.assertIsNone(bars[0]["close"])

    def test_default_duration_is_15m(self):
        self.assertEqual(DEFAULT_DURATION, "15m")
        self.assertIn("1d", {"1d", "1h", "30m", "15m", "5m"} | {"1d"})
        # 全部档位可映射为正整数秒
        from src.infrastructure.trading.tqsdk_klines import DURATIONS
        for seconds in DURATIONS.values():
            self.assertGreater(seconds, 0)


class TradingTimeDictTest(unittest.TestCase):
    def test_dict_and_entity_like_quote(self):
        quote = {"trading_time": {"day": [["09:00:00", "10:15:00"]], "night": [["21:00:00", "23:00:00"]]}}
        self.assertEqual(trading_time_dict(quote), {
            "day": [["09:00:00", "10:15:00"]],
            "night": [["21:00:00", "23:00:00"]],
        })

    def test_missing_or_empty_returns_empty_dict(self):
        self.assertEqual(trading_time_dict(None), {})
        self.assertEqual(trading_time_dict({}), {})
        self.assertEqual(trading_time_dict({"trading_time": {}}), {})
        self.assertEqual(trading_time_dict({"trading_time": {"day": [], "night": []}}), {})

    def test_dirty_periods_are_filtered(self):
        quote = {"trading_time": {"day": [["09:00:00", "10:15:00"], ["bad"], None], "night": "x"}}
        self.assertEqual(trading_time_dict(quote), {"day": [["09:00:00", "10:15:00"]]})


class ToKlineSymbolTest(unittest.TestCase):
    def test_bare_variety_becomes_main_continuous(self):
        from src.infrastructure.trading.tqsdk_klines import to_kline_symbol
        # 郑商/中金大写、上期/大商小写；裸码大小写不敏感
        self.assertEqual(to_kline_symbol("SA"), "KQ.m@CZCE.SA")
        self.assertEqual(to_kline_symbol(" sa "), "KQ.m@CZCE.SA")
        self.assertEqual(to_kline_symbol("IH"), "KQ.m@CFFEX.IH")
        self.assertEqual(to_kline_symbol("rb"), "KQ.m@SHFE.rb")
        self.assertEqual(to_kline_symbol("RB"), "KQ.m@SHFE.rb")

    def test_full_symbols_pass_through(self):
        from src.infrastructure.trading.tqsdk_klines import to_kline_symbol
        self.assertEqual(to_kline_symbol("KQ.m@CFFEX.IH"), "KQ.m@CFFEX.IH")
        self.assertEqual(to_kline_symbol("SHFE.rb2501"), "SHFE.rb2501")
        # 查不到的品种码原样返回，由天勤报错
        self.assertEqual(to_kline_symbol("XX"), "XX")
        self.assertEqual(to_kline_symbol(""), "")


class KlineWatcherTest(unittest.TestCase):
    def test_placeholder_snapshot_before_any_data(self):
        watcher = KlineWatcher(("user", "pass"))
        try:
            snap = watcher.get_snapshot(0.01)
            self.assertEqual(snap["bars"], [])
            self.assertTrue(snap["error"])
        finally:
            watcher.stop()

    def test_set_request_idempotent_then_rebuild_on_change(self):
        watcher = KlineWatcher(("user", "pass"))
        try:
            watcher.set_request("KQ.m@CFFEX.IH", "15m")
            generation = watcher._generation
            # 同请求重复调用不触发会话重建
            watcher.set_request("KQ.m@CFFEX.IH", "15m")
            self.assertEqual(watcher._generation, generation)
            # 品种或周期变化都要重建
            watcher.set_request("KQ.m@CFFEX.IH", "1d")
            self.assertEqual(watcher._generation, generation + 1)
            watcher.set_request("KQ.m@SHFE.rb", "1d")
            self.assertEqual(watcher._generation, generation + 2)
        finally:
            watcher.stop()

    def test_incremental_publish_merges_by_datetime(self):
        watcher = KlineWatcher(("user", "pass"))
        try:
            updates = []
            watcher._on_update = updates.append
            watcher.set_request("KQ.m@CFFEX.IH", "15m")

            base = [
                {"datetime": 1, "open": 1.0, "high": 1.0, "low": 1.0, "close": 1.0, "volume": 1.0},
                {"datetime": 2, "open": 2.0, "high": 2.0, "low": 2.0, "close": 2.0, "volume": 2.0},
            ]
            watcher._publish("KQ.m@CFFEX.IH", "15m", base, full=True)

            # 尾部两根：当前根更新（datetime=2）+ 新根出现（datetime=3）
            watcher._publish("KQ.m@CFFEX.IH", "15m", [
                {"datetime": 2, "open": 2.0, "high": 3.0, "low": 2.0, "close": 3.0, "volume": 9.0},
                {"datetime": 3, "open": 3.0, "high": 3.0, "low": 3.0, "close": 3.0, "volume": 1.0},
            ])

            snap = watcher.get_snapshot(0.01)
            self.assertEqual([b["datetime"] for b in snap["bars"]], [1, 2, 3])
            self.assertEqual(snap["bars"][1]["close"], 3.0)  # 同 datetime 覆盖
            self.assertEqual(snap["error"], "")
            # 增量事件只带尾部两根，full 标志为 False
            self.assertEqual(len(updates[-1]["bars"]), 2)
            self.assertFalse(updates[-1]["full"])
        finally:
            watcher.stop()

    def test_trading_time_published_in_snapshot_and_events(self):
        watcher = KlineWatcher(("user", "pass"))
        try:
            updates = []
            watcher._on_update = updates.append
            watcher.set_request("KQ.m@CZCE.SA", "15m")
            tt = {"day": [["09:00:00", "10:15:00"]], "night": [["21:00:00", "23:00:00"]]}
            watcher._publish("KQ.m@CZCE.SA", "15m", [
                {"datetime": 1, "open": 1.0, "high": 1.0, "low": 1.0, "close": 1.0, "volume": 1.0},
            ], full=True, trading_time=tt)
            self.assertEqual(watcher.get_snapshot(0.01)["trading_time"], tt)
            self.assertEqual(updates[-1]["trading_time"], tt)

            watcher._publish("KQ.m@CZCE.SA", "15m", [
                {"datetime": 1, "open": 1.0, "high": 2.0, "low": 1.0, "close": 2.0, "volume": 3.0},
            ], trading_time={"day": [["09:00:00", "10:15:00"]]})
            self.assertEqual(watcher.get_snapshot(0.01)["trading_time"],
                             {"day": [["09:00:00", "10:15:00"]]})
            self.assertEqual(updates[-1]["trading_time"], {"day": [["09:00:00", "10:15:00"]]})
        finally:
            watcher.stop()

    def test_incremental_ignores_other_symbol(self):
        watcher = KlineWatcher(("user", "pass"))
        try:
            watcher.set_request("KQ.m@CFFEX.IH", "15m")
            watcher._publish("KQ.m@CFFEX.IH", "15m", [
                {"datetime": 1, "open": 1.0, "high": 1.0, "low": 1.0, "close": 1.0, "volume": 1.0},
            ], full=True)
            # 切换请求后，旧品种的迟到增量不并入新快照
            watcher.set_request("KQ.m@SHFE.rb", "15m")
            watcher._publish("KQ.m@CFFEX.IH", "15m", [
                {"datetime": 2, "open": 2.0, "high": 2.0, "low": 2.0, "close": 2.0, "volume": 2.0},
            ])
            snap = watcher.get_snapshot(0.01)
            # 品种切换后旧快照立即作废，迟到增量也未混入
            self.assertEqual(snap["bars"], [])
        finally:
            watcher.stop()

    def test_stale_full_publish_after_switch_is_dropped(self):
        """切换请求瞬间旧会话的首截面 full 发布不得覆盖新请求的空快照。"""
        watcher = KlineWatcher(("user", "pass"))
        try:
            watcher.set_request("KQ.m@CFFEX.IH", "15m")
            watcher._publish("KQ.m@CFFEX.IH", "15m", [
                {"datetime": 1, "open": 1.0, "high": 1.0, "low": 1.0, "close": 1.0, "volume": 1.0},
            ], full=True)
            watcher.set_request("KQ.m@SHFE.rb", "15m")
            # 旧会话线程尚未察觉切换，把旧品种首截面（full）发布出来
            watcher._publish("KQ.m@CFFEX.IH", "15m", [
                {"datetime": 1, "open": 1.0, "high": 1.0, "low": 1.0, "close": 1.0, "volume": 1.0},
                {"datetime": 2, "open": 2.0, "high": 2.0, "low": 2.0, "close": 2.0, "volume": 2.0},
            ], full=True)
            snap = watcher.get_snapshot(0.01)
            self.assertEqual(snap["bars"], [])
            self.assertEqual(snap["symbol"], "KQ.m@SHFE.rb")
        finally:
            watcher.stop()

    def test_same_symbol_duration_switch_drops_stale_bars(self):
        """同品种切周期：旧周期的迟到发布不得混入新周期快照。"""
        watcher = KlineWatcher(("user", "pass"))
        try:
            watcher.set_request("KQ.m@CFFEX.IH", "15m")
            watcher.set_request("KQ.m@CFFEX.IH", "1d")
            # 旧 15m 会话的发布（symbol 相同、duration 旧）必须被丢弃
            watcher._publish("KQ.m@CFFEX.IH", "15m", [
                {"datetime": 1, "open": 1.0, "high": 1.0, "low": 1.0, "close": 1.0, "volume": 1.0},
            ], full=True)
            snap = watcher.get_snapshot(0.01)
            self.assertEqual(snap["bars"], [])
            self.assertEqual(snap["duration"], "1d")
        finally:
            watcher.stop()


def _make_service() -> BackendService:
    return BackendService(Path(tempfile.mkdtemp()))


def _save_sim(service: BackendService, tq_account="user", tq_password="pass"):
    service.bootstrap.save_account(
        Account(id="sim-1", kind="sim", label="模拟", tq_account=tq_account, tq_password=tq_password)
    )


class KlinesSubscribeTest(unittest.TestCase):
    def test_requires_configured_account(self):
        service = _make_service()
        with self.assertRaises(ValueError):
            asyncio.run(service.klines_subscribe({"symbol": "KQ.m@CFFEX.IH"}))

    def test_symbol_required(self):
        service = _make_service()
        _save_sim(service)
        with self.assertRaises(ValueError):
            asyncio.run(service.klines_subscribe({"symbol": ""}))

    def test_unknown_duration_falls_back_to_default(self):
        service = _make_service()
        _save_sim(service)
        with patch("src.backend.service.KlineWatcher") as watcher_cls:
            instance = watcher_cls.return_value
            instance.fingerprint = ("user", "pass")
            instance.get_snapshot.return_value = {"bars": []}
            asyncio.run(
                service.klines_subscribe({"symbol": "KQ.m@CFFEX.IH", "duration": " nonsense "})
            )
        instance.set_request.assert_called_once_with("KQ.m@CFFEX.IH", DEFAULT_DURATION)

    def test_bare_variety_normalized_to_main_continuous(self):
        """服务器品种列表下发的裸码订阅时须规范化为主连符号。"""
        service = _make_service()
        _save_sim(service)
        with patch("src.backend.service.KlineWatcher") as watcher_cls:
            instance = watcher_cls.return_value
            instance.fingerprint = ("user", "pass")
            instance.get_snapshot.return_value = {"bars": []}
            asyncio.run(service.klines_subscribe({"symbol": "SA"}))
        instance.set_request.assert_called_once_with("KQ.m@CZCE.SA", DEFAULT_DURATION)

    def test_reuses_watcher_for_same_credentials(self):
        service = _make_service()
        _save_sim(service)
        with patch("src.backend.service.KlineWatcher") as watcher_cls:
            instance = watcher_cls.return_value
            instance.fingerprint = ("user", "pass")
            instance.get_snapshot.return_value = {"bars": []}

            asyncio.run(service.klines_subscribe({"symbol": "KQ.m@CFFEX.IH"}))
            asyncio.run(service.klines_subscribe({"symbol": "KQ.m@CFFEX.IH", "duration": "1d"}))

            # 同凭据复用同一会话，不重复启动
            self.assertEqual(watcher_cls.call_count, 1)
            instance.set_request.assert_called_with("KQ.m@CFFEX.IH", "1d")

    def test_live_account_credentials_usable_when_no_sim(self):
        service = _make_service()
        service.bootstrap.save_account(
            Account(
                id="live-1", kind="live", label="实盘", tq_account="live-u", tq_password="live-p",
                broker="0000", trade_account="ta", trade_password="tp",
            )
        )
        with patch("src.backend.service.KlineWatcher") as watcher_cls:
            instance = watcher_cls.return_value
            instance.fingerprint = ("live-u", "live-p")
            instance.get_snapshot.return_value = {"bars": []}
            asyncio.run(service.klines_subscribe({"symbol": "KQ.m@CFFEX.IH"}))
        watcher_cls.assert_called_once()
        self.assertEqual(watcher_cls.call_args[0][0], ("live-u", "live-p"))

    def test_credentials_change_rebuilds_watcher(self):
        service = _make_service()
        _save_sim(service, "old-u", "old-p")
        with patch("src.backend.service.KlineWatcher") as watcher_cls:
            old_instance = watcher_cls.return_value
            old_instance.fingerprint = ("old-u", "old-p")
            old_instance.get_snapshot.return_value = {"bars": []}
            asyncio.run(service.klines_subscribe({"symbol": "KQ.m@CFFEX.IH"}))

        # 改密后旧会话作废
        service.bootstrap.delete_account("sim-1")
        _save_sim(service, "new-u", "new-p")
        service._stop_kline_watcher_if_credentials_changed()
        old_instance.stop.assert_called_once()

        with patch("src.backend.service.KlineWatcher") as watcher_cls2:
            new_instance = watcher_cls2.return_value
            new_instance.fingerprint = ("new-u", "new-p")
            new_instance.get_snapshot.return_value = {"bars": []}
            asyncio.run(service.klines_subscribe({"symbol": "KQ.m@CFFEX.IH"}))
            self.assertEqual(watcher_cls2.call_count, 1)


if __name__ == "__main__":
    unittest.main()
