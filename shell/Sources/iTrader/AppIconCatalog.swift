import AppKit
import SwiftUI

/// 应用图标候选：Dock 大图标与菜单栏小图标。
///
/// 图标素材由 `specs/generate_app_icons.py` 生成（自绘几何图形，不使用 SF Symbol
/// 或字体字形——Apple 不允许把 SF Symbol 用作应用图标/品牌标识）。mac 侧图片由
/// build.sh 拷进 `Contents/Resources/AppIcons/`，运行时经 `Bundle.main` 加载；
/// 开发态（未打包）找不到资源时退回内置绘制，界面不至于开天窗。
enum AppIconCandidate: String, CaseIterable, Identifiable {
    case trendUp = "trend-up"
    case bars
    case bolt
    case target
    case gear
    case eye
    case swap
    case clock
    case gauge
    case arrowUp = "arrow-up"
    case candles
    case pie
    case wave
    case shield
    case star
    case doc
    case network
    case layers
    case compass
    case cube

    var id: String { rawValue }

    /// 默认图标：与历史内置图标（仪表盘指针）语义最接近的一枚。
    static let fallback: AppIconCandidate = .gauge

    /// 候选名称。双端文案必须逐字一致（Windows 侧见 `AppIconCatalog.cs`）。
    var title: String {
        switch self {
        case .trendUp: return "上升"
        case .bars: return "柱状"
        case .bolt: return "闪电"
        case .target: return "靶心"
        case .gear: return "齿轮"
        case .eye: return "洞察"
        case .swap: return "切换"
        case .clock: return "时钟"
        case .gauge: return "仪表"
        case .arrowUp: return "上行"
        case .candles: return "K线"
        case .pie: return "占比"
        case .wave: return "波动"
        case .shield: return "稳健"
        case .star: return "精选"
        case .doc: return "文档"
        case .network: return "连接"
        case .layers: return "层级"
        case .compass: return "导航"
        case .cube: return "模块"
        }
    }

    /// Dock 用大图标（深底圆角 + 彩色符号）。
    var dockImage: NSImage { Self.load(resource: rawValue, fallback: .drawPlate) }

    /// 菜单栏用 glyph（透明底白色符号）。菜单栏图标固定按 template 渲染，
    /// 深浅色下都由系统自动染成黑/白，不能靠调色板保色。
    var menuBarImage: NSImage {
        Self.load(resource: "\(rawValue)-glyph", fallback: .drawGlyph)
    }

    private enum FallbackDrawing { case drawPlate, drawGlyph }

    private static let imageCache = NSCache<NSString, NSImage>()

    /// 从 bundle 资源加载；开发态（资源未拷贝）退回内置绘制。
    /// 缓存原始实例；调用方若要改 size/isTemplate，需先 copy（见 AppDelegate）。
    private static func load(resource: String, fallback: FallbackDrawing) -> NSImage {
        if let cached = imageCache.object(forKey: resource as NSString) {
            return cached
        }
        var image: NSImage?
        if let url = Bundle.main.url(forResource: resource, withExtension: "png",
                                     subdirectory: "AppIcons") {
            image = NSImage(contentsOf: url)
        }
        // 顶层再试一次：build.sh 若把图标直接铺在 Resources/ 下也能命中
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
/// 与 `TopBarOrderStore` / `SimEntryOrderStore` 同一套约定：键带版本后缀、
/// 字符串 rawValue 便于向后兼容，候选增删靠 `sanitized` 兜底。
@MainActor
final class AppIconStore: ObservableObject {
    static let shared = AppIconStore()

    /// v1：首个版本，键改名时升 v2 并保留旧键读取
    private let storageKey = "window.appIcon.v1"

    @Published private(set) var current: AppIconCandidate

    init(defaults: UserDefaults = .standard) {
        let saved = defaults.string(forKey: storageKey)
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
