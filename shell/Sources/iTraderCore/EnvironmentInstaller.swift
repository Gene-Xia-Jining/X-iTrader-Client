import Foundation

/// 运行环境准备：检测 → 一键安装（运行时 + 依赖）→ 就绪。
///
/// 这是后端能起来的前提，所以跑在壳里：后端起不来时无法自我诊断。状态机
/// 只做顺序推进，UI 直接观察 `phase` 与 `progress`。
///
/// 运行时与依赖合成一次安装：检测能拿到的信息先一次告知（缺运行时？缺多少
/// 依赖？），用户点一次按钮，内部按「运行时 → 依赖」的必然顺序依次补齐。
/// 顺序不能反：检测依赖要跑解释器自带的 pip，没有运行时连检测都做不了。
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

    @Published public private(set) var phase: Phase = .idle
    /// 0...1，下载阶段的进度；装依赖阶段为 nil（UI 显示不确定进度条）
    @Published public private(set) var progress: Double?
    /// 当前阶段的可读细节（如「正在下载 3.2 MB / 18.2 MB」）
    @Published public private(set) var detail: String = ""

    /// 当前可用的解释器；运行时未装时为 nil
    public private(set) var pythonURL: URL?
    /// 待安装依赖的下载体积（needsSetup 时可能可读）
    public private(set) var pendingDependencyBytes: Int64 = 0
    /// 检测到缺失依赖的摘要（needsSetup 时可能可读）
    public private(set) var missingDependencySummary: String?

    private var task: Task<Void, Never>?

    public init() {}

    // MARK: - 检测

    /// 检查运行环境。运行时与依赖都齐时 phase = .ready。
    public func check() {
        task?.cancel()
        phase = .checking
        progress = nil
        detail = ""
        task = Task { await self.runCheck() }
    }

    private func runCheck() async {
        guard BundledPlan.runtimePlan() != nil else {
            phase = .failed("包内缺少运行时清单（backend/\(RuntimeEnvironment.manifestName)），安装包可能不完整。")
            return
        }

        // 运行时：缺则一次安装里会先补上，此处不再分步提示
        if let python = RuntimeEnvironment.pythonURL {
            pythonURL = python
            detail = "运行时 \(RuntimeEnvironment.pythonVersion) 已就绪"
        } else {
            pythonURL = nil
        }

        // 依赖：没有运行时就连 pip 都没有，无法预判，先不查
        guard let python = pythonURL else {
            pendingDependencyBytes = 0
            missingDependencySummary = nil
            phase = .needsSetup(
                runtimeBytes: BundledPlan.runtimePlan()?.python.expectedBytes,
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
                detail = "运行环境就绪"
            } else {
                pendingDependencyBytes = missing.downloadBytes
                missingDependencySummary = missing.summary
                phase = .needsSetup(runtimeBytes: nil, depSummary: missing.summary)
                detail = "缺少 \(missing.count) 个依赖"
            }
        } catch {
            phase = .failed("依赖检测失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 一键安装

    /// 用户确认后一次性补齐运行环境：运行时（若缺）→ 依赖（若缺）。
    ///
    /// 每一步都先判断是否需要做，所以天然幂等：中途失败后重试不会重复下载。
    public func installAll() {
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
                // 1) 运行时（已在就跳过）
                if RuntimeEnvironment.pythonURL == nil {
                    await MainActor.run { self.detail = "正在下载运行时…" }
                    try await RuntimeDownloader.install(plan: plan.python) { [weak self] fraction, text in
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
                guard let requirements = BundledPlan.requirements() else {
                    throw InstallError.missingRequirements
                }
                await MainActor.run { self.detail = "正在检查依赖…" }
                try await PipRunner.install(python: python, requirements: requirements) { [weak self] text in
                    Task { @MainActor in self?.detail = text }
                }

                // 4) 复检收尾
                await self.runCheck()
            } catch {
                await MainActor.run {
                    self.progress = nil
                    self.phase = .failed("运行环境安装失败：\(error.localizedDescription)")
                }
            }
        }
    }

    enum InstallError: LocalizedError {
        case runtimeUnavailable
        case missingRequirements

        var errorDescription: String? {
            switch self {
            case .runtimeUnavailable:
                return "运行时安装后仍无法启动解释器，请重试或检查磁盘空间"
            case .missingRequirements:
                return "包内缺少依赖清单（backend/\(RuntimeEnvironment.requirementsName)）"
            }
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }
}
