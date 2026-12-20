import SwiftUI
import AppKit

// MARK: - HUD 窗口外壳（照搬 X-iTrader-Server 的 WindowChrome.swift）
// 系统标题栏与红绿灯全部隐藏，顶栏换成一条自绘标题行：所有按钮都是
// 「图标 + 文字」药丸，可拖动排序；区之间空白拖窗。窗口尺寸锁死在当前屏
// 可视区（拖边/双击均不缩放），换屏与退出全屏后自动重新铺满，见 AppDelegate。
// 整窗底与骨架层随「毛玻璃效果」偏好切换：开 = behindWindow 毛玻璃合成桌面壁纸
// + 半透明骨架色；关 = 全部不透明实色（见 Preferences 与 WindowBackdrop）。
// 窗口装扮（fullSizeContentView / 藏红绿灯 / 关系统拖动 / 透明背景）在
// AppDelegate.applyWindowChrome，本文件只负责视图侧的入口、配色与手势。

// MARK: - HUD 配色（语义色值与 X-iTrader-Server 的 Palette 逐项一致）

/// 对齐系统工具 Palette 的四层骨架色与文字色。
/// 浅色=暖羊皮卷，深色=暖棕黑（从上到下由深到浅）。
enum HUDTheme {
    static func titleBar(_ dark: Bool) -> Color {
        // 深色档整族与整窗底同色相的暖棕黑阶梯（对齐 server 0.4.63）
        dark ? Color(red: 0.106, green: 0.102, blue: 0.098)
             : Color(red: 0.831, green: 0.792, blue: 0.702)
    }
    static func topBar(_ dark: Bool) -> Color {
        dark ? Color(red: 0.145, green: 0.145, blue: 0.137)
             : Color(red: 0.878, green: 0.845, blue: 0.764)
    }
    static func background(_ dark: Bool) -> Color {
        // 深色整窗底与 server 一致：淡棕黑 #3E3D3B。原蓝灰石板 #474D59 在关毛玻璃时
        // 铺不透明实底会发白；近中性带极弱暖意，比顶栏更亮、观感轻。
        dark ? Color(red: 0.243, green: 0.239, blue: 0.231)
             : Color(red: 0.969, green: 0.949, blue: 0.894)
    }
    static func foreground(_ dark: Bool) -> Color {
        dark ? Color(red: 0.846, green: 0.856, blue: 0.872)
             : Color(red: 0.09, green: 0.082, blue: 0.07)
    }
    static func mutedForeground(_ dark: Bool) -> Color {
        dark ? Color(red: 0.642, green: 0.656, blue: 0.676)
             : Color(red: 0.43, green: 0.408, blue: 0.365)
    }
    static func border(_ dark: Bool) -> Color {
        dark ? Color.white.opacity(0.10) : Color(red: 0.845, green: 0.815, blue: 0.745)
    }
    static func card(_ dark: Bool) -> Color {
        dark ? Color(red: 0.337, green: 0.333, blue: 0.322)
             : Color(red: 0.984, green: 0.972, blue: 0.937)
    }
    static func destructive(_ dark: Bool) -> Color {
        dark ? Color(red: 0.882, green: 0.435, blue: 0.435)
             : Color(red: 0.86, green: 0.15, blue: 0.14)
    }
    static func success(_ dark: Bool) -> Color {
        dark ? Color(red: 0.29, green: 0.79, blue: 0.46)
             : Color(red: 0.13, green: 0.55, blue: 0.33)
    }

    // ---- 系统红绿灯三色 ----
    // 左区窗控按「退出·最小化·全屏」排列，色值照 macOS 标题栏按钮：
    // 固定色不随明暗变化，深浅色下都是同一组灯色。
    static let trafficRed = Color(red: 1.00, green: 0.373, blue: 0.341)
    static let trafficYellow = Color(red: 0.996, green: 0.737, blue: 0.180)
    static let trafficGreen = Color(red: 0.157, green: 0.784, blue: 0.251)

    /// HUD 骨架层浓度：越往上越稀，透出壁纸。
    static func titleBarOpacity(_ dark: Bool) -> Double { dark ? 0.40 : 0.55 }
    static func topBarOpacity(_ dark: Bool) -> Double { dark ? 0.62 : 0.52 }
    static func backgroundOpacity(_ dark: Bool) -> Double { dark ? 0.66 : 0.30 }
    static func cardOpacity(_ dark: Bool) -> Double { dark ? 0.52 : 0.48 }

    /// 骨架层取色：开毛玻璃时按浓度半透明、透出壁纸；关闭时直接用不透明实色——
    /// 没有毛玻璃就没有东西可透，半透明只会让下层内容透出来。
    static func hudTitleBar(_ dark: Bool, glass: Bool) -> Color {
        glass ? titleBar(dark).opacity(titleBarOpacity(dark)) : titleBar(dark)
    }
    static func hudTopBar(_ dark: Bool, glass: Bool) -> Color {
        glass ? topBar(dark).opacity(topBarOpacity(dark)) : topBar(dark)
    }
    static func hudBackground(_ dark: Bool, glass: Bool) -> Color {
        glass ? background(dark).opacity(backgroundOpacity(dark)) : background(dark)
    }
    static func hudCard(_ dark: Bool) -> Color { card(dark).opacity(cardOpacity(dark)) }
}

// MARK: - 壳侧偏好（毛玻璃效果）

/// 壳自身的界面偏好（仅壳内使用，落 UserDefaults，与后端配置无关）。
/// 目前只有「毛玻璃效果」一项（照搬 X-iTrader-Server 的 Preferences）：控制整窗
/// 是否合成桌面壁纸。默认关闭，避免透明窗口叠壁纸导致文字/表格可读性下降；
/// 老用户无存档时一律关闭。
///
/// 与 server 的差别：server 关闭时只有整窗底换成实色、骨架层仍半透明；
/// 这里骨架层一并跟着开关走（关闭时顶栏 / 状态栏 / 窗口底全为实色）。
@MainActor
final class Preferences: ObservableObject {
    static let shared = Preferences()

    /// UserDefaults 键；Windows 壳 ShellPrefs 用同名键
    static let glassKey = "window.glassEffect.v1"

    @Published var isGlassEnabled: Bool {
        didSet { UserDefaults.standard.set(isGlassEnabled, forKey: Self.glassKey) }
    }

    init(defaults: UserDefaults = .standard) {
        // object(forKey:) 区分「从未存过」与显式 false，默认值必须是 false。
        isGlassEnabled = defaults.object(forKey: Self.glassKey) as? Bool ?? false
    }
}

// MARK: - 整窗毛玻璃底

/// behindWindow 毛玻璃：直接合成窗口后面的桌面壁纸（控制中心/HUD 同款）。
/// SwiftUI 的 .regularMaterial 是 window-local 模糊，骨架实色铺满时透不出壁纸；
/// 前置条件是窗口自身透明（isOpaque=false + clear 背景，见 applyWindowChrome）。
private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.state = .active
        view.blendingMode = .behindWindow
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = .underWindowBackground
        view.state = .active
        view.blendingMode = .behindWindow
    }
}

/// 整窗背景：开毛玻璃时铺 behindWindow 模糊；关掉时必须铺不透明实底——
/// 窗口自身是透明的（applyWindowChrome），不铺底会直接露出清晰壁纸，文字不可读。
private struct WindowBackdrop<Content: View>: View {
    @ObservedObject private var preferences = Preferences.shared
    @Environment(\.colorScheme) private var scheme
    let content: Content

    var body: some View {
        if preferences.isGlassEnabled {
            content.background(BehindWindowBlur())
        } else {
            content.background(HUDTheme.background(scheme == .dark))
        }
    }
}

extension View {
    /// 整窗 HUD 底：是否铺毛玻璃由「毛玻璃效果」偏好决定；调用方再叠骨架色。
    func hudWindowBase() -> some View {
        WindowBackdrop(content: self)
    }
}

// MARK: - 标题行药丸（高 32、12 号字、图标+文字、悬停浮现）

struct BarPill: View {
    let title: String
    let systemImage: String
    var tint: Color? = nil
    /// 文本着色：默认 nil 走常规前景色；需要图标与文字同色（如自动交易关态红）时显式传入
    var textTint: Color? = nil
    var destructive = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(iconColor)
                Text(title)
                    .font(.system(size: 12))
                    .foregroundColor(textTint ?? HUDTheme.foreground(dark))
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

    private var dark: Bool { scheme == .dark }

    private var iconColor: Color {
        // tint 优先于 destructive：窗控三枚药丸用红绿灯色显式指定，
        // 「退出」不再走 destructive 的深红（与系统灯色差一档）
        if let tint { return tint }
        if destructive { return HUDTheme.destructive(dark) }
        return HUDTheme.mutedForeground(dark)
    }

    @ViewBuilder
    private var background: some View {
        if hovering {
            Capsule().fill(HUDTheme.foreground(dark).opacity(0.06))
        }
    }
}

// MARK: - 把窗口搬到别的显示器

/// 「⋯」菜单里的「移到显示器」。
///
/// 系统的「窗口 → 移到」在本项目的主窗口上恒为灰色：AppDelegate 为了掐掉
/// titlebar 拖动语义把窗口设成了 `isMovable = false`，AppKit 校验菜单项时
/// 就按这一位判不可用。这里自建一份，直接摆窗口。
/// 主线程隔离：NSWindow / NSScreen 的属性与方法都归主线程。
@MainActor
enum WindowDisplayMover {
    /// 窗口被搬到另一块显示器后发出。窗口锁死不可拖，只有这里能跨屏，
    /// 模拟页据此按新所在屏重算明细表显隐（setFrame 不发 didMoveNotification）。
    static let didMoveToDisplay = Notification.Name("windowDidMoveToDisplay")

    struct Destination {
        let screen: NSScreen
        let title: String
        /// 这块屏此刻是否就是窗口所在的那块（菜单里打勾）
        let isCurrent: Bool
    }

    /// 枚举可去的地方。同名屏（两台一模一样的显示器）标题补序号区分。
    static func destinations(for window: NSWindow?) -> [Destination] {
        let current = window?.screen
        var seen: [String: Int] = [:]
        return NSScreen.screens.map { screen in
            var title = screen.localizedName
            let count = (seen[title] ?? 0) + 1
            seen[title] = count
            if count > 1 { title += "（\(count)）" }
            return Destination(screen: screen, title: title, isCurrent: screen === current)
        }
    }

    /// 窗口铺满这块屏的可视区（与 AppDelegate.fitWindowToScreen 同一套尺寸锁）。
    ///
    /// 直接 setFrame 会被旧屏尺寸的 min/max 锁卡住（新屏更宽时摆不过去），
    /// 所以先放开锁、摆好位置、再按新屏重新锁死——最终状态与启动时一致。
    static func move(_ window: NSWindow, to screen: NSScreen) {
        guard window.screen !== screen else { return }
        let visible = screen.visibleFrame
        window.minSize = .zero
        window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                height: CGFloat.greatestFiniteMagnitude)
        window.setFrame(visible, display: true, animate: false)
        window.minSize = visible.size
        window.maxSize = visible.size
        NotificationCenter.default.post(name: Self.didMoveToDisplay, object: window)
    }
}

// MARK: - 「⋯」更多菜单药丸

/// 顶栏「⋯」药丸：低频入口都收在这里——把窗口搬到别的显示器、设置、
/// 系统日志，以及用户手册 / 系统设计两份应用内文档。
///
/// 自绘 `NSMenu` 而不是 SwiftUI `Menu`：菜单项要带彩色图标，而 SwiftUI `Menu` 会把
/// 条目图标当模板图染成文字色，辨识色留不住；`NSMenuItem.image` 去掉 isTemplate、
/// 用 SF Symbol 调色板配置后能保住颜色。定位靠一颗不参与命中测试的锚点 NSView。
/// 外观与 `BarPill` 对齐：同样的胶囊底、图标色、悬停效果，点开时不显示选中态。
struct MoreMenuPill: View {
    let onLog: () -> Void
    let onManual: () -> Void
    let onDesign: () -> Void
    let onSettings: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    /// NSMenu 定位锚点：SwiftUI 视图没有窗口坐标，得借一层 NSView
    @State private var anchor: NSView?

    var body: some View {
        Button(action: showMenu) {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(HUDTheme.mutedForeground(dark))
                .frame(width: 32, height: 32)
                .background(background)
                .background(MenuAnchorView { view in
                    // makeNSView 期间改 SwiftUI 状态会触发运行时警告，挪到下一轮
                    DispatchQueue.main.async { anchor = view }
                })
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerCursor()
    }

    private var dark: Bool { scheme == .dark }

    @ViewBuilder
    private var background: some View {
        if hovering {
            Capsule().fill(HUDTheme.foreground(dark).opacity(0.06))
        }
    }

    private func showMenu() {
        guard let anchor else { return }
        let menu = NSMenu()
        // 自己管启用状态：条目 target/action 都实现了，自动启用会再问一遍 validate
        menu.autoenablesItems = false
        // 菜单是独立 AppKit 窗口，不会跟随 .preferredColorScheme，显式对齐应用主题
        menu.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)

        // 窗口动作排最前：只有一块屏时整组不出现（没别处可去，列出来只是噪音）
        if let destinationGroup = displayDestinationItem() {
            menu.addItem(destinationGroup)
            menu.addItem(.separator())
        }
        menu.addItem(menuItem("系统日志", symbol: "doc.text",
                              tint: AppTheme.iconLog(scheme)) { onLog() })
        menu.addItem(menuItem("设置…", symbol: "gearshape",
                              tint: AppTheme.iconSettings(scheme)) { onSettings() })
        menu.addItem(.separator())
        menu.addItem(menuItem("用户手册", symbol: "book",
                              tint: AppTheme.iconManual(scheme)) { onManual() })
        menu.addItem(menuItem("系统设计", symbol: "square.3.layers.3d",
                              tint: AppTheme.iconDesign(scheme)) { onDesign() })
        // 从左边缘、药丸底边再往下 6pt 展开（NSView 坐标原点在左下，y 取负即向下）
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -6), in: anchor)
    }

    /// 「移到显示器」子菜单。窗口尺寸被锁死在当前屏可视区，系统的
    /// 「窗口 → 移到…」在 isMovable=false 的窗口上恒灰，只有这里能换屏。
    /// 显示器列表现算：插拔外接屏后展开看到的就是当下状态。
    private func displayDestinationItem() -> NSMenuItem? {
        let window = AppDelegate.current?.mainWindow
        let destinations = WindowDisplayMover.destinations(for: window)
        guard destinations.count > 1 else { return nil }

        let group = NSMenuItem(title: "移到显示器", action: nil, keyEquivalent: "")
        group.isEnabled = true
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        submenu.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        for destination in destinations {
            let item = MenuActionItem(title: destination.title, image: nil) {
                guard let window = AppDelegate.current?.mainWindow else { return }
                WindowDisplayMover.move(window, to: destination.screen)
            }
            item.state = destination.isCurrent ? .on : .off
            // 菜单收尾后再搬窗口：菜单跟踪期间改窗口 frame 会与它抢存活性
            submenu.addItem(item)
        }
        group.submenu = submenu
        return group
    }

    /// 带彩色 SF Symbol 的菜单项。菜单项图标默认按模板图染色，这里显式关掉模板
    /// 并用调色板配置上色。
    private func menuItem(_ title: String, symbol: String, tint: Color,
                          handler: @escaping () -> Void) -> NSMenuItem {
        makeColoredMenuItem(title, symbol: symbol, tint: tint, handler: handler)
    }
}

/// 生成带彩色 SF Symbol 的 NSMenuItem，供「⋯」更多菜单与 K 线右键菜单共用。
/// 菜单项图标默认按模板图染色，这里显式关掉模板并用调色板配置上色。
func makeColoredMenuItem(_ title: String, symbol: String, tint: Color,
                         handler: @escaping () -> Void) -> NSMenuItem {
    let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(tint)]))
    let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(config)
    image?.isTemplate = false
    return MenuActionItem(title: title, image: image, handler: handler)
}

/// NSMenuItem 只能走 target/action，SwiftUI 的 View 是 struct 不能当 target，
/// 用一个小类把闭包包住。
final class MenuActionItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, image: NSImage?, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.image = image
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func invoke() { handler() }
}

/// 只做 NSMenu 的定位锚点：不参与命中测试，点击与悬停仍归上层药丸按钮。
private struct MenuAnchorView: NSViewRepresentable {
    let onResolve: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughAnchor()
        onResolve(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class PassthroughAnchor: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - 标题行

/// 标题行的容器：HUD 底色 + 固定行高。拖动窗口由 content 内的
/// PillStrip 空白区负责（药丸归药丸、空白带归窗口）；缩放已禁用。
struct TitleBarRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var preferences = Preferences.shared

    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(HUDTheme.hudTitleBar(scheme == .dark, glass: preferences.isGlassEnabled))
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
        .frame(height: 48)
    }
}

// MARK: - 拖动标题行空白处移动窗口的会话状态

/// 用指针的屏幕坐标而不是手势 translation：两者坐标系不同源，直接相加会偏。
/// 窗口在 begin 时锁定，拖动途中不再换目标。
@MainActor
final class TitleBarWindowDrag {
    private weak var window: NSWindow?
    private var startOrigin: CGPoint?
    private var startMouse: CGPoint?

    func begin(owner: () -> NSWindow?) {
        guard let target = owner() else { return }
        window = target
        startOrigin = target.frame.origin
        startMouse = NSEvent.mouseLocation
    }

    func move() {
        guard let window, let origin = startOrigin, let start = startMouse else { return }
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(CGPoint(
            x: origin.x + mouse.x - start.x,
            y: origin.y + mouse.y - start.y
        ))
    }

    func end() {
        window = nil
        startOrigin = nil
        startMouse = nil
    }
}

// MARK: - 标题行

/// 窗口归属：标题行的按钮/拖动都作用于这扇窗。客户端只有主窗口。
enum WindowChromeKind {
    case main
}

/// 标题行归属的窗口工具：拖窗会话 + 全屏 + 最小化（缩放已禁用）。
@MainActor
final class TitleBarActions {
    let kind: WindowChromeKind
    let drag = TitleBarWindowDrag()

    init(kind: WindowChromeKind) {
        self.kind = kind
    }

    var ownedWindow: NSWindow? {
        switch kind {
        case .main: return AppDelegate.current?.mainWindow
        }
    }

    func beginDrag() { drag.begin(owner: { ownedWindow }) }
    func moveDrag() { drag.move() }
    func endDrag() { drag.end() }

    /// 「全屏」药丸切换真正的全屏模式。
    func toggleFullScreen() {
        ownedWindow?.toggleFullScreen(nil)
    }

    func minimize() { ownedWindow?.miniaturize(nil) }
}

// MARK: - 窗口装扮接入点

/// 把宿主 NSWindow 交给 AppDelegate 做一次性装扮，并登记引用供标题行控制。
private struct WindowChromeAccessor: NSViewRepresentable {
    let kind: WindowChromeKind

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        attach(from: view, attempt: 0)
        return view
    }

    private func attach(from view: NSView, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0 : 0.05)) {
            guard let window = view.window else {
                if attempt < 100 { attach(from: view, attempt: attempt + 1) }
                return
            }
            guard let delegate = AppDelegate.current else { return }
            delegate.mainWindow = window
            delegate.applyWindowChrome(window)
            delegate.fitWindowToScreen(window)
        }
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension View {
    func windowChrome(_ kind: WindowChromeKind) -> some View {
        background(WindowChromeAccessor(kind: kind))
    }
}
