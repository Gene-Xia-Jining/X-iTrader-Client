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

        try? FileManager.default.removeItem(at: site)
    }

    func testScanDependenciesEmptyWhenSiteMissing() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("no-such-" + UUID().uuidString)
        XCTAssertTrue(RuntimeInventory.scanDependencies(sitePackages: missing).isEmpty)
    }
}
