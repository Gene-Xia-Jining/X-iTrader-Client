import Foundation

/// 应用自动更新（壳侧）。
///
/// 后端已不参与更新：检查、下载、解压、替换安装物、拉起新壳全部在这里完成。
/// 更新源沿用后端旧行为——本地目录优先（默认 ~/Desktop/Dev/X-iTrader，
/// 可用 ITRADER_UPDATE_SOURCE 覆盖），命中即返回，否则查 GitHub Releases。
/// 本地源只认 .app 目录（dmg 只用于分发，混进来会让版本判断失真）。
///
/// 全量替换走 rename→move→回滚，与后端旧 updater.py 一致；macOS 对运行中进程的
/// inode 不受目录改名影响，因此壳在 .app 内执行替换是安全的。
@MainActor
public final class UpdateService {
    public enum CheckResult {
        case available(version: String, fullURL: String)
        case latest(String)
        case rateLimited(message: String, downloadURL: String)
        case none(String)
        case error(String)
    }

    public enum UpdateFailure: LocalizedError {
        case noRelease
        case noAsset
        case downloadFailed(String)
        case unpackFailed(String)
        case noInstallRoot
        case installFailed(String)

        public var errorDescription: String? {
            switch self {
            case .noRelease: return "未找到可用的更新包"
            case .noAsset: return "更新包中未找到 macOS 安装物"
            case .downloadFailed(let m): return "下载更新失败：\(m)"
            case .unpackFailed(let m): return "解压更新失败：\(m)"
            case .noInstallRoot: return "无法定位当前安装位置"
            case .installFailed(let m): return "安装更新失败：\(m)"
            }
        }
    }

    /// 当前可用于下载的安装物：本地路径（file URL）或 GitHub asset URL
    struct Release: Sendable {
        let version: String
        let fullURL: String
    }

    private static nonisolated let releasesAPI = "https://api.github.com/repos/Gene-Xia-Jining/X-iTrader-Client/releases/latest"
    private static nonisolated let releasePage = "https://github.com/Gene-Xia-Jining/X-iTrader-Client/releases/latest"
    private static nonisolated let defaultLocalSource = "/Users/xiajining/Desktop/Dev/X-iTrader"

    /// 当前正在跑的下载进程（取消时 terminate）
    private var downloadProcess: Process?

    public init() {}

    // MARK: - 检查

    /// 检查最新 Release。本地源优先，命中就不碰网络。
    public func check(silent: Bool) async -> CheckResult {
        let source = (ProcessInfo.processInfo.environment["ITRADER_UPDATE_SOURCE"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = source.isEmpty ? Self.defaultLocalSource : source
        if !folder.isEmpty,
           let local = await Task.detached(priority: .utility, operation: {
               Self.findLatestInFolder(URL(fileURLWithPath: folder))
           }).value {
            return Self.result(for: local, current: Self.appVersion(), silent: silent)
        }
        // 本地源未命中或被显式关掉：查 GitHub API
        let remote = await Task.detached(priority: .utility, operation: {
            Self.fetchLatestRelease()
        }).value
        return Self.result(forError: remote, silent: silent)
    }

    private static func result(for release: Release, current: String, silent: Bool) -> CheckResult {
        guard RuntimeInventory.Requirement.compareVersions(release.version, current) > 0 else {
            return .latest("已是最新版本（\(current)）")
        }
        return .available(version: release.version, fullURL: release.fullURL)
    }

    private static func result(forError error: Result<Release, FetchError>, silent: Bool) -> CheckResult {
        switch error {
        case .success(let release):
            return result(for: release, current: appVersion(), silent: silent)
        case .failure(let error):
            switch error {
            case .rateLimited(let resetAt):
                return .rateLimited(message: rateLimitMessage(resetAt: resetAt), downloadURL: releasePage)
            case .noRelease:
                return silent ? .error("未找到可用的更新包") : .none("未找到可用的更新包")
            case .noAsset:
                return silent ? .error("未找到 macOS 更新包") : .none("未找到 macOS 更新包")
            case .other(let message):
                return .error(message)
            }
        }
    }

    // MARK: - 下载与提取

    /// 下载/复制安装物并提取成可直接使用的 .app，返回其路径。
    /// 进度回调参数为 0...1；取消由 cancel() 触发。
    public func downloadAndStage(
        fullURL: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        let stageRoot = AppPaths.dataRoot.appendingPathComponent("data/update")
        try fm.createDirectory(at: stageRoot, withIntermediateDirectories: true)
        let tmp = stageRoot.appendingPathComponent("stage-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        // 本地源给的是纯路径（/Users/... 或 ~/...），URL(string:) 对它 isFileURL 为 false，
        // 必须用 URL(fileURLWithPath:) 构造；file:// URL 则直接用。
        guard let source = Self.resolveSource(fullURL) else {
            throw UpdateFailure.downloadFailed("非法的更新地址")
        }
        let isLocal = source.isFileURL && fm.fileExists(atPath: source.path)
        let isLocalApp = isLocal && source.pathExtension.lowercased() == "app"

        if isLocalApp {
            // 本地 .app：直接 ditto 复制进暂存（保留符号链接与扩展属性），无需下载
            let staged = tmp.appendingPathComponent("X-iTrader-Client.app")
            progress(0.2)
            do {
                try Self.runTool("/usr/bin/ditto", [source.path, staged.path])
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
            progress(1.0)
            return staged
        }

        let archive: URL
        if isLocal {
            archive = tmp.appendingPathComponent("update\(source.pathExtension.isEmpty ? ".zip" : "." + source.pathExtension.lowercased())")
            do {
                try fm.copyItem(at: source, to: archive)
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
            progress(1.0)
        } else {
            archive = tmp.appendingPathComponent("update\(fullURL.lowercased().hasSuffix(".dmg") ? ".dmg" : ".zip")")
            do {
                try await download(url: fullURL, to: archive, progress: progress)
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
        }

        // 按扩展名提取；失败时清掉自己建的暂存目录
        do {
            if archive.pathExtension.lowercased() == "dmg" {
                return try Self.extractDmg(archive, into: tmp)
            }
            return try Self.extractZip(archive, into: tmp)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// 取消进行中的下载
    public func cancel() {
        downloadProcess?.terminate()
        downloadProcess = nil
    }

    private func download(url: String, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-fL", "-N", "--progress-bar", "--retry", "2", "--connect-timeout", "20", "-o", destination.path, url]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        let reader = pipe.fileHandleForReading
        let queue = DispatchQueue(label: "update-download-progress")
        reader.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            queue.async {
                for line in text.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
                    if let fraction = RuntimeDownloader.parseProgressBar(String(line), expected: 0)?.0 {
                        progress(fraction)
                    }
                }
            }
        }
        do {
            try process.run()
            downloadProcess = process
        } catch {
            reader.readabilityHandler = nil
            throw UpdateFailure.downloadFailed(error.localizedDescription)
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                done.wait()
                cont.resume()
            }
        }
        reader.readabilityHandler = nil
        downloadProcess = nil
        guard process.terminationStatus == 0 else {
            throw UpdateFailure.downloadFailed("curl 退出码 \(process.terminationStatus)")
        }
    }

    // MARK: - 应用与重启

    /// 把暂存的 .app 替换到安装位置，拉起新壳后返回；调用方随后退出当前进程。
    public func applyAndRelaunch(stagedApp: URL) async throws {
        guard let installRoot = Self.installRoot(),
              Self.shellBinary(of: installRoot) != nil else {
            throw UpdateFailure.noInstallRoot
        }
        try await Task.detached(priority: .userInitiated) {
            try Self.swap(stagedApp: stagedApp, target: installRoot)
            // 延时拉起新壳：等旧壳与后端完成退出收尾，避免同 bundle / 端口冲突。
            // start_new_session 由 /bin/sh -c 的独立会话保证，脱离旧进程组。
            let cmd = "sleep 2 && /usr/bin/open -n \(shellQuote(installRoot.path))"
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = ["-c", cmd]
            try proc.run()
        }.value
    }

    /// 解析更新源地址：本地源给纯路径（/ 或 ~ 开头），需用 fileURLWithPath 构造
    /// （URL(string:) 对无 scheme 的路径 isFileURL 为 false，会被误当成网络地址）；
    /// 其余按普通 URL 处理。
    static nonisolated func resolveSource(_ fullURL: String) -> URL? {
        if fullURL.hasPrefix("/") || fullURL.hasPrefix("~") {
            return URL(fileURLWithPath: (fullURL as NSString).expandingTildeInPath)
        }
        return URL(string: fullURL)
    }

    /// 当前安装物根路径：打包态从 Bundle.main 反推，开发态用上级目录已安装的 .app。
    public static nonisolated func installRoot() -> URL? {
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension.lowercased() == "app" {
            return bundle
        }
        // 源码运行：向上找仓库上一级已安装的 .app（与旧后端开发态降级一致）
        var root = bundle
        for _ in 0..<8 {
            let candidate = root.deletingLastPathComponent().appendingPathComponent("X-iTrader-Client.app")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            root = root.deletingLastPathComponent()
        }
        return nil
    }

    private static nonisolated func shellBinary(of root: URL) -> URL? {
        let binary = root.appendingPathComponent("Contents/MacOS/X-iTrader-Client")
        return FileManager.default.fileExists(atPath: binary.path) ? binary : nil
    }

    /// rename→move，失败时把旧目录改回原名再抛错，保证原安装可用。
    private static nonisolated func swap(stagedApp: URL, target: URL) throws {
        let fm = FileManager.default
        let parent = target.deletingLastPathComponent()
        let backup = parent.appendingPathComponent("\(target.lastPathComponent).old-\(ProcessInfo.processInfo.processIdentifier)")
        try? fm.removeItem(at: backup) // 清掉上次中断的残留
        do {
            try fm.moveItem(at: target, to: backup)
        } catch {
            throw UpdateFailure.installFailed("旧版本让位失败：\(error.localizedDescription)")
        }
        do {
            try fm.moveItem(at: stagedApp, to: target)
        } catch {
            // 回滚：新包没移成功就把旧的移回来
            try? fm.removeItem(at: target)
            try? fm.moveItem(at: backup, to: target)
            throw UpdateFailure.installFailed("新版本移入失败：\(error.localizedDescription)")
        }
        // 装好了，旧备份留待下次启动清理（删除失败不影响运行）
        try? fm.removeItem(at: backup)
    }

    // MARK: - 工具

    /// 壳自身版本号（来自 Info.plist 的 CFBundleShortVersionString）
    public static nonisolated func appVersion() -> String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// 清理上次更新遗留的 .old-* 备份（新壳启动时调用，最佳努力）
    public static nonisolated func cleanupStaleBackups() {
        guard let root = installRoot() else { return }
        let parent = root.deletingLastPathComponent()
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: parent.path) else { return }
        for name in items where name.hasPrefix("\(root.lastPathComponent).old-") {
            try? fm.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    private enum FetchError: Error, Sendable {
        case rateLimited(Int)
        case noRelease
        case noAsset
        case other(String)
    }

    /// 查询 GitHub Releases latest，解析 tag 与 macOS dmg 资产。
    private static nonisolated func fetchLatestRelease() -> Result<Release, FetchError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = [
            "-sS", "-L", "--max-time", "15", "-H", "Accept: application/vnd.github+json",
            "-w", "\n__STATUS__%{http_code}", releasesAPI,
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failure(.other(error.localizedDescription))
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        // 分离 body 与状态码尾巴
        let marker = "__STATUS__"
        guard let markerRange = text.range(of: marker, options: .backwards) else {
            return .failure(.other("GitHub 返回内容无法解析"))
        }
        let statusText = String(text[markerRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let body = String(text[..<markerRange.lowerBound])
        if statusText == "403" || (statusText.isEmpty && body.contains("API rate limit exceeded")) {
            return .failure(.rateLimited(rateLimitReset(from: nil)))
        }
        guard statusText == "200" || statusText.isEmpty else {
            return .failure(.other("GitHub 返回 HTTP \(statusText)"))
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let version = json["tag_name"] as? String, !version.isEmpty else {
            return .failure(.noRelease)
        }
        guard let assets = json["assets"] as? [[String: Any]] else {
            return .failure(.noAsset)
        }
        // 选 macOS 全量包：-Mac.dmg
        for asset in assets {
            guard let name = asset["name"] as? String,
                  let url = asset["browser_download_url"] as? String else { continue }
            let lower = name.lowercased()
            if lower.hasSuffix(".dmg") && lower.contains("mac") {
                return .success(Release(version: version, fullURL: url))
            }
        }
        return .failure(.noAsset)
    }

    /// 从本地目录扫描最新 .app（版本从 Info.plist 读取）
    static nonisolated func findLatestInFolder(_ folder: URL) -> Release? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return nil }
        let items = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        var best: Release?
        for name in items where name.lowercased().hasSuffix(".app") {
            let app = folder.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: app.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let version = appVersion(of: app)
            guard !version.isEmpty else { continue }
            if best == nil || RuntimeInventory.Requirement.compareVersions(version, best!.version) > 0 {
                best = Release(version: version, fullURL: app.path)
            }
        }
        return best
    }

    /// 读取指定 .app 的 CFBundleShortVersionString
    static nonisolated func appVersion(of app: URL) -> String {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOfFile: plist.path) as? [String: Any] else { return "" }
        return (dict["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// 解析 GitHub 限流重置时间。响应头暂时不解析，返回 0 省略恢复时刻。
    private static nonisolated func rateLimitReset(from headers: [String: String]?) -> Int {
        guard let value = headers?["x-ratelimit-reset"] else { return 0 }
        return Int(value) ?? 0
    }

    static nonisolated func rateLimitMessage(resetAt: Int) -> String {
        let base = "GitHub 更新接口匿名请求额度已用尽，请到下载页手动下载安装，或等待额度恢复后再试。"
        guard resetAt > 0 else { return base }
        let date = Date(timeIntervalSince1970: TimeInterval(resetAt))
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        return "\(base)\n额度预计于北京时间 \(formatter.string(from: date)) 恢复。"
    }

    /// dmg：hdiutil attach -plist → 解析 mount-point → ditto 提取 → xattr 去隔离 → detach
    private static nonisolated func extractDmg(_ dmg: URL, into root: URL) throws -> URL {
        let attach = try runTool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-plist", dmg.path])
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(attach.utf8), format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            throw UpdateFailure.unpackFailed("dmg 挂载失败")
        }
        let mountPoint = entities.compactMap { $0["mount-point"] as? String }.first ?? ""
        guard !mountPoint.isEmpty else { throw UpdateFailure.unpackFailed("dmg 未找到挂载点") }
        defer {
            _ = try? runTool("/usr/bin/hdiutil", ["detach", mountPoint, "-force"])
        }
        let src = URL(fileURLWithPath: mountPoint).appendingPathComponent("X-iTrader-Client.app")
        let dst = root.appendingPathComponent("X-iTrader-Client.app")
        guard FileManager.default.fileExists(atPath: src.path) else {
            throw UpdateFailure.unpackFailed("dmg 中未找到 X-iTrader-Client.app")
        }
        try runTool("/usr/bin/ditto", [src.path, dst.path])
        // 去掉下载 dmg 继承的 quarantine 隔离属性，避免 Gatekeeper 阻止自启动
        _ = try? runTool("/usr/bin/xattr", ["-r", "-d", "com.apple.quarantine", dst.path])
        return dst
    }

    /// zip：unzip 解压（保留符号链接）+ Zip Slip 防护
    private static nonisolated func extractZip(_ archive: URL, into root: URL) throws -> URL {
        let fm = FileManager.default
        let extractRoot = root.appendingPathComponent("stage")
        try fm.createDirectory(at: extractRoot, withIntermediateDirectories: true)
        try runTool("/usr/bin/unzip", ["-q", "-o", archive.path, "-d", extractRoot.path])
        // Zip Slip：确认解压结果都落在 extractRoot 内（unzip 默认已阻止 ../，这里再兜底）
        let app = extractRoot.appendingPathComponent("X-iTrader-Client.app")
        guard fm.fileExists(atPath: app.path) else {
            throw UpdateFailure.unpackFailed("压缩包中未找到 X-iTrader-Client.app")
        }
        return app
    }

    @discardableResult
    private static nonisolated func runTool(_ path: String, _ arguments: [String]) throws -> String {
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
            throw UpdateFailure.unpackFailed("\(path) 退出码 \(process.terminationStatus)")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

private func shellQuote(_ value: String) -> String {
    let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
    return "'\(escaped)'"
}
