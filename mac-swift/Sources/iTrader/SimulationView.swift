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

/// 「常见问题 / 账户信息」入口胶囊的屏幕坐标（.global），供对应弹窗锚定到按钮下方。
/// 一个键按项 id 收集多份坐标：弹窗定位时按自己的按钮取，避免再开一套 PreferenceKey。
private struct EntryCapsuleAnchorKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        // PillStrip 的 dragLayer 会再渲染一份未布局副本（frame 为 .zero），忽略零值
        for (id, frame) in nextValue() where frame != .zero { value[id] = frame }
    }
}

/// 实盘「快速开始」弹窗内容自然高度（ScrollView 内容少时不撑满整屏，按此收缩）
private struct StartContentHeightKey: PreferenceKey {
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

// MARK: - 页顶入口工具条（隐形三区：项可拖动重排，布局存 UserDefaults）

/// 页顶入口行的可拖项：入口胶囊 + 「成交明细」+ 周期组 + 全景/重置。
/// 整行所有按钮都能拖动、都能记住顺序（rawValue 直接落 JSON，新增项由 sanitized 补齐）。
enum EntryBarItem: String, CaseIterable, Codable, Identifiable {
    case detail, period, fitAll, reset, start, symbol, showTrade, account, trades, faq

    var id: String { rawValue }

    var title: String {
        switch self {
        case .detail: return "成交明细"
        case .period: return "周期"
        case .fitAll: return "全景"
        case .reset: return "重置"
        case .start: return "快速开始"
        case .symbol: return "行情品种"
        case .showTrade: return "显示交易"
        case .account: return "账户信息"
        case .trades: return "历史成交"
        case .faq: return "常见问题"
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
        case .symbol: return "chart.line.uptrend.xyaxis"
        case .showTrade: return "eye"
        case .account: return "person.crop.circle"
        case .trades: return "clock.arrow.circlepath"
        case .faq: return "questionmark.circle"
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
        case .showTrade: return AppTheme.iconManual(s)
        case .account: return AppTheme.iconLive(s)
        case .trades: return AppTheme.iconLog(s)
        case .faq: return AppTheme.iconTheme(s)
        }
    }

    /// 默认分区：左「成交明细 / 行情品种 / 账户信息 / 历史成交」，中「周期」，右「快速开始 / 常见问题 / 全景 / 重置 / 显示交易」。
    static let defaultLead: [EntryBarItem] = [.detail, .symbol, .account, .trades]
    static let defaultCenter: [EntryBarItem] = [.period]
    static let defaultTrailing: [EntryBarItem] = [.start, .faq, .fitAll, .reset, .showTrade]

    static var defaultArrangement: (order: [EntryBarItem], leadEnd: Int, centerEnd: Int) {
        (defaultLead + defaultCenter + defaultTrailing,
         defaultLead.count, defaultLead.count + defaultCenter.count)
    }

    /// 去重 + 补缺失：旧档缺项追加到尾部（与顶栏 TopBarPill.sanitized 同规则）。
    static func sanitized(_ order: [EntryBarItem], allowed: [EntryBarItem] = allCases) -> [EntryBarItem] {
        var seen = Set<EntryBarItem>()
        var clean = order.filter { allowed.contains($0) && seen.insert($0).inserted }
        for item in allowed where !seen.contains(item) { clean.append(item) }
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
    /// v8：左=成交明细/行情品种/账户信息/历史成交，中=周期，右=快速开始/常见问题/全景/重置/显示交易。
    private let storageKey: String
    /// 本页允许出现的入口项（实盘页不含「常见问题」）
    private let allowed: [EntryBarItem]

    static let shared = EntryBarOrderStore()
    /// 实盘页独立顺序存档：与模拟页同一套入口行，但没有「常见问题」
    @MainActor static let live = EntryBarOrderStore(
        storageKey: "live.entryOrder.v1",
        allowed: EntryBarItem.allCases.filter { $0 != .faq }
    )

    init(defaults: UserDefaults = .standard,
         storageKey: String = "sim.entryOrder.v8",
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
        let lead = min(max(restored.leadEnd, 0), clean.count)
        let center = min(max(restored.centerEnd, lead), clean.count)
        order = clean
        leadEnd = lead
        centerEnd = center
        // 首次播种立即落盘：不拖动也留下存档
        if seeded { save() }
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
    }

    /// v5 旧档结构：只有六个入口胶囊项。
    private struct LegacySnapshot: Codable {
        var order: [EntryBarItem]
        var lead: Int
        var center: Int
    }
}

/// 行情页（模拟交易 / 实盘交易共用）：主体是实时行情（K 线 + 逐笔明细），快速开始 /
/// 账户信息 / 历史成交 / 常见问题模块收进弹窗，由页顶入口胶囊打开。
/// kind 决定账户类别：行情叠加层、持仓合约跟随、弹窗内容与入口项（实盘无常见问题）都按它分派。
struct SimulationView: View {
    let kind: RecordKind
    @EnvironmentObject var appState: AppState
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var entryBarOrder: EntryBarOrderStore

    init(kind: RecordKind = .sim) {
        self.kind = kind
        _entryBarOrder = ObservedObject(wrappedValue: kind == .live ? EntryBarOrderStore.live : EntryBarOrderStore.shared)
    }

    /// 当前打开的入口弹窗（页顶胶囊对应各类；一次只开一个）。
    /// 成交明细不走这里：它照 server 做成贴按钮下方弹出的浮层（无遮罩、无标题行）。
    private enum SimDialog: String, Identifiable {
        case start, account, trades, faq
        var id: String { rawValue }

        var title: String {
            switch self {
            case .start: return "快速开始"
            case .account: return "账户信息"
            case .trades: return "历史成交"
            case .faq: return "常见问题"
            }
        }

        /// 对应的页顶入口项：有值说明这个弹窗锚定到该按钮下方弹出，nil 则居中
        var entryItem: EntryBarItem? {
            switch self {
            case .account: return .account
            case .faq: return .faq
            case .start, .trades: return nil
            }
        }
    }

    @State private var dialog: SimDialog?
    /// 成交标记显隐：与 K 线图共用偏好键，入口工具条开关即时生效
    @AppStorage("kline.showTradeMarks") private var showTradeMarks: Bool = true

    // 表单
    @State private var phone = ""
    @State private var password = ""
    @State private var passwordVisible = false
    /// 眼睛按钮取回的已存明文：按此值回填时不算用户修改，避免失焦重复提交密码
    @State private var revealedPassword = ""
    /// 上一次从后端回填的账号：只有输入框未被编辑时才跟随 accounts 刷新，避免冲掉正在输入的内容
    @State private var lastAccountPhone = ""
    /// 第 3 步自动保存的结果提示（成功 / 失败），空串不显示
    @State private var accountHint = ""
    @State private var accountHasError = false
    @FocusState private var passwordFocused: Bool
    // 已存模拟账户 => 后端不回传密码，但会返回「已设置」与长度，用于按真实长度绘制掩码圆点
    @State private var hasStoredPassword = false
    @State private var storedPasswordLength = 0
    // 服务器地址（与设置页同一份配置；留空时后端已写入默认地址）
    @State private var serverUrl = ""
    /// 上一次从后端回填的地址：只有输入框未被编辑时才跟随配置刷新，避免冲掉正在输入的内容
    @State private var lastConfigServerUrl = ""
    @State private var serverTesting = false
    @State private var showServerHelp = false
    @State private var serverHelpHover = false
    // 品种单选（服务器品种；已订阅但不在服务器列表的品种保留显示）
    @State private var selectedSymbol = ""
    @State private var keptSymbols: [String] = []
    // 交易策略单选（服务器策略目录）
    @State private var selectedStrategy = ""
    // 仓位乘数：默认 1；最小 1（仓位管理不可关闭）
    @State private var lotMultiplier = "1"
    @FocusState private var multiplierFocused: Bool
    // 步骤 8 的说明弹窗与保存结果提示
    @State private var showMultiplierHelp = false
    @State private var multiplierHelpHover = false
    @State private var multiplierHint = ""
    @State private var multiplierHintError = false
    /// 加减号按钮的悬停态：按下即改值并保存，因此不需要输入框失焦才生效
    @State private var multiplierMinusHover = false
    @State private var multiplierPlusHover = false
    /// 乘数保存请求在途：此时不让 accounts 刷新回填，避免刚点出来的值被旧值盖掉
    @State private var multiplierSaving = false
    // 测试连接进行中（按钮置灰）
    @State private var testing = false
    // 步骤 6 / 7 的说明弹窗（原步骤下方的提示行）
    @State private var showSymbolHelp = false
    @State private var symbolHelpHover = false
    // 步骤 6 的品种选择弹窗
    @State private var showSymbolPicker = false
    /// 弹窗的品类过滤器（全部品种 / 国内商品 / 股指 / 国债）：单选
    @State private var symbolFilter: SymbolFilter = .all
    /// 当前过滤器下的品种胶囊列表实际高度：弹窗据此自适应高度，避免底部留白
    @State private var symbolListHeight: CGFloat = 0
    /// 「全部品种」那一档的列表高度：弹窗顶边以它为准，切换过滤器只收缩下边距
    @State private var symbolMaxListHeight: CGFloat = 0
    // 步骤 5「申请 Token」的说明弹窗 + 申请中的回执
    @State private var showTokenHelp = false
    @State private var tokenHelpHover = false
    @State private var tokenRequesting = false
    /// 本次申请的返回值；空串时提示行改为跟随后端实时状态
    @State private var tokenMessage = ""
    /// 已申请过（待审核 / 有有效 token）时点击胶囊改为弹出申请记录
    @State private var showTokenRecords = false
    // 步骤 1 的下载入口弹窗（手机端 / App Store / Windows 三个链接）
    @State private var showDownloadLinks = false
    // 步骤 3 的账号信息弹窗（手机号 / 密码 / 测试连接）
    @State private var showAccountEditor = false
    /// 步骤 3 胶囊右端问号的说明弹层
    @State private var showAccountHelp = false
    @State private var accountHelpHover = false
    /// 弹窗内「测试连接」的结果：弹层开着时不再叠 alert，就地显示
    @State private var testHint = ""
    @State private var testHintError = false
    // 弹窗（对应 Qt QMessageBox）
    @State private var alert: ActiveAlert?
    // 明细表单击 → K 线图跳转焦点（seq 让同一行重复点击也能再次居中）
    @State private var chartJumpRequest: ChartJumpRequest?
    @State private var chartJumpSeq = 0
    /// 页面级点击表格外空白 → 递增该 token 让明细表清除选中（照 server 的页面级 clearSelection）
    @State private var clearSelectionToken = 0
    // 明细表日期范围与排序（本会话内有效）：默认最新在后（旧→新，符合阅读顺序）
    @State private var detailDateRange = "all"
    @State private var detailNewestFirst = false
    /// 明细表自定义区间起止日期（北京时间日粒度）：默认近一年到今日，与 server 信号页同口径
    @State private var detailCustomStartDate: Date = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
    @State private var detailCustomEndDate: Date = Date()

    /// 明细表按内容算出的自然高度，浮层据此定高（避免表格内部的 GeometryReader 把卡片撑满）
    @State private var detailNaturalHeight: CGFloat = 260
    /// 明细表按内容算出的自然宽度，浮层据此定宽（客户端 8 列会比 server 基准 636 宽）
    @State private var detailNaturalWidth: CGFloat = 0
    /// 成交明细浮层显隐（照 server：贴「成交明细」按钮下方弹出，无遮罩变暗）
    @State private var showTradeDetail = false
    /// 「成交明细」按钮的屏幕坐标（由 preference 上报），供浮层锚定到按钮下方
    @State private var tradeDetailAnchor: CGRect = .zero

    @State private var showKlineSymbolPicker = false
    /// 品种按钮悬停淡底（与入口胶囊同款 hover 反馈）
    @State private var symbolHover = false
    /// 品种按钮在页面坐标系里的 frame（由 preference 上报），供弹层锚定到按钮附近
    @State private var klinePickerAnchor: CGRect = .zero
    /// 需要锚定弹出的入口胶囊（常见问题 / 账户信息）的屏幕坐标，按 EntryBarItem.rawValue 索引
    @State private var entryCapsuleAnchors: [String: CGRect] = [:]
    // 页顶入口工具条：整行按钮（成交明细 / 入口胶囊 / 周期 / 全景 / 重置）三区可拖，
    // 顺序存 UserDefaults（见文件头部 EntryBarItem / EntryBarOrderStore）
    /// 入口行「全景 / 重置」按钮的请求（值传递给图表；seq 自增保证重复点击也触发）
    @State private var chartControlRequest: ChartControlRequest?
    @State private var chartControlSeq = 0
    /// 实盘「快速开始」弹窗内容高度：内容少时卡片按内容收缩，不留大片空白
    @State private var startContentHeight: CGFloat = 0

    var body: some View {
        // 明细表不再常驻右栏：入口行最左「成交明细」按钮，点击弹窗显示。
        VStack(spacing: 0) {
            entryRow
                .padding(.bottom, 4)
            MarketChartView(appState: appState, klineStore: appState.klineStore,
                            jumpRequest: chartJumpRequest, controlRequest: chartControlRequest,
                            onBackToLatest: {
                                // 清掉明细表选中与跳转焦点（照 server 的 backToLatest）
                                chartJumpRequest = nil
                                clearSelectionToken += 1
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
        .onPreferenceChange(EntryCapsuleAnchorKey.self) { entryCapsuleAnchors = $0 }
        .onAppear {
            // 行情页数据按页面类别取数（K 线叠加层、持仓合约跟随、明细表）
            appState.activateKline(kind: kind.rawValue)
            if kind == .sim {
                fillFromAccount()
                fillServerUrl()
                // 第 5 步要在胶囊后显示当前审批状态，进页面时拉一次
                appState.refreshTokenStatus()
            }
        }
        .onChange(of: appState.accounts) { _, _ in
            if kind == .sim { fillFromAccount() }
        }
        .onChange(of: appState.serverStrategies) { _, _ in
            if kind == .sim { preselectDefaultStrategyIfNeeded() }
        }
        .onChange(of: appState.config) { _, _ in
            if kind == .sim { fillServerUrl() }
        }
        .onChange(of: showAccountEditor) { _, presented in
            // 弹窗被 Esc 等非按钮方式关闭时输入框不会失焦，补一次保存
            if !presented { saveAccountIfChanged() }
        }
        .alert(item: $alert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("好"))
            )
        }
        .sheet(isPresented: $showAccountEditor) {
            accountEditor
                .onAppear { setTestHint("", isError: false) }
        }
        .sheet(isPresented: $showDownloadLinks) {
            downloadLinks
        }
        .sheet(isPresented: $showTokenRecords) {
            tokenRecordsDialog
        }
        // 成交明细浮层：贴「成交明细」按钮下方弹出（照 server），无遮罩变暗、无标题行
        .overlay {
            if showTradeDetail {
                tradeDetailOverlay()
            }
        }
        // 入口弹窗（快速开始 / 账户信息 / 历史成交 / 常见问题）：声明在浮层之后，盖住浮层
        .overlay {
            if let dialog, !(kind == .live && dialog == .faq) {
                dialogContainer(for: dialog)
            }
        }
        // 步骤 6 用自绘弹层而非 sheet：macOS 的 sheet 点空白处不会关闭。
        // 声明在入口弹窗之后：快速开始弹窗里再开品种弹层时它要盖在卡片上面
        .overlay {
            if showSymbolPicker {
                symbolPickerOverlay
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
                    onSelect: { appState.setKlineRequest(symbol: $0) },
                    onClose: { showKlineSymbolPicker = false }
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
    }

    // ---- 成交明细浮层：照 server signalTablePanel，贴按钮下方弹出、无遮罩变暗 ----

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
            .background(AppTheme.card(scheme))
            .cornerRadius(14)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(AppTheme.hairline(scheme), lineWidth: 1)
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.15), radius: 18, y: 6)
            // 卡片整块吃掉点击：点在留白处不穿透到遮罩层
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .onTapGesture {}
    }

    /// 成交明细浮层（含点浮层外空白收起）。独立于入口弹窗：不开遮罩变暗、不居中。
    private func tradeDetailOverlay() -> some View {
        GeometryReader { proxy in
            let layout = tradeDetailPanelLayout(in: proxy.size, anchor: tradeDetailLocalAnchor(in: proxy))
            ZStack(alignment: .topLeading) {
                // 点浮层外空白收起：捕获层只盖按钮所在行以下（与 server signalPanelTopInset 同思路），
                // 不挡住同一行的其他入口按钮。用 Button + 透明 Color 而不是 Rectangle+onTapGesture：
                // 后者在本页的 overlay 层级里命中不可靠（点了没反应），与 dialogMask 同款写法才稳定。
                Button { closeTradeDetail() } label: {
                    Color.black.opacity(0.0001)
                }
                .buttonStyle(.plain)
                .padding(.top, max(0, layout.top - Self.tradeDetailPanelGap))
                .zIndex(1)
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
        withAnimation(.easeInOut(duration: 0.15)) { showTradeDetail = false }
        clearSelectionToken += 1
    }

    // ---- 成交明细浮层内容：表格按内容定高，封顶到浮层可用高度、表内滚动 ----

    private var tradeDetailDialogContent: some View {
        TradeDetailTable(
            trades: appState.activeTradeHistory,
            varietyCode: ChartTool.variety(appState.klineSymbol),
            dateRange: $detailDateRange,
            newestFirst: $detailNewestFirst,
            customStartDate: $detailCustomStartDate,
            customEndDate: $detailCustomEndDate,
            onRowClick: { timeMs, price in
                chartJumpSeq += 1
                chartJumpRequest = ChartJumpRequest(timeMs: timeMs, price: price, seq: chartJumpSeq)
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
                withAnimation(.easeInOut(duration: 0.15)) { showTradeDetail.toggle() }
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: TradeDetailAnchorKey.self,
                        value: geo.frame(in: .global)
                    )
                }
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
                      systemImage: item.systemImage, iconTint: item.tint(scheme)) {
                closeTradeDetail()
                sendChartControl(.fitAll)
            }
        case .reset:
            ChartPill(title: item.title, isSelected: false,
                      systemImage: item.systemImage, iconTint: item.tint(scheme)) {
                closeTradeDetail()
                sendChartControl(.resetZoom)
            }
        case .showTrade:
            // 文字开关：图标+「显示交易：开/关」，普通文字色、无描边
            ShowTradeToggle(scheme: scheme, isOn: $showTradeMarks,
                            systemImage: item.systemImage ?? "eye", iconTint: item.tint(scheme),
                            onTap: { closeTradeDetail() })
        case .symbol:
            // 行情品种：与入口胶囊同款高度，文案随当前订阅品种刷新（代码 | 中文名），悬停淡底
            Button {
                closeTradeDetail()
                showKlineSymbolPicker = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: item.systemImage ?? "chart.line.uptrend.xyaxis")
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
        case .start, .account, .trades, .faq:
            entryCapsule(item.title, systemImage: item.systemImage ?? "circle",
                         iconTint: item.tint(scheme), height: 32) {
                closeTradeDetail()
                switch item {
                case .start: self.dialog = .start
                case .account: self.dialog = .account
                case .trades: self.dialog = .trades
                case .faq: self.dialog = .faq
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
    /// 跟随持仓合约时显示实际合约（如 SA701），而不是用户选的品种码；
    /// 中文名从 serverSymbolNames 按品种码查（列表里是裸品种码）。
    private var klineShortSymbolLabel: String {
        let effective = appState.effectiveKlineSymbol
        let code: String
        if KlineStore.isConcreteContract(effective) {
            code = effective.split(separator: ".").last.map(String.init) ?? effective
        } else {
            code = klineVarietyCode
        }
        if let name = appState.serverSymbolNames[effective], !name.isEmpty {
            return "\(code) | \(name)"
        }
        if let name = appState.serverSymbolNames[klineVarietyCode], !name.isEmpty {
            return "\(code) | \(name)"
        }
        return code
    }

    private var klineVarietyCode: String { ChartTool.variety(appState.klineSymbol) }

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

    /// 入口弹窗遮罩：点空白处关闭
    private var dialogMask: some View {
        Button { self.dialog = nil } label: {
            Color.black.opacity(scheme == .dark ? 0.45 : 0.2)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func dialogContainer(for dialog: SimDialog) -> some View {
        GeometryReader { proxy in
            if let entryItem = dialog.entryItem {
                // 常见问题 / 账户信息：锚定到各自入口胶囊下方（与品种弹层同款用 global 锚点
                // 换算到 overlay 本地坐标），按钮被拖到哪就跟着到哪
                let layout = anchoredDialogLayout(
                    in: proxy, dialog: dialog, anchor: entryCapsuleAnchors[entryItem.rawValue] ?? .zero
                )
                ZStack {
                    dialogMask
                    dialogCard(for: dialog, maxContentHeight: nil)
                        .frame(width: layout.width, height: layout.height, alignment: .top)
                        .position(x: layout.left + layout.width / 2, y: layout.top + layout.height / 2)
                }
            } else {
                // 快速开始 / 历史成交内容高且宽，维持居中
                ZStack {
                    dialogMask
                    dialogCard(for: dialog, maxContentHeight: proxy.size.height * 0.88)
                        .frame(maxHeight: proxy.size.height * 0.88)
                }
            }
        }
    }

    /// 锚定弹窗的几何量：贴按钮下方，水平与按钮左缘对齐（右侧放不下改右对齐）后钳进视口；
    /// 窗口矮时收缩卡片高度，至少保留最小可见高度
    private func anchoredDialogLayout(
        in proxy: GeometryProxy, dialog: SimDialog, anchor: CGRect
    ) -> (left: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat) {
        let g = proxy.frame(in: .global)
        let local = CGRect(x: anchor.minX - g.minX, y: anchor.minY - g.minY,
                           width: anchor.width, height: anchor.height)
        let width = dialogWidth(dialog)
        let rightLimit = proxy.size.width - 16
        var left = local.minX
        if left + width > rightLimit { left = local.maxX - width }
        left = min(max(left, 16), max(16, rightLimit - width))

        let maxHeight = dialog == .faq ? Self.faqCardMaxHeight : Self.accountCardMaxHeight
        // 窗口矮到按钮下方连最小高度都放不下时，顶边上收让整张卡片留在视口内
        let top = min(local.maxY + 8, max(16, proxy.size.height - Self.anchoredDialogMinHeight - 16))
        let height = min(max(proxy.size.height - top - 16, Self.anchoredDialogMinHeight), maxHeight)
        return (left, top, width, height)
    }

    /// 锚定到按钮下方弹出的入口：快速开始 7 步引导与历史成交表格较高，保持居中弹窗。
    /// 与 SimDialog.entryItem 保持一致（那边决定弹窗形态，这边决定是否上报锚点）
    private static func hasAnchoredDialog(_ item: EntryBarItem) -> Bool {
        item == .faq || item == .account
    }
    /// 锚定弹窗的高度上下限：常见问题卡片原来封顶 620（问题列表可滚），
    /// 账户信息内容较高，上限放宽到 700（对齐 WinUI DialogCard MaxHeight）
    private static let anchoredDialogMinHeight: CGFloat = 220
    private static let faqCardMaxHeight: CGFloat = 620
    private static let accountCardMaxHeight: CGFloat = 700

    @ViewBuilder
    private func dialogCard(for dialog: SimDialog, maxContentHeight: CGFloat?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(dialog.title)
                    .font(.system(size: 16))
                    .foregroundColor(AppTheme.ink(scheme))
                Spacer(minLength: 12)
                AppButton("关闭", variant: .secondary, size: .inline) { self.dialog = nil }
                    .keyboardShortcut(.cancelAction)
            }
            // 入口弹窗左右留白：历史成交 32、账户信息 24、其余 20（成交明细已改为独立浮层）
            .padding(.horizontal, (dialog == .trades) ? 32 : (dialog == .account ? 24 : 20))
            .padding(.top, 16)
            .padding(.bottom, 12)

            HairlineDivider()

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
                    .frame(height: liveStartScrollHeight(maxContentHeight: maxContentHeight))
                    .onPreferenceChange(StartContentHeightKey.self) { startContentHeight = $0 }
                } else {
                    ScrollView {
                        startGuide
                            .padding(16)
                    }
                }
            case .account:
                // 锚定在按钮下方，窗口矮时卡片高度受限：内容放 ScrollView 里表内滚动
                ScrollView {
                    AccountInfoView(
                        kind: kind,
                        mode: .info,
                        notConfiguredHint: notConfiguredHint
                    )
                    // 弹窗里内容要与标题行对齐；AccountInfoView 自身不内缩
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                }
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
            case .faq:
                if kind == .sim {
                    FaqDialog(items: Self.faqItems)
                }
            }
        }
        .frame(width: dialogWidth(dialog))
        .background(AppTheme.card(scheme))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 24, y: 10)
        // 卡片整块吃掉点击：点在标题、留白处不穿透到遮罩
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture {}
    }

    /// 实盘「快速开始」ScrollView 高度：按内容自然高度收缩，封顶到弹窗可用高度（扣标题行）
    private func liveStartScrollHeight(maxContentHeight: CGFloat?) -> CGFloat? {
        guard startContentHeight > 0 else { return nil }
        let cap = (maxContentHeight ?? 640) - 70
        return min(startContentHeight, max(cap, 120))
    }

    /// 尚未配置这类账户时的引导文案：模拟去模拟页第 3 步，实盘去实盘页「快速开始」
    private var notConfiguredHint: String {
        kind == .live
            ? "尚未配置实盘账户，请先在「快速开始」里添加账户"
            : "尚未配置模拟账户，请先在「快速开始」里保存账户"
    }

    private func dialogWidth(_ dialog: SimDialog) -> CGFloat {
        switch dialog {
        case .start: return 780
        case .account, .trades: return 860
        case .faq: return 560
        }
    }

    // MARK: - 快速开始（7 步引导）

    private var startGuide: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 12) {
                guideLabel("在开始实盘交易之前，您应该通过 1-3 个月的模拟交易建立信心。\n\n我们支持快期的模拟交易，您需要：")

                HStack(spacing: 8) {
                    guideLabel("1，安装快期客户端：")
                    entryCapsule("下载") { showDownloadLinks = true }
                }

                guideLabelWithLink("2，在快期客户端或天勤官网注册：", "https://account.shinnytech.com/")

                HStack(spacing: 8) {
                    guideLabel("3，")
                    accountEntryCapsule
                }

                serverRow

                // 第 5 步：胶囊内直接向服务器申请 Token，结果紧随其后显示
                HStack(spacing: 8) {
                    guideLabel("5，")
                    tokenEntryCapsule
                    if !tokenHint.isEmpty {
                        Text(tokenHint)
                            .font(AppTheme.dimFont)
                            .foregroundColor(tokenHintColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 8) {
                    guideLabel("6，")
                    symbolEntryCapsule
                }

                // 标题与策略胶囊同一行：策略多时在标题右侧换行，不再单占一行
                HStack(alignment: .top, spacing: 8) {
                    guideLabel("7，选择交易策略：")
                        .padding(.top, 5)
                    strategyPicker
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                multiplierRow
            }
            .padding(20)
        }
    }

    // MARK: - 常见问题（可展开；展开后只列问题，点问题弹窗看详细）

    private static let faqItems: [FaqItem] = [
        FaqItem(
            question: "模拟交易和实盘交易有什么区别？",
            answer: "模拟交易用的是快期模拟账户，资金是虚拟的，与快期客户端 / APP / 专业版里的模拟账户互通。"
            + "把回测和模拟当作实盘前的体检，确认下单、平仓、信号接收都正常后再转到实盘。"
        ),
        FaqItem(
            question: "为什么点击「自动交易」没有开启？",
            answer: "开启前客户端会先做一次启动前预检：服务器连通、账户的手机号 / 密码 / 品种 / 策略是否齐全、"
            + "Token 是否已领取、天勤账户能否登录。任一项不通过都会弹出问题清单，按清单逐项处理后重新开启即可。"
        ),
        FaqItem(
            question: "为什么改了配置要重新开启自动交易？",
            answer: "自动交易运行中修改账户、品种或策略不会立即生效，客户端会在日志里提示「下次启动生效」，"
            + "避免正在持仓的账户策略被中途换掉。想让改动生效，先关掉自动交易再重新开启。"
        ),
        FaqItem(
            question: "自动交易关着的时候收到信号会怎样？",
            answer: "信号会照常记录到交易记录里，但不会下单。这些信号不会在重新开启后补做——"
            + "恢复自动交易只对之后新到的信号生效。"
        ),
        FaqItem(
            question: "交易价格是怎么定的？",
            answer: "方向、目标仓位都由服务器决定，客户端只负责执行；成交价用的是客户端实时行情，"
            + "以对手价优先成交，不沿用信号里的参考价。"
        ),
        FaqItem(
            question: "如何选择交易品种？",
            answer: "第 6 步选的是品种（如螺纹钢、甲醇），不是具体合约：具体月份合约由服务器信号给出，"
            + "客户端只按实时行情以对手价成交。一个账户同一时间只能选一个品种。\n\n"
            + "选品种可以按三点筛：\n"
            + "1，权限。模拟账户只支持国内商品和股指 / 国债，不支持组合、套利和期权。"
            + "铁矿石、棕榈油、PTA、豆粕、原油属于特定品种，股指和国债也要单独开通，"
            + "转实盘前要先在期货公司确认权限，否则下单会报权限不足。\n"
            + "2，流动性。看持仓量和盘口深度，不要只看成交量——成交量最大的品种盘口未必厚，滑点会更大。"
            + "螺纹钢、甲醇、玻璃、纯碱、玉米、热卷、白糖、PVC 等持仓量大、盘口厚，适合起步。\n"
            + "3，单手规模。保证金 = 价格 × 合约单位 × 保证金比例。黄金一手保证金约 18–20 万，"
            + "纯碱只要约 2000 元，相差 90 倍：同样手数下风险完全不同，资金不多时先避开黄金、原油、股指这类大合约。\n\n"
            + "建议先用一个自己熟悉、流动性好的普通商品跑顺流程，稳定后再换成其他品种。"
        ),
        FaqItem(
            question: "期货的交易时间是什么时候？",
            answer: "国内期货按北京时间交易，分白盘和夜盘，周末和法定节假日休市。模拟账户的时段与实盘一致。\n\n"
            + "1，商品期货白盘：09:00–10:15、10:30–11:30、13:30–15:00，上午 10:15–10:30 休息。\n"
            + "2，商品期货夜盘：21:00 开始，收盘时间按品种不同——螺纹钢、热卷、甲醇、玻璃、纯碱、白糖、PVC 等 23:00 收；"
            + "铜、铝、锌、镍等 01:00 收；黄金、白银、原油 02:30 收。\n"
            + "3，中金所股指 / 国债：09:30–11:30、13:00–15:00，国债到 15:15，都没有夜盘。\n\n"
            + "休市时段下单不会成交，会被记为执行失败，开盘后不会自动补做。"
            + "鸡蛋、苹果、红枣、硅铁、锰硅等品种没有夜盘，具体时段以交易所公告为准。"
        ),
        FaqItem(
            question: "期货的手续费如何收取？",
            answer: "国内期货手续费由「交易所基准 + 期货公司加收」两部分构成，按品种分为固定金额和成交比例两种收取方式：\n\n"
            + "1，按固定金额（元/手）：费用固定，与行情涨跌无关。如玉米、豆粕、黄金等，交易一手收取固定的几元手续费。\n"
            + "2，按成交金额比例（万分之几）：费用随价格变动，手续费 = 成交价 × 合约单位 × 手数 × 费率比例。如螺纹钢、白银、股指等，价格越高单手费用越高。\n"
            + "3，开仓、平仓与平今仓：大部分品种开仓和平仓双边收费；部分品种日内「平今仓」免收平仓费，也有少数波动大的品种日内平今仓会惩罚性加收。\n\n"
            + "实盘可在开户时与期货公司协商佣金加收比例；每日交易结算与实际扣除费用以中国期货市场监控中心（CFMMC）结算单为准。"
        ),
        FaqItem(
            question: "同一个信号会被重复执行吗？",
            answer: "不会。每条信号在本地 SQLite 里按账户登记，已执行过的信号再次收到时只记一条日志，不会重复下单。"
        ),
        FaqItem(
            question: "关闭客户端后会继续交易吗？",
            answer: "不会。自动交易不会在下次启动时自动开启，需要手动再点一次；"
            + "关闭客户端期间也不会接收信号，重新开启后不会补做关闭期间的信号。"
        ),
        FaqItem(
            question: "出问题的时候去哪里看？",
            answer: "「系统日志」页有完整的运行日志，包含连接、信号、下单与错误信息；"
            + "交易执行明细可以在本页「账户信息」tab 查看模拟账户，实盘账户在「实盘交易」页的「账户信息」tab 查看。"
        ),
        FaqItem(
            question: "快期免费版和专业版有什么区别？",
            answer: "快期是交易终端，「免费 / 收费」由你拿到的安装包决定，而不是账户分两套：\n\n"
            + "1，单期货公司版本。由期货公司官网提供，只能登录同一家期货公司的账号，可免费使用，"
            + "基础的行情、下单、持仓与结算功能都有。\n"
            + "2，全期货公司版本（快期专业版）。由信易科技官网提供，收费产品，注册快期账户后支持 15 天免费试用。\n\n"
            + "专业版多出来的主要是面向专业交易者的功能：\n"
            + "1，多账户、多柜台同时登录（CTP、易盛、融航、杰宜斯、恒生等）。\n"
            + "2，智能交易：大单拆分算法下单、移仓换月、自定义组合、篮子下单。\n"
            + "3，风险管理：多账户风险预警、实控人分组、电话 / 邮件通知。\n"
            + "4，数据服务：历史 tick 与任意周期 K 线下载、基本面数据，以及本地 API 与天勤 Python API 取数。\n\n"
            + "价格以信易科技官网为准（专业版年费含快期专业版 + 天勤量化专业版两个产品）。"
            + "本客户端只做单账户自动交易，不需要多账户、算法下单这些专业功能，免费版即可跑通。"
        ),
        FaqItem(
            question: "天勤免费版和专业版有什么区别？",
            answer: "天勤量化（TqSdk）是 Python 行情与交易库，大部分功能免费；本客户端就用它来登录行情、下单和读取账户。\n\n"
            + "1，实盘期货公司范围。免费版目前只支持 3 家期货公司：宏源期货、徽商期货、银河期货"
            + "（即「快速开始」里「天勤免费版」那一组）；专业版可选范围大得多，同一家公司还常有多个席位可选。\n"
            + "2，账户数。免费版和专业版都支持一个快期账户绑定 3 个实盘账户，要更多需另外购买。\n"
            + "3，行情。免费版已提供全部期货、商品期权和中金所期权行情；专业版额外提供 A 股股票行情、"
            + "更稳定的行情服务器（免费版先升级、观察后再轮到专业版）。\n"
            + "4，数据与工具。专业版才有 DataDownloader 历史数据下载（tick 级与任意周期 K 线）、"
            + "EDB 数据服务（库存、现货、宏观等基本面指标）和股票模拟交易。\n"
            + "5，服务。专业版年费用户有专属讨论组，工作时间优先答疑。\n"
            + "6，价格。专业版 14888 元/年（原价 19888 元/年），企业版 30000 元/年（原价 50000 元/年），免费版免费；"
            + "具体以信易科技官网的购买页为准。\n\n"
            + "对使用本客户端的意义：单账户、指定名单内期货公司、期货品种自动交易，免费版完全够用；"
            + "只有当你所在的期货公司不在免费名单里，或需要历史数据做回测时，才需要专业版。"
        ),
        FaqItem(
            question: "天勤和快期是什么关系？",
            answer: "两者同属信易科技，是同一套账户体系下的两个产品：快期是给人看盘下单的交易终端"
            + "（客户端 / APP / 专业版），天勤是给程序调用的量化接口（TqSdk，Python 库，负责行情、数据与交易）。\n\n"
            + "1，账户通用。同一个手机号在快期客户端或天勤官网注册的账号，既能登录快期终端，"
            + "也能给天勤 TqSdk 做认证；本客户端填的「快期账号 / 快期密码」就是它。\n"
            + "2，权限只认账号。能登录哪些期货公司由账号本身决定，快期终端和天勤 TqSdk 认的是同一份权限，"
            + "不会各算一套；天勤侧的专属能力（如历史数据下载、股票模拟交易）则只看天勤订阅的版本。\n"
            + "3，模拟账户互通。天勤的模拟账户（TqKq）就是快期模拟账户，本客户端里的模拟下单"
            + "会同步出现在快期客户端和手机 APP 的持仓与成交里。\n"
            + "4，分工不同。本客户端用天勤 TqSdk 在后台登录行情、按信号调仓、读取账户数据；"
            + "你可以随时打开快期终端核对同一个账户的持仓和成交。\n"
            + "5，购买联动。天勤专业版按年订阅，是一份套餐，同时包含等时长的快期专业版客户端权限；"
            + "所以付费之后两边都能用，不需要再单独买一次快期。\n\n"
            + "简单记：天勤是给程序用的接口，快期是给人用的终端，背后的账户和资金是同一份。"
        ),
    ]

    // MARK: - 文本与链接

    private func guideLabel(_ text: String) -> some View {
        Text(text)
            .font(AppTheme.bodyFont)
            .kerning(-0.1)
            .foregroundColor(AppTheme.ink(scheme))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    /// 正文后紧跟一条外链：两段拼在同一个 Text 里，行内折行时不会断开成两行
    private func guideLabelWithLink(_ text: String, _ urlString: String) -> some View {
        var plain = AttributedString(text)
        plain.font = AppTheme.bodyFont
        plain.foregroundColor = AppTheme.ink(scheme)
        var link = AttributedString(urlString)
        link.font = AppTheme.bodyFont
        link.link = URL(string: urlString)
        link.foregroundColor = AppTheme.link
        link.underlineStyle = .single
        return Text(plain + link)
            .kerning(-0.1)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    /// 链接行：13px 灰前缀 + #007aff 下划线链接（点击打开浏览器）
    private func linkRow(_ prefix: String, _ urlString: String) -> some View {
        var prefixAttr = AttributedString(prefix)
        prefixAttr.font = Font.system(size: 13)
        prefixAttr.foregroundColor = AppTheme.dim(scheme)
        var linkAttr = AttributedString(urlString)
        linkAttr.font = Font.system(size: 13)
        linkAttr.link = URL(string: urlString)
        linkAttr.foregroundColor = AppTheme.link
        linkAttr.underlineStyle = .single
        return Text(prefixAttr + linkAttr)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    /// 20x20 圆形问号按钮，点击弹出说明文案（样式同设置页 helpButton）；步骤 4–7 共用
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

    // MARK: - 入口胶囊（文字按钮 + 可选右侧问号；步骤 1、3、5、6 共用）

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
                }
                .buttonStyle(.plain)
                .pointerCursor()

                if let helpText, let isHelpPresented, let isHelpHovering {
                    helpButtonBuilder(helpText, isHelpPresented, isHelpHovering)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, helpText == nil ? 14 : 10)
            .frame(minHeight: height)
            .background(hovering ? AppTheme.sidebarHover(scheme) : Color.clear)
            .cornerRadius(height / 2)
            .onHover { hovering = $0 }
        }
    }

    /// 「显示交易」文字开关：图标+文字（开/关），普通文字色、无描边、无系统 Toggle。
    private struct ShowTradeToggle: View {
        let scheme: ColorScheme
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
                    Text("显示交易：\(isOn ? "开" : "关")")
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

    /// 步骤 3 入口胶囊：点文字打开账号弹窗，点右侧问号看说明。
    /// 手机号与密码都填好后，文案改为当前用户手机号，避免再打开弹窗才知道登录的是谁。
    private var accountEntryCapsule: some View {
        entryCapsule(
            accountEntryLabel,
            titleColor: accountEntryColor,
            helpText: accountHelpText,
            isHelpPresented: $showAccountHelp,
            isHelpHovering: $accountHelpHover
        ) {
            showAccountEditor = true
        }
    }

    /// 手机号与密码都不为空即视为已填好（已存密码时输入框留空，按已设置计算）
    private var hasAccountInfo: Bool {
        let account = phone.trimmingCharacters(in: .whitespaces)
        let hasPassword = !password.isEmpty || hasStoredPassword
        return !account.isEmpty && hasPassword
    }

    private var accountEntryLabel: String {
        guard hasAccountInfo else { return "填入快期/天勤用户信息" }
        return "当前用户：\(phone.trimmingCharacters(in: .whitespaces))"
    }

    /// 只有「测试连接」通过的那组手机号 / 密码还在时才算已验证：
    /// 改了任一项胶囊立刻回到主题色，避免把旧验证结果当成本次凭据有效
    private var accountVerified: Bool {
        guard hasAccountInfo,
              let verified = appState.verifiedTqCredentials else { return false }
        return verified.matches(account: phone, password: comparablePassword)
    }

    /// 眼睛按钮取回的已存明文与输入框留空指的是同一份凭据，
    /// 比较前统一成空串，免得只是点了一下眼睛就把绿色消掉
    private var comparablePassword: String {
        password == revealedPassword ? "" : password
    }

    private var accountEntryColor: Color {
        accountVerified ? AppTheme.success(scheme) : AppTheme.primary(scheme)
    }

    /// 步骤 3 问号弹窗文案：说明这两个字段从哪来、什么时候保存
    private var accountHelpText: String {
        "填写快期（天勤）账号的注册手机号与密码，客户端用它登录模拟交易账户。输入完成即自动保存。"
    }

    // MARK: - 步骤 5 Token 申请胶囊

    /// 第 5 步胶囊的三种状态：可直接申请 / 已提交待审核 / 已有生效 Token
    private enum TokenCapsuleState {
        case notApplied
        case pending
        case active
    }

    /// 已提交未审核、或已有有效 Token 时，胶囊文字改为「Token 管理」并用语义色，
    /// 点击改为弹出申请记录——此时再点「申请」只会重复提交同一用途的申请。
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

    /// 步骤 5 入口胶囊：点文字直接向服务器提交申请，点右侧问号看说明。
    private var tokenEntryCapsule: some View {
        entryCapsule(
            tokenCapsuleTitle,
            titleColor: tokenCapsuleColor,
            helpText: tokenHelpText,
            isHelpPresented: $showTokenHelp,
            isHelpHovering: $tokenHelpHover
        ) {
            if tokenRequesting { return }
            if tokenCapsuleState == .notApplied {
                applyToken()
            } else {
                showTokenRecords = true
            }
        }
    }

    private var tokenCapsuleTitle: String {
        if tokenRequesting { return "申请中..." }
        return tokenCapsuleState == .notApplied ? "申请 Token" : "Token 管理"
    }

    private var tokenCapsuleColor: Color {
        guard !tokenRequesting else { return AppTheme.primary(scheme) }
        switch tokenCapsuleState {
        case .notApplied: return AppTheme.primary(scheme)
        case .pending: return AppTheme.warning(scheme)
        case .active: return AppTheme.success(scheme)
        }
    }

    /// 胶囊后的结果提示：只显示失败回执与「已拒绝」这类异常状态。
    /// 待审核 / 已通过已由胶囊文字与颜色表达，不再占一行重复说明。
    private var tokenHint: String {
        if tokenMessage.contains("失败") { return tokenMessage }
        let status = appState.tokenStatus
        if status.contains("审核") || status.contains("已通过") { return "" }
        if status.isEmpty || status == "未申请" { return "" }
        return tokenMessage.isEmpty ? status : tokenMessage
    }

    private var tokenHintColor: Color {
        let text = tokenHint
        if text.contains("失败") || text.contains("拒绝") || text.contains("错误") {
            return AppTheme.statusRed
        }
        if text.contains("已通过") { return AppTheme.statusGreen }
        return AppTheme.dim(scheme)
    }

    /// 走与后端 Token 申请相同的入口：说明留默认值，提交后由后端事件刷新状态
    private func applyToken() {
        guard !tokenRequesting else { return }
        tokenRequesting = true
        tokenMessage = ""
        Task {
            tokenMessage = await appState.requestTokenResult(description: "iTrader 智能交易系统")
            tokenRequesting = false
        }
    }

    // MARK: - 步骤 5 Token 申请记录弹窗

    private static let tokenTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// 申请记录弹窗：已申请过（待审核 / 已通过）时点胶囊打开，只读展示进度。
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

    // MARK: - 步骤 1 下载入口弹窗（手机端 / App Store / Windows）

    private var downloadLinks: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 「关闭」放在标题行右侧，与 Token 申请记录弹窗一致，底部不再单独留按钮行
            HStack(spacing: 10) {
                Text("下载快期客户端")
                    .font(AppTheme.bodyFont.weight(.semibold))
                    .foregroundColor(AppTheme.ink(scheme))
                Spacer(minLength: 12)
                AppButton("关闭", variant: .secondary, size: .inline) {
                    showDownloadLinks = false
                }
            }

            HairlineDivider()

            VStack(alignment: .leading, spacing: 6) {
                linkRow("手机端：", "https://www.shinnytech.com/products/app")
                // App Store 是手机端 iOS 渠道的子项，保留 Qt 版的 4 空格缩进
                linkRow("    App Store：", "https://itunes.apple.com/us/app/快期小q/id1187762307?l=zh&ls=1&mt=8")
                linkRow("Windows：", "https://www.shinnytech.com/products/q73")
            }
        }
        .padding(20)
        // 比账号弹窗略宽：App Store 那行链接很长，480 宽会折行
        .frame(width: 580)
    }

    // MARK: - 账号信息弹窗（手机号 / 密码 / 眼睛 / 测试连接；输入完成即保存）

    private var accountEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("填入快期/天勤用户信息")
                .font(AppTheme.bodyFont.weight(.semibold))
                .foregroundColor(AppTheme.ink(scheme))

            HairlineDivider()

            HStack(spacing: 8) {
                fieldLabel("手机号：")
                AppTextField(placeholder: "手机号", text: $phone, onCommit: saveAccountIfChanged)
            }
            HStack(spacing: 8) {
                fieldLabel("密码：")
                passwordField
                eyeButton
            }
            if !accountHint.isEmpty {
                Text(accountHint)
                    .font(AppTheme.bodyFont)
                    .foregroundColor(accountHasError ? AppTheme.danger(scheme) : AppTheme.success(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 底部一行：测试结果靠左，测试连接紧挨关闭之前（避免结果把按钮行推高）
            HStack(alignment: .center, spacing: 8) {
                if !testHint.isEmpty {
                    Text(testHint)
                        .font(AppTheme.bodyFont)
                        .foregroundColor(testHintError ? AppTheme.danger(scheme) : AppTheme.success(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        // 长错误文案先占空间换行，不去挤右侧两个按钮
                        .layoutPriority(1)
                }
                Spacer(minLength: 12)
                AppButton(testing ? "测试中..." : "测试连接", variant: .secondary, size: .inline, disabled: testing) {
                    testConnection()
                }
                AppButton("关闭", variant: .secondary, size: .inline) {
                    // 保存由 onChange(of: showAccountEditor) 兜底，这里不重复提交
                    showAccountEditor = false
                }
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 480)
    }

    /// 弹窗内字段标签：固定宽度右对齐，让两个输入框左边界对齐
    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(AppTheme.bodyFont)
            .foregroundColor(AppTheme.ink(scheme))
            .frame(width: 62, alignment: .trailing)
    }

    private var passwordField: some View {
        // 已存密码且未输入新密码时，用自绘圆点表示「密码已设置」：
        // placeholder 是浅灰辅助色，看起来像未填写的提示，不像真实密码。
        // 明文模式下若取回密码失败（password 仍为空）也保留圆点，避免误以为密码被清空
        let showMask = hasStoredPassword && password.isEmpty
        return ZStack(alignment: .leading) {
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
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 36)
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

    /// 眼睛图标按钮：图标表示点击后的效果（隐藏时睁眼=查看，明文时闭眼=隐藏）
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .frame(minWidth: 40, maxWidth: 40, minHeight: 36)
        .background(AppTheme.inputBg(scheme))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
        .pointerCursor()
    }

    // MARK: - 服务器地址行（标题 + 输入框 + 测试连接 + 问号同排；结果与手机号一致走弹窗；输入完成即保存）

    private var serverRow: some View {
        HStack(spacing: 8) {
            guideLabel("4，服务器地址：")
                .layoutPriority(1)
            AppTextField(
                placeholder: Self.serverPlaceholder,
                text: $serverUrl,
                onCommit: saveServerIfChanged
            )
            .frame(width: serverFieldWidth)
            AppButton(
                serverTesting ? "测试中..." : "测试连接",
                variant: .secondary,
                size: .inline,
                disabled: serverTesting
            ) {
                testServer()
            }
            helpButton(serverHelpText, isPresented: $showServerHelp, isHovering: $serverHelpHover)
        }
    }

    /// 地址输入框的占位文案；同时作为输入框最小宽度的度量基准
    private static let serverPlaceholder = "https://itrader.redboil.us.ci"

    /// 输入框宽度按当前内容自适应：AppTextField 内部是 maxWidth 撑满，
    /// 这里显式给宽度才能让它随输入增长。上下限防止空值时过窄、
    /// 长地址把同行的「测试连接」和问号挤出卡片。
    private var serverFieldWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 15)
        let text = serverUrl.isEmpty ? Self.serverPlaceholder : serverUrl
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
        // +16 吸收 SwiftUI 与 NSFont 的字距差异并留出光标位置，+24 是控件左右各 12 的内边距
        return min(ceil(textWidth) + 16 + 24, 420)
    }

    /// 步骤 4 问号弹窗文案：说明地址与顶栏服务器弹窗共用同一份配置
    private var serverHelpText: String {
        "这是 iTrader 智能交易服务器的地址，与顶栏「服务器状态」弹窗是同一份配置，输入完成（回车或点到别处）即时保存生效。"
    }

    /// 用配置回填服务器地址；输入框已被编辑（与上次回填值不同）时不覆盖
    private func fillServerUrl() {
        let current = appState.config.serverUrl
        if serverUrl.isEmpty || serverUrl == lastConfigServerUrl {
            serverUrl = current
        }
        lastConfigServerUrl = current
    }

    /// 输入完成即保存（回车或失焦）：与上次回填/提交的地址相同则不重复提交，空值视为放弃修改
    private func saveServerIfChanged() {
        let url = serverUrl.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else {
            // 空值不落库，回退到仍在生效的地址
            serverUrl = appState.config.serverUrl
            lastConfigServerUrl = serverUrl
            return
        }
        serverUrl = url
        guard url != lastConfigServerUrl else { return }
        lastConfigServerUrl = url
        appState.saveConfig(serverUrl: url, proxyUrl: nil)
    }

    private func testServer() {
        let url = serverUrl.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else {
            alert = .inputError("服务器地址不能为空")
            return
        }
        serverTesting = true
        Task {
            let message = await appState.testServer(url: url)
            serverTesting = false
            alert = .testResult(message: message)
        }
    }

    /// 步骤 5 问号弹窗文案：说明 Token 与服务器鉴权的关系
    private var tokenHelpText: String {
        "客户端连接服务器需要有效的 Token。点「申请 Token」直接向服务器提交申请，"
        + "等待审批通过后客户端会自动领取并保存；已提交或已通过后，点「Token 管理」查看申请记录。"
    }

    // MARK: - 步骤 6 品种入口胶囊与选择弹窗

    /// 步骤 6 入口胶囊：点文字打开品种选择弹窗，点右侧问号看说明。
    /// 默认未选中显示「选择交易品种」；选中后显示已选品种，避免必须打开弹窗才知道当前订阅。
    private var symbolEntryCapsule: some View {
        entryCapsule(
            symbolEntryLabel,
            helpText: symbolHelpText,
            isHelpPresented: $showSymbolHelp,
            isHelpHovering: $symbolHelpHover
        ) {
            showSymbolPicker = true
        }
    }

    /// 选中后与弹窗里的品种胶囊一致，显示「代码｜中文」（如「RB｜螺纹钢」）
    private var symbolEntryLabel: String {
        guard !selectedSymbol.isEmpty else { return "选择交易品种" }
        return "已选择交易品种：\(appState.displaySymbol(selectedSymbol))"
    }

    /// 品种选择弹层：选中即生效并关闭；点遮罩空白处也能关闭。
    /// 顶部一行左侧是品类过滤器（全部品种 / 国内商品 / 股指 / 国债，单选）、右侧是「关闭」。
    /// 顶边按品种最多的「全部品种」那一档固定，切换过滤器只让卡片底边上移
    private func symbolPickerDialog(maxListHeight: CGFloat) -> some View {
        let cardListHeight = min(max(symbolMaxListHeight, 31), maxListHeight)
        return ZStack(alignment: .top) {
            // 幽灵卡片：始终按全部品种排版，只用来量出最高一档的列表高度，不接收点击
            symbolPickerCard(
                symbols: simAllSymbols,
                listHeight: cardListHeight,
                onMeasure: { symbolMaxListHeight = $0 }
            )
            .opacity(0)
            .allowsHitTesting(false)

            // 真卡片按自己这一档的高度收，品种少的过滤器底边随之抬升，不留空行
            symbolPickerCard(
                symbols: filteredSymbols,
                listHeight: min(max(symbolListHeight, 31), maxListHeight),
                onMeasure: { symbolListHeight = $0 }
            )
        }
        .frame(width: 640)
    }

    /// 一张品种选择卡片；listHeight 是列表区高度，onMeasure 回传列表内容的真实高度。
    /// 卡片外观画在这里而不是外层容器上，否则会按幽灵卡片的高度铺满整块
    private func symbolPickerCard(
        symbols: [String],
        listHeight: CGFloat,
        onMeasure: @escaping (CGFloat) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                symbolFilterCapsules
                Spacer(minLength: 12)
                AppButton("关闭", variant: .secondary, size: .inline) {
                    showSymbolPicker = false
                }
            }

            // 顶栏与品种列表之间的分隔线
            HairlineDivider()

            ScrollView {
                symbolPicker(symbols)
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
        }
        .padding(20)
        .background(AppTheme.card(scheme))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(AppTheme.hairline(scheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 24, y: 10)
        // 卡片整块吃掉点击：否则点在标题、留白处会穿透到遮罩被当成「点空白」
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture {}
    }

    /// 品类过滤器胶囊：单选，点哪颗就只看哪一类，「全部品种」是不过滤
    private var symbolFilterCapsules: some View {
        ForEach(SymbolFilter.allCases) { filter in
            let isOn = symbolFilter == filter
            Button {
                symbolFilter = filter
            } label: {
                Text("\(filter.title) \(filter.count(in: simAllSymbols))")
                    .font(AppTheme.dimFont.weight(isOn ? .semibold : .regular))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 30)
                    // 选中态与 hover 同款：淡底 + 描边 + 常规字色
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
    }

    /// 步骤 6 的弹层遮罩：点卡片外的空白处关闭（macOS 的 sheet 不具备这个行为）
    private var symbolPickerOverlay: some View {
        GeometryReader { proxy in
            // 列表上限 = 窗口高度扣掉遮罩边距（48）与卡片固定部分（101）
            let maxListHeight = max(proxy.size.height - 149, 120)
            // 顶边按「全部品种」那张最高的卡片居中算，切换过滤器时卡片从同一条顶边往下收
            let tallest = min(max(symbolMaxListHeight, 31), maxListHeight)
            let topInset = max((proxy.size.height - (tallest + 101)) / 2, 24)

            ZStack(alignment: .top) {
                // 用 Button 而不是 onTapGesture：遮罩盖在 ScrollView 上，
                // 手势会被滚动视图吞掉，Button 的命中区域才稳定
                Button { showSymbolPicker = false } label: {
                    Color.black.opacity(scheme == .dark ? 0.45 : 0.2)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                symbolPickerDialog(maxListHeight: maxListHeight)
                    .padding(.top, topInset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 品种区（单选胶囊，对应 Qt SymbolPicker；刷新入口在顶部栏）

    /// 品种区（单选胶囊）：symbols 由调用方给，弹窗里按过滤器传筛选后的列表，
    /// 幽灵卡片传全部品种
    private func symbolPicker(_ symbols: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 10) {
                ForEach(symbols, id: \.self) { symbol in
                    SymbolCapsule(label: appState.displaySymbol(symbol), isOn: Binding(
                        get: { selectedSymbol == symbol },
                        set: { isOn in
                            selectedSymbol = isOn ? symbol : ""
                            saveSymbolSelection()
                            // 选中即生效：选完直接关掉弹窗（取消选中留给再次打开后取消）
                            if isOn { showSymbolPicker = false }
                        }
                    ))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // 数量提示已移入步骤 6 问号弹窗，行内只保留获取中 / 失败等瞬时状态
            if !pickerHint.isEmpty {
                Text(pickerHint)
                    .font(AppTheme.dimFont)
                    .foregroundColor(AppTheme.dim(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            } else if symbols.isEmpty {
                Text("该分类下暂无可选品种")
                    .font(AppTheme.dimFont)
                    .foregroundColor(AppTheme.dim(scheme))
            }
        }
    }

    /// 按品类过滤器筛出的品种（单选，默认「全部品种」不过滤）
    private var filteredSymbols: [String] {
        simAllSymbols.filter { symbolFilter.matches($0) }
    }

    /// 模拟页可选品种：服务器品种在前；已订阅但不在服务器列表的品种保留显示（merge 规则）
    private var simAllSymbols: [String] {
        var result = appState.serverSymbols
        for s in keptSymbols where !result.contains(s) {
            result.append(s)
        }
        return result
    }

    /// 品种区状态行：只保留获取中 / 失败 / 尚未获取等瞬时状态，数量提示在问号弹窗内
    private var pickerHint: String {
        if appState.symbolsFetching { return "正在获取品种..." }
        if appState.symbolsMessage.hasPrefix("获取失败") {
            return "获取品种失败: \(appState.symbolsMessage)"
        }
        if !appState.serverSymbols.isEmpty { return "" }
        return "尚未获取品种"
    }

    /// 步骤 6 问号弹窗文案：模拟账户范围说明 + 可选品种数量
    private var symbolHelpText: String {
        let note = "提示：模拟帐户不支持组合/套利和期权交易，仅国内商品和股指国债。"
        guard !appState.serverSymbols.isEmpty else { return note }
        return note + "\n共 \(appState.serverSymbols.count) 个品种，选择一个订阅，选中即生效"
    }

    /// 品种选中/取消选中即生效：只提交订阅品种（取消时提交空列表），其余字段沿用已有值；
    /// 账户尚未建立时仅本地选中，待「保存」随手机号/密码一并提交
    private func saveSymbolSelection() {
        guard let sim = appState.accounts.first(where: { $0.kind == "sim" }) else { return }
        let symbols: [String] = selectedSymbol.isEmpty ? [] : [selectedSymbol]
        Task {
            await appState.runAction(method: "accounts.save", params: [
                "kind": "sim",
                "account_id": sim.id,
                "symbols": symbols,
            ])
            if !appState.lastActionError.isEmpty {
                alert = .inputError(appState.lastActionError)
            }
        }
    }

    // MARK: - 策略区（单选胶囊，对应品种区的胶囊样式）

    private var strategyPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 10) {
                ForEach(appState.serverStrategies) { strategy in
                    SymbolCapsule(label: strategy.name, isOn: Binding(
                        get: { selectedStrategy == strategy.id },
                        set: { isOn in
                            selectedStrategy = isOn ? strategy.id : ""
                            saveStrategySelection()
                        }
                    ))
                }
            }
            // 数量与提示文案已移入步骤 7 问号弹窗，行内只保留获取中 / 失败等瞬时状态
            if !strategyHint.isEmpty {
                Text(strategyHint)
                    .font(AppTheme.dimFont)
                    .foregroundColor(AppTheme.dim(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 策略区状态行：只保留获取中 / 失败 / 尚未获取等瞬时状态，数量提示在问号弹窗内
    private var strategyHint: String {
        if appState.strategiesFetching { return "正在获取策略..." }
        if appState.strategiesMessage.hasPrefix("获取失败") {
            return "获取策略失败: \(appState.strategiesMessage)"
        }
        if !appState.serverStrategies.isEmpty { return "" }
        return "尚未获取策略"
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

    // MARK: - 步骤 8 仓位乘数（标题 + 加减步进框 + 问号同排；改值即保存）

    private var multiplierRow: some View {
        HStack(spacing: 8) {
            guideLabel("8，选择仓位乘数：")
                .layoutPriority(1)
            multiplierStepper
            helpButton(
                multiplierHelpText,
                isPresented: $showMultiplierHelp,
                isHovering: $multiplierHelpHover
            )
            if !multiplierHint.isEmpty {
                Text(multiplierHint)
                    .font(AppTheme.dimFont)
                    .foregroundColor(multiplierHintError ? AppTheme.danger(scheme) : AppTheme.success(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 左减号 / 右加号的步进框：中间仍可直接输入，回车或失焦同样保存
    private var multiplierStepper: some View {
        HStack(spacing: 0) {
            stepButton("−", hovered: $multiplierMinusHover) { stepMultiplier(by: -1) }
            TextField("", text: $lotMultiplier)
                .textFieldStyle(.plain)
                .font(AppTheme.bodyFont)
                .multilineTextAlignment(.center)
                .foregroundColor(AppTheme.ink(scheme))
                .frame(width: 44)
                .focused($multiplierFocused)
                .onSubmit { saveMultiplierIfChanged() }
            stepButton("+", hovered: $multiplierPlusHover) { stepMultiplier(by: 1) }
        }
        .frame(height: 36)
        .background(AppTheme.inputBg(scheme))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    multiplierFocused ? AppTheme.primary(scheme) : AppTheme.hairline(scheme),
                    lineWidth: 1
                )
        )
        .onChange(of: multiplierFocused) { _, isFocused in
            if !isFocused { saveMultiplierIfChanged() }
        }
    }

    private func stepButton(
        _ title: String,
        hovered: Binding<Bool>,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(AppTheme.ink(scheme))
                .frame(width: 32, height: 34)
                .background(hovered.wrappedValue ? AppTheme.sidebarHover(scheme) : Color.clear)
                .cornerRadius(7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { hovered.wrappedValue = $0 }
    }

    /// 步进一格：下限 1（仓位管理不可关闭），不设上限；改完立即保存
    private func stepMultiplier(by delta: Int) {
        let text = lotMultiplier.trimmingCharacters(in: .whitespaces)
        // 空框按默认值 1 起算，与失焦时的规范化保持一致
        let current = text.isEmpty ? 1 : max(1, Int(text) ?? 1)
        let next = max(1, current + delta)
        guard next != current || text != String(next) else { return }
        lotMultiplier = String(next)
        saveMultiplierIfChanged()
    }

    /// 步骤 8 问号弹窗文案：说明乘数怎么用、和单位数的关系
    private var multiplierHelpText: String {
        "仓位乘数决定实际下单手数：实际手数 = 单位数 × 乘数，单位数初始为 1，乘数最小为 1。\n\n"
        + "每平一单结算一次：单位数怎么变由服务器按所选交易策略绑定的仓位管理策略决定"
        + "（如「盈利加仓」累计盈利回到 1 个单位、累计亏损时本单赚加一个单位；「亏损加仓」反之），"
        + "客户端开仓前把自身情况传给服务器换回手数。\n\n"
        + "乘数在保存后对之后的新信号生效，不影响已持有的仓位。"
    }

    /// 乘数改值即保存（加减号、回车、失焦）：只提交 lot_multiplier，其余字段沿用已有值
    private func saveMultiplierIfChanged() {
        var text = lotMultiplier.trimmingCharacters(in: .whitespaces)
        // 清空输入框视作回到默认值 1；仓位管理不可关闭，最小为 1
        if text.isEmpty { text = "1" }
        if lotMultiplier != text { lotMultiplier = text }
        let mult = max(1, Int(text) ?? 1)
        if lotMultiplier != String(mult) { lotMultiplier = String(mult) }
        guard let sim = appState.accounts.first(where: { $0.kind == "sim" }) else {
            // 账户尚未建立：值留在输入框里，随第 3 步首次保存一并提交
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
        // 乘数跟随已存值：输入中或保存请求在途时都不回填，避免把刚点出来的值冲掉
        if !multiplierFocused && !multiplierSaving {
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
/// 模拟页两个品种弹层（快速开始第 6 步 / 行情品种）共用。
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

// MARK: - 常见问题弹窗（原展开卡片改为入口弹窗：只列问题，点问题弹答案）

/// 一条问答：列表里只显示问题，答案在弹窗里展开。
struct FaqItem: Identifiable {
    let question: String
    let answer: String
    var id: String { question }
}

/// 问题列表弹窗：每行只显示问题，点击弹出答案详情
struct FaqDialog: View {
    let items: [FaqItem]

    @Environment(\.colorScheme) private var scheme
    @State private var active: FaqItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    Button {
                        active = item
                    } label: {
                        HStack(spacing: 8) {
                            Text("\(index + 1). \(item.question)")
                                .font(AppTheme.bodyFont)
                                .foregroundColor(AppTheme.ink(scheme))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 12)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(AppTheme.dim(scheme))
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    if index < items.count - 1 {
                        HairlineDivider()
                    }
                }
            }
            .padding(20)
        }
        .frame(maxHeight: 420)
        .sheet(item: $active) { item in
            detail(item)
        }
    }

    /// 问答详情弹窗：问题作标题，答案按正文；「关闭」放标题行右侧
    private func detail(_ item: FaqItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(item.question)
                    .font(AppTheme.bodyFont.weight(.semibold))
                    .foregroundColor(AppTheme.ink(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                AppButton("关闭", variant: .secondary, size: .inline) {
                    active = nil
                }
            }

            HairlineDivider()

            Text(item.answer)
                .font(AppTheme.bodyFont)
                .foregroundColor(AppTheme.dim(scheme))
                .lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(20)
        .frame(width: 520)
    }
}
