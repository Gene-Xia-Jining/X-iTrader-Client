"""记录监听会话：成交未变化时不重复全量 upsert。

资金/持仓/委托变化会让快照整体变化，但成交集合没变时不需要写库。
"""

import unittest
from unittest import mock

from src.domain.entities import Account
from src.infrastructure.trading.tqsdk_records import AccountRecordsWatcher


class PersistDedupTest(unittest.TestCase):
    def _watcher(self):
        account = Account(id="sim1", kind="sim", label="sim", tq_account="u", tq_password="p")
        repo = mock.Mock()
        watcher = AccountRecordsWatcher(account, history_repo=repo)
        return watcher, repo

    def test_same_trades_not_persisted_twice(self):
        watcher, repo = self._watcher()
        trades = [{"trade_id": "t1", "price": 1.0, "volume": 1}]
        api = mock.Mock()
        acc = mock.Mock()

        def snapshot_with(trades_value):
            return {
                "account_id": "sim1",
                "kind": "sim",
                "label": "sim",
                "account": {"balance": 1.0},
                "positions": [],
                "orders": [],
                "trades": trades_value,
            }

        with mock.patch(
            "src.infrastructure.trading.tqsdk_records._build_snapshot_dict",
            side_effect=[snapshot_with(trades), snapshot_with([dict(t) for t in trades])],
        ), mock.patch.object(watcher, "_cached_history", return_value=None):
            watcher._refresh_and_notify(api, acc)
            watcher._refresh_and_notify(api, acc)

        self.assertEqual(repo.save_trades.call_count, 1)

    def test_changed_trades_are_persisted(self):
        watcher, repo = self._watcher()
        trades1 = [{"trade_id": "t1", "price": 1.0, "volume": 1}]
        trades2 = [
            {"trade_id": "t1", "price": 1.0, "volume": 1},
            {"trade_id": "t2", "price": 2.0, "volume": 2},
        ]
        api = mock.Mock()
        acc = mock.Mock()

        def snapshot(trades_value):
            return {
                "account_id": "sim1",
                "kind": "sim",
                "label": "sim",
                "account": {"balance": 1.0},
                "positions": [],
                "orders": [],
                "trades": trades_value,
            }

        with mock.patch(
            "src.infrastructure.trading.tqsdk_records._build_snapshot_dict",
            side_effect=[snapshot(trades1), snapshot(trades2)],
        ), mock.patch.object(watcher, "_cached_history", return_value=None):
            watcher._refresh_and_notify(api, acc)
            watcher._refresh_and_notify(api, acc)

        self.assertEqual(repo.save_trades.call_count, 2)


if __name__ == "__main__":
    unittest.main()
