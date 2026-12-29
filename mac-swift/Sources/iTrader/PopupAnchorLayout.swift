// MARK: - 锚定浮层的水平定位
//
// 按按钮所在半区决定展开方向：按钮在左半区则弹窗左缘贴按钮左缘、向右展开；
// 按钮在右半区则弹窗右缘贴按钮右缘、向左展开——弹窗贴住按钮、朝窗口中间展开。
// 垂直仍贴触发按钮下方（空间不足时上翻 / 上收）；成交明细浮层除外（仍以按钮中心对齐）。

import Foundation

enum PopupAnchorLayout {
    /// 按 anchor 相对视口中心的左右位置算卡片左缘，并钳进视口。
    /// anchor 为按钮在浮层本地坐标系里的 frame；anchor 为空时用窗口水平居中兜底。
    static func left(
        anchor: CGRect,
        cardWidth: CGFloat,
        viewportWidth: CGFloat,
        edge: CGFloat = 16
    ) -> CGFloat {
        let maxLeft = max(edge, viewportWidth - cardWidth - edge)
        guard !anchor.isEmpty else {
            return min(max((viewportWidth - cardWidth) / 2, edge), maxLeft)
        }
        let inLeftHalf = anchor.midX < viewportWidth / 2
        var left = inLeftHalf ? anchor.minX : anchor.maxX - cardWidth
        // 单侧放不下时翻到另一侧贴住按钮，最后钳进视口
        if inLeftHalf, left + cardWidth > viewportWidth - edge {
            left = anchor.maxX - cardWidth
        } else if !inLeftHalf, left < edge {
            left = anchor.minX
        }
        return min(max(left, edge), maxLeft)
    }
}
