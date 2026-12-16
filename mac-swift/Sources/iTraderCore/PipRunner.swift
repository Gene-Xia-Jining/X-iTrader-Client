import Foundation

/// 依赖检测与安装：把 pip 当子进程用，不自己解析依赖树。
///
/// 版本约束只设下界（`pandas>=3.0.5`），没有上界：用户机器上已有更高版本就复用，
/// 需要安装时 pip 自己算满足要求的最新版。由 pip 判定「已满足 / 需安装」：
/// - 检测：`pip install --dry-run --report <json>`，`install` 数组为空即齐全；
/// - 安装：`pip install --user --break-system-packages`。
///
/// 没有上界意味着最新版可能与应用不兼容，因此安装后由调用方跑一次导入探针；
/// 探针失败可回退到包内的 `requirements.lock`（构建期验证过的精确版本）。
///
/// 两个必须知道的坑：
/// 1. `--dry-run` 退出码恒为 0，不能据退出码判断，只能读报告；
/// 2. 运行时自带 `EXTERNALLY-MANAGED`（uv 打的标记），不加
///    `--break-system-packages` 会被 PEP 668 拦下——而这里装的正是
///    「系统外」的用户目录，语义上是对的。
public enum PipRunner {
    public enum Failure: LocalizedError {
        case reportMissing
        case pipFailed(String)

        public var errorDescription: String? {
            switch self {
            case .reportMissing: return "依赖检测报告缺失，pip 可能未正常运行"
            case .pipFailed(let msg): return msg
            }
        }
    }

    /// 缺失依赖的摘要。
    public struct Missing {
        public let count: Int
        public let downloadBytes: Int64
        /// 「pandas, numpy 等 12 个包」
        public let summary: String
        /// 需要安装的包名（全量，供界面逐项列出）
        public let names: [String]
    }

    /// 检测：返回需要安装的包。
    ///
    /// 用 `--no-deps`：包内 requirements 是**完整的锁定清单**（含全部传递依赖），
    /// 不需要 pip 再解析依赖树。这不只是提速——tqsdk 声明了 `Requires-Dist: scipy`，
    /// 不带 `--no-deps` 时 pip 会把 99M 的 scipy 装进来，既遮蔽 code/src/sitecustomize.py
    /// 的 stub，又让包体白涨一倍。
    public static func missingPackages(python: URL, requirements: URL) async throws -> Missing {
        let report = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtrader-dep-report-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: report) }

        let (status, stderr) = try await runCapturingStderr(
            python: python,
            arguments: [
                // 不用 --quiet：体积只能从 pip 的 "Downloading ... (12.3 MB)" 行拿到
                "-m", "pip", "install", "--dry-run", "--no-deps",
                "--report", report.path,
                "--disable-pip-version-check",
                "--index-url", AppSettings.pipIndexURL,
                "-r", requirements.path,
            ]
        )
        guard FileManager.default.fileExists(atPath: report.path) else {
            throw Failure.reportMissing
        }
        let data = try Data(contentsOf: report)
        let parsed = try JSONDecoder().decode(PipReport.self, from: data)
        let items = parsed.install
        guard !items.isEmpty else {
            return Missing(count: 0, downloadBytes: 0, summary: "无", names: [])
        }
        // 报告里没有文件大小（archive_info 只给 hash），体积从 pip 的下载提示行累加：
        //   "Downloading .../pandas-3.0.5-...whl (12.3 MB)"
        // 拿不到就退化为 0，UI 只是不显示体积，不影响安装。
        let measured = parseDownloadBytes(stderr)
        let names = items.map(\.metadata.name).sorted()
        // 体积只是给弹窗一个量级参考：pip 用缓存时没有 Downloading 行，
        // 拿不到就按包数粗估（实测 48 个包约 185MB 装完、~70MB 下载）。
        let bytes = measured > 0 ? measured : Int64(items.count) * 1_500_000
        let preview = names.prefix(3).joined(separator: "、")
        let summary = names.count <= 3
            ? preview
            : "\(preview) 等 \(names.count) 个包"
        return Missing(count: items.count, downloadBytes: bytes, summary: summary, names: names)
    }

    /// 从 pip 输出里累加 `(12.3 MB)` / `(140 kB)` 形式的体积。
    nonisolated static func parseDownloadBytes(_ text: String) -> Int64 {
        var total: Double = 0
        for line in text.split(whereSeparator: \.isNewline) {
            guard line.contains("Downloading") || line.contains("Using cached") else { continue }
            guard let open = line.lastIndex(of: "("),
                  let close = line.lastIndex(of: ")"),
                  open < close else { continue }
            let inner = line[line.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            let parts = inner.split(separator: " ")
            guard parts.count == 2, let value = Double(parts[0]) else { continue }
            switch parts[1].lowercased() {
            case "kb": total += value * 1024
            case "mb": total += value * 1024 * 1024
            case "gb": total += value * 1024 * 1024 * 1024
            case "b": total += value
            default: break
            }
        }
        return Int64(total)
    }

    /// 安装：`--user` 落到解释器自己的 user site（`~/.local/lib/python3.14/...`），
    /// 同运行时家族的其他应用可直接复用。
    ///
    /// - `upgrade`：`--upgrade`，把已装但低于下界的包升到满足要求的最新版；
    ///   不带时 pip 只在缺包时安装（首次安装与回退到 lock 都用它）。
    /// - `exact`：按 `==` 精确安装（回退到 `requirements.lock` 时用 true）。
    ///
    /// `--no-deps` 与检测一致：requirement 清单已含全部传递依赖，跳过解析
    /// 可避免 pip 把 tqsdk 声明的 scipy（99M）装回来。
    public static func install(
        python: URL, requirements: URL, upgrade: Bool = false, exact: Bool = false,
        progress: @escaping @Sendable (String) -> Void
    ) async throws {
        var arguments = [
            "-m", "pip", "install",
            "--user", "--break-system-packages", "--no-deps",
            "--disable-pip-version-check", "--progress-bar", "off",
            "--no-warn-script-location",
            "--index-url", AppSettings.pipIndexURL,
            "-r", requirements.path,
        ]
        // 精确回退必须 force-reinstall：同版本已被 pip 视为满足，不会重装
        if exact { arguments.insert("--force-reinstall", at: 3) }
        if upgrade { arguments.insert("--upgrade", at: 3) }

        let process = Process()
        process.executableURL = python
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let collector = LogCollector()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            collector.append(text)
            // 只把可读的阶段名递给 UI：pip 原始行又长又带 URL，直接上屏很丑。
            // 失败时仍能从 collector 的尾部还原真实输出（见下面的报错）。
            if let label = Self.stageLabel(from: text) { progress(label) }
        }

        try process.run()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in cont.resume() }
        }
        pipe.fileHandleForReading.readabilityHandler = nil

        guard process.terminationStatus == 0 else {
            let tail = collector.tail(12)
            throw Failure.pipFailed("pip 退出码 \(process.terminationStatus)\n\(tail)")
        }
        progress("依赖安装完成")
    }

    /// 把 pip 的输出行翻译成一句可读的阶段说明；认不出返回 nil（不打扰界面）。
    nonisolated static func stageLabel(from text: String) -> String? {
        for raw in text.split(whereSeparator: \.isNewline).reversed() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("Collecting ") {
                let name = line.dropFirst("Collecting ".count)
                    .split(separator: " ").first.map(String.init) ?? ""
                return name.isEmpty ? "正在下载依赖…" : "正在下载 \(name)…"
            }
            if line.contains("Installing collected packages") { return "正在安装依赖…" }
            if line.hasPrefix("Successfully installed") { return "依赖安装完成" }
        }
        return nil
    }

    // MARK: - 导入探针

    /// 探针结果：退出码与合并后的输出（stdout + stderr）。
    public struct ProbeResult: Sendable {
        public let ok: Bool
        public let output: String
    }

    /// 用解释器跑一段导入脚本，验证依赖装完能否被后端导入。
    ///
    /// `code` 作为 `sys.argv[1]` 传给脚本（脚本自己 `sys.path.insert`），
    /// 不走环境变量——运行时以 `-E` 启动时会忽略 `PYTHONPATH`。
    public static func runProbe(
        python: URL, code: URL, script: String
    ) async throws -> ProbeResult {
        let process = Process()
        process.executableURL = python
        process.arguments = ["-E", "-X", "utf8", "-c", script, code.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        // 探针最长等 120 秒：导入 pandas/tqsdk 在冷盘上可能较慢
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: timeout)
        defer { timeout.cancel() }

        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        return ProbeResult(ok: process.terminationStatus == 0, output: output)
    }

    // MARK: - 子进程

    private static func runCapturingStderr(
        python: URL, arguments: [String]
    ) async throws -> (Int32, String) {
        let process = Process()
        process.executableURL = python
        process.arguments = arguments
        let errPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errPipe
        let collector = LogCollector()
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty { collector.append(String(decoding: data, as: UTF8.self)) }
        }
        try process.run()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in cont.resume() }
        }
        errPipe.fileHandleForReading.readabilityHandler = nil
        return (process.terminationStatus, collector.all())
    }
}

/// pip 报告 JSON 的最小映射（只取用到的字段）。
private struct PipReport: Decodable {
    struct Item: Decodable {
        struct Metadata: Decodable { let name: String }
        let metadata: Metadata
    }
    let install: [Item]
}

/// 增量收集子进程输出，末尾若干行用于报错。
private final class LogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""

    func append(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        buffer += text
        if buffer.count > 64_000 { buffer = String(buffer.suffix(32_000)) }
    }

    func tail(_ lines: Int) -> String {
        lock.lock(); defer { lock.unlock() }
        return buffer.split(whereSeparator: \.isNewline).suffix(lines).joined(separator: "\n")
    }

    func all() -> String {
        lock.lock(); defer { lock.unlock() }
        return buffer
    }
}

/// 运行期可调的设置（索引源）。与后端同源，方便国内网络。
public enum AppSettings {
    /// 依赖安装索引。与 build-mac.sh 构建期一致（清华镜像），避免运行时慢到超时。
    public static let pipIndexURL = "https://pypi.tuna.tsinghua.edu.cn/simple"
}
