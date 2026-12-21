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

    /// Dock 用大图标（深底圆角 + 彩色符号）。
    @MainActor
    var dockImage: NSImage { Self.load(resource: rawValue, fallback: .drawPlate) }

    /// 菜单栏用 glyph（透明底白色符号）。菜单栏图标固定按 template 渲染，
    /// 深浅色下都由系统自动染成黑/白，不能靠调色板保色。
    @MainActor
    var menuBarImage: NSImage {
        Self.load(resource: "\(rawValue)-glyph", fallback: .drawGlyph)
    }

    private enum FallbackDrawing { case drawPlate, drawGlyph }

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
        let result = image ?? (fallback == .drawPlate ? FallbackIcon.dock : FallbackIcon.glyph)
        imageCache.setObject(result, forKey: resource as NSString)
        return result
    }
}

/// 开发态兜底图标：极简几何图形，避免资源缺失时界面空白。
private enum FallbackIcon {
    static let dock: NSImage = render(size: 512, plate: true)
    static let glyph: NSImage = render(size: 64, plate: false)

    private static func render(size: CGFloat, plate: Bool) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            if plate {
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: size * 0.08, dy: size * 0.08),
                                        xRadius: size * 0.22, yRadius: size * 0.22)
                NSColor(srgbRed: 0.13, green: 0.15, blue: 0.18, alpha: 1).setFill()
                path.fill()
            }
            let inset = plate ? size * 0.28 : size * 0.06
            let bar = NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset),
                                   xRadius: size * 0.06, yRadius: size * 0.06)
            (plate ? NSColor(srgbRed: 0.36, green: 0.55, blue: 0.94, alpha: 1) : .white).setFill()
            bar.fill()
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
