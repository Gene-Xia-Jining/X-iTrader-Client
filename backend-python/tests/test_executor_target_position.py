"""TqSdkTradingExecutor.set_target_position 的成交确认语义。

不连接天勤：用假的 TqApi / TargetPosTask 复现 tqsdk 的推进模型，验证
「只有持仓真正到位才算成功」——单次 wait_update 正常返回绝不代表下单成功。
"""

import asyncio
import unittest

from src.infrastructure.trading.tqsdk_executor import TqSdkTradingExecutor


class _FakePosition:
    def __init__(self, pos=0, pos_long=None, pos_short=None,
                 float_profit_long=0.0, float_profit_short=0.0):
        self.pos = pos
        self.pos_long = pos if pos > 0 else 0 if pos_long is None else pos_long
        self.pos_short = -pos if pos < 0 else 0 if pos_short is None else pos_short
        self.float_profit_long = float_profit_long
        self.float_profit_short = float_profit_short


class _FakeOrder:
    def __init__(self, instrument_id, is_error=False, last_msg="", direction="BUY", volume_orign=1):
        self.instrument_id = instrument_id
        self.is_error = is_error
        self.last_msg = last_msg
        self.direction = direction
        self.volume_orign = volume_orign


class _FakeQuote:
    def __init__(self, underlying_symbol, trading_time=None):
        self.underlying_symbol = underlying_symbol
        self.trading_time = trading_time or {}


class _FakeApi:
    """按「每推进一次就走一步」的脚本模拟 tqsdk：steps 里每项是本次 wait_update 后的持仓。"""

    def __init__(self, underlying_symbol="SHFE.rb2701", steps=(), error_after=None,
                 trading_time=None):
        self.underlying_symbol = underlying_symbol
        self.steps = list(steps)
        self.error_after = error_after
        self.trading_time = trading_time or {}
        self.updates = 0
        self.closed = False
        # 额外合约持仓（换月残仓等），key 为合约代码；值为 _FakePosition
        self.other_positions: dict[str, _FakePosition] = {}
        # roll 卡死模拟：置 True 后旧合约平仓不生效（验证超时失败路径）
        self.roll_stuck = False

    def get_quote(self, symbol):
        # 主连带标的合约，实盘合约不带
        underlying = self.underlying_symbol if symbol.startswith("KQ.") else ""
        return _FakeQuote(underlying, self.trading_time)

    def get_position(self, symbol=None):
        if symbol is None:
            positions = dict(self.other_positions)
            positions[self.underlying_symbol or "SHFE.rb2701"] = self._main_position()
            return positions
        if symbol == self.underlying_symbol or symbol.split(".")[-1].startswith("rb2701"):
            return self._main_position()
        if symbol in self.other_positions:
            return self.other_positions[symbol]
        return _FakePosition(0)

    def apply_target(self, symbol, volume):
        """TargetPosTask 设置目标后立刻反映到持仓（模拟已成交）。"""
        if self.roll_stuck:
            return
        if symbol in self.other_positions:
            self.other_positions[symbol] = _FakePosition(volume)

    def _main_position(self):
        done = min(self.updates, len(self.steps))
        pos = self.steps[done - 1] if done else 0
        return _FakePosition(pos)

    def get_order(self, account=None):
        orders = {oid: _FakeOrder("rb2701") for oid in getattr(self, "preexisting", [])}
        if self.error_after is not None and self.updates >= self.error_after:
            orders["new-bad-order"] = _FakeOrder("rb2701", True, "开仓资金不足")
        return orders

    def wait_update(self, deadline=None):
        self.updates += 1
        return True

    def close(self):
        self.closed = True


class _FakeAccount:
    def _check_valid(self, account):
        return account


class _FakeApiWithAccount(_FakeApi):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self._account = _FakeAccount()


class _FakeTask:
    def __init__(self, api, symbol, account=None, price="ACTIVE"):
        self.api = api
        self.symbol = symbol
        self.volumes = []
        self.cancelled = False

    def set_target_volume(self, volume):
        self.volumes.append(volume)
        # 模拟成交：TargetPosTask 在后续 wait_update 里把持仓调到目标。
        # 旧合约 roll 用真实合约名构造任务，目标落到该合约上
        self.api.apply_target(self.symbol, volume)

    def cancel(self):
        self.cancelled = True

    def is_finished(self):
        return self.cancelled


class _FakeSession:
    def __init__(self, api):
        self.account_id = "acc"
        self.account_obj = object()
        self.api = api
        self._tasks = {}


class TargetPositionTest(unittest.TestCase):
    def setUp(self):
        import tqsdk

        self._orig_task = tqsdk.TargetPosTask
        tqsdk.TargetPosTask = _FakeTask

    def tearDown(self):
        import tqsdk

        tqsdk.TargetPosTask = self._orig_task

    def _executor(self, api, fill_timeout=1.0):
        executor = TqSdkTradingExecutor(accounts=[], auths={}, fill_timeout=fill_timeout)
        executor._sessions = {"acc": _FakeSession(api)}
        # 跳过后台线程：直接在调用线程执行 _set
        executor._submit = lambda account_id, fn, timeout=None: fn()
        return executor

    def test_waits_until_position_reached(self):
        """持仓要几次推进才到位时，必须持续推进而不是推进一次就返回。"""
        api = _FakeApi(steps=[0, 0, 1])
        executor = self._executor(api)
        asyncio.run(executor.set_target_position("KQ.m@SHFE.rb", 1, "acc"))
        self.assertEqual(api.get_position("SHFE.rb2701").pos, 1)
        self.assertGreaterEqual(api.updates, 3)

    def test_orders_on_underlying_symbol_not_continuous(self):
        """主连只用于行情，下单必须落到实际合约上。"""
        api = _FakeApi(steps=[1])
        executor = self._executor(api)
        created = []
        executor._get_task = lambda session, symbol, order_symbol: created.append(order_symbol) or _FakeTask(
            session.api, order_symbol
        )
        asyncio.run(executor.set_target_position("KQ.m@SHFE.rb", 1, "acc"))
        self.assertEqual(created, ["SHFE.rb2701"])

    def test_plain_contract_is_used_as_is(self):
        api = _FakeApi(underlying_symbol="")
        self.assertEqual(executor_symbol(api, "SHFE.rb2701"), "SHFE.rb2701")

    def test_timeout_raises_and_cancels(self):
        """永远不成交（如非交易时段）必须报错，不能假装成功。"""
        api = _FakeApi(steps=[0, 0, 0, 0, 0])
        executor = self._executor(api, fill_timeout=0.01)
        with self.assertRaises(TimeoutError):
            asyncio.run(executor.set_target_position("KQ.m@SHFE.rb", 1, "acc"))

    def test_rejected_order_raises_immediately(self):
        """交易所拒单要立刻失败，且带上原因。"""
        api = _FakeApi(steps=[0, 0, 0], error_after=1)
        executor = self._executor(api, fill_timeout=5.0)
        with self.assertRaises(RuntimeError) as ctx:
            asyncio.run(executor.set_target_position("KQ.m@SHFE.rb", 1, "acc"))
        self.assertIn("开仓资金不足", str(ctx.exception))

    def test_closing_to_zero_succeeds(self):
        """平到 0 手也是合法目标，不能把 0 当成「未到位」。"""
        api = _FakeApi(steps=[0])
        executor = self._executor(api)
        asyncio.run(executor.set_target_position("SHFE.rb2701", 0, "acc"))

    def test_historical_rejected_order_does_not_fail_new_run(self):
        """同一合约上历史遗留的错单不能让之后每次调仓都误判失败。"""
        api = _FakeApi(steps=[1])
        api.preexisting = ["old-bad-order"]
        api.get_order = lambda account=None: {
            "old-bad-order": _FakeOrder("rb2701", True, "历史旧错单"),
        }
        executor = self._executor(api)
        asyncio.run(executor.set_target_position("KQ.m@SHFE.rb", 1, "acc"))
        self.assertEqual(api.get_position("SHFE.rb2701").pos, 1)

    def test_same_symbol_reuses_task(self):
        """同一实际合约连续调仓必须复用同一任务，不能每次重建（会丢未成交跟踪）。"""
        api = _FakeApi(steps=[1, 1])
        session = _FakeSession(api)
        executor = TqSdkTradingExecutor(accounts=[], auths={}, fill_timeout=1.0)
        executor._sessions = {"acc": session}
        executor._submit = lambda account_id, fn, timeout=None: fn()
        asyncio.run(executor.set_target_position("KQ.m@SHFE.rb", 1, "acc"))
        first = session._tasks["KQ.m@SHFE.rb"][0]
        api.steps = [2]
        asyncio.run(executor.set_target_position("KQ.m@SHFE.rb", 2, "acc"))
        self.assertIs(session._tasks["KQ.m@SHFE.rb"][0], first)
        self.assertEqual(first.volumes, [1, 2])

    def test_rollover_rebinds_task(self):
        """主力换月后必须用新合约重建任务，不能继续往旧合约下单。"""
        api = _FakeApi(underlying_symbol="SHFE.rb2701", steps=[1])
        session = _FakeSession(api)
        old = _FakeTask(api, "SHFE.rb2609")
        session._tasks["KQ.m@SHFE.rb"] = (old, "SHFE.rb2609")
        executor = TqSdkTradingExecutor(accounts=[], auths={}, fill_timeout=1.0)
        executor._sessions = {"acc": session}
        executor._submit = lambda account_id, fn, timeout=None: fn()

        asyncio.run(executor.set_target_position("KQ.m@SHFE.rb", 1, "acc"))
        self.assertTrue(old.cancelled)
        self.assertEqual(session._tasks["KQ.m@SHFE.rb"][1], "SHFE.rb2701")

    def test_stale_contracts_closed_before_main_target(self):
        """换月残仓：主连调仓前先把品种下非主力旧合约平到 0，再调主力。"""
        api = _FakeApi(underlying_symbol="SHFE.rb2701", steps=[1])
        # 旧主力 rb2609 还有 2 手多单，换月后残仓
        api.other_positions["SHFE.rb2609"] = _FakePosition(
            pos=2, float_profit_long=560.0
        )
        executor = self._executor(api)
        change = asyncio.run(executor.set_target_position("KQ.m@SHFE.rb", 1, "acc"))
        self.assertEqual(api.get_position("SHFE.rb2609").pos, 0)
        self.assertEqual(api.get_position("SHFE.rb2701").pos, 1)
        # 旧合约平仓盈亏与手数单独报给上层（方案 A：计入累计、不推进 U）
        self.assertEqual(change.roll_volume, 2)
        self.assertAlmostEqual(change.roll_profit, 560.0)
        # 主力自己的平仓信息仍为 None（本次只是开仓）
        self.assertIsNone(change.closed_profit)
        self.assertEqual(change.final_position, 1)

    def test_plain_contract_does_not_touch_other_contracts(self):
        """显式指定实际合约时不展开多合约，旧合约残仓不动。"""
        api = _FakeApi(underlying_symbol="SHFE.rb2701", steps=[1])
        api.other_positions["SHFE.rb2609"] = _FakePosition(pos=2)
        executor = self._executor(api)
        change = asyncio.run(executor.set_target_position("SHFE.rb2701", 1, "acc"))
        self.assertEqual(api.get_position("SHFE.rb2609").pos, 2)
        self.assertEqual(change.roll_volume, 0)

    def test_roll_timeout_fails_whole_rebalance(self):
        """旧合约平不掉（停牌/不成交）时整次调仓失败，不继续调主力。"""
        api = _FakeApi(underlying_symbol="SHFE.rb2701", steps=[])
        api.other_positions["SHFE.rb2609"] = _FakePosition(pos=2)
        api.roll_stuck = True
        executor = self._executor(api, fill_timeout=0.01)
        with self.assertRaises(TimeoutError) as ctx:
            asyncio.run(executor.set_target_position("KQ.m@SHFE.rb", 1, "acc"))
        self.assertIn("换月迁移", str(ctx.exception))

    def test_natural_close_keeps_old_contract_for_same_direction(self):
        """自然结束模式：老合约有持仓时同向调仓继续下到老合约，不迁移、不在新主力开仓。"""
        api = _FakeApi(underlying_symbol="SHFE.rb2701", steps=[0])
        api.other_positions["SHFE.rb2609"] = _FakePosition(pos=1)
        executor = self._executor(api)

        change = asyncio.run(executor.set_target_position(
            "KQ.m@SHFE.rb", 2, "acc", "natural_close",
        ))
        self.assertEqual(api.get_position("SHFE.rb2609").pos, 2)
        self.assertEqual(api.get_position("SHFE.rb2701").pos, 0)
        self.assertEqual(change.roll_volume, 0)
        self.assertEqual(change.final_position, 2)

    def test_natural_close_exit_closes_all_old_contracts(self):
        """自然结束模式离场（目标 0）：老合约全部平掉，下一单才回到新主力。

        老合约就是本单持仓，平掉即本单结束：盈亏进 closed_* 参与结算，不是换月迁移。
        """
        api = _FakeApi(underlying_symbol="SHFE.rb2701", steps=[0])
        api.other_positions["SHFE.rb2609"] = _FakePosition(pos=2, float_profit_long=560.0)
        executor = self._executor(api)

        change = asyncio.run(executor.set_target_position(
            "KQ.m@SHFE.rb", 0, "acc", "natural_close",
        ))
        self.assertEqual(api.get_position("SHFE.rb2609").pos, 0)
        self.assertEqual(change.closed_volume, 2)
        self.assertAlmostEqual(change.closed_profit, 560.0)
        self.assertEqual(change.roll_volume, 0)
        self.assertIsNone(change.roll_profit)

    def test_unknown_rollover_mode_rejected(self):
        api = _FakeApi(underlying_symbol="SHFE.rb2701", steps=[1])
        executor = self._executor(api)
        with self.assertRaises(ValueError):
            asyncio.run(executor.set_target_position(
                "KQ.m@SHFE.rb", 1, "acc", "expire_before_delivery",
            ))

    def test_current_position_sums_variety_contracts(self):
        """current_position 按品种汇总所有合约（含换月残仓），供反手判断。"""
        api = _FakeApi(underlying_symbol="SHFE.rb2701", steps=[1])
        api.wait_update()  # 主力 1 手到位
        api.other_positions["SHFE.rb2609"] = _FakePosition(pos=2)
        executor = self._executor(api)
        held = asyncio.run(executor.current_position("KQ.m@SHFE.rb", "acc"))
        self.assertEqual(held, 3)

    def test_current_position_plain_contract_only_itself(self):
        """显式实际合约只读该合约自身净仓。"""
        api = _FakeApi(underlying_symbol="SHFE.rb2701", steps=[1])
        api.wait_update()  # 主力 1 手到位
        api.other_positions["SHFE.rb2609"] = _FakePosition(pos=2)
        executor = self._executor(api)
        held = asyncio.run(executor.current_position("SHFE.rb2701", "acc"))
        self.assertEqual(held, 1)


class TradingTimeQueryTest(unittest.TestCase):
    """executor.trading_time：供上层做非交易时段门控的时段表来源。

    拿不到时段表一律返回 None（调用方放行），不能因为查询失败挡住调仓。
    """

    def _executor(self, api, sessions=None):
        executor = TqSdkTradingExecutor(accounts=[], auths={}, trading_time_wait=0.05)
        executor._sessions = sessions if sessions is not None else {"acc": _FakeSession(api)}
        executor._submit = lambda account_id, fn, timeout=None: fn()
        return executor

    def test_returns_normalized_dict(self):
        """tqsdk 的 TradingTime 是 MutableMapping，要转成普通 dict 跨线程使用。"""
        api = _FakeApi(trading_time={
            "day": [["09:00:00", "10:15:00"]],
            "night": [["21:00:00", "23:00:00"]],
        })
        result = self._executor(api).trading_time("KQ.m@SHFE.rb", "acc")
        self.assertEqual(result, {
            "day": [["09:00:00", "10:15:00"]],
            "night": [["21:00:00", "23:00:00"]],
        })
        self.assertIsInstance(result["day"][0], list)

    def test_unknown_account_returns_none(self):
        """会话不存在时不抛错，返回 None 让调用方放行。"""
        executor = self._executor(_FakeApi())
        self.assertIsNone(executor.trading_time("KQ.m@SHFE.rb", "missing"))

    def test_empty_trading_time_returns_none(self):
        """行情未就绪（时段表为空）时返回 None，而不是空 dict。"""
        executor = self._executor(_FakeApi(trading_time={}))
        self.assertIsNone(executor.trading_time("KQ.m@SHFE.rb", "acc"))

    def test_submit_failure_returns_none(self):
        """投递失败（会话已关闭等）同样降级为 None，不阻断调仓。"""
        executor = TqSdkTradingExecutor(accounts=[], auths={})
        executor._sessions = {"acc": _FakeSession(_FakeApi())}

        def boom(account_id, fn, timeout=None):
            raise RuntimeError("执行器已关闭")

        executor._submit = boom
        self.assertIsNone(executor.trading_time("KQ.m@SHFE.rb", "acc"))


class CloseSessionTest(unittest.TestCase):
    """close_session 必须真的把 TqApi 关掉，而不是只从字典里抹掉记录。"""

    def test_close_session_closes_api(self):
        api = _FakeApi()
        executor = TqSdkTradingExecutor(accounts=[], auths={})
        executor._sessions = {"acc": _FakeSession(api)}
        # 真实 _submit 按 account_id 查 _sessions 取 loop：先 pop 再投递会抛
        # 「未知账户」，close 就永远不会执行。替身保留这条约束。
        def submit(account_id, fn, timeout=None):
            assert account_id in executor._sessions, "投递时会话必须还在字典里"
            return fn()

        executor._submit = submit
        executor.close_session("acc")
        self.assertTrue(api.closed, "会话移除前必须先投递 api.close()")
        self.assertNotIn("acc", executor._sessions)

    def test_close_session_unknown_is_noop(self):
        executor = TqSdkTradingExecutor(accounts=[], auths={})
        executor._sessions = {}
        executor.close_session("missing")

    def test_close_session_tolerates_submit_failure(self):
        """关闭失败也要清掉会话记录，否则下次会误以为它还在。"""
        api = _FakeApi()
        executor = TqSdkTradingExecutor(accounts=[], auths={})
        executor._sessions = {"acc": _FakeSession(api)}

        def boom(account_id, fn, timeout=None):
            raise RuntimeError("执行器已关闭")

        executor._submit = boom
        executor.close_session("acc")
        self.assertNotIn("acc", executor._sessions)


def executor_symbol(api, symbol):
    return TqSdkTradingExecutor._tradable_symbol(api, symbol)


if __name__ == "__main__":
    unittest.main()
