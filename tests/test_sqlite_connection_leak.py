"""SQLite 仓储连接泄漏回归测试。

历史 bug：SQLiteTradeHistoryRepository / DeviceIdentityStore 用
``with sqlite3.connect(...) as conn`` —— 这个上下文管理器只提交/回滚事务，
并不关闭连接。常驻监听会话每次快照更新都会 save_trades，fd 持续增长。
"""
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from src.infrastructure.db.repositories import SQLiteTradeHistoryRepository
from src.infrastructure.security.device_identity import DeviceIdentityStore


class SqliteConnectionLeakTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="itrade-fd-"))
        self.db = str(self.tmp / "client.db")

    def _assert_all_connections_closed(self, real_connect, actions):
        """跟踪 connect 返回的、指向测试库的连接，操作后逐一确认已关闭。

        sqlite3.Connection 没有 is_closed 属性；对已关闭的连接执行 SQL 会抛
        ProgrammingError("Cannot operate on a closed database")，据此判断。
        """
        opened = []

        def tracking_connect(*args, **kwargs):
            conn = real_connect(*args, **kwargs)
            if args and str(args[0]) == self.db:
                opened.append(conn)
            return conn

        with mock.patch("sqlite3.connect", side_effect=tracking_connect):
            actions()

        self.assertGreater(len(opened), 0, "测试未触发任何数据库连接")
        still_open = []
        for conn in opened:
            try:
                conn.execute("SELECT 1")
            except sqlite3.ProgrammingError:
                pass  # 已关闭，符合预期
            else:
                still_open.append(conn)
                conn.close()
        self.assertEqual(len(still_open), 0, f"有 {len(still_open)} 个连接未关闭")

    def test_trade_history_repo_closes_connections(self):
        repo = SQLiteTradeHistoryRepository(self.db)
        trade = {
            "trade_id": "t1",
            "order_id": "o1",
            "symbol": "SHFE.rb2501",
            "direction": "BUY",
            "direction_text": "买",
            "offset": "OPEN",
            "offset_text": "开仓",
            "price": 3800.0,
            "volume": 1,
            "trade_time": "2026-12-02 10:00:00",
        }

        def actions():
            for _ in range(5):
                repo.save_trades("acct", [trade])
                repo.query_trades("acct", date_range="all")

        self._assert_all_connections_closed(sqlite3.connect, actions)

    def test_device_identity_store_closes_connections(self):
        store = DeviceIdentityStore(self.db)

        def actions():
            for _ in range(5):
                store.save("dev-1", "secret")
                store.load()
                store.clear()

        self._assert_all_connections_closed(sqlite3.connect, actions)


if __name__ == "__main__":
    unittest.main()
