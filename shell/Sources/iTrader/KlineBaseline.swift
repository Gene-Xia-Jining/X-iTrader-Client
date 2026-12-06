import Foundation

/// K 线基准线：ATR 自适应 EMA（纯展示，只用于看盘，不参与任何交易决策）
///
/// 固定 α 的均线两头难兼顾：要平滑就得拉长周期，拉长又转不动。这里让平滑系数
/// 随「常态 ATR% 相对当前 ATR%」缩放——波动放大时收紧（不把噪声放大成大摆幅），
/// 波动收缩时放回名义值紧跟一点；系数上限锁在 α₀，保证任何行情下都不比同周期
/// EMA 更毛躁。曲线始终连续（没有 Supertrend 那种棘轮台阶），适合当图上的基准轴。
///
///   α₀ = 2 / (N + 1)
///   αₜ = α₀ × clamp(ATR%₀ / ATR%ₜ, 0.35, 1.0)
///   yₜ = yₜ₋₁ + αₜ × (closeₜ − yₜ₋₁)
///
/// 默认 N = 40：合成行情实测曲率（二阶/一阶差分比）0.19，接近 EMA60 的 0.17，
/// 但反转后约 16 根就转头，EMA60 要 42 根。
///
/// ATR 用 Wilder 平滑（与 RSI / ATR 指标同口径），常态 ATR% 再套一层更长的
/// Wilder 均值（默认 100 根），保证 α 长期在 α₀ 附近摆动而不是随行情漂走。
enum KlineBaseline {
    struct Settings: Equatable {
        /// 基准线名义周期（EMA 口径）
        var length: Int = 40
        /// ATR 周期
        var atrLength: Int = 14
        /// 常态 ATR% 的参考长度
        var referenceLength: Int = 100
        /// α 相对 α₀ 的下限 / 上限（上限 1.0 = 不比同周期 EMA 更毛躁）
        var minScale: Double = 0.35
        var maxScale: Double = 1.0

        static let standard = Settings()
    }

    /// 逐根返回基准值；预热期（ATR 与常态 ATR% 都没走满）为 nil，绘图时直接断开不连。
    static func atrAdaptive(bars: [KlineBar], settings: Settings = .standard) -> [Double?] {
        let count = bars.count
        guard count > 0 else { return [] }

        // 收盘序列：个别根缺值时沿用上一根，递推不中断
        var closes = [Double](repeating: 0, count: count)
        var previous = bars[0].close ?? bars[0].open ?? 0
        for i in 0..<count {
            if let close = bars[i].close { previous = close }
            closes[i] = previous
        }

        // 真实波幅：首根没有昨收，用当根收盘代替（等价于只用高低幅）
        var trueRange = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let bar = bars[i]
            let high = bar.high ?? closes[i]
            let low = bar.low ?? closes[i]
            let prevClose = i > 0 ? closes[i - 1] : closes[i]
            trueRange[i] = max(high - low, abs(high - prevClose), abs(low - prevClose))
        }

        // Wilder ATR
        let atrLength = max(1, settings.atrLength)
        guard count >= atrLength else { return [Double?](repeating: nil, count: count) }
        var atr = [Double](repeating: 0, count: count)
        atr[atrLength - 1] = trueRange[0..<atrLength].reduce(0, +) / Double(atrLength)
        if count > atrLength {
            for i in atrLength..<count {
                atr[i] = (atr[i - 1] * Double(atrLength - 1) + trueRange[i]) / Double(atrLength)
            }
        }

        // 归一化波动率：ATR / 收盘，换标的、换价位都不影响
        var atrPercent = [Double](repeating: 0, count: count)
        for i in (atrLength - 1)..<count {
            atrPercent[i] = closes[i] > 0 ? atr[i] / closes[i] : 0
        }

        // 常态波动率：再套一层 Wilder 均值，走满参考长度才出线
        let referenceLength = max(2, settings.referenceLength)
        let referenceStart = atrLength - 1
        let warmup = referenceStart + referenceLength - 1
        guard count > warmup else { return [Double?](repeating: nil, count: count) }

        var reference = atrPercent[referenceStart]
        var referenceValues = [Double](repeating: 0, count: count)
        referenceValues[referenceStart] = reference
        for i in (referenceStart + 1)..<count {
            reference = (reference * Double(referenceLength - 1) + atrPercent[i]) / Double(referenceLength)
            referenceValues[i] = reference
        }

        // 基准线：α 按「常态 / 当前」波动率比缩放并夹紧
        let nominalLength = max(1, settings.length)
        let baseAlpha = 2 / (Double(nominalLength) + 1)
        let minAlpha = baseAlpha * settings.minScale
        let maxAlpha = baseAlpha * settings.maxScale

        // 起笔用前 length 根收盘的简单均值，避免首值贴着某一根收盘
        var value: Double
        if warmup >= nominalLength {
            value = closes[(warmup - nominalLength + 1)...warmup].reduce(0, +) / Double(nominalLength)
        } else {
            value = closes[warmup]
        }

        var result = [Double?](repeating: nil, count: count)
        result[warmup] = value
        if count > warmup + 1 {
            for i in (warmup + 1)..<count {
                let ratio = atrPercent[i] > 0 ? referenceValues[i] / atrPercent[i] : 1
                let alpha = min(maxAlpha, max(minAlpha, baseAlpha * ratio))
                value += alpha * (closes[i] - value)
                result[i] = value
            }
        }
        return result
    }
}
