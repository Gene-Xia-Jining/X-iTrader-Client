import SwiftUI
import iTraderCore
import AppKit

@main
struct iTraderApp: App {
    @StateObject private var appState = AppState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup("iTrader 智能交易系统") {
            RootView()
                .environmentObject(appState)
                .environment(\.dynamicTypeSize, .xLarge)
                .frame(minWidth: 980, minHeight: 640)
                .ignoresSafeArea(edges: .top)
                .windowChrome(.main)
                .onAppear {
                    appState.start()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1020, height: 760)
        .windowResizability(.contentMinSize)
        // 系统主菜单只留应用菜单（含「设置…」）：
        // 文件 / 显示两菜单里的分组全部清空后，SwiftUI 基本不再生成这两个顶层
        // 菜单（AppKit 层 removeItem 会被 SwiftUI 随后的菜单重装冲掉，所以清
        // 分组必须走声明式）；个别情况下仍会残留，由 AppDelegate 补一遍隐藏。
        // 编辑菜单同理隐藏：TextField 的 ⌘C/⌘V/⌘Z 依赖它的 keyEquivalent 派发，
        // 删掉输入框就失去文本编辑快捷键，而隐藏的菜单项仍响应快捷键。
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .saveItem) {}
            CommandGroup(replacing: .printItem) {}
            CommandGroup(replacing: .importExport) {}
            CommandGroup(replacing: .sidebar) {}
            CommandGroup(replacing: .toolbar) {}
            CommandGroup(replacing: .appSettings) {
                // 「设置…」只保留顶栏「⋯」菜单这一个可见入口。这里不再放菜单项，
                // ⌘, 由 AppDelegate 的本机按键监视器接管（见 setupPreferencesShortcut）。
            }
        }
    }
}

/// 「设置…」(⌘,)：菜单动作在视图树外，通过通知让 RootView 弹出面板。
/// 由 AppDelegate 的本机按键监视器触发（应用菜单里已无该条目）。
private func postOpenPreferences() {
    NotificationCenter.default.post(name: .openPreferences, object: nil)
}

// MARK: - App Delegate：菜单栏图标 + Dock 唤回 + 自绘标题行的窗口装扮
// 窗口装扮部分照搬 X-iTrader-Server 的 AppDelegate。

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {

    /// 自己留一份可达引用：@NSApplicationDelegateAdaptor 不保证
    /// NSApp.delegate 就是这个实例，标题行跨层调用一律走这里。
    static weak var current: AppDelegate?

    /// 主窗口引用，由 WindowChromeAccessor 装配时登记。
    weak var mainWindow: NSWindow?

    private var statusItem: NSStatusItem?

    override init() {
        super.init()
        Self.current = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        // 启动恢复应用图标偏好：Dock 大图标 + 菜单栏小图标一起应用。
        // 必须在 setupStatusItem 之后——菜单栏图标要写到已创建的 statusItem 上。
        applyAppIcon(AppIconStore.shared.current)
        scheduleMainMenuCustomization()
        setupPreferencesShortcut()
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        // 窗口露出/激活时 AppKit 会重排标题栏，单次隐藏红绿灯可能被冲掉，
        // 每次露出补一遍才稳（幂等）。
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowChromeChanged(_:)),
            name: NSWindow.didChangeOcclusionStateNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowChromeChanged(_:)),
            name: NSWindow.didBecomeKeyNotification, object: nil
        )
        // 换屏 / 退出全屏后窗口需重新铺满当前屏可视区：插拔外接屏、调整
        // 屏幕排列、从全屏退出都会触发，统一回到 fitWindowToScreen。
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        // 进入全屏时放开尺寸锁（系统的全屏会改窗口尺寸，锁死会阻止），
        // 退出全屏时 fitWindowToScreen 重新铺满并锁死。
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowWillEnterFullScreen(_:)),
            name: NSWindow.willEnterFullScreenNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidExitFullScreen(_:)),
            name: NSWindow.didExitFullScreenNotification, object: nil
        )
    }

    // ---- 系统主菜单：只留应用菜单 ----
    // 文件、显示两个顶层菜单在 SwiftUI 声明式层清空分组（见 iTraderApp.body 的
    // .commands），这里再用 AppKit 兜底整菜单隐藏：应用自己带的自定义命令
    // （窗口装扮、全屏相关）会让「显示」偶尔仍被生成，单靠替换分组不保险。
    // 「窗口」「帮助」没有任何本项目功能（最小化 / 全屏走顶栏药丸），一并隐藏，
    // 菜单栏只剩应用菜单。
    //
    // 「编辑」不能删：TextField 的 ⌘C/⌘V/⌘Z/⌘A 依赖该菜单项的 keyEquivalent
    // 派发，删掉后输入框就失去文本编辑快捷键。实测（performKeyEquivalent）
    // 隐藏的菜单项仍然响应快捷键，所以 isHidden 既不显示也不影响编辑。
    // 菜单在窗口装配后可能被重装，每次激活与菜单开始跟踪前补一遍（幂等）。

    private static let hiddenMenuTitles = [
        "File", "View", "Edit", "Window", "Help",
        "文件", "显示", "编辑", "窗口", "帮助",
    ]

    private func scheduleMainMenuCustomization() {
        DispatchQueue.main.async { [weak self] in
            self?.hideUnusedMenus()
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(reapplyMainMenu),
            name: NSApplication.didBecomeActiveNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(reapplyMainMenu),
            name: NSMenu.didBeginTrackingNotification, object: nil
        )
    }

    @objc private func reapplyMainMenu() {
        hideUnusedMenus()
    }

    private func hideUnusedMenus() {
        guard let mainMenu = NSApp.mainMenu else { return }
        // 菜单标题随系统语言本地化，中英文两种都匹配
        for item in mainMenu.items where Self.hiddenMenuTitles.contains(item.title) {
            item.isHidden = true
        }
    }

    // ---- ⌘, 设置快捷键 ----

    /// 应用菜单里的「设置…」条目已删（可见入口只在顶栏「⋯」），⌘, 改由本机
    /// 按键监视器接管。用监视器而不是再加一条隐藏菜单项：SwiftUI 的
    /// appSettings 分组即使放了空内容，系统仍会补一条默认「设置…」。
    private func setupPreferencesShortcut() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, event.charactersIgnoringModifiers == "," else {
                return event
            }
            postOpenPreferences()
            return nil   // 吞掉事件，避免系统再派发一次
        }
    }

    // ---- 自绘标题行的窗口装扮（照搬 server applyWindowChrome）----

    /// 隐藏系统标题栏与红绿灯，内容铺到窗口顶端。
    func applyWindowChrome(_ window: NSWindow) {
        let required: NSWindow.StyleMask = [.fullSizeContentView, .resizable]
        if !window.styleMask.isSuperset(of: required) {
            window.styleMask.insert(required)
        }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // fullSizeContentView 下 AppKit 仍保留顶部约 28pt 的系统拖动语义，
        // 必须关掉，否则拖自绘标题行时窗口会被两套拖动语义同时带走。
        window.isMovable = false
        window.isMovableByWindowBackground = false
        // 窗口自身透明：整窗 behindWindow 毛玻璃要直接合成桌面壁纸，
        // 窗口背景色必须先让位（否则实色盖住壁纸，玻璃效果看不见）。
        window.isOpaque = false
        window.backgroundColor = .clear
        hideStandardButtons(window)
    }

    /// 露出/激活时补一遍红绿灯隐藏。这里不能碰 styleMask：这些通知在
    /// AppKit 的视觉原子变更事务里发出，同步改 styleMask 会重入崩溃。
    @objc private func windowChromeChanged(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === mainWindow else { return }
        hideStandardButtons(window)
        window.isMovable = false
        window.isMovableByWindowBackground = false
        window.isOpaque = false
        window.backgroundColor = .clear
    }

    private func hideStandardButtons(_ window: NSWindow) {
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
    }

    // ---- 窗口铺满当前屏并锁死尺寸 ----

    /// 窗口铺满当前屏可视区并锁死尺寸：打开即最大化，拖边/双击缩放均无效，
    /// 换屏或退出全屏后重新适配。保留 .resizable 位（全屏能力依赖它），
    /// 靠 minSize == maxSize == 可视区尺寸把可调整范围收敛成一个点，
    /// 用户无法通过拖边或双击改变窗口大小。
    func fitWindowToScreen(_ window: NSWindow) {
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        window.minSize = visible.size
        window.maxSize = visible.size
        window.setFrame(visible, display: true, animate: false)
    }

    /// 屏幕配置变化（插拔外接屏 / 调整排列）：窗口重新铺满当前所在屏的可视区。
    /// 窗口若落在被拔掉的屏上，screen 会回落到主屏，fitWindowToScreen 兜底。
    /// 全屏中跳过：全屏窗口由系统按整屏管理，此时锁可视区会干扰全屏。
    @objc private func screenParametersChanged(_ note: Notification) {
        guard let window = mainWindow, !window.styleMask.contains(.fullScreen) else { return }
        fitWindowToScreen(window)
    }

    /// 进入全屏：放开尺寸锁，让系统按整屏设置窗口尺寸。
    @objc private func windowWillEnterFullScreen(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === mainWindow else { return }
        window.minSize = NSSize(width: 0, height: 0)
        window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }

    /// 退出全屏：回到铺满可视区（缩放已禁用，不回到旧还原框）。
    @objc private func windowDidExitFullScreen(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === mainWindow else { return }
        fitWindowToScreen(window)
    }

    // ---- 菜单栏图标 ----
    // SwiftUI MenuBarExtra 点击图标只能 toggle 弹出内容、无法区分左右键，
    // 故改用 NSStatusItem 自行分发：左键直接显示主窗口，右键弹出原生菜单。

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "gauge.with.dots.needle.bottom.50percent",
                                     accessibilityDescription: "iTrader")
        // 左右键都触发同一 action，在 action 里按事件类型分发
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        statusItem = item
    }

    /// 应用图标切换：Dock 图标 + 菜单栏图标 + Finder 的 .app 图标一起换。
    /// 由启动恢复与设置页选中时调用；`@MainActor` 保证 AppKit 调用在 UI 线程。
    func applyAppIcon(_ candidate: AppIconCandidate) {
        // catalog 缓存的是原始实例，这里 copy 一份再改尺寸/模板标记，避免污染缓存
        let dock = candidate.dockImage.copy() as! NSImage
        // Dock 图标尺寸固定 512（系统自行缩放），避免 1024 原图在大尺寸下被二次采样
        dock.size = NSSize(width: 512, height: 512)
        NSApp.applicationIconImage = dock
        candidate.applyFinderIcon()
        let glyph = candidate.menuBarImage.copy() as! NSImage
        glyph.size = NSSize(width: 18, height: 18)
        glyph.isTemplate = true
        statusItem?.button?.image = glyph
    }

    @objc private func statusItemClicked() {
        let isRightClick = NSApp.currentEvent.map {
            $0.type == .rightMouseUp || $0.type == .otherMouseUp
        } ?? false
        if isRightClick {
            // 右键：临时挂上菜单再触发一次点击使其弹出，弹完立即清掉，
            // 保证左键仍走 action 而非 menu
            statusItem?.menu = buildMenu()
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            showMainWindow()
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let quit = NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.keyEquivalentModifierMask = [.command]
        menu.addItem(quit)
        return menu
    }

    /// 唤回主窗口：最小化则还原，并置前激活。
    /// macOS 14+ 收紧后台激活：activate 只有在真实用户点击的调用栈内才生效；
    /// orderFrontRegardless 兜底保证即使激活被系统拒绝，窗口也强制排到最前可见。
    func showMainWindow() {
        // 排除 NSPanel 等辅助窗口，只找真正的业务主窗口
        let window = mainWindow ?? NSApp.windows.first { !($0 is NSPanel) && $0.canBecomeKey }
        window?.deminiaturize(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    // ---- Dock 图标点击（已在运行时再次点击 Dock / 通过 URL 唤起）----

    @objc func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        showMainWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }
}

// MARK: - 路由（侧栏顺序以此声明顺序为准）

/// AppDelegate 菜单项通知 SwiftUI 层弹出设置（菜单回调不在视图树里）。
/// 通知名沿用 openPreferences：它只是进程内标识，改名没有收益。
extension Notification.Name {
    static let openPreferences = Notification.Name("iTrader.openPreferences")
}

/// 顶栏弹窗类型：系统日志不再切页，改为 sheet 承载原页面；
/// 用户手册 / 系统设计两份应用内文档也走同一套 sheet 通道（由「⋯」菜单触发）。
enum TopBarSheet: Identifiable {
    case log
    case manual
    case design

    var id: String {
        switch self {
        case .log: return "log"
        case .manual: return "manual"
        case .design: return "design"
        }
    }
}

enum AppRoute: String, CaseIterable, Identifiable {
    // 声明顺序即侧栏顺序
    // 服务器地址已并入顶栏服务器弹窗，代理配置与运行环境改由「设置」弹窗承载（应用菜单 ⌘,）；
    // 交易记录已分别并入模拟 / 实盘交易页的「账户信息」tab，不再单列页面；
    // 仪表盘已移除（账户汇总并入模拟 / 实盘页的「账户信息」），case 保留仅为兼容旧存档。
    case dashboard, token, sim, live, log

    var id: String { rawValue }

    /// 侧边栏实际展示的路由。Token 管理暂时隐藏（Token 已在模拟页就地申请、查看），
    /// 仪表盘已移除；页面与路由分发保留，后续需要时可加回。
    static var visibleCases: [AppRoute] { allCases.filter { $0 != .token && $0 != .dashboard } }

    var title: String {
        switch self {
        case .dashboard: return "仪表盘"
        case .token: return "Token 管理"
        case .log: return "系统日志"
        case .sim: return "模拟交易"
        case .live: return "实盘交易"
        }
    }

    /// 状态栏中当前页面的标识图标
    var systemImage: String {
        switch self {
        case .dashboard: return "square.grid.2x2"
        case .token: return "key"
        case .log: return "doc.text"
        case .sim: return "bolt.fill"
        case .live: return "chart.line.uptrend.xyaxis"
        }
    }

    /// 顶栏导航药丸的彩色图标色（与状态栏图标同一枚 SF Symbol，只换配色）。
    /// 配色分深浅两档：浅色顶栏是暖米色，原高亮色在上面会被洗淡，需按主题取色
    func pillTint(_ s: ColorScheme) -> Color {
        switch self {
        case .dashboard: return AppTheme.iconDashboard(s)
        case .token: return AppTheme.iconLog(s)
        case .log: return AppTheme.iconLog(s)
        case .sim: return AppTheme.iconSim(s)
        case .live: return AppTheme.iconLive(s)
        }
    }
}

// MARK: - 根布局：自绘标题行（药丸顶栏含页面导航）+ 页面（HUD 毛玻璃外观）
// 原侧栏已并入顶栏中区：导航三枚药丸居中，页面占满标题行以下全部宽度。

struct RootView: View {
    @EnvironmentObject var appState: AppState
    /// 主页面只在模拟 / 实盘之间切换；系统日志改为顶栏弹窗
    @State private var selection: AppRoute = .sim
    /// 顶栏弹窗：系统日志
    @State private var topBarSheet: TopBarSheet?
    private static let themePrefKey = "theme_is_dark"
    /// 上次打开的页面：重启后恢复，不再每次都落回模拟页
    private static let lastRouteKey = "ui_last_route"

    init() {
        // 只恢复仍是主页面的路由；存档缺失或已移除/改为弹窗的 dashboard/log 一律回退模拟页
        if let saved = UserDefaults.standard.string(forKey: Self.lastRouteKey),
           let route = AppRoute(rawValue: saved),
           route == .sim || route == .live {
            _selection = State(initialValue: route)
        }
    }

    // 默认深色：仅在 UserDefaults 无 theme_is_dark 存档（首次启动/偏好丢失）时生效；
    // 用户手动切换后按存档走，不再跟随系统外观。
    @AppStorage(Self.themePrefKey) private var dark: Bool = true
    /// 「毛玻璃效果」偏好：整窗底与骨架层随它切换（设置 → 外观）
    @ObservedObject private var preferences = Preferences.shared
    /// 服务器信息弹窗（点击顶栏服务器状态胶囊）
    @State private var showServerInfo = false
    /// 常见问题浮层（点击顶栏「常见问题」胶囊；锚定到按钮下方，无标题栏/关闭按钮）
    @State private var faqAnchor: CGRect = .zero
    @State private var showFaq = false
    /// 「⋯」浮层（点击顶栏「⋯」胶囊；锚定到按钮下方，收纳已收起的顶栏药丸）
    @State private var moreAnchor: CGRect = .zero
    @State private var showMore = false
    /// 顶栏药丸的屏幕坐标快照：「⋯」浮层把已收纳项拖回顶栏时按它算落区与落位
    private let topBarFrames = TopBarFrameSnapshot()
    /// 「⋯」浮层拖回顶栏时的实时预览位：顶栏据此插入占位、其余药丸让开
    @StateObject private var topBarDropPreview = TopBarDropPreview()
    /// 「⋯」浮层要随已收纳列表变化刷新（拖回 / 再收纳都改它）
    @ObservedObject private var topBarOrder = TopBarOrderStore.shared
    /// 设置弹窗（顶栏「⋯」菜单「设置…」/ ⌘,）
    @State private var showPreferences = false
    /// 更新相关弹窗（发现新版本 / GitHub 限流）；非空即弹出。
    /// 合并成一个：同一视图挂多个 alert(item:) 时 SwiftUI 只响应最后一个。
    @State private var updateDialog: UpdateDialog?
    /// 本次点击触发的检查是否还在等结果：只有用户主动点出来的新版本才弹确认框，
    /// 启动时的静默检查只亮红点
    @State private var awaitingUpdatePrompt = false
    /// 版本胶囊的瞬时提示（已是最新 / 更新失败），几秒后回到版本号
    @State private var versionHint: String?
    /// 瞬时提示的序号：定时清除时用它判定期间是否已有新提示
    @State private var versionHintToken = 0

    var body: some View {
        Group {
            if appState.environment.phase == .ready {
                mainView
            } else {
                StartupView(appState: appState)
            }
        }
        .hudWindowBase()
        .background(HUDTheme.hudBackground(scheme == .dark, glass: preferences.isGlassEnabled))
        .preferredColorScheme(dark ? .dark : .light)
        .environmentObject(TopBarOrderStore.shared)
        .sheet(isPresented: startBlockedBinding) {
            StartBlockedSheet(issues: appState.startBlockedIssues) {
                appState.startBlockedIssues = []
            }
        }
        .sheet(isPresented: $showServerInfo) {
            ServerInfoSheet(appState: appState) {
                showServerInfo = false
            }
        }
        .sheet(isPresented: $showPreferences) {
            SettingsSheet(appState: appState) { showPreferences = false }
        }
        .sheet(item: $topBarSheet) { sheet in
            TopBarSheetView(sheet: sheet, onClose: { topBarSheet = nil })
                .environmentObject(appState)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openPreferences)) { _ in
            showPreferences = true
        }
        .alert(item: $updateDialog) { dialog in
            switch dialog {
            case .available(let version):
                Alert(
                    title: Text("发现新版本 \(version)"),
                    message: Text(
                        "完整更新包。"
                        + "确认后自动下载并安装，完成后客户端会自动重启。"
                    ),
                    primaryButton: .default(Text("更新")) { appState.confirmUpdate() },
                    secondaryButton: .cancel(Text("取消"))
                )
            case .rateLimited(let message, let url):
                Alert(
                    title: Text("更新受限"),
                    message: Text(message),
                    primaryButton: .default(Text("打开下载页")) {
                        if let url = URL(string: url) {
                            NSWorkspace.shared.open(url)
                        }
                    },
                    secondaryButton: .cancel(Text("稍后重试"))
                )
            }
        }
        .onChange(of: appState.updatePhase) { _, phase in
            switch phase {
            case .available(let version, _):
                guard awaitingUpdatePrompt else { break }
                awaitingUpdatePrompt = false
                updateDialog = .available(version: version)
            case .rateLimited(let message, let url):
                awaitingUpdatePrompt = false
                updateDialog = .rateLimited(message: message, downloadURL: url)
            case .latest:
                awaitingUpdatePrompt = false
                showVersionHint("已是最新")
            case .failed:
                awaitingUpdatePrompt = false
                showVersionHint("更新失败")
            default:
                break
            }
        }
    }

    private var mainView: some View {
        VStack(spacing: 0) {
            TitleBarRow {
                TopBar(
                    appState: appState,
                    selection: $selection,
                    dark: $dark,
                    showServerInfo: $showServerInfo,
                    faqAnchor: $faqAnchor,
                    showFaq: $showFaq,
                    moreAnchor: $moreAnchor,
                    showMore: $showMore,
                    topBarFrames: topBarFrames,
                    topBarDropPreview: topBarDropPreview,
                    versionHint: $versionHint,
                    awaitingUpdatePrompt: $awaitingUpdatePrompt,
                    updateDialog: $updateDialog,
                    onNavigate: switchRoute,
                    onOpenDoc: { topBarSheet = $0 },
                    onOpenSettings: { showPreferences = true },
                    onQuit: confirmQuit
                )
            }
            page
            StatusBar(appState: appState)
        }
        // 常见问题浮层：锚定顶栏「常见问题」胶囊下方弹出，点浮层外空白收起
        .overlay {
            if showFaq {
                FaqPopupOverlay(anchor: faqAnchor) { showFaq = false }
            }
        }
        // 「⋯」浮层：锚定「⋯」胶囊下方；已收纳的顶栏药丸在这里可直接拖回顶栏
        .overlay {
            if showMore {
                MoreMenuOverlay(
                    anchor: moreAnchor,
                    collapsed: topBarOrder.collapsed,
                    frameSnapshot: topBarFrames,
                    dropPreview: topBarDropPreview,
                    onRestore: { topBarOrder.restore($0) },
                    onDrop: { item, zone, index in
                        topBarOrder.move(item, to: zone, visibleIndex: index,
                                         visibleZone: topBarOrder.zoneItems(zone))
                    },
                    onLog: { topBarSheet = .log },
                    onManual: { topBarSheet = .manual },
                    onDesign: { topBarSheet = .design },
                    onSettings: { showPreferences = true },
                    onClose: { showMore = false }
                )
            }
        }
    }

    @Environment(\.colorScheme) private var scheme

    /// 启动被拦截时自动弹出问题清单；用户关闭后清空，下次点击重新判定
    private var startBlockedBinding: Binding<Bool> {
        Binding(
            get: { !appState.startBlockedIssues.isEmpty },
            set: { if !$0 { appState.startBlockedIssues = [] } }
        )
    }

    /// Qt 版退出前确认：自动交易运行中需二次确认（顶栏「退出」药丸与菜单共用）
    private func confirmQuit() {
        if appState.engineStatus.tradingActive {
            let alert = NSAlert()
            alert.messageText = "确认退出"
            alert.informativeText = "自动交易正在运行，确定要退出吗？"
            alert.addButton(withTitle: "确定")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        NSApp.terminate(nil)
    }

    /// 模拟 / 实盘是主页面，切换时同步拉取品种；日志改为弹窗，不改主页面
    private func switchRoute(_ route: AppRoute) {
        switch route {
        case .dashboard:
            // 仪表盘已移除，点击不到；保留分支仅为 switch 全覆盖
            return
        case .log:
            topBarSheet = .log
            return
        case .token, .sim, .live:
            break
        }
        selection = route
        UserDefaults.standard.set(route.rawValue, forKey: Self.lastRouteKey)
        if route == .sim || route == .live {
            appState.fetchSymbols()
            appState.fetchStrategies()
        }
    }

    @ViewBuilder
    private var page: some View {
        switch selection {
        case .sim: SimulationView()
        case .live: AccountView()
        case .dashboard, .token, .log:
            // 这些路由不再作为主页面；switchRoute 已改为弹窗或不可达
            SimulationView()
        }
    }

    // ---- 版本胶囊的瞬时提示（由 TopBar 点击触发，RootView 统一定时清除）----

    /// 终态提示（已是最新 / 更新失败）显示几秒后回到版本号
    private func showVersionHint(_ text: String) {
        versionHint = text
        versionHintToken += 1
        let token = versionHintToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard token == versionHintToken else { return }
            versionHint = nil
        }
    }
}

// MARK: - 顶栏：三区可排序药丸（窗控 / 服务器状态 / 自动交易·刷新·版本·主题）
// 照搬 server TopBar：PillStrip 承载，区之间空白拖窗（缩放已禁用）。

struct TopBar: View {
    @ObservedObject var appState: AppState
    /// 当前页面路由：导航药丸互斥选中，由 RootView 持有
    @Binding var selection: AppRoute
    @Binding var dark: Bool
    @Binding var showServerInfo: Bool
    @Binding var faqAnchor: CGRect
    @Binding var showFaq: Bool
    @Binding var moreAnchor: CGRect
    @Binding var showMore: Bool
    /// 顶栏药丸的屏幕坐标快照：「⋯」浮层拖回已收纳项时按它算落区与落位
    let topBarFrames: TopBarFrameSnapshot
    /// 「⋯」浮层拖回顶栏时的实时预览位：顶栏据此插入占位、其余药丸让开
    @ObservedObject var topBarDropPreview: TopBarDropPreview
    @Binding var versionHint: String?
    @Binding var awaitingUpdatePrompt: Bool
    @Binding var updateDialog: UpdateDialog?
    /// 导航药丸点击回调：RootView 的 switchRoute（含切页拉取品种的副作用）
    let onNavigate: (AppRoute) -> Void
    /// 「⋯」菜单打开应用内文档：RootView 据此设置 topBarSheet
    let onOpenDoc: (TopBarSheet) -> Void
    /// 「⋯」菜单里的「设置…」：RootView 据此弹设置面板
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    @EnvironmentObject private var order: TopBarOrderStore
    @Environment(\.colorScheme) private var scheme
    /// 窗口动作（拖窗/缩放/全屏/最小化），由本视图持有供 PillStrip 回调。
    @State private var actions = TitleBarActions(kind: .main)
    /// 自动交易使用说明：右键胶囊弹出
    @State private var showAutoTradeHelp = false

    /// 本视图直接作为标题行的药丸内容：三区药丸可拖动排序并持久化，
    /// 区之间空白拖动窗口（缩放已禁用）。
    var body: some View {
        PillStrip(
            lead: order.leadZone,
            center: order.centerZone,
            trailing: order.trailingZone,
            content: { pillView(for: $0) },
            onMove: { item, zone, index in
                order.move(item, to: zone, visibleIndex: index,
                           visibleZone: order.zoneItems(zone))
            },
            // 除窗控与导航外都能拖进「⋯」收起来；取回见「⋯」浮层
            collapseTarget: .more,
            onCollapse: { order.collapse($0) },
            frameSnapshot: topBarFrames,
            dropPreview: topBarDropPreview,
            onBlankDragBegin: { actions.beginDrag() },
            onBlankDragMove: { _ in actions.moveDrag() },
            onBlankDragEnd: { actions.endDrag() }
        )
        .frame(maxWidth: .infinity)
        // 「常见问题」胶囊坐标上报给 RootView，供锚定浮层定位到按钮下方
        .onPreferenceChange(FaqAnchorKey.self) { faqAnchor = $0 }
        // 「⋯」胶囊坐标：浮层锚定到它下方（浮层高度随已收纳项变化，不预设尺寸）
        .onPreferenceChange(MoreMenuAnchorKey.self) { moreAnchor = $0 }
    }

    /// 更新流程的目标进度（0…100）。后端只在 downloading 推真实 pct（0…85），
    /// 这里把各阶段映射到整条流程的份额，让填充从点击那一刻就起步：
    /// 检查 5% → 下载 8%~80% → 安装完成 100%。nil 表示当前没有进行中的更新。
    /// 宽度变化交给 SwiftUI 的 .animation 平滑插值；不用逐帧定时器空转，
    /// 避免无更新时也高频重建整条顶栏。
    private var updateTarget: Double? {
        switch appState.updatePhase {
        case .checking:
            return 5
        case .downloading:
            let pct = appState.updateProgress >= 0 ? Double(appState.updateProgress) : 0
            return 8 + pct / 85 * 72
        case .ready:
            // 进入安装即视为即将完成：安装动作本身很快且随后立刻重启新壳，
            // 直接推到 100 让进度条走满，避免停在 96% 就被新壳替换。
            return 100
        default:
            return nil
        }
    }

    /// 药丸项 → 视图。每个 case 对应一个药丸。
    @ViewBuilder
    private func pillView(for item: TopBarPill) -> some View {
        switch item {
        case .minimize:
            BarPill(title: "最小化", systemImage: "circle.fill",
                    tint: HUDTheme.trafficYellow) { actions.minimize() }
        case .zoom:
            BarPill(title: "全屏", systemImage: "circle.fill",
                    tint: HUDTheme.trafficGreen) { actions.toggleFullScreen() }
        case .quit:
            BarPill(title: "退出", systemImage: "circle.fill",
                    tint: HUDTheme.trafficRed) { onQuit() }
        case .navDashboard:
            // 历史存档项：仪表盘已移除，不再显示药丸（case 保留只为兼容旧存档解码）
            EmptyView()
        case .navSim, .navLive:
            if let route = item.route {
                NavPill(title: route.title,
                        systemImage: route.systemImage,
                        tint: route.pillTint(scheme),
                        isSelected: selection == route) {
                    onNavigate(route)
                }
                // 上报导航胶囊的窗口矩形：点它不算「窗外」，切页后浮层状态保留
                .background(
                    WindowRectReporter { rect in
                        TopBarNavRectStore.shared.rects[route.rawValue] = rect
                    }
                    .allowsHitTesting(false)
                )
            }
        case .navLog:
            // 系统日志已收进「⋯」菜单，不再显示药丸（case 保留只为兼容旧存档解码）
            EmptyView()
        case .server:
            serverPill
        case .faq:
            // 常见问题：放在服务器胶囊之前（默认序 autoTrade → faq → server → theme）。
            // 点击切换锚定浮层；按钮屏幕坐标上报给 RootView 用于定位浮层
            BarPill(title: "常见问题", systemImage: "questionmark.circle",
                    tint: AppTheme.iconTheme(scheme)) { showFaq.toggle() }
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: FaqAnchorKey.self,
                            value: geo.frame(in: .global)
                        )
                    }
                )
        case .autoTrade:
            autoTradePill
        case .refresh:
            // 历史存档项：刷新已移除（冷启动强制拉品种），不再显示药丸（case 保留只为兼容旧存档解码）
            EmptyView()
        case .version:
            versionPill
        case .more:
            // 「⋯」：窗口级低频入口 + 已收纳的顶栏药丸（可拖回顶栏）。
            // 点它弹出锚定浮层，按钮坐标上报给 RootView 用于定位
            MoreMenuPill(
                onLog: { onOpenDoc(.log) },
                onManual: { onOpenDoc(.manual) },
                onDesign: { onOpenDoc(.design) },
                onSettings: onOpenSettings,
                isPresented: $showMore
            )
        case .theme:
            BarPill(title: dark ? "深色" : "浅色",
                    systemImage: dark ? "moon.fill" : "sun.max",
                    tint: AppTheme.iconTheme(scheme)) { dark.toggle() }
        }
    }

    // ---- 服务器状态胶囊 ----

    private var serverConnected: Bool { appState.engineStatus.serverOnline }

    /// 整颗胶囊即入口，点击弹出服务器信息（地址、连通性、探测方式）。
    private var serverPill: some View {
        BarPill(
            title: "服务器：\(serverConnected ? "已连接" : "未连接")",
            systemImage: "cellularbars",
            tint: AppTheme.statusRed
        ) {
            showServerInfo = true
        }
    }

    // ---- 自动交易胶囊 ----

    /// 启动检查期间按钮显示当前阶段文案（如「自动交易：天勤握手 1/2…」），
    /// 让用户知道预检里的天勤握手在跑，而不是以为按钮没反应
    private var startButtonTitle: String {
        if appState.startChecking {
            let text = appState.startProgressText
            return text.isEmpty ? "自动交易：检查中…" : "自动交易：\(text)"
        }
        return appState.engineStatus.tradingActive ? "自动交易：开" : "自动交易：关"
    }

    private var autoTradePill: some View {
        let active = appState.engineStatus.tradingActive
        let checking = appState.startChecking
        let disabled = appState.connState != .connected || checking

        // 不用选中态底色：开/关只靠图标与文字颜色区分——开=绿、关=红，
        // 胶囊本体与其它顶栏药丸一致，仅悬停时出现浅底。
        // 检查中是过渡态：图标黄、文字保持默认可读色（黄字压在绿色进度填充上看不清）
        return BarPill(
            title: startButtonTitle,
            systemImage: active ? "bolt.fill" : "bolt",
            tint: active ? AppTheme.success(scheme)
                : (checking ? AppTheme.warning(scheme) : AppTheme.danger(scheme)),
            textTint: active ? AppTheme.success(scheme) : (checking ? nil : AppTheme.danger(scheme))
        ) {
            guard !disabled else { return }
            appState.toggleTrading(!active)
        }
        .disabled(disabled)
        // 未连接时降透明度提示不可用：BarPill 用 .plain 按钮样式，没有系统禁用灰化。
        // 检查中虽然也不可点，但进度正在跑，保持正常亮度（否则进度条会被一起压暗）
        .opacity(appState.connState == .connected ? 1 : 0.5)
        // 启动进度：整颗胶囊从左向右被绿色填满，走满即衔接开启态（同 server 版本药丸的填充做法）
        .overlay(alignment: .leading) {
            startProgressFill
                .clipShape(Capsule())
                .allowsHitTesting(false)
        }
        // 使用说明改为右键弹出：菜单项触发 popover，左键点击语义不变
        .contextMenu {
            Button("使用说明") { showAutoTradeHelp = true }
        }
        .popover(isPresented: $showAutoTradeHelp, arrowEdge: .bottom) {
            Text(autoTradeHelpText)
                .font(AppTheme.dimFont)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 340, alignment: .leading)
                .padding(12)
        }
    }

    /// 启动进度填充：pct=-1（如停止操作）不填充，只显示文字。
    /// 走满后转实色，与开启态无缝衔接。
    @ViewBuilder
    private var startProgressFill: some View {
        if appState.startChecking, appState.startProgressPct >= 0 {
            let done = appState.startProgressPct >= 100
            GeometryReader { geo in
                Rectangle()
                    // 未走满时压低不透明度，让覆盖其上的文字保持可读；
                    // 走满后转实色，与开启态无缝衔接
                    .fill(AppTheme.success(scheme).opacity(done ? 1 : 0.55))
                    .frame(width: geo.size.width * CGFloat(appState.startProgressPct) / 100)
            }
        }
    }

    // ---- 版本胶囊 ----

    /// 版本药丸：平时显示当前版本；点击即检查更新，发现新版本弹确认框。
    /// 下载中胶囊本身随进度从左向右填充，此时点击即取消下载。
    /// 不用选中态底色：发现新版本靠彩色图标 + 红点 + tooltip 提示，
    /// 胶囊本体与其它顶栏药丸一致，仅悬停时出现浅底。
    private var versionPill: some View {
        BarPill(
            title: versionPillText,
            systemImage: versionPillIcon,
            tint: versionPillColor
        ) {
            handleVersionPillClick()
        }
        // 下载进度填充：裁成胶囊形状，盖在药丸底上
        .overlay(alignment: .leading) {
            downloadProgressFill
                .clipShape(Capsule())
                .allowsHitTesting(false)
        }
        // 有新版本未安装时亮红点（启动静默检查只亮红点，不打断用户）
        .overlay(alignment: .topTrailing) {
            if appState.updateBadgeVisible {
                Circle()
                    .fill(AppTheme.danger(scheme))
                    .frame(width: 7, height: 7)
                    .offset(x: -8, y: 6)
            }
        }
    }

    private var versionPillIcon: String {
        switch appState.updatePhase {
        case .available: return "arrow.up.circle.badge"
        case .downloading, .ready: return "arrow.down.circle"
        default: return "info.circle"
        }
    }

    /// 胶囊文案：更新流程各阶段优先，其次是几秒内的终态提示，最后是版本号
    private var versionPillText: String {
        switch appState.updatePhase {
        case .checking: return "检查中…"
        case .downloading:
            return appState.updateProgress >= 0 ? "取消 \(appState.updateProgress)%" : "取消下载"
        case .ready: return appState.updateInstalling ? "安装中…" : "待安装…"
        case .available: break  // 只发现未更新：保留版本号，靠红点与 tooltip 提示
        default: break
        }
        if let versionHint { return versionHint }
        return appState.backendVersion.isEmpty ? "-" : appState.backendVersion
    }

    private var versionPillColor: Color {
        switch appState.updatePhase {
        case .downloading, .ready, .rateLimited:
            return AppTheme.warning(scheme)
        case .failed:
            return versionHint == nil ? AppTheme.iconDashboard(scheme) : AppTheme.danger(scheme)
        case .latest:
            return versionHint == nil ? AppTheme.iconDashboard(scheme) : AppTheme.success(scheme)
        case .available:
            return AppTheme.iconDashboard(scheme)
        default:
            return AppTheme.iconDashboard(scheme)
        }
    }

    /// 更新进度：整颗胶囊从左向右被平滑填充，宽度即 updateTarget。
    /// 从点击检查起、经下载与安装直到完成全程显示；宽度变化交给 .animation
    /// 插值，视觉上连续移动。填充用蓝色并压低不透明度，让覆盖其上的文案保持可读。
    @ViewBuilder
    private var downloadProgressFill: some View {
        if let target = updateTarget, target > 0 {
            GeometryReader { geo in
                Rectangle()
                    .fill(AppTheme.progressBlue(scheme).opacity(0.55))
                    .frame(width: geo.size.width * CGFloat(target) / 100)
                    .animation(.easeInOut(duration: 0.5), value: target)
            }
        }
    }

    /// 点击版本胶囊：下载中表示取消，其余情况发起检查（已知有新版本则直接确认框）。
    /// 检查结果由 RootView 的 onChange(updatePhase) 接手。
    private func handleVersionPillClick() {
        switch appState.updatePhase {
        case .downloading:
            appState.cancelUpdate()
            versionHint = nil
        case .ready:
            // 下载完成即自动安装，此态通常一闪而过；若因取消竞争停在这里，
            // 点击即补上安装，否则用户没有出口
            if !appState.updateInstalling { appState.applyUpdate() }
        case .checking:
            return  // 检查进行中，忽略点击
        case .available(let version, _):
            updateDialog = .available(version: version)
        case .rateLimited(let message, let url):
            // 已限流时再点胶囊：重弹下载提示，不必重复请求接口
            updateDialog = .rateLimited(message: message, downloadURL: url)
        default:
            if appState.updateInstalling { return }
            versionHint = nil
            awaitingUpdatePrompt = true
            appState.checkUpdate()
        }
    }

    /// 与后端 _preflight_start_checks 的实际检查项逐条对应，改预检时同步这里
    private let autoTradeHelpText = """
        开启后客户端接收服务器推送的交易信号并自动下单。

        开启前会先做启动检查：服务器连通、每个启用账户的品种与策略已选、账户凭据齐全（实盘还需期货公司、资金账号与交易密码）、本地 Token 已领取、天勤账户握手通过。任一项不通过会列出全部问题并拒绝启动。

        关闭只停止接收信号与下单，已持有的仓位不会被自动平仓。运行中修改账户配置需先关闭再重新开启才生效。
        """
}

// MARK: - 顶栏导航药丸（原侧栏按钮移入顶栏中区：胶囊形态，互斥选中）
/// 选中与悬停同一套淡底，未选中为透明底；字重统一常规，选中只靠底色区分，
/// 与顶栏其他药丸同一视觉语言。
private struct NavPill: View {
    let title: String
    /// 彩色图标（与顶栏其他药丸同款 12 号 SF Symbol，只给图标上色）
    let systemImage: String
    let tint: Color
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(tint)
                Text(title)
                    .font(AppTheme.bodyFont)
                    .foregroundColor(HUDTheme.mutedForeground(scheme == .dark))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(background)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerCursor()
    }

    @ViewBuilder
    private var background: some View {
        if isSelected || hovering {
            Capsule().fill(HUDTheme.foreground(scheme == .dark).opacity(0.06))
        }
    }
}

// MARK: - 顶栏弹窗：系统日志 / 用户手册 / 系统设计

/// 顶栏弹窗：系统日志沿用原页面本体，用户手册与系统设计是三栏文档。
/// 加统一标题栏与关闭按钮；文档比日志页大一圈（三栏下钻要横向空间）。
private struct TopBarSheetView: View {
    let sheet: TopBarSheet
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme

    private var title: String {
        switch sheet {
        case .log: return "系统日志"
        case .manual: return "用户手册"
        case .design: return "系统设计"
        }
    }

    /// 文档弹窗比日志页大：三栏（152 + 208 + 正文）要横向空间，也要够高放长文。
    /// 主窗口默认 1020×760，这里取 1000×700，留出窗口边距、不把 sheet 撑出屏幕。
    private var size: CGSize {
        switch sheet {
        case .log: return CGSize(width: 920, height: 620)
        case .manual, .design: return CGSize(width: 1000, height: 700)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 16))
                    .foregroundColor(AppTheme.ink(scheme))
                Spacer()
                AppButton("关闭", variant: .secondary, size: .inline) { onClose() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            HairlineDivider()

            Group {
                switch sheet {
                case .log: TradingLogView()
                case .manual: HelpView()
                case .design: SystemDesignView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: size.width, height: size.height)
        .background(AppTheme.canvas(scheme))
    }
}

// MARK: - 服务器信息弹窗

/// 点击顶栏服务器状态胶囊后弹出的信息面板。
///
/// 只展示后端心跳探到的既有状态与配置，不发起额外请求：连通性由后端每 10 秒
/// 探测 /api/health 后随 status 事件推送。直接观察 appState 而不是由调用方传值，
/// 弹窗开着时状态变了也会跟着刷新。地址编辑走「编辑」按钮的二级弹窗，
/// 代理只作用于天勤连接，留在「设置」页。
private struct ServerInfoSheet: View {
    @ObservedObject var appState: AppState
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme

    /// 「编辑服务器信息」二级弹窗
    @State private var showEditor = false
    /// 测试连接进行中（按钮置灰）
    @State private var testing = false
    /// 测试连接结果（空串不显示）
    @State private var testResult = ""

    private var connected: Bool { appState.engineStatus.serverOnline }
    private var serverUrl: String { appState.config.serverUrl }
    /// 最近一次探测失败的原因，由后端心跳随 status 事件下发
    private var serverError: String { appState.engineStatus.serverError }

    private var statusColor: Color {
        connected ? AppTheme.statusGreen : AppTheme.statusRed
    }

    private var trimmedUrl: String {
        serverUrl.trimmingCharacters(in: .whitespaces)
    }

    /// 未连接时的原因文本：后端还没探过（空串）就说明还没拿到结果
    private var failureReason: String {
        guard !connected else { return "" }
        return serverError.isEmpty ? "尚未探测到结果" : serverError
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("服务器信息")
                    .font(.system(size: 16))
                    .foregroundColor(AppTheme.ink(scheme))
                Spacer(minLength: 12)
                // 关闭按钮放标题行右侧，与 Token 申请记录等弹窗一致，底部不留按钮行
                AppButton("关闭", variant: .secondary, size: .inline) { onClose() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            HairlineDivider()

            VStack(alignment: .leading, spacing: 0) {
                infoRow("服务器类型", value: "策略信号服务器")
                // 地址行带「编辑」入口：紧跟在取值之后，编辑即打开二级弹窗
                HStack(alignment: .top, spacing: 12) {
                    Text("服务器地址")
                        .font(AppTheme.dimFont)
                        .foregroundColor(AppTheme.dim(scheme))
                        .frame(width: 84, alignment: .leading)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        valueText(
                            trimmedUrl.isEmpty ? "未配置" : trimmedUrl,
                            valueColor: trimmedUrl.isEmpty ? AppTheme.warning(scheme) : AppTheme.ink(scheme),
                            selectable: true
                        )
                        editButton
                        testButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 7)
                infoRow("连接状态", value: connected ? "正常" : "不可达", valueColor: statusColor)
                // 失败原因单独成行并允许选中复制，方便用户排查或发给运维
                if !connected {
                    infoRow(
                        "失败原因",
                        value: failureReason,
                        valueColor: AppTheme.danger(scheme),
                        selectable: true
                    )
                }
                infoRow("探测方式", value: "每 10 秒请求 /api/health")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 6)

            if !testResult.isEmpty {
                Text(testResult)
                    .font(AppTheme.dimFont)
                    .foregroundColor(
                        testResult.contains("失败") || testResult.contains("错误")
                            ? AppTheme.danger(scheme) : AppTheme.success(scheme)
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }

            Text("客户端从该服务器获取交易品种、交易策略与交易信号。")
                .font(AppTheme.dimFont)
                .foregroundColor(AppTheme.dim(scheme))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.top, 10)

            // 原快速开始第 4 步问号里的说明：随服务器信息弹窗展示
            Text("这是 iTrader 智能交易服务器的地址，需与服务器部署地址一致，输入完成（回车或点到别处）即时保存生效。")
                .font(AppTheme.dimFont)
                .foregroundColor(AppTheme.dim(scheme))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 20)
        }
        .frame(width: 460)
        .background(AppTheme.canvas(scheme))
        .sheet(isPresented: $showEditor) {
            ServerEditSheet(appState: appState) { showEditor = false }
        }
    }

    /// 地址行尾部的「编辑」入口：描边胶囊，与模拟页各步骤的入口胶囊同一形态
    private var editButton: some View {
        Button { showEditor = true } label: {
            Text("编辑")
                .font(AppTheme.dimFont.weight(.semibold))
                .foregroundColor(AppTheme.ink(scheme))
                .padding(.horizontal, 14)
                .frame(minHeight: 28)
                .overlay(
                    RoundedRectangle(cornerRadius: 8).stroke(AppTheme.hairline(scheme), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    /// 地址行尾部的「测试连接」入口（原快速开始第 4 步按钮：
    /// 测试当前配置的服务器地址，结果就地显示在弹窗下部）
    private var testButton: some View {
        Button {
            testServer()
        } label: {
            Text(testing ? "测试中..." : "测试连接")
                .font(AppTheme.dimFont.weight(.semibold))
                .foregroundColor(testing ? AppTheme.dim(scheme) : AppTheme.ink(scheme))
                .padding(.horizontal, 14)
                .frame(minHeight: 28)
                .overlay(
                    RoundedRectangle(cornerRadius: 8).stroke(AppTheme.hairline(scheme), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(testing)
        .pointerCursor()
    }

    private func testServer() {
        let url = trimmedUrl
        guard !url.isEmpty else {
            testResult = "服务器地址不能为空"
            return
        }
        testing = true
        testResult = ""
        Task {
            let message = await appState.testServer(url: url)
            testing = false
            testResult = message
        }
    }

    /// 一行「标签 + 取值」；长地址允许换行与选中复制
    private func infoRow(
        _ label: String,
        value: String,
        valueColor: Color? = nil,
        selectable: Bool = false
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label)
                .font(AppTheme.dimFont)
                .foregroundColor(AppTheme.dim(scheme))
                .frame(width: 84, alignment: .leading)
            valueText(value, valueColor: valueColor, selectable: selectable)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7)
    }

    /// 取值文本：只有地址这类需要复制的行开启选中（`.enabled`/`.disabled` 是不同类型，不能三元取）
    @ViewBuilder
    private func valueText(_ value: String, valueColor: Color?, selectable: Bool) -> some View {
        let text = Text(value)
            .font(AppTheme.bodyFont)
            .foregroundColor(valueColor ?? AppTheme.ink(scheme))
            .fixedSize(horizontal: false, vertical: true)
        if selectable {
            text.textSelection(.enabled)
        } else {
            text.textSelection(.disabled)
        }
    }
}

// MARK: - 编辑服务器信息弹窗

/// 服务器信息弹窗的「编辑服务器」二级弹窗：改地址 + 测试连接。
/// 与模拟页第 4 步、设置页共用同一份配置：输入完成（回车或失焦）即保存。
private struct ServerEditSheet: View {
    @ObservedObject var appState: AppState
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme

    /// 地址输入框的占位文案（与后端首次运行写入的默认地址一致）
    private static let urlPlaceholder = "https://itrader.redboil.us.ci"

    @State private var urlDraft = ""
    /// 当前展示值对应的已落库值：既用于「未改动才回填」，也用于避免重复提交
    @State private var savedUrl = ""
    @State private var testing = false
    @State private var alert: ServerAlert?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("编辑服务器")
                .font(AppTheme.titleFont)
                .foregroundColor(AppTheme.ink(scheme))
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 14)

            HairlineDivider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    AppTextField(
                        placeholder: Self.urlPlaceholder,
                        text: $urlDraft,
                        onCommit: saveUrlIfChanged
                    )
                    AppButton(testing ? "测试中..." : "测试连接", variant: .secondary, size: .inline, disabled: testing) {
                        testServer()
                    }
                }
                Text("这是 iTrader 智能交易服务器的地址，需与服务器部署地址一致")
                    .font(AppTheme.dimFont)
                    .foregroundColor(AppTheme.dim(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            HairlineDivider()

            HStack {
                Spacer()
                AppButton("好", variant: .secondary) { onClose() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 480)
        .background(AppTheme.canvas(scheme))
        .onAppear(perform: fillFromConfig)
        .onChange(of: appState.config) { _, _ in fillFromConfig() }
        .alert(item: $alert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("好"))
            )
        }
    }

    /// 输入完成即保存；空值视为放弃修改，回退到仍在生效的地址
    private func saveUrlIfChanged() {
        let url = urlDraft.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else {
            urlDraft = savedUrl
            return
        }
        urlDraft = url
        guard url != savedUrl else { return }
        savedUrl = url
        appState.saveConfig(serverUrl: url, proxyUrl: nil)
    }

    private func testServer() {
        let url = urlDraft.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else {
            alert = .inputError("服务器地址不能为空")
            return
        }
        testing = true
        Task {
            let message = await appState.testServer(url: url)
            testing = false
            alert = .testResult(message: message)
        }
    }

    /// 用当前配置回填地址；用户正在编辑（与已落库值不同）时不覆盖
    private func fillFromConfig() {
        let config = appState.config
        let trimmedDraft = urlDraft.trimmingCharacters(in: .whitespaces)
        if trimmedDraft.isEmpty || trimmedDraft == savedUrl {
            urlDraft = config.serverUrl
        }
        savedUrl = config.serverUrl
    }
}

/// 服务器弹窗内的一次性提示（输入错误 / 测试连接结果）
private enum ServerAlert: Identifiable {
    case inputError(String)
    case testResult(message: String)

    var id: String {
        switch self {
        case .inputError(let msg): return "error-\(msg)"
        case .testResult(let msg): return "test-\(msg)"
        }
    }

    var title: String {
        switch self {
        case .inputError: return "输入错误"
        case .testResult: return "测试连接"
        }
    }

    var message: String {
        switch self {
        case .inputError: return "输入错误"
        case .testResult(let msg): return msg
        }
    }
}

// MARK: - 自动交易启动被拦截：问题清单弹窗

/// 启动前预检未通过时展示的问题列表。
///
/// 后端在 engine.start 里逐项检查（服务器、账户字段、token、天勤握手），
/// 全部问题一次返回，这里逐条列出而不是只显示第一项——用户通常要按提示
/// 去多个页面补配置。关掉弹窗即清空，下次点击重新预检。
private struct StartBlockedSheet: View {
    let issues: [String]
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(AppTheme.warning(scheme))
                Text("自动交易未启动")
                    .font(AppTheme.titleFont)
                    .foregroundColor(AppTheme.ink(scheme))
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            Text("请先处理以下 \(issues.count) 项问题，再重新开启自动交易：")
                .font(AppTheme.bodyFont)
                .foregroundColor(AppTheme.dim(scheme))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(issues.enumerated()), id: \.offset) { index, issue in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(index + 1).")
                                .font(AppTheme.monoFont)
                                .foregroundColor(AppTheme.dim(scheme))
                                .frame(width: 22, alignment: .trailing)
                            Text(issue)
                                .font(AppTheme.bodyFont)
                                .foregroundColor(AppTheme.ink(scheme))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)
                        .background(AppTheme.soft(scheme))
                        .cornerRadius(8)
                    }
                }
                .padding(.horizontal, 20)
            }
            .frame(maxHeight: 320)

            HStack {
                Spacer()
                AppButton("好", variant: .secondary) { onClose() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 520)
        .background(AppTheme.canvas(scheme))
    }
}

// MARK: - 更新确认框

/// 更新相关弹窗（发现新版本 / GitHub 限流）共用同一个 alert。
/// SwiftUI 在同一视图上挂两个 `.alert(item:)` 时只会响应最后一个，必须合并。
/// `id` 让 SwiftUI 在内容变化时重建弹窗。
enum UpdateDialog: Identifiable {
    /// 发现新版本：确认后自动下载并安装
    case available(version: String)
    /// GitHub 更新接口受限：提供下载页地址
    case rateLimited(message: String, downloadURL: String)

    var id: String {
        switch self {
        case .available(let version): return "available-\(version)"
        case .rateLimited(let message, _): return "rateLimited-\(message)"
        }
    }
}
