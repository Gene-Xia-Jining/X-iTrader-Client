import SwiftUI

/// 跃迁隧道等待动画：星点从中心向四周放射飞出，中心读秒，下方一行提示文字。
/// 用于实时图行情等待与启动页各等待阶段；读秒颜色由调用方按阶段指定。
/// 与服务端壳 `TunnelLoadingView` 同口径（粒子数、速度、半透明上限一致）。
///
/// 所有动态量都是「当前时间 − 起点」的纯函数（固定种子预生成粒子），不保存逐帧状态：
/// 掉帧 / 切后台回来不会跳变，窗口被遮挡时系统也会自动暂停时间线。
struct TunnelLoadingView: View {
    let startedAt: Date
    let title: String
    /// 读秒数字颜色：不同等待阶段用不同颜色区分
    let tint: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 粒子从中心飞到边缘的半径范围；画布按最大半径留足空间
    private let innerRadius: CGFloat = 18
    private let maxRadius: CGFloat = 86
    private let canvasSize: CGFloat = 190

    /// 固定种子：粒子的初始角度、径向速度、寿命相位、大小、是否为琥珀点缀
    private struct Seed {
        let angle: Double
        let speed: Double
        let offset: Double
        let size: CGFloat
        let isAccent: Bool
    }
    private static let seeds: [Seed] = {
        var rng = SplitMix64(seed: 0x3206)
        return (0..<70).map { i in
            Seed(
                angle: rng.next() * 2 * .pi,
                speed: 0.25 + rng.next() * 0.45,
                offset: rng.next(),
                size: 0.8 + CGFloat(rng.next()) * 1.4,
                isAccent: i % 6 == 0
            )
        }
    }()

    var body: some View {
        if reduceMotion {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                content(now: context.date, animated: false)
            }
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                content(now: context.date, animated: true)
            }
        }
    }

    private func content(now: Date, animated: Bool) -> some View {
        let elapsed = max(0, now.timeIntervalSince(startedAt))
        // 减弱动态效果时粒子定格在一个铺开的时刻，不逐帧重绘
        let particleTime = animated ? elapsed : 12.4
        let visible = elapsed >= 0.35   // 连接很快时不闪一下
        return VStack(spacing: 6) {
            ZStack {
                Canvas { context, size in
                    drawParticles(context: &context, size: size, elapsed: particleTime)
                }
                .frame(width: canvasSize, height: canvasSize)
                Text("\(Int(elapsed))")
                    .font(secondsFont(at: elapsed))
                    .foregroundColor(tint)
            }
            Text(title)
                .font(AppTheme.dimFont)
                .foregroundColor(ChartPalette.dimText(scheme))
        }
        .opacity(visible ? 1 : 0)
        .animation(.easeIn(duration: 0.25), value: visible)
    }

    // MARK: - 绘制

    private func drawParticles(context: inout GraphicsContext, size: CGSize, elapsed: Double) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let ink = ChartPalette.infoText(scheme)
        let accent = ChartPalette.failedMark(scheme)

        for seed in Self.seeds {
            // 每个粒子独立循环：f 从 0 到 1 由中心飞到边缘，越远越大越亮
            let f = (elapsed * seed.speed + seed.offset).truncatingRemainder(dividingBy: 1)
            let radius = innerRadius + CGFloat(pow(f, 1.6)) * (maxRadius - innerRadius)
            let point = CGPoint(x: center.x + CGFloat(cos(seed.angle)) * radius,
                                y: center.y + CGFloat(sin(seed.angle)) * radius)
            // 半透明星点：刚出现时淡入，越往外越清晰但封顶在 0.55，不压过中央秒数
            let alpha = min(1, f * 2.5) * 0.55
            let r = seed.size * CGFloat(0.5 + f * 1.2)
            let color = seed.isAccent ? accent : ink
            context.fill(
                Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2)),
                with: .color(color.opacity(alpha))
            )
        }
    }

    // MARK: - 文案

    private func secondsFont(at elapsed: Double) -> Font {
        // 100 秒以上缩一号，仍显示完整秒数
        let size: CGFloat = Int(elapsed) >= 100 ? 13 : 16
        return .system(size: size, weight: .semibold).monospacedDigit()
    }
}

/// 启动阶段的等待动画：自带起点，视图出现即从 0 读秒。
/// 阶段切换时调用方切到不同分支，视图重建、读秒自然归零。
struct StageLoadingView: View {
    let title: String
    let tint: Color
    @State private var startedAt = Date()

    var body: some View {
        TunnelLoadingView(startedAt: startedAt, title: title, tint: tint)
    }
}

/// 固定种子随机数（SplitMix64），保证粒子参数每次启动一致。
private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return Double(z >> 11) / Double(1 << 53)
    }
}
