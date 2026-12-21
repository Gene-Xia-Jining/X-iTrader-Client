import SwiftUI
import AppKit
import iTraderCore

// MARK: - 顶栏「⋯」浮层
//
// 0.8.8 起「⋯」从系统 NSMenu 改为自绘浮层：顶栏药丸可以拖进来收进菜单，
// 收进来的项列在浮层顶部，可以直接拖回顶栏。窗口级入口（移到显示器 / 系统日志 /
// 设置 / 两份文档）仍在下方。
// 浮层锚定在「⋯」胶囊下方，点浮层外空白收起（照常见问题浮层的写法）。

/// 浮层宽度：已收纳项与菜单项共用，取两者里较宽的那个自然宽度（写死上限便于排版）
private let moreCardWidth: CGFloat = 240

/// 「⋯」浮层：铺满页面的透明捕获层 + 锚定在「⋯」胶囊下方的卡片。
struct MoreMenuOverlay: View {
    /// 「⋯」胶囊的屏幕坐标
    let anchor: CGRect
    /// 已收纳的顶栏项（可拖回顶栏）
    let collapsed: [TopBarPill]
    /// 顶栏坐标快照：判断拖回时落在哪个区、第几位
    let frameSnapshot: TopBarFrameSnapshot?
    let onRestore: (TopBarPill) -> Void
    /// 拖回顶栏：项、目标区、区内落位索引
    let onDrop: (TopBarPill, ToolbarZone, Int) -> Void
    let onLog: () -> Void
    let onManual: () -> Void
    let onDesign: () -> Void
    let onSettings: () -> Void
    let onClose: () -> Void

    private static let gap: CGFloat = 6
    private static let edge: CGFloat = 16

    /// 拖动中：从「已收纳」区拿起的那一项
    @State private var dragging: TopBarPill?
    /// 拖动位移（相对浮层坐标）
    @State private var dragTranslation: CGSize = .zero
    /// 拿起时的起始坐标：拖拽副本按「起点 + 位移」摆
    @State private var dragStart: CGPoint?
    /// 当前是否悬在顶栏上方：悬上去就提示「松手放回顶栏」
    @State private var overTopBar = false

    var body: some View {
        GeometryReader { proxy in
            let layout = popupLayout(in: proxy)
            ZStack(alignment: .topLeading) {
                Button { onClose() } label: {
                    Color.black.opacity(0.0001)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                card(in: proxy)
                    .padding(.leading, layout.left)
                    .padding(.top, layout.top)
                    .zIndex(10)

                // 拖动副本：跟着指针走，不参与命中
                if let dragging, let start = dragStart {
                    collapsedChip(dragging, lifted: true)
                        .position(x: start.x + dragTranslation.width,
                                  y: start.y + dragTranslation.height)
                        .allowsHitTesting(false)
                        .transaction { $0.animation = nil }
                        .zIndex(20)
                }

                // 拖到顶栏上方：给顶栏区描一圈主色边，提示「松手放回顶栏」
                if overTopBar, let zones = frameSnapshot?.zones, !zones.isEmpty {
                    let g = proxy.frame(in: .global)
                    let box = zones.values.reduce(CGRect.null) { $0.union($1) }
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(AppTheme.primary(scheme).opacity(0.6), lineWidth: 1)
                        .frame(width: box.width + 8, height: box.height + 8)
                        .position(x: box.midX - g.minX, y: box.midY - g.minY)
                        .allowsHitTesting(false)
                        .zIndex(15)
                }
            }
        }
    }

    // ---- 几何 ----

    private func popupLayout(in proxy: GeometryProxy) -> (left: CGFloat, top: CGFloat) {
        let g = proxy.frame(in: .global)
        let local = CGRect(
            x: anchor.minX - g.minX,
            y: anchor.minY - g.minY,
            width: anchor.width,
            height: anchor.height
        )
        let maxLeft = max(Self.edge, proxy.size.width - Self.edge - moreCardWidth)
        guard !local.isEmpty else {
            // 首帧锚点还没上报：贴右上角（与常见问题浮层同款兜底）
            return (maxLeft, Self.edge + 44)
        }
        var left = local.minX
        if left + moreCardWidth > proxy.size.width - Self.edge {
            left = local.maxX - moreCardWidth
        }
        return (min(max(left, Self.edge), maxLeft), local.maxY + Self.gap)
    }

    // ---- 卡片 ----

    private func card(in proxy: GeometryProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !collapsed.isEmpty {
                Text("已收纳")
                    .font(AppTheme.smallFont)
                    .foregroundColor(AppTheme.dim(scheme))
                    .padding(.bottom, 6)
                // 已收纳项按流式排布：一行放不下就换行
                FlowLayout(spacing: 6) {
                    ForEach(collapsed) { item in
                        collapsedChip(item, lifted: false)
                            .opacity(dragging == item ? 0.35 : 1)
                    }
                }
                Text("拖回顶栏可重新显示")
                    .font(AppTheme.smallFont)
                    .foregroundColor(AppTheme.dim(scheme).opacity(0.8))
                    .padding(.top, 6)
                HairlineDivider().padding(.vertical, 8)
            }
            menuItems(in: proxy)
        }
        .padding(12)
        .frame(width: moreCardWidth, alignment: .leading)
        .background(AppTheme.card(scheme))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 18, y: 6)
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture {}
    }

    // ---- 菜单项 ----

    @ViewBuilder
    private func menuItems(in proxy: GeometryProxy) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // 窗口动作排最前：只有一块屏时整组不出现（没别处可去）
            let destinations = WindowDisplayMover.destinations(for: AppDelegate.current?.mainWindow)
            if destinations.count > 1 {
                ForEach(Array(destinations.enumerated()), id: \.offset) { _, destination in
                    row(destination.isCurrent ? "✓" : " ",
                        title: destination.title,
                        tint: AppTheme.dim(scheme)) {
                        if let window = AppDelegate.current?.mainWindow {
                            WindowDisplayMover.move(window, to: destination.screen)
                        }
                        onClose()
                    }
                }
                HairlineDivider().padding(.vertical, 6)
            }
            row(nil, title: "系统日志", symbol: "doc.text", tint: AppTheme.iconLog(scheme)) {
                onLog(); onClose()
            }
            row(nil, title: "设置…", symbol: "gearshape", tint: AppTheme.iconSettings(scheme)) {
                onSettings(); onClose()
            }
            HairlineDivider().padding(.vertical, 6)
            row(nil, title: "用户手册", symbol: "book", tint: AppTheme.iconManual(scheme)) {
                onManual(); onClose()
            }
            row(nil, title: "系统设计", symbol: "square.3.layers.3d",
                tint: AppTheme.iconDesign(scheme)) {
                onDesign(); onClose()
            }
        }
    }

    /// 一行菜单项：彩色图标 + 文字，悬停出浅底。`badge` 非空时顶替图标位（显示器打勾）
    private func row(_ badge: String?, title: String, symbol: String? = nil, tint: Color,
                     action: @escaping () -> Void) -> some View {
        MoreMenuRow(badge: badge, title: title, symbol: symbol, tint: tint, action: action)
    }

    // ---- 已收纳项：可拖回顶栏 ----

    /// 已收纳项的外观与顶栏药丸一致（图标 + 文字），带抓取手势。
    /// `lifted` 是拖动副本：加投影表示被拿起。
    private func collapsedChip(_ item: TopBarPill, lifted: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: item.menuSymbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(item.menuTint(scheme))
            Text(item.menuTitle)
                .font(AppTheme.bodyFont)
                .foregroundColor(AppTheme.ink(scheme))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(
            Capsule().fill(AppTheme.pearl(scheme))
        )
        .shadow(color: .black.opacity(lifted ? 0.18 : 0), radius: lifted ? 8 : 0, y: lifted ? 3 : 0)
        .contentShape(Capsule())
        .pointerCursor()
        .highPriorityGesture(chipDragGesture(item))
        // 单击直接恢复（与拖拽二选一：DragGesture 有 4pt 最小距离，纯点击不会触发拖动）
        .onTapGesture {
            onRestore(item)
            onClose()
        }
    }

    private func chipDragGesture(_ item: TopBarPill) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                if dragging == nil {
                    dragging = item
                    dragStart = value.startLocation
                    dragTranslation = .zero
                }
                dragTranslation = CGSize(
                    width: value.location.x - (dragStart?.x ?? value.location.x),
                    height: value.location.y - (dragStart?.y ?? value.location.y)
                )
                overTopBar = isOverTopBar(value.location)
            }
            .onEnded { value in
                defer {
                    dragging = nil
                    dragStart = nil
                    dragTranslation = .zero
                    overTopBar = false
                }
                guard isOverTopBar(value.location),
                      let (zone, index) = dropTarget(at: value.location) else { return }
                onDrop(item, zone, index)
                // 放回顶栏后收起浮层，露出刚放下的药丸
                onClose()
            }
    }

    /// 松手点是否落在顶栏任意一个区的范围内（判定「拖回顶栏」）
    private func isOverTopBar(_ point: CGPoint) -> Bool {
        guard let zones = frameSnapshot?.zones, !zones.isEmpty else { return false }
        let box = zones.values.reduce(CGRect.null) { $0.union($1) }
        // 上下各放宽 10pt：顶栏药丸高 32，用户瞄得不会那么准
        return box.insetBy(dx: 0, dy: -10).contains(point)
    }

    /// 松手落点 → (目标区, 区内落位索引)。落位按顶栏每项的中点算：
    /// 指针右侧越过几枚就插在第几位（顶栏是单行横向排列）。
    private func dropTarget(at point: CGPoint) -> (ToolbarZone, Int)? {
        guard let snapshot = frameSnapshot, !snapshot.zones.isEmpty else { return nil }
        // 选横向距离最近的区：区之间空白也能拖回，落到最靠近的那个区
        var best: (zone: ToolbarZone, distance: CGFloat)?
        for (zone, frame) in snapshot.zones {
            let distance = max(frame.minX - point.x, 0, point.x - frame.maxX)
            if best == nil || distance < best!.distance { best = (zone, distance) }
        }
        guard let zone = best?.zone else { return nil }
        // 该区此刻真实显示在顶栏上的项，按用户实际排列（不是默认序）
        let visible = snapshot.zoneKeys[zone] ?? []
        let index = visible.reduce(0) { count, key in
            guard let frame = snapshot.items[key] else { return count }
            return count + (point.x > frame.midX ? 1 : 0)
        }
        return (zone, index)
    }

    @Environment(\.colorScheme) private var scheme
}

/// 浮层里的一行菜单项：可选彩色图标 + 文字，悬停浅底。
private struct MoreMenuRow: View {
    let badge: String?
    let title: String
    let symbol: String?
    let tint: Color
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let badge {
                    Text(badge)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(tint)
                        .frame(width: 14)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(tint)
                        .frame(width: 14)
                }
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
