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
    @Published var error: String = "" {
        didSet { if error == Self.connectingText { markWaitingIfNeeded() } }
    }
    @Published var loading = false {
        didSet { if loading { markWaitingIfNeeded() } }
    }
    /// 等待行情的起点：切品种/周期、首次订阅时记下，首帧 bars 到齐后置 nil。
    /// 图表中央的加载动画按它读秒；不在模型里每秒改值，避免带动页面重算。
    @Published var waitStartedAt: Date?

    /// 后端未就绪时 error 字段给的就是这句等待文案（不是错误）
    static let connectingText = "正在连接天勤获取行情…"

    /// 是否处于等待行情状态：bars 为空且正在加载或后端回报连接中
    var isWaitingForQuotes: Bool {
        bars.isEmpty && (loading || error == Self.connectingText)
    }

    /// 进入等待：已有起点则保留（不重置读秒），没有才记下当前时刻
    func markWaitingIfNeeded() {
        if bars.isEmpty && waitStartedAt == nil {
            waitStartedAt = Date()
        }
    }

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
        waitStartedAt = Date()
    }

    /// 迟到事件过滤：K 线可能订阅实际合约（跟随持仓，如 CZCE.SA701）或主连
    /// （KQ.m@CZCE.SA，用户选择）。实际合约必须精确匹配——同品种的主连与各合约
    /// 品种码相同，只按品种码比较会把旧订阅的迟到推送混进新合约；主连/裸码仍按
    /// 品种码对齐（后端会把裸码规范化为主连符号），但排除实际合约的迟到推送。
    private func accepts(_ incomingSymbol: String, _ incomingDuration: String) -> Bool {
        guard incomingDuration == expectedDuration else { return false }
        if Self.isConcreteContract(expectedSymbol) {
            return incomingSymbol == expectedSymbol
        }
        if Self.isConcreteContract(incomingSymbol) {
            return false
        }
        return ChartTool.variety(incomingSymbol) == ChartTool.variety(expectedSymbol)
    }

    /// 实际合约（带交易所前缀、非主连/指数）：CZCE.SA701 是，KQ.m@CZCE.SA / SA 不是
    static func isConcreteContract(_ symbol: String) -> Bool {
        symbol.contains(".") && !symbol.hasPrefix("KQ.")
    }

    /// 该 (symbol, duration) 是否属于当前订阅（迟到事件/响应过滤口径）。
    func acceptsRequest(symbol: String, duration: String) -> Bool {
        accepts(symbol, duration)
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
        if !bars.isEmpty {
            waitStartedAt = nil
        }
    }
}
