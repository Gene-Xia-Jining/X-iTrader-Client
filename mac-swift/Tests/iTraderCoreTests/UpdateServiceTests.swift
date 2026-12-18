import XCTest
@testable import iTraderCore

/// 壳侧应用更新的纯工具逻辑：本地源扫描 / Info.plist 读版本 / 限流文案。
/// 这些是 update 迁移到壳后新增的逻辑，锁定「能读出什么、怎么选最高版本」，
/// 避免格式漂移后检查更新误报。
final class UpdateServiceTests: XCTestCase {

    private func makeApp(at url: URL, version: String) {
        let contents = url.appendingPathComponent("Contents")
        try? FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleShortVersionString": version]
        NSDictionary(dictionary: plist).write(
            to: contents.appendingPathComponent("Info.plist"), atomically: true
        )
    }

    func testAppVersionReadsInfoPlist() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = dir.appendingPathComponent("X-iTrader-Client.app")
        makeApp(at: app, version: "0.7.46")
        XCTAssertEqual(UpdateService.appVersion(of: app), "0.7.46")
        try? FileManager.default.removeItem(at: dir)
    }

    func testAppVersionMissingPlistReturnsEmpty() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = dir.appendingPathComponent("X-iTrader-Client.app")
        try? FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        XCTAssertEqual(UpdateService.appVersion(of: app), "")
        try? FileManager.default.removeItem(at: dir)
    }

    func testFindLatestInFolderPicksHighestVersion() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        makeApp(at: dir.appendingPathComponent("old.app"), version: "0.7.44")
        makeApp(at: dir.appendingPathComponent("new.app"), version: "0.7.46")
        makeApp(at: dir.appendingPathComponent("mid.app"), version: "0.7.45")
        // 同名 .app 目录但无 Info.plist：应被忽略
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("broken.app"), withIntermediateDirectories: true)
        // 非 .app 文件：应被忽略
        try? "x".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        let best = UpdateService.findLatestInFolder(dir)
        XCTAssertEqual(best?.version, "0.7.46")
        XCTAssertEqual(best?.fullURL.hasSuffix("new.app"), true)
        try? FileManager.default.removeItem(at: dir)
    }

    func testFindLatestInFolderEmptyReturnsNil() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertNil(UpdateService.findLatestInFolder(dir))
        try? FileManager.default.removeItem(at: dir)
    }

    func testRateLimitMessageWithoutResetOmitsRecoveryTime() {
        let text = UpdateService.rateLimitMessage(resetAt: 0)
        XCTAssertTrue(text.contains("额度已用尽"))
        XCTAssertFalse(text.contains("预计于北京时间"))
    }

    func testRateLimitMessageWithResetShowsBeijingTime() {
        // 固定时间戳，只断言包含北京时间提示（具体时刻随时区格式化，验证含关键字即可）
        let text = UpdateService.rateLimitMessage(resetAt: 1_700_000_000)
        XCTAssertTrue(text.contains("额度预计于北京时间"))
    }

    func testVersionCompare() {
        XCTAssertEqual(RuntimeInventory.Requirement.compareVersions("0.7.46", "0.7.45"), 1)
        XCTAssertEqual(RuntimeInventory.Requirement.compareVersions("0.7.45", "0.7.45"), 0)
        XCTAssertEqual(RuntimeInventory.Requirement.compareVersions("0.8.0", "0.7.99"), 1)
        XCTAssertEqual(RuntimeInventory.Requirement.compareVersions("0.7.9", "0.7.10"), -1)
    }
}
