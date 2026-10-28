"""仓位管理状态机：按累计已实现盈亏决定下一单的单位倍数。

规则（由用户设定，见 doc/POSITION-SIZING.md）：

    结算时 P_total >= 0            → U 复位为 1（总体盈利，回到基础仓位）
    结算时 P_total <  0 且本单赚   → U = U + 1（亏损中本单赚，加一个乘数）
    结算时 P_total <  0 且本单不赚 → U 不变（亏损中本单也亏，保持仓位）

这里只做纯计算，不碰数据库、不碰 TqSdk：状态转移是全功能的唯一判定入口，
集中在一处才能把每种组合都测到。实际手数 = U × 乘数。
"""
from dataclasses import dataclass
from typing import Optional


@dataclass(frozen=True)
class SizingDecision:
    """一次结算的结果。

    units / total_profit 是结算后应写回的状态；reason 只用于日志，便于事后
    在运行记录里还原「为什么这一次加了仓或复位了」。
    """

    units: int
    total_profit: float
    reason: str


def next_units(
    units: int,
    total_profit: float,
    closed_profit: Optional[float],
) -> SizingDecision:
    """按本次平仓盈亏推进状态。

    closed_profit 为 None 表示本次没有平掉持仓（同向调仓、加仓、失败），
    此时原样返回，不算作一单。这层判断放在这里而不是调用方，避免调用方
    漏判导致一次未平仓的调仓把 U 推进一格。
    """
    if closed_profit is None:
        return SizingDecision(units=units, total_profit=total_profit, reason="本次未平仓")

    new_total = total_profit + closed_profit

    # 先加累计再判总体：这一单自己赚回来的钱也计入，才不会把「刚好回本」
    # 继续当成亏损去加码
    if new_total >= 0:
        return SizingDecision(
            units=1,
            total_profit=new_total,
            reason=f"总体盈利 {new_total:+.2f}，复位仓位",
        )

    if closed_profit > 0:
        return SizingDecision(
            units=units + 1,
            total_profit=new_total,
            reason=f"总体亏损 {new_total:+.2f}，本单盈利 {closed_profit:+.2f}，加一个乘数",
        )

    return SizingDecision(
        units=units,
        total_profit=new_total,
        reason=f"总体亏损 {new_total:+.2f}，本单 {closed_profit:+.2f}，保持仓位",
    )


def target_volume(signal_target: int, units: int, multiplier: int) -> int:
    """把服务器的方向基准换算成实际下单手数。

    signal_target 只带方向（±1）或离场（0）。离场必须落成 0，不能乘任何
    倍数——平仓信号被放大成非零就永远平不掉。停用乘数（<=0）时保持原样，
    与开启本功能之前的行为完全一致。
    """
    if signal_target == 0:
        return 0
    if multiplier <= 0:
        return signal_target
    volume = max(1, units) * multiplier
    return volume if signal_target > 0 else -volume
