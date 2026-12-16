import Foundation

/// 运行环境准备：检测 → 一键安装（运行时 + 依赖）→ 就绪。
///
/// 这是后端能起来的前提，所以跑在壳里：后端起不来时无法自我诊断。状态机
/// 只做顺序推进，UI 直接观察 `phase` 与 `progress`。
///
/// 运行时与依赖合成一次安装：检测能拿到的信息先一次告知（缺运行时？缺多少
/// 依赖？），用户点一次按钮，内部按「运行时 → 依赖」的必然顺序依次补齐。
/// 顺序不能反：检测依赖要跑解释器自带的 pip，没有运行时连检测都做不了。
///
/// 版本口径只设下界：运行时同 minor 内任意更高补丁版都算满足，依赖满足
/// `>=最低版本`即可。缺失项逐条列出（运行时 + 每个依赖），由用户选择
/// 「装最新」还是「装构建期验证过的精确版本」。
@MainActor
public final class EnvironmentInstaller: ObservableObject {
    public enum Phase: Equatable {
        /// 还没开始检测
        case idle
        /// 正在检测（读清单、跑 pip --dry-run）
        case checking
        /// 缺东西，等待用户确认一次安装。
        /// 两个字段各自可空：缺运行时的时候还无法预知依赖缺多少（pip 跑不了）。
        case needsSetup(runtimeBytes: Int64?, depSummary: String?)
        /// 一键安装执行中；`detail` 表达当前子步骤，`progress` 仅在下载阶段有值
        case installing
        /// 环境就绪
        case ready
        /// 出错：展示可读信息，允许重试
        case failed(String)
    }

    /// 缺失项明细的一行。运行时与依赖共用，靠 `kind` 区分。
    public struct UnmetItem: Identifiable, Equatable {
        public enum Kind: Equatable {
            case runtime
            case dependency
        }

        public let id: String
        public let kind: Kind
        /// 包名；运行为 `Python`
        public let name: String
        /// 最低要求，如 `3.14.3` 或 `3.0.5`
        public let minimum: String
        /// 当前已装版本；nil 表示未安装
        public let current: String?
        /// 可选的额外说明（运行时用来说明最新发现结果）
        public let note: String?

        public init(
            id: String, kind: Kind, name: String, minimum: String,
            current: String?, note: String? = nil
        ) {
            self.id = id
            self.kind = kind
            self.name = name
            self.minimum = minimum
            self.current = current
            self.note = note
        }
    }

    @Published public private(set) var phase: Phase = .idle
    /// 0...1，下载阶段的进度；装依赖阶段为 nil（UI 显示不确定进度条）
    @Published public private(set) var progress: Double?
    /// 当前阶段的可读细节（如「正在下载 3.2 MB / 18.2 MB」）
    @Published public private(set) var detail: String = ""
    /// 不满足项明细（needsSetup 时给出，供界面逐项列出）
    @Published public private(set) var unmetItems: [UnmetItem] = []

    /// 当前可用的解释器；运行时未装时为 nil
    public private(set) var pythonURL: URL?
    /// 待安装依赖的下载体积（needsSetup 时可能可读）
    public private(set) var pendingDependencyBytes: Int64 = 0
    /// 检测到缺失依赖的摘要（needsSetup 时可能可读）
    public private(set) var missingDependencySummary: String?
    /// 在线发现到的最新运行时；nil 表示未发现或发现失败（回退包内清单）
    public private(set) var latestRuntime: RuntimePlan.Entry?

    private var task: Task<Void, Never>?

    public init() {}

    // MARK: - 检测

    /// 检查运行环境。运行时与依赖都齐时 phase = .ready。
    public func check() {
        task?.cancel()
        phase = .checking
        progress = nil
        detail = ""
        unmetItems = []
        task = Task { await self.runCheck() }
    }

    private func runCheck() async {
        guard BundledPlan.runtimePlan() != nil else {
            phase = .failed("包内缺少运行时清单（backend/\(RuntimeEnvironment.manifestName)），安装包可能不完整。")
            return
        }

        // 顺带问一次上游最新运行时。失败不影响主流程：退回包内清单的精确版本。
        if latestRuntime == nil {
            latestRuntime = await RuntimeDiscovery.discoverLatest(
                minimum: RuntimeEnvironment.pythonVersion)
        }

        // 运行时：缺则一次安装里会先补上，此处不再分步提示
        if let python = RuntimeEnvironment.pythonURL {
            pythonURL = python
            detail = "运行时 \(currentPythonVersion() ?? RuntimeEnvironment.pythonVersion) 已就绪"
        } else {
            pythonURL = nil
        }

        // 依赖：没有运行时就连 pip 都没有，无法预判，先不查
        guard let python = pythonURL else {
            pendingDependencyBytes = 0
            missingDependencySummary = nil
            unmetItems = [runtimeItem(current: nil)]
            phase = .needsSetup(
                runtimeBytes: (latestRuntime ?? BundledPlan.runtimePlan()?.python).map { $0.expectedBytes },
                depSummary: nil)
            detail = "未安装 Python 运行时"
            return
        }

        await inspectDependencies(python: python)
    }

    /// 用 pip 的 `--dry-run --report` 判断依赖是否齐全。
    ///
    /// 退出码恒为 0，不能据此判断，必须读报告 JSON 的 `install` 数组。
    private func inspectDependencies(python: URL) async {
        guard let requirements = BundledPlan.requirements() else {
            phase = .failed("包内缺少依赖清单（backend/\(RuntimeEnvironment.requirementsName)），安装包可能不完整。")
            return
        }
        phase = .checking
        detail = "正在检查依赖…"
        do {
            let missing = try await PipRunner.missingPackages(
                python: python, requirements: requirements)
            if missing.count == 0 {
                phase = .ready
                unmetItems = []
                detail = "运行环境就绪"
            } else {
                pendingDependencyBytes = missing.downloadBytes
                missingDependencySummary = missing.summary
                unmetItems = dependencyItems(names: missing.names)
                phase = .needsSetup(runtimeBytes: nil, depSummary: missing.summary)
                detail = "缺少 \(missing.count) 个依赖"
            }
        } catch {
            phase = .failed("依赖检测失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 不满足项明细

    private func runtimeItem(current: String?) -> UnmetItem {
        UnmetItem(
            id: "python",
            kind: .runtime,
            name: "Python",
            minimum: RuntimeEnvironment.pythonVersion,
            current: current,
            note: latestRuntime.map { "最新 \($0.version)" })
    }

    /// 依赖明细：缺哪个就列哪个。最低要求取自包内清单，当前版本取自已装记录。
    private func dependencyItems(names: [String]) -> [UnmetItem] {
        let requirements = RuntimeInventory.loadRequirements().0
        let installed = Dictionary(
            uniqueKeysWithValues: RuntimeInventory
                .scanDependencies(sitePackages: RuntimeEnvironment.userSiteRoot())
                .map { (RuntimeInventory.Requirement.canonical($0.name), $0.version) })
        return names.map { name in
            let canonical = RuntimeInventory.Requirement.canonical(name)
            let minimum = requirements.first { $0.canonicalName == canonical }?.lower ?? "—"
            return UnmetItem(
                id: canonical, kind: .dependency, name: name,
                minimum: minimum, current: installed[canonical])
        }
    }

    /// 解释器自报的完整版本，用于展示；取不到返回 nil。
    private func currentPythonVersion() -> String? {
        guard let python = RuntimeEnvironment.pythonURL else { return nil }
        return RuntimeInventory.probeInterpreterVersion(python: python)
    }

    // MARK: - 一键安装

    /// 用户确认后一次性补齐运行环境：运行时（若缺）→ 依赖（若缺）。
    ///
    /// `exact` 为 true 时用包内 `requirements.lock` 的精确版本（构建期验证过的
    /// 组合），否则用 `>=` 清单让 pip 自己算最新版。每一步都先判断是否需要做，
    /// 所以天然幂等：中途失败后重试不会重复下载。
    public func installAll(exact: Bool = false) {
        guard let plan = BundledPlan.runtimePlan() else {
            phase = .failed("包内缺少运行时清单（backend/\(RuntimeEnvironment.manifestName)），安装包可能不完整。")
            return
        }
        task?.cancel()
        phase = .installing
        progress = nil
        detail = ""
        task = Task {
            do {
                // 1) 运行时（已在就跳过）。装最新发现到的版本，没有则用包内清单。
                if RuntimeEnvironment.pythonURL == nil {
                    let entry = latestRuntime ?? plan.python
                    await MainActor.run { self.detail = "正在下载运行时 \(entry.version)…" }
                    try await RuntimeDownloader.install(plan: entry) { [weak self] fraction, text in
                        Task { @MainActor in
                            self?.progress = fraction
                            self?.detail = text
                        }
                    }
                    await MainActor.run {
                        self.progress = nil
                        self.detail = "正在解压运行时…"
                    }
                }

                // 2) 重新解析解释器（刚装完必须重新取，缓存的是旧值）
                guard let python = RuntimeEnvironment.pythonURL else {
                    throw InstallError.runtimeUnavailable
                }
                await MainActor.run { self.pythonURL = python }

                // 3) 依赖（已满足时 pip 秒回，不会重复下载）
                let requirements = try self.requirementsURL(exact: exact)
                await MainActor.run { self.detail = "正在检查依赖…" }
                try await PipRunner.install(
                    python: python, requirements: requirements,
                    upgrade: true, exact: exact
                ) { [weak self] text in
                    Task { @MainActor in self?.detail = text }
                }

                // 4) 导入探针：去掉上界后装到的可能是与后端不兼容的最新版，
                //    这里用与构建期同一套验证（导入后端 + tqsdk）兜一层。
                await MainActor.run { self.detail = "正在验证依赖…" }
                try await self.verifyImports(python: python)

                // 5) 复检收尾
                await self.runCheck()
            } catch {
                await MainActor.run {
                    self.progress = nil
                    self.phase = .failed("运行环境安装失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func requirementsURL(exact: Bool) throws -> URL {
        if exact {
            guard let lock = BundledPlan.requirementsLock() else {
                throw InstallError.missingLock
            }
            return lock
        }
        guard let requirements = BundledPlan.requirements() else {
            throw InstallError.missingRequirements
        }
        return requirements
    }

    /// 导入链验证：与 `backend-python/build.py` 的 verify() 同款探针。
    ///
    /// 只验证 import 链（后端入口 → tqsdk → scipy stub），不启动 RPC 服务。
    /// 这是「最新版依赖是否还能跑」的最低成本判据；失败时提示用户回退到精确版本。
    private func verifyImports(python: URL) async throws {
        guard let code = BundledPlan.backendCodeURL else {
            throw InstallError.missingBackendCode
        }
        let probe = """
        import sys
        sys.path.insert(0, sys.argv[1])
        from src import entry as app_entry
        app_entry.install_scipy_stub()
        import src.backend.__main__
        import tqsdk
        assert 'scipy' in sys.modules
        print('ok')
        """
        let result = try await PipRunner.runProbe(
            python: python, code: code, script: probe)
        guard result.ok else {
            throw InstallError.importProbeFailed(String(result.output.suffix(600)))
        }
    }

    enum InstallError: LocalizedError {
        case runtimeUnavailable
        case missingRequirements
        case missingLock
        case missingBackendCode
        case importProbeFailed(String)

        var errorDescription: String? {
            switch self {
            case .runtimeUnavailable:
                return "运行时安装后仍无法启动解释器，请重试或检查磁盘空间"
            case .missingRequirements:
                return "包内缺少依赖清单（backend/\(RuntimeEnvironment.requirementsName)）"
            case .missingLock:
                return "包内缺少精确依赖清单（backend/\(RuntimeEnvironment.lockName)）"
            case .missingBackendCode:
                return "包内缺少后端源码（backend/code）"
            case .importProbeFailed(let tail):
                return "依赖安装完成但后端无法导入，最新版可能与当前应用不兼容。"
                    + "建议改用「安装已验证版本」。\n\(tail)"
            }
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }
}
