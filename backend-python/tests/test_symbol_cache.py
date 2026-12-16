import asyncio
import datetime
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from src.backend.service import (
    BackendService,
    _SYMBOLS_CACHE_KEY,
    _cache_date,
    _cached_symbols,
)
from src.domain.entities import TradingConfiguration

_BEIJING = datetime.timezone(datetime.timedelta(hours=8))
_TODAY = datetime.datetime(2026, 11, 30, 12, 0, tzinfo=_BEIJING)


def _stamp(day: int) -> int:
    """构造北京时间 2026-11-<day> 12:00 对应的 Unix 秒。"""
    return int(datetime.datetime(2026, 11, day, 12, 0, tzinfo=_BEIJING).timestamp())


def _make_service() -> BackendService:
    service = BackendService(Path(tempfile.mkdtemp()))
    service.bootstrap.save_config(
        TradingConfiguration(
            server_url="https://itrader.example.test",
            auto_trade=False,
            database_path="data/client.db",
        )
    )
    # 品种请求在测试里被 mock，token_service 不会被真正使用；
    # 注入一个占位对象，避免属性懒加载去碰项目根目录的 client_id.txt。
    service.bootstrap._token_service = object()
    return service


def _fetch(service: BackendService, **params) -> dict:
    return asyncio.run(service.fetch_symbols(params))


class CacheHelpersTest(unittest.TestCase):
    def test_cache_date_uses_beijing_timezone(self):
        # UTC 16:00 = 北京时间次日 00:00，日期必须按北京时间算
        self.assertEqual(_cache_date(_stamp(30)), datetime.date(2026, 11, 30))
        self.assertEqual(_cache_date(_stamp(29)), datetime.date(2026, 11, 29))

    def test_cached_symbols_empty_is_miss(self):
        self.assertEqual(_cached_symbols(None, _TODAY.date()), ([], False))
        self.assertEqual(_cached_symbols(([], _stamp(30)), _TODAY.date()), ([], False))
        self.assertEqual(
            _cached_symbols(([{"symbol": "SA"}], _stamp(30)), _TODAY.date()),
            ([{"symbol": "SA"}], True),
        )
        self.assertEqual(
            _cached_symbols(([{"symbol": "SA"}], _stamp(29)), _TODAY.date()),
            ([{"symbol": "SA"}], False),
        )


class ConfigCacheTest(unittest.TestCase):
    def test_roundtrip_and_overwrite(self):
        cs = _make_service().bootstrap.config_service
        self.assertIsNone(cs.load_cache("missing"))
        cs.save_cache("k", [{"symbol": "SA"}], now=1000)
        self.assertEqual(cs.load_cache("k"), ([{"symbol": "SA"}], 1000))
        cs.save_cache("k", ["X"], now=2000)
        self.assertEqual(cs.load_cache("k"), (["X"], 2000))

    def test_broken_payload_is_miss(self):
        cs = _make_service().bootstrap.config_service
        with cs._conn() as db:
            db.execute(
                "INSERT INTO app_cache (key, payload, updated_at) VALUES (?, ?, ?)",
                ("broken", "{not json", _stamp(30)),
            )
            db.commit()
        self.assertIsNone(cs.load_cache("broken"))


class FetchSymbolsCacheTest(unittest.TestCase):
    def _seed(self, service: BackendService, symbols, day: int) -> None:
        service.bootstrap.config_service.save_cache(_SYMBOLS_CACHE_KEY, symbols, now=_stamp(day))

    @patch("src.backend.service.beijing_now", return_value=_TODAY)
    def test_same_day_cache_hit_skips_network(self, _now):
        service = _make_service()
        cached = [{"symbol": "SA", "name": "纯碱"}]
        self._seed(service, cached, 30)
        with patch("src.backend.service.fetch_server_symbols") as net:
            resp = _fetch(service)
        net.assert_not_called()
        self.assertEqual(resp["symbols"], cached)
        self.assertIn("本地缓存", resp["message"])

    @patch("src.backend.service.beijing_now", return_value=_TODAY)
    def test_next_day_refreshes_and_overwrites_cache(self, _now):
        service = _make_service()
        self._seed(service, [{"symbol": "OLD", "name": "旧"}], 29)
        fresh = [{"symbol": "SA", "name": "纯碱"}]
        with patch("src.backend.service.fetch_server_symbols", return_value=fresh) as net:
            resp = _fetch(service)
        net.assert_called_once()
        self.assertEqual(resp["symbols"], fresh)
        self.assertEqual(
            service.bootstrap.config_service.load_cache(_SYMBOLS_CACHE_KEY)[0], fresh
        )

    @patch("src.backend.service.beijing_now", return_value=_TODAY)
    def test_force_bypasses_fresh_cache(self, _now):
        service = _make_service()
        self._seed(service, [{"symbol": "OLD", "name": "旧"}], 30)
        fresh = [{"symbol": "SA", "name": "纯碱"}]
        with patch("src.backend.service.fetch_server_symbols", return_value=fresh) as net:
            resp = _fetch(service, force=True)
        net.assert_called_once()
        self.assertEqual(resp["symbols"], fresh)

    @patch("src.backend.service.beijing_now", return_value=_TODAY)
    def test_network_failure_keeps_stale_cache(self, _now):
        service = _make_service()
        stale = [{"symbol": "SA", "name": "纯碱"}]
        self._seed(service, stale, 20)
        with patch(
            "src.backend.service.fetch_server_symbols", side_effect=RuntimeError("timeout")
        ):
            resp = _fetch(service)
        self.assertEqual(resp["symbols"], stale)
        self.assertIn("刷新失败", resp["message"])

    @patch("src.backend.service.beijing_now", return_value=_TODAY)
    def test_network_failure_without_cache_raises(self, _now):
        service = _make_service()
        with patch(
            "src.backend.service.fetch_server_symbols", side_effect=RuntimeError("timeout")
        ):
            with self.assertRaises(RuntimeError):
                _fetch(service)

    @patch("src.backend.service.beijing_now", return_value=_TODAY)
    def test_empty_cache_treated_as_miss(self, _now):
        service = _make_service()
        self._seed(service, [], 30)
        fresh = [{"symbol": "SA", "name": "纯碱"}]
        with patch("src.backend.service.fetch_server_symbols", return_value=fresh) as net:
            resp = _fetch(service)
        net.assert_called_once()
        self.assertEqual(resp["symbols"], fresh)

    @patch("src.backend.service.beijing_now", return_value=_TODAY)
    def test_empty_server_result_not_cached(self, _now):
        service = _make_service()
        with patch("src.backend.service.fetch_server_symbols", return_value=[]):
            resp = _fetch(service)
        self.assertEqual(resp["symbols"], [])
        self.assertIsNone(
            service.bootstrap.config_service.load_cache(_SYMBOLS_CACHE_KEY)
        )


if __name__ == "__main__":
    unittest.main()
