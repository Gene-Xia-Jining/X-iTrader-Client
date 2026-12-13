import SwiftUI
import iTraderCore

/// 设置弹窗：左侧分类导航 + 右侧内容（由应用菜单「设置…」(⌘,) 弹出）。
///
/// 两个分类：
/// - 通用：代理服务器配置（原「偏好设置」页内容）；
/// - 运行环境：解释器与已装依赖的清单（只读展示）。
///
/// 服务器地址与测试连接在顶栏服务器弹窗（点击服务器状态胶囊）；
/// 软件更新在顶栏版本胶囊（点击即检查更新）。
struct SettingsSheet: View {
    @ObservedObject var appState: AppState
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme

    /// 设置分类（声明顺序即左栏顺序）
    enum Tab: String, CaseIterable, Identifiable {
        case general, environment

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: return "通用"
            case .environment: return "运行环境"
            }
        }

        var systemImage: String {
            switch self {
            case .general: return "gearshape"
            case .environment: return "shippingbox"
            }
        }
    }

    @State private var tab: Tab = .general
    /// 运行环境清单：只在首次切到「运行环境」时扫描一次，来回切分类不重扫
    @State private var inventory: RuntimeInventory?
    @State private var inventoryScanned = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            sidebar
            Rectangle()
                .fill(AppTheme.hairline(scheme))
                .frame(width: 1)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // 高度不固定：随内容最长处撑开。width 固定保证左右两栏比例稳定。
        .frame(width: 720)
        .background(AppTheme.canvas(scheme))
    }

    // MARK: - 左栏

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("设置")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(AppTheme.ink(scheme))
                .padding(.horizontal, 14)
                .padding(.top, 16)
                .padding(.bottom, 10)

            ForEach(Tab.allCases) { item in
                sidebarRow(item)
            }
            Spacer(minLength: 0)
        }
        .frame(width: 176)
        .background(AppTheme.chrome(scheme).opacity(scheme == .dark ? 0.35 : 0.55))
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
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(tab.title)
                    .font(.system(size: 16))
                    .foregroundColor(AppTheme.ink(scheme))
                Spacer(minLength: 12)
                // 关闭按钮放标题行右侧，与服务器信息弹窗一致，底部不留按钮行
                AppButton("完成", variant: .primary, size: .inline) { onClose() }
                    .keyboardShortcut(.cancelAction)
                    .help("关闭")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            HairlineDivider()

            switch tab {
            case .general:
                GeneralSettingsPane(appState: appState)
            case .environment:
                EnvironmentPane(
                    inventory: inventory,
                    onScan: { scanInventory(force: false) },
                    onRepair: repairDependencies
                )
            }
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
    /// 安装期间主界面会被 EnvironmentSetupOverlay 盖住显示进度，这里只负责收尾刷新。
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
        // 通用页内容固定不多，给一个稳定的最小高度，切换分类时弹窗不跳动
        .frame(minHeight: 320)
        .onAppear(perform: fillFromConfig)
        .onChange(of: appState.config) { _ in fillFromConfig() }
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

/// 运行环境页内容高度（用来把 ScrollView 撑到内容高度，弹窗随内容自适应）。
private struct EnvContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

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

    /// 内容实际高度：用来把 ScrollView 撑到内容高度，弹窗随内容自适应；
    /// 超过上限（屏幕可用高度）则滚动，避免弹窗超出屏幕。
    @State private var contentHeight: CGFloat = 0

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        ScrollView {
            content
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: EnvContentHeightKey.self, value: geo.size.height)
                    }
                )
        }
        .frame(height: min(contentHeight, Self.maxHeight))
        .onPreferenceChange(EnvContentHeightKey.self) { contentHeight = $0 }
        .onAppear(perform: onScan)
    }

    /// 内容区高度上限：屏幕可用高度减去顶部留白，留出空间给标题与底部。
    private static var maxHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 900
        return max(320, screen - 220)
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let inventory {
                pythonCard(inventory)
                conclusionBar(inventory)
                dependenciesSection(inventory)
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

    // MARK: 依赖区

    @ViewBuilder
    private func dependenciesSection(_ inventory: RuntimeInventory) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("依赖要求")
                .font(AppTheme.headFont)
                .foregroundColor(AppTheme.ink(scheme))
            Text("要求 \(inventory.totalRequirementCount) 项 · 已装 \(inventory.dependencies.count) 项")
                .font(AppTheme.smallFont)
                .foregroundColor(AppTheme.dim(scheme))
            Spacer(minLength: 0)
            if inventory.unmetCount > 0 {
                AppButton("修复", variant: .secondary, size: .inline) { onRepair() }
                    .help("重新安装缺少或版本不符的依赖")
            }
        }

        // 要求清单逐项列出（含缺失项），每项对应一张卡；不在要求里的共享安装附在后面
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(requirementRows(inventory), id: \.id) { row in
                dependencyCard(row)
            }
        }
    }

    /// 要求清单 + 不在要求里的已装项，合成一份展示行。
    /// 要求项即使没装也展示（标「未安装」），这样「要求 vs 现状」才完整。
    private struct Row: Identifiable {
        let id: String
        let name: String
        /// 已装版本；nil 表示未安装
        let version: String?
        let specifier: String
        let summary: String
        let bytes: Int64?
        let status: RuntimeInventory.Status
    }

    private func requirementRows(_ inventory: RuntimeInventory) -> [Row] {
        var rows: [Row] = []
        for req in inventory.requirements {
            let dep = inventory.dependencies.first {
                $0.requirement?.canonicalName == req.canonicalName
            }
            rows.append(Row(
                id: req.canonicalName,
                name: req.name,
                version: dep?.version,
                specifier: req.specifier,
                summary: dep?.summary ?? "",
                bytes: dep?.bytes,
                status: dep?.status ?? .missing
            ))
        }
        // 已装但不在要求清单里的（共享安装带入）：附在后面，状态 notRequired
        for dep in inventory.dependencies where dep.requirement == nil {
            rows.append(Row(
                id: dep.name,
                name: dep.name,
                version: dep.version,
                specifier: "",
                summary: dep.summary,
                bytes: dep.bytes,
                status: .notRequired
            ))
        }
        return rows
    }

    private func dependencyCard(_ row: Row) -> some View {
        card(borderColor: statusColor(row.status).opacity(0.5)) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.name)
                        .font(AppTheme.bodyFont.weight(.semibold))
                        .foregroundColor(AppTheme.ink(scheme))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    statusBadge(row)
                }
                // 要求 vs 现状：要求一行、现状一行，冲突时现状标红
                if !row.specifier.isEmpty {
                    HStack(spacing: 4) {
                        Text("要求")
                            .foregroundColor(AppTheme.dim(scheme))
                        Text(row.specifier)
                            .foregroundColor(AppTheme.dim(scheme))
                    }
                    .font(.system(size: 10, design: .monospaced))
                    HStack(spacing: 4) {
                        Text("现状")
                            .foregroundColor(AppTheme.dim(scheme))
                        Text(row.version ?? "未安装")
                            .foregroundColor(row.status == .satisfied
                                ? AppTheme.ink(scheme) : statusColor(row.status))
                    }
                    .font(.system(size: 10, design: .monospaced))
                } else if let version = row.version {
                    Text(version)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(AppTheme.dim(scheme))
                }
                if !row.summary.isEmpty {
                    Text(row.summary)
                        .font(AppTheme.smallFont)
                        .foregroundColor(AppTheme.dim(scheme))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// 右上角状态徽标：满足绿、缺失/超界警示、共享安装中性
    private func statusBadge(_ row: Row) -> some View {
        let color = statusColor(row.status)
        return Text(statusLabel(row))
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.12))
            )
    }

    private func statusLabel(_ row: Row) -> String {
        switch row.status {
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

    // MARK: 卡片

    /// Python 运行时卡片：与依赖卡同形态——要求 / 现状 / 状态徽标。
    /// 要求只锁 minor（3.14.x），同 minor 的补丁版本 ABI 兼容，不算不符。
    private func pythonCard(_ inventory: RuntimeInventory) -> some View {
        card(borderColor: statusColor(inventory.pythonStatus).opacity(0.5)) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Python 运行时")
                        .font(AppTheme.bodyFont.weight(.semibold))
                        .foregroundColor(AppTheme.ink(scheme))
                    Spacer(minLength: 0)
                    pythonStatusBadge(inventory)
                }
                HStack(spacing: 4) {
                    Text("要求")
                        .foregroundColor(AppTheme.dim(scheme))
                    Text(inventory.pythonRequirementSpecifier)
                        .foregroundColor(AppTheme.dim(scheme))
                }
                .font(.system(size: 10, design: .monospaced))
                HStack(spacing: 4) {
                    Text("现状")
                        .foregroundColor(AppTheme.dim(scheme))
                    Text(inventory.pythonCurrentVersion ?? "未安装")
                        .foregroundColor(inventory.pythonStatus == .satisfied
                            ? AppTheme.ink(scheme) : statusColor(inventory.pythonStatus))
                }
                .font(.system(size: 10, design: .monospaced))

                if inventory.installed {
                    Text("\(sizeText(inventory.runtimeBytes ?? 0)) · 解释器 " + (inventory.pythonActualVersion ?? "未知"))
                        .font(AppTheme.smallFont)
                        .foregroundColor(AppTheme.dim(scheme))
                }
                pathText(inventory.pythonURL?.path ?? "（运行时未安装）")
            }
        }
    }

    private func pythonStatusBadge(_ inventory: RuntimeInventory) -> some View {
        let status = inventory.pythonStatus
        let color = statusColor(status)
        let label: String = {
            switch status {
            case .satisfied: return "满足"
            case .missing: return "未安装"
            case .outOfRange: return "版本不符"
            case .notRequired: return "已安装"
            }
        }()
        return Text(label)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.12))
            )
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
