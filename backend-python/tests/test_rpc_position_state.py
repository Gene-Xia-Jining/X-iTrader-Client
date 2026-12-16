"""仓位管理相关 RPC 接口测试。

- accounts.save 支持 lot_multiplier（正整数，0 = 关闭，非法值回落 0）
- accounts.list 携带 lot_multiplier
- position.state.get 查当前 units / total_profit
- position.state.reset 手动复位为 units=1 / total_profit=0
"""
import asyncio
import tempfile
import unittest
from pathlib import Path

from src.application.bootstrap import Bootstrap
from src.backend.service import BackendService, build_routes
from src.domain.entities import PositionState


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

    def test_save_account_clamps_negative_to_zero(self):
        self._call(
            "accounts.save",
            {
                "kind": "sim",
                "label": "模拟",
                "tq_account": "user",
                "tq_password": "pwd",
                "lot_multiplier": -5,
            },
        )
        accounts = self._call("accounts.list", {})["accounts"]
        sim = next(a for a in accounts if a["id"] == "legacy")
        self.assertEqual(sim["lot_multiplier"], 0)

    def test_position_state_get_and_reset(self):
        # 初始未读写：返回默认 1 单位、0 累计盈亏
        state = self._call("position.state.get", {"account_id": "legacy", "symbol": "SA"})
        self.assertEqual(state["units"], 1)
        self.assertEqual(state["total_profit"], 0.0)

        # 写入一些模拟历史
        repo = asyncio.run(self.bootstrap.init_position_state_repo())
        asyncio.run(
            repo.save(PositionState("legacy", "SA", units=4, total_profit=-500.0))
        )
        state2 = self._call("position.state.get", {"account_id": "legacy", "symbol": "SA"})
        self.assertEqual(state2["units"], 4)
        self.assertAlmostEqual(state2["total_profit"], -500.0)

        # 手动复位
        reset_res = self._call(
            "position.state.reset", {"account_id": "legacy", "symbol": "SA"}
        )
        self.assertEqual(reset_res["units"], 1)
        self.assertEqual(reset_res["total_profit"], 0.0)

        state3 = self._call("position.state.get", {"account_id": "legacy", "symbol": "SA"})
        self.assertEqual(state3["units"], 1)
        self.assertEqual(state3["total_profit"], 0.0)


if __name__ == "__main__":
    unittest.main()
