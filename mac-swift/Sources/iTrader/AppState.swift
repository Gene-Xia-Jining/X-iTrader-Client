import Foundation
import CryptoKit
import iTraderCore
import AppKit
import SwiftUI
import Combine

// MARK: - 模型（协议字段手工解析，见 src/backend/PROTOCOL.md）

struct LogLine: Identifiable {
    let id = UUID()
    let time: Date
    let level: String
    let message: String

    /// 日志配色随主题（对应 Qt viewmodels 的 log_colors，取 HUD 语义色）
    func color(for scheme: ColorScheme) -> Color {
        switch level {
        case "ERROR": return AppTheme.danger(scheme)
        case "WARNING": return AppTheme.warning(scheme)
        case "SUCCESS": return AppTheme.success(scheme)
        default: return AppTheme.ink(scheme)
        }
    }
}

struct AccountInfo: Identifiable, Equatable {
    let id: String
    let kind: String
    let label: String
    let tqAccount: String
    let broker: String
    let tradeAccount: String
    let symbols: [String]
    let strategy: String
    let enabled: Bool
    let hasTqPassword: Bool
    let hasTradePassword: Bool
    /// 已存密码的明文长度，仅用于按真实长度绘制掩码圆点（密码本身不回传）
    let tqPasswordLength: Int
    let tradePasswordLength: Int
    /// 仓位乘数：0 = 关闭（按服务器目标仓位 1:1 执行）
    let lotMultiplier: Int

    var isSim: Bool { kind == "sim" }

    static func from(_ dict: [String: Any]) -> AccountInfo? {
        guard let id = dict["id"] as? String else { return nil }
        return AccountInfo(
            id: id,
            kind: dict["kind"] as? String ?? "live",
            label: dict["label"] as? String ?? "",
            tqAccount: dict["tq_account"] as? String ?? "",
            broker: dict["broker"] as? String ?? "",
            tradeAccount: dict["trade_account"] as? String ?? "",
            symbols: dict["symbols"] as? [String] ?? [],
            strategy: dict["strategy"] as? String ?? "",
            enabled: dict["enabled"] as? Bool ?? true,
            hasTqPassword: dict["has_tq_password"] as? Bool ?? false,
            hasTradePassword: dict["has_trade_password"] as? Bool ?? false,
            tqPasswordLength: dict["tq_password_length"] as? Int ?? 0,
            tradePasswordLength: dict["trade_password_length"] as? Int ?? 0,
            lotMultiplier: dict["lot_multiplier"] as? Int ?? 0
        )
    }
}

/// 服务器提供的交易策略（/api/strategies 目录项）
struct StrategyInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let alias: String
    let description: String
    /// 是否管理页「设为默认」的策略；新建账户时预选它
    let isDefault: Bool

    init(id: String, name: String, alias: String = "", description: String = "",
         isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.alias = alias.isEmpty ? name : alias
        self.description = description
        self.isDefault = isDefault
    }
}

/// 「测试连接」验证通过的一组快期凭据：手机号 + 密码摘要。
/// 密码只留摘要，避免为了一个 UI 状态多存一份明文。
struct VerifiedTqCredentials: Equatable {
    let account: String
    let passwordDigest: String

    /// 落盘位置：重启后模拟页步骤 3 胶囊仍要显示为已验证。
    /// 手机号与摘要存在同一个键里（`手机号|摘要`），写入是一次原子的，
    /// 不会出现「号码更新了、摘要还是旧的」这种跨越两次写的中间态
    private static let defaultsKey = "sim.verifiedTqCredentials"

    static func digest(_ password: String) -> String {
        // 只用于本地比较与记忆验证结果，SHA256 足够；不涉及任何传输
        SHA256.hash(data: Data(password.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 密码为空表示这次验证沿用的是已存密码
    init(account: String, password: String) {
        self.account = account.trimmingCharacters(in: .whitespaces)
        passwordDigest = Self.digest(password)
    }

    private init(account: String, passwordDigest: String) {
        self.account = account
        self.passwordDigest = passwordDigest
    }

    func matches(account: String, password: String) -> Bool {
        self.account == account.trimmingCharacters(in: .whitespaces)
            && passwordDigest == Self.digest(password)
    }

    /// 恢复上次验证通过的记录；只回读手机号与摘要，没有任何明文。
    /// 手机号为空即视为未验证（摘要空串是合法值，表示沿用已存密码）
    static func loadFromDefaults() -> VerifiedTqCredentials? {
        guard let raw = UserDefaults.standard.string(forKey: defaultsKey) else { return nil }
        let parts = raw.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return nil }
        return VerifiedTqCredentials(account: String(parts[0]), passwordDigest: String(parts[1]))
    }

    func saveToDefaults() {
        UserDefaults.standard.set("\(account)|\(passwordDigest)", forKey: Self.defaultsKey)
    }

    static func clearDefaults() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}

/// token 申请记录（服务器 /api/tokens/requests 返回项）
struct TokenRecord: Identifiable, Equatable {    let id: String
    let description: String
    let status: String
    let createdAt: Date?
    let expiresAt: Date?
    let useCount: Int
    /// 服务器是否还留有可领取的明文（首次领取后即为 false）
    let claimable: Bool

    /// 状态中文文案（对应服务器 status 字段）
    var statusText: String {
        switch status {
        case "pending": return "待审核"
        case "approved": return "已通过"
        case "rejected": return "已拒绝"
        default: return status
        }
    }

    static func from(_ dict: [String: Any]) -> TokenRecord? {
        guard let id = dict["token_id"] as? String else { return nil }
        // JSONSerialization 把 JSON 数字解成 NSNumber，Int/Double 都经由它转换
        let created = (dict["created_at"] as? NSNumber)?.doubleValue
        let expires = (dict["expires_at"] as? NSNumber)?.doubleValue
        return TokenRecord(
            id: id,
            description: dict["description"] as? String ?? "",
            status: dict["status"] as? String ?? "pending",
            createdAt: created.map { Date(timeIntervalSince1970: $0) },
            expiresAt: expires.map { Date(timeIntervalSince1970: $0) },
            useCount: (dict["use_count"] as? NSNumber)?.intValue ?? 0,
            claimable: dict["claimable"] as? Bool ?? false
        )
    }
}

/// K 线单根数据（后端 klines RPC 的 bars 契约；datetime 为毫秒时间戳）
struct KlineBar: Equatable {
    let datetime: Int64
    let open: Double?
    let high: Double?
    let low: Double?
    let close: Double?
    let volume: Double?

    static func from(_ dict: [String: Any]) -> KlineBar? {
        guard let dt = dict["datetime"] as? NSNumber else { return nil }
        return KlineBar(
            datetime: dt.int64Value,
            open: (dict["open"] as? NSNumber)?.doubleValue,
            high: (dict["high"] as? NSNumber)?.doubleValue,
            low: (dict["low"] as? NSNumber)?.doubleValue,
            close: (dict["close"] as? NSNumber)?.doubleValue,
            volume: (dict["volume"] as? NSNumber)?.doubleValue
        )
    }
}

/// 行情区订阅默认值与持久化回读（品种默认上证50股指期货主连，周期默认 15 分钟）
enum KlineBarDefaults {
    static let defaultSymbol = "KQ.m@CFFEX.IH"
    static let defaultDuration = KlineDuration.m15.rawValue
    // 蜡烛缩放边界（与 ChartView 内的常量一致），存档值按此收敛；下限 0.2 供「适应」铺满全部根
    static let candleWidthRange: ClosedRange<CGFloat> = 0.2...16
    static let defaultCandleWidth: CGFloat = 4.343

    static var symbol: String {
        UserDefaults.standard.string(forKey: "kline.symbol") ?? defaultSymbol
    }
    static var duration: String {
        UserDefaults.standard.string(forKey: "kline.duration") ?? defaultDuration
    }

    /// 上次缩放级别（蜡烛宽度）；无存档或越界按默认
    static var candleWidth: CGFloat {
        guard let saved = UserDefaults.standard.object(forKey: "kline.candleWidth") as? Double else {
            return defaultCandleWidth
        }
        return min(candleWidthRange.upperBound, max(candleWidthRange.lowerBound, CGFloat(saved)))
    }

    static func saveCandleWidth(_ width: CGFloat) {
        UserDefaults.standard.set(Double(width), forKey: "kline.candleWidth")
    }
}

/// 行情区周期档位（与后端 DURATIONS 一一对应；rawValue 即工具条胶囊文案）
enum KlineDuration: String, CaseIterable, Identifiable {
    // 周期按钮从左到右按「短周期 → 长周期」排列（5M 15M 30M 1H 1D）
    case m5 = "5m"
    case m15 = "15m"
    case m30 = "30m"
    case hour = "1h"
    case day = "1d"

    var id: String { rawValue }
}

struct AccountRuntime: Identifiable {
    let id: String
    var running: Bool
    var serverConnected: Bool
}

struct EngineStatus {
    var autoTrade = false
    var tradingActive = false
    /// iTrader 服务器连通性（后端心跳常驻探测，与引擎是否运行无关）
    var serverOnline = false
    /// 最近一次探测失败的原因（在线时为空串），来自后端心跳
    var serverError = ""
    var accounts: [AccountRuntime] = []

    static func from(_ dict: [String: Any]) -> EngineStatus {
        var s = EngineStatus()
        s.autoTrade = dict["auto_trade"] as? Bool ?? false
        s.tradingActive = dict["trading_active"] as? Bool ?? false
        s.serverOnline = dict["server_online"] as? Bool ?? false
        s.serverError = dict["server_error"] as? String ?? ""
        s.accounts = (dict["accounts"] as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["account_id"] as? String else { return nil }
            return AccountRuntime(
                id: id,
                running: item["running"] as? Bool ?? false,
                serverConnected: item["server_connected"] as? Bool ?? false
            )
        }
        return s
    }
}

struct ConfigInfo: Equatable {
    var serverUrl = ""
    var proxyUrl = ""

    static func from(_ dict: [String: Any]) -> ConfigInfo {
        var c = ConfigInfo()
        c.serverUrl = dict["server_url"] as? String ?? ""
        c.proxyUrl = dict["proxy_url"] as? String ?? ""
        return c
    }
}

enum ConnState {
    case starting
    case connected
    case disconnected
    case stopped  // 后端主动退出（quit）
}

enum UpdatePhase: Equatable {
    case idle
    case checking
    case available(version: String, fullURL: String)
    case latest(String)
    /// GitHub 匿名额度用尽：携带提示文案与下载页地址，供弹窗引导手动下载
    case rateLimited(message: String, downloadURL: String)
    case downloading
    case ready(kind: String)
    case failed(String)
}

// MARK: - AppState

@MainActor
final class AppState: ObservableObject {
    @Published var connState: ConnState = .starting
    /// 首次连上后端后置 true（粘性：之后断线重连仍留在主界面，不再回启动页）
    @Published private(set) var hasConnectedOnce = false
    @Published var backendVersion = ""
    /// 运行环境（Python 解释器 + 依赖）的准备状态。必须先于后端就绪：
    /// 运行时与依赖都在包外，首次启动需安装。
    let environment = EnvironmentInstaller()
    /// 应用更新（壳内实现，替代后端 update RPC）
    let updateService = UpdateService()
    @Published var logs: [LogLine] = []
    @Published var engineStatus = EngineStatus()
    @Published var accounts: [AccountInfo] = []
    @Published var config = ConfigInfo()
    @Published var serverSymbols: [String] = []
    /// 品种中文名映射（symbol -> name），来自服务器品种库；无名的品种不在表中
    @Published var serverSymbolNames: [String: String] = [:]
    @Published var symbolsMessage = ""
    @Published var symbolsFetching = false
    /// 服务器提供的交易策略（模拟页第 6 步、实盘页单选）
    @Published var serverStrategies: [StrategyInfo] = []
    @Published var strategiesMessage = ""
    @Published var strategiesFetching = false
    @Published var tokenStatus = ""
    /// token 申请记录（服务器返回，倒序）
    @Published var tokenRecords: [TokenRecord] = []
    /// 当前生效的 token 来自哪条申请记录（nil 表示本地无可用 token）
    @Published var activeTokenId: String?
    /// 本地缓存过明文、可切换回去的记录 id
    @Published var cachedTokenIds: Set<String> = []
    @Published var updatePhase = UpdatePhase.idle
    /// 下载进度百分比；-1 表示总大小未知
    @Published var updateProgress = -1
    /// 正在安装（壳已替换安装物，等新壳拉起）：弹窗据此区分
    /// 「已下载待安装」和「安装中」
    @Published private(set) var updateInstalling = false
    @Published var lastActionError = ""
    /// 自动交易启动被预检拦截的问题列表；非空时顶栏弹出清单，用户确认后清空
    @Published var startBlockedIssues: [String] = []
    /// 启动检查进行中（顶栏按钮置灰防重复点击）
    @Published var startChecking = false
    /// 启动/停止的当前阶段文案（如「测试天勤连接…」），空串表示没有在跑。
    /// engine.start 是一次 RPC 调用，过程状态只能靠后端 engine_start_progress 事件推来
    @Published var startProgressText = ""
    /// 整次启动的百分比（后端按各阶段权重折算）；-1 表示该阶段没有可画的进度
    @Published var startProgressPct = -1
    /// 「测试连接」验证通过的那组快期凭据（手机号 + 密码摘要），跨页面、跨重启保留。
    /// 只存摘要不存明文：这里只用于让步骤 3 胶囊显示绿色，不参与任何登录
    @Published private(set) var verifiedTqCredentials: VerifiedTqCredentials? =
        VerifiedTqCredentials.loadFromDefaults()
    /// 交易记录版本号（后端实时推送变动或主动刷新时递增）
    @Published var recordsRevision: Int = 0
    /// 本地内存中各类别账户的交易记录缓存（kind -> [AccountRecords]）
    @Published var cachedRecords: [String: [AccountRecords]] = [:]
    // K 线行情（模拟页行情区，直连天勤）：品种 / 周期是用户主动切换的低频状态，
    // 留在 AppState 供页面过滤明细表；高频的序列 / 错误 / 加载态放独立 store，
    // 由 ChartView 单独订阅，tick 不再触发顶栏 / 状态栏 / 模拟页表单重建。
    /// 用户在品种弹层选择的品种（持久化）。K 线实际订阅看 effectiveKlineSymbol：
    /// 该品种有持仓合约时自动跟随持仓合约，否则回落本值。
    @Published var klineSymbol: String = KlineBarDefaults.symbol {
        didSet { UserDefaults.standard.set(klineSymbol, forKey: "kline.symbol") }
    }
    @Published var klineDuration: String = KlineBarDefaults.duration {
        didSet { UserDefaults.standard.set(klineDuration, forKey: "kline.duration") }
    }
    /// 实际用于 K 线订阅与叠加层过滤的合约：恒等于 klineSymbol（用户所选品种，通常是主连）。
    /// 曾跟随持仓合约（0.7.53~0.8.73），但那样会把同品种其它合约的历史成交整体过滤掉、
    /// 换月后图上只剩当前合约那几笔三角形，故改回按品种显示（0.8.74）。
    /// 不持久化：重启后由 klineSymbol 重新推导。
    @Published private(set) var effectiveKlineSymbol: String = KlineBarDefaults.symbol
    let klineStore = KlineStore()
    /// 当前订阅品种的交易时段（状态栏时间条用）。单独一个 @Published 字段：
    /// K 线 tick 不碰它，只有时段表真正变化时才通知状态栏重绘。
    @Published private(set) var klineTradingTime: TradingTimeTable = .empty

    private func updateKlineTradingTime(_ table: TradingTimeTable) {
        guard table != klineTradingTime else { return }
        klineTradingTime = table
    }

    /// 品种 / 成交变化后重算订阅目标。K 线恒按用户所选品种显示（见 effectiveKlineSymbol），
    /// 所以这里只在 klineSymbol 本身变化时才重订阅；持仓与成交变化不再影响订阅目标。
    func syncEffectiveKlineSymbol() {
        guard klineSymbol != effectiveKlineSymbol else { return }
        effectiveKlineSymbol = klineSymbol
        klineStore.setRequest(symbol: klineSymbol, duration: klineDuration)
        updateKlineTradingTime(.empty)
        subscribeKlines()
        // 换品种后失败标记要换成新物种的记录（trades.failed 按当前品种查）
        fetchFailedSignals()
    }

    private var backend: BackendProcess?
    private var client: RpcClient?
    private var started = false
    private var signalSources: [DispatchSourceSignal] = []
    /// 进行中的连接循环：断开事件由 RPC 断链与进程退出两处触发，去重避免并发多份循环
    private var reconnectTask: Task<Void, Never>?
    /// 常驻的定时静默更新检查任务（连接成功后立即探测，运行期间每小时再测一次）
    private var periodicUpdateCheckTask: Task<Void, Never>?
    /// 启动进度平滑爬行任务（展示层动效，自驱推进到当前阶段上限）
    private var startCreepTask: Task<Void, Never>?
    /// 壳端自驱的服务器健康探测任务（每 10 秒打 /api/health，解耦后端）
    private var serverProbeTask: Task<Void, Never>?
    /// 壳端按需驱动的 Token 审批轮询任务
    private var tokenPollTask: Task<Void, Never>?
    private var tokenPollingHolders: Int = 0

    // -------- 启动 / 重连 --------

    func start() {
        guard !started else { return }
        started = true
        Self.purgeLegacyPreferences()
        installExitHooks()
        // 先准备运行环境（Python 运行时 + 依赖），就绪后再连后端。
        // 观察 environment 的 phase：ready 时才启动连接循环。
        environmentObserver = environment.$phase.sink { [weak self] phase in
            guard let self, phase == .ready else { return }
            self.reconnect()
        }
        environment.check()
    }

    /// 环境就绪的观察者（start 里建立）
    private var environmentObserver: AnyCancellable?

    /// 清理已废弃的偏好键：交易记录页不再有模拟 / 实盘分段（模拟账户的记录已并入
    /// 模拟交易页的「账户信息」tab），老版本留下的选择已无意义。
    /// removeObject 对不存在的键是空操作，因此每次启动执行都不会有副作用。
    private static func purgeLegacyPreferences() {
        UserDefaults.standard.removeObject(forKey: "tradeRecords.kind")
    }

    /// 触发一次重连（已有的连接循环未结束时不重复启动）
    private func reconnect() {
        guard reconnectTask == nil else { return }
        reconnectTask = Task {
            await connectLoop()
            reconnectTask = nil
        }
    }

    /// 壳退出时终止后端，避免孤儿后端常驻（后端收到 SIGINT 走优雅退出）。
    /// AppKit 优雅退出走 willTerminateNotification；SIGTERM/SIGINT 不经过它，
    /// 需要单独接管（否则 pkill/kill 直接杀壳，后端成孤儿）。
    private func installExitHooks() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.backend?.terminate()
            }
        }
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)  // 屏蔽默认终止行为，交给 DispatchSource
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                // 队列是主队列：BackendProcess 主线程隔离，在这里同步执行是安全的
                MainActor.assumeIsolated {
                    self?.backend?.terminate()
                }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func connectLoop() async {
        while !Task.isCancelled {
            do {
                let proc = try backend ?? {
                    let p = try BackendProcess()
                    p.onExit = { [weak self] in
                        Task { @MainActor in self?.handleBackendExit() }
                    }
                    backend = p
                    return p
                }()
                let info = try await proc.connectOrStart()
                let rpc = RpcClient(info: info)
                await rpc.setHandlers(
                    event: { [weak self] name, data in
                        Task { @MainActor in self?.handleEvent(name: name, data: data) }
                    },
                    disconnect: { [weak self] in
                        Task { @MainActor in self?.handleDisconnect() }
                    }
                )
                try await rpc.connect()
                client = rpc
                connState = .connected
                hasConnectedOnce = true
                appendLog(level: "SUCCESS", message: "已连接后端 \(info.version) (pid \(info.pid))")
                // 版本号由壳自身读 bundle，不再依赖后端握手
                backendVersion = UpdateService.appVersion()
                // 清理上次更新遗留的 .old-* 备份
                UpdateService.cleanupStaleBackups()
                // 更新安装完成后新壳的首次连接：状态回到 idle
                if case .ready = updatePhase {
                    updatePhase = .idle
                    updateProgress = -1
                    updateInstalling = false
                }
                await refreshAll()
                // 连接建立后补拉 Token 审批状态：页面进入时的首次拉取可能发生在
                // RPC 连接建立之前（失败静默），若不在此处补拉，已批准的 Token
                // 在壳启动前就已领取、广播事件早已丢失，界面会一直停在「未申请」。
                refreshTokenStatus()
                // 冷启动预热品种/策略：品种强制绕过当日缓存，取服务器当天的最新列表
                // （新上架/下架品种无需等跨天）；拉取失败时后端会回退旧缓存，不会白屏。
                // 恢复上次页面若正好是模拟/实盘，此时列表已就绪，不会只剩兜底品种。
                fetchSymbols(force: true)
                fetchStrategies()
                startPeriodicUpdateCheck()
                startServerHealthProbe()
                return
            } catch {
                connState = .disconnected
                appendLog(level: "ERROR", message: "连接后端失败: \(error.localizedDescription)，3 秒后重试")
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private func handleDisconnect() {
        // 后端退出（quit/update）或崩溃：区分展示，连接循环在 quit 场景外继续重连
        client = nil
        guard connState != .stopped else { return }
        connState = .disconnected
        appendLog(level: "WARNING", message: "与后端断开，正在重连…")
        reconnect()
    }

    private func handleBackendExit() {
        client = nil
        guard connState != .stopped else { return }
        connState = .disconnected
        appendLog(level: "ERROR", message: "后端进程已退出，正在重启…")
        appendLog(level: "ERROR", message: "完整日志：\(AppPaths.backendLogFile.path)")
        reconnect()
    }

    // -------- RPC 封装 --------

    /// params 所有权转给 RPC actor，返回值随之转回主线程：RPC 的 JSON 用 [String: Any] 装
    /// （不是 Sendable），跨隔离域靠所有权交接通过 Swift 6 检查。
    func call(method: String, params: sending [String: Any] = [:]) async throws -> [String: Any] {
        guard let rpc = client else { throw RpcError.connectionClosed }
        return try await rpc.call(method: method, params: params)
    }

    func runAction(method: String, params: [String: Any] = [:]) async {
        do {
            lastActionError = ""
            _ = try await call(method: method, params: params)
        } catch {
            lastActionError = error.localizedDescription
            appendLog(level: "ERROR", message: "\(method) 失败: \(error.localizedDescription)")
        }
    }

    private func refreshAll() async {
            if let status = try? await call(method: "app.status") {
                if let cfg = status["config"] as? [String: Any] { config = ConfigInfo.from(cfg) }
            accounts = (status["accounts"] as? [[String: Any]] ?? []).compactMap(AccountInfo.from)
            if let engines = status["engines"] as? [String: Any] { engineStatus = EngineStatus.from(engines) }
        }
    }

    // -------- 事件处理 --------

    private func handleEvent(name: String, data: [String: Any]) {
        switch name {
        case "log":
            appendLog(
                level: data["level"] as? String ?? "INFO",
                message: data["message"] as? String ?? ""
            )
        case "status":
            engineStatus.tradingActive = data["trading_active"] as? Bool ?? engineStatus.tradingActive
            // 心跳广播只带全局 server_online（无 account_id）；引擎广播两者都带
            if let online = data["server_online"] as? Bool {
                engineStatus.serverOnline = online
            }
            if let error = data["server_error"] as? String {
                engineStatus.serverError = error
            }
            if let accountID = data["account_id"] as? String,
               let idx = engineStatus.accounts.firstIndex(where: { $0.id == accountID }) {
                engineStatus.accounts[idx].serverConnected = data["server_connected"] as? Bool ?? false
            }
        case "trading_started", "trading_stopped":
            Task { await refreshEngineOnly() }
        case "config_changed":
            Task { await refreshAll() }
        case "token_status":
            applyTokenStatus(data)
        case "signal_received":
            if let signal = data["signal"] as? [String: Any] {
                appendLog(level: "INFO", message: "收到信号: \(signal["symbol"] ?? "?") 目标仓位 \(signal["target_position"] ?? "?")")
            }
        case "trade_executed":
            appendLog(level: "SUCCESS", message: "交易已执行: \(data["symbol"] ?? "?") 仓位 \(data["target_position"] ?? "?")")
            simTradesRevision += 1
            // 补单成功 / 新信号执行成功后，之前那条失败记录会从标记里消失
            fetchFailedSignals()
        case "trade_failed":
            appendLog(level: "ERROR", message: "交易失败: \(data["symbol"] ?? "?") \(data["error"] ?? "")")
            // K 线失败标记随失败信号刷新（后端已按「方向未变」过滤）
            fetchFailedSignals()
        case "klines":
            // K 线推送：迟到事件过滤与增量合并都下沉到 KlineStore，
            // 只有订阅它的 ChartView 会重建，顶栏/状态栏/模拟页表单不受影响
            let incomingSymbol = data["symbol"] as? String ?? ""
            let incomingDuration = data["duration"] as? String ?? ""
            klineStore.apply(
                symbol: incomingSymbol,
                duration: incomingDuration,
                bars: data["bars"] as? [[String: Any]] ?? [],
                full: data["full"] as? Bool == true,
                oldContract: data["old_contract"] as? String ?? "",
                oldBars: data["old_bars"] as? [[String: Any]] ?? []
            )
            // 交易时段随快照更新（仅当该事件属于当前订阅，避免迟到事件覆盖）
            if klineStore.acceptsRequest(symbol: incomingSymbol, duration: incomingDuration) {
                updateKlineTradingTime(
                    TradingTimeTable.from(data["trading_time"] as? [String: Any])
                )
            }
        case "trading_records_updated":
            if let kind = data["kind"] as? String,
               let recordDict = data["record"] as? [String: Any],
               let newRecord = AccountRecords.from(recordDict) {
                var current = cachedRecords[kind] ?? []
                if let idx = current.firstIndex(where: { $0.id == newRecord.id }) {
                    current[idx] = newRecord
                } else {
                    current.append(newRecord)
                }
                cachedRecords[kind] = current
                // recordsRevision 供账户信息页跟随资金/持仓变化实时刷新
                recordsRevision += 1
                // 行情区逐笔明细只随「成交」变化刷新：资金快照每个 tick 都会到，
                // 但绝大多数 tick 的成交 id 集合不变——此时不递增 simTradesRevision，
                // 壳就不会为此发 trading.records RPC（后端要查 SQLite 全历史 + 深拷贝）
                if kind == "sim" || kind == "live" {
                    applyPushedRecord(kind: kind, newRecord: newRecord)
                }
            }
        case "engine_start_progress":
            // 只在开关操作进行中采纳：过期事件（如别的客户端发起的启停）不该
            // 让本机顶栏显示一个不存在的进度
            guard startChecking else { break }
            startProgressText = data["text"] as? String ?? ""
            let pct = data["pct"] as? Int ?? -1
            let ceil = data["ceil"] as? Int ?? -1
            if pct >= 0 {
                startProgressPct = max(startProgressPct, pct)
            }
            // 空档期平滑爬行：在未到达 ceil 之前按 0.8s 步长 +1 缓慢推进（不超过 99%）
            startCreepTask?.cancel()
            if ceil > startProgressPct && ceil <= 99 {
                startCreepTask = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 800_000_000)
                        guard let self, self.startChecking else { break }
                        if self.startProgressPct < ceil && self.startProgressPct < 99 {
                            self.startProgressPct += 1
                        } else {
                            break
                        }
                    }
                }
            }
        case "backend_stopping":
            appendLog(level: "WARNING", message: "后端正在退出（\(data["reason"] ?? "")）")
            // 后端 quit：断开并让壳一并退出，避免壳还在跑却连不上后端
            connState = .stopped
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NSApp.terminate(nil)
            }
        default:
            break
        }
    }

    private func refreshEngineOnly() async {
        if let engines = try? await call(method: "engine.status") {
            engineStatus = EngineStatus.from(engines)
        }
    }

    private func appendLog(level: String, message: String) {
        logs.append(LogLine(time: Date(), level: level, message: message))
        if logs.count > 500 { logs.removeFirst(logs.count - 500) }
    }

    // -------- 业务动作 --------

    /// 启动前账户表单本地即时校验（缺项直接 0ms 弹窗拦截，不发无效 RPC）
    func preflightAccountIssues(kind: String?) -> [String] {
        var issues: [String] = []
        let enabledAccounts = accounts.filter { $0.enabled && (kind == nil || $0.kind == kind) }
        if enabledAccounts.isEmpty {
            if let kind {
                let label = kind == "sim" ? "模拟" : "实盘"
                issues.append("没有已启用或已配置的\(label)账户，请先在\(label)交易页配置并启用账户")
            } else {
                issues.append("没有已启用的账户，请先在模拟/实盘页启用至少一个账户")
            }
            return issues
        }
        for acc in enabledAccounts {
            let label = acc.label.isEmpty ? acc.id : acc.label
            if acc.tqAccount.trimmingCharacters(in: .whitespaces).isEmpty {
                issues.append("账户「\(label)」未配置快期账号")
            }
            if !acc.hasTqPassword && acc.tqPasswordLength == 0 {
                issues.append("账户「\(label)」未配置快期密码")
            }
            if acc.symbols.isEmpty {
                issues.append("账户「\(label)」未选择交易品种")
            }
            if acc.strategy.trimmingCharacters(in: .whitespaces).isEmpty {
                issues.append("账户「\(label)」未选择交易策略")
            }
            if acc.kind == "live" {
                if acc.broker.trimmingCharacters(in: .whitespaces).isEmpty {
                    issues.append("实盘账户「\(label)」未选择期货公司")
                }
                if acc.tradeAccount.trimmingCharacters(in: .whitespaces).isEmpty {
                    issues.append("实盘账户「\(label)」未填写资金账号")
                }
                if !acc.hasTradePassword && acc.tradePasswordLength == 0 {
                    issues.append("实盘账户「\(label)」未填写交易密码")
                }
            }
        }
        return issues
    }

    /// 自动交易开关。开启时前端即时预检阻断，后端做二次兜底：
    /// 不通过则发布到 startBlockedIssues 由顶栏弹窗展示并拦住。
    func toggleTrading(_ on: Bool, kind: String? = nil) {
        guard !startChecking else { return }
        if on {
            let localIssues = preflightAccountIssues(kind: kind)
            if !localIssues.isEmpty {
                startBlockedIssues = localIssues
                let kindLabel = kind == "sim" ? "模拟" : (kind == "live" ? "实盘" : "")
                appendLog(level: "WARNING", message: "\(kindLabel)自动交易未启动：共 \(localIssues.count) 项检查未通过")
                return
            }
        }
        startChecking = true
        startBlockedIssues = []
        startProgressText = ""
        startProgressPct = -1
        Task {
            defer {
                startChecking = false
                startCreepTask?.cancel()
                startCreepTask = nil
                startProgressText = ""
                startProgressPct = -1
            }
            do {
                lastActionError = ""
                var params: [String: Any] = [:]
                if let kind { params["kind"] = kind }
                _ = try await call(method: on ? "engine.start" : "engine.stop", params: params)
            } catch let error as RpcError {
                let issues = error.issues
                if !issues.isEmpty {
                    startBlockedIssues = issues
                    let kindLabel = kind == "sim" ? "模拟" : (kind == "live" ? "实盘" : "")
                    appendLog(level: "WARNING", message: "\(kindLabel)自动交易未启动：共 \(issues.count) 项检查未通过")
                } else {
                    lastActionError = error.localizedDescription
                    appendLog(level: "ERROR", message: "engine.start 失败: \(error.localizedDescription)")
                }
            } catch {
                lastActionError = error.localizedDescription
                appendLog(level: "ERROR", message: "engine.start 失败: \(error.localizedDescription)")
            }
            await refreshEngineOnly()
        }
    }

    /// 判定某种类型（sim 或 live）的账户当前是否有引擎在运行
    func isKindRunning(_ kind: String) -> Bool {
        engineStatus.accounts.contains { acc in
            acc.running && accounts.first(where: { $0.id == acc.id })?.kind == kind
        }
    }

    func setAutoTrade(_ value: Bool) {
        Task {
            await runAction(method: "engine.set_auto_trade", params: ["value": value])
        }
    }

    func saveConfig(serverUrl: String?, proxyUrl: String?) {
        var params: [String: Any] = [:]
        if let serverUrl { params["server_url"] = serverUrl }
        if let proxyUrl { params["proxy_url"] = proxyUrl }
        Task {
            await runAction(method: "config.save", params: params)
            if serverUrl != nil { await probeServerHealth() }
        }
    }

    /// 服务器健康自驱动探测：每 10 秒直接向服务器 /api/health 发起请求（超时 5s），
    /// 结果直接驱动顶栏服务器胶囊，解耦后端。
    func startServerHealthProbe() {
        serverProbeTask?.cancel()
        serverProbeTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.probeServerHealth()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    private func probeServerHealth() async {
        let url = config.serverUrl.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else {
            if engineStatus.serverOnline {
                engineStatus.serverOnline = false
                engineStatus.serverError = "服务器地址未配置"
            }
            return
        }
        var normalized = url
        if !normalized.hasPrefix("http://") && !normalized.hasPrefix("https://") {
            normalized = "http://" + normalized
        }
        let base = normalized.hasSuffix("/") ? String(normalized.dropLast()) : normalized
        guard let healthUrl = URL(string: base + "/api/health") else {
            engineStatus.serverOnline = false
            engineStatus.serverError = "服务器地址无效"
            return
        }
        let request = URLRequest(url: healthUrl, timeoutInterval: 5)
        do {
            let (_, resp) = try await URLSession.shared.data(for: request)
            if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                if !engineStatus.serverOnline {
                    appendLog(level: "INFO", message: "服务器已连接")
                }
                engineStatus.serverOnline = true
                engineStatus.serverError = ""
            } else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let reason = "服务器返回 HTTP \(code)"
                if engineStatus.serverOnline || engineStatus.serverError != reason {
                    appendLog(level: "WARNING", message: "服务器连接断开: \(base)（\(reason)）")
                }
                engineStatus.serverOnline = false
                engineStatus.serverError = reason
            }
        } catch {
            let reason = Self.describeServerError(error)
            if engineStatus.serverOnline || engineStatus.serverError != reason {
                appendLog(level: "WARNING", message: "服务器连接断开: \(base)（\(reason)）")
            }
            engineStatus.serverOnline = false
            engineStatus.serverError = reason
        }
    }

    private static func describeServerError(_ error: Error) -> String {
        let raw = error.localizedDescription.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { return error.localizedDescription }
        switch error {
        case is URLError where (error as? URLError)?.code == .timedOut:
            return "请求超时（\(raw)）"
        case is URLError where (error as? URLError)?.code == .cannotConnectToHost:
            return "无法建立连接（\(raw)）"
        case is URLError:
            return "无法建立连接（\(raw)）"
        default:
            return raw
        }
    }

    /// 「获取失败: <详情>」消息的详情部分（去掉前缀）；不是获取失败消息时返回空串。
    /// 界面统一「××失败：」一行 + 详情另起一行红字显示，错误详情不再跟在提示语后面。
    static func fetchFailureDetail(_ message: String) -> String {
        let prefix = "获取失败: "
        guard message.hasPrefix(prefix) else { return "" }
        return String(message.dropFirst(prefix.count))
    }

    /// 品种列表本地缓存键（北京时间自然日；与后端 SQLite 缓存口径一致）
    private static let symbolsCacheDateKey = "symbols.cacheDate"
    private static let symbolsCachePayloadKey = "symbols.cachePayload"

    /// 北京时间自然日字符串（yyyy-MM-dd，固定 UTC+8 偏移，与后端口径一致）
    static func beijingTodayString() -> String {
        let beijing = TimeZone(secondsFromGMT: 8 * 3600)!
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = beijing
        return formatter.string(from: Date())
    }

    /// force=true 时绕过本地每日缓存，立即向服务器拉取（冷启动预热用）
    func fetchSymbols(force: Bool = false) {
        guard !symbolsFetching else { return }
        if !force {
            let today = Self.beijingTodayString()
            if let cachedDate = UserDefaults.standard.string(forKey: Self.symbolsCacheDateKey), cachedDate == today,
               let cachedSymbols = UserDefaults.standard.array(forKey: Self.symbolsCachePayloadKey) as? [[String: Any]],
               !cachedSymbols.isEmpty {
                var cachedNames: [String: String] = [:]
                var cachedCodes: [String] = []
                for item in cachedSymbols {
                    guard let symbol = item["symbol"] as? String, !symbol.isEmpty else { continue }
                    cachedCodes.append(symbol)
                    if let name = item["name"] as? String, !name.isEmpty {
                        cachedNames[symbol] = name
                    }
                }
                serverSymbols = cachedCodes
                serverSymbolNames = cachedNames
                symbolsMessage = cachedCodes.isEmpty ? "" : "获取成功，共 \(cachedCodes.count) 个品种（本地缓存）"
                return
            }
        }
        symbolsFetching = true
        Task {
            defer { symbolsFetching = false }
            do {
                lastActionError = ""
                let resp = try await call(method: "symbols.fetch", params: force ? ["force": true] : [:])
                var symbols: [String] = []
                var names: [String: String] = [:]
                if let list = resp["symbols"] as? [[String: Any]] {
                    for item in list {
                        let symbol = item["symbol"] as? String ?? ""
                        guard !symbol.isEmpty else { continue }
                        symbols.append(symbol)
                        if let name = item["name"] as? String, !name.isEmpty {
                            names[symbol] = name
                        }
                    }
                } else if let list = resp["symbols"] as? [String] {
                    symbols = list  // 旧版后端：纯代码列表
                }
                serverSymbols = symbols
                serverSymbolNames = names
                symbolsMessage = resp["message"] as? String ?? ""
                if !symbols.isEmpty {
                    let date = UserDefaults.standard.string(forKey: Self.symbolsCacheDateKey) ?? ""
                    if date != Self.beijingTodayString() {
                        UserDefaults.standard.set(Self.beijingTodayString(), forKey: Self.symbolsCacheDateKey)
                    }
                    UserDefaults.standard.set(symbols.map { ["symbol": $0, "name": names[$0] ?? ""] }, forKey: Self.symbolsCachePayloadKey)
                }
            } catch {
                if !serverSymbols.isEmpty {
                    symbolsMessage = "刷新失败，使用本地缓存（\(error.localizedDescription)）"
                } else {
                    symbolsMessage = "获取失败: \(error.localizedDescription)"
                }
            }
        }
    }

    func fetchStrategies() {
        guard !strategiesFetching else { return }
        strategiesFetching = true
        Task {
            defer { strategiesFetching = false }
            do {
                lastActionError = ""
                let resp = try await call(method: "strategies.fetch")
                let list = (resp["strategies"] as? [[String: Any]] ?? []).compactMap { item -> StrategyInfo? in
                    guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                    let name = item["name"] as? String ?? ""
                    let alias = item["alias"] as? String ?? name
                    return StrategyInfo(
                        id: id,
                        name: name,
                        alias: alias,
                        description: item["description"] as? String ?? "",
                        isDefault: item["is_default"] as? Bool ?? false
                    )
                }
                serverStrategies = list
                strategiesMessage = resp["message"] as? String ?? ""
            } catch {
                serverStrategies = []
                strategiesMessage = "获取失败: \(error.localizedDescription)"
            }
        }
    }

    /// 品种显示文本：有中文名时「代码｜中文」，否则纯代码（选中/保存仍用代码本身）
    func displaySymbol(_ symbol: String) -> String {
        if let name = serverSymbolNames[symbol], !name.isEmpty {
            return "\(symbol)｜\(name)"
        }
        return symbol
    }

    // -------- K 线行情（模拟页行情区，直连天勤） --------

    /// 订阅 K 线：品种 / 周期变化时调用；重复调用同请求等价于重新拉取快照
    func subscribeKlines() {
        guard !effectiveKlineSymbol.isEmpty, connState == .connected else { return }
        klineStore.loading = true
        let requestedSymbol = effectiveKlineSymbol
        let requestedDuration = klineDuration
        Task {
            defer { klineStore.loading = false }
            do {
                let resp = try await call(
                    method: "klines.subscribe",
                    params: ["symbol": requestedSymbol, "duration": requestedDuration]
                )
                // 期间请求可能又切换了：apply 内部按 store 的当前基准过滤迟到响应
                // （品种码对齐，后端会把裸品种码规范化为主连符号）
                klineStore.apply(
                    symbol: resp["symbol"] as? String ?? "",
                    duration: resp["duration"] as? String ?? "",
                    bars: resp["bars"] as? [[String: Any]] ?? [],
                    full: true,
                    oldContract: resp["old_contract"] as? String ?? "",
                    oldBars: resp["old_bars"] as? [[String: Any]] ?? []
                )
                if klineStore.acceptsRequest(
                    symbol: resp["symbol"] as? String ?? "",
                    duration: resp["duration"] as? String ?? ""
                ) {
                    updateKlineTradingTime(
                        TradingTimeTable.from(resp["trading_time"] as? [String: Any])
                    )
                }
                klineStore.error = resp["error"] as? String ?? ""
            } catch {
                klineStore.bars = []
                updateKlineTradingTime(.empty)
                klineStore.error = error.localizedDescription
            }
        }
    }

    /// 切换订阅目标（品种 / 周期）；选择持久化，重启后回到上次查看的品种与周期
    func setKlineRequest(symbol: String? = nil, duration: String? = nil) {
        if let symbol, !symbol.isEmpty { klineSymbol = symbol }
        if let duration { klineDuration = duration }
        // 切换即清空旧数据：旧品种 K 线不该继续显示，图表立即转加载态
        effectiveKlineSymbol = klineSymbol
        klineStore.setRequest(symbol: klineSymbol, duration: klineDuration)
        updateKlineTradingTime(.empty)
        subscribeKlines()
    }

    /// 行情页当前所属账户类别（sim / live）：K 线叠加层、持仓合约跟随与明细表都按它取数。
    /// 进入模拟 / 实盘页时由 activateKline(kind:) 切换。
    @Published private(set) var activeKlineKind: String = "sim"

    /// 当前行情页对应账户的全部历史成交（K 线标记、连线与明细表共用）。
    var activeTradeHistory: [TradeRecord] {
        activeKlineKind == "live" ? liveTradeHistory : simTradeHistory
    }
    /// 当前行情页对应账户的持仓快照（K 线本单三角形用真实持仓判定，不靠成交序列启发式）。
    var activePositions: [PositionRecord] {
        activeKlineKind == "live" ? livePositions : simPositions
    }
    /// 当前行情页对应账户的成交集合变化计数
    var activeTradesRevision: Int {
        activeKlineKind == "live" ? liveTradesRevision : simTradesRevision
    }

    /// 进入模拟 / 实盘页时调用：切换行情数据所属账户类别并补拉该类别的全历史成交。
    /// K 线订阅目标与账户类别无关（恒为用户所选品种），故类别切换不重订阅行情。
    /// 当前行情页对应的账户 id（补单 RPC 要落到具体账户上）。
    /// 模拟恒为那个唯一模拟账户；实盘取该类别第一个启用账户（多实盘时与行情页口径一致）。
    var activeAccountID: String {
        let kind = activeKlineKind
        let matched = accounts.filter { $0.kind == kind && $0.enabled }
        return matched.first?.id ?? accounts.first(where: { $0.kind == kind })?.id ?? ""
    }

    func activateKline(kind: String) {
        activeKlineKind = kind
        fetchActiveTradeHistory()
        fetchFailedSignals(kind: kind)
    }

    func fetchActiveTradeHistory() {
        if activeKlineKind == "live" {
            fetchLiveTradeHistory()
        } else {
            fetchSimTradeHistory()
        }
    }

    /// 模拟账户的全部历史成交（行情区右侧「逐笔交易明细」与 K 线标记共用）。
    /// trade_executed / trading_records_updated 到达时界面触发重取。
    @Published var simTradeHistory: [TradeRecord] = []
    /// 模拟账户当前浮动盈亏（TqSdk float_profit，与账户信息页同源）；未就绪为 nil。
    /// 底部状态栏右下角显示用。
    @Published var simFloatProfit: Double?
    /// 模拟账户当前持仓快照（K 线本单三角形用真实持仓判定，不靠成交序列启发式）。
    @Published var simPositions: [PositionRecord] = []

    /// 实盘账户的全部历史成交（实盘页 K 线标记与明细表共用；多实盘账户合并）
    @Published var liveTradeHistory: [TradeRecord] = []
    /// 实盘账户当前持仓快照（按账户合并，推送单账户快照时只替换该账户的行）
    @Published var livePositions: [PositionRecord] = []
    /// 实盘账户成交集合变化计数
    @Published var liveTradesRevision = 0
    /// 最近一次推送快照里的实盘成交 id 集合，按 account_id 分别记（可多个实盘账户）
    private var _lastPushedLiveTradeIds: [String: Set<String>] = [:]
    /// 实盘持仓按账户分开存，合并后给 livePositions
    private var _livePositionsByAccount: [String: [PositionRecord]] = [:]

    /// 仍有效的失败信号（K 线失败标记与点击补单用）。按账户类别分开存。
    /// 数据源是后端 trades.failed：已按「方向未变、未被后续执行信号取代」过滤。
    @Published var simFailedSignals: [FailedSignalRecord] = []
    @Published var liveFailedSignals: [FailedSignalRecord] = []

    /// 当前行情页对应的失败信号
    var activeFailedSignals: [FailedSignalRecord] {
        activeKlineKind == "live" ? liveFailedSignals : simFailedSignals
    }

    /// 拉取失败信号（进入行情页 / 交易失败 / 交易成功后刷新）。
    /// 后端在引擎未启动时会退回直接查库，因此这里不判断引擎状态。
    func fetchFailedSignals(kind: String? = nil) {
        let targetKind = kind ?? activeKlineKind
        Task {
            do {
                let resp = try await call(
                    method: "trades.failed",
                    params: [
                        "account_id": activeAccountID,
                        // 只查当前行情页在看的品种：失败标记只画在图上，
                        // 别的品种的失败信号带回来也没地方显示
                        "symbols": [effectiveKlineSymbol],
                    ]
                )
                let rows = (resp["failed"] as? [[String: Any]] ?? []).compactMap(FailedSignalRecord.from)
                if targetKind == "live" { liveFailedSignals = rows } else { simFailedSignals = rows }
            } catch {
                // 拉不到就保留上一次结果：偶发 RPC 失败不该让红标整片消失
            }
        }
    }

    /// 对某条失败信号补单（后端会先校验服务器当前方向是否仍一致）。
    /// 返回 nil 表示成功，否则返回给用户看的失败原因。
    func retryFailedSignal(_ signal: FailedSignalRecord, accountID: String) async -> String? {
        do {
            _ = try await call(
                method: "trades.retry",
                params: ["account_id": accountID, "signal_id": signal.signalID]
            )
            fetchFailedSignals()
            if activeKlineKind == "live" { fetchLiveTradeHistory() } else { fetchSimTradeHistory() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func simPositionsKey(_ positions: [PositionRecord]) -> String {
        positions.map {
            "\($0.symbol)|\($0.direction)|\($0.volume)|\($0.openPrice ?? 0)|\($0.lastPrice ?? 0)"
        }.joined(separator: ";")
    }
    /// 最近一次推送快照里的成交 id 集合（当日口径，仅用于判断「成交是否变化」）。
    /// nil = 还没收到过任何推送：首份快照到达时必定视为变化，触发一次初始加载。
    /// 注意不能拿 simTradeHistory（全历史）来更新它——口径不同会永不相等，
    /// 导致每个资金 tick 都误判为成交变化、狂发全历史 RPC。
    private var _lastPushedTradeIds: Set<String>?
    /// 成交集合变化计数：仅模拟账户成交真正变化时递增（区别于 recordsRevision
    /// 每个资金 tick 都递增，供账户信息页实时刷新）
    @Published var simTradesRevision = 0

    /// 推送快照到达：按账户类别更新行情页数据。
    /// 成交集合变化才记修订号；持仓变化才重算有效合约（K 线跟随持仓合约）。
    private func applyPushedRecord(kind: String, newRecord: AccountRecords) {
        if kind == "sim" {
            // 基线必须取「推送快照里的成交 id」（当日），不能取 simTradeHistory
            // （全历史含跨日）：两者口径不同会永远不相等，退化成每个 tick 都拉全历史。
            // nil 表示还没收到过推送：首份快照到达即触发一次初始加载。
            let incomingIds = Set(newRecord.trades.map(\.id))
            let changed = incomingIds != _lastPushedTradeIds
            _lastPushedTradeIds = incomingIds
            // 推送快照的 trades 可能只含当日（历史缓存未就绪时），直接覆盖会丢
            // 全历史明细，故按 id 增量合并，保留已加载的成交。
            // 只在成交集合变化时做：资金 tick 占绝大多数，不该每次重建字典排序
            if changed {
                var byId: [String: TradeRecord] = [:]
                for t in simTradeHistory { byId[t.id] = t }
                for t in newRecord.trades { byId[t.id] = t }
                let merged = byId.values.sorted { $0.tradeTime < $1.tradeTime }
                if merged.map(\.id) != simTradeHistory.map(\.id) {
                    simTradeHistory = merged
                }
                // 成交变了才让图表/明细重拉全历史
                simTradesRevision += 1
            }
            let profit = newRecord.account.floatProfit
            if simFloatProfit != profit { simFloatProfit = profit }
            // 本单三角形必须看真实持仓，不能依赖「最后一笔成交是开仓」的启发式
            //（换月残仓 / 多合约持仓时该启发式会误判）。持仓没变就不赋值，避免每 tick 触发重建
            if simPositionsKey(simPositions) != simPositionsKey(newRecord.positions) {
                simPositions = newRecord.positions
                // 持仓合约变了：K 线跟随持仓合约（换月残仓时看旧合约，平仓后回主连）
                if activeKlineKind == "sim" { syncEffectiveKlineSymbol() }
            }
        } else if kind == "live" {
            let incomingIds = Set(newRecord.trades.map(\.id))
            let changed = incomingIds != _lastPushedLiveTradeIds[newRecord.id]
            _lastPushedLiveTradeIds[newRecord.id] = incomingIds
            if changed {
                // 多实盘账户共用同一份明细：按 id 增量合并，保留已加载的历史
                var byId: [String: TradeRecord] = [:]
                for t in liveTradeHistory { byId[t.id] = t }
                for t in newRecord.trades { byId[t.id] = t }
                let merged = byId.values.sorted { $0.tradeTime < $1.tradeTime }
                if merged.map(\.id) != liveTradeHistory.map(\.id) {
                    liveTradeHistory = merged
                }
                liveTradesRevision += 1
            }
            // 持仓只替换该账户的行，其余账户保留
            let oldKey = simPositionsKey(_livePositionsByAccount[newRecord.id] ?? [])
            if oldKey != simPositionsKey(newRecord.positions) {
                _livePositionsByAccount[newRecord.id] = newRecord.positions
                livePositions = _livePositionsByAccount.values.flatMap { $0 }
                if activeKlineKind == "live" { syncEffectiveKlineSymbol() }
            }
        }
    }

    func fetchSimTradeHistory() {
        Task {
            do {
                let resp = try await call(
                    method: "trading.records",
                    params: ["kind": "sim", "date_range": "all"]
                )
                let accounts = resp["accounts"] as? [[String: Any]] ?? []
                let first = accounts.first
                let trades = first.flatMap { $0["trades"] as? [[String: Any]] } ?? []
                simTradeHistory = trades.compactMap(TradeRecord.from)
                    .sorted { ($0.tradeTime) < ($1.tradeTime) }
                // 同一响应里带账户快照，顺带取浮动盈亏，避免为标签再发一次 RPC
                let account = first?["account"] as? [String: Any] ?? [:]
                simFloatProfit = (account["float_profit"] as? NSNumber)?.doubleValue
                // 同响应里的持仓也一并更新：冷启动时首份快照未必推全持仓
                let positions = first.flatMap { $0["positions"] as? [[String: Any]] } ?? []
                simPositions = positions.compactMap(PositionRecord.from)
                // 冷启动/补拉拿到持仓后，K 线跟随持仓合约（若变了会重订阅）
                if activeKlineKind == "sim" { syncEffectiveKlineSymbol() }
            } catch {
                // RPC 偶发失败不该把已加载的明细抹掉
                simFloatProfit = nil
            }
        }
    }

    /// 拉取全部实盘账户的全历史成交与持仓（进入实盘页 / 推送成交变化时调用）
    func fetchLiveTradeHistory() {
        Task {
            do {
                let resp = try await call(
                    method: "trading.records",
                    params: ["kind": "live", "date_range": "all"]
                )
                let accounts = resp["accounts"] as? [[String: Any]] ?? []
                var byId: [String: TradeRecord] = [:]
                for t in liveTradeHistory { byId[t.id] = t }
                var positionsByAccount: [String: [PositionRecord]] = [:]
                for acc in accounts {
                    let accountID = acc["account_id"] as? String ?? ""
                    let trades = (acc["trades"] as? [[String: Any]] ?? []).compactMap(TradeRecord.from)
                    for t in trades { byId[t.id] = t }
                    positionsByAccount[accountID] = (acc["positions"] as? [[String: Any]] ?? [])
                        .compactMap(PositionRecord.from)
                }
                liveTradeHistory = byId.values.sorted { $0.tradeTime < $1.tradeTime }
                _livePositionsByAccount = positionsByAccount
                livePositions = positionsByAccount.values.flatMap { $0 }
                // 冷启动/补拉拿到持仓后，K 线跟随持仓合约（若变了会重订阅）
                if activeKlineKind == "live" { syncEffectiveKlineSymbol() }
            } catch {
                // RPC 偶发失败不该把已加载的明细抹掉
            }
        }
    }

    func testTqAuth(account: String, password: String, accountId: String? = nil) async -> String {
        do {
            var params: [String: Any] = ["account": account, "password": password]
            if let accountId { params["account_id"] = accountId }
            let resp = try await call(
                method: "accounts.test_tq_auth",
                params: params
            )
            // 验证通过即记下这组凭据：模拟页步骤 3 胶囊据此显示绿色，
            // 切页面回来、重启之后仍然有效；凭据被改动则自动失配
            setVerifiedTqCredentials(VerifiedTqCredentials(account: account, password: password))
            return resp["message"] as? String ?? "连接成功"
        } catch {
            setVerifiedTqCredentials(nil)
            return "连接失败: \(error.localizedDescription)"
        }
    }

    /// 验证结果的唯一写入口：内存与落盘保持一致，
    /// 调用的地方不会出现「界面绿了但重启后丢失」的情况
    private func setVerifiedTqCredentials(_ credentials: VerifiedTqCredentials?) {
        verifiedTqCredentials = credentials
        if let credentials {
            credentials.saveToDefaults()
        } else {
            VerifiedTqCredentials.clearDefaults()
        }
    }

    /// 新密码落库、输入框随之清空后调用：落库的正是刚验证过的那份密码时，
    /// 把验证记录改写成「沿用已存密码」的形态（摘要为空串），绿色继续有效；
    /// 否则凭据已经变了，清掉验证记录
    func settleVerifiedTqCredentials(afterSavingPassword password: String, for account: String) {
        guard let verified = verifiedTqCredentials else { return }
        setVerifiedTqCredentials(
            verified.matches(account: account, password: password)
                ? VerifiedTqCredentials(account: account, password: "")
                : nil
        )
    }

    func getAccountPassword(accountId: String? = nil, kind: String? = nil, field: String = "tq_password") async -> String {
        do {
            var params: [String: Any] = ["field": field]
            if let accountId { params["account_id"] = accountId }
            if let kind { params["kind"] = kind }
            let resp = try await call(method: "accounts.get_password", params: params)
            return resp["password"] as? String ?? ""
        } catch {
            return ""
        }
    }

    func testServer(url: String?) async -> String {
        do {
            var params: [String: Any] = [:]
            if let url { params["server_url"] = url }
            let resp = try await call(method: "server.test", params: params)
            return resp["message"] as? String ?? "连接成功"
        } catch {
            return "连接失败: \(error.localizedDescription)"
        }
    }

    func refreshTokenStatus() {
        Task {
            if let resp = try? await call(method: "tokens.status") {
                applyTokenStatus(resp)
            }
        }
    }

    /// 开启 Token 状态按需轮询（弹窗打开或处于待审核状态时调用；持有者归零且非待审核时自动停止）
    func startTokenPolling() {
        tokenPollingHolders += 1
        guard tokenPollTask == nil else { return }
        tokenPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                self.refreshTokenStatus()
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { break }
                if self.tokenPollingHolders <= 0 && (self.tokenStatus.contains("已通过") || self.tokenStatus.contains("已拒绝")) {
                    break
                }
            }
            self?.tokenPollTask = nil
        }
    }

    /// 释放 Token 轮询持有者（弹窗关闭时调用）
    func stopTokenPolling() {
        tokenPollingHolders = max(0, tokenPollingHolders - 1)
        if tokenPollingHolders == 0 {
            if !tokenStatus.contains("待审核") && !tokenStatus.contains("已提交申请") {
                tokenPollTask?.cancel()
                tokenPollTask = nil
            }
        }
    }

    /// 后端 tokens.status / token_status 事件共用：更新状态文案与申请记录
    private func applyTokenStatus(_ data: [String: Any]) {
        tokenStatus = data["status"] as? String ?? ""
        tokenRecords = (data["records"] as? [[String: Any]] ?? []).compactMap(TokenRecord.from)
        activeTokenId = data["active_token_id"] as? String
        cachedTokenIds = Set(data["cached_token_ids"] as? [String] ?? [])
        if tokenStatus.contains("待审核") || tokenStatus.contains("已提交申请") {
            startTokenPolling()
        }
    }

    /// 该记录是否在本地留有明文缓存（后端列表的 claimable 只管服务器侧）
    func hasCachedToken(_ tokenId: String) -> Bool {
        cachedTokenIds.contains(tokenId)
    }
    func requestToken(description: String) {
        Task { _ = await requestTokenResult(description: description) }
    }

    /// 提交 Token 申请并返回回执文案（模拟页第 5 步就地显示结果，不再弹窗）
    func requestTokenResult(description: String) async -> String {
        do {
            let resp = try await call(method: "tokens.request", params: ["description": description])
            let status = resp["status"] as? String ?? "已提交申请"
            tokenStatus = status
            startTokenPolling()
            return status
        } catch {
            return "申请失败: \(error.localizedDescription)"
        }
    }

    /// 删除一条申请记录；成功返回 nil，失败返回错误文案供页面弹窗展示
    func deleteTokenRecord(tokenId: String) async -> String? {
        do {
            let resp = try await call(method: "tokens.delete", params: ["token_id": tokenId])
            applyTokenStatus(resp)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// 切换当前使用的 Token；成功返回 nil，失败返回错误文案
    func switchToken(tokenId: String) async -> String? {
        do {
            let resp = try await call(method: "tokens.switch", params: ["token_id": tokenId])
            applyTokenStatus(resp)
            await refreshEngineOnly()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // -------- 自动更新 --------

    /// 顶栏版本按钮是否有新版本角标（仅 available 态；下载/就绪阶段已在弹窗内）
    var updateBadgeVisible: Bool {
        if case .available = updatePhase { return true }
        return false
    }

    /// 启动定时静默更新检查：连接成功后立即探测一次，之后在应用运行期间每小时检查一次。
    /// 失败不打扰用户——顶栏点版本胶囊仍可手动检查。
    private func startPeriodicUpdateCheck() {
        if periodicUpdateCheckTask != nil {
            // 已有常驻定时任务，重连成功时顺带静默探测一次
            Task { await performSilentUpdateCheck() }
            return
        }
        periodicUpdateCheckTask = Task { [weak self] in
            // 首次连接成功后立即探测一次
            await self?.performSilentUpdateCheck()

            while !Task.isCancelled {
                // 每 1 小时检查一次
                try? await Task.sleep(nanoseconds: 3_600_000_000_000)
                if Task.isCancelled { break }
                await self?.performSilentUpdateCheck()
            }
        }
    }

    /// 执行一次静默更新检查。
    /// 仅在未处于更新流程（未发现新版、未下载、未安装）时发起，失败保持静默。
    private func performSilentUpdateCheck() async {
        switch updatePhase {
        case .idle, .latest, .failed:
            break
        default:
            return
        }
        let result = await updateService.check(silent: true)
        // 静默发现新版本只置角标，不打扰用户；其余结果全部忽略
        if case .available(let version, let fullURL) = result {
            updatePhase = .available(version: version, fullURL: fullURL)
        }
    }

    /// 手动检查。只查不下载：发现新版本由壳弹确认框，用户确认后才走 `confirmUpdate()`。
    func checkUpdate() {
        Task {
            updatePhase = .checking
            let result = await updateService.check(silent: false)
            switch result {
            case .available(let version, let fullURL):
                updatePhase = .available(version: version, fullURL: fullURL)
            case .rateLimited(let message, let url):
                updatePhase = .rateLimited(message: message, downloadURL: url)
            case .latest(let message):
                updatePhase = .latest(message)
            case .none(let message):
                updatePhase = .failed(message)
            case .error(let message):
                updatePhase = .failed(message)
            }
        }
    }

    /// 用户在确认框里点了「更新」：下载并安装重启。
    func confirmUpdate() {
        guard case .available(_, let fullURL) = updatePhase else { return }
        startDownload(fullURL: fullURL, autoApply: true)
    }

    private func startDownload(fullURL: String, autoApply: Bool) {
        // 立即进入下载态：顶栏胶囊据此马上给出反馈
        updateProgress = -1
        updatePhase = .downloading
        Task { [weak self] in
            guard let self else { return }
            do {
                let staged = try await updateService.downloadAndStage(fullURL: fullURL) { fraction in
                    Task { @MainActor in self.updateProgress = Int(fraction * 100) }
                }
                stagedAppCache = staged
                updatePhase = .ready(kind: "完整更新包")
                updateProgress = -1
                if autoApply { applyUpdate(stagedApp: staged) }
            } catch {
                updateProgress = -1
                updatePhase = .failed(error.localizedDescription)
            }
        }
    }

    /// 取消下载：让 UpdateService 终止 curl，进度与状态回 idle。
    func cancelUpdate() {
        updateService.cancel()
        updateProgress = -1
        updatePhase = .idle
    }

    /// 替换安装物、拉起新壳，然后本进程退出。
    func applyUpdate(stagedApp: URL? = nil) {
        guard let staged = stagedApp ?? stagedAppCache else {
            updatePhase = .failed("找不到已下载的更新包，请重新检查更新")
            return
        }
        updateInstalling = true
        Task {
            do {
                try await updateService.applyAndRelaunch(stagedApp: staged)
                // 新壳已由 UpdateService 延时拉起，旧壳随后退出
                connState = .stopped
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                NSApp.terminate(nil)
            } catch {
                updateInstalling = false
                updatePhase = .failed("安装更新失败：\(error.localizedDescription)")
            }
        }
    }

    /// 下载完成后暂存 .app 的缓存，供「待安装」点击补装时使用
    private var stagedAppCache: URL?

    // ---- 成交来源展示（历史成交表 / 行情明细双击弹窗共用）----

    /// 策略别名：服务器策略目录匹配 id/name/alias 后取 alias，兜底 supertrend → 1003
    func strategyAlias(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        if let matched = serverStrategies.first(where: {
            $0.id.caseInsensitiveCompare(trimmed) == .orderedSame ||
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame ||
            $0.alias.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            if !matched.alias.isEmpty { return matched.alias }
            if !matched.name.isEmpty && matched.name.caseInsensitiveCompare(matched.id) != .orderedSame {
                return matched.name
            }
            return matched.id
        }
        if trimmed.lowercased() == "supertrend" { return "1003" }
        return trimmed
    }

    /// 来源显示：策略｜1003 格式，手动显示为 手动
    /// - Parameter kind: 账户类别（sim/live），用于「智能信号」时取该类账户配置的策略
    func displaySource(_ source: String, kind: String) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "手动/外部" || trimmed == "手动" { return "手动" }
        if trimmed.hasPrefix("策略｜") { return "策略｜\(strategyAlias(String(trimmed.dropFirst(3))))" }
        if trimmed.hasPrefix("策略|") { return "策略｜\(strategyAlias(String(trimmed.dropFirst(3))))" }
        if trimmed.hasPrefix("策略 | ") { return "策略｜\(strategyAlias(String(trimmed.dropFirst(5))))" }
        if trimmed == "智能信号" {
            if let sim = accounts.first(where: { $0.kind == kind }), !sim.strategy.isEmpty {
                return "策略｜\(strategyAlias(sim.strategy))"
            }
            if let first = serverStrategies.first, !first.alias.isEmpty || !first.name.isEmpty {
                return "策略｜\(!first.alias.isEmpty ? first.alias : first.name)"
            }
            return "策略｜智能信号"
        }
        return "策略｜\(strategyAlias(trimmed))"
    }
}
