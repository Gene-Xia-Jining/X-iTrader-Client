import SwiftUI

// MARK: - 主窗口底部状态栏（照搬 X-iTrader-Server 的 StatusBar）
// 常驻在页面区下方，左中右三区：左=后端连接 + 当前页面，中=服务器与自动交易，右=地址与版本。
// 数据全部来自 AppState（顶栏同源），不额外请求后端。

struct StatusBar: View {
    @ObservedObject var appState: AppState
    let page: AppRoute

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            // 左区：后端连接状态 + 当前页面
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: backendOnline ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(backendOnline ? HUDTheme.success(dark)
                                                       : HUDTheme.destructive(dark))
                    Text(backendText)
                }
                Divider().frame(height: 12)
                statusIcon(page.systemImage)
                Text(page.title)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 中区：服务器连通性 + 自动交易
            HStack(spacing: 20) {
                statusItem("服务器",
                           value: appState.engineStatus.serverOnline ? "已连接" : "未连接",
                           systemImage: "network")
                statusItem("自动交易",
                           value: appState.engineStatus.tradingActive ? "开" : "关",
                           systemImage: appState.engineStatus.tradingActive ? "bolt.fill" : "bolt")
            }

            // 右区：服务器地址 + 后端版本
            HStack(spacing: 12) {
                statusIcon("link")
                Text(serverUrlText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
                Divider().frame(height: 12)
                statusIcon("info.circle")
                Text(versionText)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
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

    private func statusItem(_ title: String, value: String, systemImage: String) -> some View {
        HStack(spacing: 5) {
            statusIcon(systemImage)
            Text(title)
            Text(value)
                .foregroundColor(HUDTheme.foreground(dark))
                .monospacedDigit()
        }
    }

    private func statusIcon(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 11))
            .foregroundColor(HUDTheme.mutedForeground(dark))
    }

    /// 后端进程连通性（壳 ↔ 本机后端 RPC），与「服务器连通性」（后端 ↔ 交易服务器）不是一回事
    private var backendOnline: Bool { appState.connState == .connected }

    private var backendText: String {
        switch appState.connState {
        case .connected: return "后端已连接"
        case .starting: return "后端启动中"
        case .disconnected: return "后端已断开"
        case .stopped: return "后端已退出"
        }
    }

    /// 服务器地址留空时显示占位，不显示空串
    private var serverUrlText: String {
        let url = appState.config.serverUrl
        return url.isEmpty ? "—" : url
    }

    private var versionText: String {
        appState.backendVersion.isEmpty ? "—" : appState.backendVersion
    }
}
