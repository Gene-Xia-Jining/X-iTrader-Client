using Windows.Foundation;

namespace XTrader.Shell.Core;

/// <summary>
/// 锚定浮层的水平定位（中点折中）：取「按钮中心与窗口中心的中点」换算成卡片左缘并钳进视口。
/// 垂直仍贴按钮下方，浮层随按钮拖动而移动；成交明细浮层除外（仍以按钮中心对齐）。
/// 与 mac 壳 PopupAnchorLayout 同口径。
/// </summary>
internal static class PopupAnchorLayout
{
    internal static double Left(Rect anchor, double cardWidth, double viewportWidth, double edge = 16)
    {
        var maxLeft = Math.Max(edge, viewportWidth - cardWidth - edge);
        if (anchor.Width <= 0 || anchor.Height <= 0)
        {
            return Math.Clamp((viewportWidth - cardWidth) / 2, edge, maxLeft);
        }
        var desiredCenter = (anchor.Left + anchor.Width / 2 + viewportWidth / 2) / 2;
        return Math.Clamp(desiredCenter - cardWidth / 2, edge, maxLeft);
    }
}
