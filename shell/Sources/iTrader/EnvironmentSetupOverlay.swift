import SwiftUI
import iTraderCore

/// 运行环境准备遮罩：盖在主界面上，环境就绪后自动消失。
///
/// 运行时与依赖都在包外，首次启动要下载 Python 运行时并安装依赖（一次性）。
/// 这期间后端还不存在，直接露出主界面只会是一堆「未连接」，因此用遮罩把
/// 状态与安装入口摆清楚。
struct EnvironmentSetupOverlay: View {
    @ObservedObject var environment: EnvironmentInstaller

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            // 半透明底：能看见主界面但不可操作，明确是「准备中」而非卡死
            HUDTheme.hudBackground(scheme == .dark).opacity(0.92)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                Text("X-iTrader-Client")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(AppTheme.ink(scheme))

                content
            }
            .padding(28)
            .frame(maxWidth: 480)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(HUDTheme.hudBackground(scheme == .dark))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(HUDTheme.border(scheme == .dark), lineWidth: 1)
                    )
            )
        }
    }

    @ViewBuilder
    private var content: some View {
        switch environment.phase {
        case .ready:
            // 遮罩在这时已被移除，这里仅作兜底
            ProgressView().controlSize(.regular)

        case .idle, .checking:
            ProgressView().controlSize(.regular)
            caption(environment.detail.isEmpty ? "正在检查运行环境…" : environment.detail)

        case .needsSetup(let runtimeBytes, let depSummary):
            Text("需要安装运行环境")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(AppTheme.ink(scheme))
            caption(setupDescription(bytes: runtimeBytes, deps: depSummary))
            AppButton("一键安装") { environment.installAll() }

        case .installing:
            if let progress = environment.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(width: 320)
            } else {
                ProgressView().controlSize(.regular)
            }
            caption(environment.detail.isEmpty ? "正在安装运行环境…" : environment.detail)

        case .failed(let message):
            Text("运行环境准备失败")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(AppTheme.danger(scheme))
            caption(message)
            AppButton("重试") { environment.check() }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(AppTheme.dim(scheme))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
    }

    /// 待安装内容的说明。缺运行时时还无法预知依赖缺多少，只报运行时；
    /// 运行时已有则只报依赖。
    private func setupDescription(bytes runtimeBytes: Int64?, deps depSummary: String?) -> String {
        var parts: [String] = []
        if let runtimeBytes {
            parts.append("Python \(RuntimeEnvironment.pythonVersion) 运行时"
                + "（约 \(ByteCountFormatter.string(fromByteCount: runtimeBytes, countStyle: .file))）")
        }
        if let depSummary {
            let size = environment.pendingDependencyBytes > 0
                ? "，约 \(ByteCountFormatter.string(fromByteCount: environment.pendingDependencyBytes, countStyle: .file))"
                : ""
            parts.append("\(depSummary)\(size)")
        }
        let what = parts.isEmpty ? "运行依赖" : parts.joined(separator: "，以及 ")
        return "缺少 \(what)。安装到 Python 的标准共享位置，"
            + "其他使用同一运行时的应用可直接复用。"
    }
}
