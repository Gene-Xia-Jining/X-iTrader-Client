import SwiftUI
import iTraderCore

/// 运行环境准备遮罩：盖在主界面上，环境就绪后自动消失。
///
/// 运行时与依赖都在包外，首次启动要下载 Python 运行时并安装依赖（一次性）。
/// 这期间后端还不存在，直接露出主界面只会是一堆「未连接」，因此用遮罩把
/// 状态与安装入口摆清楚。
///
/// 缺东西时逐项列出不满足的运行时/依赖（最低要求 vs 当前版本），并让用户选：
/// 「安装最新版本」（pip 自己算最新 + 在线发现的最新运行时）或
/// 「安装已验证版本」（构建期锁定的精确组合，探针失败时的退路）。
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
            .frame(maxWidth: 520)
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

        case .needsSetup(_, let depSummary):
            Text("需要安装运行环境")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(AppTheme.ink(scheme))
            caption(overview(deps: depSummary))
            if !environment.unmetItems.isEmpty {
                unmetList
            }
            HStack(spacing: 10) {
                AppButton("安装最新版本") { environment.installAll(exact: false) }
                AppButton("安装已验证版本", variant: .secondary) {
                    environment.installAll(exact: true)
                }
            }

        case .installing:
            if let progress = environment.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(width: 340)
            } else {
                ProgressView().controlSize(.regular)
            }
            caption(environment.detail.isEmpty ? "正在安装运行环境…" : environment.detail)

        case .failed(let message):
            Text("运行环境准备失败")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(AppTheme.danger(scheme))
            caption(message)
            HStack(spacing: 10) {
                AppButton("重试") { environment.check() }
                AppButton("安装已验证版本", variant: .secondary) {
                    environment.installAll(exact: true)
                }
            }
        }
    }

    /// 不满足项列表：逐条给出名称、要求、现状，最多占固定高度、超出可滚。
    private var unmetList: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(environment.unmetItems) { item in
                    HStack(spacing: 8) {
                        Text(item.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(AppTheme.ink(scheme))
                            .frame(width: 150, alignment: .leading)
                        // 顺序固定为「最低 → 当前 → 最新」：先看门槛，再看现状
                        Text("最低 \(item.minimum)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(AppTheme.dim(scheme))
                        Text("当前 " + (item.current ?? "未安装"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(AppTheme.danger(scheme))
                        Spacer(minLength: 8)
                        if let note = item.note {
                            Text(note)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(AppTheme.success(scheme))
                        }
                    }
                    .padding(.vertical, 5)
                    if item.id != environment.unmetItems.last?.id {
                        Divider().opacity(0.25)
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(maxHeight: 190)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(HUDTheme.hudBackground(scheme == .dark).opacity(0.6))
        )
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(AppTheme.dim(scheme))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 460)
    }

    /// 待安装内容的说明。缺运行时时还无法预知依赖缺多少，只报运行时；
    /// 运行时已有则只报依赖。
    private func overview(deps depSummary: String?) -> String {
        let count = environment.unmetItems.count
        guard count > 0 else { return "缺少运行依赖。" }
        var parts: [String] = []
        if environment.unmetItems.contains(where: { $0.kind == .runtime }) {
            let bytes = environment.latestRuntime?.bytes
            let sizeText = bytes.map {
                "（约 \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file))）"
            } ?? ""
            parts.append("Python 运行时\(sizeText)")
        }
        if let depSummary {
            let size = environment.pendingDependencyBytes > 0
                ? "，约 \(ByteCountFormatter.string(fromByteCount: environment.pendingDependencyBytes, countStyle: .file))"
                : ""
            parts.append("\(depSummary)\(size)")
        }
        let what = parts.isEmpty ? "运行依赖" : parts.joined(separator: "，以及 ")
        return "共 \(count) 项不满足。缺少 \(what)，安装到 Python 的标准共享位置，"
            + "其他使用同一运行时的应用可直接复用。"
    }
}
