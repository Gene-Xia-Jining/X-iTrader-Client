import SwiftUI
import AppKit
import iTraderCore

/// 设置弹窗：左侧分类导航 + 右侧内容（由应用菜单「设置…」(⌘,) 弹出）。
///
/// 分类：
/// - 通用：代理服务器配置（原「偏好设置」页内容）；
/// - 外观：毛玻璃效果开关；
/// - 运行环境：解释器与已装依赖的清单（只读展示）；
/// - 应用图标：从 20 枚候选里挑一枚。
///
/// 服务器地址与测试连接在顶栏服务器弹窗（点击服务器状态胶囊）；
/// 软件更新在顶栏版本胶囊（点击即检查更新）。
struct SettingsSheet: View {
    @ObservedObject var appState: AppState
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme

    /// 设置分类（声明顺序即左栏顺序）
    enum Tab: String, CaseIterable, Identifiable {
        case general, appearance, environment, appIcon

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: return "通用"
            case .appearance: return "外观"
            case .environment: return "运行环境"
            case .appIcon: return "应用图标"
            }
        }

        var systemImage: String {
            switch self {
            case .general: return "gearshape"
            case .appearance: return "paintpalette"
            case .environment: return "shippingbox"
            case .appIcon: return "app.badge"
            }
        }
    }

    @State private var tab: Tab = .general
    /// 运行环境清单：只在首次切到「运行环境」时扫描一次，来回切分类不重扫
    @State private var inventory: RuntimeInventory?
    @State private var inventoryScanned = false
    /// 点弹窗外关闭的窗口级监视器（sheet 开着时安装，关闭即卸）
    @State private var outsideClickMonitor = SheetOutsideClickMonitor()

    var body: some View {
        // 无标题行：左导航 + 分隔线 + 右内容直接铺开，按 Esc 或点弹窗外关闭
        HStack(alignment: .top, spacing: 0) {
            sidebar
            Rectangle()
                .fill(AppTheme.hairline(scheme))
                .frame(width: 1)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // 高度吃满主窗口可用高度（上下留白），内容超长时页内滚动。
        .frame(width: 720, height: Self.sheetHeight)
        .background(AppTheme.canvas(scheme))
        // 无「完成」按钮后仍可按 Esc 关闭
        .onExitCommand { onClose() }
        // 点弹窗外关闭：sheet 是独立窗口，监听左键按下，目标窗口不是 sheet 即视为点在外面
        .background(SheetWindowReporter { window in
            outsideClickMonitor.install(in: window, onOutsideClick: onClose)
        })
        .onDisappear { outsideClickMonitor.uninstall() }
    }

    /// 弹窗高度：吃满主窗口高度，上下各留一点边距（弹窗带圆角阴影，完全贴边会显得憋）。
    /// sheet 弹出后 keyWindow 会是 sheet 自己，因此只认主业务窗口；拿不到时退回屏幕可视高度。
    private static var sheetHeight: CGFloat {
        let main = NSApp.windows.first { !($0 is NSPanel) && $0.isVisible && $0.frame.height > 200 }
        let windowHeight = main?.frame.height
            ?? NSScreen.main?.visibleFrame.height
            ?? 900
        return max(420, windowHeight - 100)
    }

    // MARK: - 左栏

    /// 左栏导航：宽度随内容自适应（最长项「运行环境」自然宽），minWidth 兜底。
    /// 不铺整列底色、不画分隔线，选中项靠实底高亮区分。
    ///
    /// `fixedSize` 不能省：行内 `Spacer` 是弹性视图，不锁自然宽度的话
    /// HStack 会把剩余空间分一半给侧栏，选中胶囊被拉到几百点宽。
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Tab.allCases) { item in
                sidebarRow(item)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 16)
        .frame(minWidth: 148, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func sidebarRow(_ item: Tab) -> some View {
        let selected = tab == item
        return Button {
            tab = item
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 12))
                    .frame(width: 16)
                Text(item.title)
                    .font(AppTheme.bodyFont.weight(selected ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .foregroundColor(selected ? AppTheme.ink(scheme) : AppTheme.dim(scheme))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(selected ? AppTheme.pearl(scheme) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .pointerCursor()
    }

    // MARK: - 右栏

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .general:
            GeneralSettingsPane(appState: appState)
        case .appearance:
            AppearanceSettingsPane()
        case .environment:
            EnvironmentPane(
                inventory: inventory,
                onScan: { scanInventory(force: false) },
                onRepair: repairDependencies
            )
        case .appIcon:
            AppIconSettingsPane()
        }
    }

    /// 首次进入「运行环境」时扫一次；`force` 用于修复完成后重新取一遍。
    private func scanInventory(force: Bool) {
        guard force || !inventoryScanned else { return }
        inventoryScanned = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                RuntimeInventory.scan()
            }.value
            inventory = result
        }
    }

    /// 「修复」：复用首次启动的安装流程（pip 只补缺失/超界的包），完成后重扫。
    /// 安装期间切到 StartupView 显示进度，这里只负责收尾刷新。
    private func repairDependencies() {
        appState.environment.installAll()
        // 安装是异步的：轮询 phase 回到 ready 后再重扫，避免展示旧结论
        Task {
            while appState.environment.phase == .installing {
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            scanInventory(force: true)
        }
    }
}

// MARK: - 通用：代理服务器

/// 代理服务器配置（原「偏好设置」页内容）。换页不销毁状态：表单以
/// appState.config 为准回填，来回切换分类不会丢已保存值。
private struct GeneralSettingsPane: View {
    @ObservedObject var appState: AppState

    @Environment(\.colorScheme) private var scheme

    /// 代理模式（对应 Qt 直连/系统代理/自定义三选一）
    enum ProxyMode {
        case direct, system, custom
    }

    // 表单
    @State private var proxyMode: ProxyMode = .direct
    @State private var proxyUrl = ""

    // 表单当前展示值对应的已落库值：既用于「未改动才回填」，也用于避免重复提交
    @State private var savedProxy = ""

    var body: some View {
        ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    formLabel("代理服务器:")
                    proxyModeRow
                }
                // 地址输入框独占一行：左导航占了宽度，与三枚 radio 同行会被挤到裁切
                GridRow {
                    formLabel("")
                    AppTextField(
                        placeholder: "http://127.0.0.1:7890 或 socks5://127.0.0.1:1080",
                        text: $proxyUrl,
                        disabled: proxyMode != .custom,
                        onCommit: saveProxyIfChanged
                    )
                }
                GridRow {
                    formLabel("")
                    hintLabel("仅影响天勤行情/交易连接，iTrader 服务器始终直连；直连会忽略系统代理。socks5 代理需安装 python-socks")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: fillFromConfig)
        .onChange(of: appState.config) { _, _ in fillFromConfig() }
    }

    private func formLabel(_ text: String) -> some View {
        Text(text)
            .font(AppTheme.bodyFont)
            .foregroundColor(AppTheme.ink(scheme))
            .gridColumnAlignment(.trailing)
    }

    private func hintLabel(_ text: String) -> some View {
        Text(text)
            .font(AppTheme.dimFont)
            .foregroundColor(AppTheme.dim(scheme))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var proxyModeRow: some View {
        HStack(spacing: 16) {
            proxyRadio("直连（默认）", mode: .direct)
            proxyRadio("系统代理", mode: .system)
            proxyRadio("自定义", mode: .custom)
        }
    }

    private func proxyRadio(_ title: String, mode: ProxyMode) -> some View {
        RadioRow(
            symbol: title,
            isOn: Binding(
                get: { proxyMode == mode },
                set: { if $0 { changeProxyMode(mode) } }
            ),
            expanding: false
        )
    }

    // MARK: - 动作

    /// 代理模式切换即保存：直连/系统代理本身就是完整取值；切到自定义时先等用户填地址
    private func changeProxyMode(_ mode: ProxyMode) {
        guard proxyMode != mode else { return }
        proxyMode = mode
        switch mode {
        case .direct:
            proxyUrl = ""
            commitProxy("")
        case .system:
            proxyUrl = ""
            commitProxy("system")
        case .custom:
            // 直连/系统代理没有可回填的地址，输入框留空等用户填写
            proxyUrl = savedProxy == "system" ? "" : savedProxy
        }
    }

    /// 代理地址输入完成（回车或失焦）即保存；只在自定义模式下生效，空值视为放弃修改
    private func saveProxyIfChanged() {
        guard proxyMode == .custom else { return }
        let value = proxyUrl.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else {
            proxyUrl = savedProxy == "system" ? "" : savedProxy
            return
        }
        proxyUrl = value
        commitProxy(value)
    }

    private func commitProxy(_ value: String) {
        guard value != savedProxy else { return }
        savedProxy = value
        appState.saveConfig(serverUrl: nil, proxyUrl: value)
    }

    /// 用当前配置回填表单（对应 Qt set_config：启动时及 config_changed 后调用）。
    /// 用户正在编辑（与已落库值不同）的字段不回填，避免把输入到一半的内容覆盖掉。
    private func fillFromConfig() {
        let config = appState.config

        let proxy = config.proxyUrl.trimmingCharacters(in: .whitespaces)
        let trimmedProxy = proxyUrl.trimmingCharacters(in: .whitespaces)
        // 自定义模式下输入框为空：用户刚切过来还没填，别把单选跳回直连
        let awaitingCustomInput = proxyMode == .custom && trimmedProxy.isEmpty
        let editingProxy = !trimmedProxy.isEmpty && trimmedProxy != savedProxy
        if !awaitingCustomInput && !editingProxy {
            switch proxy {
            case "system":
                proxyMode = .system
                proxyUrl = ""
            case "":
                proxyMode = .direct
                proxyUrl = ""
            default:
                proxyMode = .custom
                proxyUrl = proxy
            }
        }
        savedProxy = proxy
    }
}

// MARK: - 运行环境：解释器与依赖清单

/// 运行环境页：只读展示壳实际使用的解释器与全部已装依赖，并与构建期
/// requirements.txt 的要求逐项对比，给出结论。
///
/// 清单直接从文件系统扫（`RuntimeInventory`），不经后端——后端可能还没起来，
/// 而这一页恰恰是用户排查「为什么起不来」时最需要看的。
private struct EnvironmentPane: View {
    let inventory: RuntimeInventory?
    let onScan: () -> Void
    /// 「修复」：重装缺失/超界依赖。执行期间由外层遮罩显示进度
    let onRepair: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // 弹窗高度固定（外层 frame），这里 ScrollView 直接撑满剩余空间，超长内容页内滚动。
        ScrollView {
            content
        }
        .onAppear(perform: onScan)
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let inventory {
                conclusionBar(inventory)
                // 瀑布流：卡片按各自高度落进当前最矮的列，短卡下方不再留空白
                MasonryLayout(columns: 2, spacing: 12) {
                    ForEach(entries(inventory)) { entry in
                        entryCard(entry)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取运行环境…")
                        .font(AppTheme.dimFont)
                        .foregroundColor(AppTheme.dim(scheme))
                }
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 要求 vs 现状的总结论：全部满足为绿，有缺口为警示色，并给出各类计数。
    /// 有缺口时「修复」按钮就贴在结论里——它修的是这里列出的问题项。
    private func conclusionBar(_ inventory: RuntimeInventory) -> some View {
        let unmet = inventory.unmetCount
        let ok = inventory.requirementsAvailable && unmet == 0
        let accent = ok ? AppTheme.success(scheme)
            : (inventory.requirementsAvailable ? AppTheme.warning(scheme) : AppTheme.dim(scheme))

        return card(borderColor: accent.opacity(0.55)) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(accent)
                    Text(conclusionTitle(inventory))
                        .font(AppTheme.bodyFont.weight(.semibold))
                        .foregroundColor(ok ? AppTheme.success(scheme) : AppTheme.ink(scheme))
                    Spacer(minLength: 0)
                    if inventory.requirementsAvailable && unmet > 0 {
                        AppButton("修复", variant: .secondary, size: .inline) { onRepair() }
                    }
                }
                Text(conclusionDetail(inventory))
                    .font(AppTheme.smallFont)
                    .foregroundColor(AppTheme.dim(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func conclusionTitle(_ inventory: RuntimeInventory) -> String {
        guard inventory.requirementsAvailable else {
            return "缺少要求清单，无法对比"
        }
        if inventory.unmetCount == 0 {
            return "全部满足要求（\(inventory.totalRequirementCount) 项）"
        }
        return "有 \(inventory.unmetCount) 项不满足要求"
    }

    private func conclusionDetail(_ inventory: RuntimeInventory) -> String {
        guard inventory.requirementsAvailable else {
            return "未找到包内的 requirements.txt，只展示已安装项。重新安装应用可恢复。"
        }
        if inventory.unmetCount == 0 {
            return "运行时与已装依赖均满足要求，后端可直接运行。"
        }
        var parts: [String] = []
        if inventory.pythonStatus != .satisfied {
            parts.append(inventory.pythonStatus == .missing ? "运行时未安装" : "运行时版本不符")
        }
        if inventory.missingCount > 0 {
            parts.append("未安装 \(inventory.missingCount) 项")
        }
        if inventory.outOfRangeCount > 0 {
            parts.append("版本不符 \(inventory.outOfRangeCount) 项")
        }
        return parts.joined(separator: "、")
            + "。点「修复」重装缺失或超界的项。"
    }

    // MARK: 统一网格：运行时 + 依赖

    /// 一类条目：运行时或依赖。两类共用同一张卡与同一个网格，靠 `kind` 徽标区分。
    private enum EntryKind {
        case runtime, dependency
    }

    /// 网格里的一行（运行时或某个依赖）。
    private struct Entry: Identifiable {
        let id: String
        let kind: EntryKind
        let name: String
        /// 已装版本；nil 表示未安装
        let version: String?
        /// 要求（构建期约束）；运行时为 `3.14.x`
        let specifier: String
        let summary: String
        let bytes: Int64?
        /// 安装位置（运行时为解释器路径，依赖为 dist-info 目录）
        let path: String
        let status: RuntimeInventory.Status
    }

    /// 运行时排第一，随后是要求清单（含未安装项），最后是要求外的共享安装。
    private func entries(_ inventory: RuntimeInventory) -> [Entry] {
        var list: [Entry] = [
            Entry(
                id: "runtime",
                kind: .runtime,
                name: "Python 运行时",
                version: inventory.pythonCurrentVersion,
                specifier: inventory.pythonRequirementSpecifier,
                summary: "",
                bytes: inventory.runtimeBytes,
                path: inventory.pythonURL?.path ?? "",
                status: inventory.pythonStatus
            )
        ]

        for req in inventory.requirements {
            let dep = inventory.dependencies.first {
                $0.requirement?.canonicalName == req.canonicalName
            }
            list.append(Entry(
                id: req.canonicalName,
                kind: .dependency,
                name: req.name,
                version: dep?.version,
                specifier: req.specifier,
                summary: dep?.summary ?? "",
                bytes: dep?.bytes,
                path: dep?.path ?? "",
                status: dep?.status ?? .missing
            ))
        }
        // 已装但不在要求清单里的（共享安装带入）：附在后面
        for dep in inventory.dependencies where dep.requirement == nil {
            list.append(Entry(
                id: dep.name,
                kind: .dependency,
                name: dep.name,
                version: dep.version,
                specifier: "",
                summary: dep.summary,
                bytes: dep.bytes,
                path: dep.path,
                status: .notRequired
            ))
        }
        return list
    }

    /// 统一卡片：标题 + 分类徽标 + 状态徽标；要求/现状；大小与路径。
    private func entryCard(_ entry: Entry) -> some View {
        card(borderColor: statusColor(entry.status).opacity(0.5)) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.name)
                        .font(AppTheme.bodyFont.weight(.semibold))
                        .foregroundColor(AppTheme.ink(scheme))
                        .lineLimit(1)
                    kindBadge(entry.kind)
                    Spacer(minLength: 0)
                    statusBadge(entry.status)
                }

                // 要求 vs 现状：冲突时现状标警示色；无要求的共享安装只显示版本
                if !entry.specifier.isEmpty {
                    Text("要求 " + entry.specifier)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(AppTheme.dim(scheme))
                    Text("现状 " + (entry.version ?? "未安装"))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(entry.status == .satisfied
                            ? AppTheme.ink(scheme) : statusColor(entry.status))
                } else if let version = entry.version {
                    Text(version)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(AppTheme.dim(scheme))
                }

                if !entry.summary.isEmpty {
                    Text(entry.summary)
                        .font(AppTheme.smallFont)
                        .foregroundColor(AppTheme.dim(scheme))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 大小与路径：两类都有；未安装的依赖没有这两项
                if let bytes = entry.bytes, !entry.path.isEmpty {
                    Text(sizeText(bytes))
                        .font(AppTheme.smallFont)
                        .foregroundColor(AppTheme.dim(scheme))
                    pathText(entry.path)
                } else if !entry.path.isEmpty {
                    pathText(entry.path)
                }
            }
        }
    }

    /// 分类徽标：运行时 / 依赖（中性描边，不抢状态色）
    private func kindBadge(_ kind: EntryKind) -> some View {
        Text(kind == .runtime ? "运行时" : "依赖")
            .font(.system(size: 9))
            .foregroundColor(AppTheme.dim(scheme))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(AppTheme.border(scheme), lineWidth: 1)
            )
    }

    /// 状态徽标：满足绿、缺失/超界警示、共享安装中性
    private func statusBadge(_ status: RuntimeInventory.Status) -> some View {
        let color = statusColor(status)
        return Text(statusLabel(status))
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.12))
            )
    }

    private func statusLabel(_ status: RuntimeInventory.Status) -> String {
        switch status {
        case .satisfied: return "满足"
        case .missing: return "未安装"
        case .outOfRange: return "版本不符"
        case .notRequired: return "共享安装"
        }
    }

    private func statusColor(_ status: RuntimeInventory.Status) -> Color {
        switch status {
        case .satisfied: return AppTheme.success(scheme)
        case .missing, .outOfRange: return AppTheme.warning(scheme)
        case .notRequired: return AppTheme.dim(scheme)
        }
    }

    /// 卡片外壳：1px 描边 + 卡片底，与页内其它卡片一致
    private func card<C: View>(
        borderColor: Color? = nil,
        @ViewBuilder content: () -> C
    ) -> some View {
        content()
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8).fill(AppTheme.card(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(borderColor ?? AppTheme.border(scheme), lineWidth: 1)
            )
    }

    /// 路径小字：可选中等宽字体，方便对照目录
    private func pathText(_ path: String) -> some View {
        Text(path)
            .font(.system(size: 10, design: .monospaced))
            .foregroundColor(AppTheme.dim(scheme))
            .lineLimit(2)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - 瀑布流布局

/// 等宽多列瀑布流：每个子视图保持自身高度，按顺序落进「当前最矮的列」。
///
/// 与 `LazyVGrid` 的区别：网格按行对齐（行高取该行最高项），短卡下方会留下大片空白；
/// 这里逐列堆叠，卡片高度差异大时能明显省垂直空间。
///
/// 用 `Layout` 协议而非「测量 + PreferenceKey 回传」：后者要先渲染一帧再重排，
/// 切换分类时会闪一下；`Layout` 在同一布局周期内拿到尺寸，无二次重排。
/// 列数固定（传 2），不做按宽度自动改列——与 Windows 壳的规则保持一致。
private struct MasonryLayout: Layout {
    /// 列数
    var columns: Int = 2
    /// 列间距与行间距（这里两者取同值）
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let columnWidth = max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        // 每列当前累积高度，用来决定下一张卡片落在哪列
        var heights = Array(repeating: CGFloat(0), count: columns)
        var maxHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
            let target = tallestIndex(heights)
            heights[target] += size.height + spacing
            maxHeight = max(maxHeight, heights[target])
        }
        // 末尾多算了一个 interitem spacing，扣掉
        let totalHeight = maxHeight > 0 ? maxHeight - spacing : 0
        return CGSize(width: width, height: totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let columnWidth = max(0, (bounds.width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        // 每列下一张卡片的 y 偏移
        var offsets = Array(repeating: CGFloat(0), count: columns)

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
            let column = tallestIndex(offsets)
            let x = bounds.minX + CGFloat(column) * (columnWidth + spacing)
            let y = bounds.minY + offsets[column]
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: columnWidth, height: nil)
            )
            offsets[column] += size.height + spacing
        }
    }

    /// 当前最矮列：`sizeThatFits` 与 `placeSubviews` 用同一规则，两趟结果才一致。
    private func tallestIndex(_ heights: [CGFloat]) -> Int {
        var index = 0
        for i in 1..<heights.count where heights[i] < heights[index] {
            index = i
        }
        return index
    }
}

// MARK: - 外观：毛玻璃效果开关

/// 外观设置页。目前只有「毛玻璃效果」一项（照搬 X-iTrader-Server 的偏好设置）：
/// 开启后整窗合成桌面壁纸，顶栏 / 状态栏 / 窗口底呈半透明；关闭后全部为不透明实色。
/// 开关即时生效并持久化，无需重启（见 Preferences 与 WindowBackdrop）。
private struct AppearanceSettingsPane: View {
    @ObservedObject private var preferences = Preferences.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                glassCard
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 开关卡片：图标 + 标题与说明 + 系统开关（与 server 偏好设置同款布局）。
    private var glassCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 16))
                .foregroundColor(AppTheme.dim(scheme))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("毛玻璃效果")
                    .font(AppTheme.bodyFont)
                    .foregroundColor(AppTheme.ink(scheme))
                Text("开启后窗口合成桌面壁纸（默认开启）；关闭后使用不透明实色背景，文字与表格更清晰。")
                    .font(AppTheme.smallFont)
                    .foregroundColor(AppTheme.dim(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $preferences.isGlassEnabled)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.card(scheme)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.border(scheme), lineWidth: 1))
    }
}

// MARK: - 应用图标：20 枚候选，选中即换 Dock 与菜单栏图标

/// 应用图标选择页。候选图片来自 `AppIconCandidate`（构建期由
/// mac-swift/tools/generate_app_icons.swift 生成、build-mac.sh 拷进包内），点击即落偏好并让
/// AppDelegate 立刻应用；偏好在启动时恢复。
private struct AppIconSettingsPane: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var store = AppIconStore.shared

    /// 网格列宽：内容区约 720-148=572，5 列每列 ~106，图标 64 有余量。
    private static let columns = [GridItem(.adaptive(minimum: 96), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                hint
                LazyVGrid(columns: Self.columns, spacing: 12) {
                    ForEach(AppIconCandidate.allCases) { candidate in
                        cell(candidate)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("选择应用图标")
                .font(AppTheme.bodyFont.weight(.semibold))
                .foregroundColor(AppTheme.ink(scheme))
            Text("选中后立即生效，影响 Dock 图标与菜单栏图标，下次启动自动保持。图标为程序自绘几何图形，不使用系统字体符号。")
                .font(AppTheme.smallFont)
                .foregroundColor(AppTheme.dim(scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cell(_ candidate: AppIconCandidate) -> some View {
        let selected = store.current == candidate
        return Button {
            guard store.select(candidate) else { return }
            AppDelegate.current?.applyAppIcon(candidate)
        } label: {
            VStack(spacing: 6) {
                Image(nsImage: candidate.dockImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 56, height: 56)
                Text(candidate.title)
                    .font(AppTheme.smallFont)
                    .foregroundColor(selected ? AppTheme.primary(scheme) : AppTheme.ink(scheme))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? AppTheme.pearl(scheme) : AppTheme.card(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(selected ? AppTheme.primary(scheme) : AppTheme.border(scheme),
                            lineWidth: selected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }
}

// MARK: - 设置弹窗：点弹窗外关闭

/// 上报承载本视图的 NSWindow（sheet 自身窗口），供点外关闭监视器安装使用。
/// hitTest 返回 nil，不参与命中，不影响弹窗内容。
private struct SheetWindowReporter: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> ReporterView {
        let view = ReporterView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: ReporterView, context: Context) {
        view.onWindow = onWindow
        view.report()
    }

    final class ReporterView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        func report() {
            guard let window else { return }
            onWindow?(window)
        }
    }
}

/// 设置 sheet 的窗口级「点弹窗外关闭」监视器。
/// sheet 是独立窗口：点主窗口等 sheet 以外的区域时 AppKit 默认只响一声把点击吃掉，
/// 这里用 NSEvent 本地监视器监听本 App 的左键按下，目标窗口不是 sheet 自身即视为
/// 点在弹窗外，关闭弹窗并吞掉这次点击（避免穿透触发下层控件）。
@MainActor
final class SheetOutsideClickMonitor: @unchecked Sendable {
    private var token: Any?
    private var onOutsideClick: (() -> Void)?
    private weak var sheetWindow: NSWindow?

    func install(in window: NSWindow, onOutsideClick: @escaping () -> Void) {
        sheetWindow = window
        self.onOutsideClick = onOutsideClick
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            var swallow = false
            MainActor.assumeIsolated {
                guard let self, let sheet = self.sheetWindow else { return }
                // 点在 sheet 自身（卡片内部）：不关
                guard let target = event.window, target !== sheet else { return }
                self.onOutsideClick?()
                swallow = true
            }
            return swallow ? nil : event
        }
    }

    func uninstall() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
        onOutsideClick = nil
        sheetWindow = nil
    }
}
