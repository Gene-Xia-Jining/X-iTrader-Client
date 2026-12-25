"""仓位管理里留在客户端的那一小部分：手数带符号、服务器结算结果回写。

加仓 / 保持 / 回到一个单位的规则在服务器（交易策略绑定的仓位管理策略），
客户端不再有 next_units 之类的本地规则——这里只测不涉及规则的两个纯函数。
"""
import unittest

from src.application.position_sizing import apply_sizing_result, signed_volume
from src.domain.entities import PositionState, SizingResult


class SignedVolumeTest(unittest.TestCase):
    def test_long_and_short_take_the_signal_direction(self):
        self.assertEqual(signed_volume(6, 1), 6)
        self.assertEqual(signed_volume(6, -1), -6)

    def test_exit_is_always_zero(self):
        """离场信号必须落成 0，不能被手数放大——平不掉比开不成危险得多。"""
        self.assertEqual(signed_volume(6, 0), 0)
        self.assertEqual(signed_volume(1, 0), 0)

    def test_lots_below_one_is_rejected(self):
        """手数小于 1 却带着方向，等于静默跳过这笔开仓；宁可抛出让信号记 failed。"""
        with self.assertRaises(ValueError):
            signed_volume(0, 1)
        with self.assertRaises(ValueError):
            signed_volume(-3, -1)


class ApplySizingResultTest(unittest.TestCase):
    def test_writes_back_units_and_total_and_clears_pending(self):
        state = PositionState("acc", "KQ.m@CZCE.SA", units=2, total_profit=-150.0)
        state.pending_profits.extend([50.0, -20.0])
        apply_sizing_result(state, SizingResult(
            units=3, total_profit=-120.0, lots=9, action="add",
            sizing_id="add_on_loss", sizing_name="亏损加仓",
            fault_tolerance_id="skip_missed", fault_tolerance_name="错过不追",
        ))
        self.assertEqual((state.units, state.total_profit), (3, -120.0))
        self.assertEqual(state.pending_profits, [])

    def test_total_profit_is_whatever_server_says(self):
        """客户端不重算累计盈亏：服务器返回多少就是多少（含「总体盈利时不重置」的口径）。"""
        state = PositionState("acc", "KQ.m@CZCE.SA", units=4, total_profit=-300.0)
        apply_sizing_result(state, SizingResult(
            units=1, total_profit=200.0, lots=2, action="reset",
            sizing_id="add_on_profit", sizing_name="盈利加仓",
            fault_tolerance_id="skip_missed", fault_tolerance_name="错过不追",
        ))
        self.assertEqual((state.units, state.total_profit), (1, 200.0))

    def test_high_water_comes_from_server_and_never_drops(self):
        """高水位只增不减：服务器返回的新高水位写回；旧服务器不返回（0）时保住本地水位。"""
        state = PositionState("acc", "KQ.m@CZCE.SA", units=2, total_profit=5660.0, high_water=5800.0)
        apply_sizing_result(state, SizingResult(
            units=2, total_profit=5660.0, high_water=5800.0, lots=4, action="add",
            sizing_id="add_on_loss", sizing_name="亏损加仓",
            fault_tolerance_id="skip_missed", fault_tolerance_name="错过不追",
        ))
        self.assertEqual(state.high_water, 5800.0)
        # 旧服务器不返回 high_water：按 0 处理，不能把已有水位抹掉
        apply_sizing_result(state, SizingResult(
            units=2, total_profit=5660.0, lots=4, action="none",
            sizing_id="add_on_loss", sizing_name="亏损加仓",
            fault_tolerance_id="skip_missed", fault_tolerance_name="错过不追",
        ))
        self.assertEqual(state.high_water, 5800.0)
        # 创新高：高水位跟上
        apply_sizing_result(state, SizingResult(
            units=1, total_profit=6440.0, high_water=6440.0, lots=2, action="reset",
            sizing_id="add_on_loss", sizing_name="亏损加仓",
            fault_tolerance_id="skip_missed", fault_tolerance_name="错过不追",
        ))
        self.assertEqual(state.high_water, 6440.0)


if __name__ == "__main__":
    unittest.main()
