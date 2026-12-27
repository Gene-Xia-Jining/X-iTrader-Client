import SwiftUI

// MARK: - 设计令牌（照搬 X-iTrader-Server 的 Theme.swift：HUD 明暗两套）
// 浅色=暖羊皮卷、深色=暖棕黑；主色刻意取中性色（浅近黑 / 深浅灰），
// 对齐系统工具的 primary。API 名与旧 Apple 风格令牌一致，视图层无需改动。

enum AppTheme {
    // ---- 主色：primary 实底 / 描边 / 激活态通用 ----
    static func primary(_ s: ColorScheme) -> Color {
        // 深色档暖化：原 #DEE2E8 偏蓝，与暖棕黑底不搭；亮度保持不变
        s == .dark ? Color(red: 0.898, green: 0.882, blue: 0.855)
                   : Color(red: 0.14, green: 0.125, blue: 0.10)
    }
    /// 主色 hover：系统工具用 primary/90
    static func primaryHover(_ s: ColorScheme) -> Color { primary(s).opacity(0.9) }
    /// 主色底上的文字
    static func primaryForeground(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.129, green: 0.129, blue: 0.125)
                   : Color(red: 0.955, green: 0.945, blue: 0.92)
    }

    // ---- 文本 ----
    static func ink(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.867, green: 0.855, blue: 0.827)
                   : Color(red: 0.09, green: 0.082, blue: 0.07)
    }
    static func dim(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.667, green: 0.655, blue: 0.635)
                   : Color(red: 0.43, green: 0.408, blue: 0.365)
    }

    // ---- 底色 ----
    static func canvas(_ s: ColorScheme) -> Color { background(s) }
    /// 区块容器底（与标题行同档，比内容区浅一档）
    static func chrome(_ s: ColorScheme) -> Color { HUDTheme.topBar(s == .dark) }
    static func background(_ s: ColorScheme) -> Color {
        // 深色档跟随整窗底改为暖棕黑阶梯（对齐 server）：整窗 #3E3D3B，页面层亮一档
        s == .dark ? Color(red: 0.298, green: 0.290, blue: 0.282)
                   : Color(red: 0.969, green: 0.949, blue: 0.894)
    }
    /// 卡片底（亮于内容一档）
    static func card(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.337, green: 0.333, blue: 0.322)
                   : Color(red: 0.984, green: 0.972, blue: 0.937)
    }
    /// 表头/软底/选中态（暗于内容一档）
    static func pearl(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.184, green: 0.180, blue: 0.176)
                   : Color(red: 0.925, green: 0.898, blue: 0.827)
    }
    static func hairline(_ s: ColorScheme) -> Color { border(s) }
    static func divider(_ s: ColorScheme) -> Color { border(s) }
    static func border(_ s: ColorScheme) -> Color {
        s == .dark ? Color.white.opacity(0.10)
                   : Color(red: 0.845, green: 0.815, blue: 0.745)
    }
    static func inputBg(_ s: ColorScheme) -> Color { card(s) }
    static func sidebarHover(_ s: ColorScheme) -> Color { pearl(s) }
    static func sidebarSelected(_ s: ColorScheme) -> Color { primary(s) }
    static func logBg(_ s: ColorScheme) -> Color { pearl(s) }
    static func soft(_ s: ColorScheme) -> Color { pearl(s) }

    // ---- 语义色 ----
    static func success(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.29, green: 0.79, blue: 0.46)
                   : Color(red: 0.13, green: 0.55, blue: 0.33)
    }
    /// success hover：对齐系统工具 primary/90 的做法
    static func successHover(_ s: ColorScheme) -> Color { success(s).opacity(0.9) }
    static func danger(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.882, green: 0.435, blue: 0.435)
                   : Color(red: 0.86, green: 0.15, blue: 0.14)
    }
    static func warning(_ s: ColorScheme) -> Color {
        s == .dark ? Color(red: 0.98, green: 0.80, blue: 0.29)
                   : Color(red: 0.90, green: 0.62, blue: 0.04)
    }

    // 固定色（红涨绿跌，不随主色板改动）
    static let link = Color(hex: 0x007AFF)
    static let statusGreen = Color(hex: 0x2ECC71)
    static let statusRed = Color(hex: 0xE74C3C)

    /// 更新进度条填充色：蓝。与顶栏 dashboard 图标同一组蓝（深/浅两档），
    /// 在暖米色顶栏与深色石板底上都够醒目。
    static func progressBlue(_ s: ColorScheme) -> Color {
        s == .dark ? Color(hex: 0x5B8DEF) : Color(hex: 0x2A6BC4)
    }

    // 顶栏彩色图标：每枚药丸一个辨识色。深色档保持原高亮值（暗底上够亮）；
    // 浅色档换成同色相、明度更低的取值——原色（如 #F5C044 金、#2ECC71 绿）压在
    // 暖米色顶栏（实测 ≈#D5D0C6）上对比度只有 1.1~1.8:1，几乎糊成一片。
    // 浅色档目标对比度 ≥3:1（图形元素可读下限）。
    static func iconDashboard(_ s: ColorScheme) -> Color {
        s == .dark ? Color(hex: 0x5B8DEF) : Color(hex: 0x2A6BC4)   // 蓝
    }
    static func iconSim(_ s: ColorScheme) -> Color {
        s == .dark ? Color(hex: 0x2ECC71) : Color(hex: 0x1E7A46)   // 绿
    }
    static func iconLive(_ s: ColorScheme) -> Color {
        s == .dark ? Color(hex: 0xF0913C) : Color(hex: 0xB0540F)   // 橙
    }
    static func iconLog(_ s: ColorScheme) -> Color {
        s == .dark ? Color(hex: 0xA78BFA) : Color(hex: 0x7350C8)   // 紫
    }
    static func iconTheme(_ s: ColorScheme) -> Color {
        s == .dark ? Color(hex: 0xF5C044) : Color(hex: 0x9A6805)   // 金（浅色转琥珀）
    }
    static func iconManual(_ s: ColorScheme) -> Color {
        s == .dark ? Color(hex: 0x22B8CF) : Color(hex: 0x0E7490)   // 青
    }
    static func iconDesign(_ s: ColorScheme) -> Color {
        s == .dark ? Color(hex: 0x818CF8) : Color(hex: 0x4338CA)   // 靛
    }
    static func iconSettings(_ s: ColorScheme) -> Color {
        s == .dark ? Color(hex: 0x94A3B8) : Color(hex: 0x475569)   // 石板灰
    }

    // 字号（照搬 server：正文 12、标题 16、head 14、small 11、等宽 12）
    static let titleFont = Font.system(size: 16, weight: .semibold)
    static let headFont = Font.system(size: 14, weight: .semibold)
    static let bodyFont = Font.system(size: 12)
    static let dimFont = Font.system(size: 12)
    static let smallFont = Font.system(size: 11)
    static let metricFont = Font.system(size: 16, weight: .semibold)
    static let monoFont = Font.system(size: 12, design: .monospaced)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

// MARK: - 通用组件

/// 1px 发丝分隔线（QFrame#divider）
struct HairlineDivider: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle()
            .fill(AppTheme.divider(scheme))
            .frame(height: 1)
    }
}

/// 圆角卡片（radius 8、1px 发丝边框，对齐 server 组件族）
struct AppCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .background(AppTheme.card(scheme))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(AppTheme.hairline(scheme), lineWidth: 1)
            )
    }
}

/// 错误提示（两行）：提示语一行，错误详情另起一行用红字显示。
/// 统一「××失败：\n<错误详情>」的展示，错误详情不再跟在提示语后面。
struct ErrorHintText: View {
    let title: String
    let detail: String
    var fontSize: CGFloat = 12

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: fontSize))
                .foregroundColor(AppTheme.danger(scheme))
            Text(detail)
                .font(.system(size: fontSize))
                .foregroundColor(AppTheme.danger(scheme))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

/// 页面标题 + 副标题（PageHeader）
struct PageHeader: View {
    let title: String
    let subtitle: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(AppTheme.titleFont)
                .kerning(-0.4)
                .foregroundColor(AppTheme.ink(scheme))
            Text(subtitle)
                .font(AppTheme.bodyFont)
                .foregroundColor(AppTheme.dim(scheme))
        }
    }
}

/// 通用帮助问号按钮（圆形描边 "?"，悬停高亮，点击弹出 popover）
struct AppHelpButton: View {
    let text: String
    @Binding var isPresented: Bool
    var isOn: Bool = false
    @State private var isHovering = false
    @Environment(\.colorScheme) private var scheme

    private var fgColor: Color {
        if isOn {
            return AppTheme.primaryForeground(scheme)
        }
        return isHovering ? AppTheme.ink(scheme) : AppTheme.dim(scheme)
    }

    private var bgColor: Color {
        if !isHovering { return .clear }
        if isOn {
            return AppTheme.primaryForeground(scheme).opacity(0.25)
        }
        return AppTheme.pearl(scheme)
    }

    private var borderColor: Color {
        if isOn {
            return AppTheme.primaryForeground(scheme).opacity(isHovering ? 0.8 : 0.45)
        }
        return isHovering ? AppTheme.dim(scheme) : AppTheme.hairline(scheme)
    }

    var body: some View {
        Button { isPresented = true } label: {
            Text("?")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(fgColor)
                .frame(width: 18, height: 18)
                .background(bgColor)
                .cornerRadius(9)
                .overlay(Circle().stroke(borderColor, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovering = $0 }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            Text(text)
                .font(AppTheme.dimFont)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 320, alignment: .leading)
                .padding(12)
        }
    }
}

/// 指标与表头右侧的小问号帮助按钮（14x14 圆形，悬停高亮，点击弹出说明 popover）
struct MetricHelpButton: View {
    let title: String
    let message: String
    @State private var isPresented = false
    @State private var isHovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Text("?")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(isHovering ? AppTheme.ink(scheme) : AppTheme.dim(scheme))
                .frame(width: 14, height: 14)
                .background(isHovering ? AppTheme.pearl(scheme) : Color.clear)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .stroke(isHovering ? AppTheme.dim(scheme) : AppTheme.dim(scheme).opacity(0.4), lineWidth: 1)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovering = $0 }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(AppTheme.bodyFont.weight(.semibold))
                    .foregroundColor(AppTheme.ink(scheme))
                    .lineLimit(nil)
                Text(message)
                    .font(AppTheme.dimFont)
                    .foregroundColor(AppTheme.dim(scheme))
                    .lineSpacing(4)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 300, alignment: .leading)
            .padding(12)
        }
    }
}

/// 页内分段 tab（等高胶囊，选中态实心主色，与侧栏选中态同风格）。
/// 模拟交易页与实盘交易页的「快速开始 / 账户信息 / 历史成交」切换共用这一套外观。
struct CapsuleTabBar<Tab: Hashable, Trailing: View>: View {
    let tabs: [Tab]
    let title: (Tab) -> String
    @Binding var selection: Tab
    let hasTrailing: (Tab) -> Bool
    let trailingView: (Tab) -> Trailing

    init(
        tabs: [Tab],
        title: @escaping (Tab) -> String,
        selection: Binding<Tab>,
        hasTrailing: @escaping (Tab) -> Bool = { _ in false },
        @ViewBuilder trailing: @escaping (Tab) -> Trailing
    ) {
        self.tabs = tabs
        self.title = title
        self._selection = selection
        self.hasTrailing = hasTrailing
        self.trailingView = trailing
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(tabs, id: \.self) { item in
                CapsuleTabItem(
                    title: title(item),
                    isOn: selection == item,
                    hasTrailing: hasTrailing(item),
                    trailingView: { trailingView(item) },
                    onSelect: { selection = item }
                )
            }
            Spacer()
        }
    }
}

private struct CapsuleTabItem<Trailing: View>: View {
    let title: String
    let isOn: Bool
    let hasTrailing: Bool
    let trailingView: () -> Trailing
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(AppTheme.bodyFont)
                .foregroundColor(isOn ? AppTheme.primaryForeground(scheme) : AppTheme.ink(scheme))

            if hasTrailing {
                trailingView()
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, hasTrailing ? 8 : 13)
        .frame(minHeight: 32)
        .background(bgColor)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(borderColor, lineWidth: 1)
        )
        .cornerRadius(8)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
        .pointerCursor()
        .onTapGesture {
            onSelect()
        }
    }

    private var bgColor: Color {
        if isOn {
            return hovering ? AppTheme.primaryHover(scheme) : AppTheme.primary(scheme)
        }
        return hovering ? AppTheme.sidebarHover(scheme) : Color.clear
    }

    private var borderColor: Color {
        if isOn {
            return AppTheme.primary(scheme)
        }
        return hovering ? AppTheme.dim(scheme).opacity(0.5) : Color.clear
    }
}

extension CapsuleTabBar where Trailing == EmptyView {
    init(
        tabs: [Tab],
        title: @escaping (Tab) -> String,
        selection: Binding<Tab>
    ) {
        self.init(tabs: tabs, title: title, selection: selection) { _ in EmptyView() }
    }
}

/// 页面容器（BasePage：外边距 24、行距 16、内容顶对齐）
struct PageContainer<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 主题按钮（对齐 server AppButton：圆角 8、12 号字，primary 实心中性主色、
/// secondary 描边透明底、danger 浅底红字）
struct AppButton: View {
    enum Variant { case primary, secondary, danger, success, flat }
    enum Size {
        case regular   // 页面级：高 32、圆角 8、水平 16
        case inline    // 卡片行内：高 28、圆角 8、水平 8
    }

    let title: String
    var variant: Variant = .primary
    var size: Size = .regular
    var disabled = false
    /// 兼容旧调用点（旧顶栏 chrome 底的悬停提档）；HUD 主题下无差异，忽略
    var onChrome = false
    let action: () -> Void

    init(
        _ title: String,
        variant: Variant = .primary,
        size: Size = .regular,
        disabled: Bool = false,
        onChrome: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.variant = variant
        self.size = size
        self.disabled = disabled
        self.onChrome = onChrome
        self.action = action
    }

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(AppTheme.bodyFont.weight(.semibold))
                .foregroundColor(fgColor)
                .padding(.horizontal, size == .regular ? 16 : 8)
                .frame(minHeight: size == .regular ? 32 : 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .background(
            RoundedRectangle(cornerRadius: 8).fill(bgColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(borderColor, lineWidth: borderWidth)
        )
        .onHover { hovering = $0 }
        .pointerCursor()
    }

    private var fgColor: Color {
        switch variant {
        case .primary, .success:
            return AppTheme.primaryForeground(scheme)
        case .danger:
            return AppTheme.danger(scheme)
        case .secondary:
            return AppTheme.ink(scheme)
        case .flat:
            return AppTheme.dim(scheme)
        }
    }

    private var bgColor: Color {
        if hovering && !disabled {
            switch variant {
            case .primary, .success:
                return AppTheme.primaryHover(scheme)
            case .danger:
                return AppTheme.danger(scheme).opacity(0.18)
            case .secondary, .flat:
                return AppTheme.pearl(scheme)
            }
        }
        switch variant {
        case .primary, .success:
            return AppTheme.primary(scheme)
        case .danger:
            return AppTheme.danger(scheme).opacity(0.10)
        case .secondary, .flat:
            return .clear
        }
    }

    private var borderColor: Color {
        if variant == .secondary {
            return hovering && !disabled ? AppTheme.dim(scheme).opacity(0.5) : AppTheme.border(scheme)
        }
        if (variant == .danger || variant == .success) && hovering && !disabled {
            return (variant == .danger ? AppTheme.danger(scheme) : AppTheme.success(scheme)).opacity(0.5)
        }
        return .clear
    }

    private var borderWidth: CGFloat { variant == .secondary ? 1 : 0 }
}

/// 单行输入框（圆角 8、1px 边框、高 32）
struct AppTextField: View {
    let placeholder: String
    var secure = false
    @Binding var text: String
    var disabled = false
    /// 回车或失焦时回调（用于无需点击保存即生效的字段）
    var onCommit: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if secure {
                SecureField(placeholder, text: $text)
                    .textFieldStyle(.plain)
            } else {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
            }
        }
        .font(AppTheme.bodyFont)
        .foregroundColor(AppTheme.ink(scheme))
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 32)
        .background(AppTheme.inputBg(scheme))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(focused ? AppTheme.primary(scheme) : AppTheme.hairline(scheme), lineWidth: 1)
        )
        .disabled(disabled)
        .focused($focused)
        .onSubmit { onCommit?() }
        .onChange(of: focused) { _, isFocused in
            // 失焦同样视为输入完成；未提供回调时保持纯展示
            if !isFocused { onCommit?() }
        }
    }
}

extension View {
    /// 手型光标（Qt setCursor(PointingHandCursor) 的对应物）
    func pointerCursor() -> some View {
        onHover { hovering in
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}

// MARK: - 流式布局（胶囊自然跟随：按内容宽度从左到右排，放不下换行）

/// 简单流式布局，代替按列的网格：子视图保持自然宽度依次排列，超出可用宽度时换行。
struct FlowLayout: Layout {
    /// 水平与垂直间距共用一个值
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = computeRows(proposal: proposal, subviews: subviews)
        let height = rows.isEmpty ? 0
            : rows.reduce(0) { $0 + $1.height } + CGFloat(rows.count - 1) * spacing
        return CGSize(width: rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in computeRows(proposal: proposal, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(proposal: ProposedViewSize, subviews: Subviews) -> [Row] {
        let maxWidth = proposal.width ?? .infinity
        var rows: [Row] = []
        var current = Row()
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let gap = current.indices.isEmpty ? 0 : spacing
            if current.width > 0, current.width + gap + size.width > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.indices.append(index)
            current.width += (current.indices.count == 1 ? 0 : spacing) + size.width
            current.height = max(current.height, size.height)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
