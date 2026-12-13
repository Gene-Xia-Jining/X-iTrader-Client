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
}
