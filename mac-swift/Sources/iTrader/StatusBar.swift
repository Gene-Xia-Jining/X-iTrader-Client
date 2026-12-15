import SwiftUI

// MARK: - 主窗口底部状态栏（照搬 X-iTrader-Server 的 StatusBar）
// 常驻在页面区下方，左右两区：左=服务器连通性 + 地址，右=后端版本。
// 数据全部来自 AppState（顶栏同源），不额外请求后端。
// 后端进程状态、当前页面、自动交易不再占位：前者由顶栏/日志体现，后两者顶栏已有指示。

struct StatusBar: View {
    @ObservedObject var appState: AppState

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            // 左区：服务器连通性 + 紧随其后的地址
            HStack(spacing: 6) {
                statusIcon("network", color: serverOnline ? HUDTheme.success(dark) : HUDTheme.destructive(dark))
                Text("服务器")
                Text(serverOnline ? "已连接" : "未连接")
                    .foregroundColor(serverOnline ? HUDTheme.success(dark) : HUDTheme.destructive(dark))
                Divider().frame(height: 12)
                statusIcon("link", color: AppTheme.link)
                Text(serverUrlText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 右区：后端版本
            HStack(spacing: 6) {
                statusIcon("info.circle", color: HUDTheme.mutedForeground(dark))
                Text(versionText)
            }
        }
        .font(.system(size: 12))
        .foregroundColor(HUDTheme.mutedForeground(dark))
        .padding(.horizontal, 14)
        .frame(height: 26)
        .background(HUDTheme.hudTopBar(dark))
        .overlay(alignment: .top) {
            Rectangle().fill(HUDTheme.border(dark)).frame(height: 1)
        }
    }

    private var dark: Bool { scheme == .dark }

    private func statusIcon(_ systemImage: String, color: Color) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 11))
            .foregroundColor(color)
    }

    private var serverOnline: Bool { appState.engineStatus.serverOnline }

    /// 服务器地址留空时显示占位，不显示空串
    private var serverUrlText: String {
        let url = appState.config.serverUrl
        return url.isEmpty ? "—" : url
    }

    private var versionText: String {
        appState.backendVersion.isEmpty ? "—" : appState.backendVersion
    }
}
