import AppKit
import SwiftUI

/// 应用图标候选：Dock 大图标与菜单栏小图标。
///
/// 图标素材由 `mac-swift/tools/generate_app_icons.swift` 生成（自绘几何图形，不使用 SF Symbol
/// 或字体字形——Apple 不允许把 SF Symbol 用作应用图标/品牌标识）。mac 侧图片由
/// build-mac.sh 拷进 `Contents/Resources/AppIcons/`，运行时经 `Bundle.main` 加载；
/// 开发态（未打包）找不到资源时退回内置绘制，界面不至于开天窗。
enum AppIconCandidate: String, CaseIterable, Identifiable {
    case candlestick
    case coins
    case balance
    case moneybag
    case rocket
    case calculator
    case ledger
    case passbook
    case trophy
    case key
    case bulb
    case hourglass
    case calendar
    case chartboard
    case creditcard
    case vault
    case gavel
    case telescope
    case anchor
    case trendup

    var id: String { rawValue }

    /// 默认图标：上升，与服务器默认候选同名同形（与生成脚本 DEFAULT_ID 一致）。
    static let fallback: AppIconCandidate = .trendup

    /// 候选名称。双端文案必须逐字一致（Windows 侧见 `AppIconCatalog.cs`）。
    var title: String {
        switch self {
        case .candlestick: return "K线"
        case .coins: return "金币"
        case .balance: return "天平"
        case .moneybag: return "钱袋"
        case .rocket: return "火箭"
        case .calculator: return "计算"
        case .ledger: return "账簿"
        case .passbook: return "存折"
        case .trophy: return "奖杯"
        case .key: return "密钥"
        case .bulb: return "灵感"
        case .hourglass: return "沙漏"
        case .calendar: return "日历"
        case .chartboard: return "图表"
        case .creditcard: return "银行卡"
        case .vault: return "保险箱"
        case .gavel: return "锤子"
        case .telescope: return "望远镜"
        case .anchor: return "锚"
        case .trendup: return "上升"
        }
    }

    /// Dock 用大图标（白底圆角方块 + 彩色符号本体，符号占画布 52%；与服务器 / X-Ai-Agent 设置页统一）。
    @MainActor
    var dockImage: NSImage { Self.load(resource: rawValue, fallback: .drawColored) }

    /// 菜单栏用 glyph（透明底白色符号）。菜单栏图标固定按 template 渲染，
    /// 深浅色下都由系统自动染成黑/白，不能靠调色板保色。
    @MainActor
    var menuBarImage: NSImage {
        Self.load(resource: "\(rawValue)-glyph", fallback: .drawGlyph)
    }

    /// 把当前候选同步到 Finder / 启动台 / 聚焦里 .app 自身的图标。
    /// 包里的 AppIcon.icns 是构建期渲染的默认候选「上升」、不会跟着设置走；而 macOS 26+
    /// 对 bundle 内的 .icns 强制套圆角方块与玻璃质感。这里走系统的「自定义图标」机制
    /// 写入当前候选位图：系统按原样显示白底圆角方块 + 彩色图形，Finder 里就与
    /// Dock / 设置页预览一致，切换候选时也跟着换。
    /// 代价：写入会在 .app 内生成 `Icon\r` 与 FinderInfo，已安装包的代码签名封印
    /// 随之失效；自更新验签校验的是新包、不受影响，换包后启动会重新写入。
    /// 只对最终 .app 生效，跳过 DerivedData / 暂存目录里的调试或组装产物。
    /// 只对最终 .app 生效，跳过 DerivedData / 暂存目录里的调试或组装产物。
    ///
    /// macOS 27 上 `NSWorkspace.setIcon` 会被 libsystem 以 EXC_GUARD 杀掉进程
    /// （崩溃栈落在 IconServices → AppKit，AppDelegate.applicationDidFinishLaunching
    /// 就会触发），信号级崩溃 catch 不到，只能整个跳过。代价是 27+ 上 Finder /
    /// 启动台里的 .app 图标固定为包内 AppIcon.icns（默认「上升」），Dock 与菜单栏
    /// 仍跟随设置切换。
    @MainActor
    func applyFinderIcon() {
        let path = Bundle.main.bundlePath
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(
                  OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
              ) == false,
              path.hasSuffix(".app"),
              !path.contains("DerivedData"),
              !path.contains(".staging"),
              FileManager.default.isWritableFile(atPath: path) else { return }
        NSWorkspace.shared.setIcon(dockImage, forFile: path, options: [])
    }

    private enum FallbackDrawing { case drawColored, drawGlyph }

    /// 图像缓存与读写它的方法都在主线程：NSCache 不是并发安全类型
    /// （对齐 server 壳的 AppIconRenderer）。
    @MainActor
    private static let imageCache = NSCache<NSString, NSImage>()

    /// 从 bundle 资源加载；开发态（资源未拷贝）退回内置绘制。
    /// 缓存原始实例；调用方若要改 size/isTemplate，需先 copy（见 AppDelegate）。
    @MainActor
    private static func load(resource: String, fallback: FallbackDrawing) -> NSImage {
        if let cached = imageCache.object(forKey: resource as NSString) {
            return cached
        }
        var image: NSImage?
        if let url = Bundle.main.url(forResource: resource, withExtension: "png",
                                     subdirectory: "AppIcons") {
            image = NSImage(contentsOf: url)
        }
        // 顶层再试一次：build-mac.sh 若把图标直接铺在 Resources/ 下也能命中
        if image == nil, let url = Bundle.main.url(forResource: resource, withExtension: "png") {
            image = NSImage(contentsOf: url)
        }
        let result = image ?? (fallback == .drawColored ? FallbackIcon.dock : FallbackIcon.glyph)
        imageCache.setObject(result, forKey: resource as NSString)
        return result
    }
}

/// 开发态兜底图标：极简几何图形，避免资源缺失时界面空白。
private enum FallbackIcon {
    static let dock: NSImage = render(size: 512, colored: true)
    static let glyph: NSImage = render(size: 64, colored: false)

    private static func render(size: CGFloat, colored: Bool) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            if colored {
                // 开发态兜底与打包资源同口径：白底圆角方块（占画布 80%、圆角 22.5%）
                // + 蓝色几何符号（居中占画布 52%）
                let plateSide = size * 0.8
                let plateRect = rect.insetBy(dx: (size - plateSide) / 2,
                                             dy: (size - plateSide) / 2)
                let radius = plateSide * 0.225
                NSColor.white.setFill()
                NSBezierPath(roundedRect: plateRect, xRadius: radius, yRadius: radius).fill()
                let borderWidth = max(1, 1.5 * size / 512)
                let borderRect = plateRect.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
                let border = NSBezierPath(roundedRect: borderRect,
                                          xRadius: radius - borderWidth / 2,
                                          yRadius: radius - borderWidth / 2)
                border.lineWidth = borderWidth
                NSColor(white: 0, alpha: 0.07).setStroke()
                border.stroke()
                let box = size * 0.52
                let barRect = NSRect(x: (size - box) / 2, y: (size - box * 0.72) / 2,
                                     width: box, height: box * 0.72)
                let bar = NSBezierPath(roundedRect: barRect,
                                       xRadius: size * 0.04, yRadius: size * 0.04)
                NSColor(srgbRed: 0.36, green: 0.55, blue: 0.94, alpha: 1).setFill()
                bar.fill()
            } else {
                // 菜单栏白色 glyph：透明底占画面 86%
                let inset = size * 0.06
                let bar = NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset),
                                       xRadius: size * 0.06, yRadius: size * 0.06)
                NSColor.white.setFill()
                bar.fill()
            }
            return true
        }
    }
}

/// 应用图标偏好：rawValue 存 `UserDefaults`，非法值回退默认。
///
/// 与 `TopBarOrderStore` / `EntryBarOrderStore` 同一套约定：键带版本后缀、
/// 字符串 rawValue 便于向后兼容，候选增删靠回退默认兜底。
@MainActor
final class AppIconStore: ObservableObject {
    static let shared = AppIconStore()

    /// v1：首个版本，键改名时升 v2 并保留旧键读取
    private let storageKey = "window.appIcon.v1"
    /// 默认图标改成「上升」的一次性迁移标记（0.7.117，原默认「灯塔」候选已移除）。
    /// 只有仍停在旧默认值（K线 / 灯塔）的存档跟着改，用户手动选过的其它图标不动。
    private let defaultMovedKey = "window.appIcon.defaultMovedToTrendUp.v2"
    /// 迁移前的旧默认值：最早默认 K线，0.9.32 起默认灯塔
    private let legacyDefaults: Set<String> = ["candlestick", "lighthouse"]

    @Published private(set) var current: AppIconCandidate

    init(defaults: UserDefaults = .standard) {
        var saved = defaults.string(forKey: storageKey)
        // 一次性迁移：仍是旧默认 → 换成新默认；迁完落标记，避免用户手动选回旧图标后又被覆盖
        if !defaults.bool(forKey: defaultMovedKey) {
            if let old = saved, legacyDefaults.contains(old) {
                saved = AppIconCandidate.fallback.rawValue
                defaults.set(saved, forKey: storageKey)
            }
            defaults.set(true, forKey: defaultMovedKey)
        }
        // 「灯塔」候选已移除：存档仍是 lighthouse 时 init(rawValue:) 失败，自然回退默认「上升」
        current = saved.flatMap(AppIconCandidate.init(rawValue:)) ?? .fallback
    }

    /// 选中即落盘；返回是否发生了变更（避免重复应用同一图标）。
    @discardableResult
    func select(_ candidate: AppIconCandidate) -> Bool {
        guard candidate != current else { return false }
        current = candidate
        UserDefaults.standard.set(candidate.rawValue, forKey: storageKey)
        return true
    }
}
