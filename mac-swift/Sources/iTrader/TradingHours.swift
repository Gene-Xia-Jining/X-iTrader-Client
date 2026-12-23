import Foundation
import SwiftUI

/// 品种交易时段表（来源：tqsdk quote 的 trading_time）。day = 白盘、night = 夜盘，
/// 每项为 [起, 止]（"HH:MM:SS" / "HH:MM"）。tqsdk 夜盘跨零点有把次日时间加 24 小时
/// 的写法（如 "25:00:00"），也兼容 end 早于 start 的 "21:00:00"–"02:30:00" 写法；
/// 两者都归一到 00:00–24:00 轴上，跨零点的拆成两段。
struct TradingTimeTable: Equatable {
    var day: [[String]]
    var night: [[String]]

    static let empty = TradingTimeTable(day: [], night: [])

    var isEmpty: Bool { day.isEmpty && night.isEmpty }

    /// 从后端下发的 trading_time dict（{"day": [[...]], "night": [[...]]}）解析；
    /// 非法项丢弃，全部非法时视为空表。
    static func from(_ dict: [String: Any]?) -> TradingTimeTable {
        guard let dict else { return .empty }
        return TradingTimeTable(day: parseSide(dict["day"]),
                                night: parseSide(dict["night"]))
    }

    private static func parseSide(_ raw: Any?) -> [[String]] {
        guard let raw = raw as? [[Any]] else { return [] }
        return raw.compactMap { pair in
            guard pair.count >= 2,
                  let start = pair[0] as? String,
                  let end = pair[1] as? String else { return nil }
            return [start, end]
        }
    }

    /// 交易时段映射到 00:00–24:00 分钟轴（0...1440，左闭右开）上的区间：
    /// 直接时段为单段；跨零点时段拆成 [start, 1440] 与 [0, end-1440] 两段。
    /// 解析失败的段跳过，不拖垮整体。
    func minuteRanges() -> [(start: Double, end: Double)] {
        var out: [(start: Double, end: Double)] = []
        for side in [day, night] {
            for pair in side {
                guard pair.count >= 2,
                      let start = Self.minutes(pair[0]),
                      var end = Self.minutes(pair[1]) else { continue }
                if end <= start {
                    end += 1440  // 跨零点（如 21:00–次日 02:30，或 25:00:00 写法）
                }
                if end <= 1440 {
                    out.append((start, end))
                } else {
                    out.append((start, 1440))
                    out.append((0, end - 1440))
                }
            }
        }
        return out
    }

    /// "HH:MM:SS" / "HH:MM" → 自 00:00 起的分钟数；小时可 ≥ 24（tqsdk 跨零点写法）。
    /// 非法返回 nil。
    static func minutes(_ text: String) -> Double? {
        let parts = text.split(separator: ":")
        guard parts.count >= 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]),
              hour >= 0, (0..<60).contains(minute) else { return nil }
        return Double(hour * 60 + minute)
    }

    /// 红绿交界处（每段交易时段的起止点，去重升序）与对应的时分文案（如 "09:00"）。
    /// 轴两端固定标出起止时间（00:00 / 24:00），0 分钟显示 "00:00"、1440 分钟显示 "24:00"。
    func boundaryLabels() -> [(minutes: Double, text: String)] {
        var seen = Set<Int>()
        var out: [(minutes: Double, text: String)] = []
        for seg in minuteRanges() {
            for m in [seg.start, seg.end] {
                let key = Int(m.rounded())
                if seen.insert(key).inserted {
                    out.append((m, Self.formatMinutes(m)))
                }
            }
        }
        // 轴两端起止时间
        for m in [0.0, 1440.0] {
            let key = Int(m)
            if seen.insert(key).inserted {
                out.append((m, Self.formatMinutes(m)))
            }
        }
        return out.sorted { $0.minutes < $1.minutes }
    }

    static func formatMinutes(_ minutes: Double) -> String {
        let total = Int(minutes.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// 一个交界时分标签的放置结果：x 为相对条左缘的偏移，lane 为所在行（0 上 / 1 下）。
struct BoundaryLabelPlacement: Equatable {
    let minutes: Double
    let text: String
    let x: CGFloat
    let lane: Int
}

/// 底部状态栏中间的「当前品种交易时间条」：横轴为 00:00–23:59 的一天，
/// 整条半透明红底（不可交易），可交易时段叠半透明绿底，红绿交界处标出时分，
/// 当前时间（北京时间）的指针每秒滑动。吃满状态栏高度（高度由父级决定）。
/// 时段表为空时只显示红底（保持布局稳定，也表达当前不可交易）。
struct TradingHoursBar: View {
    let table: TradingTimeTable

    @Environment(\.colorScheme) private var scheme

    private let pointerWidth: CGFloat = 2
    /// 交界时分标签宽（9pt 等宽「09:00」约 27pt，留 3pt 余量且不折行）
    private let labelWidth: CGFloat = 32

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            GeometryReader { geo in
                let width = geo.size.width
                let height = geo.size.height
                let labels = Self.placeLabels(
                    boundaries: table.boundaryLabels(), width: width, labelWidth: labelWidth
                )

                ZStack(alignment: .topLeading) {
                    // 底层：高度透明的红底 + 可交易时段的半透明绿底，吃满整条状态栏高度
                    Rectangle().fill(AppTheme.statusRed.opacity(0.10))
                    ForEach(Array(table.minuteRanges().enumerated()), id: \.offset) { _, seg in
                        let x = CGFloat(seg.start / 1440.0) * width
                        let segWidth = max(0, CGFloat((seg.end - seg.start) / 1440.0) * width)
                        Rectangle()
                            .fill(AppTheme.statusGreen.opacity(0.10))
                            .frame(width: segWidth, height: height)
                            .offset(x: x)
                    }

                    // 红绿交界处的时分：单行垂直居中，相邻过近时向左右避让
                    ForEach(Array(labels.enumerated()), id: \.offset) { _, item in
                        Text(item.text)
                            .font(.system(size: 9).monospacedDigit())
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundColor(AppTheme.ink(scheme))
                            .frame(width: labelWidth)
                            .offset(
                                x: item.x,
                                y: max(0, (height - 12) / 2)
                            )
                    }

                    // 指针：满高、半透明（同底色档），深浅色都可见
                    Rectangle()
                        .fill(AppTheme.ink(scheme).opacity(0.35))
                        .frame(width: pointerWidth, height: height)
                        .offset(x: max(0, min(width - pointerWidth, CGFloat(currentMinutes(context.date) / 1440.0) * width - pointerWidth / 2)))
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// 交界标签的单行避让放置：先按各自交界点居中定位，再从左到右推移保证相邻标签
    /// 不重叠（后一个被挤到前一个右侧 gap 处）；若推到右边界外，再从右到左回推。
    /// 标签在条内左右各留 4pt 边距，轴端的 00:00 / 24:00 不会贴着条边缘。
    /// 极窄宽度（条宽小于全部标签总宽）时不再丢弃中间标签，而是允许它们紧贴重叠。
    static func placeLabels(
        boundaries: [(minutes: Double, text: String)],
        width: CGFloat,
        labelWidth: CGFloat,
        gap: CGFloat = 2,
        edgeInset: CGFloat = 4
    ) -> [BoundaryLabelPlacement] {
        guard width > 0, !boundaries.isEmpty else { return [] }
        let minLeft = min(edgeInset, max(0, width - labelWidth))
        let maxLeft = max(minLeft, width - labelWidth - edgeInset)
        let count = boundaries.count
        var lefts = [CGFloat](repeating: 0, count: count)
        for (i, boundary) in boundaries.enumerated() {
            let center = CGFloat(boundary.minutes / 1440.0) * width
            lefts[i] = min(max(minLeft, center - labelWidth / 2), maxLeft)
        }
        // 正向推移：后一个至少在前一个右侧 gap 处
        if count > 1 {
            for i in 1..<count {
                lefts[i] = max(lefts[i], lefts[i - 1] + labelWidth + gap)
            }
            // 右端越界：从右到左回推
            if lefts[count - 1] > maxLeft {
                lefts[count - 1] = maxLeft
                for i in stride(from: count - 2, through: 0, by: -1) {
                    lefts[i] = min(lefts[i], lefts[i + 1] - labelWidth - gap)
                }
            }
        }
        return boundaries.enumerated().map { i, boundary in
            BoundaryLabelPlacement(
                minutes: boundary.minutes, text: boundary.text,
                x: max(minLeft, lefts[i]), lane: 0
            )
        }
    }

    /// 当前北京时间自 00:00 起的分钟数（含秒，指针每秒连续滑动，不随本机时区）。
    private func currentMinutes(_ date: Date) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .gmt
        let comps = cal.dateComponents([.hour, .minute, .second], from: date)
        return Double((comps.hour ?? 0) * 3600 + (comps.minute ?? 0) * 60 + (comps.second ?? 0)) / 60.0
    }
}
