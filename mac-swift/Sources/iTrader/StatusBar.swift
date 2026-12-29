import SwiftUI

// MARK: - 主窗口底部状态栏（照搬 X-iTrader-Server 的 StatusBar）
// 常驻在页面区下方，左右两区：左=服务器连通性 + 地址，右=模拟账户浮动盈亏。
// 数据全部来自 AppState（顶栏同源），不额外请求后端。
// 后端进程状态、当前页面、自动交易不再占位：前者由顶栏/日志体现，后两者顶栏已有指示。

struct StatusBar: View {
    @ObservedObject var appState: AppState

    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var preferences = Preferences.shared

    var body: some View {
        HStack(spacing: 0) {
            // 左区：服务器连通性 + 紧随其后的地址
            HStack(spacing: 6) {
                statusIcon("cellularbars", color: AppTheme.statusRed)
                Text("服务器")
                Text(serverOnline ? "已连接" : "未连接")
                    .foregroundColor(serverOnline ? HUDTheme.success(dark) : HUDTheme.destructive(dark))
                Divider().frame(height: 12)
                statusIcon("link", color: AppTheme.link)
                Text(serverUrlText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 260, alignment: .leading)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.vertical, 6)

            // 中区：当前品种交易时间条（吃左、右两区之间的剩余宽度，吃满状态栏高度）
            TradingHoursBar(table: appState.klineTradingTime)
                .frame(minWidth: 120, maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)

            // 右区：当前品种 + 策略 + 模拟账户浮动盈亏（口径同 K 线图原先的浮动盈亏标签）。
            // 三个图标都用彩色：品种=仪表盘蓝（square.grid.2x2，同 server 状态栏）、
            // 策略=手动青、盈亏=固定红（数值本身仍按盈亏着色）。
            HStack(spacing: 6) {
                // 当前品种：与 K 线图同源（appState.klineSymbol），显示「代码｜中文名」。
                // 图标沿用 server 状态栏的 square.grid.2x2
                statusIcon("square.grid.2x2", color: AppTheme.iconDashboard(scheme))
                Text(appState.displaySymbol(appState.klineSymbol))
                    .lineLimit(1)
                    .truncationMode(.tail)
                // 当前策略：模拟账户配置的策略转别名（同页面入口/历史成交口径）
                statusIcon("wand.and.stars", color: AppTheme.iconManual(scheme))
                Text("策略｜\(strategyText)")
                    .lineLimit(1)
                statusIcon("chart.line.uptrend.xyaxis", color: ChartPalette.up)
                Text("浮动盈亏")
                Text(profitText)
                    .monospacedDigit()
                    .foregroundColor(profitColor ?? HUDTheme.mutedForeground(dark))
            }
            .padding(.vertical, 6)
        }
        .font(.system(size: 12))
        .foregroundColor(HUDTheme.mutedForeground(dark))
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(HUDTheme.hudTopBar(dark, glass: preferences.isGlassEnabled))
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

    private var profitText: String {
        guard let profit = symbolFloatProfit else { return "—" }
        return ChartTool.formatSigned(profit)
    }

    /// 当前品种持仓的浮动盈亏合计（只算当前行情品种的持仓，口径同账户信息页 float_profit）。
    /// 当前品种没有持仓时为 nil（显示占位 —），不再把别的品种的盈亏显示在当前品种下。
    private var symbolFloatProfit: Double? {
        let variety = ChartTool.variety(appState.effectiveKlineSymbol)
        let contract = klineContractSymbol
        let profits = appState.simPositions
            .filter { ChartTool.matchesKlineTarget($0.symbol, varietyCode: variety, contractSymbol: contract) }
            .compactMap(\.floatProfit)
        guard !profits.isEmpty else { return nil }
        return profits.reduce(0, +)
    }

    /// 当前品种对应的策略：取模拟账户该品种最近一笔成交的来源策略并转别名（如 supertrend → 1004）。
    /// 当前品种没有成交记录（或来源不是策略）时显示占位 —，避免把别的品种的策略显示在当前品种下。
    private var strategyText: String {
        let variety = ChartTool.variety(appState.effectiveKlineSymbol)
        let contract = klineContractSymbol
        guard let latest = appState.simTradeHistory.last(where: {
            ChartTool.matchesKlineTarget($0.symbol, varietyCode: variety, contractSymbol: contract)
        }) else { return "—" }
        let source = latest.source.trimmingCharacters(in: .whitespacesAndNewlines)
        if source.isEmpty || source == "手动/外部" || source == "手动" || source == "智能信号" {
            return "—"
        }
        let alias = appState.strategyAlias(source)
        return alias.isEmpty ? source : alias
    }

    /// K 线看的是实际合约时按合约精确匹配持仓/成交，看主连时按品种码匹配（与图表叠加层同口径）
    private var klineContractSymbol: String? {
        let effective = appState.effectiveKlineSymbol
        return KlineStore.isConcreteContract(effective) ? effective : nil
    }

    private var profitColor: Color? {
        guard let profit = symbolFloatProfit else { return nil }
        return profit >= 0 ? ChartPalette.up : ChartPalette.down
    }
}
