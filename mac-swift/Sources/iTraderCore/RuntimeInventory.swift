import Foundation

/// 运行环境清单：解释器与已装依赖的可读快照，并与构建期要求清单对比。
///
/// 用途是「设置 → 运行环境」页：把壳实际使用的解释器、全部依赖（名称 / 版本 /
/// 体积 / 简介）逐个列出来，同时标注构建期 requirements.txt 的约束要求，
/// 给出「已满足 / 未安装 / 版本不符」的结论。
///
/// 依赖来源是 user site 里的 `*.dist-info`——pip 自己写下的安装记录，
/// 比重新解析 requirements 更贴近「机器上真实装了什么」。要求来源是包内
/// requirements.txt（构建期生成的区间约束）。两边对比即「要求 vs 现状」。
///
/// 与安装判定（`EnvironmentInstaller`）职责分开：那边只关心「缺不缺」，
/// 这边只关心「有什么 + 是否满足要求」，两者互不影响。
public struct RuntimeInventory: Sendable {

    /// 单个依赖相对其要求的满足状态。
    public enum Status: String, Sendable {
        case satisfied     // 已装且版本满足要求
        case missing       // 要求里有但未安装
        case outOfRange    // 已装但版本不满足要求
        case notRequired   // 已装但不在要求清单（共享安装，由其他应用带入）
    }

    /// 构建期生成的一条依赖要求（requirements.txt 的一行）。
    public struct Requirement: Equatable, Sendable {
        public let name: String          // 原样名，如 typing-inspection
        public let specifier: String     // 原始约束串，如 ">=3.0.5,<4"
        public let lower: String?        // >= 下界（含）
        public let upper: String?        // < 上界（不含）
        public let exact: String?        // == 精确版本

        /// PEP 503 规范化名：小写、`-`/`_`/`.` 归一为 `-`，用于跨来源匹配。
        public var canonicalName: String { Self.canonical(name) }

        /// 给定已装版本是否满足本要求。
        ///
        /// 构建期清单只设下界（`>=x`），没有上界：同 minor 的更高版本都算满足。
        /// 仍保留 `<=` / `<` 的解析，是为了兼容可能出现的显式上界写法。
        public func isSatisfied(by version: String) -> Bool {
            if let exact {
                return Self.compareVersions(version, exact) == 0
            }
            if let lower, Self.compareVersions(version, lower) < 0 { return false }
            if let upper, Self.compareVersions(version, upper) >= 0 { return false }
            return true
        }

        /// PEP 503 规范化：连续分隔符合并为一个 `-`，小写。
        public static func canonical(_ name: String) -> String {
            var out = ""
            var lastSep = false
            for ch in name.lowercased() {
                if ch == "-" || ch == "_" || ch == "." {
                    if !lastSep { out.append("-") }
                    lastSep = true
                } else {
                    out.append(ch)
                    lastSep = false
                }
            }
            return out
        }

        /// 版本比较：按 `.` 分段，数字段数值比较，非数字段字典序，数字段优先。
        ///
        /// 覆盖本清单实际出现的格式（`3.14.5`、`1.0.5.post0`、`2026.7.22`、`18`），
        /// 不做 PEP 440 全量解析——约束只有区间下界/上界，够用即可。
        public static func compareVersions(_ a: String, _ b: String) -> Int {
            let sa = a.split(separator: ".").map(String.init)
            let sb = b.split(separator: ".").map(String.init)
            let n = max(sa.count, sb.count)
            for i in 0..<n {
                let va = i < sa.count ? sa[i] : ""
                let vb = i < sb.count ? sb[i] : ""
                let ia = Int(va)
                let ib = Int(vb)
                if let i1 = ia, let i2 = ib {
                    if i1 != i2 { return i1 < i2 ? -1 : 1 }
                } else if ia != nil || ib != nil {
                    // 一段是数字、一段不是：数字段优先（版本号主体在数字段上）
                    return ia != nil ? 1 : -1
                } else if va != vb {
                    return va < vb ? -1 : 1
                }
            }
            return 0
        }
    }

    public struct Dependency: Identifiable, Sendable {
        /// 规范化包名（METADATA 的 Name，展示用）
        public let name: String
        public let version: String
        /// 占用字节数（该 dist-info 的 RECORD 所列文件的体积之和）
        public let bytes: Int64
        /// METADATA 的 Summary 字段，拿不到时为空串
        public let summary: String
        /// 安装目录（user site 下的 dist-info 目录绝对路径）
        public let path: String
        /// 该包在要求清单里的约束；不在清单里时为 nil
        public let requirement: Requirement?
        /// 相对要求的现状结论
        public let status: Status

        public var id: String { name }
    }

    /// 解释器是否可用；nil 表示运行时未装
    public let pythonURL: URL?
    /// 构建期锁定的解释器版本（要求），如 `3.14.3`
    public let pythonVersion: String
    /// 实际解释器解析到的完整版本，如 `3.14.5`；探测失败为 nil
    public let pythonActualVersion: String?
    /// 运行时目录实体的字节数；未装为 nil
    public let runtimeBytes: Int64?
    /// 依赖安装目录（解释器的标准 user site）
    public let sitePackagesURL: URL
    /// 按名称排序的依赖清单（含要求与状态）
    public let dependencies: [Dependency]
    /// 构建期要求清单
    public let requirements: [Requirement]
    /// 是否成功读到要求清单；false 时不做对比，只展示已装项
    public let requirementsAvailable: Bool

    public var dependencyBytes: Int64 {
        dependencies.reduce(0) { $0 + $1.bytes }
    }

    public var installed: Bool { pythonURL != nil }

    /// 运行时要求：只设下界（3.14.3）。同 minor 的更高补丁版 ABI 兼容（cp314），
    /// 换成满足下界的任意版本都算满足；换 minor 才需要重装。
    public var pythonRequirementSpecifier: String {
        ">=\(pythonVersion)"
    }

    /// 运行时现状：真实解析到的版本；探测失败时退回最低要求版本
    public var pythonCurrentVersion: String? {
        guard pythonURL != nil else { return nil }
        return pythonActualVersion ?? pythonVersion
    }

    /// 运行时相对要求的结论：未装 / 低于下界或 minor 不符 / 满足
    public var pythonStatus: Status {
        guard pythonURL != nil else { return .missing }
        let current = pythonActualVersion ?? pythonVersion
        guard Self.minor(of: current) == RuntimeEnvironment.pythonMinor else { return .outOfRange }
        return Requirement.compareVersions(current, pythonVersion) >= 0
            ? .satisfied : .outOfRange
    }

    /// "3.14.5" -> "3.14"；取不到返回空串
    static func minor(of version: String) -> String {
        let parts = version.split(separator: ".")
        guard parts.count >= 2 else { return version }
        return "\(parts[0]).\(parts[1])"
    }

    // MARK: - 结论

    /// 要求清单里未满足的项数（未安装 + 版本不符），不含运行时
    public var unmetDependencyCount: Int {
        requirements.filter { req in
            guard let dep = depFor(req) else { return true }
            return dep.status != .satisfied
        }.count
    }

    /// 全部要求项数：依赖要求 + 运行时 1 项
    public var totalRequirementCount: Int {
        requirements.count + 1
    }

    /// 未满足总项数（含运行时）
    public var unmetCount: Int {
        unmetDependencyCount + (pythonStatus == .satisfied ? 0 : 1)
    }

    /// 要求清单里未安装的项数（不含运行时）
    public var missingCount: Int {
        requirements.filter { req in depFor(req) == nil }.count
    }

    /// 要求清单里已装但版本不符的项数（不含运行时）
    public var outOfRangeCount: Int {
        requirements.filter { req in depFor(req)?.status == .outOfRange }.count
    }

    /// 要求清单是否全部满足
    public var allSatisfied: Bool {
        requirements.allSatisfy { req in depFor(req)?.status == .satisfied }
    }

    /// 按规范化名取该要求对应的已装依赖
    private func depFor(_ req: Requirement) -> Dependency? {
        dependencies.first { $0.requirement?.canonicalName == req.canonicalName }
    }

    // MARK: - 扫描

    /// 扫描当前环境。纯文件系统读取，可能因磁盘 IO 略慢，调用方应在后台线程跑。
    public static func scan() -> RuntimeInventory {
        let python = RuntimeEnvironment.pythonURL
        let site = RuntimeEnvironment.userSiteRoot()

        // 运行时目录按解释器实际所在的版本取，这样动态装到 3.14.11 时体积统计
        // 也指向那个目录，而不是构建期锁定的 3.14.3。
        // 变量不能叫 runtimeDirectory：会遮蔽同名静态方法，闭包里调用即编译失败。
        let runtimeDir = python.map { runtimeDirectory(of: $0) }
            ?? RuntimeEnvironment.runtimeDirectory

        let (requirements, available) = loadRequirements()
        let installed = scanDependencies(sitePackages: site)

        // 逐个已装包匹配要求并判定状态：有要求则判满足/超界，无要求则记为共享安装
        let dependencies = installed.map { pkg in
            let req = requirements.first { $0.canonicalName == Requirement.canonical(pkg.name) }
            let status: Status = {
                guard let req else { return .notRequired }
                guard req.isSatisfied(by: pkg.version) else { return .outOfRange }
                return .satisfied
            }()
            return Dependency(
                name: pkg.name,
                version: pkg.version,
                bytes: pkg.bytes,
                summary: pkg.summary,
                path: pkg.path,
                requirement: req,
                status: status
            )
        }.sorted { (lhs: Dependency, rhs: Dependency) in
            lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        return RuntimeInventory(
            pythonURL: python,
            pythonVersion: RuntimeEnvironment.pythonVersion,
            pythonActualVersion: python.flatMap(probeInterpreterVersion),
            runtimeBytes: python == nil ? nil : directorySize(runtimeDir),
            sitePackagesURL: site,
            dependencies: dependencies,
            requirements: requirements,
            requirementsAvailable: available
        )
    }

    /// 解释器所在运行时目录（`<root>/cpython-<版本>-<平台>`），用于统计体积。
    /// 路径形如 `<uv>/python/cpython-3.14.11-macos-aarch64-none/bin/python3.14`。
    static func runtimeDirectory(of python: URL) -> URL {
        // bin/ 的上一级就是运行时根
        python.deletingLastPathComponent().deletingLastPathComponent()
    }

    /// 让解释器自报版本（`sys.version_info` → `3.14.5`），失败返回 nil。
    ///
    /// 展示「要求 vs 现状」时现状必须是真实版本：uv 的浮动软链可能指向任意
    /// 3.14.x，与构建期锁定的 3.14.3 不一定相同。
    static func probeInterpreterVersion(python: URL) -> String? {
        let process = Process()
        process.executableURL = python
        process.arguments = [
            "-E", "-c",
            "import sys; print('%d.%d.%d' % sys.version_info[:3])",
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// 扫描 user site 下的 `*.dist-info`，得到已装依赖清单。
    ///
    /// 体积来自 RECORD（pip 逐文件写的相对路径），读不到时退化为 0——
    /// 只是少一个数字，不影响清单本身。返回的 Dependency 不带要求（要求由
    /// scan() 统一匹配判定）。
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
                bytes: recordBytes(entry.appendingPathComponent("RECORD")),
                summary: metadata.summary ?? "",
                path: entry.path,
                requirement: nil,
                status: .notRequired
            ))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// 读取包内 requirements.txt 并解析成约束清单。读不到返回空清单。
    public static func loadRequirements() -> ([Requirement], Bool) {
        guard let url = BundledPlan.requirements(),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ([], false)
        }
        let list = parseRequirements(text: text)
        return (list, list.count > 0)
    }

    /// 解析 requirements.txt：每行 `name<spec>[,<spec>...]`。
    ///
    /// 只取构建期实际会生成的 `>=` / `<` / `==`；其余操作符（`~=`、`!=` 等）
    /// 在这里忽略，由 pip 在安装时处理，展示层不重复实现。
    public static func parseRequirements(text: String) -> [Requirement] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
            // 找第一个约束字符，前面是包名
            guard let idx = line.firstIndex(where: { "<>=!~".contains($0) }) else { return nil }
            let name = String(line[..<idx]).trimmingCharacters(in: .whitespaces)
            let specifier = String(line[idx...]).trimmingCharacters(in: .whitespaces)

            var lower: String?
            var upper: String?
            var exact: String?
            for part in specifier.split(separator: ",") {
                let p = part.trimmingCharacters(in: .whitespaces)
                guard !p.isEmpty else { continue }
                if p.hasPrefix(">=") {
                    lower = String(p.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                } else if p.hasPrefix("<=") {
                    upper = String(p.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                } else if p.hasPrefix("==") {
                    exact = String(p.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                } else if p.hasPrefix("<") {
                    upper = String(p.dropFirst(1)).trimmingCharacters(in: .whitespaces)
                } else if p.hasPrefix(">") {
                    lower = String(p.dropFirst(1)).trimmingCharacters(in: .whitespaces)
                }
            }
            return Requirement(name: name, specifier: specifier, lower: lower, upper: upper, exact: exact)
        }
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
