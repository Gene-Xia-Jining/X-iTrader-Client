#!/usr/bin/env python3
"""生成 20 枚自绘几何应用图标：mac PNG（1024²）+ Windows 多尺寸 ICO。

图标为「深色圆角底 + 主题亮色几何符号」，全部由基础图元绘制，不使用任何
字体或 SF Symbol 字形，规避 Apple 对 SF Symbol 作为应用图标的授权限制。

生成物直接提交进仓库，运行时不依赖 Pillow：
    assets/app-icons/<id>.png          mac 壳从 Bundle.main 的 Resources 加载
    shell-windows/Assets/app-icons/<id>.ico   Win 壳 AppWindow.SetIcon / 托盘加载

用法：./.venv/bin/python specs/generate_app_icons.py
"""
from __future__ import annotations

import io
import math
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
# mac 壳：PNG 作为普通资源由 build.sh 拷进 Contents/Resources/AppIcons，
# 运行时用 Bundle.main 加载（不走 SPM 资源，免去 Bundle.module 与包体拷贝的耦合）
PNG_DIR = ROOT / "shell" / "Resources" / "AppIcons"
# Win 壳：多尺寸 ICO 作为 Content 随 dotnet publish 进产物
ICO_DIR = ROOT / "shell-windows" / "Assets" / "app-icons"

# 主题亮色：对齐 Theme.swift / ThemeTokens.cs 的深色档取值
BLUE = "#5B8DEF"
GREEN = "#2ECC71"
ORANGE = "#F0913C"
PURPLE = "#A78BFA"
GOLD = "#F5C044"
CYAN = "#22B8CF"
INDIGO = "#818CF8"
GRAY = "#94A3B8"
BG = "#20242C"       # 圆角底板
BG_LIGHT = "#2A303B"

CANVAS = 1024
BG_BOX = (48, 48, 976, 976)
BG_RADIUS = 224
GF_X, GF_Y, GF_SIZE = 256, 256, 512  # 图形框：逻辑 0-100 映射到该正方形
LW = 7                                # 逻辑线宽

# (id, 双端一致的标题, 形状, 主色)
ICONS = [
    ("trend-up", "上升", "trend_up", BLUE),
    ("bars", "柱状", "bars", GREEN),
    ("bolt", "闪电", "bolt", ORANGE),
    ("target", "靶心", "target", PURPLE),
    ("gear", "齿轮", "gear", GOLD),
    ("eye", "洞察", "eye", CYAN),
    ("swap", "切换", "swap", INDIGO),
    ("clock", "时钟", "clock", GRAY),
    ("gauge", "仪表", "gauge", BLUE),
    ("arrow-up", "上行", "arrow_up", GREEN),
    ("candles", "K线", "candles", ORANGE),
    ("pie", "占比", "pie", PURPLE),
    ("wave", "波动", "wave", GOLD),
    ("shield", "稳健", "shield", CYAN),
    ("star", "精选", "star", INDIGO),
    ("doc", "文档", "doc", GRAY),
    ("network", "连接", "network", BLUE),
    ("layers", "层级", "layers", GREEN),
    ("compass", "导航", "compass", ORANGE),
    ("cube", "模块", "cube", PURPLE),
]


def shade(hex_color: str, factor: float) -> str:
    r = int(hex_color[1:3], 16)
    g = int(hex_color[3:5], 16)
    b = int(hex_color[5:7], 16)
    return "#%02X%02X%02X" % (
        min(255, int(r * factor)), min(255, int(g * factor)), min(255, int(b * factor))
    )


def render(size: int, shape: str, color: str, plate: bool = True) -> Image.Image:
    """按目标尺寸渲染单枚图标（RGBA）。

    plate=True：深色圆角底 + 彩色符号，用于 Dock / 任务栏大图标；
    plate=False：透明底 + 白色符号，用于 mac 菜单栏（作为 template 图按 alpha
    自动染成黑白）与 Windows 托盘（小尺寸下深底方块太笨重）。
    """
    scale = size / CANVAS
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)

    if plate:
        # 圆角底板：略带渐变的双色停靠，靠一条高光边增加立体感
        box = tuple(int(v * scale) for v in BG_BOX)
        d.rounded_rectangle(box, radius=int(BG_RADIUS * scale), fill=BG)
        inner = tuple(int(v * scale) for v in (72, 72, 952, 952))
        d.rounded_rectangle(inner, radius=int((BG_RADIUS - 24) * scale), fill=BG_LIGHT,
                            outline=shade(BG_LIGHT, 1.35), width=max(1, int(2 * scale)))
        gf_x, gf_y, gf_size = GF_X, GF_Y, GF_SIZE
        hole_color = BG_LIGHT
    else:
        # 无底板时符号占满画布（四周留 1/8 安全边距），16px 菜单栏里也够大
        color = "#FFFFFF"
        gf_x, gf_y, gf_size = 128, 128, 768
        hole_color = (0, 0, 0, 0)
    
    def p(x: float, y: float) -> tuple[int, int]:
        return (int((gf_x + x / 100 * gf_size) * scale),
                int((gf_y + y / 100 * gf_size) * scale))

    def plist(coords) -> list[tuple[int, int]]:
        return [p(x, y) for x, y in coords]

    def box_of(x1, y1, x2, y2):
        a = p(x1, y1)
        b = p(x2, y2)
        return (a[0], a[1], b[0], b[1])

    w = max(1, int(LW / 100 * gf_size * scale))

    if shape == "trend_up":
        d.line(plist([(12, 72), (34, 54), (52, 62), (86, 20)]), fill=color, width=w,
               joint="curve")
        d.polygon(plist([(88, 12), (68, 18), (82, 32)]), fill=color)
    elif shape == "bars":
        for x1, y1, x2 in ((16, 48, 30), (43, 28, 57), (70, 40, 84)):
            d.rounded_rectangle(box_of(x1, y1, x2, 82), radius=int(4 / 100 * gf_size * scale),
                                fill=color)
        d.line(plist([(10, 84), (90, 84)]), fill=shade(color, 0.7), width=max(1, w - 2))
    elif shape == "bolt":
        d.polygon(plist([(54, 8), (24, 54), (46, 54), (38, 92), (78, 42), (54, 42)]),
                  fill=color)
    elif shape == "target":
        d.ellipse(box_of(14, 14, 86, 86), outline=color, width=w)
        d.ellipse(box_of(30, 30, 70, 70), outline=color, width=w)
        d.ellipse(box_of(44, 44, 56, 56), fill=color)
    elif shape == "gear":
        for i in range(8):
            a = i * math.pi / 4
            cx, cy = 50 + 33 * math.cos(a), 50 + 33 * math.sin(a)
            corners = []
            for dx, dy in ((-8, -8), (8, -8), (8, 8), (-8, 8)):
                corners.append((cx + dx * math.cos(a) - dy * math.sin(a),
                                cy + dx * math.sin(a) + dy * math.cos(a)))
            d.polygon(plist(corners), fill=color)
        d.ellipse(box_of(22, 22, 78, 78), fill=color)
        d.ellipse(box_of(38, 38, 62, 62), fill=hole_color)
    elif shape == "eye":
        outline = []
        for i in range(25):
            t = math.pi * i / 24
            outline.append((50 - 40 * math.cos(t), 50 - 26 * math.sin(t)))
        for i in range(25):
            t = math.pi * i / 24
            outline.append((50 + 40 * math.cos(t), 50 + 26 * math.sin(t)))
        d.line(plist(outline + [outline[0]]), fill=color, width=w, joint="curve")
        d.ellipse(box_of(40, 40, 60, 60), fill=color)
    elif shape == "swap":
        d.line(plist([(32, 26), (32, 74)]), fill=color, width=w)
        d.polygon(plist([(32, 16), (22, 32), (42, 32)]), fill=color)
        d.line(plist([(68, 74), (68, 26)]), fill=color, width=w)
        d.polygon(plist([(68, 84), (58, 68), (78, 68)]), fill=color)
    elif shape == "clock":
        d.ellipse(box_of(14, 14, 86, 86), outline=color, width=w)
        d.line(plist([(50, 50), (50, 28)]), fill=color, width=w)
        d.line(plist([(50, 50), (68, 58)]), fill=color, width=w)
        d.ellipse(box_of(47, 47, 53, 53), fill=color)
    elif shape == "gauge":
        d.arc(box_of(12, 16, 88, 92), start=180, end=360, fill=color, width=w)
        d.line(plist([(50, 58), (74, 34)]), fill=color, width=w)
        d.ellipse(box_of(45, 53, 55, 63), fill=color)
        d.line(plist([(10, 58), (20, 58)]), fill=shade(color, 0.7), width=w)
        d.line(plist([(80, 58), (90, 58)]), fill=shade(color, 0.7), width=w)
    elif shape == "arrow_up":
        d.ellipse(box_of(12, 12, 88, 88), outline=color, width=w)
        d.line(plist([(50, 70), (50, 32)]), fill=color, width=w)
        d.polygon(plist([(50, 22), (36, 40), (64, 40)]), fill=color)
    elif shape == "candles":
        for cx, top, bot, up in ((28, 30, 70, True), (50, 22, 62, False), (72, 40, 76, True)):
            d.line(plist([(cx, top - 8), (cx, bot + 8)]), fill=shade(color, 0.8), width=w)
            c = color if up else shade(color, 0.75)
            d.rounded_rectangle(box_of(cx - 10, top, cx + 10, bot),
                                radius=int(3 / 100 * gf_size * scale), fill=c)
    elif shape == "pie":
        d.pieslice(box_of(14, 14, 86, 86), start=-90, end=170, fill=color)
        d.pieslice(box_of(14, 14, 86, 86), start=170, end=270, fill=shade(color, 0.6))
    elif shape == "wave":
        pts = [(10 + i * 3, 50 - 26 * math.sin(i * 0.42)) for i in range(27)]
        d.line(plist(pts), fill=color, width=w, joint="curve")
    elif shape == "shield":
        d.polygon(plist([(50, 8), (88, 22), (84, 60), (50, 92), (16, 60), (12, 22)]),
                  outline=color, width=w)
        d.line(plist([(50, 26), (50, 62)]), fill=color, width=w)
        d.polygon(plist([(50, 68), (40, 58), (60, 58)]), fill=color)
    elif shape == "star":
        pts = []
        for i in range(10):
            a = -math.pi / 2 + i * math.pi / 5
            r = 42 if i % 2 == 0 else 18
            pts.append((50 + r * math.cos(a), 50 + r * math.sin(a)))
        d.polygon(plist(pts), fill=color)
    elif shape == "doc":
        d.rounded_rectangle(box_of(22, 10, 78, 90), radius=int(5 / 100 * gf_size * scale),
                            outline=color, width=w)
        for y in (34, 50, 66):
            d.line(plist([(34, y), (66, y)]), fill=color, width=max(1, w - 2))
    elif shape == "network":
        nodes = [(50, 14), (16, 76), (84, 76), (50, 52)]
        for x, y in nodes[:3]:
            d.line(plist([(50, 52), (x, y)]), fill=shade(color, 0.7), width=max(1, w - 2))
        for x, y in nodes:
            r = 11 if (x, y) == (50, 52) else 8
            d.ellipse(box_of(x - r, y - r, x + r, y + r), fill=color)
    elif shape == "layers":
        for off in (0, 16, 32):
            d.polygon(plist([(50, 16 + off), (88, 36 + off), (50, 56 + off), (12, 36 + off)]),
                      outline=color, width=w)
    elif shape == "compass":
        d.ellipse(box_of(12, 12, 88, 88), outline=color, width=w)
        d.polygon(plist([(50, 20), (60, 50), (50, 44), (40, 50)]), fill=color)
        d.polygon(plist([(50, 80), (60, 50), (50, 56), (40, 50)]), fill=shade(color, 0.55))
    elif shape == "cube":
        top = [(50, 10), (88, 30), (50, 50), (12, 30)]
        left = [(12, 30), (50, 50), (50, 88), (12, 68)]
        right = [(88, 30), (50, 50), (50, 88), (88, 68)]
        d.polygon(plist(top), fill=shade(color, 1.15))
        d.polygon(plist(left), fill=shade(color, 0.7))
        d.polygon(plist(right), fill=shade(color, 0.9))
        d.line(plist(top + [top[0]]), fill=color, width=max(1, w - 3), joint="curve")
    else:
        raise ValueError(f"未知形状: {shape}")

    return img


def main() -> None:
    PNG_DIR.mkdir(parents=True, exist_ok=True)
    ICO_DIR.mkdir(parents=True, exist_ok=True)
    for icon_id, _title, shape, color in ICONS:
        png_path = PNG_DIR / f"{icon_id}.png"
        ico_path = ICO_DIR / f"{icon_id}.ico"
        # Dock / 任务栏大图标：深底圆角 + 彩色符号
        render(CANVAS, shape, color).save(png_path, optimize=True)
        # 菜单栏图标：无底板透明版（mac 端作 template 图，系统按 alpha 染成黑白）
        render(256, shape, color, plate=False).save(
            PNG_DIR / f"{icon_id}-glyph.png", optimize=True
        )
        # 设置页预览用带底板的 PNG（Windows 侧 Image 控件加载 PNG 比 ICO 稳妥），
        # mac / Windows 共用同一套视觉
        render(256, shape, color).save(ICO_DIR / f"{icon_id}.png", optimize=True)
        # ICO 内含多尺寸：任务栏取 16/32、Alt-Tab 取 48/256。Windows 托盘与任务栏
        # 共用同一个 .ico，深底方块在 16px 下过重，故用无底板透明版
        master = render(256, shape, color, plate=False)
        master.save(ico_path, format="ICO",
                    sizes=[(16, 16), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
        print(f"生成 {icon_id}: {png_path.name}, {ico_path.name}")

    # 双端候选清单（id|标题|形状|颜色）供两端代码核对
    manifest = PNG_DIR / "manifest.txt"
    manifest.write_text(
        "\n".join("|".join(row) for row in ICONS) + "\n", encoding="utf-8"
    )

    # 静态应用图标：两端各一份，与默认候选（gauge）同一张图，Finder / 启动台 /
    # 资源管理器里的 App 图标不再空白。运行时切换只改 Dock/任务栏，不改磁盘图标。
    write_icns(ROOT / "shell" / "Resources" / "AppIcon.icns",
               render(CANVAS, "gauge", GRAY))
    # Windows 的 exe 图标：csproj 的 ApplicationIcon 指向它
    render(256, "gauge", GRAY, plate=True).save(
        ROOT / "shell-windows" / "Assets" / "app.ico", format="ICO",
        sizes=[(16, 16), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
    print(f"共 {len(ICONS)} 枚，清单: {manifest}")


def write_icns(path: Path, master: Image.Image) -> None:
    """把 1024² 主图写成 macOS .icns（ICNS 容器 + PNG 编码的多种尺寸）。

    ICNS 支持的尺寸/类型码：ic07=128、ic08=256、ic09=512、ic10=1024、
    ic11=32(@2x of 16)、ic12=64、ic13=256、ic14=512、icp4=16、icp5=32。
    每个块是 4 字节类型 + 4 字节大端长度（含头）+ PNG 数据。
    """
    import struct

    entries = [
        (b"icp4", 16), (b"icp5", 32), (b"ic11", 32), (b"ic12", 64),
        (b"ic07", 128), (b"ic08", 256), (b"ic13", 256), (b"ic09", 512),
        (b"ic14", 512), (b"ic10", 1024),
    ]
    blocks = bytearray()
    for code, px in entries:
        buf = io.BytesIO()
        master.resize((px, px), Image.LANCZOS).save(buf, format="PNG")
        payload = buf.getvalue()
        blocks += code + struct.pack(">I", len(payload) + 8) + payload
    # ICNS 容器：'icns' + 总长度（含 8 字节头）+ 各图标块
    path.write_bytes(b"icns" + struct.pack(">I", len(blocks) + 8) + bytes(blocks))
    print(f"生成 icns: {path}")


if __name__ == "__main__":
    main()
