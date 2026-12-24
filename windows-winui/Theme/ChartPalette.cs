using Windows.UI;

namespace XTrader.Shell.Theme;

/// <summary>
/// 行情图配色（对应 mac 壳 ChartPalette）：底色与文字随深浅主题走，
/// K 线红涨绿跌为国内看盘固定色，不随主题切换。
/// 深色档与既有固定值逐项一致，避免深色模式漂移；浅色档取自 <see cref="ThemeTokens"/> 的羊皮卷令牌。
/// </summary>
internal static class ChartPalette
{
    private static Color Hex(uint value) => Color.FromArgb(
        0xFF,
        (byte)((value >> 16) & 0xFF),
        (byte)((value >> 8) & 0xFF),
        (byte)(value & 0xFF));

    /// <summary>固定色：红涨（开多/盈利为红）</summary>
    internal static Color Up { get; } = Hex(0xE0524D);

    /// <summary>固定色：绿跌（开空/亏损为绿）</summary>
    internal static Color Down { get; } = Hex(0x4EB87A);

    /// <summary>失败信号标记：警示黄（失败既不是盈利也不是亏损，用成交方向色画会
    /// 让人以为图上多了一笔单），与 mac 壳 ChartPalette.failedMark 同口径</summary>
    internal static Color FailedMark(bool dark) => dark
        ? Hex(0xF2BD4C)
        : Hex(0xC88A19);

    /// <summary>明细表底 / 跳转标签文字底（深色跟随暖棕黑阶梯，对齐 mac 壳）</summary>
    internal static Color Background(bool dark) => dark
        ? Hex(0x30302E)
        : ThemeTokens.For(dark).Card;

    /// <summary>表头 / 信息行主文字（深色档暖化，与暖棕黑底同色相）</summary>
    internal static Color InfoText(bool dark) => dark
        ? Hex(0xDFDCD4)
        : ThemeTokens.For(dark).Ink;

    /// <summary>次要文字（盈亏空值、统计栏、详情标签；深色档暖化）</summary>
    internal static Color DimText(bool dark) => dark
        ? Hex(0x93908C)
        : ThemeTokens.For(dark).Dim;

    /// <summary>轴标注（浅色档比旧值 0x615A52 再深一档：暖米底上旧值偏灰发虚）</summary>
    internal static Color AxisText(bool dark) => dark
        ? Hex(0xA3A09B)
        : Color.FromArgb(0xFF, 0x4A, 0x44, 0x3A);

    /// <summary>网格线（浅色档不用 Hairline——与毛玻璃米底几乎同亮度、对比仅 1.35:1，
    /// 网格等于看不见；改用主色 0.30 透明度叠出暖灰，约 1.8:1，与 mac 壳 ChartPalette.grid 同口径）</summary>
    internal static Color Grid(bool dark) => dark
        ? Color.FromArgb(0x12, 255, 255, 255)
        : WithAlpha(ThemeTokens.For(dark).Primary, 0x4D);

    /// <summary>表头底</summary>
    internal static Color HeaderFill(bool dark) => dark
        ? Color.FromArgb(0x0A, 255, 255, 255)
        : WithAlpha(ThemeTokens.For(dark).Primary, 0x06);

    /// <summary>数据行底（选中态再提一档）</summary>
    internal static Color RowFill(bool dark, bool selected) => dark
        ? Color.FromArgb(selected ? (byte)0x14 : (byte)0x05, 255, 255, 255)
        : WithAlpha(ThemeTokens.For(dark).Primary, selected ? (byte)0x10 : (byte)0x02);

    /// <summary>统计栏分隔线</summary>
    internal static Color Separator(bool dark) => dark
        ? Color.FromArgb(0x0F, 255, 255, 255)
        : ThemeTokens.For(dark).Divider;

    /// <summary>跳转标签虚线描边（信息色半透明）</summary>
    internal static Color FocusBorder(bool dark) => WithAlpha(InfoText(dark), 0xB3);

    /// <summary>药丸选中/悬停淡底：深色用浅灰，浅色用主色</summary>
    internal static Color ChipFill(bool dark) => dark
        ? Color.FromArgb(0x10, 0xDE, 0xE2, 0xE8)
        : WithAlpha(ThemeTokens.For(dark).Primary, 0x06);

    /// <summary>缩放圆钮实心底：前景色淡底（对应 mac ChartPalette.zoomButtonFill），悬停提亮一档</summary>
    internal static Color ZoomButtonFill(bool dark, bool hovering) => WithAlpha(
        ThemeTokens.For(dark).Primary,
        hovering ? (byte)0x28 : (byte)0x14);

    private static Color WithAlpha(Color c, byte a) => Color.FromArgb(a, c.R, c.G, c.B);
}
