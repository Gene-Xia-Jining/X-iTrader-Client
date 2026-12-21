import CoreGraphics
import Foundation

/// 顶栏药丸排列的纯数据工具（不依赖 SwiftUI，便于单测）。
public enum TopBarLayout {
    /// 存档快照：一份全局序 + 两个区分界。
    public struct Snapshot<Item> {
        public var order: [Item]
        public var leadEnd: Int
        public var centerEnd: Int

        public init(order: [Item], leadEnd: Int, centerEnd: Int) {
            self.order = order
            self.leadEnd = leadEnd
            self.centerEnd = centerEnd
        }
    }

    /// 把 `controls` 按给定顺序填回它们在 `order` 中原本占据的槽位。
    ///
    /// 用途：顶栏存档换键时（例如窗控改成红绿灯配色顺序），旧存档里的
    /// 整体排列（用户拖过的位置）应当保留，只有这几项之间的相对顺序需要
    /// 按新语义重排。槽位数量与 `controls` 不一致（存档缺项或用户把某项
    /// 拖到了区外）时原样返回，交给调用方的补齐逻辑处理。
    public static func realign<Item: Equatable>(_ order: [Item], controls: [Item]) -> [Item] {
        let slots = order.indices.filter { controls.contains(order[$0]) }
        guard slots.count == controls.count else { return order }
        var next = order
        for (slot, control) in zip(slots, controls) {
            next[slot] = control
        }
        return next
    }

    /// 判断某排列是否与给定默认排列完全一致（序 + 两个分界）。
    public static func isDefault<Item: Equatable>(
        _ snapshot: Snapshot<Item>, default def: Snapshot<Item>
    ) -> Bool {
        snapshot.order == def.order
            && snapshot.leadEnd == def.leadEnd
            && snapshot.centerEnd == def.centerEnd
    }

    /// 把新增项 `item` 插到锚点 `anchor` 之前，并同步挪分区边界。
    ///
    /// 用途：老存档没有后加的项（如顶栏的「⋯」），直接补缺会落到尾部；
    /// 这里在补缺之前把它插到设计好的位置。以下两种情况原样返回：
    /// - `snapshot` 已含 `item`（新装或已迁移，尊重用户当前排列）；
    /// - 不含 `anchor`（无法定位，交给调用方的补缺逻辑落尾部）。
    ///
    /// 分区边界按新项落点的索引判断：落在 lead 区 → lead/center 各 +1，
    /// 落在 center 区 → center +1，落在 trailing 区 → 分界不变。
    public static func insert<Item: Equatable>(
        _ item: Item, before anchor: Item, in snapshot: Snapshot<Item>
    ) -> Snapshot<Item> {
        guard !snapshot.order.contains(item),
              let anchorIndex = snapshot.order.firstIndex(of: anchor)
        else { return snapshot }

        var order = snapshot.order
        order.insert(item, at: anchorIndex)
        var lead = snapshot.leadEnd
        var center = snapshot.centerEnd
        // 新项占据 anchorIndex，故按 anchorIndex 落在哪个区决定边界（严格小于）。
        if anchorIndex < snapshot.leadEnd {
            lead += 1
            center += 1
        } else if anchorIndex < snapshot.centerEnd {
            center += 1
        }
        return Snapshot(order: order, leadEnd: lead, centerEnd: center)
    }

    /// 把 `item` 挪到锚点 `anchor` 之后，并同步挪分区边界。
    ///
    /// 用途：某项的默认位置改了（如顶栏「⋯」从自动交易之前移到全屏之后），
    /// 老用户升上来要跟着走。已在锚点之后时结果与入参相同（幂等）。
    /// 新项跟锚点同区：先按原位置是否落在区内收回一格，再按锚点所在区扩一格。
    public static func move<Item: Equatable>(
        _ item: Item, after anchor: Item, in snapshot: Snapshot<Item>
    ) -> Snapshot<Item> {
        guard item != anchor,
              let from = snapshot.order.firstIndex(of: item),
              let anchorPos = snapshot.order.firstIndex(of: anchor)
        else { return snapshot }

        var order = snapshot.order
        order.remove(at: from)
        var lead = snapshot.leadEnd - (from < snapshot.leadEnd ? 1 : 0)
        var center = snapshot.centerEnd - (from < snapshot.centerEnd ? 1 : 0)
        guard let anchorIndex = order.firstIndex(of: anchor) else { return snapshot }
        order.insert(item, at: anchorIndex + 1)
        // 锚点在原快照里的区归属决定新项落区（锚点自身位置不因摘除 item 而换区）
        if anchorPos < snapshot.leadEnd {
            lead += 1
            center += 1
        } else if anchorPos < snapshot.centerEnd {
            center += 1
        }
        return Snapshot(order: order, leadEnd: lead, centerEnd: center)
    }

    /// 把排列末尾恰好等于 `from` 的一段替换为 `to`（分区边界不变，项数须相同）。
    ///
    /// 用途：某个区的默认排列改了（如顶栏右区把自动交易提到最前），只有仍
    /// 停在旧默认排列的存档跟着改；用户自己拖过的排列原样返回。
    public static func retuneTail<Item: Equatable>(
        _ snapshot: Snapshot<Item>, from: [Item], to: [Item]
    ) -> Snapshot<Item> {
        guard from.count == to.count, !from.isEmpty,
              snapshot.order.count >= from.count,
              Array(snapshot.order.suffix(from.count)) == from
        else { return snapshot }
        let order = Array(snapshot.order.dropLast(from.count)) + to
        return Snapshot(order: order, leadEnd: snapshot.leadEnd, centerEnd: snapshot.centerEnd)
    }

    /// 去掉不显示的旧项后的可见排列（分区边界按各区内可见项数重算）。
    ///
    /// 用途：判定「用户是否仍停在默认序」时隐藏项不参与比较——旧存档里
    /// 遗留着已不显示的项（如顶栏的 navDashboard / navLog / refresh），
    /// 它们的位置与数量会干扰与当前默认排列的直接比对。
    public static func projecting<Item: Equatable>(
        _ snapshot: Snapshot<Item>, dropping hidden: [Item]
    ) -> Snapshot<Item> {
        let end = min(snapshot.order.count, max(0, snapshot.centerEnd))
        let leadEndClamped = min(snapshot.leadEnd, end)
        let lead = snapshot.order.prefix(leadEndClamped).filter { !hidden.contains($0) }
        let center = snapshot.order[leadEndClamped..<end].filter { !hidden.contains($0) }
        let trailing = snapshot.order[end...].filter { !hidden.contains($0) }
        let order = Array(lead) + Array(center) + Array(trailing)
        return Snapshot(order: order, leadEnd: lead.count, centerEnd: lead.count + center.count)
    }

    /// 单行药丸条的落位索引：指针右侧越过几枚项的中点，就插在第几位。
    ///
    /// 用途：「⋯」浮层里把已收纳的项拖回顶栏时，浮层本身不在药丸条内，
    /// 只能用顶栏上报的屏幕坐标自己算落点。顶栏是单行横向排列，按中点判定
    /// 就够；缺坐标的项跳过（不影响其余项的计数）。
    public static func dropIndex<Item: Equatable>(
        point: CGPoint, items: [Item], frames: [Item: CGRect]
    ) -> Int {
        var index = 0
        for item in items {
            guard let frame = frames[item] else { continue }
            if point.x > frame.midX { index += 1 }
        }
        return index
    }

    /// 存档恢复决策（纯函数，便于覆盖各种历史存档组合）。
    ///
    /// - Parameters:
    ///   - current: 新键下已解出的存档；无则传 nil。
    ///   - legacy: 旧键存档（项集须完整）；无则传 nil。
    ///   - alreadyAdopted: 是否已经做过一次旧档补回。
    ///   - defaultArrangement: 当前版本的默认排列。
    ///   - controls: 需要按新语义归位的项（窗控三枚）。
    /// - Returns: 应当采用的快照，以及是否需要立即落盘。
    ///
    /// 只在两种情况下用旧档覆盖：新键缺失（直接从旧版本升级上来），或新键恰好
    /// 是默认排列但旧档不是（0.8.13 把用户排列冲成默认那批）。补回只做一次，
    /// 否则用户之后再拖回默认，每次启动都会被旧档覆盖。
    public static func resolve<Item: Equatable>(
        current: Snapshot<Item>?,
        legacy: Snapshot<Item>?,
        alreadyAdopted: Bool,
        defaultArrangement def: Snapshot<Item>,
        controls: [Item]
    ) -> (snapshot: Snapshot<Item>, needsSave: Bool) {
        var restored = current
        var needsSave = false

        if !alreadyAdopted, let legacy {
            let repaired = Snapshot(
                order: realign(legacy.order, controls: controls),
                leadEnd: legacy.leadEnd,
                centerEnd: legacy.centerEnd
            )
            let currentIsDefault = current.map { isDefault($0, default: def) } ?? true
            if current == nil || (currentIsDefault && !isDefault(repaired, default: def)) {
                restored = repaired
                needsSave = true
            }
        }

        guard let restored else {
            return (def, true) // 无任何存档：用默认并落盘，不拖动也留下存档
        }
        return (restored, needsSave)
    }
}
