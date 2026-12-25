"""仓位管理里留在客户端的那一小部分：把服务器给的手数按信号方向带上符号。

加仓 / 保持 / 回到一个单位的规则在服务器（交易策略绑定的仓位管理策略），
客户端开仓前把自己的情况传上去换回手数，见 domain.repositories.SizingResolver。
这里不含任何规则。
"""
from ..domain.entities import PositionState, SizingResult


def signed_volume(lots: int, direction: int) -> int:
    """把服务器给的手数按信号方向带上符号。

    direction 只带方向（±1）或离场（0）。离场必须落成 0，不能乘任何东西——
    平仓信号被放大成非零就永远平不掉。方向符号永远只来自服务器信号，
    客户端只决定手数。
    """
    if direction == 0:
        return 0
    if lots < 1:
        # 服务器不会返回小于 1 的手数（入参与出参都有校验），这里只是防御：
        # 带着方向开 0 手等于静默跳过这笔开仓，不如抛出来让信号记 failed
        raise ValueError(f"手数不能小于 1: {lots}")
    return lots if direction > 0 else -lots


def apply_sizing_result(state: PositionState, result: SizingResult) -> None:
    """把服务器的结算结果写回状态：单位数、累计盈亏、高水位，待结算清空（已随本次结算）。

    调用方拿到结果后、下单之前先持久化：之后开仓失败重试时用的是已推进的状态，
    不会二次结算。换月迁移的盈亏不在这里——它只计入累计并抬高水位、不参与结算，
    见引擎（trading_engine._record_roll）。
    """
    state.units = result.units
    state.total_profit = result.total_profit
    # 高水位只增不减：服务器按我们传上去的水位结算并返回不低于它的新值；
    # 旧服务器不返回该字段（0）时取 max 保住本地已有水位
    state.high_water = max(state.high_water, float(result.high_water or 0.0))
    state.pending_profits = []
