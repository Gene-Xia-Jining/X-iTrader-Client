import Foundation

/// data/backend.json 的内容：后端启动后写入，壳据此连接。
public struct BackendInfo: Codable, Sendable {
    public let port: Int
    public let token: String
    public let pid: Int
    public let version: String
}

/// 后端进程管理：定位启动命令、spawn、等待发现文件、健康检查、终止。
///
/// 运行时与依赖都在包外（见 `RuntimeEnvironment`），`.app` 只带源码：
/// - 生产态：解释器取自共享运行时（uv 的 python 目录），入口脚本在
///   `Contents/Resources/backend/code/src/entry.py`，workdir 为数据根
///   ~/.X-iTrader-Client（后端自行 chdir 到同一路径，data/ 与 app 位置无关）。
/// - 源码开发态：从本文件编译位置向上查找 src/backend/__main__.py 所在仓库根，
///   为 python 模式：.venv/bin/python -m src.backend。
///
/// 主线程隔离：进程句柄、info 与退出回调只在主线程读写。`Process.terminationHandler`
/// 在后台线程触发，内部跳回主线程再改状态，避免它和主线程同时动 `process`。
@MainActor
public final class BackendProcess {
    public enum BackendError: LocalizedError, Sendable {
        case layoutNotFound
        case pythonMissing(String)
        case backendMissing(String)
        case infoTimeout(String)
        case alreadyRunning

        public var errorDescription: String? {
            switch self {
            case .layoutNotFound:
                return "未找到后端业务根目录（需要 .venv 与 src/backend）"
            case .pythonMissing(let path):
                return "未找到 Python 解释器: \(path)"
            case .backendMissing(let path):
                return "未找到打包后端: \(path)"
            case .infoTimeout(let path):
                return "等待 \(path) 超时，后端可能启动失败（详见 \(AppPaths.backendLogFile.path)）"
            case .alreadyRunning:
                return "后端已在运行"
            }
        }
    }

    /// 启动方式：packaged = 包外共享运行时 + 包内源码；python = .venv 解释器（开发态）
    private enum LaunchPlan {
        case packaged(python: URL, entry: URL, workdir: URL)
        case python(repoRoot: URL)

        var workdir: URL {
            switch self {
            case .packaged(_, _, let workdir): return workdir
            case .python(let repoRoot): return repoRoot
            }
        }
    }

    let repoRoot: URL
    private let plan: LaunchPlan
    private let workdirOverride: URL?
    private var process: Process?
    private(set) var info: BackendInfo?

    public var workdir: URL { workdirOverride ?? plan.workdir }
    public var infoURL: URL { workdir.appendingPathComponent("data/backend.json") }

    /// 崩溃/退出回调。`terminationHandler` 在后台线程触发，内部跳回主线程后再调，
    /// 所以 onExit 恒在主线程执行。
    public var onExit: (() -> Void)?

    /// workdirOverride：测试用临时目录隔离 data/；生产环境用默认
    /// （python 模式 = 业务根，packaged 模式 = 数据根 ~/.X-iTrader-Client）
    public init(repoRootOverride: URL? = nil, workdirOverride: URL? = nil) throws {
        self.workdirOverride = workdirOverride
        if let override = repoRootOverride {
            self.plan = .python(repoRoot: override)
        } else {
            self.plan = try Self.detectPlan()
        }
        self.repoRoot = plan.workdir
        switch plan {
        case .packaged(_, let entry, _):
            // 解释器不在包内，首次启动时可能尚未安装——由 EnvironmentInstaller
            // 先行安装，这里只校验包内入口脚本是否就位。
            guard FileManager.default.fileExists(atPath: entry.path) else {
                throw BackendError.backendMissing(entry.path)
            }
        case .python(let root):
            let python = Self.pythonURL(repoRoot: root)
            guard FileManager.default.fileExists(atPath: python.path) else {
                throw BackendError.pythonMissing(python.path)
            }
        }
    }

    /// 已有后端在运行（backend.json 中 pid 存活）时直接复用，不 spawn 新进程。
    public func connectOrStart() async throws -> BackendInfo {
        if let existing = Self.readInfo(from: infoURL), Self.isPidAlive(existing.pid) {
            info = existing
            return existing
        }
        return try await start()
    }

    /// 打包态拉起后端用的解释器参数。
    ///
    /// 与改造前的关键差异：**不再带 `-s`**。`-s` 会关闭用户级 site-packages，
    /// 而依赖正装在解释器标准 user site 里（共享给同运行时家族的应用）。
    /// `-E` 保留：屏蔽 PYTHON* 环境变量，避免外部环境污染启动。
    ///
    /// -X pycache_prefix 把字节码缓存引到数据根：往签过名的包里写 .pyc 会让签名
    /// 失效。它只能放在解释器启动参数上——-E 会忽略 PYTHONPYCACHEPREFIX 环境变量。
    nonisolated static func packagedArguments(entry: String, workdir: URL) -> [String] {
        let pycache = workdir.appendingPathComponent("pycache").path
        return ["-E", "-X", "pycache_prefix=\(pycache)", entry]
    }

    public func start() async throws -> BackendInfo {
        guard process == nil else { throw BackendError.alreadyRunning }
        try? FileManager.default.removeItem(at: infoURL)

        let proc = Process()
        switch plan {
        case .packaged(let python, let entry, _):
            proc.executableURL = python
            // -E -s：隔离环境变量与 user site，保证只认包内 site-packages
            proc.arguments = Self.packagedArguments(entry: entry.path, workdir: workdir)
            proc.currentDirectoryURL = workdir
        case .python(let root):
            proc.executableURL = Self.pythonURL(repoRoot: root)
            proc.arguments = ["-m", "src.backend"]
            proc.currentDirectoryURL = workdir
            var env = ProcessInfo.processInfo.environment
            env["PYTHONPATH"] = root.path
            proc.environment = env
        }
        // 后端日志默认丢弃（发现文件是主通道）；调 ITRADER_BACKEND_VERBOSE=1 时继承输出便于排障
        if ProcessInfo.processInfo.environment["ITRADER_BACKEND_VERBOSE"] == nil {
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
        }
        proc.terminationHandler = { [weak self] _ in
            // 后台线程触发：process 与 onExit 都归主线程，跳回去再动
            Task { @MainActor [weak self] in
                self?.process = nil
                self?.onExit?()
            }
        }
        try proc.run()
        process = proc

        guard let found = await waitForInfo(timeout: 15) else {
            throw BackendError.infoTimeout(infoURL.path)
        }
        info = found
        return found
    }

    public func terminate() {
        guard let proc = process, proc.isRunning else { return }
        proc.interrupt()  // SIGINT：后端按优雅退出路径释放 TqApi 连接
        let deadline = Date().addingTimeInterval(3)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning { proc.terminate() }
    }

    // -------- helpers --------

    private func waitForInfo(timeout: TimeInterval) async -> BackendInfo? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let info = Self.readInfo(from: infoURL) { return info }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return nil
    }

    public static func readInfo(from url: URL) -> BackendInfo? {
        guard let data = try? Data(contentsOf: url),
              let info = try? JSONDecoder().decode(BackendInfo.self, from: data)
        else { return nil }
        return info
    }

    nonisolated public static func isPidAlive(_ pid: Int) -> Bool {
        kill(pid_t(pid), 0) == 0
    }

    private static func pythonURL(repoRoot: URL) -> URL {
        if let override = ProcessInfo.processInfo.environment["ITRADER_PYTHON"] {
            return URL(fileURLWithPath: override)
        }
        return repoRoot.appendingPathComponent(".venv/bin/python")
    }

    private static func detectPlan() throws -> LaunchPlan {
        // 生产态：包内有 backend/code/src/entry.py；解释器在包外的共享运行时
        if let backend = Bundle.main.url(
            forResource: "backend", withExtension: nil, subdirectory: nil
        ), let plan = packagedPlan(backendRoot: backend) {
            return plan
        }
        // 源码开发态：从源码位置向上找
        var dir = URL(fileURLWithPath: (#filePath as NSString).deletingLastPathComponent)
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("src/backend/__main__.py").path) {
                return .python(repoRoot: dir)
            }
            dir.deleteLastPathComponent()
        }
        throw BackendError.layoutNotFound
    }

    /// 在 backend 根目录下探测入口脚本，解释器取自共享运行时。
    ///
    /// 运行时已不在包内，所以不再扫 `runtime/bin/`；解释器由
    /// `RuntimeEnvironment.pythonURL` 统一解析（含 uv 浮动软链复用）。
    /// 运行时未装时仍返回 plan（entry 就位即可），真正启动前由环境检测拦截。
    private static func packagedPlan(backendRoot: URL) -> LaunchPlan? {
        let fm = FileManager.default
        let entry = backendRoot.appendingPathComponent("code/src/entry.py")
        guard fm.fileExists(atPath: entry.path) else { return nil }

        let python = RuntimeEnvironment.pythonURL
            ?? RuntimeEnvironment.runtimeDirectory.appendingPathComponent("bin/python\(RuntimeEnvironment.pythonMinor)")
        return .packaged(python: python, entry: entry, workdir: AppPaths.dataRoot)
    }
}
