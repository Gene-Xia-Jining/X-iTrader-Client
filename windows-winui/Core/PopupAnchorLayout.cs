using Windows.Foundation;

namespace XTrader.Shell.Core;

/// <summary>
/// 锚定浮层的水平定位：按按钮所在半区决定展开方向——按钮在左半区则弹窗左缘贴按钮左缘、
/// 向右展开；按钮在右半区则弹窗右缘贴按钮右缘、向左展开，弹窗贴住按钮并朝窗口中间展开。
/// 垂直仍贴按钮下方；成交明细浮层除外（仍以按钮中心对齐）。与 mac 壳 PopupAnchorLayout 同口径。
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
        var inLeftHalf = anchor.Left + anchor.Width / 2 < viewportWidth / 2;
        var left = inLeftHalf ? anchor.Left : anchor.Right - cardWidth;
        // 单侧放不下时翻到另一侧贴住按钮，最后钳进视口
        if (inLeftHalf && left + cardWidth > viewportWidth - edge)
        {
            left = anchor.Right - cardWidth;
        }
        else if (!inLeftHalf && left < edge)
        {
            left = anchor.Left;
        }
        return Math.Clamp(left, edge, maxLeft);
    }
}
