"""仓位管理状态机与手数换算的单元测试。

规则见 doc/POSITION-SIZING.md：结算时
    总盈利        → U 复位 1
    总亏损 + 本单赚 → U + 1
    总亏损 + 本单亏 → U 不变
不设上限（用户明确要求），因此这里不测上限分支。
"""
import unittest

from src.application.position_sizing import next_units, target_volume


class NextUnitsTest(unittest.TestCase):
    def test_overall_profit_resets_units(self):
        """总体盈利必须复位仓位，哪怕这一单是赚的。"""
        decision = next_units(units=4, total_profit=-100.0, closed_profit=300.0)
        self.assertEqual(decision.units, 1)
        self.assertAlmostEqual(decision.total_profit, 200.0)

    def test_zero_total_counts_as_profit(self):
        """恰好回本算盈利（>= 0），不能继续当亏损加码。"""
        decision = next_units(units=3, total_profit=-500.0, closed_profit=500.0)
        self.assertEqual(decision.units, 1)
        self.assertAlmostEqual(decision.total_profit, 0.0)

    def test_loss_then_win_increments(self):
        decision = next_units(units=1, total_profit=-200.0, closed_profit=50.0)
        self.assertEqual(decision.units, 2)
        self.assertAlmostEqual(decision.total_profit, -150.0)

    def test_loss_then_loss_keeps_units(self):
        decision = next_units(units=3, total_profit=-200.0, closed_profit=-50.0)
        self.assertEqual(decision.units, 3)
        self.assertAlmostEqual(decision.total_profit, -250.0)

    def test_flat_trade_keeps_units(self):
        """本单恰好 0 不算赚，保持仓位（规则要求「本单赚」才加）。"""
        decision = next_units(units=2, total_profit=-100.0, closed_profit=0.0)
        self.assertEqual(decision.units, 2)
        self.assertAlmostEqual(decision.total_profit, -100.0)

    def test_no_close_does_not_advance(self):
        """本次未平仓（None）不得推进状态。"""
        decision = next_units(units=2, total_profit=-100.0, closed_profit=None)
        self.assertEqual(decision.units, 2)
        self.assertAlmostEqual(decision.total_profit, -100.0)

    def test_unbounded_increment(self):
        """用户明确不设上限：连续亏损中的盈利单可以一直加。"""
        units = 1
        total = 0.0
        for _ in range(20):
            total -= 100.0          # 先亏一单
            decision = next_units(units, total, closed_profit=10.0)
            units, total = decision.units, decision.total_profit
        self.assertEqual(units, 21)

    def test_reset_after_recovery_then_can_climb_again(self):
        """复位后再次亏损仍能重新加码，状态机不是一次性的。"""
        d1 = next_units(1, 0.0, -100.0)          # 亏 → 保持 1
        self.assertEqual(d1.units, 1)
        d2 = next_units(d1.units, d1.total_profit, 500.0)   # 回本转盈 → 复位
        self.assertEqual(d2.units, 1)
        self.assertAlmostEqual(d2.total_profit, 400.0)
        # 亏掉 500 才真正回到亏损区（累计 400 → -100），不能只亏 80
        d3 = next_units(d2.units, d2.total_profit, -500.0)
        self.assertEqual(d3.units, 1)
        self.assertLess(d3.total_profit, 0)
        d4 = next_units(d3.units, d3.total_profit, 5.0)     # 亏损中赚 → 加
        self.assertEqual(d4.units, 2)


class TargetVolumeTest(unittest.TestCase):
    def test_multiplier_off_passes_through(self):
        """乘数 0 = 关闭，行为与改动前完全一致。"""
        self.assertEqual(target_volume(1, units=3, multiplier=0), 1)
        self.assertEqual(target_volume(-1, units=3, multiplier=0), -1)
        self.assertEqual(target_volume(0, units=3, multiplier=0), 0)

    def test_scales_by_units_and_multiplier(self):
        self.assertEqual(target_volume(1, units=3, multiplier=2), 6)
        self.assertEqual(target_volume(-1, units=3, multiplier=2), -6)

    def test_zero_target_never_scaled(self):
        """平仓信号必须落成 0，不能被放大成非零。"""
        self.assertEqual(target_volume(0, units=99, multiplier=5), 0)

    def test_units_floor_is_one(self):
        """units 异常为 0 时也要至少下 1 手，不能静默变成不下单。"""
        self.assertEqual(target_volume(1, units=0, multiplier=3), 3)


if __name__ == "__main__":
    unittest.main()
