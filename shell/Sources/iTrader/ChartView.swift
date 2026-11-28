import SwiftUI

// MARK: - 行情区（模拟页主体）：左侧 K 线图 + 右侧逐笔交易明细
//
// 图表外观按设计稿逐像素复刻：固定深色底（不随主题切换）、红涨绿跌、
// 成交量副图、右侧价格/成交量两档标注、右上角缩放控件。
// 客户端只画 K 线原始数据与自己的成交记录，不做任何策略指标计算。

/// 行情图固定配色（深色底，独立于客户端深浅色主题）
enum ChartPalette {
    static let background = Color(red: 0.165, green: 0.180, blue: 0.222)   // 深灰蓝底
    static let infoText = Color(red: 0.847, green: 0.862, blue: 0.898)     // 信息行主文字
    static let dimText = Color(red: 0.541, green: 0.569, blue: 0.620)      // 次要文字
    static let axisText = Color(red: 0.604, green: 0.631, blue: 0.678)     // 轴标注
    static let grid = Color.white.opacity(0.07)                            // 网格线
    static let up = Color(red: 0.878, green: 0.322, blue: 0.302)           // 红涨（开多/盈利）
    static let down = Color(red: 0.306, green: 0.722, blue: 0.478)         // 绿跌（开空/亏损）
}

// MARK: - 工具函数

enum ChartTool {
    /// 品种码：KQ.m@CZCE.SA / CZCE.SA505 / SA → SA（取最后一段的字母前缀，
    /// 与后端 _extract_variety 同规则：裸码、主连、实际合约归一到同一品种码）。
    /// K 线是主连、成交是实际合约，二者按品种码对齐
    static func variety(_ symbol: String) -> String {
        let code = symbol.split(separator: ".").last.map(String.init) ?? symbol
        var letters = ""
        for ch in code {
            if ch.isLetter {
                letters.append(ch)
            } else if !letters.isEmpty {
                break
            }
        }
        return letters
    }

    /// 成交类型文案：开多 / 开空 / 平多 / 平空（多=红、空=绿的配色口径）
    static func tradeTypeText(directionText: String, offsetText: String) -> (text: String, isLong: Bool) {
        let isBuy = directionText.contains("买")
        let isOpen = offsetText.contains("开")
        let isLong = isOpen ? isBuy : !isBuy
        return ("\(isOpen ? "开" : "平")\(isLong ? "多" : "空")", isLong)
    }

    /// 成交量格式：≥1万 显示 x.x万，否则整数（对应设计稿的 20.4万 / 63758）
    static func formatVolume(_ v: Double) -> String {
        if v >= 10_000 {
            let w = v / 10_000
            return w >= 100 ? String(Int(w)) + "万" : String(format: "%.1f万", w)
        }
        return String(Int(v))
    }

    /// 价格格式：一位小数（与设计稿 1007.0 一致）
    static func formatPrice(_ v: Double) -> String {
        String(format: "%.1f", v)
    }

    /// 盈亏带符号格式：+300 / -340
    static func formatProfit(_ v: Double) -> String {
        String(format: "%+.0f", v)
    }

    /// 后端 trade_time（"yyyy-MM-dd HH:mm:ss[.SSS]"，北京时间）→ 毫秒时间戳。
    /// 天勤成交时间带毫秒段（见后端 _time_text），精确解析失败再退无毫秒格式
    private static let tradeTimeFormatters: [DateFormatter] = {
        ["yyyy-MM-dd HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss"].map { format in
            let f = DateFormatter()
            f.dateFormat = format
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
            return f
        }
    }()

    static func parseTradeTime(_ text: String) -> Int64? {
        for formatter in tradeTimeFormatters {
            if let date = formatter.date(from: text) {
                return Int64(date.timeIntervalSince1970 * 1000)
            }
        }
        return nil
    }
}

/// 画在 K 线上的成交标记（本单开仓价线 + 成交点）
struct ChartTradeMark: Identifiable {
    let id: String
    let timeMs: Int64
    let isOpen: Bool
    let isLong: Bool
    let price: Double
    let volume: Int
    let profit: Double?   // 平仓行的 FIFO 配对盈亏

    static func marks(from trades: [TradeRecord], varietyCode: String) -> [ChartTradeMark] {
        trades.compactMap { trade in
            guard ChartTool.variety(trade.symbol) == varietyCode,
                  let price = trade.price,
                  let timeMs = ChartTool.parseTradeTime(trade.tradeTime)
            else { return nil }
            let type = ChartTool.tradeTypeText(directionText: trade.directionText, offsetText: trade.offsetText)
            return ChartTradeMark(
                id: trade.id,
                timeMs: timeMs,
                isOpen: type.text.hasPrefix("开"),
                isLong: type.isLong,
                price: price,
                volume: trade.volume,
                profit: trade.realizedProfit
            )
        }
    }
}

/// 画在 K 线上的一笔交易连线（开仓价 → 平仓价，FIFO 配对）
struct ChartTradeLine {
    let isLong: Bool
    let openIdx: Int       // 开仓根的全局下标
    let openPrice: Double
    let closeIdx: Int      // 平仓根的全局下标
    let closePrice: Double

    /// 成交标记按 FIFO 配对成开→平连线（开仓入队、平仓出队首），并映射到 K 线根下标
    static func lines(
        from marks: [ChartTradeMark], bars: [KlineBar],
        barIndex: (Int64, [KlineBar]) -> Int?
    ) -> [ChartTradeLine] {
        var pools: [Bool: [ChartTradeMark]] = [true: [], false: []]
        var out: [ChartTradeLine] = []
        for mark in marks {
            if mark.isOpen {
                pools[mark.isLong]?.append(mark)
            } else if var pool = pools[mark.isLong], let open = pool.first {
                pool.removeFirst()
                pools[mark.isLong] = pool
                guard let oi = barIndex(open.timeMs, bars),
                      let ci = barIndex(mark.timeMs, bars) else { continue }
                out.append(ChartTradeLine(
                    isLong: mark.isLong,
                    openIdx: oi, openPrice: open.price,
                    closeIdx: ci, closePrice: mark.price
                ))
            }
        }
        return out
    }
}

// MARK: - K 线图

struct MarketChartView: View {
    @ObservedObject var appState: AppState

    /// 明细表单击跳转的目标时刻与跳转序号（token 让同一行重复点击也能再次居中）
    var jumpTarget: Int64? = nil
    var jumpToken: Int = 0

    // 缩放状态：蜡烛宽度（点）。适应 = 全部根铺满图宽；重置 = 回默认
    @State private var candleWidth: CGFloat = 8
    private let defaultCandleWidth: CGFloat = 8
    private let minCandleWidth: CGFloat = 3
    private let maxCandleWidth: CGFloat = 16
    // 视口偏移：右端往左移的根数（0 = 跟随最新）；跳转历史位置或拖拽平移后 > 0
    @State private var endOffset: Int = 0
    // 跳转焦点时刻（画顶部时间标签 + 定位虚线）
    @State private var focusTimeMs: Int64?
    // 拖拽平移基线：进入平移时记录的 endOffset 与指针位置
    @State private var panBase: (offset: Int, x: CGFloat)?
    @State private var hoverX: CGFloat?
    @State private var chartSize: CGSize = .zero
    @State private var showSymbolPicker = false

    // 布局常量（照设计稿比例）
    private let axisWidth: CGFloat = 58       // 右侧价格/成交量标注区
    private let timeAxisHeight: CGFloat = 22  // 底部时间轴
    private let leftInset: CGFloat = 8        // 蜡烛区左缘留白

    var body: some View {
        VStack(spacing: 0) {
            infoRow
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            chartBody
        }
        .background(ChartPalette.background)
        // 圆角对齐 Windows 端行情区 Host（CornerRadius=14）；裁剪须在弹层 overlay 之前，
        // 否则品种选择弹层的遮罩四角会被裁圆
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .onAppear {
            appState.subscribeKlines()
            if appState.simTradeHistory.isEmpty { appState.fetchSimTradeHistory() }
        }
        // 连接就绪 / 成交变动时的补拉
        .onChange(of: appState.connState) { state in
            if state == .connected && appState.klineBars.isEmpty { appState.subscribeKlines() }
        }
        .onChange(of: appState.recordsRevision) { _ in
            appState.fetchSimTradeHistory()
        }
        // 品种/周期切换即数据换血：视口回跟随最新并清掉旧焦点
        .onChange(of: appState.klineSymbol) { _ in resetView() }
        .onChange(of: appState.klineDuration) { _ in resetView() }
        // 明细表单击 → 目标 K 线移到视口中央并高亮
        .onChange(of: jumpToken) { _ in
            guard let target = jumpTarget else { return }
            jump(to: target)
        }
        .overlay {
            if showSymbolPicker {
                KlineSymbolPickerOverlay(
                    symbols: chartSymbols,
                    selected: appState.klineSymbol,
                    labelFor: { appState.displaySymbol($0) },
                    onSelect: { appState.setKlineRequest(symbol: $0) },
                    onClose: { showSymbolPicker = false }
                )
            }
        }
    }

    // ---- 顶部信息行：品种胶囊 + 周期 | 时间 O H L C 量 + 持仓 ----

    private var infoRow: some View {
        HStack(spacing: 10) {
            symbolButton
            periodMenu

            Spacer(minLength: 12)
            infoText
                .lineLimit(1)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .foregroundColor(ChartPalette.infoText)
    }

    /// 品种胶囊：点击弹行情品种选择弹层（与交易品种选择共用列表与弹窗形态）
    private var symbolButton: some View {
        Button { showSymbolPicker = true } label: {
            HStack(spacing: 6) {
                Text(shortSymbolLabel)
                    .font(.system(size: 12, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(ChartPalette.dimText)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(ChartPalette.infoText.opacity(0.08))
            .cornerRadius(6)
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help("选择行情品种")
    }

    /// 信息行左侧的品种短文案：代码 | 中文名（与设计稿「SA | 纯碱」一致）
    private var shortSymbolLabel: String {
        let symbol = appState.klineSymbol
        if let name = appState.serverSymbolNames[symbol], !name.isEmpty {
            return "\(varietyCode) | \(name)"
        }
        return varietyCode
    }

    private var varietyCode: String { ChartTool.variety(appState.klineSymbol) }

    /// 周期菜单（日线 / 60 / 30 / 15 / 5 分钟）
    private var periodMenu: some View {
        Menu {
            ForEach(KlineDuration.allCases) { d in
                Button(d.title) {
                    appState.setKlineRequest(duration: d.rawValue)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(currentDuration.title)
                    .font(.system(size: 12, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(ChartPalette.dimText)
            }
            .foregroundColor(ChartPalette.infoText)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .pointerCursor()
    }

    private var currentDuration: KlineDuration {
        KlineDuration(rawValue: appState.klineDuration) ?? .m15
    }

    /// 悬停根（或最新根）的时间与 OHLC + 持仓段
    private var infoText: Text {
        let bar = hoveredBar ?? appState.klineBars.last
        var parts: [String] = []
        if let bar {
            parts.append(timeText(bar.datetime))
            if let o = bar.open { parts.append("O \(ChartTool.formatPrice(o))") }
            if let h = bar.high { parts.append("H \(ChartTool.formatPrice(h))") }
            if let l = bar.low { parts.append("L \(ChartTool.formatPrice(l))") }
            if let c = bar.close { parts.append("C \(ChartTool.formatPrice(c))") }
            if let v = bar.volume { parts.append("量 \(ChartTool.formatVolume(v))") }
        }
        var text = Text(parts.joined(separator: "  "))
        if let pos = matchedPosition {
            text = text + Text("    持 \(pos.volume) \(pos.direction == "BUY" ? "多" : "空")")
            if let profit = pos.floatProfit {
                text = text + Text("  浮 \(ChartTool.formatProfit(profit))")
                    .foregroundColor(profit >= 0 ? ChartPalette.up : ChartPalette.down)
            }
        }
        return text
    }

    private func timeText(_ ms: Int64) -> String {
        Self.timeFormatter.dateFormat = currentDuration == .day ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return Self.timeFormatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        return f
    }()

    // ---- 图区 ----

    private var chartBody: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                canvas(size: geo.size)
                zoomControls
                    .padding(.trailing, axisWidth + 10)
                    .padding(.top, 8)
                if let overlay = overlayText {
                    Text(overlay)
                        .font(AppTheme.dimFont)
                        .foregroundColor(ChartPalette.dimText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onAppear { chartSize = geo.size }
            .onChange(of: geo.size) { chartSize = $0 }
        }
        .clipped()
    }

    /// 错误 / 空态文案：优先订阅错误（如未配置模拟账户），其次加载中
    private var overlayText: String? {
        if !appState.klineError.isEmpty { return appState.klineError }
        if appState.klineBars.isEmpty {
            return appState.klineLoading ? "正在连接天勤获取行情…" : "暂无行情数据"
        }
        return nil
    }

    // 可见窗口：从最新一根往左铺满图宽；endOffset > 0 时右端往左移（看历史）
    private var visibleCount: Int {
        let plotWidth = chartSize.width - axisWidth
        return max(1, Int((plotWidth - leftInset) / candleWidth))
    }

    /// 视口起点（全局下标）：跟随最新或按 endOffset 左移
    private func windowStart(total: Int) -> Int {
        max(0, total - visibleCount - endOffset)
    }

    private var visibleBars: [KlineBar] {
        let total = appState.klineBars.count
        guard total > 0 else { return [] }
        let start = windowStart(total: total)
        return Array(appState.klineBars[start..<min(total, start + visibleCount)])
    }

    private var hoveredBar: KlineBar? {
        guard let hoverX, !visibleBars.isEmpty else { return nil }
        let idx = Int((hoverX - leftInset) / candleWidth)
        guard idx >= 0, idx < visibleBars.count else { return nil }
        return visibleBars[idx]
    }

    private func canvas(size: CGSize) -> some View {
        Canvas { ctx, canvasSize in
            let width = canvasSize.width
            let height = canvasSize.height
            // 成交量带占绘图区（去掉时间轴）的 24%，与 server 回测图一致
            let volumeHeight = (height - timeAxisHeight) * 0.24
            let priceAreaBottom = height - volumeHeight - timeAxisHeight
            let plotWidth = width - axisWidth

            let bars = appState.klineBars
            guard !bars.isEmpty, priceAreaBottom > 40 else { return }

            let visibleCount = max(1, Int((plotWidth - leftInset) / candleWidth))
            let start = max(0, bars.count - visibleCount - endOffset)
            let end = min(bars.count, start + visibleCount)
            let visible = Array(bars[start..<end])

            // 价格范围：可见根的高低点 + 本单开仓价（虚线要落在界内）
            var priceLow = CGFloat.greatestFiniteMagnitude
            var priceHigh = -CGFloat.greatestFiniteMagnitude
            for bar in visible {
                if let h = bar.high { priceHigh = max(priceHigh, CGFloat(h)) }
                if let l = bar.low { priceLow = min(priceLow, CGFloat(l)) }
            }
            // 价格轴标注取可见 K 线本身的裸高低（不含开仓价与连线端点，与 server 回测图一致）
            let candleHigh = priceHigh
            let candleLow = priceLow
            if let openPrice = lastOpenPrice {
                priceHigh = max(priceHigh, CGFloat(openPrice))
                priceLow = min(priceLow, CGFloat(openPrice))
            }
            // 连线端点也纳入值域：一端在视口外时，线才能伸出边界不被截断
            let lines = ChartTradeLine.lines(from: tradeMarks, bars: bars, barIndex: Self.barIndex(ofTimeMs:in:))
                .filter {
                    ($0.openIdx >= start && $0.openIdx < end) || ($0.closeIdx >= start && $0.closeIdx < end)
                }
            for line in lines {
                priceHigh = max(priceHigh, CGFloat(line.openPrice), CGFloat(line.closePrice))
                priceLow = min(priceLow, CGFloat(line.openPrice), CGFloat(line.closePrice))
            }
            guard priceHigh > priceLow else { return }
            let pad = (priceHigh - priceLow) * 0.08
            priceHigh += pad
            priceLow -= pad

            let priceTop: CGFloat = 6
            let priceHeight = priceAreaBottom - priceTop - 6

            func yPrice(_ p: Double) -> CGFloat {
                priceTop + (priceHigh - CGFloat(p)) / (priceHigh - priceLow) * priceHeight
            }

            func xIndex(_ i: Int) -> CGFloat {
                leftInset + CGFloat(i) * candleWidth + candleWidth / 2
            }

            /// 全局根下标 → 画布 x（连线与跳转焦点用全局下标定位）
            func xGlobal(_ idx: Int) -> CGFloat { xIndex(idx - start) }

            var gridPath = Path()

            // 价格网格与右轴标注（上下两档，对应可见区 K 线本身的最高/最低价）
            for value in [candleHigh, candleLow] {
                let y = yPrice(Double(value))
                gridPath.move(to: CGPoint(x: 0, y: y))
                gridPath.addLine(to: CGPoint(x: plotWidth, y: y))
                ctx.draw(
                    Text(ChartTool.formatPrice(Double(value)))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(ChartPalette.axisText),
                    at: CGPoint(x: plotWidth + 4, y: y),
                    anchor: .leading
                )
            }
            ctx.stroke(gridPath, with: .color(ChartPalette.grid), lineWidth: 1)

            // 交易连线：开仓价 → 平仓价，多红空绿圆点虚线。画在蜡烛之前，让 K 线盖在上层保证可读
            for line in lines {
                var path = Path()
                path.move(to: CGPoint(x: xGlobal(line.openIdx), y: yPrice(line.openPrice)))
                path.addLine(to: CGPoint(x: xGlobal(line.closeIdx), y: yPrice(line.closePrice)))
                ctx.stroke(
                    path,
                    with: .color((line.isLong ? ChartPalette.up : ChartPalette.down).opacity(0.85)),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [0.5, 5])
                )
            }

            // 蜡烛
            let bodyWidth = max(1, candleWidth * 0.66)
            for (i, bar) in visible.enumerated() {
                guard let o = bar.open, let c = bar.close else { continue }
                let x = xIndex(i)
                let color = c >= o ? ChartPalette.up : ChartPalette.down
                if let h = bar.high, let l = bar.low {
                    var wick = Path()
                    wick.move(to: CGPoint(x: x, y: yPrice(h)))
                    wick.addLine(to: CGPoint(x: x, y: yPrice(l)))
                    ctx.stroke(wick, with: .color(color), lineWidth: 1)
                }
                let top = yPrice(max(o, c))
                let bottom = yPrice(min(o, c))
                let rect = CGRect(x: x - bodyWidth / 2, y: top, width: bodyWidth, height: max(1, bottom - top))
                ctx.fill(Path(rect), with: .color(color))
            }

            // 本单开仓价虚线：多红空绿，从开仓根延伸到图右缘，线上标价格
            if let openMark = lastOpenMark, let openPrice = lastOpenPrice {
                let y = yPrice(openPrice)
                let startX = index(ofTimeMs: openMark.timeMs, in: visible).map(xIndex) ?? 0
                var dashed = Path()
                dashed.move(to: CGPoint(x: startX, y: y))
                dashed.addLine(to: CGPoint(x: plotWidth, y: y))
                ctx.stroke(
                    dashed,
                    with: .color(openMark.isLong ? ChartPalette.up : ChartPalette.down),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
                ctx.draw(
                    Text(ChartTool.formatPrice(openPrice))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(openMark.isLong ? ChartPalette.up : ChartPalette.down),
                    at: CGPoint(x: plotWidth - 4, y: y - 8),
                    anchor: .trailing
                )
            }

            // 成交点标记：多开 ▲ 在 K 线下方，空开 ▼ 在上方；平仓为小圆圈并标盈亏
            for mark in tradeMarks {
                guard let idx = index(ofTimeMs: mark.timeMs, in: visible) else { continue }
                let x = xIndex(idx)
                let color = mark.isLong ? ChartPalette.up : ChartPalette.down
                if mark.isOpen {
                    let anchorBar = visible[idx]
                    let side = mark.isLong
                        ? (anchorBar.low ?? mark.price)   // 多开画在低点下方
                        : (anchorBar.high ?? mark.price)  // 空开画在高点上方
                    let y = yPrice(side) + (mark.isLong ? 10 : -10)
                    let r: CGFloat = 4
                    var triangle = Path()
                    if mark.isLong {
                        triangle.move(to: CGPoint(x: x, y: y + r))
                        triangle.addLine(to: CGPoint(x: x - r, y: y - r))
                        triangle.addLine(to: CGPoint(x: x + r, y: y - r))
                    } else {
                        triangle.move(to: CGPoint(x: x, y: y - r))
                        triangle.addLine(to: CGPoint(x: x - r, y: y + r))
                        triangle.addLine(to: CGPoint(x: x + r, y: y + r))
                    }
                    triangle.closeSubpath()
                    ctx.fill(triangle, with: .color(color))
                } else {
                    let y = yPrice(mark.price)
                    var circle = Path()
                    circle.addEllipse(in: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7))
                    ctx.stroke(circle, with: .color(color), lineWidth: 1.5)
                    if let profit = mark.profit {
                        ctx.draw(
                            Text(ChartTool.formatProfit(profit))
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundColor(profit >= 0 ? ChartPalette.up : ChartPalette.down),
                            at: CGPoint(x: x, y: y + 12),
                            anchor: .center
                        )
                    }
                }
            }

            // 明细表跳转焦点：顶部时间标签 + 一条虚线延伸到该根最高点上方，
            // 指示目标蜡烛但不压住 K 线本体与成交量区（与 server 回测图一致）
            if let focusTime = focusTimeMs,
               let focusIdx = Self.barIndex(ofTimeMs: focusTime, in: bars),
               focusIdx >= start, focusIdx < end {
                let fx = xGlobal(focusIdx)
                Self.labelFormatter.dateFormat = currentDuration == .day ? "MM-dd" : "HH:mm"
                let label = Self.labelFormatter.string(from: Date(timeIntervalSince1970: Double(focusTime) / 1000))
                let labelWidth = CGFloat(label.count) * 6 + 10
                let tagRect = CGRect(x: min(max(leftInset, fx - labelWidth / 2), plotWidth - labelWidth),
                                     y: 4, width: labelWidth, height: 15)
                ctx.fill(Path(roundedRect: tagRect, cornerRadius: 3),
                         with: .color(ChartPalette.infoText.opacity(0.85)))
                ctx.draw(
                    Text(label)
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundColor(ChartPalette.background),
                    at: CGPoint(x: tagRect.midX, y: tagRect.midY)
                )
                let guideTop = tagRect.maxY + 2
                let guideBottom = visible[focusIdx - start].high
                    .map { max(guideTop + 4, yPrice($0) - 6) } ?? guideTop + 20
                var guide = Path()
                guide.move(to: CGPoint(x: fx, y: guideTop))
                guide.addLine(to: CGPoint(x: fx, y: guideBottom))
                ctx.stroke(guide, with: .color(ChartPalette.infoText.opacity(0.7)),
                           style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
            }

            // ---- 成交量副图 ----
            let volTop = priceAreaBottom + 4
            let volBottom = height - timeAxisHeight - 4
            let volHeight = max(8, volBottom - volTop)
            let volMax = visible.compactMap { $0.volume }.max() ?? 0
            if volMax > 0 {
                for fraction in [1.0, 0.5] {
                    let y = volBottom - volHeight * CGFloat(fraction)
                    var fractionPath = Path()
                    fractionPath.move(to: CGPoint(x: 0, y: y))
                    fractionPath.addLine(to: CGPoint(x: plotWidth, y: y))
                    ctx.stroke(fractionPath, with: .color(ChartPalette.grid), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    ctx.draw(
                        Text(ChartTool.formatVolume(volMax * fraction))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(ChartPalette.axisText),
                        at: CGPoint(x: plotWidth + 4, y: y),
                        anchor: .leading
                    )
                }
                for (i, bar) in visible.enumerated() {
                    guard let v = bar.volume, v > 0, let o = bar.open, let c = bar.close else { continue }
                    let x = xIndex(i)
                    let h = volHeight * CGFloat(v / volMax)
                    let color = c >= o ? ChartPalette.up : ChartPalette.down
                    ctx.fill(
                        Path(CGRect(x: x - bodyWidth / 2, y: volBottom - h, width: bodyWidth, height: h)),
                        with: .color(color)
                    )
                }
            }

            // ---- 底部时间轴：日期变化处标 MM-DD，标签间距过近时跳过 ----
            var lastLabelX = -CGFloat.greatestFiniteMagnitude
            var previousDay = -1
            let calendar = Calendar(identifier: .gregorian)
            for (i, bar) in visible.enumerated() {
                let date = Date(timeIntervalSince1970: Double(bar.datetime) / 1000)
                let day = calendar.component(.day, from: date)
                guard day != previousDay else { continue }
                previousDay = day
                let x = xIndex(i)
                guard x - lastLabelX >= 80 else { continue }
                lastLabelX = x
                Self.labelFormatter.dateFormat = "MM-dd"
                ctx.draw(
                    Text(Self.labelFormatter.string(from: date))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(ChartPalette.axisText),
                    at: CGPoint(x: x, y: height - timeAxisHeight / 2),
                    anchor: .center
                )
            }
        }
        .background(ChartPalette.background)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if let base = panBase {
                        // 横向拖动平移视口：拖左看历史、拖右回最新（与 server 回测图一致）
                        endOffset = min(max(0, base.offset - Int((value.location.x - base.x) / candleWidth)),
                                        maxEndOffset)
                        hoverX = nil
                    } else if abs(value.translation.width) > 6 {
                        panBase = (endOffset, value.location.x)
                    } else {
                        hoverX = value.location.x
                    }
                }
                .onEnded { _ in hoverX = nil; panBase = nil }
        )
    }

    private static let labelFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        return f
    }()

    /// 成交时间 → 可见窗口内的根下标（时间落在 [根开盘, 下一根开盘) 即归属该根）；不在窗口内返回 nil
    private func index(ofTimeMs ms: Int64, in visible: [KlineBar]) -> Int? {
        let durationMs = Int64(currentDuration.seconds) * 1000
        // 根 datetime 是该根的起始时间；成交时间落在根区间内即对齐
        for (i, bar) in visible.enumerated() {
            let start = bar.datetime
            let end: Int64
            if i + 1 < visible.count {
                end = visible[i + 1].datetime
            } else {
                end = start + durationMs
            }
            if ms >= start && ms < end { return i }
        }
        return nil
    }

    // ---- 右上角缩放控件（+ / − 圆钮 + 适应 / 重置）----

    private var zoomControls: some View {
        HStack(spacing: 8) {
            circleButton("+") { candleWidth = min(maxCandleWidth, candleWidth + 2) }
            circleButton("−") { candleWidth = max(minCandleWidth, candleWidth - 2) }
            zoomTextButton("适应") { fitAllBars() }
            zoomTextButton("重置") {
                candleWidth = defaultCandleWidth
                endOffset = 0
            }
        }
    }

    /// 全部根铺满图宽
    private func fitAllBars() {
        let plotWidth = chartSize.width - axisWidth - leftInset
        guard !appState.klineBars.isEmpty, plotWidth > 0 else { return }
        candleWidth = min(maxCandleWidth, max(minCandleWidth, plotWidth / CGFloat(appState.klineBars.count)))
        endOffset = 0
    }

    // ---- 视口跳转 ----

    /// 视口右端能左移的最大根数
    private var maxEndOffset: Int {
        max(0, appState.klineBars.count - visibleCount)
    }

    /// 品种/周期切换后回跟随最新并清掉旧焦点
    private func resetView() {
        endOffset = 0
        focusTimeMs = nil
        panBase = nil
    }

    /// 明细表单击跳转：目标根移到视口中央并记录焦点时刻（画顶部标签 + 定位虚线）
    private func jump(to timeMs: Int64) {
        let bars = appState.klineBars
        guard let idx = Self.barIndex(ofTimeMs: timeMs, in: bars) else { return }
        let start = max(0, idx - visibleCount / 2)
        endOffset = max(0, bars.count - start - visibleCount)
        focusTimeMs = timeMs
    }

    /// timeMs 所在根的全局下标：最后一个 datetime <= timeMs 的位置，越界钳制到两端
    private static func barIndex(ofTimeMs ms: Int64, in bars: [KlineBar]) -> Int? {
        guard !bars.isEmpty else { return nil }
        if ms < bars[0].datetime { return 0 }
        if ms >= bars[bars.count - 1].datetime { return bars.count - 1 }
        var lo = 0
        var hi = bars.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if bars[mid].datetime <= ms { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    private func circleButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(ChartPalette.infoText)
                .frame(width: 24, height: 24)
                .background(Circle().stroke(ChartPalette.dimText.opacity(0.7), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private func zoomTextButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(ChartPalette.infoText)
                .padding(.horizontal, 4)
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // ---- 数据切片 ----

    /// 行情可选品种：服务器品种在前；当前订阅品种不在列表则置于首位
    private var chartSymbols: [String] {
        var list = appState.serverSymbols
        if !list.contains(appState.klineSymbol) {
            list.insert(appState.klineSymbol, at: 0)
        }
        return list
    }

    /// 当前品种相关的成交标记（模拟账户全部历史成交，按品种码过滤）
    private var tradeMarks: [ChartTradeMark] {
        ChartTradeMark.marks(from: appState.simTradeHistory, varietyCode: varietyCode)
    }

    /// 最近一笔开仓标记（本单开仓价线）
    private var lastOpenMark: ChartTradeMark? {
        tradeMarks.last { $0.isOpen }
    }

    private var lastOpenPrice: Double? { lastOpenMark?.price }

    /// 当前品种的持仓（信息行「持 N 多 / 浮 ±x」）
    private var matchedPosition: PositionRecord? {
        appState.cachedRecords["sim"]?.first?.positions.first {
            ChartTool.variety($0.symbol) == varietyCode && $0.volume > 0
        }
    }
}

extension KlineDuration {
    /// 周期秒数（与后端 DURATIONS 一致），用于成交时间与 K 线根的对齐
    var seconds: Int {
        switch self {
        case .day: return 86_400
        case .hour: return 3_600
        case .m30: return 1_800
        case .m15: return 900
        case .m5: return 300
        }
    }
}

// MARK: - 逐笔交易明细表（行情区右侧栏）

/// 表格行：类型 / 盈亏% / 逐笔余额在装配时算好
struct TradeDetailRow {
    let trade: TradeRecord
    let typeText: String
    let isLong: Bool
    let profitPercent: Double?   // 平仓行：相对开仓价的价格变动率 × 方向（%）
    let balance: Double?         // 逐笔累计权益；账户权益未知时整列留空
}

struct TradeDetailTable: View {
    let trades: [TradeRecord]
    /// 当前账户权益（余额列以此反推初始资金逐笔回放；nil 时余额列留空）
    let balance: Double?
    /// 表格限定显示的品种码（nil = 全部）
    let varietyCode: String?
    /// 行单击回调：传该行成交的毫秒时间（解析失败不回调），行情图跳转定位用
    var onRowClick: ((Int64) -> Void)? = nil

    // 单击选中的行（跳图反馈；跳转状态由图表侧持有）
    @State private var selectedId: String?

    // 列宽（总宽超出右栏时横向滚动，与设计稿一致）；时间列须完整放下毫秒级成交时间
    private let columns: [(title: String, width: CGFloat)] = [
        ("合约", 92), ("类型", 56), ("时间", 200), ("价格", 64),
        ("盈亏", 64), ("盈亏%", 64), ("手续费", 60), ("余额", 64),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("逐笔交易明细（\(rows.count) 笔）")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(ChartPalette.infoText)
                .padding(12)

            // 表头与数据行包进横向滚动（表头随横向同步移动、纵向固定），列总宽超出右栏时不裁切
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    headerRow
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(rows, id: \.trade.id) { row in
                                dataRow(row)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ChartPalette.background)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // ---- 数据装配：类型 / 盈亏% / 逐笔余额 ----

    private var rows: [TradeDetailRow] {
        let filtered = trades.filter { target in
            guard let varietyCode else { return true }
            return ChartTool.variety(target.symbol) == varietyCode
        }
        // FIFO 开仓价池：平仓行的盈亏% 用队首开仓价算（部分平仓共享同一笔开仓）
        var pools: [Bool: [Double]] = [true: [], false: []]   // isLong -> 开仓价队列
        let hasEquity = balance != nil
        // 初始资金 = 当前权益 − 每笔(已实现盈亏 − 手续费)合计，再逐笔回放
        let netSum = filtered.reduce(0.0) { sum, trade in
            sum + (trade.realizedProfit ?? 0) - (trade.commission ?? 0)
        }
        var balanceNow = (balance ?? 0) - netSum

        var result: [TradeDetailRow] = []
        for trade in filtered {
            let type = ChartTool.tradeTypeText(directionText: trade.directionText, offsetText: trade.offsetText)
            var percent: Double?
            if type.text.hasPrefix("开") {
                if let price = trade.price {
                    pools[type.isLong]?.append(price)
                }
            } else if let price = trade.price,
                      var pool = pools[type.isLong], !pool.isEmpty {
                let openPrice = pool.removeFirst()
                pools[type.isLong] = pool
                if openPrice != 0 {
                    percent = (price - openPrice) / openPrice * (type.isLong ? 1 : -1) * 100
                }
            }
            balanceNow += (trade.realizedProfit ?? 0) - (trade.commission ?? 0)
            result.append(
                TradeDetailRow(
                    trade: trade,
                    typeText: type.text,
                    isLong: type.isLong,
                    profitPercent: percent,
                    balance: hasEquity ? balanceNow : nil
                )
            )
        }
        return result
    }

    // ---- 视图 ----

    private func width(of title: String) -> CGFloat {
        columns.first { $0.title == title }?.width ?? 60
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            ForEach(columns, id: \.title) { column in
                Text(column.title)
                    .font(.system(size: 12))
                    .foregroundColor(ChartPalette.dimText)
                    .frame(width: column.width, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.04))
    }

    private func dataRow(_ row: TradeDetailRow) -> some View {
        HStack(spacing: 0) {
            textCell(row.trade.symbol, width: width(of: "合约"))
            typeCell(row.typeText, isLong: row.isLong, width: width(of: "类型"))
            textCell(row.trade.tradeTime, width: width(of: "时间"))
            textCell(priceText(row.trade.price), width: width(of: "价格"))
            profitCell(row.trade.realizedProfit, width: width(of: "盈亏"))
            percentCell(row.profitPercent, width: width(of: "盈亏%"))
            textCell(row.trade.commission.map { String(format: "%.0f", $0) } ?? "0",
                     width: width(of: "手续费"), color: ChartPalette.dimText)
            textCell(row.balance.map { String(format: "%.0f", $0) } ?? "",
                     width: width(of: "余额"))
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color.white.opacity(row.trade.id == selectedId ? 0.08 : 0.02))
        .contentShape(Rectangle())
        .onTapGesture {
            selectedId = row.trade.id
            if let timeMs = ChartTool.parseTradeTime(row.trade.tradeTime) {
                onRowClick?(timeMs)
            }
        }
    }

    private func priceText(_ price: Double?) -> String {
        price.map { String(format: "%.0f", $0) } ?? ""
    }

    private func textCell(_ text: String, width: CGFloat, color: Color = ChartPalette.infoText) -> some View {
        Text(text)
            .font(.system(size: 12).monospacedDigit())
            .foregroundColor(color)
            .lineLimit(1)
            .frame(width: width, alignment: .leading)
    }

    private func typeCell(_ text: String, isLong: Bool, width: CGFloat) -> some View {
        Text(text)
            .font(.system(size: 12).monospacedDigit())
            .foregroundColor(isLong ? ChartPalette.up : ChartPalette.down)
            .frame(width: width, alignment: .leading)
    }

    private func profitCell(_ profit: Double?, width: CGFloat) -> some View {
        let color = profit.map { $0 >= 0 ? ChartPalette.up : ChartPalette.down } ?? ChartPalette.infoText
        return Text(profit.map(ChartTool.formatProfit) ?? "")
            .font(.system(size: 12).monospacedDigit())
            .foregroundColor(color)
            .frame(width: width, alignment: .leading)
    }

    private func percentCell(_ percent: Double?, width: CGFloat) -> some View {
        let color = percent.map { $0 >= 0 ? ChartPalette.up : ChartPalette.down } ?? ChartPalette.infoText
        return Text(percent.map { String(format: "%+.2f%%", $0) } ?? "")
            .font(.system(size: 12).monospacedDigit())
            .foregroundColor(color)
            .frame(width: width, alignment: .leading)
    }
}

// MARK: - 行情品种选择弹层（参数化：选中回调由行情区接管）

struct KlineSymbolPickerOverlay: View {
    let symbols: [String]
    let selected: String
    /// 品种显示文案（代码｜中文名），由调用方接 AppState
    let labelFor: (String) -> String
    let onSelect: (String) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var filter: SymbolFilter = .all

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                Button { onClose() } label: {
                    Color.black.opacity(scheme == .dark ? 0.45 : 0.2)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                card
                    .padding(.top, max((proxy.size.height - 380) / 2, 40))
            }
        }
    }

    private var filtered: [String] {
        symbols.filter { filter.matches($0) }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ForEach(SymbolFilter.allCases) { f in
                    let isOn = filter == f
                    Button {
                        filter = f
                    } label: {
                        Text("\(f.title) \(f.count(in: symbols))")
                            .font(.system(size: 12).weight(isOn ? .semibold : .regular))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 30)
                            .foregroundColor(isOn ? .white : AppTheme.ink(scheme))
                            .background(isOn ? AppTheme.primary(scheme) : Color.clear)
                            .overlay(
                                RoundedRectangle(cornerRadius: 15)
                                    .stroke(isOn ? AppTheme.primary(scheme) : AppTheme.hairline(scheme), lineWidth: 1)
                            )
                            .cornerRadius(15)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
                Spacer(minLength: 12)
                AppButton("关闭", variant: .secondary, size: .inline) { onClose() }
            }

            HairlineDivider()

            ScrollView {
                FlowLayout(spacing: 10) {
                    ForEach(filtered, id: \.self) { symbol in
                        SymbolCapsule(
                            label: labelFor(symbol),
                            isOn: Binding(
                                get: { selected == symbol },
                                set: { _ in onSelect(symbol); onClose() }
                            )
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if filtered.isEmpty {
                    Text("该分类下暂无可选品种")
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.dim(scheme))
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(20)
        .frame(width: 640)
        .background(AppTheme.card(scheme))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 24, y: 10)
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture {}
    }
}
