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

        let current: TopBarLayout.Snapshot<TopBarPill>? = defaults.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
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

    var leadZone: [TopBarPill] { Array(order.prefix(leadEnd)) }
    var centerZone: [TopBarPill] { Array(order.dropFirst(leadEnd).prefix(centerEnd - leadEnd)) }
    var trailingZone: [TopBarPill] { Array(order.dropFirst(centerEnd)) }

    func zoneItems(_ zone: ToolbarZone) -> [TopBarPill] {
        switch zone {
        case .lead: return leadZone
        case .center: return centerZone
        case .trailing: return trailingZone
        }
    }

    /// 把 item 落到目标区可见项的第 visibleIndex 位（插到该位之前）。
    /// 可见切片是全量的子集（动态项可能不显示），这里映射回全局序。
    func move(_ item: TopBarPill, to zone: ToolbarZone, visibleIndex: Int, visibleZone: [TopBarPill]) {
        let anchors = visibleZone.filter { $0 != item }
        guard let oldPos = order.firstIndex(of: item) else { return }
        var next = order
        next.remove(at: oldPos)
        // 摘掉被拖项后，它原位置之后的分界前移。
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

        // 落进哪个区，那个区的分界扩一格。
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

    func reset() {
        let arrangement = TopBarPill.defaultArrangement
        order = arrangement.order
        leadEnd = arrangement.leadEnd
        centerEnd = arrangement.centerEnd
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Snapshot(order: order, lead: leadEnd, center: centerEnd))
        else { return }
        defaults.set(data, forKey: storageKey)
    }

    private struct Snapshot: Codable {
        var order: [TopBarPill]
        var lead: Int
        var center: Int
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

    private let spacing: CGFloat = 6

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            zoneStack { ForEach(lead) { cell($0) } }
                .layoutPriority(1)
                .background(zoneFrameReader(.lead))
            Spacer(minLength: spacing)
            zoneStack { ForEach(center) { cell($0) } }
                .layoutPriority(2)
                .background(zoneFrameReader(.center))
            Spacer(minLength: spacing)
            zoneStack { ForEach(trailing) { cell($0) } }
                .background(zoneFrameReader(.trailing))
        }
        .coordinateSpace(name: space)
        .onPreferenceChange(PillFramesKey.self) { frameBox.value = $0 }
        .onPreferenceChange(PillZoneFramesKey.self) { zoneFrameBox = $0 }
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
    }

    @ViewBuilder
    private func zoneStack<C: View>(@ViewBuilder items: () -> C) -> some View {
        HStack(spacing: spacing) { items() }
    }

    private func cell(_ item: Item) -> some View {
        content(item)
            // 被拖的那份原位隐身并禁用：松手时 Button 不会把这次拖当点击。
            .opacity(dragging == item ? 0 : 1)
            .animation(nil, value: dragging == item)
            .disabled(dragging == item)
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
                reorder(item: item, at: value.location)
            }
            .onEnded { value in
                if isBlankDragging {
                    isBlankDragging = false
                    onBlankDragEnd?()
                    return
                }
                if let item = dragging {
                    reorder(item: item, at: value.location)
                }
                dragging = nil
                dragTranslation = .zero
                dragStartFrame = nil
            }
    }

    private func item(at point: CGPoint) -> Item? {
        allItems.first { item in
            guard let f = frameBox.value[item.id] else { return false }
            return f.contains(point)
        }
    }

    private var allItems: [Item] { lead + center + trailing }

    /// 落位：指针压着某项就在那个区数越过几枚中点；离所有项都远就按空白锚定区。
    private func reorder(item: Item, at point: CGPoint) {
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
