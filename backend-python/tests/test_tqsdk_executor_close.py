"""TqSdkTradingExecutor.close 的幂等与释放语义。

不连接天勤：直接构造无会话实例，只验证 close 自身的状态机。
"""

import threading
import time
import unittest
from unittest import mock

from src.domain.entities import Account
from src.infrastructure.trading.tqsdk_executor import TqSdkTradingExecutor


class ExecutorCloseTest(unittest.TestCase):
    def _executor(self) -> TqSdkTradingExecutor:
        return TqSdkTradingExecutor(accounts=[], auths={})

    def test_close_is_idempotent(self):
        executor = self._executor()
        executor.close()
        executor.close()
        self.assertTrue(executor._closed)

    def test_close_dispatches_before_marking_closed(self):
        """close 必须先投递关闭调用再置 _closed，否则 _submit 会拒绝自己。"""
        executor = self._executor()
        seen = []

        class FakeSession:
            account_id = "acc"
            api = object()
            loop = None
            thread = None

        executor._sessions = {"acc": FakeSession()}
        executor._submit = lambda account_id, fn, timeout=None: seen.append(account_id)
        executor.close()
        self.assertEqual(seen, ["acc"])

    def test_close_continues_after_one_failure(self):
        executor = self._executor()

        class FakeSession:
            def __init__(self, account_id):
                self.account_id = account_id
                self.api = object()
                self.loop = None
                self.thread = None

        executor._sessions = {"a": FakeSession("a"), "b": FakeSession("b")}
        attempts = []

        def submit(account_id, fn, timeout=None):
            attempts.append(account_id)
            if account_id == "a":
                raise RuntimeError("boom")

        executor._submit = submit
        executor.close()
        self.assertEqual(attempts, ["a", "b"])
        self.assertTrue(executor._closed)

    def test_submit_rejected_after_close(self):
        executor = self._executor()
        executor.close()
        with self.assertRaises(RuntimeError):
            executor._submit("acc", lambda: None)


class ExecutorThreadCleanupTest(unittest.TestCase):
    """停启账户会话后，专属守护线程与事件循环必须被释放。

    历史 bug：close_session/close 只投递 api.close() 并 pop 字典，
    从不 loop.stop()/thread.join()/loop.close()，每次停启残留一个线程。
    """

    def _account(self) -> Account:
        return Account(id="sim1", kind="sim", label="sim", tq_account="u", tq_password="p")

    def _start_fake_session(self, executor):
        api = mock.MagicMock()
        with (
            mock.patch("tqsdk.TqApi", return_value=api),
            mock.patch("tqsdk.TqKq", return_value=mock.MagicMock()),
            mock.patch("tqsdk.TqAuth", return_value=mock.MagicMock()),
        ):
            session = executor._start_session(self._account(), ("u", "p"))
        return session, api

    def test_close_session_joins_thread_and_closes_loop(self):
        executor = TqSdkTradingExecutor(accounts=[], auths={})
        session, api = self._start_fake_session(executor)
        executor._sessions = {"sim1": session}

        executor.close_session("sim1")

        self.assertFalse(session.thread.is_alive())
        self.assertTrue(session.loop.is_closed())
        api.close.assert_called_once()

    def test_close_joins_all_threads(self):
        executor = TqSdkTradingExecutor(accounts=[], auths={})
        session, api = self._start_fake_session(executor)
        executor._sessions = {"sim1": session}

        executor.close()

        self.assertFalse(session.thread.is_alive())
        self.assertTrue(session.loop.is_closed())
        api.close.assert_called_once()

    def test_failed_session_init_does_not_leave_thread(self):
        executor = TqSdkTradingExecutor(accounts=[], auths={})
        before = {t.ident for t in threading.enumerate()}
        with (
            mock.patch("tqsdk.TqApi", side_effect=RuntimeError("auth failed")),
            mock.patch("tqsdk.TqKq", return_value=mock.MagicMock()),
            mock.patch("tqsdk.TqAuth", return_value=mock.MagicMock()),
        ):
            with self.assertRaises(RuntimeError):
                executor._start_session(self._account(), ("u", "p"))
        # 给线程退出留出时间
        deadline = time.time() + 2
        while time.time() < deadline:
            leaked = [
                t for t in threading.enumerate()
                if t.name == "tq-sim1" and t.ident not in before
            ]
            if not leaked:
                break
            time.sleep(0.01)
        self.assertFalse(
            [t for t in threading.enumerate() if t.name == "tq-sim1" and t.ident not in before]
        )


if __name__ == "__main__":
    unittest.main()
