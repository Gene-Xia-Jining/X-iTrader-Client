import SwiftUI
import iTraderCore
import AppKit

/// 启动态：运行环境准备中（检测 / 安装 / 出错重试）。
/// 运行环境就绪前，主界面不加载；就绪后自动切入主界面。对齐 X-iTrader-Server。
struct StartupView: View {
    @ObservedObject var appState: AppState

    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var preferences = Preferences.shared

    private var environment: EnvironmentInstaller {
        appState.environment
    }

    var body: some View {
        VStack(spacing: 0) {
            TitleBarRow {
                HStack(spacing: 6) {
                    BarPill(title: "退出", systemImage: "circle.fill",
                            tint: HUDTheme.trafficRed, textTint: HUDTheme.trafficRed,
                            destructive: true) {
                        NSApp.terminate(nil)
                    }
                    BarPill(title: "最小化", systemImage: "circle.fill",
                            tint: HUDTheme.trafficYellow, textTint: HUDTheme.trafficYellow) {
                        AppDelegate.current?.mainWindow?.miniaturize(nil)
                    }
                    Spacer()
                }
            }
            VStack(spacing: 18) {
                Text("X-iTrader-Client")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(AppTheme.ink(scheme))

                EnvironmentStatusSection(environment: environment)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .hudWindowBase()
        .background(HUDTheme.hudBackground(scheme == .dark, glass: preferences.isGlassEnabled))
    }
}

/// 环境准备区：按 phase 展示进度 / 安装入口 / 错误。
private struct EnvironmentStatusSection: View {
    @ObservedObject var environment: EnvironmentInstaller

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        switch environment.phase {
        case .ready:
            ProgressView().controlSize(.regular)
            Text("运行环境就绪，正在启动…")
                .font(.system(size: 12))
                .foregroundColor(AppTheme.dim(scheme))

        case .idle, .checking:
            ProgressView().controlSize(.regular)
            Text(environment.detail.isEmpty ? "正在检查运行环境…" : environment.detail)
                .font(.system(size: 12))
                .foregroundColor(AppTheme.dim(scheme))

        case .needsSetup(let runtimeBytes, let depSummary):
            Text("需要安装运行环境")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(AppTheme.ink(scheme))
            Text(setupDescription(bytes: runtimeBytes, deps: depSummary))
                .font(.system(size: 12))
                .foregroundColor(AppTheme.dim(scheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            AppButton("一键安装") { environment.installAll() }

        case .installing:
            if let progress = environment.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(width: 320)
            } else {
                ProgressView().controlSize(.regular)
            }
            Text(environment.detail.isEmpty ? "正在安装运行环境…" : environment.detail)
                .font(.system(size: 12))
                .foregroundColor(AppTheme.dim(scheme))

        case .failed(let message):
            Text("运行环境准备失败")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(AppTheme.danger(scheme))
            Text(message)
                .font(.system(size: 11))
                .foregroundColor(AppTheme.dim(scheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            AppButton("重试") { environment.check() }
        }
    }

    private func setupDescription(bytes runtimeBytes: Int64?, deps depSummary: String?) -> String {
        var parts: [String] = []
        if let runtimeBytes {
            parts.append("Python 运行时（约 \(ByteCountFormatter.string(fromByteCount: runtimeBytes, countStyle: .file))）")
        }
        if let depSummary, !depSummary.isEmpty {
            let size = environment.pendingDependencyBytes > 0
                ? "（约 \(ByteCountFormatter.string(fromByteCount: environment.pendingDependencyBytes, countStyle: .file))）"
                : ""
            parts.append("\(depSummary)\(size)")
        }
        if parts.isEmpty {
            return "即将自动安装 Python 运行时与交易核心依赖"
        }
        return "需安装：" + parts.joined(separator: "与")
    }
}
