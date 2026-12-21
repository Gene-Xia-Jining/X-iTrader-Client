#!/usr/bin/env swift
// 生成 20 枚自绘应用图标：mac PNG（1024²）+ Windows 多尺寸 ICO。
//
// 两种样式（照搬 X-Ai-Agent / X-Ai-Tools 应用图标的最终结论）：
// - 应用图标：白底圆角方块（占画布 80%、圆角 22.5%、1.5pt 7% 黑描边，四周透明留边）
//   + 居中彩色几何图形（占画布 52%），供 Dock / Finder / 任务栏 / 设置页预览。
// - 菜单栏 / 托盘图标：保持透明底符号不变（mac 菜单栏为白色 template 图占 86%，
//   Windows 托盘为透明底彩色图占 74%），不加白底。
// 全部由基础图元绘制，不使用任何字体或 SF Symbol 字形，规避 Apple 对 SF Symbol 作为
// 应用图标的授权限制。
//
// 生成物直接提交进仓库，运行时不依赖本脚本：
//     mac-swift/Resources/AppIcons/<id>.png       1024² 白底圆角方块（Dock / Finder / 设置预览）
//     mac-swift/Resources/AppIcons/<id>-glyph.png 256² 透明底白色符号（菜单栏 template 图）
//     windows-winui/Assets/app-icons/<id>.ico     多尺寸白底圆角方块（任务栏 / 标题栏 / Alt-Tab）
//     windows-winui/Assets/app-icons/<id>-tray.ico 多尺寸透明底彩色符号（系统托盘，不加白底）
//     windows-winui/Assets/app-icons/<id>.png     256² 白底圆角方块（设置页预览）
//
// 用法：swift mac-swift/tools/generate_app_icons.swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// mac-swift/tools/generate_app_icons.swift -> 仓库根
let ROOT = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
// mac 壳：PNG 作为普通资源由 build-mac.sh 拷进 Contents/Resources/AppIcons，
// 运行时用 Bundle.main 加载（不走 SPM 资源，免去 Bundle.module 与包体拷贝的耦合）
let PNG_DIR = ROOT.appendingPathComponent("mac-swift/Resources/AppIcons")
// WinUI 壳：多尺寸 ICO 作为 Content 随 dotnet publish 进产物
let ICO_DIR = ROOT.appendingPathComponent("windows-winui/Assets/app-icons")

// 主题亮色：对齐 Theme.swift / ThemeTokens.cs 的深色档取值
let BLUE = "#5B8DEF"
let GREEN = "#2ECC71"
let ORANGE = "#F0913C"
let PURPLE = "#A78BFA"
let GOLD = "#F5C044"
let CYAN = "#22B8CF"
let INDIGO = "#818CF8"
let GRAY = "#94A3B8"
let RED = "#F97171"      // 与服务器「上升」候选 tint 同色（0.976, 0.443, 0.443）
let CANVAS: CGFloat = 1024
// 图形框：逻辑 0-100 映射到该正方形。
let GF_X: CGFloat = 140
let GF_Y: CGFloat = 140
let GF_SIZE: CGFloat = 744
let LW: CGFloat = 7                                // 逻辑线宽
// 白底圆角方块：占画布 80%（四周 10% 透明留边）、圆角 22.5% 白底边长、
// 1.5pt（512pt 逻辑画布口径）7% 黑描边；彩色图形缩到画布 52% 压在白底上。
let PLATE_INSET_RATIO: CGFloat = 0.10
let PLATE_CORNER_RADIUS_RATIO: CGFloat = 0.225
let PLATE_BORDER_PT: CGFloat = 1.5
let PLATE_BORDER_ALPHA: CGFloat = 0.07
let PLATE_FILL_RATIO: CGFloat = 0.52
// 透明底彩色符号：Windows 托盘沿用改白底之前的占比（74%），视觉保持原样。
let TRANSPARENT_FILL_RATIO: CGFloat = 0.74
// 菜单栏 template 白色符号占画布 86%（小尺寸更醒目）。
let GLYPH_FILL_RATIO: CGFloat = 0.86

// (id, 双端一致的标题, 形状, 主色) —— 全部为具象交易/财经图形
typealias IconDef = (id: String, title: String, shape: String, color: String)
let ICONS: [IconDef] = [
    ("candlestick", "K线", "candlestick", GREEN),
    ("coins", "金币", "coins", GOLD),
    ("balance", "天平", "balance", CYAN),
    ("moneybag", "钱袋", "moneybag", GREEN),
    ("rocket", "火箭", "rocket", ORANGE),
    ("calculator", "计算", "calculator", BLUE),
    ("ledger", "账簿", "ledger", PURPLE),
    ("passbook", "存折", "passbook", INDIGO),
    ("trophy", "奖杯", "trophy", GOLD),
    ("key", "密钥", "key", GRAY),
    ("bulb", "灵感", "bulb", GOLD),
    ("hourglass", "沙漏", "hourglass", CYAN),
    ("calendar", "日历", "calendar", BLUE),
    ("chartboard", "图表", "chartboard", GREEN),
    ("creditcard", "银行卡", "creditcard", INDIGO),
    ("vault", "保险箱", "vault", GRAY),
    ("gavel", "锤子", "gavel", ORANGE),
    ("telescope", "望远镜", "telescope", PURPLE),
    ("anchor", "锚", "anchor", CYAN),
    ("trendup", "上升", "trendup", RED),
]

// 默认图标（两端 fallback）：上升
let DEFAULT_ID = "trendup"

func parseHex(_ hex: String) -> (Int, Int, Int) {
    let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    let r = Int(s.prefix(2), radix: 16) ?? 0
    let g = Int(s.dropFirst(2).prefix(2), radix: 16) ?? 0
    let b = Int(s.dropFirst(4).prefix(2), radix: 16) ?? 0
    return (r, g, b)
}

func shade(_ hex: String, _ factor: Double) -> String {
    let (r, g, b) = parseHex(hex)
    func part(_ v: Int) -> Int { min(255, Int(Double(v) * factor)) }
    return String(format: "#%02X%02X%02X", part(r), part(g), part(b))
}

func cgColor(_ hex: String) -> CGColor {
    let (r, g, b) = parseHex(hex)
    return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(),
                   components: [CGFloat(r) / 255, CGFloat(g) / 255, CGFloat(b) / 255, 1])!
}

func makeContext(_ width: Int, _ height: Int) -> CGContext {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: width, height: height,
                              bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("无法创建位图上下文 \(width)x\(height)")
    }
    return ctx
}

/// 在翻转上下文里以 y 向下的逻辑坐标作画：与原先 Python/PIL 的坐标直接对应。
final class Painter {
    let ctx: CGContext
    let gfX: CGFloat
    let gfY: CGFloat
    let gfSize: CGFloat
    let scale: CGFloat

    init(ctx: CGContext, gfX: CGFloat, gfY: CGFloat, gfSize: CGFloat, scale: CGFloat) {
        self.ctx = ctx
        self.gfX = gfX
        self.gfY = gfY
        self.gfSize = gfSize
        self.scale = scale
    }

    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: (gfX + x / 100 * gfSize) * scale,
                y: (gfY + y / 100 * gfSize) * scale)
    }

    func rect(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> CGRect {
        let a = pt(x1, y1), b = pt(x2, y2)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                      width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    func fillPolygon(_ coords: [(CGFloat, CGFloat)], _ color: CGColor) {
        let p = CGMutablePath()
        let points = coords.map { pt($0.0, $0.1) }
        p.move(to: points[0])
        for q in points.dropFirst() { p.addLine(to: q) }
        p.closeSubpath()
        ctx.addPath(p)
        ctx.setFillColor(color)
        ctx.fillPath()
    }

    func strokeLines(_ coords: [(CGFloat, CGFloat)], _ color: CGColor, _ width: CGFloat,
                     roundJoin: Bool = false) {
        let p = CGMutablePath()
        let points = coords.map { pt($0.0, $0.1) }
        p.move(to: points[0])
        for q in points.dropFirst() { p.addLine(to: q) }
        ctx.addPath(p)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineJoin(roundJoin ? .round : .miter)
        ctx.setLineCap(.butt)
        ctx.strokePath()
    }

    func fillEllipse(_ r: CGRect, _ color: CGColor) {
        ctx.setFillColor(color)
        ctx.fillEllipse(in: r)
    }

    func strokeEllipse(_ r: CGRect, _ color: CGColor, _ width: CGFloat) {
        // PIL 的 outline 描边向内收，这里把描边中心内移半个线宽
        let inset = r.insetBy(dx: width / 2, dy: width / 2)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.strokeEllipse(in: inset)
    }

    func fillRect(_ r: CGRect, _ color: CGColor) {
        ctx.setFillColor(color)
        ctx.fill(r)
    }

    func strokeRect(_ r: CGRect, _ color: CGColor, _ width: CGFloat) {
        let inset = r.insetBy(dx: width / 2, dy: width / 2)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineJoin(.miter)
        ctx.stroke(inset)
    }

    func fillRoundedRect(_ r: CGRect, radius: CGFloat, _ color: CGColor) {
        let rad = max(0, min(radius, min(r.width, r.height) / 2))
        let p = CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
        ctx.addPath(p)
        ctx.setFillColor(color)
        ctx.fillPath()
    }

    func strokeRoundedRect(_ r: CGRect, radius: CGFloat, _ color: CGColor, _ width: CGFloat) {
        let inset = r.insetBy(dx: width / 2, dy: width / 2)
        let rad = max(0, min(radius - width / 2, min(inset.width, inset.height) / 2))
        let p = CGPath(roundedRect: inset, cornerWidth: rad, cornerHeight: rad, transform: nil)
        ctx.addPath(p)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }

    /// 椭圆弧：角度从 3 点钟方向顺时针（y 向下坐标系），与 PIL 的 arc() 一致
    func strokeArc(_ r: CGRect, startDeg: CGFloat, endDeg: CGFloat,
                   _ color: CGColor, _ width: CGFloat) {
        let cx = r.midX, cy = r.midY, rx = r.width / 2, ry = r.height / 2
        let steps = 64
        let p = CGMutablePath()
        for i in 0...steps {
            let t = startDeg + (endDeg - startDeg) * CGFloat(i) / CGFloat(steps)
            let a = t * .pi / 180
            let q = CGPoint(x: cx + rx * cos(a), y: cy + ry * sin(a))
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        ctx.addPath(p)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// 按目标尺寸渲染单枚图标（RGBA）。
///
/// glyph=true：透明底 + 白色符号，仅用于 mac 菜单栏（作为 template 图按 alpha 自动染成黑白）。
/// glyph=false, plate=true：白底圆角方块 + 彩色符号，应用图标（Dock / Finder / 任务栏 /
///   AppIcon.icns / app.ico / 设置页预览）统一用这套。
/// glyph=false, plate=false：透明底 + 彩色符号，仅用于 Windows 系统托盘（保持不加白底）。
func render(size: Int, shape: String, colorHex: String, glyph: Bool = false,
            plate: Bool = true) -> CGImage {
    let scale = CGFloat(size) / CANVAS
    let ctx = makeContext(size, size)
    // 翻转到 y 向下坐标系
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)

    var color = colorHex
    var gfX = GF_X, gfY = GF_Y, gfSize = GF_SIZE

    if glyph {
        // 菜单栏 template 图：符号占满画布（四周留 1/8 安全边距），16px 里也够大
        color = "#FFFFFF"
        gfX = 128
        gfY = 128
        gfSize = 768
    }

    let p = Painter(ctx: ctx, gfX: gfX, gfY: gfY, gfSize: gfSize, scale: scale)
    let wInt = max(1, Int(LW / 100 * gfSize * scale))
    let w = CGFloat(wInt)
    let wMinus2 = CGFloat(max(1, wInt - 2))
    let wMinus3 = CGFloat(max(1, wInt - 3))
    let wPlus1 = CGFloat(wInt + 1)
    let wPlus2 = CGFloat(wInt + 2)
    // 圆角半径按逻辑百分比换算（截断取整，与原实现一致）
    func radiusPct(_ pct: CGFloat) -> CGFloat { CGFloat(Int(pct / 100 * gfSize * scale)) }

    let main = cgColor(color)
    let dark = cgColor(shade(color, 0.55))

    switch shape {
    case "candlestick":
        // 交易蜡烛台：三根蜡烛 + 上下影线 + 坐标轴
        p.strokeLines([(10, 20), (10, 84), (92, 84)], dark, wMinus2)
        let candles: [(CGFloat, CGFloat, CGFloat, Bool)] =
            [(30, 34, 66, true), (52, 24, 58, false), (74, 40, 72, true)]
        for (cx, top, bot, up) in candles {
            p.strokeLines([(cx, top - 8), (cx, bot + 8)], dark, w)
            let c = up ? main : cgColor(shade(color, 0.8))
            p.fillRoundedRect(p.rect(cx - 9, top, cx + 9, bot), radius: radiusPct(3), c)
        }
    case "coins":
        // 金币堆：三摞错落的硬币
        let coins: [(CGFloat, CGFloat, CGFloat)] = [(34, 68, 13), (66, 68, 13), (50, 44, 14)]
        for (cx, cy, r) in coins {
            let half = CGFloat(Int(r) / 2)
            p.fillEllipse(p.rect(cx - r, cy - half, cx + r, cy + half), dark)
            p.fillEllipse(p.rect(cx - r, cy - half - 4, cx + r, cy + half - 4), main)
            p.strokeLines([(cx - 4, cy - 6), (cx + 4, cy - 6)], dark, wMinus3)
        }
    case "balance":
        // 天平：立柱 + 底座 + 横梁 + 两侧吊盘（盘用开口梯形，不是半圆）
        p.strokeLines([(50, 16), (50, 76)], main, w)
        p.fillPolygon([(50, 12), (44, 22), (56, 22)], main)
        p.strokeLines([(24, 76), (76, 76)], main, w)
        p.strokeLines([(18, 30), (82, 30)], main, w)
        for cx: CGFloat in [18, 82] {
            // 吊线
            p.strokeLines([(cx, 30), (cx, 50)], dark, wMinus2)
            // 盘：上宽下窄的浅碗
            p.strokeLines([(cx - 15, 58), (cx + 15, 58)], main, w)
            p.strokeLines([(cx - 15, 58), (cx - 9, 66)], main, w)
            p.strokeLines([(cx + 15, 58), (cx + 9, 66)], main, w)
            p.strokeLines([(cx - 9, 66), (cx + 9, 66)], main, w)
        }
    case "moneybag":
        // 钱袋：圆润袋身 + 收口褶皱 + 中间大大的 ¥ 符号
        p.fillPolygon([(38, 28), (62, 28), (58, 20), (42, 20)], dark)
        p.fillEllipse(p.rect(18, 32, 82, 90), main)
        // 袋口收褶
        p.fillPolygon([(32, 32), (68, 32), (58, 44), (50, 40), (42, 44)], cgColor(shade(color, 1.12)))
        p.strokeLines([(36, 30), (64, 30)], dark, w)
        // ¥ 符号：两撇 + 竖 + 两横
        p.strokeLines([(42, 54), (50, 64)], dark, w)
        p.strokeLines([(58, 54), (50, 64)], dark, w)
        p.strokeLines([(50, 64), (50, 78)], dark, w)
        p.strokeLines([(43, 68), (57, 68)], dark, wMinus2)
        p.strokeLines([(43, 73), (57, 73)], dark, wMinus2)
    case "rocket":
        // 火箭：饱满箭体 + 三角尾翼 + 圆形舷窗 + 尾焰
        p.fillPolygon([(50, 8), (62, 30), (62, 66), (38, 66), (38, 30)], main)
        p.fillPolygon([(50, 8), (56, 26), (44, 26)], cgColor(shade(color, 1.25)))
        p.fillPolygon([(38, 52), (24, 74), (38, 68)], dark)
        p.fillPolygon([(62, 52), (76, 74), (62, 68)], dark)
        p.fillEllipse(p.rect(43, 30, 57, 44), dark)
        p.fillEllipse(p.rect(46, 33, 54, 41), cgColor(shade(color, 1.3)))
        p.fillPolygon([(42, 68), (50, 92), (58, 68)], cgColor(shade(color, 1.15)))
        p.fillPolygon([(46, 68), (50, 82), (54, 68)], cgColor(shade(color, 1.45)))
    case "calculator":
        // 计算器：机身 + 屏幕 + 按键
        p.fillRoundedRect(p.rect(22, 10, 78, 90), radius: radiusPct(6), main)
        p.fillRoundedRect(p.rect(30, 18, 70, 38), radius: radiusPct(2), dark)
        let ys: [CGFloat] = [48, 62, 76]
        let xs: [CGFloat] = [32, 50, 68]
        for y in ys {
            for x in xs {
                p.fillEllipse(p.rect(x - 5, y - 5, x + 5, y + 5), dark)
            }
        }
    case "ledger":
        // 账簿：实心封面 + 左侧装订脊 + 内部横线
        p.fillRoundedRect(p.rect(22, 12, 78, 88), radius: radiusPct(5), main)
        p.fillRoundedRect(p.rect(22, 12, 34, 88), radius: radiusPct(5), dark)
        let ys: [CGFloat] = [34, 48, 62, 76]
        for y in ys {
            p.strokeLines([(42, y), (70, y)], dark, wMinus2)
        }
    case "passbook":
        // 存折：小册子 + 数字行 + 书签带
        p.fillRoundedRect(p.rect(20, 14, 80, 86), radius: radiusPct(5), main)
        p.fillRect(p.rect(20, 14, 80, 34), dark)
        p.fillPolygon([(60, 14), (72, 14), (72, 50), (66, 44), (60, 50)], cgColor(shade(color, 1.15)))
        let ys: [CGFloat] = [46, 60, 74]
        for y in ys {
            p.strokeLines([(30, y), (54, y)], dark, wMinus2)
        }
    case "trophy":
        // 奖杯：杯身（上宽下窄）+ 两侧耳环 + 杯脚 + 底座
        p.fillPolygon([(30, 18), (70, 18), (62, 52), (50, 58), (38, 52)], main)
        p.strokeEllipse(p.rect(18, 22, 34, 42), main, w)
        p.strokeEllipse(p.rect(66, 22, 82, 42), main, w)
        p.strokeLines([(50, 56), (50, 72)], main, wPlus1)
        p.fillPolygon([(42, 72), (58, 72), (64, 82), (36, 82)], main)
        p.strokeLines([(32, 84), (68, 84)], main, w)
    case "key":
        // 密钥：圆环 + 杆 + 齿
        p.strokeEllipse(p.rect(18, 30, 50, 62), main, w)
        p.fillEllipse(p.rect(29, 41, 39, 51), main)
        p.strokeLines([(50, 46), (86, 46)], main, w)
        p.strokeLines([(76, 46), (76, 58)], main, w)
        p.strokeLines([(66, 46), (66, 56)], main, w)
    case "bulb":
        // 灯泡：球泡 + 灯丝 + 灯座
        p.strokeEllipse(p.rect(24, 12, 76, 62), main, w)
        p.strokeLines([(40, 58), (40, 68)], main, w)
        p.strokeLines([(60, 58), (60, 68)], main, w)
        p.strokeLines([(40, 68), (60, 68)], main, w)
        p.strokeLines([(43, 76), (57, 76)], main, w)
        p.fillPolygon([(38, 44), (46, 54), (54, 40), (62, 52)], dark)
    case "hourglass":
        // 沙漏：外框 + 沙子
        p.strokeLines([(26, 12), (74, 12)], main, w)
        p.strokeLines([(26, 88), (74, 88)], main, w)
        p.strokeLines([(32, 12), (32, 30), (50, 50), (68, 30), (68, 12)], main, w)
        p.strokeLines([(32, 88), (32, 70), (50, 50), (68, 70), (68, 88)], main, w)
        p.fillPolygon([(38, 66), (62, 66), (50, 50)], dark)
        p.fillPolygon([(38, 28), (62, 28), (50, 42)], main)
    case "calendar":
        // 日历：翻页 + 装订环 + 日期格
        p.strokeRoundedRect(p.rect(18, 22, 82, 88), radius: radiusPct(5), main, w)
        p.strokeLines([(18, 38), (82, 38)], main, w)
        for x: CGFloat in [34, 66] {
            p.strokeLines([(x, 14), (x, 28)], main, w)
        }
        let ys: [CGFloat] = [52, 68]
        let xs: [CGFloat] = [34, 50, 66]
        for y in ys {
            for x in xs {
                p.strokeRect(p.rect(x - 5, y - 5, x + 5, y + 5), dark, wMinus3)
            }
        }
    case "chartboard":
        // 图表板：画板边框 + 上升折线 + 柱
        p.strokeRoundedRect(p.rect(14, 14, 86, 86), radius: radiusPct(5), main, w)
        for x: CGFloat in [30, 46, 62] {
            p.fillRect(p.rect(x - 5, 62, x + 5, 74), dark)
        }
        p.strokeLines([(24, 56), (40, 44), (54, 50), (76, 26)], main, w, roundJoin: true)
        p.fillPolygon([(76, 22), (68, 26), (74, 34)], main)
    case "creditcard":
        // 银行卡：卡身 + 磁条 + 芯片
        p.fillRoundedRect(p.rect(10, 28, 90, 72), radius: radiusPct(7), main)
        p.fillRect(p.rect(10, 40, 90, 50), dark)
        p.fillRoundedRect(p.rect(20, 56, 38, 66), radius: radiusPct(2), dark)
        p.strokeLines([(50, 61), (76, 61)], dark, wMinus3)
    case "vault":
        // 保险箱：箱体 + 圆形转盘 + 把手
        p.strokeRoundedRect(p.rect(14, 16, 86, 86), radius: radiusPct(6), main, w)
        p.strokeEllipse(p.rect(32, 32, 68, 68), main, w)
        p.fillEllipse(p.rect(44, 44, 56, 56), main)
        p.strokeLines([(50, 32), (50, 44)], main, w)
        p.strokeLines([(74, 48), (82, 48), (82, 64), (74, 64)], main, w)
    case "gavel":
        // 锤子：槌头 + 手柄
        p.fillPolygon([(20, 34), (34, 22), (66, 30), (66, 46), (34, 46)], main)
        p.strokeLines([(46, 44), (78, 82)], dark, wPlus2)
        p.strokeLines([(20, 34), (66, 34)], dark, wMinus3)
    case "telescope":
        // 望远镜：斜筒 + 支架
        p.fillPolygon([(16, 60), (24, 40), (78, 22), (84, 34), (30, 68)], main)
        p.strokeLines([(36, 62), (36, 84)], dark, w)
        p.strokeLines([(52, 56), (52, 84)], dark, w)
        p.strokeLines([(30, 84), (58, 84)], dark, w)
        p.strokeLines([(24, 44), (32, 48)], dark, wMinus3)
    case "anchor":
        // 锚：顶环 + 竖杆 + 横杆 + 双爪
        p.strokeEllipse(p.rect(44, 12, 56, 24), main, w)
        p.strokeLines([(50, 24), (50, 82)], main, w)
        p.strokeLines([(30, 40), (70, 40)], main, w)
        p.strokeArc(p.rect(20, 52, 80, 92), startDeg: 0, endDeg: 180, main, w)
        p.fillPolygon([(20, 64), (14, 76), (28, 74)], main)
        p.fillPolygon([(80, 64), (86, 76), (72, 74)], main)
    case "trendup":
        // 上升：坐标轴 + 向上折线箭头（对应服务器「上升」候选）
        p.strokeLines([(16, 14), (16, 82), (86, 82)], main, w, roundJoin: true)
        p.strokeLines([(26, 62), (42, 46), (56, 58), (78, 30)], main, w, roundJoin: true)
        p.fillPolygon([(84, 22), (84, 38), (68, 27)], main)
    default:
        fatalError("未知形状: \(shape)")
    }

    // 按 alpha 包围盒裁掉空白后等比居中：应用图标彩色符号占画面 52%（叠白底），
    // 透明底托盘彩色符号占 74%，菜单栏白色 glyph 占 86%。
    let ratio: CGFloat
    if glyph {
        ratio = GLYPH_FILL_RATIO
    } else if plate {
        ratio = PLATE_FILL_RATIO
    } else {
        ratio = TRANSPARENT_FILL_RATIO
    }
    let symbol = fitToCanvas(ctx: ctx, scale: scale, ratio: ratio)
    guard !glyph, plate else { return symbol }
    return addWhitePlate(to: symbol, size: size)
}

/// 把已按目标占比居中好的彩色符号贴到白底圆角方块上（标准 y 向上上下文）。
/// 白底占画布 80%（四周 10% 透明留边）、圆角 22.5% 白底边长、1.5pt 7% 黑描边；
/// 与 X-Ai-Tools AppIconRenderer / 服务器 AppIconRenderer 同口径。
func addWhitePlate(to symbol: CGImage, size: Int) -> CGImage {
    let s = CGFloat(size)
    let out = makeContext(size, size)
    out.interpolationQuality = .high
    let cs = CGColorSpaceCreateDeviceRGB()
    let plateSide = s * (1 - PLATE_INSET_RATIO * 2)
    let plateRect = CGRect(
        x: (s - plateSide) / 2, y: (s - plateSide) / 2,
        width: plateSide, height: plateSide
    )
    let radius = plateSide * PLATE_CORNER_RADIUS_RATIO
    let platePath = CGPath(roundedRect: plateRect, cornerWidth: radius, cornerHeight: radius,
                           transform: nil)
    out.addPath(platePath)
    out.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
    out.fillPath()
    // 极淡黑描边：略向内收半个线宽，避免白底在浅色背景上边缘糊掉。
    // 位图按 512pt 逻辑画布换算线宽（1024px → 3px，256px → 1px）。
    let borderWidth = max(1, PLATE_BORDER_PT * s / 512)
    let borderRect = plateRect.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
    let borderRadius = max(0, radius - borderWidth / 2)
    let borderPath = CGPath(roundedRect: borderRect, cornerWidth: borderRadius,
                            cornerHeight: borderRadius, transform: nil)
    out.addPath(borderPath)
    out.setStrokeColor(CGColor(colorSpace: cs, components: [0, 0, 0, PLATE_BORDER_ALPHA])!)
    out.setLineWidth(borderWidth)
    out.strokePath()
    // 符号画布与输出同尺寸且已居中，直接整张盖在白底上。
    out.draw(symbol, in: CGRect(x: 0, y: 0, width: s, height: s))
    return out.makeImage()!
}

/// 扫描位图 alpha 通道得到非透明区域包围盒（left, top, right, bottom；右/下为开区间）。
func alphaBBox(_ ctx: CGContext) -> (Int, Int, Int, Int)? {
    guard let data = ctx.data else { return nil }
    let p = data.assumingMemoryBound(to: UInt8.self)
    let bpr = ctx.bytesPerRow
    let width = ctx.width, height = ctx.height
    var minX = width, minY = height, maxX = -1, maxY = -1
    for y in 0..<height {
        let row = p + y * bpr
        for x in 0..<width {
            if row[x * 4 + 3] > 0 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
    }
    if maxX < 0 { return nil }
    return (minX, minY, maxX + 1, maxY + 1)
}

/// 把图形按实际绘制范围裁切后等比缩放居中（四周留 (1-ratio)/2 边距）。
func fitToCanvas(ctx: CGContext, scale: CGFloat, ratio: CGFloat) -> CGImage {
    guard let img = ctx.makeImage(), let bbox = alphaBBox(ctx) else {
        return ctx.makeImage()!
    }
    let size = ctx.width
    let cropRect = CGRect(x: bbox.0, y: bbox.1, width: bbox.2 - bbox.0, height: bbox.3 - bbox.1)
    guard let cropped = img.cropping(to: cropRect) else { return img }
    let target = Int(CGFloat(size) * ratio)
    let longest = max(cropped.width, cropped.height)
    let s = CGFloat(target) / CGFloat(longest)
    let nw = max(1, Int(CGFloat(cropped.width) * s))
    let nh = max(1, Int(CGFloat(cropped.height) * s))
    // 用标准（y 向上）上下文把裁切结果居中贴到透明画布：draw 保持图像上下方向
    let out = makeContext(size, size)
    out.interpolationQuality = .high
    let dx = (size - nw) / 2
    let dy = (size - nh) / 2
    out.draw(cropped, in: CGRect(x: dx, y: size - dy - nh, width: nw, height: nh))
    return out.makeImage()!
}

/// 把图像缩放到目标边长（标准上下文 + 高质量插值）。
func scaleImage(_ img: CGImage, to px: Int) -> CGImage {
    let out = makeContext(px, px)
    out.interpolationQuality = .high
    out.draw(img, in: CGRect(x: 0, y: 0, width: px, height: px))
    return out.makeImage()!
}

func pngData(_ image: CGImage) -> Data {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(
        data, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("创建 PNG 编码器失败")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("PNG 编码失败") }
    return data as Data
}

func appendU32LE(_ buf: inout Data, _ v: UInt32) {
    var x = v.littleEndian
    withUnsafeBytes(of: &x) { buf.append(contentsOf: $0) }
}

func appendU32BE(_ buf: inout Data, _ v: UInt32) {
    var x = v.bigEndian
    withUnsafeBytes(of: &x) { buf.append(contentsOf: $0) }
}

/// 写 Windows 多尺寸 ICO 容器（每项为 PNG 数据，与 PIL 的输出格式一致）。
func writeICO(to path: URL, master: CGImage, sizes: [Int]) {
    let images: [(Int, Data)] = sizes.map { px in
        let img = px == master.width ? master : scaleImage(master, to: px)
        return (px, pngData(img))
    }
    var out = Data()
    out.append(contentsOf: [0, 0, 1, 0]) // reserved=0, type=1（ICON）
    let count = UInt16(images.count)
    out.append(UInt8(count & 0xff))
    out.append(UInt8(count >> 8))
    var offset = 6 + 16 * images.count
    for (px, data) in images {
        let dim: UInt8 = px >= 256 ? 0 : UInt8(px)
        out.append(dim)          // width
        out.append(dim)          // height
        out.append(0)            // colorCount
        out.append(0)            // reserved
        out.append(contentsOf: [0, 0]) // planes
        out.append(contentsOf: [32, 0]) // bitCount = 32
        appendU32LE(&out, UInt32(data.count))
        appendU32LE(&out, UInt32(offset))
        offset += data.count
    }
    for (_, data) in images { out.append(data) }
    do { try out.write(to: path) } catch { fatalError("写入 ICO 失败: \(path) \(error)") }
}

/// 写 macOS .icns（ICNS 容器 + PNG 编码的多种尺寸）。
func writeICNS(to path: URL, master: CGImage) {
    let entries: [(code: String, px: Int)] = [
        ("icp4", 16), ("icp5", 32), ("ic11", 32), ("ic12", 64),
        ("ic07", 128), ("ic08", 256), ("ic13", 256), ("ic09", 512),
        ("ic14", 512), ("ic10", 1024),
    ]
    var blocks = Data()
    for (code, px) in entries {
        let payload = pngData(scaleImage(master, to: px))
        blocks.append(contentsOf: Array(code.utf8))
        appendU32BE(&blocks, UInt32(payload.count + 8))
        blocks.append(payload)
    }
    var out = Data()
    out.append(contentsOf: Array("icns".utf8))
    appendU32BE(&out, UInt32(blocks.count + 8))
    out.append(blocks)
    do { try out.write(to: path) } catch { fatalError("写入 ICNS 失败: \(path) \(error)") }
}

func writePNG(_ image: CGImage, to path: URL) {
    do { try pngData(image).write(to: path) } catch { fatalError("写入 PNG 失败: \(path) \(error)") }
}

func main() {
    let fm = FileManager.default
    do {
        try fm.createDirectory(at: PNG_DIR, withIntermediateDirectories: true)
        try fm.createDirectory(at: ICO_DIR, withIntermediateDirectories: true)
    } catch {
        fatalError("创建输出目录失败: \(error)")
    }

    for icon in ICONS {
        let pngPath = PNG_DIR.appendingPathComponent("\(icon.id).png")
        let icoPath = ICO_DIR.appendingPathComponent("\(icon.id).ico")
        // Dock / Finder / 设置预览：白底圆角方块 + 彩色符号本体
        writePNG(render(size: Int(CANVAS), shape: icon.shape, colorHex: icon.color), to: pngPath)
        // 菜单栏图标：透明底白色符号（mac 端作 template 图，系统按 alpha 染成黑白）
        writePNG(render(size: 256, shape: icon.shape, colorHex: icon.color, glyph: true),
                 to: PNG_DIR.appendingPathComponent("\(icon.id)-glyph.png"))
        // 设置页预览用白底圆角方块彩色 PNG
        writePNG(render(size: 256, shape: icon.shape, colorHex: icon.color),
                 to: ICO_DIR.appendingPathComponent("\(icon.id).png"))
        // ICO 供 Windows 任务栏 / 标题栏 / Alt-Tab 使用：白底圆角方块彩色符号
        let master = render(size: 256, shape: icon.shape, colorHex: icon.color)
        writeICO(to: icoPath, master: master, sizes: [16, 32, 48, 64, 128, 256])
        // 托盘 ICO：透明底彩色符号，不加白底（与 mac 菜单栏同口径保持透明底原样；
        // 不用白色 glyph，Windows 托盘不按 template 染色）
        let trayMaster = render(size: 256, shape: icon.shape, colorHex: icon.color, plate: false)
        writeICO(to: ICO_DIR.appendingPathComponent("\(icon.id)-tray.ico"),
                 master: trayMaster, sizes: [16, 32, 48, 64, 128, 256])
        print("生成 \(icon.id): \(pngPath.lastPathComponent), \(icoPath.lastPathComponent)")
    }

    // 双端候选清单（id|标题|形状|颜色）供两端代码核对
    let manifest = PNG_DIR.appendingPathComponent("manifest.txt")
    let manifestText = ICONS.map { "\($0.id)|\($0.title)|\($0.shape)|\($0.color)" }
        .joined(separator: "\n") + "\n"
    do { try manifestText.write(to: manifest, atomically: true, encoding: .utf8) }
    catch { fatalError("写入清单失败: \(error)") }

    // 静态应用图标：两端各一份，与默认候选（DEFAULT_ID）同一张图
    guard let def = ICONS.first(where: { $0.id == DEFAULT_ID }) else {
        fatalError("找不到默认图标 \(DEFAULT_ID)")
    }
    writeICNS(to: ROOT.appendingPathComponent("mac-swift/Resources/AppIcon.icns"),
              master: render(size: Int(CANVAS), shape: def.shape, colorHex: def.color))
    // Windows 的 exe 图标：csproj 的 ApplicationIcon 指向它
    let appMaster = render(size: 256, shape: def.shape, colorHex: def.color)
    writeICO(to: ROOT.appendingPathComponent("windows-winui/Assets/app.ico"),
             master: appMaster, sizes: [16, 32, 48, 64, 128, 256])
    print("共 \(ICONS.count) 枚，清单: \(manifest.path)")
}

main()
