using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace XTrader.Shell.Theme;

/// <summary>
/// 设计令牌（对应 mac 壳的 Theme.swift：照搬 X-iTrader-Server 的 HUD 明暗两套）。
///
/// 浅色=暖羊皮卷、深色=暖棕黑；主色刻意取中性色（浅近黑 / 深浅灰）。
/// 这里是 C# 侧的单一来源：视图通过 <see cref="Palette"/> 按当前深浅色取色。
/// 值与 Swift 侧逐项对齐，保证两端观感一致。
/// </summary>
public sealed class Palette
{
    public required Color Canvas { get; init; }
    /// <summary>整窗底（RootGrid 与环境遮罩）：深色档 #3E3D3B，与页面层 Canvas（#4C4A48）
    /// 分开，对齐 mac 壳 HUDTheme.background 与 AppTheme.background 的分工。</summary>
    public required Color WindowBase { get; init; }
    /// <summary>标题行底（mac TitleBarRow 的 titleBar 档，比侧栏暗一档）</summary>
    public required Color TitleBar { get; init; }
    /// <summary>区块容器底（mac Theme.swift 的 chrome=topBar 档）</summary>
    public required Color Chrome { get; init; }
    /// <summary>侧栏底（mac SidebarView 的 topBar 档）</summary>
    public required Color TopBar { get; init; }
    public required Color Card { get; init; }
    public required Color Hairline { get; init; }
    public required Color Divider { get; init; }
    public required Color Ink { get; init; }
    public required Color Dim { get; init; }
    public required Color Primary { get; init; }
    /// <summary>主色实底上的文字</summary>
    public required Color PrimaryForeground { get; init; }
    public required Color PrimaryHover { get; init; }
    public required Color Danger { get; init; }
    public required Color Success { get; init; }
    public required Color SuccessHover { get; init; }
    public required Color InputBg { get; init; }
    public required Color SidebarHover { get; init; }
    public required Color SidebarSelected { get; init; }
    public required Color LogBg { get; init; }
    public required Color Soft { get; init; }
    public required Color Warning { get; init; }

    public SolidColorBrush Brush(Color color) => new(color);
}

internal static class ThemeTokens
{
    private static Color Hex(uint value) => Color.FromArgb(
        0xFF,
        (byte)((value >> 16) & 0xFF),
        (byte)((value >> 8) & 0xFF),
        (byte)(value & 0xFF));

    private static readonly Palette Light = new()
    {
        Canvas = Hex(0xF7F2E4),
        WindowBase = Hex(0xF7F2E4),
        TitleBar = Hex(0xD4CAB3),
        Chrome = Hex(0xE0D8C3),
        TopBar = Hex(0xE0D8C3),
        Card = Hex(0xFBF8EF),
        Hairline = Hex(0xD8D0BE),
        Divider = Hex(0xD8D0BE),
        Ink = Hex(0x171512),
        Dim = Hex(0x6E6860),
        Primary = Hex(0x242019),
        PrimaryForeground = Hex(0xF4F1EB),
        PrimaryHover = Hex(0x39352D),
        Danger = Hex(0xDB2624),
        Success = Hex(0x218C54),
        SuccessHover = Hex(0x369662),
        InputBg = Hex(0xFBF8EF),
        SidebarHover = Hex(0xECE5D3),
        SidebarSelected = Hex(0x242019),
        LogBg = Hex(0xECE5D3),
        Soft = Hex(0xECE5D3),
        Warning = Hex(0xE59E0A),
    };

    private static readonly Palette Dark = new()
    {
        // 深色整族对齐 server / mac：暖棕黑阶梯，整窗底 #3E3D3B、页面层 #4C4A48、
        // card #565552、软底 #2F2E2D、顶栏 #252523、标题行 #1B1A19
        Canvas = Hex(0x4C4A48),
        WindowBase = Hex(0x3E3D3B),
        TitleBar = Hex(0x1B1A19),
        Chrome = Hex(0x252523),
        TopBar = Hex(0x252523),
        Card = Hex(0x565552),
        Hairline = Color.FromArgb(26, 255, 255, 255),
        Divider = Color.FromArgb(26, 255, 255, 255),
        // 深色档文字与主色系暖化（对齐 server / mac）：亮度不变，色相统一到暖棕黑
        Ink = Hex(0xDDDAD3),
        Dim = Hex(0xAAA7A2),
        Primary = Hex(0xE5E1DA),
        PrimaryForeground = Hex(0x212120),
        PrimaryHover = Hex(0xD6D2CC),
        Danger = Hex(0xE16F6F),
        Success = Hex(0x4AC975),
        SuccessHover = Hex(0x4ABD72),
        InputBg = Hex(0x565552),
        SidebarHover = Hex(0x2F2E2D),
        SidebarSelected = Hex(0xE5E1DA),
        LogBg = Hex(0x2F2E2D),
        Soft = Hex(0x2F2E2D),
        Warning = Hex(0xFACC4A),
    };

    /// <summary>固定语义色（不随主题；红涨绿跌）</summary>
    internal static Color StatusGreen { get; } = Hex(0x2ECC71);
    internal static Color StatusRed { get; } = Hex(0xE74C3C);
    internal static Color Link { get; } = Hex(0x007AFF);

    /// <summary>系统红绿灯三色（不随主题，与 mac 壳 HUDTheme.trafficRed/Yellow/Green
    /// 同值）：顶栏左区「退出·最小化·全屏」三枚药丸的图标色。</summary>
    internal static Color TrafficRed { get; } = Hex(0xFF5F57);
    internal static Color TrafficYellow { get; } = Hex(0xFEBC2E);
    internal static Color TrafficGreen { get; } = Hex(0x28C840);

    /// <summary>更新进度条填充色：蓝（与 mac 壳 AppTheme.progressBlue 同值，
    /// 也与顶栏 dashboard 图标的蓝色档一致；深色档亮蓝、浅色档深蓝，压在
    /// 暖米色顶栏与深色石板底上都够醒目）。</summary>
    internal static Color ProgressBlue(bool dark) => dark ? Hex(0x5B8DEF) : Hex(0x2A6BC4);

    /// <summary>顶栏彩色图标：与 mac 壳 AppTheme.icon* 同一组取值，每枚按钮一个辨识色。
    /// 深色档用高亮值（暗底上够亮）；浅色档换同色相、更低明度的值——原高亮色压在
    /// 暖米色顶栏（≈#D5D0C6）上对比度仅 1.1~1.8:1，浅色模式下几乎看不见。</summary>
    internal static Color IconDashboard(bool dark) => dark ? Hex(0x5B8DEF) : Hex(0x2A6BC4);
    internal static Color IconSim(bool dark) => dark ? Hex(0x2ECC71) : Hex(0x1E7A46);
    internal static Color IconLive(bool dark) => dark ? Hex(0xF0913C) : Hex(0xB0540F);
    internal static Color IconLog(bool dark) => dark ? Hex(0xA78BFA) : Hex(0x7350C8);
    internal static Color IconTheme(bool dark) => dark ? Hex(0xF5C044) : Hex(0x9A6805);
    /// <summary>「⋯」菜单里的用户手册（青）与系统设计（靛），与 mac 壳 iconManual / iconDesign 同值</summary>
    internal static Color IconManual(bool dark) => dark ? Hex(0x22B8CF) : Hex(0x0E7490);
    internal static Color IconDesign(bool dark) => dark ? Hex(0x818CF8) : Hex(0x4338CA);
    /// <summary>「⋯」菜单里的设置（石板灰），与 mac 壳 iconSettings 同值</summary>
    internal static Color IconSettings(bool dark) => dark ? Hex(0x94A3B8) : Hex(0x475569);

    internal static Palette For(bool dark) => dark ? Dark : Light;
}
