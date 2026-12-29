// MARK: - 锚定浮层的水平定位（中点折中）
//
// 浮层垂直仍贴触发按钮下方（空间不足时上翻 / 上收），水平则取「按钮中心与窗口中心的中点」：
// 往中间靠、又保留与按钮的关联；拖动按钮时浮层跟随。成交明细浮层除外（仍以按钮中心对齐）。

import Foundation

enum PopupAnchorLayout {
    /// 把目标中心（按钮中心与窗口中心的中点）换算成卡片左缘，并钳进视口。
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
        let desiredCenter = (anchor.midX + viewportWidth / 2) / 2
        return min(max(desiredCenter - cardWidth / 2, edge), maxLeft)
    }
}
