import Foundation

/// 运行时最新版本的在线发现。
///
/// `runtime-plan.json` 是构建期写死的精确版本（含 sha256），只能装那一个版本。
/// 用户要求「运行时只设最小版本、可以装最新」，于是这里在启动检查时顺带问一次
/// 上游：拿 python-build-standalone 的最新 release tag，再从该 release 的
/// `SHA256SUMS` 里挑出平台匹配、3.14.x 里补丁号最大的资产。
///
/// 为什么不用 GitHub API：`/releases/latest` 的 JSON 接口按 IP 限流（实测直接
/// 403），而 release 页面重定向与 `SHA256SUMS` 是普通下载链接，不受影响。
///
/// 校验链保持完整：sha256 取自同一 release 的 `SHA256SUMS`，与资产同源。
public enum RuntimeDiscovery {

    /// `releases/latest` 的 302 目标即最新 tag（如 `20261211`）。
    static let latestReleaseURL = "https://github.com/astral-sh/python-build-standalone/releases/latest"
    static let downloadBase = "https://github.com/astral-sh/python-build-standalone/releases/download"

    public enum Failure: LocalizedError {
        case noReleaseTag
        case sumsUnavailable
        case noMatchingAsset
        case sizeUnavailable

        public var errorDescription: String? {
            switch self {
            case .noReleaseTag: return "无法解析运行时的最新发布版本"
            case .sumsUnavailable: return "无法下载运行时校验清单"
            case .noMatchingAsset: return "最新发布中找不到匹配本平台的 3.14 运行时"
            case .sizeUnavailable: return "无法获取运行时压缩包体积"
            }
        }
    }

    /// 查一次最新运行时。失败返回 nil，调用方退回包内清单的精确版本。
    ///
    /// `minimum` 是最低要求（如 `3.14.3`）：低于它的资产不候选。只接受同一 minor，
    /// 换 minor 会改变 wheel 的 ABI tag（cp314），不能跨。
    public static func discoverLatest(minimum: String) async -> RuntimePlan.Entry? {
        await Task.detached(priority: .utility) {
            try? performDiscover(minimum: minimum)
        }.value
    }

    static func performDiscover(minimum: String) throws -> RuntimePlan.Entry {
        guard let tag = try latestTag() else { throw Failure.noReleaseTag }
        guard let sums = try fetchSums(tag: tag) else { throw Failure.sumsUnavailable }

        let platform = platformSuffix()
        let minor = minorPrefix(of: minimum)          // "3.14"
        let pattern = try NSRegularExpression(
            pattern: "^cpython-([0-9]+\\.[0-9]+\\.[0-9]+)\\+[^-]+-\(platform)-install_only\\.tar\\.gz$")

        var best: (version: String, sha: String, asset: String)?
        for (sha, asset) in sums {
            let range = NSRange(asset.startIndex..., in: asset)
            guard let match = pattern.firstMatch(in: asset, range: range),
                  let versionRange = Range(match.range(at: 1), in: asset) else { continue }
            let version = String(asset[versionRange])
            // 只收同一 minor 且不低于最低要求的版本
            guard minorPrefix(of: version) == minor,
                  RuntimeInventory.Requirement.compareVersions(version, minimum) >= 0 else { continue }
            if let current = best,
               RuntimeInventory.Requirement.compareVersions(version, current.version) <= 0 {
                continue
            }
            best = (version, sha, asset)
        }

        guard let best else { throw Failure.noMatchingAsset }
        let url = "\(downloadBase)/\(tag)/\(best.asset)"
        guard let bytes = try remoteSize(url: url) else { throw Failure.sizeUnavailable }
        return RuntimePlan.Entry(
            version: best.version,
            url: url,
            sha256: best.sha,
            bytes: bytes,
            topLevel: "python")
    }

    // MARK: - 上游查询

    /// 跟随 `/releases/latest` 的重定向，末段路径就是 tag。
    static func latestTag() throws -> String? {
        let effective = try runTool(
            "/usr/bin/curl",
            ["-sIL", "-o", "/dev/null", "-w", "%{url_effective}", latestReleaseURL])
        let trimmed = effective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let tag = (trimmed as NSString).lastPathComponent
        return tag.isEmpty || tag == "latest" ? nil : tag
    }

    /// `SHA256SUMS` 每行 `<sha256>  <文件名>`。
    static func fetchSums(tag: String) throws -> [(sha: String, asset: String)]? {
        let text = try runTool(
            "/usr/bin/curl",
            ["-sL", "--max-time", "60", "\(downloadBase)/\(tag)/SHA256SUMS"])
        let pairs = text.split(whereSeparator: \.isNewline).compactMap { line -> (String, String)? in
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                .filter { !$0.isEmpty }
            guard parts.count == 2 else { return nil }
            return (String(parts[0]), String(parts[1]))
        }
        return pairs.isEmpty ? nil : pairs
    }

    /// 资产体积：HEAD 跟随重定向后的 Content-Length（分块响应可能没有）。
    static func remoteSize(url: String) throws -> Int64? {
        let headers = try runTool("/usr/bin/curl", ["-sIL", "--max-time", "60", url])
        for raw in headers.split(whereSeparator: \.isNewline).reversed() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.lowercased().hasPrefix("content-length:") else { continue }
            let value = line.dropFirst("content-length:".count)
                .trimmingCharacters(in: .whitespaces)
            if let size = Int64(value), size > 0 { return size }
        }
        return nil
    }

    /// python-build-standalone 的资产平台段。
    static func platformSuffix() -> String {
        #if arch(arm64)
        return "aarch64-apple-darwin"
        #else
        return "x86_64-apple-darwin"
        #endif
    }

    static func minorPrefix(of version: String) -> String {
        let parts = version.split(separator: ".")
        guard parts.count >= 2 else { return version }
        return "\(parts[0]).\(parts[1])"
    }

    // MARK: - 子进程

    private static func runTool(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure.sumsUnavailable
        }
        return String(decoding: data, as: UTF8.self)
    }
}
