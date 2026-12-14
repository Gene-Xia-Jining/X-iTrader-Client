#!/usr/bin/env python3
"""生成 20 枚自绘应用图标：mac PNG（1024²）+ Windows 多尺寸 ICO。

图标为「深色圆角底 + 主题亮色具象交易图形」，全部由基础图元绘制，不使用任何
字体或 SF Symbol 字形，规避 Apple 对 SF Symbol 作为应用图标的授权限制。

生成物直接提交进仓库，运行时不依赖 Pillow：
    shell/Resources/AppIcons/<id>.png          mac 壳从 Bundle.main 的 Resources 加载
    shell-windows/Assets/app-icons/<id>.ico    Win 壳 AppWindow.SetIcon / 托盘加载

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
# 图形框：逻辑 0-100 映射到该正方形。占画布 73%，比早期版本（50%）留白少，
# 图形在 Dock/Finder 里更饱满；底板内边仍有安全距，不贴边溢出。
GF_X, GF_Y, GF_SIZE = 140, 140, 744
LW = 7                                # 逻辑线宽

# (id, 双端一致的标题, 形状, 主色) —— 全部为具象交易/财经图形，与上一版抽象几何完全不同
ICONS = [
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
    ("lighthouse", "灯塔", "lighthouse", GOLD),
]

# 默认图标（两端 fallback）：K线，最能代表交易应用
DEFAULT_ID = "lighthouse"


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

    dark = shade(color, 0.55)
    if shape == "candlestick":
        # 交易蜡烛台：三根蜡烛 + 上下影线 + 坐标轴
        d.line(plist([(10, 20), (10, 84), (92, 84)]), fill=dark, width=max(1, w - 2))
        for cx, top, bot, up in ((30, 34, 66, True), (52, 24, 58, False), (74, 40, 72, True)):
            d.line(plist([(cx, top - 8), (cx, bot + 8)]), fill=dark, width=w)
            c = color if up else shade(color, 0.8)
            d.rounded_rectangle(box_of(cx - 9, top, cx + 9, bot),
                                radius=int(3 / 100 * gf_size * scale), fill=c)
    elif shape == "coins":
        # 金币堆：三摞错落的硬币
        for cx, cy, r in ((34, 68, 13), (66, 68, 13), (50, 44, 14)):
            d.ellipse(box_of(cx - r, cy - r // 2, cx + r, cy + r // 2), fill=dark)
            d.ellipse(box_of(cx - r, cy - r // 2 - 4, cx + r, cy + r // 2 - 4),
                      outline=color, width=w, fill=color)
            d.line(plist([(cx - 4, cy - 6), (cx + 4, cy - 6)]), fill=dark, width=max(1, w - 3))
    elif shape == "balance":
        # 天平：立柱 + 底座 + 横梁 + 两侧吊盘（盘用开口梯形，不是半圆）
        d.line(plist([(50, 16), (50, 76)]), fill=color, width=w)
        d.polygon(plist([(50, 12), (44, 22), (56, 22)]), fill=color)
        d.line(plist([(24, 76), (76, 76)]), fill=color, width=w)
        d.line(plist([(18, 30), (82, 30)]), fill=color, width=w)
        for cx in (18, 82):
            # 吊线
            d.line(plist([(cx, 30), (cx, 50)]), fill=dark, width=max(1, w - 2))
            # 盘：上宽下窄的浅碗
            d.line(plist([(cx - 15, 58), (cx + 15, 58)]), fill=color, width=w)
            d.line(plist([(cx - 15, 58), (cx - 9, 66)]), fill=color, width=w)
            d.line(plist([(cx + 15, 58), (cx + 9, 66)]), fill=color, width=w)
            d.line(plist([(cx - 9, 66), (cx + 9, 66)]), fill=color, width=w)
    elif shape == "moneybag":
        # 钱袋：圆润袋身 + 收口褶皱 + 中间大大的 ¥ 符号
        d.polygon(plist([(38, 28), (62, 28), (58, 20), (42, 20)]), fill=dark)
        d.ellipse(box_of(18, 32, 82, 90), fill=color)
        # 袋口收褶
        d.polygon(plist([(32, 32), (68, 32), (58, 44), (50, 40), (42, 44)]), fill=shade(color, 1.12))
        d.line(plist([(36, 30), (64, 30)]), fill=dark, width=w)
        # ¥ 符号：两撇 + 竖 + 两横
        d.line(plist([(42, 54), (50, 64)]), fill=dark, width=w)
        d.line(plist([(58, 54), (50, 64)]), fill=dark, width=w)
        d.line(plist([(50, 64), (50, 78)]), fill=dark, width=w)
        d.line(plist([(43, 68), (57, 68)]), fill=dark, width=max(1, w - 2))
        d.line(plist([(43, 73), (57, 73)]), fill=dark, width=max(1, w - 2))
    elif shape == "rocket":
        # 火箭：饱满箭体 + 三角尾翼 + 圆形舷窗 + 尾焰
        # 箭体（上尖下宽）
        d.polygon(plist([(50, 8), (62, 30), (62, 66), (38, 66), (38, 30)]), fill=color)
        # 尖头高光
        d.polygon(plist([(50, 8), (56, 26), (44, 26)]), fill=shade(color, 1.25))
        # 两侧尾翼
        d.polygon(plist([(38, 52), (24, 74), (38, 68)]), fill=dark)
        d.polygon(plist([(62, 52), (76, 74), (62, 68)]), fill=dark)
        # 舷窗
        d.ellipse(box_of(43, 30, 57, 44), fill=dark)
        d.ellipse(box_of(46, 33, 54, 41), fill=shade(color, 1.3))
        # 尾焰
        d.polygon(plist([(42, 68), (50, 92), (58, 68)]), fill=shade(color, 1.15))
        d.polygon(plist([(46, 68), (50, 82), (54, 68)]), fill=shade(color, 1.45))
    elif shape == "calculator":
        # 计算器：机身 + 屏幕 + 按键
        d.rounded_rectangle(box_of(22, 10, 78, 90), radius=int(6 / 100 * gf_size * scale),
                            fill=color)
        d.rounded_rectangle(box_of(30, 18, 70, 38), radius=int(2 / 100 * gf_size * scale),
                            fill=dark)
        for y in (48, 62, 76):
            for x in (32, 50, 68):
                d.ellipse(box_of(x - 5, y - 5, x + 5, y + 5), fill=dark)
    elif shape == "ledger":
        # 账簿：实心封面 + 左侧装订脊 + 内部横线（不再用封面外的线圈，避免锯齿感）
        d.rounded_rectangle(box_of(22, 12, 78, 88), radius=int(5 / 100 * gf_size * scale),
                            fill=color)
        # 装订脊（左边缘一条深色竖条）
        d.rounded_rectangle(box_of(22, 12, 34, 88), radius=int(5 / 100 * gf_size * scale),
                            fill=dark)
        # 内部横线（深色，模拟账目行）
        for y in (34, 48, 62, 76):
            d.line(plist([(42, y), (70, y)]), fill=dark, width=max(1, w - 2))
    elif shape == "passbook":
        # 存折：小册子 + 数字行 + 书签带
        d.rounded_rectangle(box_of(20, 14, 80, 86), radius=int(5 / 100 * gf_size * scale),
                            fill=color)
        d.rectangle(box_of(20, 14, 80, 34), fill=dark)
        d.polygon(plist([(60, 14), (72, 14), (72, 50), (66, 44), (60, 50)]), fill=shade(color, 1.15))
        for y in (46, 60, 74):
            d.line(plist([(30, y), (54, y)]), fill=dark, width=max(1, w - 2))
    elif shape == "trophy":
        # 奖杯：杯身（上宽下窄）+ 两侧耳环 + 杯脚 + 底座
        d.polygon(plist([(30, 18), (70, 18), (62, 52), (50, 58), (38, 52)]), fill=color)
        # 两侧耳（小圆环）
        d.ellipse(box_of(18, 22, 34, 42), outline=color, width=w)
        d.ellipse(box_of(66, 22, 82, 42), outline=color, width=w)
        # 杯脚
        d.line(plist([(50, 56), (50, 72)]), fill=color, width=w + 1)
        d.polygon(plist([(42, 72), (58, 72), (64, 82), (36, 82)]), fill=color)
        d.line(plist([(32, 84), (68, 84)]), fill=color, width=w)
    elif shape == "key":
        # 密钥：圆环 + 杆 + 齿
        d.ellipse(box_of(18, 30, 50, 62), outline=color, width=w)
        d.ellipse(box_of(29, 41, 39, 51), fill=color)
        d.line(plist([(50, 46), (86, 46)]), fill=color, width=w)
        d.line(plist([(76, 46), (76, 58)]), fill=color, width=w)
        d.line(plist([(66, 46), (66, 56)]), fill=color, width=w)
    elif shape == "bulb":
        # 灯泡：球泡 + 灯丝 + 灯座
        d.ellipse(box_of(24, 12, 76, 62), outline=color, width=w)
        d.line(plist([(40, 58), (40, 68)]), fill=color, width=w)
        d.line(plist([(60, 58), (60, 68)]), fill=color, width=w)
        d.line(plist([(40, 68), (60, 68)]), fill=color, width=w)
        d.line(plist([(43, 76), (57, 76)]), fill=color, width=w)
        d.polygon(plist([(38, 44), (46, 54), (54, 40), (62, 52)]), fill=dark)
    elif shape == "hourglass":
        # 沙漏：外框 + 沙子
        d.line(plist([(26, 12), (74, 12)]), fill=color, width=w)
        d.line(plist([(26, 88), (74, 88)]), fill=color, width=w)
        d.line(plist([(32, 12), (32, 30), (50, 50), (68, 30), (68, 12)]), fill=color, width=w)
        d.line(plist([(32, 88), (32, 70), (50, 50), (68, 70), (68, 88)]), fill=color, width=w)
        d.polygon(plist([(38, 66), (62, 66), (50, 50)]), fill=dark)
        d.polygon(plist([(38, 28), (62, 28), (50, 42)]), fill=color)
    elif shape == "calendar":
        # 日历：翻页 + 装订环 + 日期格
        d.rounded_rectangle(box_of(18, 22, 82, 88), radius=int(5 / 100 * gf_size * scale),
                            outline=color, width=w)
        d.line(plist([(18, 38), (82, 38)]), fill=color, width=w)
        for x in (34, 66):
            d.line(plist([(x, 14), (x, 28)]), fill=color, width=w)
        for y in (52, 68):
            for x in (34, 50, 66):
                d.rectangle(box_of(x - 5, y - 5, x + 5, y + 5), outline=dark, width=max(1, w - 3))
    elif shape == "chartboard":
        # 图表板：画板边框 + 上升折线 + 柱
        d.rounded_rectangle(box_of(14, 14, 86, 86), radius=int(5 / 100 * gf_size * scale),
                            outline=color, width=w)
        for x in (30, 46, 62):
            d.rectangle(box_of(x - 5, 62, x + 5, 74), fill=dark)
        d.line(plist([(24, 56), (40, 44), (54, 50), (76, 26)]), fill=color, width=w, joint="curve")
        d.polygon(plist([(76, 22), (68, 26), (74, 34)]), fill=color)
    elif shape == "creditcard":
        # 银行卡：卡身 + 磁条 + 芯片
        d.rounded_rectangle(box_of(10, 28, 90, 72), radius=int(7 / 100 * gf_size * scale),
                            fill=color)
        d.rectangle(box_of(10, 40, 90, 50), fill=dark)
        d.rounded_rectangle(box_of(20, 56, 38, 66), radius=int(2 / 100 * gf_size * scale),
                            fill=dark)
        d.line(plist([(50, 61), (76, 61)]), fill=dark, width=max(1, w - 3))
    elif shape == "vault":
        # 保险箱：箱体 + 圆形转盘 + 把手
        d.rounded_rectangle(box_of(14, 16, 86, 86), radius=int(6 / 100 * gf_size * scale),
                            outline=color, width=w)
        d.ellipse(box_of(32, 32, 68, 68), outline=color, width=w)
        d.ellipse(box_of(44, 44, 56, 56), fill=color)
        d.line(plist([(50, 32), (50, 44)]), fill=color, width=w)
        d.line(plist([(74, 48), (82, 48), (82, 64), (74, 64)]), fill=color, width=w)
    elif shape == "gavel":
        # 锤子：槌头 + 手柄
        d.polygon(plist([(20, 34), (34, 22), (66, 30), (66, 46), (34, 46)]), fill=color)
        d.line(plist([(46, 44), (78, 82)]), fill=dark, width=w + 2)
        d.line(plist([(20, 34), (66, 34)]), fill=dark, width=max(1, w - 3))
    elif shape == "telescope":
        # 望远镜：斜筒 + 支架
        d.polygon(plist([(16, 60), (24, 40), (78, 22), (84, 34), (30, 68)]), fill=color)
        d.line(plist([(36, 62), (36, 84)]), fill=dark, width=w)
        d.line(plist([(52, 56), (52, 84)]), fill=dark, width=w)
        d.line(plist([(30, 84), (58, 84)]), fill=dark, width=w)
        d.line(plist([(24, 44), (32, 48)]), fill=dark, width=max(1, w - 3))
    elif shape == "anchor":
        # 锚：顶环 + 竖杆 + 横杆 + 双爪
        d.ellipse(box_of(44, 12, 56, 24), outline=color, width=w)
        d.line(plist([(50, 24), (50, 82)]), fill=color, width=w)
        d.line(plist([(30, 40), (70, 40)]), fill=color, width=w)
        d.arc(box_of(20, 52, 80, 92), start=0, end=180, fill=color, width=w)
        d.polygon(plist([(20, 64), (14, 76), (28, 74)]), fill=color)
        d.polygon(plist([(80, 64), (86, 76), (72, 74)]), fill=color)
    elif shape == "lighthouse":
        # 灯塔（写实向）：收腰塔身 + 红白横纹 + 玻璃灯室 + 锥形屋顶 + 双侧光束 + 礁石基座
        # 基座礁石
        d.ellipse(box_of(22, 80, 78, 96), fill=dark)
        # 塔身：从底向上收窄的圆锥段（加宽，让主体在小尺寸下更醒目）
        body = [(32, 32), (68, 32), (76, 84), (24, 84)]
        d.polygon(plist(body), fill=color)
        # 横纹：两道浅色环（红白涂装里的白带），在深金塔身上对比明显
        for y0, y1 in ((45, 55), (66, 76)):
            t0 = (y0 - 32) / 52
            t1 = (y1 - 32) / 52
            l0 = 32 - 8 * t0; r0 = 68 + 8 * t0
            l1 = 32 - 8 * t1; r1 = 68 + 8 * t1
            d.polygon(plist([(l0, y0), (r0, y0), (r1, y1), (l1, y1)]), fill="#FFF4D6")
        # 塔身左侧受光高光
        d.polygon(plist([(32, 32), (41, 32), (36, 84), (24, 84)]),
                  fill=shade(color, 1.18))
        # 灯室外挑的平台（比塔身顶部更宽，形成挑檐）
        d.polygon(plist([(28, 32), (72, 32), (66, 29), (34, 29)]), fill=shade(color, 0.8))
        # 灯室：梯形外框 + 明亮玻璃
        d.polygon(plist([(37, 29), (63, 29), (61, 19), (39, 19)]), fill=shade(color, 0.85))
        d.polygon(plist([(41, 28), (59, 28), (58, 21), (42, 21)]), fill="#FFF7C2")
        # 锥形屋顶 + 塔尖
        d.polygon(plist([(35, 19), (65, 19), (50, 9)]), fill=dark)
        d.line(plist([(50, 9), (50, 5)]), fill=dark, width=max(1, w - 1))
        # 双侧光束：从灯室两侧射出，不遮住灯室本身
        glow = shade(color, 1.42)
        d.polygon(plist([(62, 23), (95, 17), (95, 31), (62, 27)]), fill=glow)
        d.polygon(plist([(38, 23), (5, 17), (5, 31), (38, 27)]), fill=glow)
    else:
        raise ValueError(f"未知形状: {shape}")

    # 菜单栏/托盘用的无底板 glyph：按 alpha 包围盒裁掉空白后等比放大填满画布。
    # 否则竖长图形（灯塔、火箭、沙漏）在正方形画布里宽度只占三成，渲染到 18pt
    # 菜单栏后可见宽度只剩 5~6pt，明显偏小。带底板的版本保持原始构图不动。
    if not plate:
        img = fit_to_canvas(img, ratio=0.86)
    return img


def fit_to_canvas(img: Image.Image, ratio: float = 0.86) -> Image.Image:
    """把图形按实际绘制范围裁切后等比缩放居中（四周留 (1-ratio)/2 边距）。"""
    bbox = img.getbbox()
    if not bbox:
        return img
    cropped = img.crop(bbox)
    size = img.width
    longest = max(cropped.width, cropped.height)
    target = int(size * ratio)
    scale = target / longest
    new_size = (max(1, int(cropped.width * scale)), max(1, int(cropped.height * scale)))
    resized = cropped.resize(new_size, Image.LANCZOS)
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    canvas.paste(resized, ((size - resized.width) // 2, (size - resized.height) // 2))
    return canvas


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

    # 静态应用图标：两端各一份，与默认候选（DEFAULT_ID）同一张图，Finder / 启动台 /
    # 资源管理器里的 App 图标不再空白。运行时切换只改 Dock/任务栏，不改磁盘图标。
    default = next(row for row in ICONS if row[0] == DEFAULT_ID)
    write_icns(ROOT / "shell" / "Resources" / "AppIcon.icns",
               render(CANVAS, default[2], default[3]))
    # Windows 的 exe 图标：csproj 的 ApplicationIcon 指向它
    render(256, default[2], default[3], plate=True).save(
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
