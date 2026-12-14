import Foundation

/// 运行时下载与解压。
///
/// 用系统 `curl` 而不是 URLSession：壳没有 App Sandbox，curl 天然支持断点、
/// 进度回调和镜像重试；解压用 `tar`，install_only 包里带符号链接与执行位，
/// 交给 tar 才能原样保留。
public enum RuntimeDownloader {
    public enum Failure: LocalizedError {
        case downloadFailed(String)
        case checksumMismatch
        case unpackFailed(String)

        public var errorDescription: String? {
            switch self {
            case .downloadFailed(let msg): return "下载失败：\(msg)"
            case .checksumMismatch: return "下载文件校验失败（sha256 不匹配），请重试或检查网络"
            case .unpackFailed(let msg): return "解压失败：\(msg)"
            }
        }
    }

    /// 下载 → 校验 → 解压到 uv 的运行时目录，并补一条 uv 风格的浮动软链。
    public static func install(
        plan: RuntimePlan.Entry,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            try await performInstall(plan: plan, progress: progress)
        }.value
    }

    private static func performInstall(
        plan: RuntimePlan.Entry,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        let fm = FileManager.default
        let root = RuntimeEnvironment.uvPythonRoot
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let tmp = fm.temporaryDirectory.appendingPathComponent("xtrader-runtime-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let archive = tmp.appendingPathComponent("runtime.tar.gz")

        // ---- 下载（curl 带进度）----
        progress(0, "正在下载运行时…")
        try await runCurl(url: plan.url, to: archive, expectedBytes: plan.bytes, progress: progress)

        // ---- 校验 ----
        progress(1.0, "正在校验…")
        let actual = try sha256(of: archive)
        guard actual.lowercased() == plan.sha256.lowercased() else {
            throw Failure.checksumMismatch
        }

        // ---- 解压 ----
        try await runTool("/usr/bin/tar", ["-xzf", archive.path, "-C", tmp.path])

        let unpacked = tmp.appendingPathComponent(plan.topLevel)
        guard fm.fileExists(atPath: unpacked.path) else {
            throw Failure.unpackFailed("压缩包内未找到 \(plan.topLevel)/ 目录")
        }

        // ---- 落到最终位置：同卷 mv 才原子；目标已存在则先清掉（重装场景）----
        // 按清单里的版本号建目录：动态发现装的是新补丁版（如 3.14.11），
        // 不能写死成构建期锁定的 3.14.3。
        let target = RuntimeEnvironment.runtimeDirectory(for: plan.version)
        try? fm.removeItem(at: target)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: unpacked, to: target)

        // ---- 浮动软链 ----
        // `cpython-3.14-macos-aarch64-none` 是 uv 自己的解析入口，可能已经指向
        // 用户装过的另一个 3.14.x。**只在它不存在时**补建，绝不覆盖：
        // 覆盖会改变 uv 对「当前 3.14」的解析结果，连带影响用户其他 uv 工具。
        // 我们的运行时按完整版本号建目录、显式选路径，不依赖这条软链。
        let link = RuntimeEnvironment.floatingLink
        if !fm.fileExists(atPath: link.path) {
            try? fm.createSymbolicLink(at: link, withDestinationURL: target)
        }

        progress(1.0, "运行时安装完成")
    }

    private static func runCurl(
        url: String, to destination: URL, expectedBytes: Int64,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        // --progress-bar 把进度换成单行进度条（"#  12.3%  2.1M"），比默认的三行
        // 表格好解析；-N 关闭输出缓冲，保证进度能实时读到。
        process.arguments = [
            "-fL", "-N", "--progress-bar", "--retry", "2", "--connect-timeout", "20",
            "-o", destination.path, url,
        ]

        let pipe = Pipe()
        process.standardError = pipe   // curl 的进度走 stderr
        process.standardOutput = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }

        let reader = pipe.fileHandleForReading
        let progressQueue = DispatchQueue(label: "runtime-download-progress")
        reader.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            progressQueue.async {
                for line in text.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
                    if let parsed = parseProgressBar(String(line), expected: expectedBytes) {
                        progress(parsed.0, parsed.1)
                    }
                }
            }
        }

        try process.run()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            progressQueue.async {
                done.wait()
                cont.resume()
            }
        }
        reader.readabilityHandler = nil

        guard process.terminationStatus == 0 else {
            throw Failure.downloadFailed("curl 退出码 \(process.terminationStatus)")
        }
    }

    /// 解析 curl `--progress-bar` 的一行，形如：
    ///   `####################                                73.3%`
    /// 返回 (比例, 可读文本)；认不出返回 nil。
    nonisolated static func parseProgressBar(_ line: String, expected: Int64) -> (Double, String)? {
        guard let percentIdx = line.firstIndex(of: "%") else { return nil }
        let head = line[..<percentIdx]
        // 百分号向前取连续数字与小点
        let digits = head.reversed().prefix { $0.isNumber || $0 == "." }
        guard !digits.isEmpty, let percent = Double(String(digits.reversed())) else { return nil }
        let fraction = min(max(percent / 100.0, 0), 1.0)
        // 体积由 curl 只给了行数（每个 # 约 2%）、不给字节，用清单里的总大小换算
        let text: String
        if expected > 0 {
            let received = Double(expected) * fraction
            text = "正在下载 \(ByteCountFormatter.string(fromByteCount: Int64(received), countStyle: .file))"
                + " / \(ByteCountFormatter.string(fromByteCount: expected, countStyle: .file))"
        } else {
            text = "正在下载 \(Int(percent))%"
        }
        return (fraction, text)
    }

    private static func sha256(of url: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        process.arguments = ["-a", "256", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure.downloadFailed("sha256 计算失败")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: " ").first.map(String.init) ?? ""
    }

    private static func runTool(_ path: String, _ arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { proc in
                if proc.terminationStatus == 0 { cont.resume() }
                else { cont.resume(throwing: Failure.unpackFailed("\(path) 退出码 \(proc.terminationStatus)")) }
            }
            do { try process.run() } catch { cont.resume(throwing: error) }
        }
    }
}
