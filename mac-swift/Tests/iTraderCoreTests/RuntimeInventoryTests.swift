import XCTest
@testable import iTraderCore

/// 运行环境清单的解析：METADATA / RECORD 两个字段格式是 pip 自己写的，
/// 这里锁定「能读出什么」，避免格式漂移后设置页显示错信息。
final class RuntimeInventoryTests: XCTestCase {

    private func write(_ directory: URL, _ contents: [String: String]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, text) in contents {
            try? text.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    // MARK: METADATA

    func testMetadataParsesHeaderFieldsUntilBlankLine() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        write(dir, [
            "METADATA": "Name: aiohttp\nVersion: 3.14.5\nSummary: Asynchronous HTTP client.\n\nBody text ignored.\n",
        ])
        let meta = RuntimeInventory.readMetadata(dir.appendingPathComponent("METADATA"))
        XCTAssertEqual(meta.name, "aiohttp")
        XCTAssertEqual(meta.version, "3.14.5")
        XCTAssertEqual(meta.summary, "Asynchronous HTTP client.")
        try? FileManager.default.removeItem(at: dir)
    }

    func testMetadataMissingFileReturnsNilFields() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let meta = RuntimeInventory.readMetadata(dir.appendingPathComponent("METADATA"))
        XCTAssertNil(meta.name)
        XCTAssertNil(meta.version)
        XCTAssertNil(meta.summary)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: RECORD

    func testRecordBytesSumsLastColumn() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        write(dir, [
            "RECORD": "a/b.py,sha256=xxx,100\na/c.py,sha256=yyy,200\nRECORD,,\n",
        ])
        XCTAssertEqual(RuntimeInventory.recordBytes(
            dir.appendingPathComponent("RECORD")), 300)
        try? FileManager.default.removeItem(at: dir)
    }

    func testRecordMissingFileReturnsZero() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertEqual(RuntimeInventory.recordBytes(
            dir.appendingPathComponent("RECORD")), 0)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: scanDependencies

    func testScanDependenciesReadsDistInfoDirectories() {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        write(site.appendingPathComponent("aiohttp-3.14.5.dist-info"), [
            "METADATA": "Name: aiohttp\nVersion: 3.14.5\nSummary: HTTP.\n",
            "RECORD": "a.py,,100\n",
        ])
        write(site.appendingPathComponent("pandas-3.0.5.dist-info"), [
            "METADATA": "Name: pandas\nVersion: 3.0.5\nSummary: Data.\n",
            "RECORD": "b.py,,200\n",
        ])
        // 非 dist-info 目录应被忽略
        write(site.appendingPathComponent("some_module"), ["x.py": ""])

        let deps = RuntimeInventory.scanDependencies(sitePackages: site)
        XCTAssertEqual(deps.count, 2)
        XCTAssertEqual(deps.map(\.name), ["aiohttp", "pandas"])
        XCTAssertEqual(deps.map(\.version), ["3.14.5", "3.0.5"])
        XCTAssertEqual(deps.map(\.bytes), [100, 200])
        XCTAssertEqual(deps.map(\.summary), ["HTTP.", "Data."])
        // 路径指向各自的 dist-info 目录
        XCTAssertTrue(deps.allSatisfy { $0.path.hasSuffix(".dist-info") })
        XCTAssertTrue(deps[0].path.contains("aiohttp-3.14.5.dist-info"))
        XCTAssertTrue(deps[1].path.contains("pandas-3.0.5.dist-info"))

        try? FileManager.default.removeItem(at: site)
    }

    func testScanDependenciesEmptyWhenSiteMissing() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("no-such-" + UUID().uuidString)
        XCTAssertTrue(RuntimeInventory.scanDependencies(sitePackages: missing).isEmpty)
    }

    // MARK: 版本比较

    func testCompareVersionsOrdering() {
        XCTAssertLessThan(RuntimeInventory.Requirement.compareVersions("3.14.5", "3.14.6"), 0)
        XCTAssertGreaterThan(RuntimeInventory.Requirement.compareVersions("3.14.6", "3.14.5"), 0)
        XCTAssertEqual(RuntimeInventory.Requirement.compareVersions("3.14.5", "3.14.5"), 0)
    }

    func testCompareVersionsWithPostRelease() {
        XCTAssertLessThan(
            RuntimeInventory.Requirement.compareVersions("1.0.5.post0", "1.1"), 0)
        XCTAssertGreaterThan(
            RuntimeInventory.Requirement.compareVersions("2.9.0.post0", "2.8.9"), 0)
    }

    func testCompareVersionsNumericSegmentBeatsString() {
        // 数字段优先：3.14.5 的 3 大于 "post" 段
        XCTAssertGreaterThan(
            RuntimeInventory.Requirement.compareVersions("3.14.5", "post0"), 0)
    }

    // MARK: 要求解析与满足判定

    func testParseRequirementsRange() {
        let list = RuntimeInventory.parseRequirements(text: "pandas>=3.0.5,<4\nnumpy>=2.4.6,<3\n")
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].name, "pandas")
        XCTAssertEqual(list[0].specifier, ">=3.0.5,<4")
        XCTAssertEqual(list[0].lower, "3.0.5")
        XCTAssertEqual(list[0].upper, "4")
        XCTAssertEqual(list[1].name, "numpy")
        XCTAssertEqual(list[1].lower, "2.4.6")
        XCTAssertEqual(list[1].upper, "3")
    }

    func testParseRequirementsSkipsCommentsAndBlanks() {
        let list = RuntimeInventory.parseRequirements(text: "# comment\n\nnumpy>=2.4.6,<3\n")
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].name, "numpy")
    }

    func testRequirementSatisfiedByVersion() {
        let req = RuntimeInventory.Requirement(
            name: "pandas", specifier: ">=3.0.5,<4", lower: "3.0.5", upper: "4", exact: nil)
        XCTAssertTrue(req.isSatisfied(by: "3.0.5"))
        XCTAssertTrue(req.isSatisfied(by: "3.9.0"))
        XCTAssertFalse(req.isSatisfied(by: "3.0.4"))
        XCTAssertFalse(req.isSatisfied(by: "4.0.0"))
    }

    func testRequirementExactMatch() {
        let req = RuntimeInventory.Requirement(
            name: "x", specifier: "==1.2.3", lower: nil, upper: nil, exact: "1.2.3")
        XCTAssertTrue(req.isSatisfied(by: "1.2.3"))
        XCTAssertFalse(req.isSatisfied(by: "1.2.4"))
    }

    func testCanonicalNameNormalizesSeparators() {
        XCTAssertEqual(RuntimeInventory.Requirement.canonical("typing_extensions"), "typing-extensions")
        XCTAssertEqual(RuntimeInventory.Requirement.canonical("PyJWT"), "pyjwt")
        XCTAssertEqual(RuntimeInventory.Requirement.canonical("a.b-c"), "a-b-c")
    }

    // MARK: minor 提取（运行时要求的比较基准）

    func testMinorExtractsFirstTwoSegments() {
        XCTAssertEqual(RuntimeInventory.minor(of: "3.14.5"), "3.14")
        XCTAssertEqual(RuntimeInventory.minor(of: "3.14"), "3.14")
        XCTAssertEqual(RuntimeInventory.minor(of: "4"), "4")
    }

    // MARK: 只设下界的口径

    /// 构建期不再给上界：更高的版本（含跨主版本）都算满足。
    func testRequirementLowerBoundOnlyAcceptsAnyHigherVersion() {
        let req = RuntimeInventory.Requirement(
            name: "pandas", specifier: ">=3.0.5", lower: "3.0.5", upper: nil, exact: nil)
        XCTAssertTrue(req.isSatisfied(by: "3.0.5"))
        XCTAssertTrue(req.isSatisfied(by: "3.9.0"))
        XCTAssertTrue(req.isSatisfied(by: "4.2.1"))
        XCTAssertFalse(req.isSatisfied(by: "3.0.4"))
    }

    /// 显式上界仍生效（解析保留 `<=` / `<`，兼容以后可能写死的上界）。
    func testRequirementUpperBoundStillEnforced() {
        let req = RuntimeInventory.Requirement(
            name: "x", specifier: ">=1,<2", lower: "1", upper: "2", exact: nil)
        XCTAssertTrue(req.isSatisfied(by: "1.9"))
        XCTAssertFalse(req.isSatisfied(by: "2.0"))
    }
}
