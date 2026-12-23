"""accounts.test_tq_auth 应验证完整交易会话，而非仅验快期权限账户。"""

import asyncio
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from src.backend.service import BackendService
from src.domain.entities import Account, TradingConfiguration


def _make_service() -> BackendService:
    service = BackendService(Path(tempfile.mkdtemp()))
    service.bootstrap.save_config(
        TradingConfiguration(
            server_url="http://192.0.2.1:3080",
            auto_trade=False,
            database_path="data/client.db",
        )
    )
    return service


class TestTqAuthProbe(unittest.TestCase):
    def test_uses_full_account_session(self):
        service = _make_service()
        service.bootstrap.save_account(
            Account(
                id="legacy",
                kind="sim",
                label="模拟账户",
                tq_account="18680785430",
                tq_password="secret",
                symbols=["SA"],
                strategy="supertrend",
            )
        )
        seen = []

        def fake_session(account, auth):
            seen.append((account.id, account.kind, account.tq_password, auth))

        with patch("src.backend.service.test_account_session", new=fake_session):
            result = asyncio.run(
                service.test_tq_auth(
                    {"account": "18680785430", "password": "", "account_id": "legacy"}
                )
            )

        self.assertEqual(result, {"message": "连接成功，账户密码验证通过"})
        self.assertEqual(seen, [("legacy", "sim", "secret", ("18680785430", "secret"))])

    def test_gateway_failure_is_reported(self):
        service = _make_service()
        service.bootstrap.save_account(
            Account(
                id="legacy",
                kind="sim",
                label="模拟账户",
                tq_account="18680785430",
                tq_password="secret",
            )
        )

        def boom(account, auth):
            raise RuntimeError("天勤交易柜台暂时不可用")

        with patch("src.backend.service.test_account_session", new=boom):
            with self.assertRaisesRegex(RuntimeError, "天勤交易柜台暂时不可用"):
                asyncio.run(
                    service.test_tq_auth(
                        {"account": "18680785430", "password": "", "account_id": "legacy"}
                    )
                )


if __name__ == "__main__":
    unittest.main()
