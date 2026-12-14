import Foundation
import SwiftUI

/// K 线高频行情数据独立存储（序列 / 错误 / 加载态）。
///
/// K 线是交易时段最高频的推送（约 1 次/秒），而 AppState 是单一 ObservableObject：
/// 只要它上面任一 @Published 变化，所有观察它的视图（顶栏、状态栏、模拟页表单）都会重新求值。
/// 把高频序列搬到这里、只让 ChartView 用 @ObservedObject 订阅，
/// K 线 tick 就只重建图表本身，不再波及整页。
///
/// 品种 / 周期是用户主动切换的低频状态，仍留在 AppState（SimulationView 过滤明细表、
/// 品种弹窗选中态要用），切换时由 AppState 同步 setRequest 到本 store 作为过滤基准。
@MainActor
final class KlineStore: ObservableObject {
    @Published var bars: [KlineBar] = []
    @Published var error: String = ""
    @Published var loading = false

    /// 当前订阅基准（非 @Published：驱动 UI 的品种/周期在 AppState 上，
    /// 这里只用于迟到事件过滤，不需要再发一次 objectWillChange）。
    private var expectedSymbol: String = KlineBarDefaults.symbol
    private var expectedDuration: String = KlineBarDefaults.duration

    /// 切换订阅目标时同步基准并清空旧数据。
    func setRequest(symbol: String, duration: String) {
        expectedSymbol = symbol
        expectedDuration = duration
        bars = []
        error = ""
    }

    /// 迟到事件过滤：后端会把裸品种码规范化为主连符号（SA → KQ.m@CZCE.SA），
    /// 故品种按归一化的品种码对齐、周期必须精确一致。
    private func accepts(_ incomingSymbol: String, _ incomingDuration: String) -> Bool {
        ChartTool.variety(incomingSymbol) == ChartTool.variety(expectedSymbol)
            && incomingDuration == expectedDuration
    }

    /// 应用 klines 数据：全量替换，或尾部增量替换（窗口上限与后端 KLINE_COUNT 一致）。
    /// 增量只带尾部几根且按时间递增，从末尾向前找第一根 datetime >= 新数据首根的索引，
    /// 直接替换尾部，不再每轮全量去重排序。
    func apply(symbol: String, duration: String, bars barsDict: [[String: Any]], full: Bool) {
        guard accepts(symbol, duration) else { return }
        let incoming = barsDict.compactMap(KlineBar.from)
        if full {
            bars = incoming
        } else if !incoming.isEmpty {
            let start = incoming[0].datetime
            var idx = bars.count
            while idx > 0 && bars[idx - 1].datetime >= start { idx -= 1 }
            bars = Array((bars.prefix(idx) + incoming).suffix(4000))
        }
        error = ""
    }
}
