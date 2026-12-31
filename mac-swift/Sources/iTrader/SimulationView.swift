import SwiftUI
import AppKit
import CoreGraphics

/// 行情品种按钮的屏幕坐标（.global），供品种弹层锚定到按钮下方。
/// 用 global 而非命名坐标系：弹层 overlay 不在页面命名坐标系内，读命名坐标会恒为 .zero。
private struct KlinePickerAnchorKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        // PillStrip 的 dragLayer 会再渲染一份 content（未布局，frame 为 .zero），
        // 若这份零值覆盖真实按钮坐标，弹层会落到窗口左上角。忽略零值副本。
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 交易策略按钮的屏幕坐标（.global），供策略弹层锚定到按钮下方。
private struct StrategyPickerAnchorKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        // PillStrip 的 dragLayer 会再渲染一份未布局副本（frame 为 .zero），忽略零值
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 「账户信息」入口胶囊的屏幕坐标（.global），供对应弹窗锚定到按钮下方。
/// 一个键按项 id 收集多份坐标：弹窗定位时按自己的按钮取，避免再开一套 PreferenceKey。
private struct EntryCapsuleAnchorKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        // PillStrip 的 dragLayer 会再渲染一份未布局副本（frame 为 .zero），忽略零值
        for (id, frame) in nextValue() where frame != .zero { value[id] = frame }
    }
}

/// 快速开始第 1 步「点这里」链接的屏幕坐标（.global），供注册 / 下载浮层锚定到链接下方。
private struct DownloadLinkAnchorKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        // PillStrip 的 dragLayer 会再渲染一份未布局副本（frame 为 .zero），忽略零值
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 注册 / 下载浮层卡片内容的自然高度（链接行折行后的高度），浮层据此收缩底边。
private struct DownloadLinksContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 「快速开始」弹窗内容自然高度（ScrollView 内容少时不撑满整屏，按此收缩）
private struct StartContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 「快速开始」弹窗内容的自然宽度（不受卡片宽度约束量出来的）：卡片宽度按它自适应
private struct StartIdealWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 「当日委托」弹窗内容自然高度：内容少时按内容收缩，不把卡片撑到锚定上限
private struct OrdersContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 「账户信息」弹窗内容自然高度：内容少时按内容收缩，不把卡片撑到锚定上限
private struct AccountContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 「账户信息」弹窗内容的自然宽度（幽灵副本量出，不含卡片内边距）：卡片宽度按它自适应
private struct AccountIdealWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 「成交明细」入口胶囊的屏幕坐标（.global），供明细浮层锚定到按钮下方（照 server signalTablePanel）。
private struct TradeDetailAnchorKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        // PillStrip 的 dragLayer 会再渲染一份未布局副本（frame 为 .zero），忽略零值
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 页顶入口「⋯」按钮的屏幕坐标（.global），供当日委托浮层锚定到按钮下方。
private struct EntryMoreAnchorKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        // PillStrip 的 dragLayer 会再渲染一份未布局副本（frame 为 .zero），忽略零值
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 页顶入口行「⋯」浮层：锚定在「⋯」按钮下方，放「统计分析 / 当日委托」两项。
/// 带全透明遮罩（同所有弹窗，只拦点击、不压暗），点浮层外空白收起。
struct EntryMoreOverlay: View {
    let anchor: CGRect
    let onStats: () -> Void
    let onOrders: () -> Void
    let onClose: () -> Void
    /// 卡片在窗口坐标系里的矩形上报（窗口级「点窗外收起」监视器用）
    var onCardRect: ((CGRect) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme

    private static let cardWidth: CGFloat = 200
    private static let gap: CGFloat = 6
    private static let edge: CGFloat = 16

    var body: some View {
        GeometryReader { proxy in
            let layout = popupLayout(in: proxy)
            ZStack(alignment: .topLeading) {
                // 遮罩顶边让出入口行，避免挡住「⋯」按钮本身（与 WinUI EntryMoreScrim 同口径）
                PopupScrimButton(onClose: onClose)
                    .padding(.top, layout.top)

                card
                    .padding(.leading, layout.left)
                    .padding(.top, layout.top)
                    .zIndex(10)
            }
        }
    }

    private func popupLayout(in proxy: GeometryProxy) -> (left: CGFloat, top: CGFloat) {
        let g = proxy.frame(in: .global)
        let local = CGRect(x: anchor.minX - g.minX, y: anchor.minY - g.minY,
                           width: anchor.width, height: anchor.height)
        let left = PopupAnchorLayout.left(
            anchor: local, cardWidth: Self.cardWidth, viewportWidth: proxy.size.width, edge: Self.edge
        )
        guard !local.isEmpty else {
            // 首帧锚点还没上报：水平居中兜底
            return (left, Self.edge + 44)
        }
        return (left, local.maxY + Self.gap)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 2) {
            EntryMoreRow(title: "统计分析", symbol: "chart.bar.xaxis",
                         tint: AppTheme.iconLog(scheme), action: onStats)
            EntryMoreRow(title: "当日委托", symbol: "list.bullet.rectangle",
                         tint: AppTheme.iconManual(scheme), action: onOrders)
        }
        .padding(10)
        .frame(width: Self.cardWidth, alignment: .leading)
        .hudPopupCardBackground(cornerRadius: 14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 18, y: 6)
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture {}
        .background(
            Group {
                if let onCardRect {
                    WindowRectReporter(onRect: onCardRect).allowsHitTesting(false)
                }
            }
        )
    }
}

/// 「⋯」浮层里的一行菜单项：彩色图标 + 文字，悬停浅底（对齐顶栏 MoreMenuRow）。
private struct EntryMoreRow: View {
    let title: String
    let symbol: String
    let tint: Color
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(tint)
                    .frame(width: 14)
                Text(title)
                    .font(AppTheme.bodyFont)
                    .foregroundColor(AppTheme.ink(scheme))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(hovering ? AppTheme.pearl(scheme) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerCursor()
    }
}

/// 上报自身在窗口坐标系（左下原点，与 NSEvent.locationInWindow 同源）里的矩形。
/// 成交明细浮层的「点窗外收起」用它判断点击落在卡片 / 入口按钮内还是外。
/// hitTest 返回 nil，不参与命中，不影响下层控件。
struct WindowRectReporter: NSViewRepresentable {
    let onRect: (CGRect) -> Void

    func makeNSView(context: Context) -> ReporterView {
        let view = ReporterView()
        view.onRect = onRect
        return view
    }

    func updateNSView(_ view: ReporterView, context: Context) {
        view.onRect = onRect
        view.report()
    }

    final class ReporterView: NSView {
        var onRect: ((CGRect) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            report()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        func report() {
            guard window != nil else { return }
            onRect?(convert(bounds, to: nil))
        }
    }
}

/// 成交明细浮层的窗口级「点窗外收起」监视器。
/// 浮层挂在页面 overlay 里，覆盖不到顶栏 / 入口行空白 / 状态栏；
/// 用 NSEvent 本地监视器监听全窗口左键按下，点在卡片与「成交明细」按钮之外就收起浮层，
/// 事件照常放行（不吞），下层按钮点击不受影响。
@MainActor
final class TradeDetailClickMonitor: @unchecked Sendable {
    /// 浮层卡片在窗口坐标系里的矩形（由 WindowRectReporter 实时上报）
    var cardRect: CGRect = .zero
    /// 「成交明细」入口按钮在窗口坐标系里的矩形：点它不算窗外（按钮自己 toggle 浮层）
    var buttonRect: CGRect = .zero
    var onOutsideClick: (() -> Void)?
    private var token: Any?
    private weak var window: NSWindow?

    func install(in window: NSWindow) {
        guard token == nil else { return }
        self.window = window
        token = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let w = self.window, event.window === w else { return }
                // 矩形还没上报（首帧）：不误关
                guard self.cardRect != .zero else { return }
                let point = event.locationInWindow
                if self.cardRect.contains(point) || self.buttonRect.contains(point) { return }
                if TopBarNavRectStore.shared.contains(point) { return }
                self.onOutsideClick?()
            }
            return event
        }
    }

    func uninstall() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}

/// 顶栏导航胶囊（模拟 / 实盘）的窗口矩形注册表：点它们不算「窗外」——
/// 切页后浮层状态要保留（存在 App 级 popupState 里），切走再切回弹窗还在。
/// 用引用类型而不是 @State：导航坐标只在布局时上报，不需要触发重算。
@MainActor
final class TopBarNavRectStore {
    static let shared = TopBarNavRectStore()
    /// 按导航项 id（route.rawValue）索引的窗口矩形
    var rects: [String: CGRect] = [:]

    func contains(_ point: CGPoint) -> Bool {
        rects.values.contains { $0.contains(point) }
    }
}

// MARK: - 页顶入口工具条（隐形三区：项可拖动重排，布局存 UserDefaults）

/// 页顶入口行的可拖项：入口胶囊 + 「成交明细」+ 周期组 + 全景/重置。
/// 整行所有按钮都能拖动、都能记住顺序（rawValue 直接落 JSON，新增项由 sanitized 补齐）。
enum EntryBarItem: String, CaseIterable, Codable, Identifiable {
    case detail, period, fitAll, reset, start, symbol, strategy, showTrade, oldContract, account, more

    var id: String { rawValue }

    var title: String {
        switch self {
        case .detail: return "成交明细"
        case .period: return "周期"
        case .fitAll: return "全景"
        case .reset: return "重置"
        case .start: return "快速开始"
        case .symbol: return "行情品种"
        case .strategy: return "交易策略"
        case .showTrade: return "显示交易"
        case .oldContract: return "非主力合约"
        case .account: return "账户信息"
        case .more: return "更多"
        }
    }

    /// 入口胶囊的彩色图标：复用顶栏药丸那套 12 号 SF Symbol + 色板槽位（每项一个辨识色）。
    /// 周期档位组是分段选择，保持纯文字无图标（对齐 server）；全景 / 重置带图标。
    var systemImage: String? {
        switch self {
        case .detail: return "list.bullet.rectangle"
        case .period: return nil
        case .fitAll: return "arrow.up.left.and.arrow.down.right"
        case .reset: return "arrow.counterclockwise"
        case .start: return "play.circle"
        // 品种图标与底部状态栏保持一致（square.grid.2x2）
        case .symbol: return "square.grid.2x2"
        // 策略图标同样沿用底部状态栏的策略图标（wand.and.stars）
        case .strategy: return "wand.and.stars"
        case .showTrade: return "eye"
        // 与服务端「非主力合约」同一枚图标（square.2.layers.3d）
        case .oldContract: return "square.2.layers.3d"
        case .account: return "person.crop.circle"
        case .more: return "ellipsis"
        }
    }

    func tint(_ s: ColorScheme) -> Color {
        switch self {
        case .detail: return AppTheme.iconDesign(s)
        case .period: return AppTheme.primary(s)
        // 全景 / 重置配色对齐 server：全景=青、重置=靛
        case .fitAll: return AppTheme.iconManual(s)
        case .reset: return AppTheme.iconDesign(s)
        case .start: return AppTheme.iconSim(s)
        case .symbol: return AppTheme.iconDashboard(s)
        // 策略图标配色与底部状态栏一致（手动青）
        case .strategy: return AppTheme.iconManual(s)
        case .showTrade: return AppTheme.iconManual(s)
        case .oldContract: return AppTheme.iconManual(s)
        case .account: return AppTheme.iconLive(s)
        // 「⋯」只有图标，配色对齐顶栏「⋯」（dim 中性色）
        case .more: return AppTheme.dim(s)
        }
    }

    /// 默认分区：左「成交明细 / 行情品种 / 交易策略 / 账户信息 / ⋯」，中「周期」，右「快速开始 / 全景 / 重置 / 显示交易 / 非主力合约」。
    /// 「历史成交」自 0.8.25 起移入「⋯」浮层并更名「统计分析」，不再是入口行可拖项。
    static let defaultLead: [EntryBarItem] = [.detail, .symbol, .strategy, .account, .more]
    static let defaultCenter: [EntryBarItem] = [.period]
    static let defaultTrailing: [EntryBarItem] = [.start, .fitAll, .reset, .showTrade, .oldContract]

    static var defaultArrangement: (order: [EntryBarItem], leadEnd: Int, centerEnd: Int) {
        (defaultLead + defaultCenter + defaultTrailing,
         defaultLead.count, defaultLead.count + defaultCenter.count)
    }

    /// 去重 + 补缺失：旧档缺项追加到尾部；「非主力合约」是 0.8.19 新增项，
    /// 紧跟「显示交易」之后补入（之后仍可正常拖动重排）。
    static func sanitized(_ order: [EntryBarItem], allowed: [EntryBarItem] = allCases) -> [EntryBarItem] {
        var seen = Set<EntryBarItem>()
        var clean = order.filter { allowed.contains($0) && seen.insert($0).inserted }
        for item in allowed where !seen.contains(item) {
            if item == .oldContract, let anchor = clean.firstIndex(of: .showTrade) {
                clean.insert(item, at: anchor + 1)
            } else {
                clean.append(item)
            }
        }
        return clean
    }
}

/// 页顶入口行三区顺序仓库：照顶栏 TopBarOrderStore（一份全局序 + 两个分界）。
@MainActor
final class EntryBarOrderStore: ObservableObject {
    @Published private(set) var order: [EntryBarItem]
    @Published private(set) var leadEnd: Int
    @Published private(set) var centerEnd: Int

    private let defaults: UserDefaults
    /// v10：左=成交明细/行情品种/交易策略/账户信息/⋯，中=周期，右=快速开始/全景/重置/显示交易。
    /// 旧档里的「faq」由 sanitized 丢弃（0.8.6 常见问题入口移到顶栏）；
    /// 旧档里的「trades」由 sanitized 丢弃（0.8.25 历史成交移入「⋯」浮层并更名「统计分析」）；
    /// v10 新增「strategy」入口项（品种与策略按钮分开）。
    private let storageKey: String
    private let allowed: [EntryBarItem]

    static let shared = EntryBarOrderStore()
    /// 实盘页独立顺序存档：与模拟页同一套入口行
    @MainActor static let live = EntryBarOrderStore(
        storageKey: "live.entryOrder.v3"
    )

    init(defaults: UserDefaults = .standard,
         storageKey: String = "sim.entryOrder.v10",
         allowed: [EntryBarItem] = EntryBarItem.allCases) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.allowed = allowed
        let restored: (order: [EntryBarItem], leadEnd: Int, centerEnd: Int)
        var seeded = false
        if let data = defaults.data(forKey: storageKey),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            let order = EntryBarItem.sanitized(snapshot.order, allowed: allowed)
            restored = (order, snapshot.lead, snapshot.center)
        } else {
            let lead = EntryBarItem.defaultLead.filter(allowed.contains)
            let center = EntryBarItem.defaultCenter.filter(allowed.contains)
            let trailing = EntryBarItem.defaultTrailing.filter(allowed.contains)
            restored = (lead + center + trailing, lead.count, lead.count + center.count)
            seeded = true
        }
        let clean = EntryBarItem.sanitized(restored.order, allowed: allowed)
        var lead = min(max(restored.leadEnd, 0), clean.count)
        var center = min(max(restored.centerEnd, lead), clean.count)
        // 0.8.19 新增「非主力合约」项：旧存档缺该项时 sanitized 把它插在「显示交易」
        // 之后；若插入点在分区内，分界同步右移，让它留在原分区里紧邻「显示交易」。
        if clean != restored.order, !restored.order.contains(.oldContract),
           let t = clean.firstIndex(of: .showTrade), t + 1 < clean.count,
           clean[t + 1] == .oldContract {
            let insertAt = t + 1
            if insertAt <= lead {
                lead += 1
                center += 1
            } else if insertAt <= center {
                center += 1
            }
            lead = min(max(lead, 0), clean.count)
            center = min(max(center, lead), clean.count)
        }
        order = clean
        leadEnd = lead
        centerEnd = center
        // 首次播种 / 旧档补齐或分界被钳正后写回，后续启动按新快照读取
        if seeded || clean != restored.order || lead != restored.leadEnd || center != restored.centerEnd {
            save()
        }
    }

    func zoneItems(_ zone: ToolbarZone) -> [EntryBarItem] {
        switch zone {
        case .lead: return Array(order.prefix(leadEnd))
        case .center: return Array(order.dropFirst(leadEnd).prefix(centerEnd - leadEnd))
        case .trailing: return Array(order.dropFirst(centerEnd))
        }
    }

    /// 把 item 落到目标区可见项的第 visibleIndex 位（与 TopBarOrderStore.move 同逻辑）。
    func move(_ item: EntryBarItem, to zone: ToolbarZone, visibleIndex: Int, visibleZone: [EntryBarItem]) {
        let anchors = visibleZone.filter { $0 != item }
        guard let oldPos = order.firstIndex(of: item) else { return }
        var next = order
        next.remove(at: oldPos)
        var lead = leadEnd - (oldPos < leadEnd ? 1 : 0)
        var center = centerEnd - (oldPos < centerEnd ? 1 : 0)

        let insertAt: Int
        if visibleIndex < anchors.count, let pos = next.firstIndex(of: anchors[visibleIndex]) {
            insertAt = pos
        } else if let last = anchors.last, let pos = next.firstIndex(of: last) {
            insertAt = pos + 1
        } else {
            switch zone {
            case .lead: insertAt = lead
            case .center: insertAt = center
            case .trailing: insertAt = next.count
            }
        }

        switch zone {
        case .lead: lead += 1; center += 1
        case .center: center += 1
        case .trailing: break
        }
        next.insert(item, at: min(insertAt, next.count))

        guard next != order || lead != leadEnd || center != centerEnd else { return }
        order = next
        leadEnd = lead
        centerEnd = center
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Snapshot(order: order, lead: leadEnd, center: centerEnd))
        else { return }
        defaults.set(data, forKey: storageKey)
    }

    private struct Snapshot: Codable {
        var order: [EntryBarItem]
        var lead: Int
        var center: Int

        private enum CodingKeys: String, CodingKey { case order, lead, center }

        init(order: [EntryBarItem], lead: Int, center: Int) {
            self.order = order
            self.lead = lead
            self.center = center
        }

        /// 容错解码：未知 rawValue（0.8.6 起移出模拟页的「faq」）直接丢弃，
        /// 分界按原序里仍保留下来的项数重算——否则旧档会整块解码失败、丢掉用户拖动顺序。
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let raw = try c.decode([String].self, forKey: .order)
            let rawLead = try c.decode(Int.self, forKey: .lead)
            let rawCenter = try c.decode(Int.self, forKey: .center)
            let kept = raw.compactMap(EntryBarItem.init(rawValue:))
            let keptLead = raw.prefix(max(0, rawLead)).compactMap(EntryBarItem.init(rawValue:)).count
            let keptCenter = raw.prefix(max(0, rawCenter)).compactMap(EntryBarItem.init(rawValue:)).count
            order = kept
            lead = min(max(keptLead, 0), kept.count)
            center = min(max(keptCenter, lead), kept.count)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(order, forKey: .order)
            try c.encode(lead, forKey: .lead)
            try c.encode(center, forKey: .center)
        }
    }

    /// v5 旧档结构：只有六个入口胶囊项。
    private struct LegacySnapshot: Codable {
        var order: [EntryBarItem]
        var lead: Int
        var center: Int
    }
}

/// 当前打开的入口弹窗（页顶胶囊对应各类；一次只开一个）。
/// 成交明细不走这里：它做成贴按钮下方弹出的浮层（带全透明遮罩、无标题行）。
/// 当日委托入口在当前页面打开，由页顶入口行「⋯」按钮的浮层进入（SimDialog.more）。
enum SimDialog: String, Identifiable {
    case start, account, trades, orders
    var id: String { rawValue }

    var title: String {
        switch self {
        case .start: return "快速开始"
        case .account: return "账户信息"
        case .trades: return "统计分析"
        case .orders: return "当日委托"
        }
    }

    /// 对应的页顶入口项：有值说明这个弹窗锚定到该按钮下方弹出，nil 则居中
    var entryItem: EntryBarItem? {
        switch self {
        case .start: return .start
        case .account: return .account
        // 当日委托从入口行「⋯」浮层进入，弹窗也锚定到「⋯」按钮下方
        case .orders: return .more
        case .trades: return nil
        }
    }
}

/// 行情页的弹窗状态（按页面类别 sim / live 各自独立，仅内存、不落盘）。
/// 切页会销毁并重建 SimulationView 的 @State，弹窗开着切去另一页再切回来要还在，
/// 所以把「开着哪个入口弹窗」「成交明细浮层开没开 + 日期/排序筛选」提到 App 级持有。
@MainActor
final class SimPagePopupState: ObservableObject {
    /// 当前打开的入口弹窗（快速开始 / 账户信息 / 历史成交），nil 表示都关着
    @Published var dialog: SimDialog?
    /// 页顶入口行「⋯」浮层显隐（放统计分析 / 当日委托入口）
    @Published var showEntryMore = false
    /// 成交明细浮层显隐
    @Published var showTradeDetail = false
    /// 明细表日期范围（all/1y/30d/today/custom）与排序
    @Published var detailDateRange = "all"
    @Published var detailNewestFirst = false
    /// 明细表自定义区间起止日期（北京时间日粒度）
    @Published var detailCustomStartDate: Date = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
    @Published var detailCustomEndDate: Date = Date()

    /// 模拟页与实盘页各自一份：在模拟页开着明细切到实盘，实盘页的明细默认关着
    static let sim = SimPagePopupState()
    static let live = SimPagePopupState()

    static func forKind(_ kind: RecordKind) -> SimPagePopupState {
        kind == .live ? live : sim
    }
}

/// 行情页（模拟交易 / 实盘交易共用）：主体是实时行情（K 线 + 逐笔明细），快速开始 /
/// 账户信息 / 历史成交模块收进弹窗，由页顶入口胶囊打开（常见问题入口在顶栏）。
/// kind 决定账户类别：行情叠加层、持仓合约跟随、弹窗内容与入口项都按它分派。
struct SimulationView: View {
    let kind: RecordKind
    @EnvironmentObject var appState: AppState
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var entryBarOrder: EntryBarOrderStore
    /// 弹窗状态（按 kind 各自独立，App 级持有，切页重建后仍保留）
    @ObservedObject private var popupState: SimPagePopupState

    init(kind: RecordKind = .sim) {
        self.kind = kind
        _entryBarOrder = ObservedObject(wrappedValue: kind == .live ? EntryBarOrderStore.live : EntryBarOrderStore.shared)
        _popupState = ObservedObject(wrappedValue: SimPagePopupState.forKind(kind))
    }

    /// 当前打开的入口弹窗（读写 App 级 popupState，切页重建后仍保留）
    private var dialog: SimDialog? {
        get { popupState.dialog }
        nonmutating set { popupState.dialog = newValue }
    }
    /// 成交标记显隐：与 K 线图共用偏好键，入口工具条开关即时生效
    @AppStorage("kline.showTradeMarks") private var showTradeMarks: Bool = true
    /// 非主力合约叠加显隐（换月后旧合约 K 线底层淡色显示 1 个月）：与 K 线图共用偏好键，默认开
    @AppStorage("kline.showOldContract") private var showOldContract: Bool = true

    // 表单
    @State private var phone = ""
    @State private var password = ""
    @State private var passwordVisible = false
    /// 眼睛按钮取回的已存明文：按此值回填时不算用户修改，避免失焦重复提交密码
    @State private var revealedPassword = ""
    /// 上一次从后端回填的账号：只有输入框未被编辑时才跟随 accounts 刷新，避免冲掉正在输入的内容
    @State private var lastAccountPhone = ""
    /// 第 2 步自动保存的结果提示（成功 / 失败），空串不显示
    @State private var accountHint = ""
    @State private var accountHasError = false
    @FocusState private var passwordFocused: Bool
    // 已存模拟账户 => 后端不回传密码，但会返回「已设置」与长度，用于按真实长度绘制掩码圆点
    @State private var hasStoredPassword = false
    @State private var storedPasswordLength = 0
    // 品种单选（服务器品种；已订阅但不在服务器列表的品种保留显示）
    @State private var selectedSymbol = ""
    @State private var keptSymbols: [String] = []
    // 交易策略单选（服务器策略目录）
    @State private var selectedStrategy = ""
    // 仓位乘数：默认 1；最小 1（仓位管理不可关闭；仅策略弹层里调整与保存）
    @State private var lotMultiplier = "1"
    // 乘数保存结果提示（策略弹层里展示，说明文字常驻弹层）
    @State private var multiplierHint = ""
    @State private var multiplierHintError = false
    /// 乘数保存请求在途：此时不让 accounts 刷新回填，避免刚点出来的值被旧值盖掉
    @State private var multiplierSaving = false
    // 测试连接进行中（按钮置灰）
    @State private var testing = false
    // 第 3 步 Token 申请记录弹窗 + 申请中的回执（快速开始弹窗不展示 Token 状态）
    @State private var tokenRequesting = false
    /// Token 申请记录弹窗开关（第 3 步「点这里」打开；审批状态只在这个弹窗里看）
    @State private var showTokenRecords = false
    // 第 1 步注册 / 下载浮层（官网注册地址 + 手机端 / App Store / Windows 三个链接）：
    // 锚定在「点这里」链接下方弹出，带全透明遮罩、无标题行（对齐快速开始弹窗）
    @State private var showDownloadLinks = false
    /// 第 1 步「点这里」链接的屏幕坐标（由 preference 上报），供下载浮层锚定到链接下方
    @State private var downloadLinkAnchor: CGRect = .zero
    /// 下载浮层卡片内容的自然高度：链接行折行时卡片随之加高，不留大片空白
    @State private var downloadContentHeight: CGFloat = 0
    /// 账户信息弹窗里「测试连接」的结果：就地显示，不再叠 alert
    @State private var testHint = ""
    @State private var testHintError = false
    // 弹窗（对应 Qt QMessageBox）
    @State private var alert: ActiveAlert?
    // 明细表单击 → K 线图跳转并让对应三角形显示 hover 态（seq 让同一行重复点击也能再次触发）
    @State private var chartJumpRequest: ChartJumpRequest?
    @State private var chartJumpSeq = 0
    /// 页面级点击表格外空白 → 递增该 token 让明细表清除选中（照 server 的页面级 clearSelection）
    @State private var clearSelectionToken = 0
    // 明细表日期范围与排序（读写 App 级 popupState，切页重建后仍保留）
    private var detailDateRange: String {
        get { popupState.detailDateRange }
        nonmutating set { popupState.detailDateRange = newValue }
    }
    private var detailNewestFirst: Bool {
        get { popupState.detailNewestFirst }
        nonmutating set { popupState.detailNewestFirst = newValue }
    }
    /// 明细表自定义区间起止日期（北京时间日粒度）：默认近一年到今日，与 server 信号页同口径
    private var detailCustomStartDate: Date {
        get { popupState.detailCustomStartDate }
        nonmutating set { popupState.detailCustomStartDate = newValue }
    }
    private var detailCustomEndDate: Date {
        get { popupState.detailCustomEndDate }
        nonmutating set { popupState.detailCustomEndDate = newValue }
    }

    /// 明细表按内容算出的自然高度，浮层据此定高（避免表格内部的 GeometryReader 把卡片撑满）
    @State private var detailNaturalHeight: CGFloat = 260
    /// 明细表按内容算出的自然宽度，浮层据此定宽（客户端 8 列会比 server 基准 636 宽）
    @State private var detailNaturalWidth: CGFloat = 0
    /// 成交明细浮层显隐（读写 App 级 popupState，切页重建后仍保留）
    private var showTradeDetail: Bool {
        get { popupState.showTradeDetail }
        nonmutating set { popupState.showTradeDetail = newValue }
    }
    /// 「成交明细」按钮的屏幕坐标（由 preference 上报），供浮层锚定到按钮下方
    @State private var tradeDetailAnchor: CGRect = .zero
    /// 成交明细浮层的窗口级点外收起监视器（浮层开着时安装，关闭即卸）
    @State private var tradeDetailClickMonitor = TradeDetailClickMonitor()

    @State private var showKlineSymbolPicker = false
    /// 交易策略弹层显隐（锚定到页顶策略按钮）
    @State private var showStrategyPicker = false
    /// 页顶入口行「⋯」浮层显隐与按钮锚点（锚定按钮下方弹出）
    @State private var entryMoreAnchor: CGRect = .zero
    @State private var entryMoreHover = false
    /// 「⋯」浮层显隐（读写 App 级 popupState，切页重建后仍保留）
    private var showEntryMore: Bool {
        get { popupState.showEntryMore }
        nonmutating set { popupState.showEntryMore = newValue }
    }
    /// 入口「⋯」浮层的窗口级点外收起监视器（浮层开着时安装，关闭即卸）
    @State private var entryMoreClickMonitor = TradeDetailClickMonitor()
    /// 品种按钮悬停淡底（与入口胶囊同款 hover 反馈）
    @State private var symbolHover = false
    /// 策略按钮悬停淡底
    @State private var strategyHover = false
    /// 品种按钮在页面坐标系里的 frame（由 preference 上报），供弹层锚定到按钮附近
    @State private var klinePickerAnchor: CGRect = .zero
    /// 策略按钮在页面坐标系里的 frame（由 preference 上报），供策略弹层锚定到按钮附近
    @State private var strategyPickerAnchor: CGRect = .zero
    /// 需要锚定弹出的入口胶囊（账户信息）的屏幕坐标，按 EntryBarItem.rawValue 索引
    @State private var entryCapsuleAnchors: [String: CGRect] = [:]
    // 页顶入口工具条：整行按钮（成交明细 / 入口胶囊 / 周期 / 全景 / 重置）三区可拖，
    // 顺序存 UserDefaults（见文件头部 EntryBarItem / EntryBarOrderStore）
    /// 入口行「全景 / 重置」按钮的请求（值传递给图表；seq 自增保证重复点击也触发）
    @State private var chartControlRequest: ChartControlRequest?
    @State private var chartControlSeq = 0
    /// 快速开始弹窗内容高度：内容少时卡片按内容收缩，不留大片空白
    @State private var startContentHeight: CGFloat = 0
    /// 快速开始弹窗内容自然宽度（不受卡片宽度约束）：卡片宽度按它自适应
    @State private var startIdealWidth: CGFloat = 0
    /// 当日委托弹窗内容自然高度：内容少时按内容收缩
    @State private var ordersContentHeight: CGFloat = 0
    /// 账户信息弹窗内容自然高度：内容少时按内容收缩
    @State private var accountContentHeight: CGFloat = 0
    /// 账户信息弹窗内容自然宽度（幽灵副本量出）：卡片宽度按它自适应
    @State private var accountIdealWidth: CGFloat = 0

    var body: some View {
        // 明细表不再常驻右栏：入口行最左「成交明细」按钮，点击弹窗显示。
        VStack(spacing: 0) {
            entryRow
                .padding(.bottom, 4)
            MarketChartView(appState: appState, klineStore: appState.klineStore,
                            jumpRequest: chartJumpRequest, controlRequest: chartControlRequest,
                            onBackToLatest: {
                                // 清掉明细表选中与三角形 hover 态（照 server 的 backToLatest）
                                chartJumpRequest = nil
                                clearSelectionToken += 1
                            },
                            onOpenSymbolPicker: {
                                // 右键「品种」复用页顶行情品种弹层（锚在页顶按钮附近）
                                closeTradeDetail()
                                showStrategyPicker = false
                                showEntryMore = false
                                showKlineSymbolPicker = true
                            },
                            onOpenStrategyPicker: {
                                // 右键「策略」复用页顶交易策略弹层（锚在页顶按钮附近）
                                closeTradeDetail()
                                showKlineSymbolPicker = false
                                showEntryMore = false
                                showStrategyPicker = true
                            })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 底部只留 4：K 线日期标签贴底缘（顶部/左右保持页面统一 16）
        .padding(.init(top: 16, leading: 16, bottom: 4, trailing: 16))
        // 点表格外的页面空白取消选中（照 server 信号页）：K 线拖拽/单击、明细表行与表格空白
        // 都在更内层先消费，这里只接收页面级空白（含两栏间隙与页边留白）的点击。
        .contentShape(Rectangle())
        .onTapGesture { clearSelectionToken += 1 }
        .onPreferenceChange(KlinePickerAnchorKey.self) { klinePickerAnchor = $0 }
        .onPreferenceChange(StrategyPickerAnchorKey.self) { strategyPickerAnchor = $0 }
        .onPreferenceChange(EntryCapsuleAnchorKey.self) { entryCapsuleAnchors = $0 }
        .onAppear {
            // 行情页数据按页面类别取数（K 线叠加层、持仓合约跟随、明细表）
            appState.activateKline(kind: kind.rawValue)
            if kind == .sim {
                fillFromAccount()
                // 快速开始弹窗不再检查 Token：进页面不拉审批状态，
                // 打开 Token 申请记录弹窗时由其自带的轮询按需刷新
            }
            // 切页回来时浮层可能还开着（状态存在 App 级 popupState 里）：重新装上窗口级点外收起监视器
            if showTradeDetail { installTradeDetailClickMonitor() }
            if showEntryMore { installEntryMoreClickMonitor() }
        }
        .onChange(of: appState.accounts) { _, _ in
            if kind == .sim { fillFromAccount() }
        }
        .onChange(of: appState.serverStrategies) { _, _ in
            if kind == .sim { preselectDefaultStrategyIfNeeded() }
        }
        .alert(item: $alert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("好"))
            )
        }
        .sheet(isPresented: $showTokenRecords) {
            tokenRecordsDialog
        }
        // 成交明细浮层：贴「成交明细」按钮下方弹出（带全透明遮罩、无标题行）
        .overlay {
            if showTradeDetail {
                tradeDetailOverlay()
            }
        }
        // 页顶入口「⋯」浮层：锚定到「⋯」按钮下方（带全透明遮罩（只拦点击、不压暗），点浮层外空白收起）
        .overlay {
            if showEntryMore {
                EntryMoreOverlay(
                    anchor: entryMoreAnchor,
                    onStats: {
                        showEntryMore = false
                        self.dialog = .trades
                    },
                    onOrders: {
                        showEntryMore = false
                        self.dialog = .orders
                    },
                    onClose: { showEntryMore = false },
                    onCardRect: { rect in entryMoreClickMonitor.cardRect = rect }
                )
            }
        }
        // 入口弹窗（快速开始 / 账户信息 / 历史成交 / 当日委托）：声明在浮层之后，盖住浮层
        .overlay {
            if let dialog {
                dialogContainer(for: dialog)
            }
        }
        // 注册 / 下载浮层：从快速开始弹窗里打开的二级浮层，必须盖在它之上，
        // 所以声明在入口弹窗之后；锚定第 1 步「点这里」链接下方，带全透明遮罩、无标题行
        .overlay {
            if showDownloadLinks {
                downloadLinksOverlay()
            }
        }
        // 行情品种选择弹层（锚定到页顶品种按钮）：声明在最后，盖住其他弹层
        .overlay {
            if showKlineSymbolPicker {
                KlineSymbolPickerOverlay(
                    symbols: klineChartSymbols,
                    selected: appState.klineSymbol,
                    anchor: klinePickerAnchor,
                    labelFor: { appState.displaySymbol($0) },
                    note: symbolHelpText,
                    onSelect: { symbol in
                        appState.setKlineRequest(symbol: symbol)
                        saveAccountSymbolSelection(symbol)
                    },
                    onClose: { showKlineSymbolPicker = false }
                )
            }
        }
        // 交易策略选择弹层（锚定到页顶策略按钮）：可选策略 + 仓位乘数
        .overlay {
            if showStrategyPicker {
                StrategyPickerOverlay(
                    anchor: strategyPickerAnchor,
                    strategies: appState.serverStrategies,
                    selectedStrategy: currentStrategyId,
                    strategyHint: strategyHint,
                    strategyError: strategyError,
                    multiplier: currentMultiplier,
                    multiplierHint: multiplierHint,
                    multiplierError: multiplierHintError,
                    onSelectStrategy: { applyStrategyFromPopup($0) },
                    onMultiplierChange: { applyMultiplierFromPopup($0) },
                    onClose: { showStrategyPicker = false }
                )
            }
        }
        // 明细表上报的自然高度：浮层按内容定高（表格内部 GeometryReader 贪婪，不由它撑高卡片）。
        // 必须挂在成交明细浮层之后：preference 只向上传播，挂在 overlay 之前收不到
        // overlay 内 TradeDetailTable 的上报（且首帧以 defaultValue 0 覆盖初始高度 → 浮层塌陷）。
        // 浮层关闭时 overlay 移除、上报归 0，忽略 0 保留上次高度，避免下次打开先抖一帧。
        .onPreferenceChange(TradeDetailNaturalHeightKey.self) { height in
            if height > 0 { detailNaturalHeight = height }
        }
        .onPreferenceChange(TradeDetailNaturalWidthKey.self) { width in
            if width > 0 { detailNaturalWidth = width }
        }
        .onPreferenceChange(TradeDetailAnchorKey.self) { tradeDetailAnchor = $0 }
        .onPreferenceChange(EntryMoreAnchorKey.self) { entryMoreAnchor = $0 }
        // 下载浮层同样挂在 overlay 之后收：锚点来自快速开始弹窗里的「点这里」链接，
        // 高度来自浮层卡片自身
        .onPreferenceChange(DownloadLinkAnchorKey.self) { downloadLinkAnchor = $0 }
        .onPreferenceChange(DownloadLinksContentHeightKey.self) { height in
            if height > 0 { downloadContentHeight = height }
        }
        // 下载浮层是从快速开始弹窗里打开的：入口弹窗换成别的或关掉时一并收起
        .onChange(of: dialog) { _, current in
            if current != .start { showDownloadLinks = false }
        }
        // 浮层打开时装窗口级「点窗外收起」监视器：浮层挂在页面 overlay 里覆盖不到顶栏 /
        // 入口行空白 / 状态栏，改由 NSEvent 本地监视器判断全窗口点击（见 TradeDetailClickMonitor）。
        .onChange(of: showTradeDetail) { _, shown in
            if shown {
                installTradeDetailClickMonitor()
            } else {
                tradeDetailClickMonitor.uninstall()
            }
        }
        // 「⋯」浮层开着时同样装窗口级点外收起监视器（覆盖顶栏 / 入口行 / 状态栏）
        .onChange(of: showEntryMore) { _, shown in
            if shown {
                installEntryMoreClickMonitor()
            } else {
                entryMoreClickMonitor.uninstall()
            }
        }
        // 切页离开时卸掉窗口级监视器（浮层状态留在 App 级 popupState 里，回来再装）
        .onDisappear {
            tradeDetailClickMonitor.uninstall()
            entryMoreClickMonitor.uninstall()
        }
    }
    /// 安装「⋯」浮层的窗口级点外收起监视器：点在卡片与「⋯」按钮之外就收起浮层
    private func installEntryMoreClickMonitor() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) else {
            return
        }
        entryMoreClickMonitor.onOutsideClick = { showEntryMore = false }
        entryMoreClickMonitor.install(in: window)
    }

    /// 安装窗口级点外收起监视器：点在卡片与「成交明细」按钮之外就收起浮层
    private func installTradeDetailClickMonitor() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) else {
            return
        }
        tradeDetailClickMonitor.onOutsideClick = { closeTradeDetail() }
        tradeDetailClickMonitor.install(in: window)
    }

    // ---- 成交明细浮层：贴按钮下方弹出、带全透明遮罩（对齐入口弹窗遮罩口径） ----

    /// 浮层最小宽度（server signalPanelWidth）：表格内容更窄时按这个兜底
    private static let tradeDetailPanelWidth: CGFloat = 660
    /// 浮层与「成交明细」按钮的竖直间距（server signalPanelGap）
    private static let tradeDetailPanelGap: CGFloat = 8
    /// 页级统一外边距（与 body 的 padding 16 一致）
    private static let tradeDetailPageInset: CGFloat = 16

    /// 浮层实际宽度：表格上报的内容宽（各列宽之和）与 server 基准宽取大者。
    /// 客户端 8 列在长合约码下会比 636 宽，固定宽会把右侧 12pt 内边距挤没。
    private var tradeDetailPanelActualWidth: CGFloat {
        max(Self.tradeDetailPanelWidth, detailNaturalWidth + 24)
    }

    /// 浮层位置：贴着按钮下方 8pt 弹出，水平以按钮中心对齐并钳进窗口内；
    /// 按钮坐标还没上报（首帧）时退回右上角。返回整页坐标系下的 top / leading 与高度上限。
    private func tradeDetailPanelLayout(in size: CGSize, anchor: CGRect) -> (top: CGFloat, leading: CGFloat, maxHeight: CGFloat) {
        let panelWidth = tradeDetailPanelActualWidth
        let sideInset = Self.tradeDetailPageInset + 8
        let maxLeading = max(Self.tradeDetailPageInset, size.width - sideInset - panelWidth)
        let top: CGFloat
        let leading: CGFloat
        if anchor.isEmpty {
            top = Self.tradeDetailPageInset + 44
            leading = maxLeading
        } else {
            top = anchor.maxY + Self.tradeDetailPanelGap
            leading = min(max(anchor.midX - panelWidth / 2, Self.tradeDetailPageInset), maxLeading)
        }
        let maxHeight = max(200, size.height - top - Self.tradeDetailPageInset - 8)
        return (top, leading, maxHeight)
    }

    /// 浮层卡片：照 server——圆角 14 卡片 + 细描边 + 投影，内边距 12，无标题行与关闭按钮。
    /// 高度按内容自适应（行少贴合内容、行多封顶后表内滚动）。
    private func tradeDetailPanel(maxHeight: CGFloat) -> some View {
        // 面板内边距 12×2 = 24；自然高度来自表格上报，封顶到可用高度内
        let innerWidth = tradeDetailPanelActualWidth - 24
        let innerHeight = min(max(detailNaturalHeight, 120), maxHeight - 24)
        return tradeDetailDialogContent
            .frame(width: innerWidth, height: innerHeight)
            .padding(12)
            .hudPopupCardBackground(cornerRadius: 14)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(AppTheme.hairline(scheme), lineWidth: 1)
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.15), radius: 18, y: 6)
            // 卡片整块吃掉点击：点在留白处不穿透到遮罩层
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .onTapGesture {}
            // 上报卡片在窗口坐标系里的矩形：窗口级「点窗外收起」监视器据此判断点击是否在卡片内
            .background(
                WindowRectReporter { rect in
                    tradeDetailClickMonitor.cardRect = rect
                }
                .allowsHitTesting(false)
            )
    }

    /// 成交明细浮层：贴「成交明细」按钮下方弹出，带全透明遮罩（同入口弹窗遮罩口径）、无标题行。
    /// 遮罩覆盖整页并点空白收起；窗口级 TradeDetailClickMonitor 负责顶栏 / 入口行 / 状态栏的点外收起。
    private func tradeDetailOverlay() -> some View {
        GeometryReader { proxy in
            let layout = tradeDetailPanelLayout(in: proxy.size, anchor: tradeDetailLocalAnchor(in: proxy))
            ZStack(alignment: .topLeading) {
                PopupScrimButton { closeTradeDetail() }
                tradeDetailPanel(maxHeight: layout.maxHeight)
                    .padding(.leading, layout.leading)
                    .padding(.top, layout.top)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
    }

    /// 把按钮的屏幕坐标换算到浮层 overlay 的本地坐标（overlay 铺满页面，与页面同原点）
    private func tradeDetailLocalAnchor(in proxy: GeometryProxy) -> CGRect {
        guard !tradeDetailAnchor.isEmpty else { return .zero }
        let g = proxy.frame(in: .global)
        return CGRect(x: tradeDetailAnchor.minX - g.minX,
                      y: tradeDetailAnchor.minY - g.minY,
                      width: tradeDetailAnchor.width,
                      height: tradeDetailAnchor.height)
    }

    private func closeTradeDetail() {
        showTradeDetail = false
        clearSelectionToken += 1
    }

    // ---- 成交明细浮层内容：表格按内容定高，封顶到浮层可用高度、表内滚动 ----

    private var tradeDetailDialogContent: some View {
        TradeDetailTable(
            trades: appState.activeTradeHistory,
            varietyCode: ChartTool.variety(appState.klineSymbol),
            dateRange: Binding(
                get: { popupState.detailDateRange },
                set: { popupState.detailDateRange = $0 }
            ),
            newestFirst: Binding(
                get: { popupState.detailNewestFirst },
                set: { popupState.detailNewestFirst = $0 }
            ),
            customStartDate: Binding(
                get: { popupState.detailCustomStartDate },
                set: { popupState.detailCustomStartDate = $0 }
            ),
            customEndDate: Binding(
                get: { popupState.detailCustomEndDate },
                set: { popupState.detailCustomEndDate = $0 }
            ),
            onRowClick: { timeMs, lineId in
                chartJumpSeq += 1
                chartJumpRequest = ChartJumpRequest(timeMs: timeMs, seq: chartJumpSeq, lineId: lineId)
            },
            onClearSelection: {
                chartJumpRequest = nil
            },
            clearSelectionToken: $clearSelectionToken,
            sourceFormatter: { appState.displaySource($0, kind: kind.rawValue) }
        )
        // 宽度由浮层卡片给出（660 − 12×2 内边距），这里不再自定宽
    }

    // ---- 页顶入口工具条：整行三区可拖动重排（成交明细 / 入口胶囊 / 周期 / 全景 / 重置）----
    // 拖动机制复用顶栏 PillStrip，布局持久化在 EntryBarOrderStore。

    private var entryRow: some View {
        PillStrip(
            lead: entryBarOrder.zoneItems(.lead),
            center: entryBarOrder.zoneItems(.center),
            trailing: entryBarOrder.zoneItems(.trailing),
            content: { entryBarItemView($0) },
            onMove: { item, zone, index in
                entryBarOrder.move(item, to: zone, visibleIndex: index,
                                   visibleZone: entryBarOrder.zoneItems(zone))
            }
        )
        .frame(height: 32)
    }

    /// 入口行触发图表缩放动作：seq 自增保证同一按钮重复点击也触发 onChange
    private func sendChartControl(_ kind: ChartControlRequest.Kind) {
        chartControlSeq += 1
        chartControlRequest = ChartControlRequest(kind: kind, seq: chartControlSeq)
    }

    @ViewBuilder
    private func entryBarItemView(_ item: EntryBarItem) -> some View {
        switch item {
        case .detail:
            // 成交明细：贴按钮下方弹出明细浮层（照 server），按钮被拖到哪就跟着到哪
            entryCapsule(item.title, systemImage: item.systemImage ?? "list.bullet.rectangle",
                         iconTint: item.tint(scheme), height: 32) {
                showEntryMore = false
                showStrategyPicker = false
                showTradeDetail.toggle()
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: TradeDetailAnchorKey.self,
                        value: geo.frame(in: .global)
                    )
                }
            )
            // 上报按钮窗口矩形：点它不算「窗外」（监视器不先收起，由按钮自己 toggle）
            .background(
                WindowRectReporter { rect in
                    tradeDetailClickMonitor.buttonRect = rect
                }
                .allowsHitTesting(false)
            )
        case .period:
            // 周期组：五档平铺直接点选，整组作为一项参与拖动（不拆散分段选择）
            HStack(spacing: 2) {
                ForEach(KlineDuration.allCases) { d in
                    ChartPill(title: d.rawValue.uppercased(),
                              isSelected: (KlineDuration(rawValue: appState.klineDuration) ?? .m15) == d) {
                        closeTradeDetail()
                        appState.setKlineRequest(duration: d.rawValue)
                    }
                }
            }
        case .fitAll:
            ChartPill(title: item.title, isSelected: false,
                      systemImage: item.systemImage, iconTint: item.tint(scheme),
                      titleColor: AppTheme.primary(scheme)) {
                closeTradeDetail()
                sendChartControl(.fitAll)
            }
        case .reset:
            ChartPill(title: item.title, isSelected: false,
                      systemImage: item.systemImage, iconTint: item.tint(scheme),
                      titleColor: AppTheme.primary(scheme)) {
                closeTradeDetail()
                sendChartControl(.resetZoom)
            }
        case .showTrade:
            // 文字开关：图标+「显示交易：开/关」，普通文字色、无描边
            EntryColonToggle(scheme: scheme, title: item.title, isOn: $showTradeMarks,
                             systemImage: item.systemImage ?? "eye", iconTint: item.tint(scheme),
                             onTap: { closeTradeDetail() })
        case .oldContract:
            // 非主力合约叠加开关（默认开）：换月后旧合约 K 线底层淡色显示 1 个月
            EntryColonToggle(scheme: scheme, title: item.title, isOn: $showOldContract,
                             systemImage: item.systemImage ?? "square.2.layers.3d",
                             iconTint: item.tint(scheme),
                             onTap: { closeTradeDetail() })
        case .symbol:
            // 行情品种：与入口胶囊同款高度，文案只显示当前订阅品种（代码 | 中文名），悬停淡底
            Button {
                closeTradeDetail()
                showStrategyPicker = false
                showKlineSymbolPicker = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: item.systemImage ?? "square.grid.2x2")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(item.tint(scheme))
                    Text(klineShortSymbolLabel)
                        .font(AppTheme.dimFont)
                        .foregroundColor(AppTheme.primary(scheme))
                }
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(
                    Capsule().fill(symbolHover ? AppTheme.sidebarHover(scheme) : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .onHover { symbolHover = $0 }
            // 上报品种按钮屏幕坐标（global），品种弹层用同一坐标系锚定到它下方
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: KlinePickerAnchorKey.self,
                        value: geo.frame(in: .global)
                    )
                }
            )
        case .strategy:
            // 交易策略：独立按钮，只显示当前账户已选策略名；点开策略弹层（可选策略 + 仓位乘数）
            Button {
                closeTradeDetail()
                showKlineSymbolPicker = false
                showStrategyPicker = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: item.systemImage ?? "wand.and.stars")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(item.tint(scheme))
                    Text(strategyEntryLabel)
                        .font(AppTheme.dimFont)
                        .foregroundColor(AppTheme.primary(scheme))
                }
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(
                    Capsule().fill(strategyHover ? AppTheme.sidebarHover(scheme) : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .onHover { strategyHover = $0 }
            // 上报策略按钮屏幕坐标（global），策略弹层用同一坐标系锚定到它下方
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: StrategyPickerAnchorKey.self,
                        value: geo.frame(in: .global)
                    )
                }
            )
        case .more:
            // 「⋯」：入口行右端纯图标胶囊，点开锚定浮层（统计分析 / 当日委托）
            Button {
                closeTradeDetail()
                showStrategyPicker = false
                showEntryMore.toggle()
                if showEntryMore { dialog = nil }
            } label: {
                Image(systemName: item.systemImage ?? "ellipsis")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(item.tint(scheme))
                    .frame(width: 32, height: 32)
                    .background(
                        Capsule().fill((entryMoreHover || showEntryMore) ? AppTheme.sidebarHover(scheme) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .onHover { entryMoreHover = $0 }
            .background(
                GeometryReader { geo in
                    Color.clear
                        .preference(
                            key: EntryMoreAnchorKey.self,
                            value: geo.frame(in: .global)
                        )
                        // 「⋯」浮层与锚定的当日委托弹窗共用同一份按钮坐标
                        .preference(
                            key: EntryCapsuleAnchorKey.self,
                            value: [item.rawValue: geo.frame(in: .global)]
                        )
                }
            )
            // 上报按钮窗口矩形：点它不算「窗外」（监视器不先收起，由按钮自己 toggle）
            .background(
                WindowRectReporter { rect in
                    entryMoreClickMonitor.buttonRect = rect
                }
                .allowsHitTesting(false)
            )
        case .start, .account:
            entryCapsule(item.title, systemImage: item.systemImage ?? "circle",
                         iconTint: item.tint(scheme), height: 32) {
                closeTradeDetail()
                showStrategyPicker = false
                showEntryMore = false
                switch item {
                case .start: self.dialog = .start
                case .account: self.dialog = .account
                default: break
                }
            }
            // 上报需要锚定弹出的胶囊屏幕坐标（global），与品种弹窗同款：弹层用同一坐标系换算。
            // 锚定弹出的入口在 anchoredDialogs 里登记，其余项上报空字典
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: EntryCapsuleAnchorKey.self,
                        value: Self.hasAnchoredDialog(item)
                            ? [item.rawValue: geo.frame(in: .global)]
                            : [:]
                    )
                }
            )
        }
    }

    /// 品种短文案：代码 | 中文名（与设计稿「SA | 纯碱」一致）。
    /// K 线订阅目标恒为用户所选品种，故这里一般显示品种码；
    /// 仍保留实际合约分支（effectiveKlineSymbol 若是具体合约则显示它），中文名按品种码查。
    private var klineShortSymbolLabel: String {
        let effective = appState.effectiveKlineSymbol
        let code: String
        if KlineStore.isConcreteContract(effective) {
            code = effective.split(separator: ".").last.map(String.init) ?? effective
        } else {
            code = klineVarietyCode.uppercased()
        }
        if let name = appState.serverSymbolNames[effective], !name.isEmpty {
            return "\(code) | \(name)"
        }
        // varietyCode 统一小写（与后端对齐），展示与中文名查表都按服务器裸码的大写口径
        if let name = appState.serverSymbolNames[klineVarietyCode.uppercased()], !name.isEmpty {
            return "\(code) | \(name)"
        }
        return code
    }

    private var klineVarietyCode: String { ChartTool.variety(appState.klineSymbol) }

    /// 当前页面对应的账户：模拟页取模拟账户；实盘页优先取已启用且已选策略的实盘账户，退回第一个实盘账户
    private var currentAccount: AccountInfo? {
        let kindName: String = kind == .live ? "live" : "sim"
        let list = appState.accounts.filter { $0.kind == kindName }
        if kind == .live {
            return list.first(where: { $0.enabled && !$0.strategy.isEmpty }) ?? list.first
        }
        return list.first
    }

    /// 当前账户已选策略 id：模拟页以页面里的选择为准（与第 5 步同源），实盘页取账户配置
    private var currentStrategyId: String {
        if kind == .live { return currentAccount?.strategy ?? "" }
        return selectedStrategy
    }

    /// 当前账户策略的展示名：策略目录里有就用目录名，否则退回别名/原值
    private var currentStrategyLabel: String {
        let key = currentStrategyId.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return "" }
        if let matched = appState.serverStrategies.first(where: { $0.id == key }) {
            return matched.name
        }
        return appState.strategyAlias(key)
    }

    /// 策略按钮文案：与底部状态栏同口径——「策略｜<策略名>」，未选策略时占位「—」
    private var strategyEntryLabel: String {
        let label = currentStrategyLabel
        return "策略｜" + (label.isEmpty ? "—" : label)
    }

    /// 当前账户的仓位乘数（弹层里展示与调整）：
    /// 有账户时优先取账户已保存的乘数，账户尚未建立时回落到本地暂存值
    private var currentMultiplier: Int {
        if let account = currentAccount, account.lotMultiplier > 0 {
            return max(1, account.lotMultiplier)
        }
        if kind == .live { return 1 }
        let text = lotMultiplier.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? 1 : max(1, Int(text) ?? 1)
    }

    /// 策略弹层里改乘数：模拟页写本地暂存值 + 保存，实盘页写账户
    private func applyMultiplierFromPopup(_ value: Int) {
        let mult = max(1, value)
        if kind == .sim {
            lotMultiplier = String(mult)
            saveMultiplierIfChanged()
            return
        }
        guard let account = currentAccount else { return }
        Task {
            await appState.runAction(method: "accounts.save", params: [
                "kind": "live",
                "account_id": account.id,
                "lot_multiplier": mult,
            ])
            if !appState.lastActionError.isEmpty {
                alert = .inputError(appState.lastActionError)
            }
        }
    }

    /// 行情可选品种：服务器品种在前；当前订阅品种不在列表则置于首位
    private var klineChartSymbols: [String] {
        var list = appState.serverSymbols
        if !list.contains(appState.klineSymbol) {
            list.insert(appState.klineSymbol, at: 0)
        }
        return list
    }

    // ---- 入口弹窗：遮罩 + 卡片（点遮罩空白关闭）----
    // 用自绘弹层而非 sheet：快速开始弹窗里还要再开品种弹层 / 账号编辑 sheet，
    // sheet 套 sheet 的呈现冲突在 macOS 上不可靠

    /// 入口弹窗遮罩：点空白处关闭（所有弹窗统一口径见 PopupScrim）
    private var dialogMask: some View {
        PopupScrimButton { self.dialog = nil }
    }

    @ViewBuilder
    private func dialogContainer(for dialog: SimDialog) -> some View {
        GeometryReader { proxy in
            if let entryItem = dialog.entryItem {
                // 账户信息 / 快速开始 / 当日委托：锚定到入口胶囊下方（与品种弹层同款用 global
                // 锚点换算到 overlay 本地坐标），按钮被拖到哪就跟着到哪
                let layout = anchoredDialogLayout(
                    in: proxy, dialog: dialog, anchor: entryCapsuleAnchors[entryItem.rawValue] ?? .zero
                )
                if dialog == .orders || dialog == .account || dialog == .start {
                    // 账户信息 / 当日委托 / 快速开始按内容收缩高度，不超过锚定高度上限
                    ZStack(alignment: .topLeading) {
                        dialogMask
                        // 模拟页快速开始 / 账户信息按内容自适应宽高：幽灵副本先量内容自然宽度，
                        // 再按量出来的宽度收缩卡片（不参与布局、只上报自然宽）
                        if kind == .sim && dialog == .start {
                            startIdealWidthGhost
                        }
                        if dialog == .account {
                            accountIdealWidthGhost
                        }
                        dialogCard(for: dialog, maxContentHeight: layout.height, cardWidth: layout.width)
                            .frame(width: layout.width, alignment: .top)
                            .frame(maxHeight: layout.height, alignment: .top)
                            .padding(.leading, layout.left)
                            .padding(.top, layout.top)
                    }
                } else {
                    ZStack {
                        dialogMask
                        dialogCard(for: dialog, maxContentHeight: nil)
                            .frame(width: layout.width, height: layout.height, alignment: .top)
                            .position(x: layout.left + layout.width / 2, y: layout.top + layout.height / 2)
                    }
                }
            } else {
                ZStack {
                    dialogMask
                    dialogCard(for: dialog, maxContentHeight: proxy.size.height * 0.88)
                        .frame(maxHeight: proxy.size.height * 0.88)
                }
            }
        }
    }

    /// 模拟页快速开始内容自然宽度（不受卡片宽度约束量出来的）：幽灵副本按理想宽度排版，
    /// 自身已带 .padding(12)，卡片左右内边距 12×2 要额外补上。
    /// 上限取引导段落的折行宽度：这段长文案就是卡片的内容宽度基准，
    /// 不设上限的话它按单行排版会把自然宽顶到弹窗最大宽，右侧留一大片空白。
    private var startIdealWidthGhost: some View {
        startGuide
            .padding(12)
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: Self.guideIntroWrapWidth + 24)
            .opacity(0)
            .allowsHitTesting(false)
            .background(GeometryReader { geo in
                Color.clear.preference(
                    key: StartIdealWidthKey.self, value: geo.size.width
                )
            })
            .onPreferenceChange(StartIdealWidthKey.self) { startIdealWidth = $0 }
    }

    /// 账户信息内容自然宽度（不受卡片宽度约束量出来的）：幽灵副本按理想宽度排版。
    /// 只以用户信息输入行与说明文案（限宽折行）为宽度基准；账户信息指标卡片是星号列，
    /// 它会填满给定宽度，不能参与量宽（否则数据一到就把弹窗顶到上限）。
    /// 自身带 .padding(horizontal: 16)（与卡片内边距一致）；不要再套 .frame(maxWidth:)，
    /// 否则 GeometryReader 量的是那个 frame 被父级撑满后的宽度（780 上限），而不是内部理想宽。
    private var accountIdealWidthGhost: some View {
        VStack(alignment: .leading, spacing: 12) {
            if kind == .sim {
                accountEditorRow()
                Text(accountHelpText)
                    .font(AppTheme.dimFont)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: Self.accountHelpWrapWidth, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .fixedSize(horizontal: true, vertical: false)
        .opacity(0)
        .allowsHitTesting(false)
        .background(GeometryReader { geo in
            Color.clear.preference(
                key: AccountIdealWidthKey.self, value: geo.size.width
            )
        })
        // 弹窗关闭时幽灵副本移除会上报 0：保留上次宽度，避免下次打开先按下限再跳一下
        .onPreferenceChange(AccountIdealWidthKey.self) { width in
            if width > 0 { accountIdealWidth = width }
        }
    }

    /// 账户信息说明文案的折行宽度：弹窗宽度达不到它时才折行，避免长文案把卡片撑宽
    private static let accountHelpWrapWidth: CGFloat = 420

    /// 锚定弹窗的几何量：贴按钮下方，水平按按钮所在半区决定展开方向（左半区向右展开、右半区向左展开）并钳进视口；
    /// 窗口矮时收缩卡片高度，至少保留最小可见高度
    private func anchoredDialogLayout(
        in proxy: GeometryProxy, dialog: SimDialog, anchor: CGRect
    ) -> (left: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat) {
        let g = proxy.frame(in: .global)
        let local = CGRect(x: anchor.minX - g.minX, y: anchor.minY - g.minY,
                           width: anchor.width, height: anchor.height)
        let width = dialogWidth(dialog, availableWidth: proxy.size.width)
        let left = PopupAnchorLayout.left(
            anchor: local, cardWidth: width, viewportWidth: proxy.size.width
        )

        let maxHeight = Self.accountCardMaxHeight
        // 窗口矮到按钮下方连最小高度都放不下时，顶边上收让整张卡片留在视口内
        let top = min(local.maxY + 8, max(16, proxy.size.height - Self.anchoredDialogMinHeight - 16))
        let height = min(max(proxy.size.height - top - 16, Self.anchoredDialogMinHeight), maxHeight)
        return (left, top, width, height)
    }

    /// 锚定到按钮下方弹出的入口：统计分析表格较高，保持居中弹窗。
    /// 与 SimDialog.entryItem 保持一致（那边决定弹窗形态，这边决定是否上报锚点）
    private static func hasAnchoredDialog(_ item: EntryBarItem) -> Bool {
        item == .account || item == .start || item == .more
    }
    /// 锚定弹窗的高度上下限：账户信息内容较高，上限 700（对齐 WinUI DialogCard MaxHeight）
    private static let anchoredDialogMinHeight: CGFloat = 220
    private static let accountCardMaxHeight: CGFloat = 700
    /// 账户信息弹窗宽度上下限：按内容自然宽收缩（输入行决定实际宽），下限只兜住极短内容
    private static let accountDialogMinWidth: CGFloat = 460
    private static let accountDialogMaxWidth: CGFloat = 780

    @ViewBuilder
    private func dialogCard(
        for dialog: SimDialog, maxContentHeight: CGFloat?, cardWidth: CGFloat? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 账户信息 / 快速开始弹窗不要标题行：直接铺内容，点遮罩空白或 Esc 关闭
            if dialog != .account && dialog != .start {
                HStack(spacing: 10) {
                    Text(dialog.title)
                        .font(.system(size: 16))
                        .foregroundColor(AppTheme.ink(scheme))
                    Spacer(minLength: 12)
                    AppButton("关闭", variant: .secondary, size: .inline) { self.dialog = nil }
                        .keyboardShortcut(.cancelAction)
                }
                // 入口弹窗左右留白：历史成交 32、账户信息 / 当日委托 24、其余 20（成交明细已改为独立浮层）
                .padding(.horizontal, (dialog == .trades) ? 32 : ((dialog == .account || dialog == .orders) ? 24 : 20))
                .padding(.top, 16)
                .padding(.bottom, 12)

                HairlineDivider()
            }

            switch dialog {
            case .start:
                if kind == .live {
                    ScrollView {
                        LiveAccountConfigView()
                            .padding(16)
                            .background(GeometryReader { geo in
                                Color.clear.preference(key: StartContentHeightKey.self, value: geo.size.height)
                            })
                    }
                    .frame(height: startScrollHeight(maxContentHeight: maxContentHeight))
                    .onPreferenceChange(StartContentHeightKey.self) { startContentHeight = $0 }
                } else {
                    // 内容少时按内容收缩（不撑满弹窗高度），撑不下时才封顶、表内滚动
                    // （自然宽度的测量在 dialogContainer 的幽灵副本里，避免宽度自依赖）
                    ScrollView {
                        startGuide
                            .padding(12)
                            .background(GeometryReader { geo in
                                Color.clear.preference(
                                    key: StartContentHeightKey.self, value: geo.size.height
                                )
                            })
                    }
                    .frame(height: startScrollHeight(maxContentHeight: maxContentHeight))
                    .onPreferenceChange(StartContentHeightKey.self) { startContentHeight = $0 }
                }
            case .account:
                // 无标题行，卡片高度按内容自然高度收缩（不超过锚定上限），内容多时表内滚动；
                // 四边留白统一 16（左右与底边留白对齐）
                // 模拟页顶部嵌入用户信息输入区（原第 2 步弹窗内容：手机号/密码/测试连接 + 说明）
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if kind == .sim {
                            accountEditor
                            HairlineDivider()
                        }
                        AccountInfoView(
                            kind: kind,
                            mode: .info,
                            notConfiguredHint: notConfiguredHint
                        )
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 16)
                    .background(GeometryReader { geo in
                        Color.clear.preference(
                            key: AccountContentHeightKey.self, value: geo.size.height
                        )
                    })
                }
                .frame(height: accountScrollHeight(maxContentHeight: maxContentHeight))
                .onPreferenceChange(AccountContentHeightKey.self) { accountContentHeight = $0 }
            case .trades:
                AccountInfoView(
                    kind: kind,
                    mode: .trades,
                    notConfiguredHint: notConfiguredHint
                )
                // 表格外侧留白：左右与底边统一 32，表格整体往里收
                .padding(.horizontal, 32)
                .padding(.top, 12)
                .padding(.bottom, 32)
            case .orders:
                // 锚定在「⋯」按钮下方：ScrollView 按内容自然高度收缩，
                // 超过锚定上限才封顶、表内滚动（与快速开始同一套量高方式）
                ScrollView {
                    AccountInfoView(
                        kind: kind,
                        mode: .orders,
                        notConfiguredHint: notConfiguredHint
                    )
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                    .background(GeometryReader { geo in
                        Color.clear.preference(
                            key: OrdersContentHeightKey.self, value: geo.size.height
                        )
                    })
                }
                .frame(height: ordersScrollHeight(maxContentHeight: maxContentHeight))
                .onPreferenceChange(OrdersContentHeightKey.self) { ordersContentHeight = $0 }
            }
        }
        .frame(width: cardWidth ?? dialogWidth(dialog))
        .hudPopupCardBackground(cornerRadius: 14)
        .overlay(
            // 快速开始弹窗不要边框（引导卡片本身也不再套内层描边）
            RoundedRectangle(cornerRadius: 14)
                .stroke(dialog == .start ? Color.clear : AppTheme.hairline(scheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 24, y: 10)
        // 卡片整块吃掉点击：点在标题、留白处不穿透到遮罩
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture {}
        // 无标题行的账户信息弹窗仍可按 Esc 关闭（其余弹窗已有「关闭」按钮的 cancelAction）
        .onExitCommand { self.dialog = nil }
    }

    /// 「快速开始」ScrollView 高度：按内容自然高度收缩，封顶到弹窗可用高度（无标题行不扣）
    private func startScrollHeight(maxContentHeight: CGFloat?) -> CGFloat? {
        guard startContentHeight > 0 else { return nil }
        let cap = maxContentHeight ?? Self.accountCardMaxHeight
        return min(startContentHeight, max(cap, 120))
    }

    /// 「当日委托」ScrollView 高度：按内容自然高度收缩，封顶到锚定弹窗可用高度（扣标题行）
    private func ordersScrollHeight(maxContentHeight: CGFloat?) -> CGFloat? {
        guard ordersContentHeight > 0 else { return nil }
        let cap = (maxContentHeight ?? Self.accountCardMaxHeight) - 70
        return min(ordersContentHeight, max(cap, 120))
    }

    /// 「账户信息」ScrollView 高度：按内容自然高度收缩，封顶到锚定弹窗可用高度（无标题行不扣）
    private func accountScrollHeight(maxContentHeight: CGFloat?) -> CGFloat? {
        guard accountContentHeight > 0 else { return nil }
        let cap = maxContentHeight ?? Self.accountCardMaxHeight
        return min(accountContentHeight, max(cap, 120))
    }

    /// 尚未配置这类账户时的引导文案：模拟去模拟页第 2 步，实盘去实盘页「快速开始」
    private var notConfiguredHint: String {
        kind == .live
            ? "尚未配置实盘账户，请先在「快速开始」里添加账户"
            : "尚未配置模拟账户，请先在「快速开始」里保存账户"
    }

    /// 弹窗宽度：快速开始（模拟页）按内容自然宽度自适应（钳进视口），其余固定宽
    private func dialogWidth(_ dialog: SimDialog, availableWidth: CGFloat? = nil) -> CGFloat {
        switch dialog {
        case .start:
            if kind == .live {
                // 实盘快速开始是账户卡片列表，内容较宽且没有幽灵副本测量，保持固定宽（钳进视口）
                let fixed = Self.startDialogMaxWidth
                guard let availableWidth else { return fixed }
                return min(fixed, max(availableWidth - 32, 320))
            }
            // 卡片宽度 = 幽灵副本量出的内容自然宽（已含其 12×2 内边距）+ 卡片左右内边距 12×2，
            // 钳在固定下限与上限之间（下限只兜住极短内容，不再按按钮宽抬高，
            // 否则卡片不会按内容收缩）；未量到（首帧）时先按下限，最后再钳进视口
            let content = startIdealWidth > 0 ? startIdealWidth + 24 : Self.startDialogWidth
            let fixed = min(max(content, Self.startDialogWidth), Self.startDialogMaxWidth)
            guard let availableWidth else { return fixed }
            return min(fixed, max(availableWidth - 32, 320))
        case .account:
            // 卡片宽度 = 幽灵副本量出的内容自然宽（已含左右内边距 16×2），钳在上下限之间，
            // 最后钳进视口（锚定后从按钮左缘往右最多到视口右边留 16）
            let content = accountIdealWidth > 0 ? accountIdealWidth : Self.accountDialogMinWidth
            let fixed = min(max(content, Self.accountDialogMinWidth), Self.accountDialogMaxWidth)
            guard let availableWidth else { return fixed }
            return min(fixed, max(availableWidth - 32, 320))
        case .trades, .orders:
            return 860
        }
    }
    /// 快速开始弹窗宽度上下限：按内容自然宽收缩（引导段落的折行宽度决定实际宽），
    /// 下限只兜住极短内容，上限留给以后更长的步骤行
    private static let startDialogWidth: CGFloat = 320
    private static let startDialogMaxWidth: CGFloat = 780

    // MARK: - 快速开始（6 步引导）

    private var startGuide: some View {
        // 直接铺内容、不套 AppCard：弹窗卡片已经给了底色，再套一层就多出一圈描边
        VStack(alignment: .leading, spacing: 12) {
            // 快速开始弹窗只做引导：不检查、也不展示 Token 状态（审批状态与失败信息
            // 在点第 3 步「点这里」打开的 Token 申请记录弹窗里看）
            guideIntro

            // 5 步排成两列 Grid：左列是步骤文字（按最宽的第 1 步定列宽），右列是「点这里」链接，
            // 5 个链接左缘对齐在同一列——之前每行各自跟在冒号后，链接跟着文字长短参差（第 1 步最右、
            // 第 3 步的「Token」短一截就偏左）
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 12) {
                // 第 1 步：点击「点这里」打开弹窗（官网注册地址 + 下载地址）
                GridRow {
                    guideLabel("1，在天勤官网或下载客户端注册：")
                    registerDownloadLink
                }

                // 第 2 步：点击「点这里」打开账户信息弹窗（用户信息输入与说明都在弹窗里）
                GridRow {
                    guideLabel("2，输入用户信息：")
                    accountEntryLink
                }

                // 第 3 步：点击「点这里」打开 Token 申请记录弹窗（问号说明与「申请 Token」按钮都在弹窗里）
                GridRow {
                    guideLabel("3，申请 Token：")
                    tokenEntryLink
                }

                // 第 4 步：点击「点这里」等同页顶行情品种按钮——先关掉快速开始弹窗，再打开行情品种弹层
                //（弹层关闭后快速开始不恢复）
                GridRow {
                    guideLabel("4，选择交易品种：")
                    symbolEntryLink
                }

                // 第 5 步：点击「点这里」等同页顶交易策略按钮——先关掉快速开始弹窗，再打开策略弹层
                //（弹层关闭后快速开始不恢复）
                GridRow {
                    guideLabel("5，选择交易策略：")
                    strategyEntryLink
                }
            }
        }
        .padding(12)
    }

    /// 第 1 步的「点这里」链接：点击打开注册 / 下载浮层（锚定在本链接下方）
    private var registerDownloadLink: some View {
        Button {
            showDownloadLinks = true
        } label: {
            Text("点这里")
                .font(.system(size: Self.guideFontSize))
                .foregroundColor(AppTheme.link)
                .underline()
        }
        .buttonStyle(.plain)
        .pointerCursor()
        // 上报链接屏幕坐标（global）：下载浮层贴它下方弹出
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: DownloadLinkAnchorKey.self, value: geo.frame(in: .global)
                )
            }
        )
    }

    /// 第 5 步的「点这里」链接：点击等同页顶交易策略按钮，先关掉快速开始弹窗，
    /// 再打开策略弹层（弹层关闭后快速开始弹窗不恢复，与用户约定）
    private var strategyEntryLink: some View {
        Button {
            self.dialog = nil
            closeTradeDetail()
            showKlineSymbolPicker = false
            showStrategyPicker = true
        } label: {
            Text("点这里")
                .font(.system(size: Self.guideFontSize))
                .foregroundColor(AppTheme.link)
                .underline()
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    /// 第 4 步的「点这里」链接：点击等同页顶行情品种按钮，先关掉快速开始弹窗，
    /// 再打开行情品种弹层（弹层关闭后快速开始弹窗不恢复）
    private var symbolEntryLink: some View {
        Button {
            self.dialog = nil
            closeTradeDetail()
            showStrategyPicker = false
            showKlineSymbolPicker = true
        } label: {
            Text("点这里")
                .font(.system(size: Self.guideFontSize))
                .foregroundColor(AppTheme.link)
                .underline()
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // MARK: - 文本与链接

    /// 快速开始引导正文字号：比正文令牌（12）大一档，引导卡片要能舒服地读
    private static let guideFontSize: CGFloat = 14
    /// 快速开始弹窗文本行距：多行报错 / 引导段落默认行高太挤，行间加 5pt 更舒展
    private static let guideLineSpacing: CGFloat = 5
    /// 引导开头那段长文案的折行宽度：它是唯一的长段落，不限宽会把弹窗撑到最大宽
    /// （幽灵副本按单行理想宽量自然宽，段落一长就顶到上限，右侧留一大片空白）
    private static let guideIntroWrapWidth: CGFloat = 340

    private var guideIntro: some View {
        Text("在开始实盘交易之前，您应该通过 1-3 个月的模拟交易建立信心。\n\n我们支持快期的模拟交易，您需要：")
            .font(.system(size: Self.guideFontSize))
            .kerning(-0.1)
            .lineSpacing(Self.guideLineSpacing)
            .foregroundColor(AppTheme.ink(scheme))
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: Self.guideIntroWrapWidth, alignment: .leading)
            .textSelection(.enabled)
    }

    private func guideLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Self.guideFontSize))
            .lineSpacing(Self.guideLineSpacing)
            .kerning(-0.1)
            .foregroundColor(AppTheme.ink(scheme))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    /// 链接行：前缀与链接同用快速开始的正文字色（ink），链接加 #007aff 下划线（点击打开浏览器）；
    /// 字号默认 13，下载浮层里传快速开始的引导字号 14 与之对齐
    private func linkRow(_ prefix: String, _ urlString: String, size: CGFloat = 13) -> some View {
        var prefixAttr = AttributedString(prefix)
        prefixAttr.font = Font.system(size: size)
        prefixAttr.foregroundColor = AppTheme.ink(scheme)
        var linkAttr = AttributedString(urlString)
        linkAttr.font = Font.system(size: size)
        linkAttr.link = URL(string: urlString)
        linkAttr.foregroundColor = AppTheme.link
        linkAttr.underlineStyle = .single
        return Text(prefixAttr + linkAttr)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    /// 20x20 圆形问号按钮，点击弹出说明文案（样式同设置页 helpButton）
    private func helpButton(
        _ text: String,
        isPresented: Binding<Bool>,
        isHovering: Binding<Bool>
    ) -> some View {
        Button { isPresented.wrappedValue = true } label: {
            Text("?")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(AppTheme.primary(scheme))
                .frame(width: 20, height: 20)
                .background(isHovering.wrappedValue ? AppTheme.sidebarHover(scheme) : .clear)
                .cornerRadius(10)
                .overlay(Circle().stroke(AppTheme.hairline(scheme), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovering.wrappedValue = $0 }
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            // 不指定前景色，由 popover 自身外观决定（同设置页 helpButton）；多行文案定宽换行
            Text(text)
                .font(AppTheme.dimFont)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 300, alignment: .leading)
                .padding(10)
        }
    }

    // MARK: - 入口胶囊（文字按钮 + 可选右侧问号；页顶入口与引导步骤共用）

    /// 胶囊整体是描边圆角按钮：点文字区域执行 action，点右侧问号弹出说明；悬停提亮。
    /// 页顶入口工具条的胶囊高 32（对齐顶栏药丸）；弹窗卡片内的沿用 30。
    private func entryCapsule(
        _ title: String,
        systemImage: String? = nil,
        iconTint: Color? = nil,
        titleColor: Color? = nil,
        helpText: String? = nil,
        isHelpPresented: Binding<Bool>? = nil,
        isHelpHovering: Binding<Bool>? = nil,
        height: CGFloat = 30,
        action: @escaping () -> Void
    ) -> some View {
        EntryCapsuleRow(
            title: title,
            systemImage: systemImage,
            iconTint: iconTint,
            titleColor: titleColor,
            helpText: helpText,
            isHelpPresented: isHelpPresented,
            isHelpHovering: isHelpHovering,
            height: height,
            scheme: scheme,
            action: action,
            helpButtonBuilder: { text, presented, hovering in
                AnyView(helpButton(text, isPresented: presented, isHovering: hovering))
            }
        )
    }

    private struct EntryCapsuleRow: View {
        let title: String
        /// 彩色图标（与顶栏药丸同款 12 号 SF Symbol，只给图标上色）
        let systemImage: String?
        let iconTint: Color?
        let titleColor: Color?
        let helpText: String?
        let isHelpPresented: Binding<Bool>?
        let isHelpHovering: Binding<Bool>?
        let height: CGFloat
        let scheme: ColorScheme
        let action: () -> Void
        let helpButtonBuilder: (String, Binding<Bool>, Binding<Bool>) -> AnyView

        @State private var hovering = false

        var body: some View {
            HStack(spacing: 6) {
                // 整枚胶囊都是命中区（padding/frame/contentShape 放在 Button label 内，
                // 与 BarPill / ChartPill 同款）。此前 padding 在外层，只有图标+文字那一小块
                // 能点中，点胶囊左右留白或上下边无反应，表现为「快速开始点很多次才开」。
                Button(action: action) {
                    HStack(spacing: 6) {
                        if let systemImage {
                            Image(systemName: systemImage)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(iconTint ?? AppTheme.primary(scheme))
                        }
                        Text(title)
                            .font(AppTheme.dimFont)
                            .foregroundColor(titleColor ?? AppTheme.primary(scheme))
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, helpText == nil ? 14 : 0)
                    .frame(minHeight: height)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointerCursor()

                if let helpText, let isHelpPresented, let isHelpHovering {
                    helpButtonBuilder(helpText, isHelpPresented, isHelpHovering)
                }
            }
            .padding(.trailing, helpText == nil ? 0 : 10)
            .frame(minHeight: height)
            .background(hovering ? AppTheme.sidebarHover(scheme) : Color.clear)
            .cornerRadius(height / 2)
            .onHover { hovering = $0 }
        }
    }

    /// 入口行文字开关：图标+「<title>：开/关」，普通文字色、无描边、无系统 Toggle。
    /// 「显示交易」「非主力合约」共用同一样式。
    private struct EntryColonToggle: View {
        let scheme: ColorScheme
        let title: String
        @Binding var isOn: Bool
        /// 彩色图标（与其他入口胶囊同款 12 号 SF Symbol）
        let systemImage: String
        let iconTint: Color
        /// 点击时回调（在切换前）：供页面收起成交明细浮层
        var onTap: (() -> Void)? = nil
        @State private var hovering = false

        var body: some View {
            Button {
                onTap?()
                isOn.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(iconTint)
                    Text("\(title)：\(isOn ? "开" : "关")")
                        .font(AppTheme.dimFont)
                        .foregroundColor(AppTheme.primary(scheme))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(hovering ? AppTheme.sidebarHover(scheme) : Color.clear)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .onHover { hovering = $0 }
        }
    }

    /// 第 2 步的「点这里」链接：点击打开账户信息弹窗（用户信息输入与说明都在弹窗里）
    private var accountEntryLink: some View {
        Button {
            self.dialog = .account
        } label: {
            Text("点这里")
                .font(.system(size: Self.guideFontSize))
                .foregroundColor(AppTheme.link)
                .underline()
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    /// 用户信息说明（原第 2 步问号内容，现显示在账户信息弹窗的用户信息输入区下方）
    private var accountHelpText: String {
        "填写快期（天勤）账号的注册手机号与密码，客户端用它登录模拟交易账户。输入完成即自动保存。"
    }

    // MARK: - 第 3 步 Token 申请入口与申请记录弹窗

    /// 第 3 步 Token 的三种状态（决定弹窗里是否显示「申请 Token」按钮）：可直接申请 / 已提交待审核 / 已有生效 Token
    private enum TokenCapsuleState {
        case notApplied
        case pending
        case active
    }

    /// 已提交未审核、或已有有效 Token 时不再提供「申请 Token」按钮（重复提交同一用途无意义）。
    private var tokenCapsuleState: TokenCapsuleState {
        let status = appState.tokenStatus
        // 后端只在本地确实持有凭据时才报「已通过…已加密保存」；
        // 「已通过，但服务器未返回 token」还没拿到，继续按可申请对待
        if status.contains("已通过") && !status.contains("未返回") { return .active }
        // 旧数据可能没有 token_id，凭据本身仍在，按有效处理
        if appState.activeTokenId != nil { return .active }
        // 待审核的两种文案：「待审核」「已提交申请，等待服务器审核」
        if status.contains("审核") { return .pending }
        // 刚申请完、后端还未推送记录时，状态文案之外的兜底
        if appState.tokenRecords.first?.status == "pending" { return .pending }
        return .notApplied
    }

    /// 第 3 步的「点这里」链接：点击打开 Token 申请记录弹窗（说明与申请按钮都在弹窗里）
    private var tokenEntryLink: some View {
        Button {
            showTokenRecords = true
        } label: {
            Text("点这里")
                .font(.system(size: Self.guideFontSize))
                .foregroundColor(AppTheme.link)
                .underline()
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // 快速开始弹窗不再检查 / 展示 Token 状态：原先的 tokenHint / tokenHintColor
    // 已随「弹窗只做引导」删掉，Token 审批状态只在 Token 申请记录弹窗里展示。

    /// 走与后端 Token 申请相同的入口：说明留默认值，提交后由后端事件刷新状态
    private func applyToken() {
        guard !tokenRequesting else { return }
        tokenRequesting = true
        Task {
            _ = await appState.requestTokenResult(description: "iTrader 智能交易系统")
            tokenRequesting = false
        }
    }

    // MARK: - 第 3 步 Token 申请记录弹窗

    private static let tokenTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// 申请记录弹窗：第 3 步「点这里」打开；展示状态、说明（原问号内容）与记录列表；
    /// 未申请时在弹窗底部提供「申请 Token」按钮。
    private var tokenRecordsDialog: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 标题行右侧就放刷新与关闭：记录列表占满剩余高度，底部不再单独留一行按钮
            HStack(spacing: 10) {
                Text("Token 申请记录")
                    .font(AppTheme.bodyFont.weight(.semibold))
                    .foregroundColor(AppTheme.ink(scheme))
                Spacer(minLength: 12)
                AppButton("刷新状态", variant: .secondary, size: .inline) {
                    appState.refreshTokenStatus()
                }
                AppButton("关闭", variant: .secondary, size: .inline) {
                    showTokenRecords = false
                }
            }

            Text(appState.tokenStatus.isEmpty ? "未申请" : appState.tokenStatus)
                .font(AppTheme.dimFont.weight(.semibold))
                .foregroundColor(tokenStatusColor)

            // 原第 3 步问号里的说明：随弹窗展示
            Text(tokenHelpText)
                .font(AppTheme.dimFont)
                .foregroundColor(AppTheme.dim(scheme))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            HairlineDivider()

            if appState.tokenRecords.isEmpty {
                Text("暂无申请记录")
                    .font(AppTheme.dimFont)
                    .foregroundColor(AppTheme.dim(scheme))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(appState.tokenRecords.enumerated()), id: \.element.id) { index, record in
                            if index > 0 { HairlineDivider() }
                            // 记录按申请时间倒序（最新在前），正序编号才是「历史第几笔」
                            tokenRecordRow(
                                index: appState.tokenRecords.count - index,
                                record: record
                            )
                        }
                    }
                }
                // 记录多时弹窗内滚动，避免窗口被撑高
                .frame(maxHeight: 320)
            }

            // 未申请时保留申请入口（原胶囊点文字即申请的能力移到弹窗里）
            if tokenCapsuleState == .notApplied {
                HStack {
                    Spacer(minLength: 0)
                    AppButton(tokenRequesting ? "申请中..." : "申请 Token",
                              variant: .primary, size: .inline, disabled: tokenRequesting) {
                        applyToken()
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { appState.startTokenPolling() }
        .onDisappear { appState.stopTokenPolling() }
    }

    private func tokenRecordRow(index: Int, record: TokenRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(index)")
                .font(AppTheme.dimFont)
                .foregroundColor(AppTheme.dim(scheme))
                // 编号是两位以上时不再固定宽度，避免被截断
                .frame(minWidth: 24, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                Text(record.description.isEmpty ? "（无说明）" : record.description)
                    .font(AppTheme.dimFont)
                    .foregroundColor(AppTheme.ink(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Text(tokenRecordTimeLine(record))
                    .font(AppTheme.dimFont)
                    .foregroundColor(AppTheme.dim(scheme))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(record.statusText)
                .font(AppTheme.dimFont.weight(.semibold))
                .foregroundColor(tokenRecordColor(record.status))
        }
        .padding(.vertical, 10)
    }

    /// 记录行的时间行：缺字段时用占位符，避免出现 1970 年这种假时间
    private func tokenRecordTimeLine(_ record: TokenRecord) -> String {
        let created = record.createdAt.map { Self.tokenTimeFormatter.string(from: $0) } ?? "—"
        guard let expiresAt = record.expiresAt else { return "申请 \(created)" }
        return "申请 \(created)，过期 \(Self.tokenTimeFormatter.string(from: expiresAt))"
    }

    private func tokenRecordColor(_ status: String) -> Color {
        switch status {
        case "approved": return AppTheme.success(scheme)
        case "rejected": return AppTheme.danger(scheme)
        default: return AppTheme.warning(scheme)
        }
    }

    /// 状态语义色与「Token 管理」页 statusColor 一致
    private var tokenStatusColor: Color {
        let text = appState.tokenStatus
        if text.isEmpty || text == "未申请" { return AppTheme.warning(scheme) }
        if text.contains("已通过") { return AppTheme.success(scheme) }
        if text.contains("失败") || text.contains("错误") { return AppTheme.danger(scheme) }
        return AppTheme.warning(scheme)
    }

    // MARK: - 步骤 1 注册 / 下载浮层（官网注册地址 + 手机端 / App Store / Windows 下载地址）

    /// 浮层宽度：App Store 那行链接最长，窄了会折成两行
    private static let downloadLinksWidth: CGFloat = 660
    /// 浮层与「点这里」链接的竖直间距
    private static let downloadLinksGap: CGFloat = 8
    /// 浮层距视口左 / 右 / 下边缘的最小留白
    private static let downloadLinksEdge: CGFloat = 16

    /// 注册 / 下载浮层：锚定在第 1 步「点这里」链接下方弹出（同页顶入口浮层形态），
    /// 带全透明遮罩、无标题行，点浮层外空白收起。
    private func downloadLinksOverlay() -> some View {
        GeometryReader { proxy in
            // anchor 是 .global 坐标，换算到浮层（overlay）本地坐标
            let local = CGRect(
                x: downloadLinkAnchor.minX - proxy.frame(in: .global).minX,
                y: downloadLinkAnchor.minY - proxy.frame(in: .global).minY,
                width: downloadLinkAnchor.width,
                height: downloadLinkAnchor.height
            )
            let layout = Self.downloadLinksLayout(size: proxy.size, anchor: local,
                                                 contentHeight: downloadContentHeight)
            ZStack(alignment: .topLeading) {
                // 遮罩覆盖整页（含下层快速开始弹窗），点空白收起
                PopupScrimButton { showDownloadLinks = false }

                downloadLinksCard
                    .frame(width: layout.width, alignment: .leading)
                    .padding(.leading, layout.left)
                    .padding(.top, layout.top)
                    .zIndex(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 浮层几何量：贴链接下方 8pt，水平按链接所在半区决定展开方向（左半区向右展开、右半区向左展开）并钳进视口；
    /// 下方空间不足时上收，保证整张卡片留在视口内。
    private static func downloadLinksLayout(
        size: CGSize, anchor: CGRect, contentHeight: CGFloat
    ) -> (left: CGFloat, top: CGFloat, width: CGFloat) {
        let edge = Self.downloadLinksEdge
        let width = min(Self.downloadLinksWidth, max(size.width - edge * 2, 320))
        // 首帧锚点还没上报：水平居中兜底
        let left = PopupAnchorLayout.left(
            anchor: anchor, cardWidth: width, viewportWidth: size.width, edge: edge
        )
        guard !anchor.isEmpty else { return (left, edge + 44, width) }

        let cardHeight = max(contentHeight, 40)
        let maxTop = max(edge, size.height - cardHeight - edge)
        let top = min(anchor.maxY + Self.downloadLinksGap, maxTop)
        return (left, top, width)
    }

    /// 浮层卡片：无标题行（对齐快速开始弹窗），只铺链接行；
    /// 字号与行距都取快速开始引导的正文字号（14）与步骤间距（12）。
    private var downloadLinksCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            linkRow("官网注册：", "https://account.shinnytech.com/", size: Self.guideFontSize)
            linkRow("手机端：", "https://www.shinnytech.com/products/app", size: Self.guideFontSize)
            // App Store 是手机端 iOS 渠道的子项，保留 Qt 版的 4 空格缩进
            linkRow("    App Store：",
                    "https://itunes.apple.com/us/app/快期小q/id1187762307?l=zh&ls=1&mt=8",
                    size: Self.guideFontSize)
            linkRow("Windows：", "https://www.shinnytech.com/products/q73", size: Self.guideFontSize)
        }
        .padding(12)
        .background(GeometryReader { geo in
            Color.clear.preference(key: DownloadLinksContentHeightKey.self, value: geo.size.height)
        })
        .hudPopupCardBackground(cornerRadius: 14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 24, y: 10)
        // 卡片整块吃掉点击：点在留白处不穿透到捕获层。
        // 用 simultaneousGesture 而不是 onTapGesture——后者独占手势，会把链接文字的
        // 拖选（选中复制）一并吃掉，链接就没法选中了
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .simultaneousGesture(TapGesture().onEnded {})
        .onExitCommand { showDownloadLinks = false }
    }

    // MARK: - 账户信息弹窗顶部的用户信息输入区（原第 2 步弹窗内容；手机号 / 密码 / 眼睛 / 测试连接）

    private var accountEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            accountEditorRow()
            if !accountHint.isEmpty {
                Text(accountHint)
                    .font(AppTheme.bodyFont)
                    .foregroundColor(accountHasError ? AppTheme.danger(scheme) : AppTheme.success(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !testHint.isEmpty {
                Text(testHint)
                    .font(AppTheme.bodyFont)
                    .foregroundColor(testHintError ? AppTheme.danger(scheme) : AppTheme.success(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 原第 2 步问号里的说明：随账户信息弹窗展示
            Text(accountHelpText)
                .font(AppTheme.dimFont)
                .foregroundColor(AppTheme.dim(scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 用户信息输入行：手机号 / 密码 / 测试连接同排（原「填入快期/天勤用户信息」标题行与分隔线已去掉）；
    /// 标签左对齐自然宽；密码标签前多留一段空白，和手机号输入框拉开距离
    private func accountEditorRow() -> some View {
        HStack(spacing: 8) {
            fieldLabel("手机号：")
            AppTextField(placeholder: "手机号", text: $phone, onCommit: saveAccountIfChanged)
                .frame(width: Self.accountInputWidth)
            fieldLabel("密码：")
                .padding(.leading, 16)
            passwordField()
            AppButton(testing ? "测试中..." : "测试连接", variant: .secondary, size: .inline, disabled: testing) {
                testConnection()
            }
        }
    }

    /// 弹窗内字段标签：左对齐自然宽，整行控件依次从左往右排
    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(AppTheme.bodyFont)
            .foregroundColor(AppTheme.ink(scheme))
    }

    private func passwordField() -> some View {
        // 已存密码且未输入新密码时，用自绘圆点表示「密码已设置」：
        // placeholder 是浅灰辅助色，看起来像未填写的提示，不像真实密码。
        // 明文模式下若取回密码失败（password 仍为空）也保留圆点，避免误以为密码被清空
        let showMask = hasStoredPassword && password.isEmpty
        return HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                if showMask { storedPasswordMask }
                // 输入框放在上层且保持透明背景，聚焦时的插入点才能压在圆点之上
                Group {
                    if passwordVisible {
                        TextField("", text: $password)
                    } else {
                        SecureField("", text: $password)
                    }
                }
                .textFieldStyle(.plain)
                .font(AppTheme.bodyFont)
                .focused($passwordFocused)
                .onSubmit { saveAccountIfChanged() }
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, minHeight: 36)
            eyeButton
        }
        // 固定宽度（含眼睛按钮）：整行按内容排，弹窗宽度自适应时以这一行的自然宽为准
        .frame(width: Self.accountPasswordWidth)
        .background(AppTheme.inputBg(scheme))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
        .onChange(of: passwordFocused) { _, focused in
            // 失焦同样视为输入完成
            if !focused { saveAccountIfChanged() }
        }
    }

    /// 手机号与密码输入框固定宽度（密码框含眼睛按钮）
    private static let accountInputWidth: CGFloat = 200
    private static let accountPasswordWidth: CGFloat = 200

    /// 已存密码的自绘掩码：按真实密码长度绘制圆点（后端只回传长度，不回传明文），
    /// 尺寸对齐设计稿——直径 6.5pt、中心间距 9pt
    private var storedPasswordMask: some View {
        let count = storedPasswordLength > 0 ? storedPasswordLength : 10
        return HStack(spacing: 2.5) {
            ForEach(0..<count, id: \.self) { _ in
                Circle()
                    .fill(AppTheme.ink(scheme))
                    .frame(width: 6.5, height: 6.5)
            }
        }
        .allowsHitTesting(false)
    }

    /// 眼睛图标按钮：图标表示点击后的效果（隐藏时睁眼=查看，明文时闭眼=隐藏）；
    /// 内嵌在密码输入框右侧（无独立底色与边框）
    private var eyeButton: some View {
        Button {
            let nextVisible = !passwordVisible
            if nextVisible && password.isEmpty && hasStoredPassword {
                Task {
                    let simId = appState.accounts.first(where: { $0.kind == "sim" })?.id
                    let savedPwd = await appState.getAccountPassword(accountId: simId, kind: "sim", field: "tq_password")
                    if !savedPwd.isEmpty {
                        password = savedPwd
                        revealedPassword = savedPwd
                    }
                    passwordVisible = true
                }
            } else {
                passwordVisible = nextVisible
            }
        } label: {
            Image(systemName: passwordVisible ? "eye.slash" : "eye")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 16, height: 16)
                .foregroundColor(AppTheme.link)
                .frame(width: 40, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    /// Token 说明文案（原第 3 步问号内容，现显示在申请记录弹窗里；与 WinUI 壳逐字一致）
    private var tokenHelpText: String {
        "客户端连接服务器需要有效的 Token。点「申请 Token」直接向服务器提交申请，"
        + "等待审批通过后客户端会自动领取并保存；申请记录在下方查看。"
    }

    // MARK: - 品种说明（页顶行情品种弹层下部显示）

    /// 品种说明文案（原第 4 步问号内容）：模拟账户范围说明 + 可选品种数量，现在显示在行情品种弹窗下部
    private var symbolHelpText: String {
        let note = "提示：模拟帐户不支持组合/套利和期权交易，仅国内商品和股指国债。"
        guard !appState.serverSymbols.isEmpty else { return note }
        return note + "\n共 \(appState.serverSymbols.count) 个品种，选择一个订阅，选中即生效"
    }

    /// 页顶行情品种弹层选择品种时，同步保存模拟账户的交易品种（原第 4 步的职责）：
    /// 账户尚未建立时仅本地选中，随第 2 步首次保存一并提交
    private func saveAccountSymbolSelection(_ symbol: String) {
        guard kind == .sim else { return }
        selectedSymbol = symbol
        guard let sim = appState.accounts.first(where: { $0.kind == "sim" }) else { return }
        Task {
            await appState.runAction(method: "accounts.save", params: [
                "kind": "sim",
                "account_id": sim.id,
                "symbols": symbol.isEmpty ? [] : [symbol],
            ])
            if !appState.lastActionError.isEmpty {
                alert = .inputError(appState.lastActionError)
            }
        }
    }

    // MARK: - 策略区（策略选择走页顶策略按钮弹层，快速开始第 5 步只留「点这里」入口）

    /// 策略区状态行：只保留获取中 / 尚未获取等瞬时状态，策略弹层展示用
    private var strategyHint: String {
        if appState.strategiesFetching { return "正在获取策略..." }
        if !strategyError.isEmpty { return "" }
        if !appState.serverStrategies.isEmpty { return "" }
        return "尚未获取策略"
    }

    /// 策略获取失败的错误详情（空串 = 没失败）：策略弹层里另起一行红字显示在「获取策略失败：」下方
    private var strategyError: String {
        AppState.fetchFailureDetail(appState.strategiesMessage)
    }

    /// 策略选中/取消即生效：只提交 strategy（取消时传空串清除），symbols 等字段沿用已有值
    private func saveStrategySelection() {
        guard let sim = appState.accounts.first(where: { $0.kind == "sim" }) else { return }
        Task {
            await appState.runAction(method: "accounts.save", params: [
                "kind": "sim",
                "account_id": sim.id,
                "strategy": selectedStrategy,
            ])
            if !appState.lastActionError.isEmpty {
                alert = .inputError(appState.lastActionError)
            }
        }
    }

    /// 策略弹层里选中/取消策略：模拟页走页面内的 selectedStrategy（与第 5 步同源），
    /// 实盘页直接写当前账户的策略；取消传空串清除
    private func applyStrategyFromPopup(_ strategyId: String) {
        if kind == .sim {
            selectedStrategy = strategyId
            saveStrategySelection()
            return
        }
        guard let account = currentAccount else { return }
        Task {
            await appState.runAction(method: "accounts.save", params: [
                "kind": "live",
                "account_id": account.id,
                "strategy": strategyId,
            ])
            if !appState.lastActionError.isEmpty {
                alert = .inputError(appState.lastActionError)
            }
        }
    }

    /// 乘数改值即保存（策略弹层里改值走这里）：只提交 lot_multiplier，其余字段沿用已有值
    private func saveMultiplierIfChanged() {
        var text = lotMultiplier.trimmingCharacters(in: .whitespaces)
        // 空串视作回到默认值 1；仓位管理不可关闭，最小为 1
        if text.isEmpty { text = "1" }
        if lotMultiplier != text { lotMultiplier = text }
        let mult = max(1, Int(text) ?? 1)
        if lotMultiplier != String(mult) { lotMultiplier = String(mult) }
        guard let sim = appState.accounts.first(where: { $0.kind == "sim" }) else {
            // 账户尚未建立：值暂存在本地，随第 2 步首次保存一并提交
            multiplierHint = ""
            return
        }
        guard sim.lotMultiplier != mult else {
            multiplierHint = ""
            return
        }
        // 已有保存在途：这次不并发发请求，循环结束后会比对框里的最新值再补一次
        guard !multiplierSaving else { return }
        multiplierSaving = true
        Task {
            var target = mult
            while true {
                await appState.runAction(method: "accounts.save", params: [
                    "kind": "sim",
                    "account_id": sim.id,
                    "lot_multiplier": target,
                ])
                if !appState.lastActionError.isEmpty {
                    multiplierHint = appState.lastActionError
                    multiplierHintError = true
                    break
                }
                multiplierHint = "已保存"
                multiplierHintError = false
                // 连点加减号：保存期间框里可能又变了，补存到与框内一致为止
                let latestText = lotMultiplier.trimmingCharacters(in: .whitespaces)
                let latest = latestText.isEmpty ? 1 : max(1, Int(latestText) ?? 1)
                if latest == target { break }
                target = latest
            }
            multiplierSaving = false
        }
    }

    // MARK: - 数据与动作

    /// 用已存模拟账户回填（后端不回传密码，密码留空 = 沿用旧值）；
    /// 手机号在未被编辑时跟随 accounts 刷新，避免覆盖正在输入的内容
    private func fillFromAccount() {
        guard let sim = appState.accounts.first(where: { $0.kind == "sim" }) else {
            hasStoredPassword = false
            storedPasswordLength = 0
            return
        }
        // 后端不回传密码，但会返回「是否已设置」与长度，用于按真实长度绘制掩码圆点
        hasStoredPassword = sim.hasTqPassword
        storedPasswordLength = sim.tqPasswordLength
        if phone.isEmpty || phone == lastAccountPhone {
            phone = sim.tqAccount
        }
        lastAccountPhone = sim.tqAccount
        if let first = sim.symbols.first {
            selectedSymbol = first
            if !appState.serverSymbols.contains(first) && keptSymbols.isEmpty {
                keptSymbols = [first]
            }
        }
        if !sim.strategy.isEmpty {
            selectedStrategy = sim.strategy
        } else {
            preselectDefaultStrategyIfNeeded()
        }
        // 乘数跟随已存值：保存请求在途时不回填，避免刚点出来的值被旧值盖掉
        if !multiplierSaving {
            lotMultiplier = String(max(1, sim.lotMultiplier))
        }
    }

    /// 新建账户时预选服务器管理页「设为默认」的交易策略：还没有模拟账户、且尚未选过时生效；
    /// 用户主动取消选择（空串）后不再被顶回默认值
    private func preselectDefaultStrategyIfNeeded() {
        let hasSim = appState.accounts.contains { $0.kind == "sim" }
        guard !hasSim, selectedStrategy.isEmpty,
              let defaultStrategy = appState.serverStrategies.first(where: { $0.isDefault }) else {
            return
        }
        selectedStrategy = defaultStrategy.id
    }

    private var hasOptions: Bool {
        !appState.serverSymbols.isEmpty || !keptSymbols.isEmpty
    }

    /// 输入完成即保存（回车或失焦）：手机号/密码任一有变化就提交。
    /// 信息还不完整时静默跳过（不打断输入），失败才在行下方提示。
    private func saveAccountIfChanged() {
        let account = phone.trimmingCharacters(in: .whitespaces)
        if phone != account { phone = account }
        guard !account.isEmpty else {
            accountHint = ""
            return
        }

        // 眼睛按钮取回的已存明文不算用户修改，避免失焦时把同一密码再提交一遍
        let newPassword = password == revealedPassword ? "" : password
        let isNew = !appState.accounts.contains { $0.kind == "sim" }
        // 新账户必须设置密码；已存且已有密码的账户留空沿用旧密码（后端约定）
        guard !newPassword.isEmpty || (!isNew && hasStoredPassword) else {
            accountHint = ""
            return
        }

        let sim = appState.accounts.first(where: { $0.kind == "sim" })
        let multText = lotMultiplier.trimmingCharacters(in: .whitespaces)
        let mult = multText.isEmpty ? 1 : max(1, Int(multText) ?? 1)
        let multChanged = (sim?.lotMultiplier ?? 0) != mult
        guard sim?.tqAccount != account || !newPassword.isEmpty || multChanged else {
            accountHint = ""
            return
        }

        var params: [String: Any] = [
            "kind": "sim",
            "label": "模拟账户",
            "tq_account": account,
            "lot_multiplier": max(1, mult),
        ]
        if let sim {
            params["account_id"] = sim.id
        }
        if !newPassword.isEmpty { params["tq_password"] = newPassword }
        // 账户尚未建立时品种/策略只在本地选中，随首次保存一起提交
        if hasOptions && !selectedSymbol.isEmpty {
            params["symbols"] = [selectedSymbol]
        }
        if !selectedStrategy.isEmpty {
            params["strategy"] = selectedStrategy
        }

        Task {
            let newPasswordLength = newPassword.count
            await appState.runAction(method: "accounts.save", params: params)
            if appState.lastActionError.isEmpty {
                accountHint = "已保存"
                accountHasError = false
                if newPasswordLength > 0 {
                    password = ""
                    revealedPassword = ""
                    hasStoredPassword = true
                    storedPasswordLength = newPasswordLength
                    // 输入框已清空、改为沿用已存密码：落库的是刚验证过的那份就继续保持绿色
                    appState.settleVerifiedTqCredentials(afterSavingPassword: newPassword, for: account)
                }
            } else {
                accountHint = appState.lastActionError
                accountHasError = true
            }
        }
    }

    private func testConnection() {
        let account = phone.trimmingCharacters(in: .whitespaces)
        guard !account.isEmpty else {
            setTestHint("手机号不能为空", isError: true)
            return
        }
        guard !password.isEmpty || hasStoredPassword else {
            setTestHint("密码不能为空", isError: true)
            return
        }
        testing = true
        setTestHint("", isError: false)
        let simId = appState.accounts.first(where: { $0.kind == "sim" })?.id
        Task {
            let message = await appState.testTqAuth(account: account, password: password, accountId: simId)
            testing = false
            // 弹层开着时不再叠 alert，结果就地显示在弹窗里；
            // 验证通过的凭据由 AppState 记下，胶囊文字据此变绿
            setTestHint(message, isError: message.hasPrefix("连接失败"))
        }
    }

    private func setTestHint(_ message: String, isError: Bool) {
        testHint = message
        testHintError = isError
    }
}

// MARK: - 品种分类与过滤器

/// 品种分类：模拟账户只支持国内商品与中金所股指 / 国债。
/// 服务器只给品种代码与中文名、没有分类字段，因此按代码判断——
/// 中金所里 IF/IH/IC/IM 是股指，T/TF/TS/TL 是国债，其余都归国内商品。
enum SymbolCategory {
    case commodity
    case index
    case bond

    private static let indexCodes: Set<String> = ["IF", "IH", "IC", "IM"]
    private static let bondCodes: Set<String> = ["T", "TF", "TS", "TL"]

    /// 完整合约（SHFE.au2510）取品种码；裸品种码（RB）直接查表。空串归国内商品
    static func of(_ symbol: String) -> SymbolCategory {
        let code = symbol.split(separator: ".").last.map(String.init) ?? symbol
        let product = String(code.prefix { $0.isLetter }).uppercased()
        if indexCodes.contains(product) { return .index }
        if bondCodes.contains(product) { return .bond }
        return .commodity
    }
}

/// 弹窗顶部的过滤器：「全部品种」+ 三个品类，单选
enum SymbolFilter: String, CaseIterable, Identifiable {
    case all
    case commodity
    case index
    case bond

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部品种"
        case .commodity: return "国内商品"
        case .index: return "股指"
        case .bond: return "国债"
        }
    }

    var category: SymbolCategory? {
        switch self {
        case .all: return nil
        case .commodity: return .commodity
        case .index: return .index
        case .bond: return .bond
        }
    }

    func matches(_ symbol: String) -> Bool {
        guard let category else { return true }
        return SymbolCategory.of(symbol) == category
    }

    func count(in symbols: [String]) -> Int {
        symbols.filter { matches($0) }.count
    }
}

// MARK: - 品种列表高度（弹窗自适应用）

/// 收集换行后品种胶囊列表的真实高度（弹窗据此自适应高度）。
/// 行情品种弹层用。
struct SymbolListHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - 弹窗（对应 Qt QMessageBox）

enum ActiveAlert: Identifiable {
    case inputError(String)
    case testResult(message: String)
    case accountSaved

    var id: String {
        switch self {
        case .inputError(let msg): return "error-\(msg)"
        case .testResult(let msg): return "test-\(msg)"
        case .accountSaved: return "account-saved"
        }
    }

    var title: String {
        switch self {
        case .inputError: return "输入错误"
        case .testResult: return "测试连接"
        case .accountSaved: return "保存成功"
        }
    }

    var message: String {
        switch self {
        case .inputError(let msg): return msg
        case .testResult(let msg): return msg
        case .accountSaved: return "实盘账户已保存"
        }
    }
}

// MARK: - 单选 radio 行

struct RadioRow: View {
    let symbol: String
    @Binding var isOn: Bool
    /// true 时行尾 Spacer 撑满（网格单元整行可点）；false 时仅内容宽（同一行多个 radio 依次排列）
    var expanding = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button {
            isOn = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isOn ? "largecircle.fill.circle" : "circle")
                    .foregroundColor(isOn ? AppTheme.primary(scheme) : AppTheme.dim(scheme))
                Text(symbol)
                    .font(AppTheme.bodyFont)
                    .foregroundColor(AppTheme.ink(scheme))
                    .lineLimit(1)
                if expanding {
                    Spacer(minLength: 0)
                }
            }
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }
}

// MARK: - 品种胶囊（单选，无 radio 圆点）

/// 品种胶囊：选中态实心主题色、未选描边；整颗按钮可点，点击切换选中（再点已选中的取消）。
/// label 为显示文本（如「CU｜沪铜」），选中语义仍由外层 symbol 比较决定。
/// 文字对齐官网正文：13pt 常规字重（同「天勤官网：」行），未选中沿用深色。
struct SymbolCapsule: View {
    let label: String
    @Binding var isOn: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(label)
                .font(AppTheme.dimFont)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 30)
                .foregroundColor(fgColor)
                .background(bgColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 15)
                        .stroke(borderColor, lineWidth: 1)
                )
                .cornerRadius(15)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerCursor()
    }

    // 选中态与 hover 态同款：淡底 + 描边 + 常规字色，不用实心主色高亮
    private var fgColor: Color { AppTheme.ink(scheme) }

    private var bgColor: Color {
        (isOn || hovering) ? AppTheme.sidebarHover(scheme) : .clear
    }

    private var borderColor: Color {
        (isOn || hovering) ? AppTheme.dim(scheme) : AppTheme.hairline(scheme)
    }
}
