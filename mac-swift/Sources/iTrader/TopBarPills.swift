import SwiftUI
import iTraderCore

// MARK: - 顶栏药丸三区排列（照搬 X-iTrader-Server 的 TopBarOrder.swift + PillStrip）

/// 三个区：左贴边、居中、右贴边。区之间空白可拖窗。
enum ToolbarZone: CaseIterable, Hashable {
    case lead, center, trailing
}

/// 标题行可排序的药丸项。字符串 rawValue 直接落 JSON，新增项由 sanitized 补齐。
/// 客户端项：窗控三枚 + 页面导航三枚（居中，互斥选中）+ 服务器状态 +
/// 自动交易 / 版本 / 更多（⋯：用户手册与系统设计）/ 主题。
enum TopBarPill: String, CaseIterable, Codable, Identifiable {
    case minimize, zoom, quit
    case navDashboard, navSim, navLive, navLog
    case server
    case autoTrade, refresh, faq, version, more, theme

    var id: String { rawValue }

    /// 导航药丸与侧栏路由一一对应；点击即切换页面（见 RootView）。
    /// navDashboard 是历史存档项：仪表盘已移除，该药丸不再显示（见 pillView），
    /// 但 case 保留以兼容旧存档解码。
    var route: AppRoute? {
        switch self {
        case .navDashboard: return nil
        case .navSim: return .sim
        case .navLive: return .live
        case .navLog: return .log
        default: return nil
        }
    }

    /// 默认三区：窗控贴左、页面导航居中、服务器与动作贴右。
    /// 服务器状态胶囊并入右区：导航进驻中区后顶部宽度不够再放它。
    /// 窗控顺序照系统红绿灯：退出(红) · 最小化(黄) · 全屏(绿)，色值见
    /// HUDTheme.trafficRed/Yellow/Green；版本紧贴全屏，构建号一眼可见，点它查更新。
    /// 「⋯」跟在导航之后：窗口级低频入口（移到显示器 / 设置 / 日志 / 两份文档）
    /// 与导航同排，不挤右侧动作区。
    /// 仪表盘药丸（navDashboard）已移除，默认中区不再含它。
    /// 系统日志（navLog）已收进「⋯」菜单，默认中区不再含它，case 保留兼容旧存档。
    static let defaultLead: [TopBarPill] = [.quit, .minimize, .zoom, .version]
    static let defaultCenter: [TopBarPill] = [.navSim, .navLive, .more]
    /// 右区按「操作 → 常见问题 → 状态 → 主题」排：自动交易是高频动作放最前，
    /// 常见问题紧跟其后（放在服务器信息之前），服务器状态随后，主题是低频的窗口级入口靠右。
    static let defaultTrailing: [TopBarPill] = [.autoTrade, .faq, .server, .theme]
    /// 右区更早的默认序：旧迁移只归一还停在这段的存档，用户拖过的排列不动。
    static let legacyDefaultTrailing: [TopBarPill] = [.server, .autoTrade, .version, .theme]
    /// 加入「常见问题」之前的右区默认（三项）：retuneTail 用它保持原有的项数守卫语义。
    static let preFaqDefaultTrailing: [TopBarPill] = [.autoTrade, .server, .theme]
    /// 本次改序前的完整默认（版本在右区末尾、⋯ 在左区末尾）：整体快照仍等于
    /// 它时跟随新默认，用户拖过的排列原样保留。
    static var previousArrangement: (order: [TopBarPill], leadEnd: Int, centerEnd: Int) {
        let lead: [TopBarPill] = [.quit, .minimize, .zoom, .more]
        let center: [TopBarPill] = [.navSim, .navLive]
        let trailing: [TopBarPill] = [.autoTrade, .server, .theme, .version]
        return (lead + center + trailing, lead.count, lead.count + center.count)
    }
    /// 换存档键时按新语义重新归位的项（只有窗控三枚；⋯ 不参与，
    /// 它有自己的位置迁移，见 TopBarOrderStore.init）
    /// 旧存档遗留、不再显示的项：仍占存档位（兼容旧档解码），但不参与
    /// 「排列是否仍是默认序」的判定，见 TopBarLayout.projecting。
    static let hiddenLegacy: [TopBarPill] = [.navDashboard, .navLog, .refresh]
    static let controls: [TopBarPill] = [.quit, .minimize, .zoom]
    static var defaults: [TopBarPill] { defaultLead + defaultCenter + defaultTrailing }

    /// 能否收进「⋯」：除窗控（退出/最小化/全屏）、页面导航（模拟/实盘）与
    /// 「⋯」自身之外的顶栏项。窗控收起来会让用户找不到退出入口，导航收起来
    /// 会让页面切换无处可点，这两类始终留在顶栏；状态与动作类项可以收纳。
    var isCollapsible: Bool {
        switch self {
        case .quit, .minimize, .zoom, .navSim, .navLive, .more,
             .navDashboard, .navLog, .refresh:
            return false
        case .server, .autoTrade, .faq, .version, .theme:
            return true
        }
    }

    /// 「⋯」浮层里已收纳项的标题。浮层不承载实时状态（进度条、连接情况），
    /// 只给一个能认出是哪颗药丸的通用名称；主题这类随状态变的项取中性说法。
    var menuTitle: String {
        switch self {
        case .minimize: return "最小化"
        case .zoom: return "全屏"
        case .quit: return "退出"
        case .navSim: return "模拟交易"
        case .navLive: return "实盘交易"
        case .server: return "服务器"
        case .faq: return "常见问题"
        case .autoTrade: return "自动交易"
        case .version: return "版本"
        case .more: return "更多"
        case .theme: return "主题"
        case .navDashboard, .navLog, .refresh: return rawValue
        }
    }

    /// 「⋯」浮层里已收纳项的图标，与顶栏药丸一致
    var menuSymbol: String {
        switch self {
        case .minimize, .zoom, .quit: return "circle.fill"
        case .navSim: return "bolt.fill"
        case .navLive: return "chart.line.uptrend.xyaxis"
        case .server: return "cellularbars"
        case .faq: return "questionmark.circle"
        case .autoTrade: return "bolt.fill"
        case .version: return "info.circle"
        case .more: return "ellipsis"
        case .theme: return "circle.lefthalf.filled"
        case .navDashboard: return "square.grid.2x2"
        case .navLog: return "doc.text"
        case .refresh: return "arrow.clockwise"
        }
    }

    /// 「⋯」浮层里已收纳项的图标色：与顶栏药丸同一组辨识色（按主题取色）
    func menuTint(_ scheme: ColorScheme) -> Color {
        switch self {
        case .minimize: return HUDTheme.trafficYellow
        case .zoom: return HUDTheme.trafficGreen
        case .quit: return HUDTheme.trafficRed
        case .navSim: return AppTheme.iconSim(scheme)
        case .navLive: return AppTheme.iconLive(scheme)
        case .server: return AppTheme.statusRed
        case .faq, .theme: return AppTheme.iconTheme(scheme)
        case .autoTrade: return AppTheme.success(scheme)
        case .version: return AppTheme.iconDashboard(scheme)
        case .more: return HUDTheme.mutedForeground(scheme == .dark)
        case .navDashboard: return AppTheme.iconDashboard(scheme)
        case .navLog: return AppTheme.iconLog(scheme)
        case .refresh: return AppTheme.iconManual(scheme)
        }
    }

    static var defaultArrangement: (order: [TopBarPill], leadEnd: Int, centerEnd: Int) {
        (defaults, defaultLead.count, defaultLead.count + defaultCenter.count)
    }

    /// 去重 + 补缺失：旧档缺项追加到尾部，位置由用户后续拖动决定。
    static func sanitized(_ order: [TopBarPill]) -> [TopBarPill] {
        var seen = Set<TopBarPill>()
        var clean = order.filter { seen.insert($0).inserted }
        for item in allCases where !seen.contains(item) { clean.append(item) }
        return clean
    }
}

/// 三区顺序仓库：一份全局序 + 两个分界，UserDefaults 里一个 JSON Data。
/// 跨区拖动只挪分界；存全量顺序，运行/信号等动态项按状态显示不影响存档。
@MainActor
final class TopBarOrderStore: ObservableObject {
    @Published private(set) var order: [TopBarPill]
    @Published private(set) var leadEnd: Int
    @Published private(set) var centerEnd: Int
    /// 已收进「⋯」的项：不占顶栏三区的位置，但保留在 `order` 里原来的槽位，
    /// 从「⋯」取回时直接回到原位，不需要另外记原位置。
    @Published private(set) var collapsed: [TopBarPill]

    private let defaults: UserDefaults
    /// v3：窗控按系统红绿灯改为「退出·最小化·全屏」。
    /// v2：导航药丸进驻中区、服务器胶囊并入右区。
    private let storageKey = "window.topBarPillOrder.v3"
    /// 优先还原的旧存档键（新→旧）。升级只升存档键、不动用户排列：
    /// 读不到新键时按顺序回退到旧键，再用 `TopBarLayout.realign` 把窗控
    /// 三项按新语义填回原来的槽位——用户拖过的整体排列因此保留下来。
    /// 历史教训：0.8.13 升 v3 时直接丢弃旧存档，拖动排列被重置回默认。
    private let legacyKeys = ["window.topBarPillOrder.v2", "window.topBarPillOrder.v1"]
    /// 一次性补回标记：0.8.13 已经把 v3 写成默认值的那批用户，靠 v2 补回一次。
    /// 有标记后不再补，否则用户主动拖回默认排列后每次启动都会被旧档覆盖。
    private let adoptedKey = "window.topBarPillOrder.v3.didAdoptLegacy"
    /// 「⋯」位置一次性迁移标记：默认位置改到全屏之后那次，老档只搬一次。
    private let movedMoreKey = "window.topBarPillOrder.v3.didMoveMore"
    /// 右区默认序一次性迁移标记：右区从「服务器·自动交易·版本·主题」
    /// 改为「自动交易·服务器·主题·版本」那次，只归一还停在旧默认序的存档。
    private let retunedTrailingKey = "window.topBarPillOrder.v3.didRetuneTrailing"
    /// 左/中区默认序一次性迁移标记：版本移进左区、⋯ 移进中区那次，
    /// 只迁整体仍等于上一版默认值的存档，用户拖过的排列不动。
    private let retunedLeadCenterKey = "window.topBarPillOrder.v3.didRetuneLeadCenter"

    static let shared = TopBarOrderStore()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let stored = defaults.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        let current: TopBarLayout.Snapshot<TopBarPill>? = stored
            .map { TopBarLayout.Snapshot(order: $0.order, leadEnd: $0.lead, centerEnd: $0.center) }
        let legacy = Self.legacySnapshot(from: defaults, keys: legacyKeys)
            .map { TopBarLayout.Snapshot(order: $0.order, leadEnd: $0.leadEnd, centerEnd: $0.centerEnd) }
        let def = TopBarPill.defaultArrangement
        let resolved = TopBarLayout.resolve(
            current: current,
            // 只认项集完整的旧档：更早的存档缺导航药丸，补齐会落进右区。
            // 新加的 faq 不在旧档里，判定时排除它
            legacy: legacy.flatMap {
                Set($0.order) == Set(TopBarPill.allCases).subtracting([.faq]) ? $0 : nil
            },
            alreadyAdopted: defaults.bool(forKey: adoptedKey),
            defaultArrangement: TopBarLayout.Snapshot(
                order: def.order, leadEnd: def.leadEnd, centerEnd: def.centerEnd
            ),
            controls: TopBarPill.controls
        )
        defaults.set(true, forKey: adoptedKey)

        // 老存档没有后加的「⋯」：直接补缺会落到尾部。先把它插到锚点之前
        // 再补缺（新装档本就含 it，原样返回）。
        let anchored = TopBarLayout.insert(
            .more, before: .autoTrade, in: resolved.snapshot
        )
        // 老存档没有后加的「常见问题」：插到「服务器」之前（已在则原样返回——
        // 用户之后自己把 faq 拖到别处，也不会被每次启动拽回）。
        let withFaq = TopBarLayout.insert(
            .faq, before: .server, in: anchored
        )
        // ⋯ 的默认位置改过：从自动交易之前挪到全屏之后。只迁一次，迁完落标记，
        // 否则用户之后把它拖到别处，每次启动又会被拽回全屏后面。
        // 全新存档（无当前档也无旧档）已经是含 ⋯ 新默认序，别再搬。
        let freshInstall = current == nil && legacy == nil
        let moved: TopBarLayout.Snapshot<TopBarPill>
        let didMove = defaults.bool(forKey: movedMoreKey)
        if didMove || freshInstall {
            moved = withFaq
            defaults.set(true, forKey: movedMoreKey)
        } else {
            moved = TopBarLayout.move(.more, after: .zoom, in: withFaq)
            defaults.set(true, forKey: movedMoreKey)
        }
        let clean = TopBarPill.sanitized(moved.order)
        let lead = min(max(moved.leadEnd, 0), clean.count)
        order = clean
        leadEnd = lead
        centerEnd = min(max(moved.centerEnd, lead), clean.count)
        // 「⋯」收纳列表与排列同一份存档：缺省（老档/新装）即空，解码时剔除
        // 不可收纳项（窗控、导航）与已不显示的旧项。
        collapsed = (stored?.collapsed ?? []).filter { $0.isCollapsible }
        var needsSave = resolved.needsSave || moved.order != resolved.snapshot.order
        // 右区默认序改过：老存档仍停在旧默认序时跟着改一次。只认「尾部恰好是
        // 旧默认右区」的存档——用户拖过的排列不动；标记落盘后不再介入，否则
        // 用户主动拖回旧序每次启动都会被改回去。
        if !defaults.bool(forKey: retunedTrailingKey) {
            defaults.set(true, forKey: retunedTrailingKey)
            let retuned = TopBarLayout.retuneTail(
                TopBarLayout.Snapshot(order: order, leadEnd: leadEnd, centerEnd: centerEnd),
                from: TopBarPill.legacyDefaultTrailing,
                to: TopBarPill.preFaqDefaultTrailing
            )
            if retuned.order != order {
                order = retuned.order
                leadEnd = retuned.leadEnd
                centerEnd = retuned.centerEnd
                needsSave = true
            }
        }
        // 三区默认序改过（版本进左区、⋯ 进中区、右区只剩自动交易/常见问题/服务器/主题）：
        // 可见排列仍等于上一版默认时换成新默认；用户拖过的排列不动。只迁一次，
        // 迁完落标记，避免用户之后刻意拖回旧序每次启动又被改回去。
        if !defaults.bool(forKey: retunedLeadCenterKey) {
            defaults.set(true, forKey: retunedLeadCenterKey)
            let current = TopBarLayout.projecting(
                TopBarLayout.Snapshot(order: order, leadEnd: leadEnd, centerEnd: centerEnd),
                dropping: TopBarPill.hiddenLegacy
            )
            let prev = TopBarPill.previousArrangement
            let prevVisible = TopBarLayout.projecting(
                TopBarLayout.Snapshot(order: prev.order, leadEnd: prev.leadEnd, centerEnd: prev.centerEnd),
                dropping: TopBarPill.hiddenLegacy
            )
            if TopBarLayout.isDefault(current, default: prevVisible) {
                let next = TopBarPill.defaultArrangement
                order = TopBarPill.sanitized(next.order)
                leadEnd = next.leadEnd
                centerEnd = next.centerEnd
                needsSave = true
            }
        }
        if needsSave { save() }
    }

    private static func legacySnapshot(
        from defaults: UserDefaults, keys: [String]
    ) -> (order: [TopBarPill], leadEnd: Int, centerEnd: Int)? {
        for key in keys {
            guard let data = defaults.data(forKey: key),
                  let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
            else { continue }
            return (snapshot.order, snapshot.lead, snapshot.center)
        }
        return nil
    }

    /// 顶栏三区的可见项：已收进「⋯」的项不显示，但仍在 `order` 里占着原槽位，
    /// 取回时自动回到原来的位置。分界仍按 `order` 里的全局索引算。
    var leadZone: [TopBarPill] { Array(order.prefix(leadEnd)).filter { !collapsed.contains($0) } }
    var centerZone: [TopBarPill] {
        Array(order.dropFirst(leadEnd).prefix(centerEnd - leadEnd)).filter { !collapsed.contains($0) }
    }
    var trailingZone: [TopBarPill] { Array(order.dropFirst(centerEnd)).filter { !collapsed.contains($0) } }

    func zoneItems(_ zone: ToolbarZone) -> [TopBarPill] {
        switch zone {
        case .lead: return leadZone
        case .center: return centerZone
        case .trailing: return trailingZone
        }
    }

    /// 把 item 落到目标区可见项的第 visibleIndex 位（插到该位之前）。
    /// 可见切片是全量的子集（已收纳项与动态项可能不显示），这里映射回全局序。
    /// 从「⋯」拖回顶栏时 item 仍在 `collapsed` 里，先摘出来再落位。
    func move(_ item: TopBarPill, to zone: ToolbarZone, visibleIndex: Int, visibleZone: [TopBarPill]) {
        // 锚点必须是「目标区此刻可见、且不是被拖项」的那几枚。调用方传进来的
        // visibleZone 可能仍包含被拖项（它还在 collapsed 里没摘掉），这里统一过滤。
        let anchors = visibleZone.filter { $0 != item && !collapsed.contains($0) }
        guard let oldPos = order.firstIndex(of: item) else { return }
        let wasCollapsed = collapsed.contains(item)
        var next = order
        next.remove(at: oldPos)
        // 摘掉被拖项后，它原位置之后的分界前移。
        var lead = leadEnd - (oldPos < leadEnd ? 1 : 0)
        var center = centerEnd - (oldPos < centerEnd ? 1 : 0)

        // 落在第 visibleIndex 枚锚点之前；越过末尾则接在最后一枚之后。
        // 取到的是锚点在 next 里的全局位置——同一区内的项在全局序里连续，
        // 所以按可见序数出来的位次，直接对应该区可见段内的插入点。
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

        // 落进哪个区，那个区的分界扩一格。
        switch zone {
        case .lead: lead += 1; center += 1
        case .center: center += 1
        case .trailing: break
        }
        next.insert(item, at: min(insertAt, next.count))

        guard next != order || lead != leadEnd || center != centerEnd || wasCollapsed else { return }
        order = next
        leadEnd = lead
        centerEnd = center
        if wasCollapsed {
            collapsed.removeAll { $0 == item }
        }
        save()
    }

    /// 收进「⋯」：只摘出三区显示，`order` 里的槽位原样保留，取回即回原位。
    /// 只有 `isCollapsible` 的项允许收纳，窗控与导航调用这里会直接返回。
    func collapse(_ item: TopBarPill) {
        guard item.isCollapsible, !collapsed.contains(item) else { return }
        collapsed.append(item)
        save()
    }

    /// 从「⋯」取回：按它在 `order` 里保留的槽位回到原来的区与原位。
    func restore(_ item: TopBarPill) {
        guard collapsed.contains(item) else { return }
        collapsed.removeAll { $0 == item }
        save()
    }

    func reset() {
        let arrangement = TopBarPill.defaultArrangement
        order = arrangement.order
        leadEnd = arrangement.leadEnd
        centerEnd = arrangement.centerEnd
        collapsed = []
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(
            Snapshot(order: order, lead: leadEnd, center: centerEnd, collapsed: collapsed)
        ) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private struct Snapshot: Codable {
        var order: [TopBarPill]
        var lead: Int
        var center: Int
        /// 已收进「⋯」的项。老档没有这个字段，按空数组解码。
        var collapsed: [TopBarPill]?

        init(order: [TopBarPill], lead: Int, center: Int, collapsed: [TopBarPill]? = nil) {
            self.order = order
            self.lead = lead
            self.center = center
            self.collapsed = collapsed
        }
    }
}

// MARK: - 三区药丸条：拖动排序 + 空白拖窗

/// 帧缓存盒子：不进 @State，让位动画期间 preference 每帧回流只写这里，
/// 不触发整条药丸条重算（渲染风暴的坑）。
private final class PillFrameBox {
    var value: [String: CGRect] = [:]
}

private struct PillFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct PillZoneFramesKey: PreferenceKey {
    static var defaultValue: [ToolbarZone: CGRect] { [:] }
    static func reduce(value: inout [ToolbarZone: CGRect], nextValue: () -> [ToolbarZone: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// 一行渲染项：稳定 id + 类型擦除后的视图。药丸与拖入占位混排时用。
private struct SlotEntry: Identifiable {
    let id: String
    let view: AnyView
}

/// 药丸条的全局坐标原点（命名坐标系原点在窗口里的位置）。
private struct PillOriginKey: PreferenceKey {
    static var defaultValue: CGPoint { .zero }
    static func reduce(value: inout CGPoint, nextValue: () -> CGPoint) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 顶栏药丸的全局坐标快照（每项 + 三个区）。
///
/// 用途：「⋯」浮层把已收纳的项拖回顶栏时，浮层本身不在药丸条内，
/// 只能靠这份快照算落区与落位。用引用类型而不是 @State：拖动期间 frame
/// 每帧变化，写 @State 会触发整条顶栏重算（渲染风暴的坑，见 PillFrameBox）。
final class TopBarFrameSnapshot {
    var items: [String: CGRect] = [:]
    var zones: [ToolbarZone: CGRect] = [:]
    /// 各区此刻显示在顶栏上的项（按从左到右的实际顺序）：浮层算落位用，
    /// 必须按用户拖过的实际排列，不能按默认序。
    var zoneKeys: [ToolbarZone: [String]] = [:]
}

/// 「⋯」浮层拖回顶栏时的实时预览落位。
///
/// 拖动过程中由浮层每帧写入候选（区 + 区内位次），顶栏据此在对应位置插入一个
/// 空占位、其余药丸实时让开——与顶栏内部拖动时的挤压效果一致。松手时浮层再真正
/// 提交 `move`，预览清空。用引用类型而不是 @State：拖动期间每帧变化，写 @State
/// 会把整条顶栏连带重算（渲染风暴的坑，同 PillFrameBox）。
final class TopBarDropPreview: ObservableObject {
    /// 正在预览的落点；nil 表示当前没有外部拖入。
    @Published var slot: Slot?

    struct Slot: Equatable {
        let zone: ToolbarZone
        let index: Int
    }

    /// 占位宽度：取自被拖药丸的实测宽度，让占位与它等宽，落位时才不跳。
    @Published var width: CGFloat = 0

    func update(zone: ToolbarZone, index: Int, width: CGFloat) {
        if slot == Slot(zone: zone, index: index), self.width == width { return }
        slot = Slot(zone: zone, index: index)
        self.width = width
    }

    func clear() {
        guard slot != nil else { return }
        slot = nil
    }
}

/// 一行三区药丸。手势挂在稳定容器上（不挂单项，避免重排重建时手势失效）：
/// 起点落在药丸上 → 横向拖动重排；落在区空白 → 拖窗；双击空白 → 缩放。
/// 纯点击（<4pt）留给 Button。
struct PillStrip<Item: Hashable & Identifiable & Equatable, Content: View>: View where Item.ID == String {
    let lead: [Item]
    let center: [Item]
    let trailing: [Item]
    let content: (Item) -> Content
    /// 落位：项、目标区、区内可见序（不含被拖项）。调用方映射回全局序。
    let onMove: (Item, ToolbarZone, Int) -> Void
    /// 收进「⋯」的落点：药丸拖到这一项（「⋯」）上松手即收纳。nil 表示不支持收纳。
    var collapseTarget: Item?
    var onCollapse: ((Item) -> Void)?
    /// 顶栏坐标快照：「⋯」浮层把已收纳项拖回顶栏时按它算落位。
    var frameSnapshot: TopBarFrameSnapshot?
    /// 外部拖入的实时预览位：浮层拖动时写入，这里据此插入空占位让其余药丸让开。
    /// 用 @ObservedObject 而不是 let：浮层每帧改落位，这里要跟着重渲染。
    @ObservedObject var dropPreview = TopBarDropPreview()

    var onBlankDragBegin: (() -> Void)?
    var onBlankDragMove: ((CGSize) -> Void)?
    var onBlankDragEnd: (() -> Void)?
    var onBlankDoubleTap: (() -> Void)?

    @State private var dragging: Item?
    @State private var isBlankDragging = false
    @State private var dragTranslation: CGSize = .zero
    @State private var dragStartFrame: CGRect?
    @State private var frameBox = PillFrameBox()
    @State private var zoneFrameBox: [ToolbarZone: CGRect] = [:]
    @State private var space = UUID().uuidString
    /// 药丸条原点在全局坐标系里的位置：把命名坐标换算成全局坐标供浮层使用
    @State private var origin: CGPoint = .zero
    /// 拖动途中的指针位置：用来高亮「⋯」（拖到它上面时提示可以收进去）
    @State private var dragPoint: CGPoint?
    @Environment(\.colorScheme) private var scheme

    private let spacing: CGFloat = 6

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            zoneStack { indexed(zoneItemsWithSlot(.lead, lead)) }
                .layoutPriority(1)
                .background(zoneFrameReader(.lead))
            Spacer(minLength: spacing)
            zoneStack { indexed(zoneItemsWithSlot(.center, center)) }
                .layoutPriority(2)
                .background(zoneFrameReader(.center))
            Spacer(minLength: spacing)
            zoneStack { indexed(zoneItemsWithSlot(.trailing, trailing)) }
                .background(zoneFrameReader(.trailing))
        }
        .coordinateSpace(name: space)
        .onPreferenceChange(PillFramesKey.self) { frames in
            frameBox.value = frames
            publishSnapshot(frames, zones: zoneFrameBox, origin: origin)
        }
        .onPreferenceChange(PillZoneFramesKey.self) { zones in
            zoneFrameBox = zones
            publishSnapshot(frameBox.value, zones: zones, origin: origin)
        }
        // 药丸条原点上报：命名坐标 → 全局坐标的换算基准（浮层拖回时要用全局坐标）
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: PillOriginKey.self, value: geo.frame(in: .global).origin)
            }
        )
        // 原点通常比 frames/zones 晚一帧才到：收到后必须按新原点重发一次快照，
        // 否则快照里的全局坐标会整块偏移一个顶栏高度，「⋯」拖回判定全部落空。
        .onPreferenceChange(PillOriginKey.self) { newOrigin in
            guard newOrigin != origin else { return }
            origin = newOrigin
            publishSnapshot(frameBox.value, zones: zoneFrameBox, origin: newOrigin)
        }
        // contentShape 把药丸之间的空白也纳入命中，否则双击空白区进不了容器手势。
        // highPriorityGesture 与 onTapGesture(count:2) 不冲突：DragGesture 有 4pt
        // 最小距离，双击不产生位移。
        .contentShape(Rectangle())
        .highPriorityGesture(dragGesture)
        .onTapGesture(count: 2) { onBlankDoubleTap?() }
        .overlay(alignment: .topLeading) { dragLayer }
        .animation(.spring(duration: 0.28, bounce: 0.12), value: lead.map(\.id))
        .animation(.spring(duration: 0.28, bounce: 0.12), value: center.map(\.id))
        .animation(.spring(duration: 0.28, bounce: 0.12), value: trailing.map(\.id))
        // 外部拖入占位出现/挪位也走同一套弹簧，与药丸让位节奏一致
        .animation(.spring(duration: 0.28, bounce: 0.12), value: dropPreview.slot?.index)
        .animation(.spring(duration: 0.28, bounce: 0.12), value: dropPreview.slot?.zone)
    }

    @ViewBuilder
    private func zoneStack<C: View>(@ViewBuilder items: () -> C) -> some View {
        HStack(spacing: spacing) { items() }
    }

    /// 按 id 渲染一组类型擦除后的行：占位与药丸混排，靠各自稳定 id 保持身份。
    private func indexed(_ entries: [SlotEntry]) -> some View {
        ForEach(entries, id: \.id) { $0.view }
    }

    /// 外部拖入的占位视图：与顶栏药丸同高，宽度取被拖药丸的实测宽度。
    /// 用极淡的虚线胶囊表示「松手会落在这里」，其余药丸由 HStack 自然让开。
    private var dropSlot: some View {
        Capsule()
            .fill(AppTheme.primary(scheme).opacity(0.08))
            .overlay(
                Capsule().stroke(
                    AppTheme.primary(scheme).opacity(0.35),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                )
            )
            // 拿不到实测宽度时给一个保守值，占位仍可见（只是可能与药丸不等宽）
            .frame(width: dropPreview.width > 0 ? dropPreview.width : 72, height: 32)
            .allowsHitTesting(false)
    }

    /// 把某一区的项按预览位次插进占位（该区没有预览时原样返回）。
    /// 每项带稳定 id（药丸用自身 id、占位用固定串）：插入占位时其余药丸的视图
    /// 身份不变，让位动画才平滑，不会整排重建。
    private func zoneItemsWithSlot(_ zone: ToolbarZone, _ items: [Item]) -> [SlotEntry] {
        var entries = items.map { SlotEntry(id: $0.id, view: AnyView(cell($0))) }
        if let preview = dropPreview.slot, preview.zone == zone {
            let at = min(max(preview.index, 0), entries.count)
            entries.insert(SlotEntry(id: slotViewID, view: AnyView(dropSlot)), at: at)
        }
        return entries
    }

    /// 占位在 ForEach 里的身份键：与任何药丸 id 都不冲突
    private var slotViewID: String { "__dropSlot" }

    private func cell(_ item: Item) -> some View {
        content(item)
            // 被拖的那份原位隐身并禁用：松手时 Button 不会把这次拖当点击。
            .opacity(dragging == item ? 0 : 1)
            .animation(nil, value: dragging == item)
            .disabled(dragging == item)
            // 拖到「⋯」上时给它描一圈主色边：提示「松手即收进菜单」
            .overlay {
                if isCollapseHighlight(item) {
                    Capsule().stroke(AppTheme.primary(scheme).opacity(0.55), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: PillFramesKey.self,
                        value: [item.id: geo.frame(in: .named(space))]
                    )
                }
            )
    }

    private func zoneFrameReader(_ zone: ToolbarZone) -> some View {
        GeometryReader { geo in
            Color.clear.preference(
                key: PillZoneFramesKey.self,
                value: [zone: geo.frame(in: .named(space))]
            )
        }
    }

    @ViewBuilder
    private var dragLayer: some View {
        if let dragging, let frame = dragStartFrame {
            content(dragging)
                .fixedSize(horizontal: true, vertical: false)
                .scaleEffect(1.03)
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                .position(
                    x: frame.midX + dragTranslation.width,
                    y: frame.midY + dragTranslation.height
                )
                .allowsHitTesting(false)
                .transaction { $0.animation = nil }
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
            .onChanged { value in
                if isBlankDragging {
                    onBlankDragMove?(value.translation)
                    return
                }
                if dragging == nil {
                    if item(at: value.startLocation) == nil {
                        guard onBlankDragBegin != nil else { return }
                        isBlankDragging = true
                        onBlankDragBegin?()
                        onBlankDragMove?(value.translation)
                        return
                    }
                    // 只接管横向拖动；纵向留给外层。
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    guard let hit = item(at: value.startLocation) else { return }
                    dragging = hit
                    dragStartFrame = frameBox.value[hit.id]
                }
                guard let item = dragging else { return }
                dragTranslation = value.translation
                dragPoint = value.location
                reorder(item: item, at: value.location)
            }
            .onEnded { value in
                if isBlankDragging {
                    isBlankDragging = false
                    onBlankDragEnd?()
                    return
                }
                if let item = dragging {
                    // 松手落在「⋯」上：收进菜单，位置与顶栏排列都不动（取回即回原位）
                    if isOverCollapseTarget(value.location) {
                        onCollapse?(item)
                    } else {
                        reorder(item: item, at: value.location)
                    }
                }
                dragging = nil
                dragPoint = nil
                dragTranslation = .zero
                dragStartFrame = nil
            }
    }

    /// 「⋯」此刻是否该高亮：正在拖一枚可收纳的项，且指针压在它上面。
    private func isCollapseHighlight(_ item: Item) -> Bool {
        guard let target = collapseTarget, item == target, let point = dragPoint else { return false }
        return isOverCollapseTarget(point)
    }

    private func item(at point: CGPoint) -> Item? {
        allItems.first { item in
            guard let f = frameBox.value[item.id] else { return false }
            return f.contains(point)
        }
    }

    /// 命名坐标 → 全局坐标的偏移（浮层按全局坐标判定落点，这里换算一次）。
    /// 原点还没上报时退回 .zero，此时拖回顶栏只会落到最近的区末尾，不会出错。
    private func toGlobal(_ frame: CGRect) -> CGRect {
        frame.offsetBy(dx: origin.x, dy: origin.y)
    }

    /// 把顶栏每项与三区的坐标发到快照里（引用类型，不触发重算）。
    private func publishSnapshot(_ frames: [String: CGRect], zones: [ToolbarZone: CGRect],
                                 origin: CGPoint) {
        guard let snapshot = frameSnapshot else { return }
        // 原点还没上报（.zero）时算出的「全局坐标」其实是窗口内坐标，整块差一个
        // 顶栏高度。这种快照不发布，宁可让浮层拿不到坐标（拖回时按兜底区处理），
        // 也不要发布一份会误导落点判定的数据。
        guard origin != .zero else { return }
        snapshot.items = frames.mapValues { toGlobal($0) }
        snapshot.zones = zones.mapValues { toGlobal($0) }
        snapshot.zoneKeys = [
            .lead: lead.map(\.id),
            .center: center.map(\.id),
            .trailing: trailing.map(\.id),
        ]
    }

    /// 松手点是否落在「⋯」上：落在它的胶囊里（上下各放宽一点，便于瞄）即收纳。
    /// 「⋯」自身不能被收进自己，拖它时一律按普通落位处理。
    private func isOverCollapseTarget(_ point: CGPoint) -> Bool {
        guard let target = collapseTarget, dragging != target,
              let frame = frameBox.value[target.id] else { return false }
        let hit = frame.insetBy(dx: -2, dy: -8)
        return hit.contains(point)
    }

    private var allItems: [Item] { lead + center + trailing }

    /// 落位：指针压着某项就在那个区数越过几枚中点；离所有项都远就按空白锚定区。
    private func reorder(item: Item, at point: CGPoint) {
        // 拖到「⋯」上即收进菜单：只在松手时生效（见 onEnded），拖动途中保持原位，
        // 用户中途挪开就能反悔。
        if isOverCollapseTarget(point) { return }
        if let nearest = nearestItem(to: point), let frame = frameBox.value[nearest.id] {
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            if hypot(dx, dy) <= 32 {
                let zone = zone(of: nearest)
                let siblings = items(in: zone).filter { $0 != item }
                let passed = siblings.prefix { sibling in
                    guard let f = frameBox.value[sibling.id] else { return false }
                    return passedBy(point, frame: f)
                }.count
                onMove(item, zone, passed)
                return
            }
        }
        dropInBlank(item: item, at: point)
    }

    private func passedBy(_ point: CGPoint, frame: CGRect) -> Bool {
        if point.y > frame.maxY { return true }
        if point.y < frame.minY { return false }
        return point.x > frame.midX
    }

    private func dropInBlank(item: Item, at point: CGPoint) {
        let leadItems = items(in: .lead).filter { $0 != item }
        let centerItems = items(in: .center).filter { $0 != item }
        let trailingItems = items(in: .trailing).filter { $0 != item }

        let leadAnchor = leadItems.last.flatMap { frameBox.value[$0.id]?.maxX }
            ?? zoneFrameBox[.lead]?.maxX
        let trailingAnchor = trailingItems.first.flatMap { frameBox.value[$0.id]?.minX }
            ?? zoneFrameBox[.trailing]?.minX
        let centerAnchor: CGFloat?
        if let first = centerItems.first, let last = centerItems.last,
           let minX = frameBox.value[first.id]?.minX, let maxX = frameBox.value[last.id]?.maxX {
            centerAnchor = (minX + maxX) / 2
        } else if let leadAnchor, let trailingAnchor {
            centerAnchor = (leadAnchor + trailingAnchor) / 2
        } else {
            centerAnchor = zoneFrameBox[.center]?.midX
        }

        var candidates: [(zone: ToolbarZone, distance: CGFloat)] = []
        if let leadAnchor { candidates.append((.lead, abs(point.x - leadAnchor))) }
        if let centerAnchor { candidates.append((.center, abs(point.x - centerAnchor))) }
        if let trailingAnchor { candidates.append((.trailing, abs(point.x - trailingAnchor))) }
        if candidates.isEmpty {
            if let leadAnchor { candidates.append((point.x < leadAnchor ? .lead : .center, 0)) }
            else if let trailingAnchor { candidates.append((point.x < trailingAnchor ? .center : .trailing, 0)) }
            else { return }
        }
        let zone = candidates.min(by: { $0.distance < $1.distance })!.zone
        onMove(item, zone, items(in: zone).filter { $0 != item }.count)
    }

    private func nearestItem(to point: CGPoint) -> Item? {
        var best: (item: Item, distance: CGFloat)?
        for item in allItems {
            guard let frame = frameBox.value[item.id] else { continue }
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            let distance = hypot(dx, dy)
            if best == nil || distance < best!.distance { best = (item, distance) }
        }
        return best?.item
    }

    private func zone(of item: Item) -> ToolbarZone {
        if lead.contains(item) { return .lead }
        if center.contains(item) { return .center }
        return .trailing
    }

    private func items(in zone: ToolbarZone) -> [Item] {
        switch zone {
        case .lead: return lead
        case .center: return center
        case .trailing: return trailing
        }
    }
}
