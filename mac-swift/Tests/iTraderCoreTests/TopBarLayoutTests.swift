import XCTest
@testable import iTraderCore

/// 顶栏存档迁移决策：换键升级时保留用户拖动排列，只把窗控三项按新语义归位。
final class TopBarLayoutTests: XCTestCase {

    private typealias Snapshot = TopBarLayout.Snapshot<String>

    /// 新默认：窗控红绿灯（退出·最小化·全屏） + 导航 + 右侧动作
    private let def = Snapshot(
        order: ["quit", "minimize", "zoom", "dashboard", "sim", "live", "log",
                "server", "autoTrade", "refresh", "version", "theme"],
        leadEnd: 3,
        centerEnd: 7
    )
    private let controls = ["quit", "minimize", "zoom"]

    // MARK: - realign

    func testRealignKeepsUserOrderAndOnlyMovesControls() {
        let order = ["minimize", "zoom", "quit", "version", "dashboard", "server"]
        XCTAssertEqual(
            TopBarLayout.realign(order, controls: controls),
            ["quit", "minimize", "zoom", "version", "dashboard", "server"]
        )
    }

    func testRealignPreservesNonControlSlots() {
        // 窗控被拖散在别处：归位只占它们原来那几个槽位，其余项一个不动
        let order = ["version", "zoom", "sim", "quit", "server", "minimize"]
        XCTAssertEqual(
            TopBarLayout.realign(order, controls: controls),
            ["version", "quit", "sim", "minimize", "server", "zoom"]
        )
    }

    func testRealignNoOpWhenControlCountMismatch() {
        let order = ["quit", "minimize", "version", "server"]
        XCTAssertEqual(TopBarLayout.realign(order, controls: controls), order)
    }

    // MARK: - resolve：无存档

    func testResolveWithoutAnySnapshotSeedsDefault() {
        let result = TopBarLayout.resolve(
            current: nil, legacy: nil, alreadyAdopted: false,
            defaultArrangement: def, controls: controls
        )
        XCTAssertEqual(result.snapshot.order, def.order)
        XCTAssertTrue(result.needsSave, "新装要立即落盘，不拖动也留下存档")
    }

    // MARK: - resolve：0.8.13 把 v3 冲成默认值的那批用户

    func testResolveRepairsDefaultCurrentFromLegacy() {
        // 用户拖过的旧档：版本被拖到左区、窗控仍是最小化·全屏·退出
        let legacy = Snapshot(
            order: ["minimize", "zoom", "quit", "version", "dashboard", "sim", "live", "log",
                    "autoTrade", "server", "refresh", "theme"],
            leadEnd: 4,
            centerEnd: 8
        )
        // 0.8.13 写入的当前存档 = 默认排列（用户的拖动被丢弃）
        let current = Snapshot(order: def.order, leadEnd: def.leadEnd, centerEnd: def.centerEnd)

        let result = TopBarLayout.resolve(
            current: current, legacy: legacy, alreadyAdopted: false,
            defaultArrangement: def, controls: controls
        )
        XCTAssertTrue(result.needsSave)
        // 槽位不变（版本仍在左区第 4 位），只有窗控三项按红绿灯顺序归位
        XCTAssertEqual(result.snapshot.order[3], "version")
        XCTAssertEqual(Array(result.snapshot.order[0...2]), ["quit", "minimize", "zoom"])
        XCTAssertEqual(result.snapshot.leadEnd, 4)
        XCTAssertEqual(result.snapshot.centerEnd, 8)
    }

    // MARK: - resolve：补回只做一次

    func testResolveDoesNotRerunAfterAdoption() {
        let current = Snapshot(order: def.order, leadEnd: def.leadEnd, centerEnd: def.centerEnd)
        let legacy = Snapshot(
            order: ["minimize", "zoom", "quit", "version", "dashboard", "sim", "live", "log",
                    "autoTrade", "server", "refresh", "theme"],
            leadEnd: 4, centerEnd: 8
        )
        let result = TopBarLayout.resolve(
            current: current, legacy: legacy, alreadyAdopted: true,
            defaultArrangement: def, controls: controls
        )
        XCTAssertEqual(result.snapshot.order, def.order, "用户后来拖回默认，不该被旧档再次覆盖")
        XCTAssertFalse(result.needsSave)
    }

    // MARK: - resolve：当前存档已经是用户排列

    func testResolveKeepsNonDefaultCurrent() {
        let userOrder = Snapshot(
            order: ["version", "quit", "minimize", "zoom", "dashboard", "sim", "live", "log",
                    "server", "autoTrade", "refresh", "theme"],
            leadEnd: 4, centerEnd: 8
        )
        let legacy = Snapshot(order: def.order, leadEnd: def.leadEnd, centerEnd: def.centerEnd)
        let result = TopBarLayout.resolve(
            current: userOrder, legacy: legacy, alreadyAdopted: false,
            defaultArrangement: def, controls: controls
        )
        XCTAssertEqual(result.snapshot.order, userOrder.order)
        XCTAssertFalse(result.needsSave)
    }

    // MARK: - resolve：旧档本身也是默认

    func testResolveIgnoresLegacyWhenBothDefault() {
        let current = Snapshot(order: def.order, leadEnd: def.leadEnd, centerEnd: def.centerEnd)
        let legacy = Snapshot(order: def.order, leadEnd: def.leadEnd, centerEnd: def.centerEnd)
        let result = TopBarLayout.resolve(
            current: current, legacy: legacy, alreadyAdopted: false,
            defaultArrangement: def, controls: controls
        )
        XCTAssertEqual(result.snapshot.order, def.order)
        XCTAssertFalse(result.needsSave, "旧档没信息量时不改写")
    }

    // MARK: - insert：后加项归位到锚点之前

    func testInsertPlacesItemBeforeAnchorWhenMissing() {
        // 老存档没有 more：插到 autoTrade 之前
        let old = Snapshot(order: ["server", "autoTrade", "version", "theme"],
                           leadEnd: 0, centerEnd: 0)
        let result = TopBarLayout.insert("more", before: "autoTrade", in: old)
        XCTAssertEqual(result.order, ["server", "more", "autoTrade", "version", "theme"])
        XCTAssertEqual(result.leadEnd, 0)
        XCTAssertEqual(result.centerEnd, 0)
    }

    func testInsertExpandsLeadBoundaryWhenPlacedInLeadZone() {
        // 锚点在 lead 区内：新项插在其前仍在 lead，lead/center 各 +1
        let old = Snapshot(order: ["quit", "autoTrade", "sim", "live"],
                           leadEnd: 2, centerEnd: 4)
        let result = TopBarLayout.insert("more", before: "autoTrade", in: old)
        XCTAssertEqual(result.order, ["quit", "more", "autoTrade", "sim", "live"])
        XCTAssertEqual(result.leadEnd, 3)
        XCTAssertEqual(result.centerEnd, 5)
    }

    func testInsertExpandsCenterBoundaryWhenPlacedInCenterZone() {
        // 锚点在 center 区：新项插在其前仍在 center，center +1
        let old = Snapshot(order: ["quit", "autoTrade", "sim", "live"],
                           leadEnd: 1, centerEnd: 4)
        let result = TopBarLayout.insert("more", before: "autoTrade", in: old)
        XCTAssertEqual(result.order, ["quit", "more", "autoTrade", "sim", "live"])
        XCTAssertEqual(result.leadEnd, 1)
        XCTAssertEqual(result.centerEnd, 5)
    }

    func testInsertNoOpWhenAlreadyPresent() {
        // 新装或已迁移：尊重用户当前排列，不重复插
        let snapshot = Snapshot(order: ["theme", "version", "more"],
                                leadEnd: 0, centerEnd: 0)
        XCTAssertEqual(
            TopBarLayout.insert("more", before: "autoTrade", in: snapshot).order,
            snapshot.order
        )
    }

    func testInsertNoOpWhenAnchorMissing() {
        // 找不到锚点：原样返回，交给调用方的补缺逻辑落尾部
        let snapshot = Snapshot(order: ["quit", "sim"], leadEnd: 1, centerEnd: 2)
        XCTAssertEqual(
            TopBarLayout.insert("more", before: "autoTrade", in: snapshot).order,
            snapshot.order
        )
    }

    // MARK: - move(_:after:in:)：⋯ 从自动交易之前挪到全屏之后

    func testMoveAfterKeepsZoneBoundariesWhenBothInLead() {
        // 窗控区：把 more 从 autoTrade 之前挪到 zoom 之后，仍留在 lead 区
        let old = Snapshot(
            order: ["quit", "minimize", "zoom", "server", "more", "autoTrade"],
            leadEnd: 3, centerEnd: 3
        )
        let result = TopBarLayout.move("more", after: "zoom", in: old)
        XCTAssertEqual(
            result.order,
            ["quit", "minimize", "zoom", "more", "server", "autoTrade"]
        )
        XCTAssertEqual(result.leadEnd, 4)
        XCTAssertEqual(result.centerEnd, 4)
    }

    func testMoveAfterFromTrailingIntoLeadExpandsLead() {
        // 旧默认（more 在右区）迁到窗控之后：lead/center 各 +1
        let old = Snapshot(
            order: ["quit", "minimize", "zoom", "sim", "live", "server", "more", "autoTrade"],
            leadEnd: 3, centerEnd: 5
        )
        let result = TopBarLayout.move("more", after: "zoom", in: old)
        XCTAssertEqual(
            result.order,
            ["quit", "minimize", "zoom", "more", "sim", "live", "server", "autoTrade"]
        )
        XCTAssertEqual(result.leadEnd, 4)
        XCTAssertEqual(result.centerEnd, 6)
    }

    func testMoveAfterIsIdempotent() {
        // 已经在锚点之后：结果与入参一致，重复启动不会继续挪
        let snapshot = Snapshot(
            order: ["quit", "minimize", "zoom", "more", "sim", "live"],
            leadEnd: 4, centerEnd: 6
        )
        let result = TopBarLayout.move("more", after: "zoom", in: snapshot)
        XCTAssertEqual(result.order, snapshot.order)
        XCTAssertEqual(result.leadEnd, snapshot.leadEnd)
        XCTAssertEqual(result.centerEnd, snapshot.centerEnd)
    }

    func testMoveAfterNoOpWhenAnchorOrItemMissing() {
        let snapshot = Snapshot(order: ["quit", "more"], leadEnd: 1, centerEnd: 1)
        XCTAssertEqual(TopBarLayout.move("more", after: "zoom", in: snapshot).order,
                       snapshot.order)
        XCTAssertEqual(TopBarLayout.move("theme", after: "quit", in: snapshot).order,
                       snapshot.order)
    }

    // MARK: - retuneTail：默认排列改序时只迁「没动过」的存档

    func testRetuneTailReplacesOldDefaultTrailing() {
        // 用户没动过：尾部恰好是旧默认右区，整体换成新默认右区
        let snapshot = Snapshot(
            order: ["quit", "minimize", "zoom", "more", "sim", "live",
                    "server", "autoTrade", "version", "theme"],
            leadEnd: 4, centerEnd: 6
        )
        let result = TopBarLayout.retuneTail(
            snapshot, from: ["server", "autoTrade", "version", "theme"],
            to: ["autoTrade", "server", "theme", "version"]
        )
        XCTAssertEqual(
            result.order,
            ["quit", "minimize", "zoom", "more", "sim", "live",
             "autoTrade", "server", "theme", "version"]
        )
        // 只在尾部替换，分区边界不动
        XCTAssertEqual(result.leadEnd, 4)
        XCTAssertEqual(result.centerEnd, 6)
    }

    func testRetuneTailKeepsUserArrangedTrailing() {
        // 用户拖过右区（自动交易已提到最前但其余不同）：原样返回
        let snapshot = Snapshot(
            order: ["quit", "sim", "live", "autoTrade", "theme", "server", "version"],
            leadEnd: 1, centerEnd: 3
        )
        let result = TopBarLayout.retuneTail(
            snapshot, from: ["server", "autoTrade", "version", "theme"],
            to: ["autoTrade", "server", "theme", "version"]
        )
        XCTAssertEqual(result.order, snapshot.order)
    }

    func testRetuneTailNoOpOnMismatchedLengths() {
        let snapshot = Snapshot(order: ["sim", "server", "autoTrade"], leadEnd: 0, centerEnd: 1)
        XCTAssertEqual(
            TopBarLayout.retuneTail(snapshot, from: ["server", "autoTrade"], to: ["theme"]).order,
            snapshot.order
        )
    }

    func testRetuneTailNoOpWhenOrderShorterThanFrom() {
        let snapshot = Snapshot(order: ["autoTrade"], leadEnd: 0, centerEnd: 0)
        XCTAssertEqual(
            TopBarLayout.retuneTail(
                snapshot, from: ["server", "autoTrade", "version", "theme"],
                to: ["autoTrade", "server", "theme", "version"]
            ).order,
            snapshot.order
        )
    }

    // MARK: - projecting：隐藏旧项不参与默认序判定

    func testProjectingDropsHiddenItemsAndRebuildsBounds() {
        // 存档里混着已不显示的旧项（navDashboard / navLog / refresh）：
        // 可见排列应还原成默认序，边界按可见项数重算
        let snapshot = Snapshot(
            order: ["quit", "minimize", "zoom", "more", "navDashboard",
                    "sim", "live", "refresh", "autoTrade", "server", "theme", "version", "navLog"],
            leadEnd: 4, centerEnd: 8
        )
        let visible = TopBarLayout.projecting(
            snapshot, dropping: ["navDashboard", "navLog", "refresh"]
        )
        XCTAssertEqual(
            visible.order,
            ["quit", "minimize", "zoom", "more", "sim", "live",
             "autoTrade", "server", "theme", "version"]
        )
        XCTAssertEqual(visible.leadEnd, 4)
        XCTAssertEqual(visible.centerEnd, 6)
    }

    func testProjectingMatchesPreviousDefaultEvenWithHiddenItems() {
        let prev = Snapshot(
            order: ["quit", "minimize", "zoom", "more", "sim", "live",
                    "autoTrade", "server", "theme", "version"],
            leadEnd: 4, centerEnd: 6
        )
        let stored = Snapshot(
            order: ["quit", "minimize", "zoom", "more", "navDashboard",
                    "sim", "live", "refresh", "autoTrade", "server", "theme", "version", "navLog"],
            leadEnd: 4, centerEnd: 8
        )
        let hidden = ["navDashboard", "navLog", "refresh"]
        XCTAssertTrue(TopBarLayout.isDefault(
            TopBarLayout.projecting(stored, dropping: hidden),
            default: TopBarLayout.projecting(prev, dropping: hidden)
        ))
    }

    func testProjectingDetectsUserArrangedOrder() {
        // 用户拖过的排列（⋯ 在模拟交易之前）投影后不应等于旧默认
        let stored = Snapshot(
            order: ["quit", "minimize", "zoom", "sim", "more", "live",
                    "autoTrade", "server", "theme", "version"],
            leadEnd: 3, centerEnd: 6
        )
        let prev = Snapshot(
            order: ["quit", "minimize", "zoom", "more", "sim", "live",
                    "autoTrade", "server", "theme", "version"],
            leadEnd: 4, centerEnd: 6
        )
        XCTAssertFalse(TopBarLayout.isDefault(
            TopBarLayout.projecting(stored, dropping: []),
            default: TopBarLayout.projecting(prev, dropping: [])
        ))
    }

    // MARK: - dropIndex：「⋯」浮层把已收纳项拖回顶栏时的落位

    func testDropIndexCountsItemsPassedByMidpoint() {
        // 三枚药丸 x=0…40 / 50…90 / 100…140：指针落在第二枚中点之前 → 插第 1 位
        let frames: [String: CGRect] = [
            "quit": CGRect(x: 0, y: 0, width: 40, height: 32),
            "minimize": CGRect(x: 50, y: 0, width: 40, height: 32),
            "zoom": CGRect(x: 100, y: 0, width: 40, height: 32),
        ]
        let items = ["quit", "minimize", "zoom"]
        XCTAssertEqual(TopBarLayout.dropIndex(point: CGPoint(x: 10, y: 16),
                                             items: items, frames: frames), 0)
        XCTAssertEqual(TopBarLayout.dropIndex(point: CGPoint(x: 60, y: 16),
                                             items: items, frames: frames), 1)
        XCTAssertEqual(TopBarLayout.dropIndex(point: CGPoint(x: 200, y: 16),
                                             items: items, frames: frames), 3)
    }

    func testDropIndexSkipsItemsWithoutFrames() {
        // 缺坐标的项不计数，其余照常判定（未布局的项不该把落位带偏）
        let frames: [String: CGRect] = [
            "quit": CGRect(x: 0, y: 0, width: 40, height: 32),
            "zoom": CGRect(x: 100, y: 0, width: 40, height: 32),
        ]
        XCTAssertEqual(
            TopBarLayout.dropIndex(point: CGPoint(x: 150, y: 16),
                                   items: ["quit", "minimize", "zoom"], frames: frames),
            2
        )
    }
}
