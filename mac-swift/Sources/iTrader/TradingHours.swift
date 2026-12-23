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
}

/// 底部状态栏中间的「当前品种交易时间条」：横轴为 00:00–23:59 的一天，
/// 整条红底（不可交易），可交易时段叠绿底，当前时间（北京时间）的指针每秒滑动。
/// 时段表为空时只显示红底（保持布局稳定，也表达当前不可交易）。
struct TradingHoursBar: View {
    let table: TradingTimeTable

    @Environment(\.colorScheme) private var scheme

    private let barHeight: CGFloat = 8
    private let pointerWidth: CGFloat = 2

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            GeometryReader { geo in
                let width = geo.size.width
                let totalHeight = geo.size.height
                let trackY = (totalHeight - barHeight) / 2

                ZStack(alignment: .topLeading) {
                    // 底层：整条红底 + 可交易时段的绿底（绿段直角，由外层统一裁圆角，
                    // 避免中间时段两端也圆角而出现视觉缝隙）
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(AppTheme.statusRed)
                        ForEach(Array(table.minuteRanges().enumerated()), id: \.offset) { _, seg in
                            let x = CGFloat(seg.start / 1440.0) * width
                            let segWidth = max(0, CGFloat((seg.end - seg.start) / 1440.0) * width)
                            Rectangle()
                                .fill(AppTheme.statusGreen)
                                .frame(width: segWidth, height: barHeight)
                                .offset(x: x)
                        }
                    }
                    .frame(width: width, height: barHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .offset(y: trackY)

                    // 指针：高度略超出条（占满 totalHeight），颜色用正文色，深浅色都清晰
                    Rectangle()
                        .fill(AppTheme.ink(scheme))
                        .frame(width: pointerWidth, height: totalHeight)
                        .offset(x: max(0, min(width - pointerWidth, CGFloat(currentMinutes(context.date) / 1440.0) * width - pointerWidth / 2)))
                }
            }
        }
        .frame(height: barHeight + 4)
    }

    /// 当前北京时间自 00:00 起的分钟数（含秒，指针每秒连续滑动，不随本机时区）。
    private func currentMinutes(_ date: Date) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .gmt
        let comps = cal.dateComponents([.hour, .minute, .second], from: date)
        return Double((comps.hour ?? 0) * 3600 + (comps.minute ?? 0) * 60 + (comps.second ?? 0)) / 60.0
    }
}
