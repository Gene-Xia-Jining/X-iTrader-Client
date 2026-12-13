import Foundation

/// 运行环境清单：解释器与已装依赖的可读快照（纯读取，不做安装判定）。
///
/// 用途是「设置 → 运行环境」页：把壳实际使用的解释器、全部依赖（名称 / 版本 /
/// 体积 / 简介）逐个列出来。依赖来源是 user site 里的 `*.dist-info`——pip 自己
/// 写下的安装记录，比重新解析 requirements 更贴近「机器上真实装了什么」。
///
/// 与安装判定（`EnvironmentInstaller`）职责分开：那边只关心「缺不缺」，
/// 这边只关心「有什么」，两者互不影响。
public struct RuntimeInventory: Sendable {
    public struct Dependency: Identifiable, Sendable {
        /// 规范化包名（METADATA 的 Name，展示用）
        public let name: String
        public let version: String
        /// 占用字节数（该 dist-info 的 RECORD 所列文件的体积之和）
        public let bytes: Int64
        /// METADATA 的 Summary 字段，拿不到时为空串
        public let summary: String

        public var id: String { name }
    }

    /// 解释器是否可用；nil 表示运行时未装
    public let pythonURL: URL?
    public let pythonVersion: String
    /// 运行时目录实体的字节数；未装为 nil
    public let runtimeBytes: Int64?
    /// 依赖安装目录（解释器的标准 user site）
    public let sitePackagesURL: URL
    /// 按名称排序的依赖清单
    public let dependencies: [Dependency]

    public var dependencyBytes: Int64 {
        dependencies.reduce(0) { $0 + $1.bytes }
    }

    public var installed: Bool { pythonURL != nil }

    /// 扫描当前环境。纯文件系统读取，可能因磁盘 IO 略慢，调用方应在后台线程跑。
    public static func scan() -> RuntimeInventory {
        let python = RuntimeEnvironment.pythonURL
        let site = RuntimeEnvironment.userSiteRoot()

        // 运行时目录取锁定版本的实体目录（与版本展示一致）。解释器若由浮动链接
        // 指向其他 3.14.x，其实际目录可能与这里不同，但展示用锁定目录更稳定。
        let runtimeDirectory = RuntimeEnvironment.runtimeDirectory

        return RuntimeInventory(
            pythonURL: python,
            pythonVersion: RuntimeEnvironment.pythonVersion,
            runtimeBytes: python == nil ? nil : directorySize(runtimeDirectory),
            sitePackagesURL: site,
            dependencies: scanDependencies(sitePackages: site)
        )
    }

    /// 扫描 user site 下的 `*.dist-info`，得到已装依赖清单。
    ///
    /// 体积来自 RECORD（pip 逐文件写的相对路径），读不到时退化为 0——
    /// 只是少一个数字，不影响清单本身。
    public static func scanDependencies(sitePackages: URL) -> [Dependency] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: sitePackages, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }

        var result: [Dependency] = []
        for entry in entries where entry.pathExtension == "dist-info" {
            let metadata = readMetadata(entry.appendingPathComponent("METADATA"))
            let dirName = entry.deletingPathExtension().lastPathComponent
            let fallbackName = dirName.split(separator: "-").first.map(String.init) ?? dirName
            let fallbackVersion = dirName.split(separator: "-").dropFirst().first.map(String.init) ?? ""
            result.append(Dependency(
                name: metadata.name ?? fallbackName,
                version: metadata.version ?? fallbackVersion,
                bytes: recordBytes(
                    entry.appendingPathComponent("RECORD")
                ),
                summary: metadata.summary ?? ""
            ))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - METADATA / RECORD 解析

    struct Metadata {
        var name: String?
        var version: String?
        var summary: String?
    }

    /// METADATA 是 RFC 822 头：`Key: Value`，遇空行进入正文（正文这里不读）。
    /// internal 而非 private：同模块测试要直接验证这两个解析函数。
    static func readMetadata(_ url: URL) -> Metadata {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return Metadata() }
        var meta = Metadata()
        for line in text.split(whereSeparator: \.isNewline) {
            if line.isEmpty { break }   // 头部结束
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "Name": meta.name = value
            case "Version": meta.version = value
            case "Summary": meta.summary = value
            default: break
            }
        }
        return meta
    }

    /// 累加 RECORD 里列出的文件体积。每行格式：`相对路径,sha256=...,长度`。
    /// internal 而非 private：同模块测试要直接验证这个解析函数。
    static func recordBytes(_ record: URL) -> Int64 {
        guard let text = try? String(contentsOf: record, encoding: .utf8) else { return 0 }
        var total: Int64 = 0
        for line in text.split(whereSeparator: \.isNewline) {
            guard let comma = line.lastIndex(of: ",") else { continue }
            if let size = Int64(line[line.index(after: comma)...].trimmingCharacters(in: .whitespaces)),
               size > 0 {
                total += size
            }
        }
        return total
    }

    /// 目录（含子孙文件）的字节数。用于展示运行时体积。
    static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }
}
