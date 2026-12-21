"""仓位管理相关 RPC 接口测试。

- accounts.save 支持 lot_multiplier（最小 1：仓位管理不可关闭，0 / 负数 / 空值都按 1）
- accounts.list 携带 lot_multiplier
- position.state.get 查当前单位数 / 累计盈亏 / 待结算 / 乘数 / 手数 / 绑定
- position.state.reset 手动复位（含清空待结算）
- 旧库迁移：存量 lot_multiplier=0 的账户升级后变 1；position_state 缺待结算列时补列并保留原值
"""
import asyncio
import sqlite3
import tempfile
import unittest
from pathlib import Path

from src.application.bootstrap import Bootstrap
from src.backend.service import BackendService, build_routes
from src.domain.entities import Account, PositionState
from src.infrastructure.config.config_service import ConfigService
from src.infrastructure.db.repositories import SQLitePositionStateRepository


class RpcPositionStateTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        workdir = Path(self._tmp.name)
        (workdir / "data").mkdir(parents=True, exist_ok=True)
        self.service = BackendService(workdir)
        self.bootstrap = self.service.bootstrap
        self.routes = build_routes(self.service)

    def tearDown(self):
        self._tmp.cleanup()

    def _call(self, method: str, params: dict):
        handler = self.routes[method]
        return asyncio.run(handler(params))

    def test_save_account_persists_lot_multiplier(self):
        res = self._call(
            "accounts.save",
            {
                "kind": "sim",
                "label": "模拟",
                "tq_account": "user",
                "tq_password": "pwd",
                "symbols": ["SA"],
                "strategy": "supertrend",
                "lot_multiplier": 3,
            },
        )
        self.assertEqual(res["account_id"], "legacy")

        accounts = self._call("accounts.list", {})["accounts"]
        sim = next(a for a in accounts if a["id"] == "legacy")
        self.assertEqual(sim["lot_multiplier"], 3)

    def test_save_account_clamps_below_one_to_one(self):
        """仓位管理不可关闭：0 / 负数 / 空值都按 1，而不是回落到「关闭」的 0。"""
        for bad in (0, -5, "", None):
            params = {
                "kind": "sim",
                "label": "模拟",
                "tq_account": "user",
                "tq_password": "pwd",
                "lot_multiplier": bad,
            }
            self._call("accounts.save", params)
            accounts = self._call("accounts.list", {})["accounts"]
            sim = next(a for a in accounts if a["id"] == "legacy")
            self.assertEqual(sim["lot_multiplier"], 1, f"入参 {bad!r} 应落成 1")

    def test_new_account_defaults_to_one(self):
        """没传乘数时用 1（旧实现默认 0 = 关闭）。"""
        self._call(
            "accounts.save",
            {"kind": "sim", "label": "模拟", "tq_account": "user", "tq_password": "pwd"},
        )
        accounts = self._call("accounts.list", {})["accounts"]
        sim = next(a for a in accounts if a["id"] == "legacy")
        self.assertEqual(sim["lot_multiplier"], 1)

    def test_position_state_payload_fields(self):
        repo = asyncio.run(self.bootstrap.init_position_state_repo())
        asyncio.run(
            repo.save(
                PositionState(
                    "legacy", "SA", units=4, total_profit=-500.0, pending_profits=[60.0],
                )
            )
        )
        state = self._call("position.state.get", {"account_id": "legacy", "symbol": "SA"})
        self.assertEqual(state["units"], 4)
        self.assertAlmostEqual(state["total_profit"], -500.0)
        self.assertEqual(state["pending_profits"], [60.0])
        self.assertEqual(state["multiplier"], 1)
        self.assertEqual(state["lots"], 4)
        self.assertEqual(state["sizing_name"], "")
        self.assertEqual(state["fault_tolerance_name"], "")
        self.assertEqual(state["rollover_mode_name"], "")

    def test_position_state_get_and_reset(self):
        # 初始未读写：返回默认 1 单位、0 累计盈亏
        state = self._call("position.state.get", {"account_id": "legacy", "symbol": "SA"})
        self.assertEqual(state["units"], 1)
        self.assertEqual(state["total_profit"], 0.0)
        self.assertEqual(state["pending_profits"], [])

        # 写入一些模拟历史（含待结算）
        repo = asyncio.run(self.bootstrap.init_position_state_repo())
        asyncio.run(
            repo.save(
                PositionState("legacy", "SA", units=4, total_profit=-500.0,
                              pending_profits=[30.0, -10.0])
            )
        )
        state2 = self._call("position.state.get", {"account_id": "legacy", "symbol": "SA"})
        self.assertEqual(state2["units"], 4)
        self.assertAlmostEqual(state2["total_profit"], -500.0)
        self.assertEqual(state2["pending_profits"], [30.0, -10.0])

        # 手动复位：单位数回 1、累计与待结算清空
        reset_res = self._call(
            "position.state.reset", {"account_id": "legacy", "symbol": "SA"}
        )
        self.assertEqual(reset_res["units"], 1)
        self.assertEqual(reset_res["total_profit"], 0.0)
        self.assertEqual(reset_res["pending_profits"], [])

        state3 = self._call("position.state.get", {"account_id": "legacy", "symbol": "SA"})
        self.assertEqual(state3["units"], 1)
        self.assertEqual(state3["total_profit"], 0.0)
        self.assertEqual(state3["pending_profits"], [])


class ConfigMigrationTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.db_path = f"{self._tmp.name}/client.db"

    def tearDown(self):
        self._tmp.cleanup()

    def test_legacy_zero_multiplier_upgrades_to_one(self):
        """存量乘数 0（旧含义「关闭」）的账户，升级后变成 1，开始按规则加仓。"""
        config = ConfigService(self.db_path)
        config.save_account(
            Account(
                id="legacy", kind="sim", label="模拟",
                tq_account="u", tq_password="p", lot_multiplier=1,
            )
        )
        # 把列值改回旧库的 0，模拟升级前的状态
        with sqlite3.connect(self.db_path) as db:
            db.execute("UPDATE accounts SET lot_multiplier = 0")
            db.commit()

        fresh = ConfigService(self.db_path)
        accounts = fresh.load_accounts()
        self.assertEqual(accounts[0].lot_multiplier, 1)

    def test_legacy_position_state_without_pending_column(self):
        """老库没有待结算列：init 补列，原行值保留，新读取到空的待结算列表。"""
        with sqlite3.connect(self.db_path) as db:
            db.execute("""
                CREATE TABLE position_state (
                    account_id TEXT NOT NULL,
                    symbol TEXT NOT NULL,
                    units INTEGER NOT NULL DEFAULT 1,
                    total_profit REAL NOT NULL DEFAULT 0,
                    updated_at INTEGER NOT NULL,
                    PRIMARY KEY (account_id, symbol)
                )
            """)
            db.execute(
                "INSERT INTO position_state VALUES ('acc', 'SA', 3, 420.0, 1)"
            )
            db.commit()

        repo = SQLitePositionStateRepository(self.db_path)
        asyncio.run(repo.init())
        state = asyncio.run(repo.get("acc", "SA"))
        self.assertEqual(state.units, 3)
        self.assertAlmostEqual(state.total_profit, 420.0)
        self.assertEqual(state.pending_profits, [])

    def test_pending_profits_roundtrip(self):
        repo = SQLitePositionStateRepository(self.db_path)
        asyncio.run(repo.init())
        asyncio.run(
            repo.save(PositionState("acc", "SA", units=2, total_profit=-90.0,
                                    pending_profits=[7.5, -2.5])
            )
        )
        state = asyncio.run(repo.get("acc", "SA"))
        self.assertEqual(state.pending_profits, [7.5, -2.5])

        state.pending_profits = []
        asyncio.run(repo.save(state))
        state = asyncio.run(repo.get("acc", "SA"))
        self.assertEqual(state.pending_profits, [])


if __name__ == "__main__":
    unittest.main()
