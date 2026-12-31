import Foundation

/// 历史交易三角并入 K 线图纵轴值域时，只算「视口内实际画出来的部分」。
///
/// 与服务端 0.4.125 的 `ChartTradeRange` 同口径：三角横贯视口（开仓根在视口左外）时，
/// 开仓价常远离当前 K 线区间；若把视口外的开仓价并入值域，纵轴会被撑大数倍、K 线
/// 被压扁。这里把斜边按视口根下标区间裁剪，取裁剪后的价格范围——竖边与底边从视口外
/// 的开仓价出发，超出值域的部分由绘图区 clip 掉，不参与值域。
public enum ChartTradeRange {

    /// 一条线段 (ix1, p1) → (ix2, p2) 裁到视口根下标区间 [lo, hi] 后的价格范围
    /// （low, high）；与视口无交返回 nil。竖边（ix1 == ix2）在视口内时返回两端价。
    static func segmentRange(
        ix1: Double, p1: Double, ix2: Double, p2: Double,
        lo: Double, hi: Double
    ) -> (low: Double, high: Double)? {
        if ix1 == ix2 {
            guard ix1 >= lo, ix1 <= hi else { return nil }
            return (min(p1, p2), max(p1, p2))
        }
        let left = min(ix1, ix2), right = max(ix1, ix2)
        let clipLo = max(left, lo), clipHi = min(right, hi)
        guard clipLo <= clipHi else { return nil }
        func priceAt(_ x: Double) -> Double {
            p1 + (p2 - p1) * (x - ix1) / (ix2 - ix1)
        }
        let a = priceAt(clipLo), b = priceAt(clipHi)
        return (min(a, b), max(a, b))
    }

    /// 视口左/右边界换算成根下标坐标：第 start 根蜡烛左沿在 start-0.5，
    /// 第 end-1 根蜡烛右沿在 end-0.5（与 xGlobal 的 +barWidth/2 口径一致）。
    static func clipLimits(start: Int, end: Int) -> (lo: Double, hi: Double) {
        (Double(start) - 0.5, Double(end) - 0.5)
    }

    /// 已配对三角在视口内画出来的价格范围（值域并入用）。
    /// 斜边按视口根下标区间裁剪后取价格范围；竖边不并入：它的一端就是开仓价，
    /// 并入等于把视口外的开仓价又撑回值域。
    public static func tradeRange(
        openIdx: Int, openPrice: Double, closeIdx: Int, closePrice: Double,
        start: Int, end: Int
    ) -> (low: Double, high: Double)? {
        let (lo, hi) = clipLimits(start: start, end: end)
        guard let r = segmentRange(
            ix1: Double(openIdx), p1: openPrice,
            ix2: Double(closeIdx), p2: closePrice,
            lo: lo, hi: hi
        ) else { return nil }
        return r
    }

    /// 本单持仓三角（开仓根 → 最新根）在视口内画出来的价格范围。
    ///
    /// 绘制语义：开仓根在视口左外时，三角从视口左缘以开仓价起笔（x 钳到视口左缘、
    /// 价格仍是开仓价），不是按斜边插值。所以这个三角的价格范围就是两端价
    /// （开仓价 / 最新收盘）的 min/max，不需要插值裁剪。
    public static func positionRange(
        openIdx: Int, openPrice: Double, lastIdx: Int, lastClose: Double?,
        start: Int, end: Int
    ) -> (low: Double, high: Double)? {
        guard let lastClose else { return nil }
        // 开仓根在视口右外（视口平移到开仓之前的历史）时不画三角，不并入值域
        guard openIdx < end else { return nil }
        // 视口只看得到最新根以左之外的部分（三角从视口左缘起笔到最新根）：两端价都画
        return (min(openPrice, lastClose), max(openPrice, lastClose))
    }
}
