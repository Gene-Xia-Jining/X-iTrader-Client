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
        .frame(width: 720, height: 520)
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
                    onScan: scanInventoryIfNeeded
                )
            }
        }
    }

    /// 首次进入「运行环境」时扫一次；目录遍历是阻塞 IO，放后台线程。
    private func scanInventoryIfNeeded() {
        guard !inventoryScanned else { return }
        inventoryScanned = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                RuntimeInventory.scan()
            }.value
            inventory = result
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

/// 运行环境页：只读展示壳实际使用的解释器与全部已装依赖。
///
/// 清单直接从文件系统扫（`RuntimeInventory`），不经后端——后端可能还没起来，
/// 而这一页恰恰是用户排查「为什么起不来」时最需要看的。
private struct EnvironmentPane: View {
    let inventory: RuntimeInventory?
    let onScan: () -> Void

    @Environment(\.colorScheme) private var scheme

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let inventory {
                    pythonCard(inventory)
                    if inventory.dependencies.isEmpty {
                        Text("未检测到已安装的依赖。")
                            .font(AppTheme.dimFont)
                            .foregroundColor(AppTheme.dim(scheme))
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("依赖")
                                .font(AppTheme.headFont)
                                .foregroundColor(AppTheme.ink(scheme))
                            Text("\(inventory.dependencies.count) 项 · "
                                + sizeText(inventory.dependencyBytes))
                                .font(AppTheme.smallFont)
                                .foregroundColor(AppTheme.dim(scheme))
                        }
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                            ForEach(inventory.dependencies) { dep in
                                dependencyCard(dep)
                            }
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
        .onAppear(perform: onScan)
    }

    // MARK: 卡片

    private func pythonCard(_ inventory: RuntimeInventory) -> some View {
        card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(AppTheme.primary(scheme))
                        .frame(width: 30, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8).fill(AppTheme.pearl(scheme))
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Python 运行时")
                            .font(AppTheme.bodyFont.weight(.semibold))
                            .foregroundColor(AppTheme.ink(scheme))
                        Text(inventory.installed
                            ? "\(inventory.pythonVersion) · \(sizeText(inventory.runtimeBytes ?? 0))"
                            : "未安装")
                            .font(AppTheme.smallFont)
                            .foregroundColor(inventory.installed
                                ? AppTheme.dim(scheme) : AppTheme.warning(scheme))
                    }
                    Spacer(minLength: 0)
                }
                pathText(inventory.pythonURL?.path ?? "（运行时未安装）")
            }
        }
    }

    private func dependencyCard(_ dep: RuntimeInventory.Dependency) -> some View {
        card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(dep.name)
                        .font(AppTheme.bodyFont.weight(.semibold))
                        .foregroundColor(AppTheme.ink(scheme))
                        .lineLimit(1)
                    Text(dep.version)
                        .font(AppTheme.smallFont)
                        .foregroundColor(AppTheme.dim(scheme))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(sizeText(dep.bytes))
                        .font(AppTheme.smallFont)
                        .foregroundColor(AppTheme.dim(scheme))
                }
                if !dep.summary.isEmpty {
                    Text(dep.summary)
                        .font(AppTheme.smallFont)
                        .foregroundColor(AppTheme.dim(scheme))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// 卡片外壳：1px 描边 + 卡片底，与页内其它卡片一致
    private func card<C: View>(@ViewBuilder content: () -> C) -> some View {
        content()
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8).fill(AppTheme.card(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(AppTheme.border(scheme), lineWidth: 1)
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
