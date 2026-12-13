import SwiftUI
import AppKit

// MARK: - HUD 窗口外壳（照搬 X-iTrader-Server 的 WindowChrome.swift）
// 系统标题栏与红绿灯全部隐藏，顶栏换成一条自绘标题行：所有按钮都是
// 「图标 + 文字」药丸，可拖动排序；区之间空白拖窗。窗口尺寸锁死在当前屏
// 可视区（拖边/双击均不缩放），换屏与退出全屏后自动重新铺满，见 AppDelegate。
// 整窗底走 behindWindow 毛玻璃合成桌面壁纸，再叠四层半透明骨架色。
// 窗口装扮（fullSizeContentView / 藏红绿灯 / 关系统拖动 / 透明背景）在
// AppDelegate.applyWindowChrome，本文件只负责视图侧的入口、配色与手势。

// MARK: - HUD 配色（语义色值与 X-iTrader-Server 的 Palette 逐项一致）

/// 对齐系统工具 Palette 的四层骨架色与文字色。
/// 浅色=暖羊皮卷，深色=蓝灰石板（从上到下由深到浅）。
enum HUDTheme {
    static func titleBar(_ dark: Bool) -> Color {
        dark ? Color(red: 0.102, green: 0.116, blue: 0.144)
             : Color(red: 0.831, green: 0.792, blue: 0.702)
    }
    static func topBar(_ dark: Bool) -> Color {
        dark ? Color(red: 0.180, green: 0.200, blue: 0.243)
             : Color(red: 0.878, green: 0.845, blue: 0.764)
    }
    static func background(_ dark: Bool) -> Color {
        dark ? Color(red: 0.278, green: 0.302, blue: 0.349)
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
        dark ? Color(red: 0.313, green: 0.337, blue: 0.384)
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

    static func hudTitleBar(_ dark: Bool) -> Color { titleBar(dark).opacity(titleBarOpacity(dark)) }
    static func hudTopBar(_ dark: Bool) -> Color { topBar(dark).opacity(topBarOpacity(dark)) }
    static func hudBackground(_ dark: Bool) -> Color { background(dark).opacity(backgroundOpacity(dark)) }
    static func hudCard(_ dark: Bool) -> Color { card(dark).opacity(cardOpacity(dark)) }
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

extension View {
    /// 整窗 HUD 底：铺满窗口的 behindWindow 模糊，调用方再叠半透明骨架色。
    func hudWindowBase() -> some View {
        background(BehindWindowBlur())
    }
}

// MARK: - 标题行药丸（高 32、12 号字、图标+文字、悬停浮现）

struct BarPill: View {
    let title: String
    let systemImage: String
    var tint: Color? = nil
    /// 文本着色：默认 nil 走常规前景色；需要图标与文字同色（如自动交易关态红）时显式传入
    var textTint: Color? = nil
    var isActive = false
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
        .help(title)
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
        if isActive {
            Capsule()
                .fill(HUDTheme.hudCard(dark))
                .overlay(Capsule().stroke(HUDTheme.border(dark), lineWidth: 1))
                .shadow(color: .black.opacity(0.07), radius: 4, y: 1)
        } else if hovering {
            Capsule().fill(HUDTheme.foreground(dark).opacity(0.06))
        }
    }
}

// MARK: - 「⋯」更多菜单药丸

/// 顶栏「⋯」药丸：点开下拉菜单，装系统日志与用户手册、系统设计两份应用内文档。
///
/// 用 SwiftUI `Menu` 而不是自绘 NSMenu：这里只有三个普通菜单项、不显示快捷键，
/// `Menu` 足够且更省事（X-Ai-Agent 自绘 NSMenu 是为了在菜单里渲染 ⇧⌘3 截屏快捷键）。
/// 外观与 `BarPill` 对齐：同样的胶囊底、图标色、悬停效果，点开时不显示选中态。
struct MoreMenuPill: View {
    let onLog: () -> Void
    let onManual: () -> Void
    let onDesign: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Menu {
            Button("系统日志") { onLog() }
            Divider()
            Button("用户手册") { onManual() }
            Button("系统设计") { onDesign() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(HUDTheme.mutedForeground(dark))
                .frame(width: 32, height: 32)
                .background(background)
                .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help("更多")
        .pointerCursor()
    }

    private var dark: Bool { scheme == .dark }

    @ViewBuilder
    private var background: some View {
        if hovering {
            Capsule().fill(HUDTheme.foreground(dark).opacity(0.06))
        }
    }
}

// MARK: - 标题行

/// 标题行的容器：HUD 底色 + 固定行高。拖动窗口由 content 内的
/// PillStrip 空白区负责（药丸归药丸、空白带归窗口）；缩放已禁用。
struct TitleBarRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(HUDTheme.hudTitleBar(scheme == .dark))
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
