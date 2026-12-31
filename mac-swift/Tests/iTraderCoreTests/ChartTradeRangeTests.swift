import XCTest
@testable import iTraderCore

/// 历史交易三角裁剪进值域（对齐服务端 0.4.125 ChartTradeRange 同口径）。
final class ChartTradeRangeTests: XCTestCase {

    /// 横贯视口的老仓：开仓根在视口左外，只按视口内斜边部分并入值域，
    /// 不能用开仓价把纵轴撑高。
    func testTradeRangeClipsOpenOutsideViewport() {
        // 视口根下标 3494..3999，开仓 2262 / 865.74，平仓 3837 / 783.54
        let r = ChartTradeRange.tradeRange(
            openIdx: 2262, openPrice: 865.74,
            closeIdx: 3837, closePrice: 783.54,
            start: 3494, end: 4000
        )
        let unwrapped = try! XCTUnwrap(r)
        // 左缘 3493.5 处斜边价 = 865.74 + (783.54-865.74)*(3493.5-2262)/(3837-2262)
        let leftPrice = 865.74 + (783.54 - 865.74) * (3493.5 - 2262) / (3837 - 2262)
        XCTAssertEqual(unwrapped.high, leftPrice, accuracy: 1e-9)
        XCTAssertEqual(unwrapped.low, 783.54, accuracy: 1e-9)
        XCTAssertLessThan(unwrapped.high, 810)
    }

    /// 三角完全在视口内：两端价都并入
    func testTradeRangeInsideViewport() {
        let r = ChartTradeRange.tradeRange(
            openIdx: 3600, openPrice: 800, closeIdx: 3800, closePrice: 780,
            start: 3500, end: 4000
        )
        XCTAssertEqual(r?.low, 780)
        XCTAssertEqual(r?.high, 800)
    }

    /// 与视口无交返回 nil
    func testTradeRangeOutsideViewport() {
        XCTAssertNil(ChartTradeRange.tradeRange(
            openIdx: 100, openPrice: 900, closeIdx: 200, closePrice: 950,
            start: 3500, end: 4000
        ))
    }

    /// 本单持仓三角：开仓根在视口左外时从视口左缘以开仓价起笔，两端价都并入；
    /// 开仓根在视口右外（平移到开仓之前）不画三角、不并入。
    func testPositionRange() {
        let r = ChartTradeRange.positionRange(
            openIdx: 1000, openPrice: 865, lastIdx: 3999, lastClose: 769,
            start: 3494, end: 4000
        )
        XCTAssertEqual(r?.low, 769)
        XCTAssertEqual(r?.high, 865)
        // 开仓根在视口右外：nil
        XCTAssertNil(ChartTradeRange.positionRange(
            openIdx: 4500, openPrice: 865, lastIdx: 3999, lastClose: 769,
            start: 3494, end: 4000
        ))
        // 无最新收盘：nil
        XCTAssertNil(ChartTradeRange.positionRange(
            openIdx: 1000, openPrice: 865, lastIdx: 3999, lastClose: nil,
            start: 3494, end: 4000
        ))
    }
}
