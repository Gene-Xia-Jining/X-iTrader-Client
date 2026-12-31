import SwiftUI
import iTraderCore

// MARK: - 行情区（模拟页主体）：K 线图 + 成交明细弹窗
//
// 图表无底色（透出页面毛玻璃背景）、红涨绿跌、成交量副图、
// 左侧价格/成交量两档标注、右缘最新价/量、左标注区缩放；周期 / 全景 / 重置在页顶入口行。
// 客户端只画 K 线原始数据与自己的成交记录，不做任何策略指标计算。

/// 行情图配色：底色与文字随深浅主题走（主图画布透明透出页面底，明细表自带底色），
/// K 线红涨绿跌沿用国内看盘固定色，不随主题切换。
enum ChartPalette {
    /// 明细表底 / 跳转标签文字底色（深色档跟随暖棕黑阶梯，对齐 server）
    static func background(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.188, green: 0.188, blue: 0.180)
                   : AppTheme.card(s)
    }
    /// 表头、信息行主文字（深色档暖化，与暖棕黑底同色相）
    static func infoText(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.875, green: 0.863, blue: 0.831) : AppTheme.ink(s)
    }
    /// 次要文字（盈亏空值、统计栏、详情标签；深色档暖化）
    static func dimText(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.576, green: 0.565, blue: 0.549) : AppTheme.dim(s)
    }
    /// 轴标注（深浅两套都保证在各自底色上可读）。
    /// 浅色档比旧值（#615A52）再深一档：暖米色底上旧值偏灰发虚，11 号刻度读不清
    static func axisText(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.639, green: 0.627, blue: 0.608)
                   : Color(red: 0.29, green: 0.267, blue: 0.227)
    }
    /// 缩放圆钮实心底：取前景色淡底替代原空心细描边，悬停提亮一档
    static func zoomButtonFill(_ s: ColorScheme, hovering: Bool) -> Color {
        HUDTheme.foreground(s == .dark).opacity(hovering ? 0.16 : 0.08)
    }
    /// 网格线 / 时间轴刻度。
    /// 浅色档不直接用 AppTheme.border（#D8D0BE，与毛玻璃米底几乎同亮度、对比仅 1.35:1，
    /// 网格等于看不见），改用主色 0.30 透明度叠出暖灰（对照实测底色约 1.8:1）：
    /// 能分辨又不抢 K 线——网格是辅助线，不追 3:1 的图形可读下限
    static func grid(_ s: ColorScheme) -> Color {
        s == .dark ? Color.white.opacity(0.07) : AppTheme.primary(s).opacity(0.30)
    }
    /// 表头底 / 数据行底：深底叠白透明，浅底叠主色透明（换取同样的层次差）
    static func headerFill(_ s: ColorScheme) -> Color {
        s == .dark ? Color.white.opacity(0.04) : AppTheme.primary(s).opacity(0.06)
    }
    static func rowFill(_ s: ColorScheme, selected: Bool) -> Color {
        s == .dark ? Color.white.opacity(selected ? 0.08 : 0.02)
                   : AppTheme.primary(s).opacity(selected ? 0.10 : 0.02)
    }
    static func separator(_ s: ColorScheme) -> Color {
        s == .dark ? Color.white.opacity(0.06) : AppTheme.divider(s)
    }

    // 固定色：红涨绿跌（开多/盈利为红）
    static let up = Color(red: 0.878, green: 0.322, blue: 0.302)
    static let down = Color(red: 0.306, green: 0.722, blue: 0.478)
    /// 失败信号标记：警示黄（不与红涨绿跌混淆——失败既不是盈利也不是亏损，
    /// 用成交方向色画会让人以为图上多了一笔单）
    static func failedMark(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.949, green: 0.741, blue: 0.298)
                   : Color(red: 0.784, green: 0.541, blue: 0.098)
    }
}

/// 行情图区通用药丸：周期档位与明细表过滤条共用（高 32、12 号字、选中/悬停淡底、胶囊）。
/// 可选彩色图标（全景 / 重置带图标，周期档位与过滤条不带）。
struct ChartPill: View {
    let title: String
    let isSelected: Bool
    var systemImage: String? = nil
    var iconTint: Color? = nil
    /// 文字色：默认次要文字色；入口行的全景 / 重置传主色，与同行的入口胶囊（成交明细等）一致
    var titleColor: Color? = nil
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(iconTint ?? HUDTheme.mutedForeground(scheme == .dark))
                }
                Text(title)
                    .font(AppTheme.bodyFont.weight(isSelected ? .semibold : .regular))
                    .foregroundColor(titleColor ?? HUDTheme.mutedForeground(scheme == .dark))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(
                Capsule().fill(isSelected || hovering
                    ? HUDTheme.foreground(scheme == .dark).opacity(0.06)
                    : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerCursor()
    }
}

// MARK: - 工具函数

enum ChartTool {
    /// 品种码：KQ.m@CZCE.SA / CZCE.SA505 / SA → sa（取最后一段的字母前缀并统一小写，
    /// 与后端 _extract_variety 同规则：裸码、主连、实际合约归一到同一品种码）。
    /// K 线是主连、成交是实际合约，二者按品种码对齐。
    /// 必须小写：服务器下发的裸码是大写（AU），天勤主连符号是 KQ.m@SHFE.au，
    /// 不统一大小写会让两者判为不同品种，把后端返回的 K 线全部过滤掉。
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
        return letters.lowercased()
    }

    /// 成交/持仓的 symbol 是否属于当前 K 线显示目标：
    /// K 线看实际合约（contractSymbol 非空）时精确匹配该合约；看主连/裸码时按品种码匹配。
    static func matchesKlineTarget(_ symbol: String, varietyCode: String, contractSymbol: String?) -> Bool {
        if let contractSymbol, !contractSymbol.isEmpty {
            return symbol == contractSymbol
        }
        return variety(symbol) == varietyCode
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

    /// 盈亏带符号格式（两位小数，统计栏口径）：+300.00 / -340.00
    static func formatSigned(_ v: Double) -> String {
        String(format: "%+.2f", v)
    }

    /// 后端 trade_time（"yyyy-MM-dd HH:mm:ss[.SSS]"，北京时间）→ 毫秒时间戳。
    /// 手写定长解析替代 DateFormatter：DateFormatter 每次 date(from:) 都要走 ICU
    /// 国际化/时区换算，采样里是自有代码第一热点；这里按固定格式直接取子串、整数运算。
    /// 毫秒段可有可无（天勤带 .SSS）；调用方给出的时间串已经是北京时间，
    /// 减 8 小时得到 UTC 时间戳。解析失败返回 nil（调用方按「无时间」处理）。
    static func parseTradeTime(_ text: String) -> Int64? {
        // yyyy-MM-dd HH:mm:ss[.SSS] → 至少 19 字符；日期/时间之间固定一个空格
        let chars = Array(text.utf8)
        guard chars.count >= 19,
              chars[4] == UInt8(ascii: "-"), chars[7] == UInt8(ascii: "-"),
              chars[10] == UInt8(ascii: " "),
              chars[13] == UInt8(ascii: ":"), chars[16] == UInt8(ascii: ":") else { return nil }
        func number(_ from: Int, _ count: Int) -> Int? {
            var value = 0
            for i in from..<(from + count) {
                let c = chars[i]
                guard c >= 48, c <= 57 else { return nil }
                value = value * 10 + Int(c - 48)
            }
            return value
        }
        guard let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2)
        else { return nil }

        // 霍纳法算「距 1970-01-01 的天数」，避开 Foundation 日历对象；
        // 先按「当年已过天数」算，再累加年份差（含闰年）。
        let daysInMonth = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard year >= 1970,
              month >= 1, month <= 12, day >= 1,
              day <= daysInMonth[month - 1] + (month == 2 && isLeapYear(year) ? 1 : 0),
              hour <= 23, minute <= 59, second <= 59 else { return nil }
        var daysBeforeYear = 0
        for y in 1970..<year { daysBeforeYear += isLeapYear(y) ? 366 : 365 }
        for m in 0..<(month - 1) { daysBeforeYear += daysInMonth[m] }
        daysBeforeYear += day - 1

        let seconds = Int64(daysBeforeYear) * 86_400
            + Int64(hour) * 3600 + Int64(minute) * 60 + Int64(second)
            - 8 * 3600   // 北京时间 → UTC
        var millis: Int64 = 0
        if chars.count >= 23, chars[19] == UInt8(ascii: ".") {
            for i in 20..<23 {
                let c = chars[i]
                guard c >= 48, c <= 57 else { return nil }
                millis = millis * 10 + Int64(c - 48)
            }
        }
        return seconds * 1000 + millis
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }

    /// 拆成交时间为日期 / 时间两列：后端格式为 "yyyy-MM-dd HH:mm:ss[.SSS]"（空格分隔）。
    /// 无空格时整串当日期、时间留空。
    static func splitTradeTime(_ text: String) -> (date: String, time: String) {
        guard let space = text.firstIndex(of: " ") else { return (text, "") }
        return (String(text[..<space]), String(text[text.index(after: space)...]))
    }

    /// 成交时间是否落在指定日期范围，口径对齐后端 trading.records 的 date_range：
    /// today=北京时间当日、30d=最近 29 天（含今日）、1y=最近 365 天（含今日）、all=不限、
    /// custom=自定义起止日期（含起止当天，传入按北京时间格式化的 yyyy-MM-dd）。
    /// 日期串 yyyy-MM-dd 字典序即时间序，直接比较即可。
    static func isTrade(
        _ tradeTime: String,
        inRange range: String,
        customStartDay: String? = nil,
        customEndDay: String? = nil
    ) -> Bool {
        guard range != "all" else { return true }
        let day = String(tradeTime.prefix(10))
        guard day.count == 10 else { return false }
        switch range {
        case "today": return day == rangeDateString(offsetDays: 0)
        case "30d": return day >= rangeDateString(offsetDays: -29)
        case "1y": return day >= rangeDateString(offsetDays: -365)
        case "custom":
            guard let start = customStartDay, let end = customEndDay else { return true }
            let (lo, hi) = start <= end ? (start, end) : (end, start)
            return day >= lo && day <= hi
        default: return true
        }
    }

    /// 把日期按北京时间格式化为 yyyy-MM-dd（自定义区间过滤用，与成交时间的日期串同口径）
    static func beijingDay(_ date: Date) -> String {
        rangeDateFormatter.string(from: date)
    }

    private static let rangeDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        return f
    }()

    private static func rangeDateString(offsetDays: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let date = calendar.date(byAdding: .day, value: offsetDays, to: Date()) ?? Date()
        return rangeDateFormatter.string(from: date)
    }

    // ---- 成交详情弹窗格式化（与账户信息页 tradeDetailSheet 同口径）----

    /// 价格：期货小数位不定，固定三位后去掉多余尾零
    static func detailPrice(_ value: Double?) -> String {
        guard let value else { return "—" }
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    static func detailMoney(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.2f", value)
    }

    static func detailSigned(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%+.2f", value)
    }
}

/// 画在 K 线上的成交标记（本单开仓价线 + 成交点）
struct ChartTradeMark: Identifiable {
    let id: String
    let symbol: String
    let timeMs: Int64
    let isOpen: Bool
    let isLong: Bool
    let price: Double
    let volume: Int
    let profit: Double?   // 平仓行的 FIFO 配对盈亏

    /// 按成交时间升序输出：后端推送为最新在前（明细表展示序），「最后一笔开仓」取末位要求升序。
    /// filterSymbol：K 线看实际合约时传合约码（精确匹配），看主连时传 nil + varietyCode 按品种码过滤。
    static func marks(from trades: [TradeRecord], varietyCode: String, contractSymbol: String? = nil) -> [ChartTradeMark] {
        trades.compactMap { trade in
            guard ChartTool.matchesKlineTarget(trade.symbol, varietyCode: varietyCode, contractSymbol: contractSymbol),
                  let price = trade.price,
                  let timeMs = ChartTool.parseTradeTime(trade.tradeTime)
            else { return nil }
            let type = ChartTool.tradeTypeText(directionText: trade.directionText, offsetText: trade.offsetText)
            return ChartTradeMark(
                id: trade.id,
                symbol: trade.symbol,
                timeMs: timeMs,
                isOpen: type.text.hasPrefix("开"),
                isLong: type.isLong,
                price: price,
                volume: trade.volume,
                profit: trade.realizedProfit
            )
        }
        .sorted { $0.timeMs < $1.timeMs }
    }
}

/// 当前持仓对应的「本单」信息（本单三角形 / 开仓价线数据源）。
/// 取账户快照里的真实持仓，而不是「该品种最后一笔成交是开仓」的启发式——
/// 主力换月后旧合约残仓仍在、或同时持多个合约时，启发式会把别的合约平仓误判为本单已结束。
struct ChartPositionMark {
    let symbol: String
    let isLong: Bool
    let openPrice: Double
    let openTimeMs: Int64?  // 从成交标记里配到的同合约同方向开仓时间，配不到为 nil
}

/// 画在 K 线上的失败信号标记（信号没成交，与绿/红成交三角形区分开）。
///
/// 定位：收盘确认策略按信号自带的 exec_time 落到「可成交那根」，标记画在该根
/// 右缘（该根结束时信号才成立，用户确认口径）；逐 tick 策略没有 exec_time，
/// 按 received_at 近似到最近一根，isApproximate 为 true 时标记上注明「近似」。
struct ChartFailedMark: Identifiable {
    let id: String          // signal_id
    let barIdx: Int         // 全局根下标
    let price: Double?      // 标记价位（exec_price / 信号价 / 该根收盘）
    let isShort: Bool
    let isApproximate: Bool

    /// 失败信号 → 图上标记。符号按品种码对齐 K 线，与成交标记同一套匹配规则。
    static func marks(
        from signals: [FailedSignalRecord], varietyCode: String, bars: [KlineBar],
        contractSymbol: String? = nil,
        barIndex: (Int64, [KlineBar]) -> Int?
    ) -> [ChartFailedMark] {
        var out: [ChartFailedMark] = []
        for signal in signals {
            guard ChartTool.matchesKlineTarget(signal.symbol, varietyCode: varietyCode, contractSymbol: contractSymbol) else { continue }
            // 优先用信号自带定位（exec_time 是秒），退回收到时间
            let locateMs: Int64?
            if let execTime = signal.execTime {
                locateMs = Int64(execTime) * 1000
            } else if signal.receivedAt > 0 {
                locateMs = Int64(signal.receivedAt) * 1000
            } else {
                locateMs = nil
            }
            guard let ms = locateMs, let idx = barIndex(ms, bars) else { continue }
            out.append(ChartFailedMark(
                id: signal.signalID,
                barIdx: idx,
                price: signal.execPrice ?? signal.price ?? bars[idx].close,
                isShort: signal.isShort,
                isApproximate: signal.isApproximate
            ))
        }
        return out
    }
}

/// 画在 K 线上的一笔交易连线（配对开仓价 → 平仓价）。
/// 配对结果来自后端（trade_history 平仓行的 open_price/open_time，含跨日历史开仓），
/// 壳端只有当日成交、无法自行重放出一致配对，不再本地 FIFO。
struct ChartTradeLine {
    let id: String         // 成交 id，选中命中的稳定标识
    let isLong: Bool
    let openIdx: Int       // 开仓根的全局下标
    let openPrice: Double
    let closeIdx: Int      // 平仓根的全局下标
    let closePrice: Double

    /// 平仓行（带配对信息）→ 开→平连线；配对缺失或端点落在数据范围外则跳过
    static func lines(
        from trades: [TradeRecord], varietyCode: String, bars: [KlineBar],
        contractSymbol: String? = nil,
        barIndex: (Int64, [KlineBar]) -> Int?
    ) -> [ChartTradeLine] {
        var out: [ChartTradeLine] = []
        for trade in trades {
            guard ChartTool.matchesKlineTarget(trade.symbol, varietyCode: varietyCode, contractSymbol: contractSymbol),
                  let price = trade.price,
                  let openPrice = trade.openPrice,
                  let openTimeMs = ChartTool.parseTradeTime(trade.openTime),
                  let closeTimeMs = ChartTool.parseTradeTime(trade.tradeTime),
                  let oi = barIndex(openTimeMs, bars),
                  let ci = barIndex(closeTimeMs, bars)
            else { continue }
            let type = ChartTool.tradeTypeText(directionText: trade.directionText, offsetText: trade.offsetText)
            out.append(ChartTradeLine(
                id: trade.id,
                isLong: type.isLong,
                openIdx: oi, openPrice: openPrice,
                closeIdx: ci, closePrice: price
            ))
        }
        return out
    }
}

// MARK: - K 线图

/// 截获触控板双指滑动的宿主层：只重写 scrollWheel 消费横向滚动；鼠标按下/拖拽不重写，
/// 沿 responder 链默认上传给 SwiftUI 手势，现有拖拽平移与悬停不受影响。
/// SwiftUI 在 macOS 上没有裸 View 的滚动手势 API（onScrollPhaseChange 等只作用于 ScrollView），
/// 双指滑动只能从 AppKit 层接。
private struct ScrollWheelHost<Content: View>: NSViewRepresentable {
    var onScrollX: (CGFloat) -> Void
    // macOS 13 无 onPointerMove（14+），鼠标位置从 AppKit tracking area 取。
    // 回调坐标已转成 SwiftUI Canvas 口径（左上原点、y 向下）。
    var onHover: (CGPoint) -> Void
    var onHoverEnd: () -> Void
    // 方向键移动十字光标：负 = 左一根，正 = 右一根
    var onArrowKey: (Int) -> Void
    // 缩放键（上下方向键 / 加减键）：正 = 放大，负 = 缩小
    var onZoomKey: (Int) -> Void
    // 点击图表时递增；更新时让宿主取 first responder，方向键才能到达 keyDown。
    // 点击落在内嵌 NSHostingView 上被 SwiftUI 手势消费，宿主收不到 mouseDown，只能由此驱动。
    var focusRequest: Int
    /// 右键菜单：系统询问 menu(for:) 时回调，返回要弹出的 NSMenu（nil 表示不弹）。
    var onContextMenu: (CGPoint) -> NSMenu?
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> HostView {
        HostView()
    }

    func updateNSView(_ host: HostView, context: Context) {
        host.onScrollX = onScrollX
        host.onHover = onHover
        host.onHoverEnd = onHoverEnd
        host.onArrowKey = onArrowKey
        host.onZoomKey = onZoomKey
        host.onContextMenu = onContextMenu
        host.updateRootView(content())
        if host.lastFocusRequest != focusRequest {
            host.lastFocusRequest = focusRequest
            DispatchQueue.main.async {
                if let window = host.window { window.makeFirstResponder(host) }
            }
        }
    }

    final class HostView: NSView {
        var onScrollX: ((CGFloat) -> Void)?
        var onHover: ((CGPoint) -> Void)?
        var onHoverEnd: (() -> Void)?
        var onArrowKey: ((Int) -> Void)?
        var onZoomKey: ((Int) -> Void)?
        var onContextMenu: ((CGPoint) -> NSMenu?)?
        var lastFocusRequest = -1
        private var hostingView: NSHostingView<Content>?
        private var tracking: NSTrackingArea?

        // 让宿主能成为 first responder 接收方向键
        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            // 加减键按字符匹配：主键盘 + 需要 Shift，数字键盘 + / - 也走字符；
            // 带 Command / Control / Option 的组合键不抢，留给系统与应用快捷键。
            if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               let chars = event.charactersIgnoringModifiers {
                switch chars {
                case "+", "=":
                    onZoomKey?(1)
                    return
                case "-", "_":
                    onZoomKey?(-1)
                    return
                default:
                    break
                }
            }
            switch event.specialKey {
            case .leftArrow: onArrowKey?(event.modifierFlags.contains(.shift) ? -10 : -1)
            case .rightArrow: onArrowKey?(event.modifierFlags.contains(.shift) ? 10 : 1)
            case .upArrow: onZoomKey?(1)
            case .downArrow: onZoomKey?(-1)
            default: super.keyDown(with: event)
            }
        }

        func updateRootView(_ root: Content) {
            if let hostingView {
                hostingView.rootView = root
            } else {
                let hostingView = NSHostingView(rootView: root)
                hostingView.frame = bounds
                hostingView.autoresizingMask = [.width, .height]
                addSubview(hostingView)
                self.hostingView = hostingView
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways],
                owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        private func reportMouse(_ event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            // NSView 原点左下、SwiftUI 原点左上：翻转 y
            onHover?(CGPoint(x: p.x, y: bounds.height - p.y))
        }

        override func mouseMoved(with event: NSEvent) { reportMouse(event) }
        override func mouseEntered(with event: NSEvent) { reportMouse(event) }
        override func mouseExited(with event: NSEvent) { onHoverEnd?() }

        /// 右键菜单兜底：SwiftUI 内容（NSHostingView）不一定把右键交出来，
        /// 系统询问视图链的 menu(for:) 时这里再给一次机会。坐标换算成
        /// Canvas 口径（左上原点、y 向下）后交给上层生成菜单（与 server 同一做法）。
        override func menu(for event: NSEvent) -> NSMenu? {
            let p = convert(event.locationInWindow, from: nil)
            return onContextMenu?(CGPoint(x: p.x, y: bounds.height - p.y))
        }

        override func scrollWheel(with event: NSEvent) {
            // 只取横向分量（纵向忽略）；不调 super，滚动在本层消费不外传
            onScrollX?(CGFloat(event.scrollingDeltaX))
        }
    }
}

/// 明细表单击跳图请求：timeMs 为目标成交时刻，seq 自增保证同一行重复点击也能再次触发。
/// 两者打包成一个值传入 onChange（用 newValue 参数读取），避免闭包捕获到上一帧的旧 target。
struct ChartJumpRequest: Equatable {
    let timeMs: Int64
    let seq: Int
    /// 表格单击关联的平仓成交 id（ChartTradeLine.id）；命中该三角形时直接显示 hover 态
    let lineId: String?
}


/// 入口行触发的图表缩放动作（全景 / 重置）：seq 自增保证同一按钮重复点击也触发。
/// 参照 ChartJumpRequest 的值传递模式，避免把 View 快照塞进 @State。
struct ChartControlRequest: Equatable {
    enum Kind: Equatable { case fitAll, resetZoom }
    let kind: Kind
    let seq: Int
}

struct MarketChartView: View {
    @ObservedObject var appState: AppState
    /// K 线序列单独订阅：高频 tick 只重建本视图，不波及观察 AppState 的顶栏/状态栏/表单
    @ObservedObject var klineStore: KlineStore
    @Environment(\.colorScheme) private var scheme

    /// 明细表单击跳转请求（见 ChartJumpRequest）
    var jumpRequest: ChartJumpRequest? = nil
    /// 入口行的全景 / 重置请求（周期由 appState 直接驱动，无需请求）
    var controlRequest: ChartControlRequest? = nil
    /// 右键菜单「回到最新」：清掉明细表选中（由页面提供，与 server 的 onBackToLatest 同义）
    var onBackToLatest: (() -> Void)? = nil
    /// 右键菜单「品种」：打开页顶行情品种弹层（复用页顶弹层，锚在页顶按钮附近）
    var onOpenSymbolPicker: (() -> Void)? = nil
    /// 右键菜单「策略」：打开页顶交易策略弹层（复用页顶弹层，锚在页顶按钮附近）
    var onOpenStrategyPicker: (() -> Void)? = nil

    // 缩放状态：蜡烛宽度（点），存档跨启动记住。全景 = 全部根铺满图宽；重置 = 回默认
    @State private var candleWidth: CGFloat = KlineBarDefaults.candleWidth
    private let defaultCandleWidth: CGFloat = KlineBarDefaults.defaultCandleWidth
    // 下限 0.2：让「全景」能把全部 4000 根铺进图宽（约 0.31 点/根，TqSdk 上限 8964 根时约 0.2）；
    // 1 点/根在 5 分钟档只能回看约 20 个交易日，仍看不到更早的交易连线
    private let minCandleWidth: CGFloat = 0.2
    private let maxCandleWidth: CGFloat = 16
    // 成交标记叠加层显隐：与顶栏「显示交易」开关共用偏好键，任一端切换即时生效
    @AppStorage("kline.showTradeMarks") private var showTradeMarks: Bool = true
    // 非主力合约叠加显隐（换月后旧合约 K 线底层淡色显示 1 个月）：默认开，跨启动记住
    @AppStorage("kline.showOldContract") private var showOldContract: Bool = true
    // 十字光标显隐：单击图表切换，跨启动记住
    @AppStorage("kline.crosshair") private var crosshairOn: Bool = false
    // 视口偏移：右端往左移的根数（0 = 跟随最新）；跳转历史位置或拖拽平移后 > 0
    @State private var endOffset: Int = 0
    // 十字光标悬停位置（Canvas 坐标；nil = 指针离开），垂直吸附最近根、水平吸附该根 OHLC
    @State private var crosshairPoint: CGPoint?
    // 键盘移动光标后鼠标可能不在图内：此时悬停结束不清坐标，避免光标随指针移出丢失
    @State private var crosshairKeyboardActive: Bool = false
    // 上次悬停/键盘定位到的可见根下标：鼠标移出清坐标后，方向键从此处继续而非跳到最右
    @State private var crosshairAnchorIndex: Int?
    // 点击图表时递增，驱动 HostView 取 first responder 以接收方向键
    @State private var chartFocusRequest: Int = 0
    // 拖拽平移基线：进入平移时记录的 endOffset 与指针位置
    @State private var panBase: (offset: Int, x: CGFloat)?
    @State private var chartSize: CGSize = .zero
    /// 当前悬停命中的历史三角形（成交 id）；鼠标移开即失效。本单持仓三角形不参与。
    @State private var hoveredLineId: String?
    /// 明细表单击选中的历史三角形（平仓成交 id）：与 hover 共用同一套高亮/指示线渲染，
    /// 指针悬停命中其它三角形时由 hover 临时接管，移开后恢复
    @State private var selectedLineId: String?
    /// 实际显示 hover 态的三角形：鼠标命中优先，否则回退到表格选中
    private var highlightedLineId: String? { hoveredLineId ?? selectedLineId }
    /// 当前悬停命中的失败标记（signal_id）：加粗 + 近似标注；鼠标移开即失效。
    @State private var hoveredFailedId: String?
    /// 点击失败标记后待确认的信号（弹确认框再补单，避免误点直接下单）
    @State private var pendingRetry: FailedSignalRecord?
    /// 补单结果提示（失败原因 / 成功文案）
    @State private var retryNotice: String?

    // 布局常量：左右各留一档标注区（左画高低刻度、右画最新价/量），中间为蜡烛区
    private let axisWidth: CGFloat = 58       // 左右两侧标注区宽
    private let timeAxisHeight: CGFloat = 12  // 底部时间轴（日期贴底缘，图形整体下移）
    private let leftInset: CGFloat = 8        // 蜡烛区左缘留白（左标注区内侧）
    private let rightInset: CGFloat = 8       // 蜡烛区右缘留白（右标注区内侧）

    var body: some View {
        chartBody
            // 无底色：透出页面毛玻璃背景（与 Windows 端一致）
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .onAppear {
                appState.subscribeKlines()
                if appState.activeTradeHistory.isEmpty { appState.fetchActiveTradeHistory() }
                refreshMarks()
            }
            // 连接就绪时的补拉：onAppear 可能早于后端连接建立（此时 call 会失败，
            // 明细与三角形会一直空着），连上后补一次；K 线同理
            .onChange(of: appState.connState) { _, state in
                guard state == .connected else { return }
                if klineStore.bars.isEmpty { appState.subscribeKlines() }
                if appState.activeTradeHistory.isEmpty { appState.fetchActiveTradeHistory() }
            }
            // 成交集合变化时补拉全历史；AppState 只在推送快照的成交 id 变化时
            // 递增 activeTradesRevision，资金 tick 不触发，故不会每个 tick 都查全历史
            .onChange(of: appState.activeTradesRevision) { _, _ in
                appState.fetchActiveTradeHistory()
            }
            // 成交集合或品种变化时重算标记（含时间字符串解析，避免每次 body 重建）
            .onChange(of: marksKey) { _, _ in refreshMarks() }
            // 品种/周期切换即数据换血：视口回跟随最新并清掉旧焦点。
            // 监听有效合约（跟随持仓合约）：用户选的品种不变但持仓合约变了也要重置
            .onChange(of: appState.effectiveKlineSymbol) { _, _ in resetView() }
            .onChange(of: appState.klineDuration) { _, _ in resetView() }
            // 明细表单击 → 目标 K 线移到视口中央并高亮。
            // 用 newValue 参数读本次请求：target 与 seq 在同一帧更新时，闭包捕获到的 jumpRequest 是旧值，
            // 直接观察整个请求用 newValue 才能拿到刚点的那一行（seq 递增保证同一行重复点击也触发）。
            .onChange(of: jumpRequest) { _, newRequest in
                guard let request = newRequest else {
                    // 明细表取消选中：视口回到跟随最新并清掉三角形 hover 态
                    selectedLineId = nil
                    resetView()
                    return
                }
                selectedLineId = request.lineId
                jump(to: request.timeMs)
            }
            // 入口行的全景 / 重置请求（值传递，读 newValue 拿本次请求）
            .onChange(of: controlRequest) { _, request in
                guard let request else { return }
                switch request.kind {
                case .fitAll: fitAllBars()
                case .resetZoom: resetZoom()
                }
            }
    }

    // ---- 图区 ----

    /// K 线当前显示的目标合约（effectiveKlineSymbol）：恒为用户所选品种（通常是主连）。
    /// varietyCode 始终是品种码（明细表、持仓按品种过滤用）。
    private var varietyCode: String { ChartTool.variety(appState.effectiveKlineSymbol) }

    /// 非 nil 表示 K 线看的是实际合约（需要叠加层精确匹配）。
    /// 订阅目标恒为主连后这里实际总是 nil，叠加层按品种码匹配，同品种各合约的历史成交都画出来；
    /// 保留判定是为了将来若恢复「跟随持仓合约」不用再改这里。
    private var klineContractSymbol: String? {
        KlineStore.isConcreteContract(appState.effectiveKlineSymbol)
            ? appState.effectiveKlineSymbol
            : nil
    }

    private var currentDuration: KlineDuration {
        KlineDuration(rawValue: appState.klineDuration) ?? .m15
    }

    /// 视口几何：可见窗口、价格值域与交易连线，canvas 绘制与缩放控件定位共用同一口径。
    /// 返回 nil 表示无数据或尺寸不足，不可画。
    private struct ViewportGeometry {
        let start: Int
        let end: Int
        let visible: [KlineBar]
        let lines: [ChartTradeLine]
        let failedMarks: [ChartFailedMark]
        let priceHigh: CGFloat
        let priceLow: CGFloat
        let candleHigh: CGFloat
        let candleLow: CGFloat
        let priceAreaBottom: CGFloat
        let plotLeft: CGFloat
        let plotRight: CGFloat
        let plotWidth: CGFloat
    }

    private func viewportGeometry(size: CGSize, candleWidth: CGFloat) -> ViewportGeometry? {
        let width = size.width
        let height = size.height
        // 成交量带占绘图区（去掉时间轴）的 24%，与 server 回测图一致
        let volumeHeight = (height - timeAxisHeight) * 0.24
        let priceAreaBottom = height - volumeHeight - timeAxisHeight
        let plotLeft = axisWidth + leftInset
        let plotRight = width - axisWidth - rightInset
        let plotWidth = plotRight - plotLeft

        let bars = klineStore.bars
        guard !bars.isEmpty, priceAreaBottom > 40 else { return nil }

        let visibleCount = max(1, Int(plotWidth / candleWidth))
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
        // 旧合约叠加的可见段也并入价格值域：否则旧合约价格跑出新合约区间时
        // 会被裁到图外（淡色线看不见）
        if showOldContract, !klineStore.oldBars.isEmpty {
            let oldBars = klineStore.oldBars
            let firstBarTime = bars.first?.datetime ?? Int64.min
            for old in oldBars where old.datetime >= firstBarTime {
                guard let gidx = Self.barIndex(ofTimeMs: old.datetime, in: bars),
                      gidx >= start, gidx < end else { continue }
                if let h = old.high { priceHigh = max(priceHigh, CGFloat(h)) }
                if let l = old.low { priceLow = min(priceLow, CGFloat(l)) }
            }
        }
        // 标记层隐藏时纵轴只按可见 K 线 + 最新价标注走，不被标记端点撑开。
        // 本单持仓三角：开仓根在视口左外时从视口左缘以开仓价起笔（不是插值），
        // 两端价（开仓价 / 最新收盘）都要并入，故用 ChartTradeRange.positionRange 同口径；
        // 开仓根在视口右外（平移到开仓之前的历史）时不画三角，也不撑值域。
        if showTradeMarks, let lastClose = bars.last?.close {
            for pos in openPositions {
                let openIdx: Int
                if let openTimeMs = pos.openTimeMs,
                   let oi = Self.barIndex(ofTimeMs: openTimeMs, in: bars) {
                    openIdx = oi
                } else {
                    continue  // 配不到开仓时间就不画三角（绘制侧同样 continue）
                }
                guard let r = ChartTradeRange.positionRange(
                    openIdx: openIdx, openPrice: pos.openPrice,
                    lastIdx: bars.count - 1, lastClose: lastClose,
                    start: start, end: end
                ) else { continue }
                priceHigh = max(priceHigh, CGFloat(r.high))
                priceLow = min(priceLow, CGFloat(r.low))
            }
        }
        // 最新一根的收盘纳入值域（右缘最新价标注用）；平移/跳转历史时它在视口外、标注不画，也不撑值域
        if end == bars.count, let lastClose = bars.last?.close {
            priceHigh = max(priceHigh, CGFloat(lastClose))
            priceLow = min(priceLow, CGFloat(lastClose))
        }
        // 已配对三角并入值域：只算视口内实际画出来的斜边部分（ChartTradeRange，与服务端
        // 0.4.125 同口径）。开仓根在视口外时不再把它的开仓价并入——否则横贯视口的老仓会把
        // 纵轴撑高数倍、K 线被压扁；竖边与底边越出视口的部分由绘图区 clip 掉。
        let lines = ChartTradeLine.lines(
            from: appState.activeTradeHistory, varietyCode: varietyCode, bars: bars,
            contractSymbol: klineContractSymbol,
            barIndex: { Self.strictBarIndex(ofTimeMs: $0, in: $1, durationSeconds: currentDuration.seconds) }
        )
            .filter { $0.openIdx < end && $0.closeIdx >= start }
        if showTradeMarks {
            for line in lines {
                if let r = ChartTradeRange.tradeRange(
                    openIdx: line.openIdx, openPrice: line.openPrice,
                    closeIdx: line.closeIdx, closePrice: line.closePrice,
                    start: start, end: end
                ) {
                    priceHigh = max(priceHigh, CGFloat(r.high))
                    priceLow = min(priceLow, CGFloat(r.low))
                }
            }
        }
        // 失败标记：只在「显示交易」开着时出现（与成交标记同一个开关），
        // 价位也纳入值域，否则标记可能画在价格区外看不见
        let failedMarks = showTradeMarks
            ? ChartFailedMark.marks(
                from: appState.activeFailedSignals, varietyCode: varietyCode, bars: bars,
                contractSymbol: klineContractSymbol,
                barIndex: { Self.strictBarIndex(ofTimeMs: $0, in: $1, durationSeconds: currentDuration.seconds) }
            ).filter { $0.barIdx >= start && $0.barIdx < end }
            : []
        for mark in failedMarks {
            if let p = mark.price {
                priceHigh = max(priceHigh, CGFloat(p))
                priceLow = min(priceLow, CGFloat(p))
            }
        }
        guard priceHigh > priceLow else { return nil }
        let pad = (priceHigh - priceLow) * 0.08
        priceHigh += pad
        priceLow -= pad

        return ViewportGeometry(
            start: start, end: end, visible: visible, lines: lines,
            failedMarks: failedMarks,
            priceHigh: priceHigh, priceLow: priceLow,
            candleHigh: candleHigh, candleLow: candleLow,
            priceAreaBottom: priceAreaBottom,
            plotLeft: plotLeft, plotRight: plotRight, plotWidth: plotWidth
        )
    }

    /// 缩放圆钮组的中心 y：可见 K 线最高价/最低价两条标注线的垂直中点，
    /// 并钳在价格区内；无几何（数据未就绪）时回落到价格区高度中点。
    private func zoomCenterY(for size: CGSize) -> CGFloat {
        let volumeHeight = (size.height - timeAxisHeight) * 0.24
        let priceBottom = max(0, size.height - volumeHeight - timeAxisHeight)
        let halfHeight: CGFloat = (24 * 2 + 8) / 2
        let minY = 6 + halfHeight
        let maxY = priceBottom - 6 - halfHeight
        guard minY <= maxY else { return priceBottom / 2 }
        guard let geo = viewportGeometry(size: size, candleWidth: candleWidth) else {
            return min(max(priceBottom / 2, minY), maxY)
        }
        // 与 canvas 同一口径：价格区上下各留 2pt
        let priceTop: CGFloat = 2
        let priceHeight = geo.priceAreaBottom - priceTop - 2
        let range = geo.priceHigh - geo.priceLow
        guard range > 0 else { return min(max(priceBottom / 2, minY), maxY) }
        func y(_ p: CGFloat) -> CGFloat {
            priceTop + (geo.priceHigh - p) / range * priceHeight
        }
        let mid = (y(geo.candleHigh) + y(geo.candleLow)) / 2
        return min(max(mid, minY), maxY)
    }

    private var chartBody: some View {
        GeometryReader { geo in
            ZStack {
                ScrollWheelHost(
                    onScrollX: handleScrollX,
                    onHover: { point in
                        // 鼠标重新移入即由鼠标接管光标，退出键盘保留模式
                        crosshairKeyboardActive = false
                        // 悬停命中历史三角形：驱动高亮与开/平仓价线，与十字光标互不阻塞
                        hoveredLineId = hitTestTradeLine(at: point)?.id
                        // 失败标记优先于十字光标：命中时给加粗 + 近似标注反馈
                        hoveredFailedId = hitTestFailedMark(at: point)?.signalID
                        // 仅在开启光标时更新；拖动平移中仍实时跟随（看盘习惯）
                        if crosshairOn {
                            crosshairPoint = point
                            // 记录悬停到的根，供鼠标移出后方向键继续定位
                            let visible = max(1, Int((plotRightX - plotLeftX) / candleWidth))
                            let raw = Int(round((point.x - plotLeftX - candleWidth / 2) / candleWidth))
                            crosshairAnchorIndex = min(max(0, raw), visible - 1)
                        }
                    },
                    onHoverEnd: {
                        // 鼠标移出图区即取消 hover 高亮（若表格有选中，highlightedLineId 会继续显示 hover 态）
                        hoveredLineId = nil
                        hoveredFailedId = nil
                        // 键盘操控期间鼠标可能不在图内，保留光标位置不随移出清空
                        if !crosshairKeyboardActive { crosshairPoint = nil }
                    },
                    onArrowKey: handleArrowKey,
                    onZoomKey: zoomByKeyboard,
                    focusRequest: chartFocusRequest,
                    onContextMenu: makeChartContextMenu
                ) {
                    canvas(size: geo.size)
                }
                if let overlay = overlayText {
                    if klineStore.isWaitingForQuotes {
                        TunnelLoadingView(startedAt: klineStore.waitStartedAt ?? Date(),
                                          title: KlineStore.connectingText,
                                          tint: ChartPalette.failedMark(scheme))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Text(overlay)
                            .font(AppTheme.dimFont)
                            .foregroundColor(ChartPalette.dimText(scheme))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                // 周期 / 全景 / 重置已移到页顶入口行（与「成交明细」同一行）；+ / − 留在左标注区，
                // 在可见区最高价与最低价标注线之间垂直居中
                zoomControls
                    .frame(width: axisWidth)
                    .position(x: axisWidth / 2, y: zoomCenterY(for: geo.size))
            }
            .onAppear { chartSize = geo.size }
            .onChange(of: geo.size) { _, newSize in chartSize = newSize }
        }
        .clipped()
    }

    /// 错误 / 空态文案：优先订阅错误（如未配置模拟账户），其次加载中
    private var overlayText: String? {
        // 后端回报的「正在连接天勤获取行情…」不是错误，走加载动画分支
        if !klineStore.error.isEmpty && klineStore.error != KlineStore.connectingText {
            return klineStore.error
        }
        if klineStore.bars.isEmpty {
            return klineStore.isWaitingForQuotes ? KlineStore.connectingText : "暂无行情数据"
        }
        return nil
    }

    /// 点击坐标 → 命中的历史三角形（点在三角形内；多命中取面积最小者）。
    /// 仅直角点 R 与平仓点 C 两个端点都落在绘图区内才参与命中——hover 高亮与指示线共用此门槛，
    /// 避免只剩一个端点可见时出现「高亮了但没指示线」或「指示线指向视口外数据」。
    /// 几何口径与 canvas 一致：重调 viewportGeometry 取值域与起始根，用同一套 yPrice / xGlobal 换算。
    private func hitTestTradeLine(at point: CGPoint) -> ChartTradeLine? {
        guard showTradeMarks, !klineStore.bars.isEmpty else { return nil }
        guard let geo = viewportGeometry(size: chartSize, candleWidth: candleWidth) else { return nil }
        let start = geo.start
        let priceTop: CGFloat = 2
        let priceHeight = geo.priceAreaBottom - priceTop - 2
        func yPrice(_ p: Double) -> CGFloat {
            priceTop + (geo.priceHigh - CGFloat(p)) / (geo.priceHigh - geo.priceLow) * priceHeight
        }
        func xGlobal(_ idx: Int) -> CGFloat {
            geo.plotLeft + CGFloat(idx - start) * candleWidth + candleWidth / 2
        }
        // 点在三角形内（叉积法）：点在三条边同侧才算在内，顶点顺序无关
        func inside(_ px: CGFloat, _ py: CGFloat, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Bool {
            func sign(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat {
                (p.x - r.x) * (q.y - r.y) - (p.y - r.y) * (q.x - r.x)
            }
            let d1 = sign(a, b, CGPoint(x: px, y: py))
            let d2 = sign(b, c, CGPoint(x: px, y: py))
            let d3 = sign(c, a, CGPoint(x: px, y: py))
            let hasNeg = d1 < 0 || d2 < 0 || d3 < 0
            let hasPos = d1 > 0 || d2 > 0 || d3 > 0
            return !(hasNeg && hasPos)
        }
        var hit: ChartTradeLine?
        var hitArea: CGFloat = .greatestFiniteMagnitude
        for line in geo.lines {
            let xO = xGlobal(line.openIdx), xC = xGlobal(line.closeIdx)
            let yO = yPrice(line.openPrice), yC = yPrice(line.closePrice)
            let o = CGPoint(x: xO, y: yO)    // 开仓点
            let c = CGPoint(x: xC, y: yC)    // 平仓点
            let r = CGPoint(x: xC, y: yO)    // 直角点（底边在开仓价高度）
            func inPlot(_ p: CGPoint) -> Bool {
                p.x >= geo.plotLeft && p.x <= geo.plotRight && p.y >= priceTop && p.y <= geo.priceAreaBottom
            }
            // 只要求收口点 c 在绘图区内且鼠标点在绘图区；不再要求直角点 r 的 y 也在绘图区内：
            // 开仓根在视口外时开仓价不并入值域，r.y（=开仓价 y）会落在绘图区外，
            // 而该三角在视口内画出的部分依然可点（与服务端 0.4.125 同口径）。
            guard inPlot(c), inPlot(point) else { continue }
            if inside(point.x, point.y, o, c, r) {
                let area = abs(xC - xO) * abs(yC - yO) / 2
                if area < hitArea { hitArea = area; hit = line }
            }
        }
        return hit
    }

    /// 点击 / 悬停坐标 → 命中的失败标记（方框外扩 3pt 作为容差，标记本身很小）。
    /// 几何口径与 canvas 完全一致：标记画在该根右缘（xGlobal + candleWidth/2）。
    private func hitTestFailedMark(at point: CGPoint) -> FailedSignalRecord? {
        guard showTradeMarks else { return nil }
        guard let geo = viewportGeometry(size: chartSize, candleWidth: candleWidth) else { return nil }
        let priceTop: CGFloat = 2
        let priceHeight = geo.priceAreaBottom - priceTop - 2
        func yPrice(_ p: Double) -> CGFloat {
            priceTop + (geo.priceHigh - CGFloat(p)) / (geo.priceHigh - geo.priceLow) * priceHeight
        }
        let tolerance: CGFloat = 3
        var hit: FailedSignalRecord?
        var hitDistance: CGFloat = .greatestFiniteMagnitude
        for mark in geo.failedMarks {
            guard let price = mark.price else { continue }
            let rightEdge = geo.plotLeft + CGFloat(mark.barIdx - geo.start) * candleWidth + candleWidth / 2
            let cx = min(max(rightEdge, geo.plotLeft + 4), geo.plotRight - 4)
            let cy = yPrice(price)
            let dx = abs(point.x - cx)
            let dy = abs(point.y - cy)
            guard dx <= 4 + tolerance, dy <= 4 + tolerance else { continue }
            // 多命中取离鼠标最近的
            let distance = dx * dx + dy * dy
            if distance < hitDistance {
                hitDistance = distance
                hit = appState.activeFailedSignals.first { $0.signalID == mark.id }
            }
        }
        return hit
    }

    // ---- 键盘操作：左右移动、上下 / 加减缩放 ----

    /// 左右方向键：十字光标开启时逐根移动光标（既有行为，越界时平移视口）；
    /// 光标关闭时直接平移视口——左键看历史、右键回最新。按住 Shift 一次 10 根。
    private func handleArrowKey(_ step: Int) {
        guard !klineStore.bars.isEmpty else { return }
        if crosshairOn {
            moveCrosshair(step)
        } else {
            endOffset = min(max(0, endOffset - step), maxEndOffset)
        }
    }

    /// 上下方向键 / 加减键缩放：方向与左侧缩放圆钮一致（+ 放大、− 缩小），步进同为 2 点。
    /// 缩小后可见根数变多，视口偏移要收回合法范围，避免右端越界。
    private func zoomByKeyboard(_ direction: Int) {
        guard !klineStore.bars.isEmpty else { return }
        setZoom(candleWidth + CGFloat(direction) * 2)
        endOffset = min(max(0, endOffset), maxEndOffset)
    }

    /// 方向键按根步进光标；光标关闭时不响应，鼠标不在图内则从视口右端最后一根起步。
    /// 目标根滑出可见窗口时同步平移视口，保证光标始终落在一根真实 K 线上。
    private func moveCrosshair(_ step: Int) {
        guard crosshairOn, !klineStore.bars.isEmpty else { return }
        crosshairKeyboardActive = true
        let plotLeft = plotLeftX
        let plotRight = plotRightX
        let visible = max(1, Int((plotRight - plotLeft) / candleWidth))

        // 当前光标所在的可见根下标（从坐标现算，与 canvas 吸附口径一致）；
        // 鼠标已移出（坐标为 nil）时用上次锚点，避免方向键跳到最右
        let currentIdx: Int
        if let point = crosshairPoint {
            currentIdx = Int(round((point.x - plotLeft - candleWidth / 2) / candleWidth))
        } else {
            currentIdx = crosshairAnchorIndex ?? (visible - 1)
        }

        var target = currentIdx + step
        // 目标越出可见窗口：同步平移视口，让光标继续指向真实根
        if target < 0 {
            endOffset = min(maxEndOffset, endOffset - target)
            target = 0
        } else if target >= visible {
            endOffset = max(0, endOffset - (target - visible + 1))
            target = visible - 1
        }

        crosshairAnchorIndex = target
        let y = crosshairPoint?.y ?? (chartSize.height * 0.5)
        crosshairPoint = CGPoint(x: plotLeft + CGFloat(target) * candleWidth + candleWidth / 2, y: y)
    }

    // ---- 触控板双指滑动平移 ----

    // 双指 delta 是逐帧小数，除以蜡烛宽后截断会丢增量，余数留存到下一帧
    @State private var scrollRemainder: CGFloat = 0

    /// 双指横向滑动 → 视口偏移。方向与鼠标拖拽一致：双指左滑看历史、右滑回最新；
    /// scrollingDeltaX 已含系统「自然滚动」偏好处理，符号以实测为准
    private func handleScrollX(_ deltaX: CGFloat) {
        guard deltaX != 0, !klineStore.bars.isEmpty else { return }
        let total = scrollRemainder + deltaX / max(candleWidth, 0.2)
        let bars = Int(total)
        scrollRemainder = total - CGFloat(bars)
        guard bars != 0 else { return }
        endOffset = min(max(0, endOffset + bars), maxEndOffset)
    }

    // 蜡烛绘图区左右缘：左右各占一档标注区 + 缘留白，中间为蜡烛区
    private var plotLeftX: CGFloat { axisWidth + leftInset }
    private var plotRightX: CGFloat { chartSize.width - axisWidth - rightInset }

    // 可见窗口：从最新一根往左铺满蜡烛区；endOffset > 0 时右端往左移（看历史）
    private var visibleCount: Int {
        max(1, Int((plotRightX - plotLeftX) / candleWidth))
    }

    private func canvas(size: CGSize) -> some View {
        Canvas { ctx, canvasSize in
            // 下面的嵌套函数不继承主线程隔离：先把 @State 取成局部常量再给它们捕获
            let candleWidth = candleWidth
            let width = canvasSize.width
            let height = canvasSize.height
            // 视口几何与缩放控件定位同一口径（缩放圆钮居中于最高/最低价标注线之间）
            guard let geo = viewportGeometry(size: canvasSize, candleWidth: candleWidth) else { return }
            let priceAreaBottom = geo.priceAreaBottom
            let plotLeft = geo.plotLeft
            let plotRight = geo.plotRight
            let plotWidth = geo.plotWidth
            let start = geo.start
            let end = geo.end
            let visible = geo.visible
            let candleHigh = geo.candleHigh
            let candleLow = geo.candleLow
            let priceHigh = geo.priceHigh
            let priceLow = geo.priceLow
            let lines = geo.lines
            let failedMarks = geo.failedMarks
            let bars = klineStore.bars

            // 价格区上下各留 2pt（原 6pt）：顶部留白过多显得空，收到 2 后蜡烛更贴近顶部刻度线
            let priceTop: CGFloat = 2
            let priceHeight = priceAreaBottom - priceTop - 2

            func yPrice(_ p: Double) -> CGFloat {
                priceTop + (priceHigh - CGFloat(p)) / (priceHigh - priceLow) * priceHeight
            }

            func xIndex(_ i: Int) -> CGFloat {
                plotLeft + CGFloat(i) * candleWidth + candleWidth / 2
            }

            /// 全局根下标 → 画布 x（连线与跳转定位用全局下标）
            func xGlobal(_ idx: Int) -> CGFloat { xIndex(idx - start) }

            /// 标注文字宽度估算（等宽字体，ASCII 6.6 / 中文 11，与 Windows 端一致）
            func labelWidth(_ s: String) -> CGFloat {
                s.reduce(CGFloat(0)) { $0 + ($1.asciiValue != nil ? 6.6 : 11) }
            }

            var gridPath = Path()

            // 价格网格与左轴标注（上下两档，对应可见区 K 线本身的最高/最低价）
            for value in [candleHigh, candleLow] {
                let y = yPrice(Double(value))
                gridPath.move(to: CGPoint(x: axisWidth, y: y))
                gridPath.addLine(to: CGPoint(x: plotRight + rightInset, y: y))
                ctx.draw(
                    Text(ChartTool.formatPrice(Double(value)))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(ChartPalette.axisText(scheme)),
                    at: CGPoint(x: 4, y: y),
                    anchor: .leading
                )
            }
            ctx.stroke(gridPath, with: .color(ChartPalette.grid(scheme)), lineWidth: 1)

            // 换月旧合约叠加：在底层用淡色蜡烛把旧合约走势画出来（若隐若现），
            // 画在网格之后、一切其它元素之前，作为背景；新合约 K 线盖在上面。
            // 与服务端 LiveChartView（0.4.122）同一做法：旧合约根按 datetime
            // 对齐到主连时间轴（找最后一个 datetime <= 旧根时刻的主连根位），
            // 窗口外的旧根不画（barIndex 会把越界时刻钳到端点）。
            if showOldContract, !klineStore.oldBars.isEmpty {
                let oldBars = klineStore.oldBars
                let firstBarTime = bars.first?.datetime ?? Int64.min
                let oldOpacity: CGFloat = 0.28
                let oldBodyWidth = max(1, candleWidth * 0.66)
                ctx.drawLayer { layer in
                    layer.clip(to: Path(CGRect(x: plotLeft, y: priceTop, width: plotWidth, height: priceHeight)))
                    for old in oldBars {
                        guard let o = old.open, let c = old.close else { continue }
                        guard old.datetime >= firstBarTime else { continue }
                        guard let gidx = Self.barIndex(ofTimeMs: old.datetime, in: bars),
                              gidx >= start, gidx < end else { continue }
                        let x = xGlobal(gidx)
                        let color = (c >= o ? ChartPalette.up : ChartPalette.down)
                            .opacity(oldOpacity)
                        if let h = old.high, let l = old.low {
                            var wick = Path()
                            wick.move(to: CGPoint(x: x, y: yPrice(h)))
                            wick.addLine(to: CGPoint(x: x, y: yPrice(l)))
                            layer.stroke(wick, with: .color(color), lineWidth: 1)
                        }
                        let top = yPrice(max(o, c))
                        let bottom = yPrice(min(o, c))
                        layer.fill(
                            Path(CGRect(x: x - oldBodyWidth / 2, y: top,
                                        width: oldBodyWidth, height: max(1, bottom - top))),
                            with: .color(color)
                        )
                    }
                }
            }

            // 历史三角形三边：斜边（配对开仓价→平仓价）+ 底边 + 竖边，统一由一条闭合路径描边，
            // 保证三边颜色/深浅完全一致。画在蜡烛之前让 K 线盖在上层保证可读。
            // 持仓区间横贯视口时端点在画布外（x 可为负或超右缘），而 Canvas 只按画布裁剪，
            // 会渗入左右轴区并越过首尾 K 线——裁进 K 线绘图区，只画到首尾 K 线为止
            if showTradeMarks {
                ctx.drawLayer { layer in
                    layer.clip(to: Path(CGRect(x: plotLeft, y: priceTop, width: plotWidth, height: priceHeight)))
                    for line in lines {
                        let xO = xGlobal(line.openIdx), xC = xGlobal(line.closeIdx)
                        let yO = yPrice(line.openPrice), yC = yPrice(line.closePrice)
                        var path = Path()
                        path.move(to: CGPoint(x: xO, y: yO))
                        path.addLine(to: CGPoint(x: xC, y: yC))   // 斜边
                        path.addLine(to: CGPoint(x: xC, y: yO))   // 竖边
                        path.closeSubpath()                       // 底边（回到开仓根）
                        // hover 态（鼠标命中或表格选中）：描边加粗提亮，与常态（0.4 透明度 1pt）区分
                        let hovered = highlightedLineId == line.id
                        layer.stroke(
                            path,
                            with: .color((line.isLong ? ChartPalette.up : ChartPalette.down).opacity(hovered ? 0.9 : 0.4)),
                            lineWidth: hovered ? 2.5 : 1
                        )
                    }
                }
            }

            // 蜡烛。亚像素宽度（「全景」铺满全部根时 <1 点/根）逐根画会整屏重叠成实心块，
            // 改按像素列聚合：每列一根高低竖线，颜色取列内最后一根的开收色
            let bodyWidth = max(1, candleWidth * 0.66)
            if candleWidth < 1 {
                var col = -1
                var colX: CGFloat = 0
                var colHigh = -CGFloat.greatestFiniteMagnitude
                var colLow = CGFloat.greatestFiniteMagnitude
                var colColor = ChartPalette.up
                func flushColumn() {
                    var line = Path()
                    line.move(to: CGPoint(x: colX, y: yPrice(colHigh)))
                    line.addLine(to: CGPoint(x: colX, y: yPrice(colLow)))
                    ctx.stroke(line, with: .color(colColor), lineWidth: 1)
                }
                for (i, bar) in visible.enumerated() {
                    guard let o = bar.open, let c = bar.close else { continue }
                    let x = xIndex(i)
                    if Int(x) != col {
                        if col >= 0 { flushColumn() }
                        col = Int(x)
                        colHigh = -CGFloat.greatestFiniteMagnitude
                        colLow = CGFloat.greatestFiniteMagnitude
                    }
                    colX = x
                    colColor = c >= o ? ChartPalette.up : ChartPalette.down
                    if let h = bar.high { colHigh = max(colHigh, CGFloat(h)) }
                    if let l = bar.low { colLow = min(colLow, CGFloat(l)) }
                }
                if col >= 0 { flushColumn() }
            } else {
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
            }

            // 历史交易三角形填充：三边已在蜡烛前的「三边闭合路径」统一描边（同色同深浅），
            // 这里只补填充，不再重复描边，否则斜边会被画两遍而比另两边更深。
            // 填充按该笔盈亏着色（盈红亏绿）。透明度与持仓中的本单三角形一致（0.12），
            // 同一张图里同类三角形深浅统一
            // 同三边裁进绘图区：区间包含视口时两端点在画布外，不裁会整幅越界出 K 线范围
            if showTradeMarks {
                ctx.drawLayer { layer in
                    layer.clip(to: Path(CGRect(x: plotLeft, y: priceTop, width: plotWidth, height: priceHeight)))
                    for line in lines {
                        let profit = line.isLong ? line.closePrice - line.openPrice : line.openPrice - line.closePrice
                        let fill = (profit >= 0 ? ChartPalette.up : ChartPalette.down).opacity(0.12)
                        let xO = xGlobal(line.openIdx), xC = xGlobal(line.closeIdx)
                        let yO = yPrice(line.openPrice), yC = yPrice(line.closePrice)
                        var tri = Path()
                        tri.move(to: CGPoint(x: xO, y: yO))
                        tri.addLine(to: CGPoint(x: xC, y: yO))
                        tri.addLine(to: CGPoint(x: xC, y: yC))
                        tri.closeSubpath()
                        layer.fill(tri, with: .color(fill))
                    }
                }
            }

            // 右缘标注文字左缘前 1pt：指示线连到这里，与文字留一点距离（最新价/量、开仓价共用）
            func guideEndX(_ label: String) -> CGFloat {
                width - 4 - labelWidth(label) - 1
            }

            // 失败信号标记：画在该根 K 线的右缘（收盘确认策略在下一根开盘成交，
            // 信号那根结束时才成立；用户确认的定位口径就是「右缘」）。
            // 红色空心方框 + 中间叉，与成交的实心三角形明显区分；鼠标悬停加粗并
            // 在右上角标出「近似」（逐 tick 策略按收到时间定位的情况）。
            // 与成交标记共用「显示交易」开关。
            if showTradeMarks, !failedMarks.isEmpty {
                let half: CGFloat = 4
                for mark in failedMarks {
                    guard let price = mark.price else { continue }
                    let rightEdge = xGlobal(mark.barIdx) + candleWidth / 2
                    let cx = min(max(rightEdge, plotLeft + half), plotRight - half)
                    let cy = yPrice(price)
                    guard cy >= priceTop && cy <= priceAreaBottom else { continue }
                    let hovered = hoveredFailedId == mark.id
                    let box = CGRect(x: cx - half, y: cy - half, width: half * 2, height: half * 2)
                    let color = ChartPalette.failedMark(scheme)
                    ctx.stroke(Path(box), with: .color(color.opacity(hovered ? 1.0 : 0.85)),
                               lineWidth: hovered ? 2 : 1.2)
                    var cross = Path()
                    cross.move(to: CGPoint(x: box.minX + 1, y: box.minY + 1))
                    cross.addLine(to: CGPoint(x: box.maxX - 1, y: box.maxY - 1))
                    cross.move(to: CGPoint(x: box.maxX - 1, y: box.minY + 1))
                    cross.addLine(to: CGPoint(x: box.minX + 1, y: box.maxY - 1))
                    ctx.stroke(cross, with: .color(color.opacity(hovered ? 1.0 : 0.85)),
                               lineWidth: hovered ? 2 : 1.2)
                    if hovered && mark.isApproximate {
                        // 逐 tick 策略没有信号自带定位，位置是按收到时间近似的
                        let tag = "近似"
                        let tw = labelWidth(tag) + 4
                        let tagRect = CGRect(x: box.maxX + 3, y: cy - 7, width: tw, height: 14)
                        ctx.fill(Path(roundedRect: tagRect, cornerRadius: 3),
                                 with: .color(color.opacity(0.85)))
                        ctx.draw(
                            Text(tag)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(ChartPalette.background(scheme)),
                            at: CGPoint(x: tagRect.midX, y: tagRect.midY)
                        )
                    }
                }
            }

            // 本单开仓价线（仅持仓中）+ 盈亏三角形：横线（开仓根→最新根）多空色实线为三角形底边，
            // 开仓根不在视口内时不画横线（避免看似贯穿图表）；图外段（最新根→右缘标注）中性色，
            // 与最新价指示线同款（从视口最后一根起笔、连到标注文字前留一点距离）。
            // 已平仓由历史三角形表达，不再画本单开仓价线与标注。
            // 数据源是真实持仓快照：同品种可能同时持多个合约（主力换月残仓），逐个画。
            if showTradeMarks, !openPositions.isEmpty {
                for pos in openPositions {
                    let color = pos.isLong ? ChartPalette.up : ChartPalette.down
                    let openPrice = pos.openPrice
                    let y = yPrice(openPrice)
                    // 锚定数据最新一根（平移/跳转历史时在视口外，线伸出右缘由画布裁剪，拖回跟随最新正好接上）
                    let xLast = xGlobal(bars.count - 1)
                    // 底边由盈亏三角形闭合路径统一描边（与斜边/竖边同色同深浅），这里不再单独画，
                    // 否则底边会被描两遍而更深。只有图外段 tail（中性色，通向价格标注）独立保留。
                    // tail 与最新价指示线完全同款：从视口最后一根起笔，连到标注文字前留一点距离；
                    // 最新一根不在视口（平移/跳转历史）时，标注与 tail 都不画（水平线/三角形保留）。
                    // 开仓根在视口右外时三角不画、开仓价未并入值域，y 落在绘图区外：该 tail 与价签也不画。
                    if end == bars.count && !crosshairOn, y >= priceTop, y <= priceAreaBottom {
                        var tail = Path()
                        tail.move(to: CGPoint(x: xIndex(visible.count - 1), y: y))
                        tail.addLine(to: CGPoint(x: guideEndX(ChartTool.formatPrice(openPrice)), y: y))
                        ctx.stroke(tail, with: .color(ChartPalette.axisText(scheme).opacity(0.5)),
                                   style: StrokeStyle(lineWidth: 1))
                        ctx.draw(
                            Text(ChartTool.formatPrice(openPrice))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundColor(ChartPalette.axisText(scheme)),
                            at: CGPoint(x: width - 4, y: y),
                            anchor: .trailing
                        )
                    }
                    // 开仓根在视口左外时从视口最左起笔（三角形向右延伸到最新根，语义正确，左缘裁剪）；
                    // 在右外（视口平移到开仓之前的历史）则不画——三角形会覆盖开仓之前的时间段。
                    // 开仓时间来自成交历史里同合约同方向的最后一笔开仓；配不到（历史缺失）就不画三角形
                    guard let openTimeMs = pos.openTimeMs else { continue }
                    let startX: CGFloat?
                    if let oi = index(ofTimeMs: openTimeMs, in: visible) {
                        startX = xIndex(oi)
                    } else if let openIdx = Self.barIndex(ofTimeMs: openTimeMs, in: bars), openIdx < start {
                        startX = xIndex(0)
                    } else {
                        startX = nil
                    }
                    // 斜边终点取图表最新一根收盘（与 K 线、右轴最新价同源）：持仓可能在旧合约
                    // （换月残仓），用持仓自身的 last_price 会与主连 K 线脱节，看起来像三角形提前收口
                    if let endPrice = bars.last?.close, let startX {
                        ctx.drawLayer { layer in
                            layer.clip(to: Path(CGRect(x: plotLeft, y: priceTop, width: plotWidth, height: priceHeight)))
                            var tri = Path()
                            tri.move(to: CGPoint(x: startX, y: y))
                            tri.addLine(to: CGPoint(x: xLast, y: yPrice(endPrice)))
                            tri.addLine(to: CGPoint(x: xLast, y: y))
                            tri.closeSubpath()
                            // 边线多空色实线；填充按本单浮动盈亏着色（盈红亏绿），
                            // 透明度与历史三角形一致（0.12），避免同一张图里两个红三角形深浅不一
                            let profit = pos.isLong ? endPrice - openPrice : openPrice - endPrice
                            let fill = (profit >= 0 ? ChartPalette.up : ChartPalette.down).opacity(0.12)
                            layer.fill(tri, with: .color(fill))
                            layer.stroke(tri, with: .color(color.opacity(0.4)), lineWidth: 1)
                        }
                    }
                }
            }

            // hover 命中历史三角形的开仓价线 / 平仓价线：与右缘最新价指示线同款——
            // 中性轴文字色 0.5 透明度 1pt 实线，从对应端点连到右缘标注文字左缘前 1pt
            // （不裁进绘图区，与最新价指示线一样一直连到文字前）；
            // 右缘标注用轴文字色 11pt 等宽数字右对齐（只放价格，避免中文前缀超出 58pt 右标注区）。
            // 命中已要求收口点 C 在绘图区内；开仓点 xO 可在视口左外，起点钳到绘图区左缘。
            // 开仓根在视口外时它的价格未并入值域，y 会落在绘图区外：该端点的指示线、价签
            // 与价差文字都不画，免得横穿别的区域或叠在界面外（与服务端 0.4.125 同口径）。
            if showTradeMarks, let hoverId = highlightedLineId, let line = lines.first(where: { $0.id == hoverId }) {
                let xO = xGlobal(line.openIdx), xC = xGlobal(line.closeIdx)
                let yO = yPrice(line.openPrice), yC = yPrice(line.closePrice)
                for (x, y, price) in [
                    (xO, yO, ChartTool.formatPrice(line.openPrice)),
                    (xC, yC, ChartTool.formatPrice(line.closePrice)),
                ] {
                    guard y >= priceTop, y <= priceAreaBottom else { continue }
                    var guide = Path()
                    guide.move(to: CGPoint(x: max(x, plotLeft), y: y))
                    guide.addLine(to: CGPoint(x: guideEndX(price), y: y))
                    ctx.stroke(guide, with: .color(ChartPalette.axisText(scheme).opacity(0.5)),
                               style: StrokeStyle(lineWidth: 1))
                }
                // 右缘价格标注落在右轴区，不能被绘图区 clip 裁掉
                for (y, price) in [
                    (yO, ChartTool.formatPrice(line.openPrice)),
                    (yC, ChartTool.formatPrice(line.closePrice)),
                ] where y >= priceTop && y <= priceAreaBottom {
                    ctx.draw(
                        Text(price)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(ChartPalette.axisText(scheme)),
                        at: CGPoint(x: width - 4, y: y),
                        anchor: .trailing
                    )
                }
                // 竖边（直角点→平仓点）右侧显示方向调整后的盈亏价差：带符号一位小数，按盈亏着色；
                // 无底色，位于竖边中点右侧 4pt
                let spread = (line.isLong ? line.closePrice - line.openPrice : line.openPrice - line.closePrice)
                let spreadText = String(format: "%+.1f", spread)
                let midY = (yO + yC) / 2
                let spreadColor = spread >= 0 ? ChartPalette.up : ChartPalette.down
                let w = labelWidth(spreadText)
                let labelX = min(max(xC + 4, plotLeft), max(plotLeft, plotRight - w))
                if midY >= priceTop, midY <= priceAreaBottom {
                    ctx.draw(
                        Text(spreadText)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(spreadColor),
                        at: CGPoint(x: labelX, y: midY),
                        anchor: .leading
                    )
                }
            }

            // ---- 成交量副图 ----
            // 顶部留 2pt 与价格区分隔（原 4pt，上移一点让量带更贴近主图）
            let volTop = priceAreaBottom + 2
            // 底部留 11pt：量柱与时间轴日期拉开距离，避免贴字
            let volBottom = height - timeAxisHeight - 11
            let volHeight = max(8, volBottom - volTop)
            // 最新一根的量纳入基准（右缘量标注用）；平移/跳转历史时它在视口外、标注不画，也不撑量轴
            let volMax = max(visible.compactMap { $0.volume }.max() ?? 0,
                             end == bars.count ? (bars.last?.volume ?? 0) : 0)
            if volMax > 0 {
                for fraction in [1.0, 0.5] {
                    let y = volBottom - volHeight * CGFloat(fraction)
                    var fractionPath = Path()
                    fractionPath.move(to: CGPoint(x: axisWidth, y: y))
                    fractionPath.addLine(to: CGPoint(x: plotRight + rightInset, y: y))
                    ctx.stroke(fractionPath, with: .color(ChartPalette.grid(scheme)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    ctx.draw(
                        Text(ChartTool.formatVolume(volMax * fraction))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(ChartPalette.axisText(scheme)),
                        at: CGPoint(x: 4, y: y),
                        anchor: .leading
                    )
                }
                if candleWidth < 1 {
                    // 亚像素列聚合：每列取最大成交量画 1 点竖线，与蜡烛同色规则
                    var col = -1
                    var colX: CGFloat = 0
                    var colVol: Double = 0
                    var colColor = ChartPalette.up
                    func flushVolColumn() {
                        let h = volHeight * CGFloat(colVol / volMax)
                        ctx.fill(
                            Path(CGRect(x: colX - 0.5, y: volBottom - h, width: 1, height: h)),
                            with: .color(colColor)
                        )
                    }
                    for (i, bar) in visible.enumerated() {
                        guard let v = bar.volume, v > 0, let o = bar.open, let c = bar.close else { continue }
                        let x = xIndex(i)
                        if Int(x) != col {
                            if col >= 0 { flushVolColumn() }
                            col = Int(x)
                            colVol = 0
                        }
                        colX = x
                        colVol = max(colVol, v)
                        colColor = c >= o ? ChartPalette.up : ChartPalette.down
                    }
                    if col >= 0 { flushVolColumn() }
                } else {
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

                // ---- 右缘最新值：最新一根的收盘价（对应价格高度）与成交量（量条顶端高度），中性色 ----
                // 最新一根不在视口（平移/跳转历史）时不显示标注与指示线，避免标注指向视口外的数据；
                // 十字光标开启时隐藏静态标注，避免与光标读数叠在一处
                if !crosshairOn, end == bars.count, let last = bars.last, let c = last.close {
                    // 指示线：从视口最后一根中心连到标注文字左缘前 1pt（中性浅灰实线；跟随最新时即最新一根）
                    let lastX = xIndex(visible.count - 1)
                    var priceGuide = Path()
                    priceGuide.move(to: CGPoint(x: lastX, y: yPrice(c)))
                    priceGuide.addLine(to: CGPoint(x: guideEndX(ChartTool.formatPrice(c)), y: yPrice(c)))
                    ctx.stroke(priceGuide, with: .color(ChartPalette.axisText(scheme).opacity(0.5)),
                               style: StrokeStyle(lineWidth: 1))
                    ctx.draw(
                        Text(ChartTool.formatPrice(c))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(ChartPalette.axisText(scheme)),
                        at: CGPoint(x: width - 4, y: yPrice(c)),
                        anchor: .trailing
                    )
                    if let v = last.volume {
                        let y = volBottom - volHeight * CGFloat(v / volMax)
                        var volGuide = Path()
                        volGuide.move(to: CGPoint(x: lastX, y: y))
                        volGuide.addLine(to: CGPoint(x: guideEndX(ChartTool.formatVolume(v)), y: y))
                        ctx.stroke(volGuide, with: .color(ChartPalette.axisText(scheme).opacity(0.5)),
                                   style: StrokeStyle(lineWidth: 1))
                        ctx.draw(
                            Text(ChartTool.formatVolume(v))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundColor(ChartPalette.axisText(scheme)),
                            at: CGPoint(x: width - 4, y: y),
                            anchor: .trailing
                        )
                    }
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
                        .foregroundColor(ChartPalette.axisText(scheme)),
                    // 文字中心贴时间轴中线；再上移 7pt 随成交量柱底边一起抬升，保持量柱与日期的留白均衡
                    at: CGPoint(x: x, y: height - timeAxisHeight / 2 - 7),
                    anchor: .center
                )
            }

            // ---- 十字光标：单击切换显隐；垂直吸附最近根中心、水平吸附该根 OHLC 中最接近指针的一档；
            //      日期时间标在浮动盈亏行、价格对齐最新价样式，二者同源同一根 K 线（信息自洽）----
            if crosshairOn, let point = crosshairPoint {
                // 垂直吸附：指针 x 归到最近一根
                let raw = Int(round((point.x - plotLeft - candleWidth / 2) / candleWidth))
                let idx = min(max(0, raw), visible.count - 1)
                let snapX = xIndex(idx)
                let bar = visible[idx]

                // 水平吸附价格：默认显示该根收盘价；close 缺失时回落到该根 OHLC 中 y 最接近指针的一档
                let snapPrice = bar.close
                    ?? [bar.open, bar.high, bar.low]
                        .compactMap { $0 }
                        .min { abs(yPrice($0) - point.y) < abs(yPrice($1) - point.y) }
                let snapY = snapPrice.map { yPrice($0) }

                let crossColor = ChartPalette.axisText(scheme).opacity(0.8)
                var crossPath = Path()
                // 竖线顶部留出周期按钮（顶部居中、高 32 + padding）与光标的距离，避免压在按钮上
                let crossTopY: CGFloat = 40
                // 竖线贯穿价格区 + 成交量带，止于时间轴上缘
                crossPath.move(to: CGPoint(x: snapX, y: crossTopY))
                crossPath.addLine(to: CGPoint(x: snapX, y: height - timeAxisHeight))
                // 水平线从竖线起、连到价格文字左缘前（与最新价指示线同款，字到线留 1pt）
                if let price = snapPrice, let sy = snapY {
                    let priceText = ChartTool.formatPrice(price)
                    crossPath.move(to: CGPoint(x: snapX, y: sy))
                    crossPath.addLine(to: CGPoint(x: guideEndX(priceText), y: sy))
                }
                // 成交量水平线：从竖线起、连到成交量文字左缘前（与最新量指示线同款）
                if volMax > 0, let v = bar.volume, v > 0 {
                    let volumeText = ChartTool.formatVolume(v)
                    let vy = volBottom - volHeight * CGFloat(v / volMax)
                    crossPath.move(to: CGPoint(x: snapX, y: vy))
                    crossPath.addLine(to: CGPoint(x: guideEndX(volumeText), y: vy))
                }
                ctx.stroke(crossPath, with: .color(crossColor),
                           style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                // 日期时间 + 开高低收标签：无底色，仅文字（与浮动盈亏同一水平行 priceAreaBottom - 26），
                // 水平对齐竖线、靠边 clamp；OHLC 与日期同源同一根 K 线，缺失档位不占位
                Self.labelFormatter.dateFormat = "yyyy-MM-dd HH:mm"
                var timeText = Self.labelFormatter.string(
                    from: Date(timeIntervalSince1970: Double(bar.datetime) / 1000))
                var ohlcParts: [String] = []
                for (label, value) in [("开", bar.open), ("高", bar.high), ("低", bar.low), ("收", bar.close)] {
                    if let v = value { ohlcParts.append(label + " " + ChartTool.formatPrice(v)) }
                }
                if !ohlcParts.isEmpty { timeText += "  " + ohlcParts.joined(separator: "  ") }
                // 宽度按真实排版测量后居中到竖线：labelWidth 是 11 号轴标注的估算口径，
                // 用在 10 号信息行上偏宽两成多，会把文字推离竖线
                let infoText = Text(timeText)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundColor(ChartPalette.axisText(scheme))
                let timeW = ctx.resolve(infoText)
                    .measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude,
                                        height: CGFloat.greatestFiniteMagnitude)).width
                // 最右钳位再兜一次左界：窄窗口下文字比绘图区宽时，不能让标签越过左轴
                let tagX = min(max(plotLeft, snapX - timeW / 2), max(plotLeft, plotRight - timeW))
                ctx.draw(infoText, at: CGPoint(x: tagX, y: priceAreaBottom - 26), anchor: .leading)

                // 价格标签：样式对齐最新价（11 号等宽、轴色、右对齐 width-4、无背景），垂直对齐水平线
                if let price = snapPrice, let sy = snapY {
                    ctx.draw(
                        Text(ChartTool.formatPrice(price))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(ChartPalette.axisText(scheme)),
                        at: CGPoint(x: width - 4, y: sy),
                        anchor: .trailing
                    )
                }

                // 成交量标签：样式对齐价格标签（11 号等宽、轴色、右对齐、无背景），落在量条顶端高度
                if volMax > 0, let v = bar.volume, v > 0 {
                    let vy = volBottom - volHeight * CGFloat(v / volMax)
                    ctx.draw(
                        Text(ChartTool.formatVolume(v))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(ChartPalette.axisText(scheme)),
                        at: CGPoint(x: width - 4, y: vy),
                        anchor: .trailing
                    )
                }
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if let base = panBase {
                        // 横向拖动平移视口：拖左看历史、拖右回最新（与 server 回测图一致）
                        endOffset = min(max(0, base.offset - Int((value.location.x - base.x) / candleWidth)),
                                        maxEndOffset)
                    } else if abs(value.translation.width) > 6 {
                        panBase = (endOffset, value.location.x)
                    }
                }
                .onEnded { value in
                    // 按下图表即让图表获得键盘焦点，方向键才能移动光标
                    chartFocusRequest &+= 1
                    // 未越过 6px 平移阈值 → 纯单击。
                    // 命中失败标记则先弹确认（补单会真下单，不能误点即执行），
                    // 否则维持既有行为：切换十字光标显隐（三角形已改 hover 驱动）
                    if panBase == nil {
                        if let failed = hitTestFailedMark(at: value.location) {
                            pendingRetry = failed
                            return
                        }
                        crosshairOn.toggle()
                        // 开启时立即按点击位置显示光标，无需再动一下鼠标
                        crosshairPoint = crosshairOn ? value.location : nil
                        if !crosshairOn { crosshairAnchorIndex = nil }
                    }
                    panBase = nil
                }
        )
        // 失败标记点击确认：补单会真下单，先让用户看清是哪条信号、什么方向、什么原因。
        // 后端还会二次校验服务器当前方向是否仍一致，不一致会直接拒绝并回原因。
        .alert(
            "补做失败信号？",
            isPresented: Binding(
                get: { pendingRetry != nil },
                set: { if !$0 { pendingRetry = nil } }
            ),
            presenting: pendingRetry
        ) { signal in
            Button("取消", role: .cancel) { pendingRetry = nil }
            Button("确认补单") {
                pendingRetry = nil
                retry(signal)
            }
        } message: { signal in
            Text(retryMessage(signal))
        }
        .alert(
            "补单结果",
            isPresented: Binding(
                get: { retryNotice != nil },
                set: { if !$0 { retryNotice = nil } }
            )
        ) {
            Button("好") { retryNotice = nil }
        } message: {
            Text(retryNotice ?? "")
        }
    }

    private func retryMessage(_ signal: FailedSignalRecord) -> String {
        let direction = signal.isShort ? "空" : "多"
        let price = signal.price.map { ChartTool.formatPrice($0) } ?? "—"
        var lines = [
            "品种：\(ChartTool.variety(signal.symbol).uppercased())",
            "方向：\(direction) \(abs(signal.targetPosition)) 手（信号价 \(price)）",
        ]
        if signal.isApproximate {
            lines.append("该策略盘中即成交，图上位置为按收到时间近似。")
        }
        if !signal.error.isEmpty {
            lines.append("失败原因：\(signal.error)")
        }
        lines.append("补单按当前市场价成交，执行前会核对服务器当前方向是否仍一致。")
        return lines.joined(separator: "\n")
    }

    private func retry(_ signal: FailedSignalRecord) {
        // 补单必须落到一个具体账户上：由 AppState 按当前行情页类别（sim / live）取
        let accountID = appState.activeAccountID
        Task {
            if let error = await appState.retryFailedSignal(signal, accountID: accountID) {
                retryNotice = "补单失败：\(error)"
            } else {
                retryNotice = "补单已完成：\(ChartTool.variety(signal.symbol).uppercased()) "
                    + (signal.isShort ? "空" : "多") + " \(abs(signal.targetPosition)) 手"
            }
        }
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

    // ---- 左标注区缩放控件（+ / − 实心圆钮，价格区纵向居中）----

    private var zoomControls: some View {
        VStack(alignment: .center, spacing: 8) {
            ZoomCircleButton(isPlus: true, action: { setZoom(candleWidth + 2) })
            ZoomCircleButton(isPlus: false, action: { setZoom(candleWidth - 2) })
        }
        .frame(width: axisWidth, alignment: .center)
    }

    /// 缩放圆钮：实心淡底圆 + 几何线条符号，悬停提亮一档。
    /// 符号不用 +/− 字形——字体行框上下不对称会让符号视觉偏下，线条在 ZStack 里几何居中。
    private struct ZoomCircleButton: View {
        let isPlus: Bool
        let action: () -> Void
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                ZStack {
                    Circle().fill(ChartPalette.zoomButtonFill(scheme, hovering: hovering))
                    Rectangle()
                        .fill(ChartPalette.infoText(scheme))
                        .frame(width: 10, height: 1.5)
                    if isPlus {
                        Rectangle()
                            .fill(ChartPalette.infoText(scheme))
                            .frame(width: 1.5, height: 10)
                    }
                }
                .frame(width: 24, height: 24)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .pointerCursor()
        }
    }

    // ---- 入口行周期 / 全景 / 重置的控制入口（由页顶 entryRow 调用）----

    /// 成交量副图与周期控件解耦后，这些动作只改图区自身状态。

    /// 缩放级别写入：收敛到合法范围后生效并存档（跨启动记住用户调的缩放）
    private func setZoom(_ width: CGFloat) {
        candleWidth = min(maxCandleWidth, max(minCandleWidth, width))
        KlineBarDefaults.saveCandleWidth(candleWidth)
    }

    /// 全部根铺满蜡烛区
    private func fitAllBars() {
        let plotWidth = plotRightX - plotLeftX
        guard !klineStore.bars.isEmpty, plotWidth > 0 else { return }
        setZoom(plotWidth / CGFloat(klineStore.bars.count))
        endOffset = 0
    }

    /// 回默认缩放并跟随最新
    private func resetZoom() {
        setZoom(defaultCandleWidth)
        endOffset = 0
    }

    // ---- 视口跳转 ----

    /// 视口右端能左移的最大根数
    private var maxEndOffset: Int {
        max(0, klineStore.bars.count - visibleCount)
    }

    /// K 线右键菜单（照 server）：品种 / 策略 / 回到最新。
    /// 「品种」「策略」点击后复用页顶的对应弹层（锚在页顶按钮附近）；
    /// 「回到最新」视口回跟随最新，并清掉明细表选中与三角形 hover 态。
    private func makeChartContextMenu(_ point: CGPoint) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        // 菜单最小宽度：对齐 server 右键菜单的观感，避免条目短时菜单过窄
        menu.minimumWidth = 140
        menu.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        // 品种 / 策略：彩色图标与页顶入口按钮同源（品种=蓝、策略=青）
        let symbolItem = makeColoredMenuItem(
            "品种", symbol: "square.grid.2x2", tint: AppTheme.iconDashboard(scheme)
        ) { [onOpenSymbolPicker] in
            // 等右键菜单完全收起后再弹浮层，避免两层模态抢同一帧
            DispatchQueue.main.async { onOpenSymbolPicker?() }
        }
        menu.addItem(symbolItem)
        let strategyItem = makeColoredMenuItem(
            "策略", symbol: "wand.and.stars", tint: AppTheme.iconManual(scheme)
        ) { [onOpenStrategyPicker] in
            DispatchQueue.main.async { onOpenStrategyPicker?() }
        }
        menu.addItem(strategyItem)
        menu.addItem(.separator())
        let latest = makeColoredMenuItem(
            "回到最新", symbol: "arrow.right.to.line", tint: AppTheme.iconManual(scheme)
        ) { [onBackToLatest] in
            DispatchQueue.main.async {
                onBackToLatest?()
                resetView()
            }
        }
        menu.addItem(latest)
        return menu
    }

    /// 品种/周期切换后回跟随最新并清掉光标
    private func resetView() {
        endOffset = 0
        panBase = nil
        // 品种/周期切换后视口已换，清掉光标避免错位（鼠标重新移入再接管）
        crosshairKeyboardActive = false
        crosshairPoint = nil
        crosshairAnchorIndex = nil
    }

    /// 明细表单击跳转：目标根移到视口中央
    private func jump(to timeMs: Int64) {
        let bars = klineStore.bars
        guard let idx = Self.barIndex(ofTimeMs: timeMs, in: bars) else { return }
        let start = max(0, idx - visibleCount / 2)
        endOffset = max(0, bars.count - start - visibleCount)
    }

    /// timeMs 所在根的全局下标：最后一个 datetime <= timeMs 的位置，越界钳制到两端（跳转就近落位用）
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

    /// 交易连线端点映射：成交必须落在数据范围内（首根开盘 ≤ 成交 < 末根收盘）。
    /// 钳制版会把数据外的成交编造到数据边界，画出从视口边缘横穿的假连线，故连线端点用严格版
    private static func strictBarIndex(ofTimeMs ms: Int64, in bars: [KlineBar], durationSeconds: Int) -> Int? {
        guard let first = bars.first, let last = bars.last,
              ms >= first.datetime,
              ms < last.datetime + Int64(durationSeconds) * 1000
        else { return nil }
        return barIndex(ofTimeMs: ms, in: bars)
    }

    // ---- 数据切片 ----

    /// 当前品种相关的成交标记（模拟账户全部历史成交，按 K 线显示目标过滤：
    /// 实际合约精确匹配、主连按品种码）。缓存：marks(from:) 每条成交要解析两次
    /// 时间字符串，视图每次求值都重建代价高；只在成交集合或品种变化时重算（由 marksKey 驱动）。
    @State private var cachedMarks: [ChartTradeMark] = []
    private var marksKey: String {
        appState.activeTradeHistory.map(\.id).joined(separator: "|") + "#" + varietyCode
            + "@" + (klineContractSymbol ?? "") + "#" + appState.activeKlineKind
    }
    private var tradeMarks: [ChartTradeMark] { cachedMarks }
    private func refreshMarks() {
        cachedMarks = ChartTradeMark.marks(
            from: appState.activeTradeHistory, varietyCode: varietyCode,
            contractSymbol: klineContractSymbol
        )
    }

    /// 当前品种的持仓（真实持仓快照，不靠成交序列启发式）：本单三角形 / 开仓价线的数据源。
    /// 只取仍有手数、且带开仓价的持仓行；开仓时间从成交标记里配同合约同方向的最后一笔开仓。
    /// K 线看实际合约时只取该合约（与叠加层过滤一致），看主连时按品种码取全部合约。
    private var openPositions: [ChartPositionMark] {
        appState.activePositions.compactMap { pos in
            guard ChartTool.matchesKlineTarget(pos.symbol, varietyCode: varietyCode, contractSymbol: klineContractSymbol),
                  pos.volume > 0,
                  let openPrice = pos.openPrice
            else { return nil }
            let isLong = pos.direction == "多"
            let openMark = tradeMarks.last {
                $0.isOpen && $0.symbol == pos.symbol && $0.isLong == isLong
            }
            return ChartPositionMark(
                symbol: pos.symbol,
                isLong: isLong,
                openPrice: openPrice,
                openTimeMs: openMark?.timeMs
            )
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

/// 表格各段（过滤条 / 表头 / 统计栏）的实际高度，供表格整体高度封顶计算。
/// 不硬编码高度：字号或边距调整后仍能算准，表格不会多留或少留空白。
private struct TradeDetailSectionHeightKey: PreferenceKey {
    // 计算属性而非存储属性：存储的 static var 是共享可变状态，Swift 6 不允许
    static var defaultValue: [String: CGFloat] { [:] }
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 明细表整体自然所需高度（过滤条 + 间距 + 表格本体），供浮层容器定高。
/// 表格内部是 GeometryReader（贪婪），浮层若只给 maxHeight 会被撑满，故由表格上报所需高度。
struct TradeDetailNaturalHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 明细表内容所需宽度（各列宽之和 + 行左右内边距），供浮层容器定宽。
/// 客户端 8 列合计会超过 server 的固定 636，硬编码宽度会把右侧内边距挤没，
/// 故由表格按实际列宽上报，卡片跟着内容走。
struct TradeDetailNaturalWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 把自身高度以 key 上报，供 TradeDetailTable 计算表格总高
private extension View {
    func measuringSectionHeight(_ key: String) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: TradeDetailSectionHeightKey.self,
                    value: [key: proxy.size.height]
                )
            }
        )
    }
}

/// 表格行：类型 / 盈亏% 在装配时算好
struct TradeDetailRow {
    let trade: TradeRecord
    let typeText: String
    let isLong: Bool
    let profitPercent: Double?   // 平仓行：相对开仓价的价格变动率 × 方向（%）
}

struct TradeDetailTable: View {
    let trades: [TradeRecord]
    /// 表格限定显示的品种码（nil = 全部）
    let varietyCode: String?
    /// 日期范围（all/1y/30d/today/custom，口径同历史成交弹窗）与排序，由页面持有以便标题计数同步
    @Binding var dateRange: String
    @Binding var newestFirst: Bool
    /// 自定义区间的起止日期（北京时间日粒度，含起止当天）：由页面持有，切换浮层后仍保留
    @Binding var customStartDate: Date
    @Binding var customEndDate: Date
    /// 行单击回调：传跳转目标成交的毫秒时间与关联三角形的平仓成交 id（时间解析失败不回调），
    /// 行情图跳转定位 + 三角形 hover 态用
    var onRowClick: ((Int64, String?) -> Void)? = nil
    /// 点击表格空白取消选中：同步让图表回到跟随最新并清掉三角形 hover 态
    var onClearSelection: (() -> Void)? = nil
    /// 页面级点击表格外空白时递增，由外层驱动本表清除选中（对齐 server 的页面级 clearSelection）
    @Binding var clearSelectionToken: Int
    /// 来源显示格式化（详情弹窗用）：由页面注入，复用历史成交表的「策略｜1003」口径
    var sourceFormatter: ((String) -> String)? = nil

    // 单击选中的行及其开平关联行（跳图反馈；跳转状态由图表侧持有）
    @State private var selectedId: String?
    @State private var relatedSelectedId: String?
    // 双击行 → 成交详情弹窗
    @State private var detailTrade: TradeRecord?
    // 行点击判定：单击延迟到双击窗口之后派发，双击命中则取消，避免跳图与弹窗同时触发
    @State private var pendingSingleTap: DispatchWorkItem?
    @State private var lastTapTradeId: String?
    @State private var lastTapTime: TimeInterval = 0
    /// 「自定义区间」日期选择 popover 显隐
    @State private var showCustomRangePicker = false
    @Environment(\.colorScheme) private var scheme

    // 列宽：按当前数据内容自适应（同历史成交表口径），最后一列 nil = 吃掉剩余宽度。
    // 宽度下限保证表头完整显示；中文按双字符宽估算，避免截断。
    /// 列宽按传入的显示行算一次即可；由 body 统一计算避免每行重复触发 O(N²)
    private func columns(for displayRows: [TradeDetailRow]) -> [(title: String, width: CGFloat?)] {
        func width(_ title: String, min minWidth: CGFloat) -> CGFloat {
            var maxUnits = textUnits(title)
            for row in displayRows {
                maxUnits = max(maxUnits, textUnits(cellText(for: title, row: row)))
            }
            return max(minWidth, CGFloat(maxUnits) * 8 + 16)
        }
        return [
            ("策略", width("策略", min: 70)),
            ("合约", width("合约", min: 60)),
            ("类型", width("类型", min: 44)),
            ("日期", width("日期", min: 84)),
            ("时间", width("时间", min: 88)),
            ("价格", width("价格", min: 56)),
            ("盈亏", width("盈亏", min: 56)),
            ("盈亏%", width("盈亏%", min: 56)),
            ("", nil),   // 吃掉剩余宽度
        ]
    }

    /// 字符显示宽度：中文/全角按 2 个单位，ASCII 按 1 个
    private func textUnits(_ text: String) -> Int {
        var total = 0
        for scalar in text.unicodeScalars {
            total += scalar.value > 127 ? 2 : 1
        }
        return total
    }

    var body: some View {
        // 显示行与列宽每次 body 求值只算一次：rows 的 FIFO 装配与 columns 的 8×N 统计
        // 都是 O(N)，此前被 body 内多次访问和逐行 columns 放大成 O(N²)
        let displayRows = rows
        let displayColumns = columns(for: displayRows)
        return GeometryReader { proxy in
            // 外层 GeometryReader 的高度在 ScrollViewReader 闭包里会被同名 proxy 遮蔽，先取出来
            let availableHeight = proxy.size.height
            // 过滤条与表格间距：比「入口行 → 过滤条」再松一档，让表格整体下移
            VStack(alignment: .leading, spacing: 16) {
                // 过滤条在表格容器之外：日期切片 + 最新在前，不属于表格本体
                filterBar.measuringSectionHeight("filter")
                // 表格本体：表头 + 数据行 + 统计，圆角背景只包这一块。
                // 高度自适应内容，上限是页面给到的可用高度：行多则滚动，行少不留大片空白
                VStack(alignment: .leading, spacing: 0) {
                    headerRow(displayColumns).measuringSectionHeight("header")
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 0) {
                                if displayRows.isEmpty {
                                    emptyRow
                                } else {
                                    ForEach(displayRows, id: \.trade.id) { row in
                                        dataRow(row, columns: displayColumns)
                                            .id(row.trade.id)
                                    }
                                }
                            }
                        }
                        // 打开表、数据变化或切换排序/日期范围时滚到最新一端（照 server signalTablePanel）：
                        // 默认「最新在后」滚到底，切到「最新在前」滚到顶
                        .onAppear { scrollToNewest(proxy: proxy, rows: displayRows) }
                        .onChange(of: scrollKey(for: displayRows)) { _, _ in
                            scrollToNewest(proxy: proxy, rows: displayRows)
                        }
                        // 表格高度首帧后还会按内容收放一次（浮层自然高度异步上报），
                        // 视口变高后原偏移量会离开底部，需要再滚一次
                        .onChange(of: tableHeight(available: availableHeight, rows: displayRows)) { _, _ in
                            scrollToNewest(proxy: proxy, rows: displayRows)
                        }
                    }
                    summaryBar(displayRows).measuringSectionHeight("summary")
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: tableHeight(available: availableHeight, rows: displayRows), alignment: .topLeading)
                .background(ChartPalette.background(scheme))
                .contentShape(Rectangle())
                .onTapGesture { clearSelection() }
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // 浮层按内容定高：上报自然高度（过滤条 + 间距 + 表格本体），封顶交给外层
        .preference(key: TradeDetailNaturalHeightKey.self, value: naturalHeight(rows: displayRows))
        // 同时上报内容所需宽度：各列宽之和 + 行左右内边距 12×2。
        // 末列是 nil（吃掉剩余宽度），不计入——表格最窄也要能放下这 8 列。
        .preference(key: TradeDetailNaturalWidthKey.self,
                    value: displayColumns.compactMap(\.width).reduce(0, +) + 24)
        .onPreferenceChange(TradeDetailSectionHeightKey.self) { sectionHeights = $0 }
        .onChange(of: clearSelectionToken) { _, _ in clearSelection() }
        .sheet(item: $detailTrade) { trade in
            tradeDetailSheet(trade)
        }
    }

    // ---- 高度自适应：内容高度封顶到可用高度 ----

    /// 滚到最新记录所在端：排序默认「最新在后」时最新行在表尾（滚到底），
    /// 切到「最新在前」时在表头（滚到顶）。无行不动。
    private func scrollToNewest(proxy: ScrollViewProxy, rows displayRows: [TradeDetailRow]) {
        guard let target = newestFirst ? displayRows.first : displayRows.last else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(target.trade.id, anchor: newestFirst ? .top : .bottom)
        }
    }

    /// 触发重滚的键：行集合变化（新成交 / 过滤条件）或切换排序时改变
    private var customRangeKey: String {
        guard dateRange == "custom" else { return dateRange }
        return "custom/\(ChartTool.beijingDay(customStartDate))/\(ChartTool.beijingDay(customEndDate))"
    }

    private func scrollKey(for displayRows: [TradeDetailRow]) -> String {
        "\(displayRows.count)|\(displayRows.first?.trade.id ?? "")|\(displayRows.last?.trade.id ?? "")|\(newestFirst)|\(customRangeKey)"
    }

    private let rowHeight: CGFloat = 34
    /// 空数据时数据区保留的行数：只留表头会塌成一条窄框，留 3 行放下空态提示
    private let emptyRowCount = 3
    /// 过滤条 / 表头 / 统计栏的实际高度（量测得到，字号或边距调整后不会算偏）
    @State private var sectionHeights: [String: CGFloat] = [:]

    /// 表格总高 = 表头 + 数据区 + 统计；上限为过滤条之外的可用高度
    private func tableHeight(available: CGFloat, rows displayRows: [TradeDetailRow]) -> CGFloat {
        let filterHeight = sectionHeights["filter"] ?? 32
        let headerHeight = sectionHeights["header"] ?? 30
        let summaryHeight = displayRows.isEmpty ? 0 : (sectionHeights["summary"] ?? 33)
        let rowCount = displayRows.isEmpty ? emptyRowCount : displayRows.count
        let contentHeight = headerHeight + CGFloat(rowCount) * rowHeight + summaryHeight
        let cap = max(headerHeight, available - filterHeight - 16)   // 16 = 过滤条与表格间距
        return min(contentHeight, cap)
    }

    /// 按内容算出的自然高度（不封顶），供浮层容器按内容定高。
    /// VStack 的 spacing 16 + 过滤条 + 表格本体；行多时浮层自己封顶，表格内部再滚动。
    private func naturalHeight(rows displayRows: [TradeDetailRow]) -> CGFloat {
        let filterHeight = sectionHeights["filter"] ?? 32
        let headerHeight = sectionHeights["header"] ?? 30
        let summaryHeight = displayRows.isEmpty ? 0 : (sectionHeights["summary"] ?? 33)
        let rowCount = displayRows.isEmpty ? emptyRowCount : displayRows.count
        return 16 + filterHeight + headerHeight + CGFloat(rowCount) * rowHeight + summaryHeight
    }

    /// 无数据时的空态行：占满保留的 3 行高度，居中提示
    private var emptyRow: some View {
        Text("暂无成交记录")
            .font(.system(size: 12))
            .foregroundColor(ChartPalette.dimText(scheme))
            .frame(maxWidth: .infinity)
            .frame(height: CGFloat(emptyRowCount) * rowHeight)
    }

    /// 底部统计：与历史成交弹窗同口径，基于当前过滤后的行；无数据时不显示
    @ViewBuilder
    private func summaryBar(_ displayRows: [TradeDetailRow]) -> some View {
        let displayTrades = displayRows.map { $0.trade }
        if !displayTrades.isEmpty {
            let totalVol = displayTrades.reduce(0) { $0 + $1.volume }
            let openVol = displayTrades.filter { $0.offsetText == "开仓" }.reduce(0) { $0 + $1.volume }
            let closeVol = displayTrades.filter { $0.offsetText != "开仓" }.reduce(0) { $0 + $1.volume }
            let closeProfits = displayTrades.compactMap { $0.realizedProfit }
            let totalRealized = closeProfits.reduce(0, +)
            VStack(spacing: 0) {
                Rectangle().fill(ChartPalette.separator(scheme)).frame(height: 1)
                HStack(spacing: 2) {
                    Text("共 \(displayTrades.count) 笔成交 · 累计 \(totalVol) 手（开仓 \(openVol) 手 / 平仓 \(closeVol) 手）")
                        .font(.system(size: 12))
                        .foregroundColor(ChartPalette.dimText(scheme))
                    if !closeProfits.isEmpty {
                        Text(" · 平仓盈亏合计: \(ChartTool.formatSigned(totalRealized))")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(totalRealized >= 0 ? ChartPalette.up : ChartPalette.down)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
    }

    // ---- 过滤条：日期切片 + 最新在前（与历史成交弹窗同口径）----

    /// 过滤条与周期档位同款药丸、无底色，直接融进页面背景（隔离于表格圆角底）
    private var filterBar: some View {
        HStack(spacing: 2) {
            // 自定义区间单独渲染：popover 锚定在按钮附近，点按只弹窗不改档，
            // 确定后才切到 custom，取消（或点弹窗外部）回到之前的档位选择
            ChartPill(title: "自定义区间", isSelected: dateRange == "custom") {
                showCustomRangePicker = true
            }
            .popover(isPresented: $showCustomRangePicker, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                CustomRangePickerSheet(
                    startDate: $customStartDate,
                    endDate: $customEndDate,
                    onConfirm: { dateRange = "custom" }
                )
            }
            ForEach([("all", "全部日期"), ("1y", "1 年"), ("30d", "30天"), ("today", "今日")], id: \.0) { key, title in
                ChartPill(title: title, isSelected: dateRange == key) {
                    dateRange = key
                }
            }
            Spacer(minLength: 0)
            // 文案即当前排序状态：默认「最新在后」不带选中态，只有切到「最新在前」才淡底
            ChartPill(title: newestFirst ? "最新在前" : "最新在后", isSelected: newestFirst) {
                newestFirst.toggle()
            }
        }
    }

    // ---- 行点击：单击跳图（延迟到双击判定后），双击看详情 ----

    /// 按后端 FIFO 配对字段找关联行：平仓行 open_time ↔ 开仓行 trade_time，同合约、开平相反。
    /// 后端不存开平两侧关联 id；多笔开仓合并成一笔平仓时 open_time 指向队首开仓，
    /// 一笔开仓被分次平仓则可能关联多条平仓行，故返回全部匹配行。
    private func relatedTradeIds(for trade: TradeRecord, in trades: [TradeRecord]) -> [String] {
        let isOpen = trade.offsetText.contains("开")
        if isOpen {
            return trades.filter {
                $0.offsetText != "开仓" && $0.symbol == trade.symbol && $0.openTime == trade.tradeTime
            }.map(\.id)
        }
        guard !trade.openTime.isEmpty else { return [] }
        return trades.filter {
            $0.offsetText.contains("开") && $0.symbol == trade.symbol && $0.tradeTime == trade.openTime
        }.map(\.id)
    }

    /// 单击行的三角形 id：历史三角形以平仓行 trade_id 为标识，
    /// 所以点开仓行时取它关联的第一条平仓行，点平仓行时取自身。
    private func lineId(for trade: TradeRecord, relatedIds: [String]) -> String? {
        if trade.offsetText.contains("开") { return relatedIds.first }
        return trade.openTime.isEmpty ? nil : trade.id
    }

    /// 单一手势里自行判定：300ms 内同一行第二次点击为双击，否则延迟派发单击跳图。
    /// 不用两个 onTapGesture(count:) 叠加，避免二者回调顺序不确定导致跳图与弹窗同发。
    private func handleTap(_ trade: TradeRecord) {
        let now = Date.timeIntervalSinceReferenceDate
        let isDouble = trade.id == lastTapTradeId && now - lastTapTime < 0.3
        lastTapTradeId = trade.id
        lastTapTime = now

        pendingSingleTap?.cancel()
        if isDouble {
            pendingSingleTap = nil
            selectedId = trade.id
            relatedSelectedId = nil
            detailTrade = trade
            return
        }

        let work = DispatchWorkItem {
            pendingSingleTap = nil
            // 再点已选中的行 → 取消选中（清双行高亮与三角形 hover 态），双击仍在 300ms 窗口内优先弹详情
            if selectedId == trade.id {
                clearSelection()
                return
            }
            let related = relatedTradeIds(for: trade, in: trades)
            selectedId = trade.id
            relatedSelectedId = related.first
            // 历史三角形锚在平仓行：点开仓行时跳到其关联平仓根，保证三角形两端落在视口内并显示 hover 态
            let target = trade.offsetText.contains("开")
                ? trades.first(where: { $0.id == related.first }) ?? trade
                : trade
            if let timeMs = ChartTool.parseTradeTime(target.tradeTime) {
                onRowClick?(timeMs, lineId(for: trade, relatedIds: related))
            }
        }
        pendingSingleTap = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// 点击表格空白：取消待派发的单击、清掉选中高亮，并同步让图表回到跟随最新
    private func clearSelection() {
        guard pendingSingleTap != nil || selectedId != nil || relatedSelectedId != nil else { return }
        pendingSingleTap?.cancel()
        pendingSingleTap = nil
        selectedId = nil
        relatedSelectedId = nil
        onClearSelection?()
    }

    /// 成交详情弹窗：字段与账户信息页「成交明细」一致，自包含不依赖外部 helper
    private func tradeDetailSheet(_ trade: TradeRecord) -> some View {
        let variety = ChartTool.variety(trade.symbol).uppercased()
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("成交明细")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(ChartPalette.infoText(scheme))
                Spacer()
                Button("关闭") { detailTrade = nil }
                    .buttonStyle(.plain)
                    .foregroundColor(ChartPalette.infoText(scheme))
            }
            VStack(spacing: 10) {
                detailRow("合约代码", trade.symbol, highlighted: true)
                detailRow("交易品种", variety)
                detailRow("买卖方向", trade.directionText)
                detailRow("开平性质", trade.offsetText)
                detailRow("成交价格", ChartTool.detailPrice(trade.price))
                detailRow("成交手数", "\(trade.volume) 手")
                if trade.offsetText != "开仓", let profit = trade.realizedProfit {
                    detailRow("平仓盈亏", ChartTool.detailSigned(profit))
                }
                if let commission = trade.commission {
                    detailRow("手续费", ChartTool.detailMoney(commission))
                }
                detailRow("来源策略", sourceFormatter?(trade.source) ?? trade.source)
                detailRow("成交时间", trade.tradeTime)
                if !trade.id.isEmpty { detailRow("成交编号", trade.id) }
                if !trade.orderId.isEmpty { detailRow("委托编号", trade.orderId) }
            }
            .padding(14)
            .background(ChartPalette.background(scheme).opacity(0.6))
            .cornerRadius(12)
        }
        .padding(20)
        .frame(width: 380)
    }

    private func detailRow(_ label: String, _ value: String, highlighted: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(ChartPalette.dimText(scheme))
                .frame(width: 72, alignment: .leading)
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: highlighted ? .semibold : .regular))
                .foregroundColor(highlighted ? ChartPalette.infoText(scheme) : ChartPalette.infoText(scheme))
                .lineLimit(1)
        }
    }

    // ---- 数据装配：类型 / 盈亏%（FIFO 配对）----

    private var rows: [TradeDetailRow] {
        let filtered = trades.filter { target in
            guard let varietyCode else { return true }
            return ChartTool.variety(target.symbol) == varietyCode
                && ChartTool.isTrade(
                    target.tradeTime,
                    inRange: dateRange,
                    customStartDay: ChartTool.beijingDay(customStartDate),
                    customEndDay: ChartTool.beijingDay(customEndDate)
                )
        }
        // FIFO 开仓价池：平仓行的盈亏% 用队首开仓价算（部分平仓共享同一笔开仓）
        var pools: [Bool: [Double]] = [true: [], false: []]   // isLong -> 开仓价队列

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
            result.append(
                TradeDetailRow(
                    trade: trade,
                    typeText: type.text,
                    isLong: type.isLong,
                    profitPercent: percent
                )
            )
        }
        return newestFirst ? Array(result.reversed()) : result
    }

    // ---- 视图 ----

    /// 单元格文本（列宽自适应统计用，需与 dataRow 各列渲染口径一致）
    private func cellText(for title: String, row: TradeDetailRow) -> String {
        switch title {
        case "策略": return sourceFormatter?(row.trade.source) ?? row.trade.source
        case "合约": return row.trade.symbol
        case "类型": return row.typeText
        case "日期": return ChartTool.splitTradeTime(row.trade.tradeTime).date
        case "时间": return ChartTool.splitTradeTime(row.trade.tradeTime).time
        case "价格": return priceText(row.trade.price)
        case "盈亏": return row.trade.realizedProfit.map(ChartTool.formatProfit) ?? ""
        case "盈亏%": return row.profitPercent.map { String(format: "%+.2f%%", $0) } ?? ""
        default: return ""
        }
    }

    private func headerRow(_ displayColumns: [(title: String, width: CGFloat?)]) -> some View {
        HStack(spacing: 0) {
            ForEach(displayColumns, id: \.title) { column in
                Text(column.title)
                    .font(.system(size: 12))
                    .foregroundColor(ChartPalette.infoText(scheme))
                    .frame(width: column.width, alignment: .leading)
                if column.width == nil { Spacer(minLength: 0) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        // 铺满外层 minWidth 给出的视口宽，末列占位区才有与其他列一致的表头底色
        .frame(maxWidth: .infinity)
        .background(ChartPalette.headerFill(scheme))
    }

    private func dataRow(_ row: TradeDetailRow, columns displayColumns: [(title: String, width: CGFloat?)]) -> some View {
        HStack(spacing: 0) {
            ForEach(displayColumns, id: \.title) { column in
                cellView(column.title, row: row)
                    .frame(width: column.width, alignment: .leading)
                if column.width == nil { Spacer(minLength: 0) }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: rowHeight)
        // 铺满视口宽：末列占位区与数据列共享同一行底色（配 body 内 GeometryReader 的 minWidth）
        .frame(maxWidth: .infinity)
        .background(ChartPalette.rowFill(scheme, selected: row.trade.id == selectedId || row.trade.id == relatedSelectedId))
        .contentShape(Rectangle())
        .onTapGesture { handleTap(row.trade) }
    }

    @ViewBuilder
    private func cellView(_ title: String, row: TradeDetailRow) -> some View {
        switch title {
        case "策略": textCell(sourceFormatter?(row.trade.source) ?? row.trade.source)
        case "合约": textCell(row.trade.symbol)
        case "类型": typeCell(row.typeText, isLong: row.isLong)
        case "日期": textCell(ChartTool.splitTradeTime(row.trade.tradeTime).date)
        case "时间": textCell(ChartTool.splitTradeTime(row.trade.tradeTime).time)
        case "价格": textCell(priceText(row.trade.price))
        case "盈亏": profitCell(row.trade.realizedProfit)
        case "盈亏%": percentCell(row.profitPercent)
        default: EmptyView()
        }
    }

    private func priceText(_ price: Double?) -> String {
        price.map { String(format: "%.0f", $0) } ?? ""
    }

    private func textCell(_ text: String, color: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: 12).monospacedDigit())
            .foregroundColor(color ?? ChartPalette.dimText(scheme))
            .lineLimit(1)
    }

    private func typeCell(_ text: String, isLong: Bool) -> some View {
        Text(text)
            .font(.system(size: 12).monospacedDigit())
            .foregroundColor(isLong ? ChartPalette.up : ChartPalette.down)
    }

    private func profitCell(_ profit: Double?) -> some View {
        let color = profit.map { $0 >= 0 ? ChartPalette.up : ChartPalette.down } ?? ChartPalette.dimText(scheme)
        return Text(profit.map(ChartTool.formatProfit) ?? "")
            .font(.system(size: 12).monospacedDigit())
            .foregroundColor(color)
    }

    private func percentCell(_ percent: Double?) -> some View {
        let color = percent.map { $0 >= 0 ? ChartPalette.up : ChartPalette.down } ?? ChartPalette.dimText(scheme)
        return Text(percent.map { String(format: "%+.2f%%", $0) } ?? "")
            .font(.system(size: 12).monospacedDigit())
            .foregroundColor(color)
    }
}

// MARK: - 行情品种选择弹层（参数化：选中回调由行情区接管）

/// 成交明细「自定义区间」日期选择弹窗：选起止日期后确定，按北京时间日粒度过滤（含起止当天）
private struct CustomRangePickerSheet: View {
    @Binding var startDate: Date
    @Binding var endDate: Date
    let onConfirm: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 10) {
            Text("自定义区间")
                .font(AppTheme.bodyFont.weight(.semibold))
                .foregroundColor(HUDTheme.foreground(scheme == .dark))

            HStack(spacing: 6) {
                VStack(spacing: 3) {
                    Text("起始")
                        .font(AppTheme.dimFont)
                        .foregroundColor(AppTheme.dim(scheme))
                    DatePicker("", selection: $startDate, displayedComponents: .date)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                }
                Text("至")
                    .font(AppTheme.dimFont)
                    .foregroundColor(AppTheme.dim(scheme))
                    .padding(.vertical, 16)
                VStack(spacing: 3) {
                    Text("结束")
                        .font(AppTheme.dimFont)
                        .foregroundColor(AppTheme.dim(scheme))
                    DatePicker("", selection: $endDate, displayedComponents: .date)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                }
            }

            HStack {
                Button("取消") { dismiss() }
                    .foregroundColor(HUDTheme.mutedForeground(scheme == .dark))
                Spacer()
                Button("确定") {
                    // 选反时自动交换，避免区间为空
                    if endDate < startDate {
                        let tmp = startDate
                        startDate = endDate
                        endDate = tmp
                    }
                    onConfirm()
                    dismiss()
                }
                .foregroundColor(HUDTheme.foreground(scheme == .dark))
            }
        }
        .padding(14)
        .frame(width: 320)
    }
}

/// 收集品种弹窗下部说明文字的实际高度（卡片据此算固定高度，翻转与列表上限才准）
private struct KlineSymbolNoteHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct KlineSymbolPickerOverlay: View {
    let symbols: [String]
    let selected: String
    /// 品种按钮在页面坐标系里的 frame，弹层锚定到它下方
    let anchor: CGRect
    /// 品种显示文案（代码｜中文名），由调用方接 AppState
    let labelFor: (String) -> String
    /// 弹窗下部说明（原快速开始第 6 步问号内容：模拟账户范围 + 可选品种数量）
    let note: String
    let onSelect: (String) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var filter: SymbolFilter = .all
    /// 当前过滤器下的品种胶囊列表实际高度：卡片据此收缩底边，避免底部留白
    @State private var listHeight: CGFloat = 0
    /// 「全部品种」那一档的列表高度：翻转 / 顶边以它为准，切换过滤器只收缩底边
    @State private var maxListHeight: CGFloat = 0
    /// 下部说明文字的实际高度（含与列表的 12pt 间距）
    @State private var noteHeight: CGFloat = 0

    private static let cardWidth: CGFloat = 640
    /// 卡片非列表部分的固定高度：上下内边距 40 + 顶栏 30 + 两处间距 24 + 分隔线 1
    private static let cardChromeHeight: CGFloat = 95
    /// 卡片距视口左 / 右 / 下边缘的最小留白
    private static let edgeInset: CGFloat = 16
    /// 卡片与品种按钮的竖直间距
    private static let anchorGap: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            // anchor 是 .global 坐标，换算到弹层（overlay）本地坐标
            let local = CGRect(
                x: anchor.minX - proxy.frame(in: .global).minX,
                y: anchor.minY - proxy.frame(in: .global).minY,
                width: anchor.width,
                height: anchor.height
            )
            let chrome = Self.cardChromeHeight + (noteHeight > 0 ? noteHeight + 12 : 0)
            let layout = Self.overlayLayout(
                size: proxy.size, anchor: local, measuredMaxListHeight: maxListHeight, chromeHeight: chrome
            )
            // 翻转态的顶边要跟着卡片实际高度走（底边固定贴锚点上缘）；
            // 列表高度未量到时先按「全部品种」那一档算，避免首帧闪一下居中位置
            let effectiveListHeight = listHeight > 0 ? listHeight : maxListHeight
            let cardTop = Self.cardTopInset(
                layout: layout, listHeight: effectiveListHeight, chromeHeight: chrome
            )

            ZStack(alignment: .topLeading) {
                // 全透明遮罩拦截点击并点空白收起（用 Button 而不是 onTapGesture：遮罩盖在 ScrollView 上，
                // 手势会被滚动视图吞掉）
                PopupScrimButton(onClose: onClose)

                symbolPickerDialog(maxListHeight: layout.maxList)
                    .padding(.leading, layout.cardLeft)
                    .padding(.top, cardTop)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .transition(.opacity)
    }

    /// 弹层几何量：卡片顶边、列表上限、卡片左边、是否向上翻转（翻转时底边对齐）。
    /// 竖直与 server SymbolPickerOverlay.overlayLayout 同口径；横向按按钮所在半区决定展开方向。
    private static func overlayLayout(
        size: CGSize, anchor: CGRect, measuredMaxListHeight: CGFloat, chromeHeight: CGFloat
    ) -> (topInset: CGFloat, maxList: CGFloat, cardLeft: CGFloat, flipsUp: Bool) {
        let edge = Self.edgeInset
        let cardLeft = PopupAnchorLayout.left(
            anchor: anchor, cardWidth: Self.cardWidth, viewportWidth: size.width, edge: edge
        )

        if !anchor.isEmpty {
            // 竖直：优先挂锚点下方；下方装不下整张卡片且上方空间更大、
            // 也放得下至少一行列表时，翻到锚点上方（像系统右键菜单）
            let minCard = 31 + chromeHeight
            let belowSpace = size.height - edge - (anchor.maxY + Self.anchorGap)
            let aboveSpace = anchor.minY - Self.anchorGap - edge
            let maxListTotal = max(size.height - edge * 2 - chromeHeight, 31)
            let cardNeeded = min(max(measuredMaxListHeight, 31), maxListTotal) + chromeHeight
            if belowSpace < cardNeeded && aboveSpace > belowSpace && aboveSpace >= minCard {
                let maxList = max(aboveSpace - chromeHeight, 31)
                return (anchor.minY - Self.anchorGap, maxList, cardLeft, true)
            }

            // 不翻转：卡片贴着锚点下方弹，列表高度 = 锚点以下到视口底部的剩余空间
            let ceiling = max(size.height - edge - chromeHeight - 31, 24)
            let topInset = min(max(anchor.maxY + Self.anchorGap, 24), ceiling)
            let maxList = max(size.height - topInset - edge - chromeHeight, 120)
            return (topInset, maxList, cardLeft, false)
        }

        // 没量到按钮位置：退回居中——列表上限 = 窗口高度扣掉遮罩边距与卡片固定部分
        let maxList = max(size.height - 48 - chromeHeight, 120)
        let tallest = min(max(measuredMaxListHeight, 31), maxList)
        let topInset = max((size.height - (tallest + chromeHeight)) / 2, 24)
        return (topInset, maxList, cardLeft, false)
    }

    /// 弹层实际渲染高度：翻转态要按卡片实际高度把顶边顶到锚点上方贴边
    private static func cardTopInset(
        layout: (topInset: CGFloat, maxList: CGFloat, cardLeft: CGFloat, flipsUp: Bool),
        listHeight: CGFloat,
        chromeHeight: CGFloat
    ) -> CGFloat {
        guard layout.flipsUp else { return layout.topInset }
        let cardHeight = min(max(listHeight, 31), layout.maxList) + chromeHeight
        return max(layout.topInset - cardHeight, Self.edgeInset)
    }

    private var filtered: [String] {
        symbols.filter { filter.matches($0) }
    }

    /// 双卡片叠放：幽灵卡片始终按全部品种排版，只用来量出最高一档的列表高度；
    /// 真卡片按自己这一档收缩，品种少的过滤器底边随之抬升，不留空行。
    private func symbolPickerDialog(maxListHeight: CGFloat) -> some View {
        let ghostHeight = min(max(self.maxListHeight, 31), maxListHeight)
        let cardHeight = min(max(self.listHeight, 31), maxListHeight)
        return ZStack(alignment: .top) {
            symbolPickerCard(
                symbols: symbols,
                listHeight: ghostHeight,
                onMeasure: { self.maxListHeight = $0 }
            )
            .opacity(0)
            .allowsHitTesting(false)

            symbolPickerCard(
                symbols: filtered,
                listHeight: cardHeight,
                onMeasure: { self.listHeight = $0 }
            )
        }
        .frame(width: Self.cardWidth)
        .onPreferenceChange(KlineSymbolNoteHeightKey.self) { noteHeight = $0 }
    }

    /// 一张品种选择卡片；listHeight 是列表区高度，onMeasure 回传列表内容的真实高度。
    /// 卡片外观画在这里而不是外层容器上，否则会按幽灵卡片的高度铺满整块。
    private func symbolPickerCard(
        symbols: [String],
        listHeight: CGFloat,
        onMeasure: @escaping (CGFloat) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ForEach(SymbolFilter.allCases) { f in
                    let isOn = filter == f
                    Button {
                        filter = f
                    } label: {
                        Text("\(f.title) \(f.count(in: self.symbols))")
                            .font(.system(size: 12).weight(isOn ? .semibold : .regular))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 30)
                            // 选中态与 hover 同款：淡底 + 描边 + 常规字色，不用实心主色
                            .foregroundColor(AppTheme.ink(scheme))
                            .background(isOn ? AppTheme.sidebarHover(scheme) : Color.clear)
                            .overlay(
                                RoundedRectangle(cornerRadius: 15)
                                    .stroke(isOn ? AppTheme.dim(scheme) : AppTheme.hairline(scheme), lineWidth: 1)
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
                symbolCapsules(symbols)
                    // 量的是换行后的真实内容高度，用它决定列表区高度
                    .background(GeometryReader { proxy in
                        Color.clear.preference(
                            key: SymbolListHeightKey.self,
                            value: proxy.size.height
                        )
                    })
            }
            // 弹层按内容的理想高度收缩，而 ScrollView 的理想高度极小，
            // 因此必须给出确定高度；上限由遮罩层按窗口可用高度算出来
            .frame(height: listHeight)
            .onPreferenceChange(SymbolListHeightKey.self) { onMeasure($0) }

            // 弹窗下部说明（原快速开始第 6 步问号内容）
            if !note.isEmpty {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.dim(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: KlineSymbolNoteHeightKey.self, value: proxy.size.height)
                    })
            }
        }
        .padding(20)
        .hudPopupCardBackground(cornerRadius: 14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 24, y: 10)
        // 卡片整块吃掉点击：否则点在标题、留白处会穿透到遮罩被当成「点空白」
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture {}
    }

    /// 品种胶囊网格（单选）：点哪颗就选中并关闭弹层
    private func symbolCapsules(_ symbols: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 10) {
                ForEach(symbols, id: \.self) { symbol in
                    SymbolCapsule(
                        label: labelFor(symbol),
                        // selected 可能是主连/实际合约，与裸码列表按品种码归一后比较
                        isOn: Binding(
                            get: { ChartTool.variety(selected) == ChartTool.variety(symbol) },
                            set: { _ in onSelect(symbol); onClose() }
                        )
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if symbols.isEmpty {
                Text(self.symbols.isEmpty ? "品种库为空" : "该分类下暂无可选品种")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.dim(scheme))
            }
        }
    }
}

/// 收集策略弹层卡片实际高度（弹层据此判断是否需要翻转到按钮上方）
private struct StrategyCardHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 交易策略选择弹层（锚定到页顶策略按钮）：可选策略胶囊 + 仓位乘数调整。
/// 带全透明遮罩（只拦点击、不压暗），点弹层外空白收起。
struct StrategyPickerOverlay: View {
    let anchor: CGRect
    let strategies: [StrategyInfo]
    let selectedStrategy: String
    let strategyHint: String
    /// 策略获取失败的错误详情（空串 = 没失败）：另起一行红字显示在「获取策略失败：」下方
    let strategyError: String
    let multiplier: Int
    let multiplierHint: String
    let multiplierError: Bool
    let onSelectStrategy: (String) -> Void
    let onMultiplierChange: (Int) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var cardHeight: CGFloat = 0

    private static let cardWidth: CGFloat = 460
    private static let edgeInset: CGFloat = 16
    private static let anchorGap: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            let local = CGRect(
                x: anchor.minX - proxy.frame(in: .global).minX,
                y: anchor.minY - proxy.frame(in: .global).minY,
                width: anchor.width,
                height: anchor.height
            )
            let layout = Self.overlayLayout(size: proxy.size, anchor: local, cardHeight: cardHeight)

            ZStack(alignment: .topLeading) {
                PopupScrimButton(onClose: onClose)

                card
                    .frame(width: Self.cardWidth, alignment: .leading)
                    .background(GeometryReader { geo in
                        Color.clear.preference(key: StrategyCardHeightKey.self, value: geo.size.height)
                    })
                    .padding(.leading, layout.cardLeft)
                    .padding(.top, layout.top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onPreferenceChange(StrategyCardHeightKey.self) { cardHeight = $0 }
        }
        .transition(.opacity)
    }

    /// 锚定几何量：横向按按钮所在半区决定展开方向（左半区向右展开、右半区向左展开）并钳回视口；
    /// 竖直优先挂锚点下方，下方放不下且上方空间更大时翻到锚点上方。
    private static func overlayLayout(
        size: CGSize, anchor: CGRect, cardHeight: CGFloat
    ) -> (top: CGFloat, cardLeft: CGFloat) {
        let edge = Self.edgeInset
        let height = max(cardHeight, 0)
        let cardLeft = PopupAnchorLayout.left(
            anchor: anchor, cardWidth: Self.cardWidth, viewportWidth: size.width, edge: edge
        )

        guard !anchor.isEmpty else {
            return (max((size.height - height) / 2, edge), cardLeft)
        }

        let belowTop = anchor.maxY + Self.anchorGap
        let belowSpace = size.height - edge - belowTop
        let aboveSpace = anchor.minY - Self.anchorGap - edge
        if height > 0, height > belowSpace, aboveSpace > belowSpace, aboveSpace >= height {
            let top = max(anchor.minY - Self.anchorGap - height, edge)
            return (top, cardLeft)
        }
        let top = min(max(belowTop, edge), max(edge, size.height - edge - max(height, 1)))
        return (top, cardLeft)
    }

    private var card: some View {
        // 与账户信息弹窗同款：不要标题行，直接铺内容，点弹层外空白 / Esc 关闭
        VStack(alignment: .leading, spacing: 12) {
            strategyList

            HairlineDivider()

            multiplierRow

            Text(Self.multiplierHelpText)
                .font(.system(size: 12))
                .foregroundColor(AppTheme.dim(scheme))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .hudPopupCardBackground(cornerRadius: 14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 24, y: 10)
        // 卡片整块吃掉点击：否则点在留白处会穿透到遮罩被当成「点空白」
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture {}
        .onExitCommand { onClose() }
    }

    /// 仓位乘数说明（原「快速开始」第 8 步问号里的内容，0.8.30 移到这里常驻展示）
    private static let multiplierHelpText =
        "仓位乘数决定实际下单手数：实际手数 = 单位数 × 乘数，单位数初始为 1，乘数最小为 1。\n\n"
        + "乘数在保存后对之后的新信号生效，不影响已持有的仓位。"

    /// 可选策略胶囊（单选）：点选即切换当前账户策略，不关闭弹层
    private var strategyList: some View {
        VStack(alignment: .leading, spacing: 6) {
            if strategies.isEmpty {
                if !strategyError.isEmpty {
                    ErrorHintText(title: "获取策略失败：", detail: strategyError)
                } else {
                    Text(strategyHint.isEmpty ? "尚未获取策略" : strategyHint)
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.dim(scheme))
                }
            } else {
                FlowLayout(spacing: 10) {
                    ForEach(strategies) { strategy in
                        SymbolCapsule(
                            label: strategy.name,
                            isOn: Binding(
                                get: { selectedStrategy == strategy.id },
                                set: { isOn in
                                    onSelectStrategy(isOn ? strategy.id : "")
                                }
                            )
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !strategyHint.isEmpty {
                    Text(strategyHint)
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.dim(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !strategyError.isEmpty {
                    ErrorHintText(title: "获取策略失败：", detail: strategyError)
                }
            }
        }
    }

    /// 仓位乘数：标签 + 左减右加步进框，改值即保存（与第 8 步同口径，最小 1）。
    /// 保存结果（已保存 / 失败原因）另起一行显示在步进框下方，不再跟在步进框后面。
    private var multiplierRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("仓位乘数")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.dim(scheme))
                multiplierStepper
                Spacer(minLength: 0)
            }
            if !multiplierHint.isEmpty {
                Text(multiplierHint)
                    .font(.system(size: 12))
                    .foregroundColor(multiplierError ? AppTheme.danger(scheme) : AppTheme.success(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var multiplierStepper: some View {
        HStack(spacing: 0) {
            multiplierStepButton("−", delta: -1)
            Text("\(max(1, multiplier))")
                .font(AppTheme.dimFont)
                .foregroundColor(AppTheme.ink(scheme))
                .frame(width: 36)
                .multilineTextAlignment(.center)
            multiplierStepButton("+", delta: 1)
        }
        .frame(height: 30)
        .background(AppTheme.inputBg(scheme))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
    }

    private func multiplierStepButton(_ title: String, delta: Int) -> some View {
        Button {
            onMultiplierChange(max(1, multiplier + delta))
        } label: {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(AppTheme.ink(scheme))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }
}
