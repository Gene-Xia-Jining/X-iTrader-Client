using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Text.Json.Nodes;
using Microsoft.UI.Dispatching;
using XTrader.Shell.Core;
// 属性 EngineStatus 与类型同名：用别名消除 E.I 形式的解析歧义，确保取的是类型
using EngineStatusModel = XTrader.Shell.State.EngineStatus;

namespace XTrader.Shell.State;

// MARK: - 模型（协议字段手工解析，见 src/backend/PROTOCOL.md）

/// <summary>一条会话日志（对应 Swift 的 LogLine）</summary>
public sealed class LogLine(DateTime time, string level, string message)
{
    public DateTime Time { get; } = time;
    public string Level { get; } = level;
    public string Message { get; } = message;

    /// <summary>日志配色随主题（对应 Qt viewmodels 的 log_colors）</summary>
    public string Color(bool dark) => Level switch
    {
        "ERROR" => dark ? "#FF453A" : "#C5241F",
        "WARNING" => dark ? "#FFD60A" : "#B8780A",
        "SUCCESS" => dark ? "#30D158" : "#1D9552",
        _ => dark ? "#FFFFFF" : "#1D1D1F",
    };
}

/// <summary>
/// 「测试连接」验证通过的一组快期凭据：手机号 + 密码摘要。
/// 只留摘要，避免为了一个 UI 状态多存一份明文。
/// </summary>
public sealed class VerifiedTqCredentials
{
    /// <summary>
    /// 落盘键：重启后模拟页步骤 3 胶囊仍要显示为已验证。
    /// 手机号与摘要存同一个键（<c>手机号|摘要</c>），写入一次完成，
    /// 不会出现「号码是新的、摘要是旧的」这种跨两次写的中间态。
    /// </summary>
    private const string PrefKey = "sim.verifiedTqCredentials";

    public VerifiedTqCredentials(string account, string password)
    {
        Account = account.Trim();
        PasswordDigest = Digest(password);
    }

    /// <summary>回读落盘记录时用（摘要已是摘要，不再二次计算）</summary>
    private VerifiedTqCredentials()
    {
    }

    public string Account { get; private set; } = "";

    /// <summary>空串表示这次验证沿用的是已存密码</summary>
    public string PasswordDigest { get; private set; } = "";

    public bool Matches(string account, string password) =>
        Account == account.Trim() && PasswordDigest == Digest(password);

    /// <summary>恢复上次验证通过的记录；只回读手机号与摘要，没有任何明文</summary>
    internal static VerifiedTqCredentials? Load()
    {
        var raw = ShellPrefs.Get(PrefKey);
        if (string.IsNullOrEmpty(raw))
        {
            return null;
        }
        var parts = raw.Split('|', 2);
        return parts.Length != 2 || parts[0].Length == 0
            ? null
            : new VerifiedTqCredentials { Account = parts[0], PasswordDigest = parts[1] };
    }

    internal void Save() => ShellPrefs.Set(PrefKey, $"{Account}|{PasswordDigest}");

    internal static void Clear() => ShellPrefs.Set(PrefKey, "");

    /// <summary>只用于本地比较与记忆验证结果，不涉及任何传输</summary>
    private static string Digest(string password) =>
        Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(
            System.Text.Encoding.UTF8.GetBytes(password)));
}

public sealed class AccountInfo
{
    public string Id { get; init; } = "";
    public string Kind { get; init; } = "live";
    public string Label { get; init; } = "";
    public string TqAccount { get; init; } = "";
    public string Broker { get; init; } = "";
    public string TradeAccount { get; init; } = "";
    public IReadOnlyList<string> Symbols { get; init; } = [];
    public string Strategy { get; init; } = "";
    public bool Enabled { get; init; } = true;
    public bool HasTqPassword { get; init; }
    public bool HasTradePassword { get; init; }

    /// <summary>已存密码的明文长度，仅用于按真实长度绘制掩码圆点（密码本身不回传）</summary>
    public int TqPasswordLength { get; init; }
    public int TradePasswordLength { get; init; }
    /// <summary>仓位乘数：0 = 关闭（按服务器目标仓位 1:1 执行）</summary>
    public int LotMultiplier { get; init; }

    public bool IsSim => Kind == "sim";

    public static AccountInfo? From(JsonObject dict)
    {
        if (dict["id"]?.GetValue<string>() is not { } id)
        {
            return null;
        }
        return new AccountInfo
        {
            Id = id,
            Kind = dict["kind"]?.GetValue<string>() ?? "live",
            Label = dict["label"]?.GetValue<string>() ?? "",
            TqAccount = dict["tq_account"]?.GetValue<string>() ?? "",
            Broker = dict["broker"]?.GetValue<string>() ?? "",
            TradeAccount = dict["trade_account"]?.GetValue<string>() ?? "",
            Symbols = JsonHelpers.StringList(dict["symbols"]),
            Strategy = dict["strategy"]?.GetValue<string>() ?? "",
            Enabled = dict["enabled"]?.GetValue<bool>() ?? true,
            HasTqPassword = dict["has_tq_password"]?.GetValue<bool>() ?? false,
            HasTradePassword = dict["has_trade_password"]?.GetValue<bool>() ?? false,
            TqPasswordLength = dict["tq_password_length"]?.GetValue<int>() ?? 0,
            TradePasswordLength = dict["trade_password_length"]?.GetValue<int>() ?? 0,
            LotMultiplier = dict["lot_multiplier"]?.GetValue<int>() ?? 0,
        };
    }
}

/// <summary>服务器提供的交易策略（/api/strategies 目录项）</summary>
public sealed class StrategyInfo
{
    public string Id { get; init; } = "";
    public string Name { get; init; } = "";
    public string Alias { get; init; } = "";
    public string Description { get; init; } = "";
    /// <summary>是否管理页「设为默认」的策略；新建账户时预选它</summary>
    public bool IsDefault { get; init; }
}

/// <summary>token 申请记录（服务器 /api/tokens/requests 返回项）</summary>
public sealed class TokenRecord
{
    public string Id { get; init; } = "";
    public string Description { get; init; } = "";
    public string Status { get; init; } = "pending";
    public DateTime? CreatedAt { get; init; }
    public DateTime? ExpiresAt { get; init; }
    public int UseCount { get; init; }

    /// <summary>服务器是否还留有可领取的明文（首次领取后即为 false）</summary>
    public bool Claimable { get; init; }

    /// <summary>状态中文文案（对应服务器 status 字段）</summary>
    public string StatusText => Status switch
    {
        "pending" => "待审核",
        "approved" => "已通过",
        "rejected" => "已拒绝",
        _ => Status,
    };

    public static TokenRecord? From(JsonObject dict)
    {
        if (dict["token_id"]?.GetValue<string>() is not { } id)
        {
            return null;
        }
        static DateTime? UnixSeconds(JsonNode? node)
        {
            if (node is not JsonValue value)
            {
                return null;
            }
            var seconds = value.TryGetValue<double>(out var d) ? d
                : value.TryGetValue<long>(out var l) ? l
                : double.NaN;
            return double.IsNaN(seconds)
                ? null
                : DateTimeOffset.FromUnixTimeSeconds((long)seconds).LocalDateTime;
        }
        return new TokenRecord
        {
            Id = id,
            Description = dict["description"]?.GetValue<string>() ?? "",
            Status = dict["status"]?.GetValue<string>() ?? "pending",
            CreatedAt = UnixSeconds(dict["created_at"]),
            ExpiresAt = UnixSeconds(dict["expires_at"]),
            UseCount = dict["use_count"]?.GetValue<int>() ?? 0,
            Claimable = dict["claimable"]?.GetValue<bool>() ?? false,
        };
    }
}

public sealed class AccountRuntime
{
    public string Id { get; init; } = "";
    public bool Running { get; set; }
    public bool ServerConnected { get; set; }
}

public sealed class EngineStatus
{
    public bool AutoTrade { get; set; }
    public bool TradingActive { get; set; }

    /// <summary>iTrader 服务器连通性（后端心跳常驻探测，与引擎是否运行无关）</summary>
    public bool ServerOnline { get; set; }

    /// <summary>最近一次探测失败的原因（在线时为空串），来自后端心跳</summary>
    public string ServerError { get; set; } = "";

    public List<AccountRuntime> Accounts { get; set; } = [];

    public static EngineStatus From(JsonObject dict)
    {
        var status = new EngineStatus
        {
            AutoTrade = dict["auto_trade"]?.GetValue<bool>() ?? false,
            TradingActive = dict["trading_active"]?.GetValue<bool>() ?? false,
            ServerOnline = dict["server_online"]?.GetValue<bool>() ?? false,
            ServerError = dict["server_error"]?.GetValue<string>() ?? "",
        };
        if (dict["accounts"] is JsonArray list)
        {
            foreach (var item in list)
            {
                if (item is not JsonObject obj || obj["account_id"]?.GetValue<string>() is not { } id)
                {
                    continue;
                }
                status.Accounts.Add(new AccountRuntime
                {
                    Id = id,
                    Running = obj["running"]?.GetValue<bool>() ?? false,
                    ServerConnected = obj["server_connected"]?.GetValue<bool>() ?? false,
                });
            }
        }
        return status;
    }
}

public sealed class ConfigInfo
{
    public string ServerUrl { get; set; } = "";
    public string ProxyUrl { get; set; } = "";

    public static ConfigInfo From(JsonObject dict) => new()
    {
        ServerUrl = dict["server_url"]?.GetValue<string>() ?? "",
        ProxyUrl = dict["proxy_url"]?.GetValue<string>() ?? "",
    };
}

public enum ConnState { Starting, Connected, Disconnected, Stopped }

/// <summary>更新流程状态（对应 Swift 的 UpdatePhase）</summary>
public abstract record UpdatePhase
{
    public sealed record Idle : UpdatePhase;
    public sealed record Checking : UpdatePhase;
    public sealed record Available(string Version, string FullUrl) : UpdatePhase;
    public sealed record Latest(string Message) : UpdatePhase;
    /// <summary>GitHub 匿名额度用尽：携带提示与下载页地址，供弹窗引导手动下载</summary>
    public sealed record RateLimited(string Message, string DownloadUrl) : UpdatePhase;
    public sealed record Downloading : UpdatePhase;
    public sealed record Ready(string Kind) : UpdatePhase;
    public sealed record Failed(string Message) : UpdatePhase;

    /// <summary>检查/下载/安装进行中：此时不应重复触发检查</summary>
    public bool IsBusy => this is Checking or Downloading or Ready;
}

// MARK: - AppState

/// <summary>
/// 应用状态单一来源（对应 Swift 的 AppState）。负责后端进程生命周期、
/// RPC 连接与重连、事件分发、配置与更新流程状态。
///
/// 所有属性变更都通过 <see cref="_dispatcher"/> 切回 UI 线程后触发
/// PropertyChanged，视图可直接绑定。
/// </summary>
public sealed class AppState : INotifyPropertyChanged
{
    private readonly DispatcherQueue _dispatcher;

    private BackendProcess? _backend;
    private RpcClient? _client;
    private bool _started;
    private int _shutdown;
    /// <summary>重连循环去重：断链/后端退出/更新后重连可能同时触发，只允许一个循环在跑</summary>
    private int _reconnectLoopRunning;
    private readonly CancellationTokenSource _lifetime = new();
    /// <summary>定时静默更新检查循环是否已启动</summary>
    private int _periodicUpdateStarted;
    /// <summary>应用更新（壳内实现，替代后端 update RPC）</summary>
    private readonly UpdateService _updateService = new();
    /// <summary>下载完成后暂存的程序目录，供「待安装」点击补装时使用</summary>
    private string? _stagedUpdateDir;

    internal AppState(DispatcherQueue dispatcher)
    {
        _dispatcher = dispatcher;
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>
    /// 请求壳进程退出（完整更新装好、新壳已启动时用）。由主窗口订阅后
    /// 收尾托盘并 Application.Exit——AppState 不直接持有 UI 生命周期。
    /// </summary>
    internal event Action? ExitRequested;

    // -------- 状态 --------

    private ConnState _connState = ConnState.Starting;
    public ConnState ConnState
    {
        get => _connState;
        private set => Set(ref _connState, value);
    }

    /// <summary>首次连上后端后置 true（粘性：之后断线重连仍留在主界面，不再回启动页）</summary>
    private bool _hasConnectedOnce;
    public bool HasConnectedOnce
    {
        get => _hasConnectedOnce;
        private set => Set(ref _hasConnectedOnce, value);
    }

    private string _backendVersion = "";
    public string BackendVersion
    {
        get => _backendVersion;
        private set => Set(ref _backendVersion, value);
    }

    public ObservableCollection<LogLine> Logs { get; } = [];

    private EngineStatus _engineStatus = new();
    public EngineStatus EngineStatus
    {
        get => _engineStatus;
        private set => Set(ref _engineStatus, value);
    }

    private IReadOnlyList<AccountInfo> _accounts = [];
    public IReadOnlyList<AccountInfo> Accounts
    {
        get => _accounts;
        private set => Set(ref _accounts, value);
    }

    private ConfigInfo _config = new();
    public ConfigInfo Config
    {
        get => _config;
        private set => Set(ref _config, value);
    }

    private IReadOnlyList<string> _serverSymbols = [];
    public IReadOnlyList<string> ServerSymbols
    {
        get => _serverSymbols;
        private set => Set(ref _serverSymbols, value);
    }

    /// <summary>品种中文名映射（symbol -&gt; name），无名的品种不在表中</summary>
    private IReadOnlyDictionary<string, string> _serverSymbolNames = new Dictionary<string, string>();
    public IReadOnlyDictionary<string, string> ServerSymbolNames
    {
        get => _serverSymbolNames;
        private set => Set(ref _serverSymbolNames, value);
    }

    /// <summary>交易记录实时更新事件通知：(kind, records)</summary>
    public event Action<string, IReadOnlyList<AccountRecords>>? RecordsUpdated;
    private readonly Dictionary<string, List<AccountRecords>> _cachedRecords = [];

    /// <summary>上次推送快照里的模拟账户成交 id 集合。null 表示还没收到过推送：
    /// 首份快照到达即触发一次全历史补拉（对齐 mac 的 _lastPushedTradeIds）。</summary>
    private HashSet<string>? _lastPushedSimTradeIds;

    public IReadOnlyList<AccountRecords> GetCachedRecords(string kind)
    {
        lock (_cachedRecords)
        {
            return _cachedRecords.TryGetValue(kind, out var list) ? list.ToList() : [];
        }
    }

    public void SetCachedRecords(string kind, IReadOnlyList<AccountRecords> records)
    {
        lock (_cachedRecords)
        {
            _cachedRecords[kind] = records.ToList();
        }
    }

    private string _symbolsMessage = "";
    public string SymbolsMessage
    {
        get => _symbolsMessage;
        private set => Set(ref _symbolsMessage, value);
    }

    private bool _symbolsFetching;
    public bool SymbolsFetching
    {
        get => _symbolsFetching;
        private set => Set(ref _symbolsFetching, value);
    }

    private IReadOnlyList<StrategyInfo> _serverStrategies = [];
    public IReadOnlyList<StrategyInfo> ServerStrategies
    {
        get => _serverStrategies;
        private set => Set(ref _serverStrategies, value);
    }

    private string _strategiesMessage = "";
    public string StrategiesMessage
    {
        get => _strategiesMessage;
        private set => Set(ref _strategiesMessage, value);
    }

    private bool _strategiesFetching;
    public bool StrategiesFetching
    {
        get => _strategiesFetching;
        private set => Set(ref _strategiesFetching, value);
    }

    private string _tokenStatus = "";
    public string TokenStatus
    {
        get => _tokenStatus;
        private set => Set(ref _tokenStatus, value);
    }

    private IReadOnlyList<TokenRecord> _tokenRecords = [];
    public IReadOnlyList<TokenRecord> TokenRecords
    {
        get => _tokenRecords;
        private set => Set(ref _tokenRecords, value);
    }

    private string? _activeTokenId;
    /// <summary>当前生效的 token 来自哪条申请记录（null 表示本地无可用 token）</summary>
    public string? ActiveTokenId
    {
        get => _activeTokenId;
        private set => Set(ref _activeTokenId, value);
    }

    private IReadOnlySet<string> _cachedTokenIds = new HashSet<string>();
    /// <summary>本地缓存过明文、可切换回去的记录 id</summary>
    public IReadOnlySet<string> CachedTokenIds
    {
        get => _cachedTokenIds;
        private set => Set(ref _cachedTokenIds, value);
    }

    /// <summary>该记录是否在本地留有明文缓存（后端列表的 claimable 只管服务器侧）</summary>
    public bool HasCachedToken(string tokenId) => CachedTokenIds.Contains(tokenId);

    private IReadOnlyList<string> _startBlockedIssues = [];
    /// <summary>自动交易启动被预检拦截的问题列表；非空时主窗口弹出清单，用户确认后清空</summary>
    public IReadOnlyList<string> StartBlockedIssues
    {
        get => _startBlockedIssues;
        private set => Set(ref _startBlockedIssues, value);
    }

    private bool _startChecking;
    /// <summary>启动检查进行中（按钮置灰防重复点击）</summary>
    public bool StartChecking
    {
        get => _startChecking;
        private set => Set(ref _startChecking, value);
    }

    private string _startProgressText = "";
    /// <summary>
    /// 启停的当前阶段文案（如「测试天勤连接…」），空串表示没有在跑。
    /// engine.start 是一次 RPC 调用，过程状态只能靠后端 engine_start_progress 事件推来。
    /// </summary>
    public string StartProgressText
    {
        get => _startProgressText;
        private set => Set(ref _startProgressText, value);
    }

    private int _startProgressPct = -1;
    /// <summary>
    /// 整次启动的百分比（后端按各阶段权重折算）；-1 表示该阶段没有可画的进度
    /// （如停止操作），此时只显示文案不画进度条。
    /// </summary>
    public int StartProgressPct
    {
        get => _startProgressPct;
        private set => Set(ref _startProgressPct, value);
    }

    /// <summary>清空启停进度（操作结束或开始时调用，避免残留上一轮的数字）</summary>
    private void ResetStartProgress()
    {
        StartProgressText = "";
        StartProgressPct = -1;
    }

    internal void ClearStartBlockedIssues() => StartBlockedIssues = [];

    private VerifiedTqCredentials? _verifiedTqCredentials = XTrader.Shell.State.VerifiedTqCredentials.Load();
    /// <summary>
    /// 「测试连接」验证通过的那组快期凭据，跨页面、跨重启保留：
    /// 模拟页第 3 步胶囊据此显示绿色。只存摘要，不参与任何登录。
    /// </summary>
    public VerifiedTqCredentials? VerifiedTqCredentials
    {
        get => _verifiedTqCredentials;
        private set
        {
            // 属性与类型同名，类内只能用完全限定名引用类型
            if (value is null)
            {
                XTrader.Shell.State.VerifiedTqCredentials.Clear();
            }
            else
            {
                value.Save();
            }
            Set(ref _verifiedTqCredentials, value);
        }
    }

    private UpdatePhase _updatePhase = new UpdatePhase.Idle();
    public UpdatePhase UpdatePhase
    {
        get => _updatePhase;
        private set
        {
            if (Set(ref _updatePhase, value))
            {
                // 角标由 phase 派生，需随 phase 一起通知
                PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(UpdateBadgeVisible)));
            }
        }
    }

    /// <summary>
    /// 顶栏版本按钮是否显示新版本角标（仅「发现新版本」态；
    /// 下载/安装阶段胶囊直接显示进度文案）
    /// </summary>
    public bool UpdateBadgeVisible => _updatePhase is UpdatePhase.Available;

    private int _updateProgress = -1;
    /// <summary>下载进度百分比；-1 表示总大小未知</summary>
    public int UpdateProgress
    {
        get => _updateProgress;
        private set => Set(ref _updateProgress, value);
    }

    private bool _updateInstalling;
    /// <summary>
    /// 正在安装（壳已启动引导器 X-iTrader.exe 执行替换，等新壳拉起）。
    /// 弹窗据此区分「已下载待安装」与「安装中」。
    /// </summary>
    public bool UpdateInstalling
    {
        get => _updateInstalling;
        private set => Set(ref _updateInstalling, value);
    }

    private string _lastActionError = "";
    public string LastActionError
    {
        get => _lastActionError;
        private set => Set(ref _lastActionError, value);
    }

    private static readonly HttpClient _healthHttp = new() { Timeout = TimeSpan.FromSeconds(5) };
    private CancellationTokenSource? _serverProbeCts;
    private CancellationTokenSource? _startCreepCts;
    private CancellationTokenSource? _tokenPollCts;
    private int _tokenPollingHolders;

    // -------- 启动 / 重连 --------

    internal void Start()
    {
        if (_started)
        {
            return;
        }
        _started = true;
        // 先准备运行环境（Python 运行时 + 依赖），就绪后再连后端。
        // 运行时与依赖都在包外，首次启动需安装。
        Environment.Changed += () => Post(() => EnvironmentChanged?.Invoke());
        _ = Task.Run(async () =>
        {
            await Environment.CheckAsync(_lifetime.Token);
            if (Environment.Phase is EnvPhase.Ready)
            {
                StartReconnectLoop();
            }
        });
    }

    /// <summary>运行环境准备状态（首次启动要装运行时与依赖）</summary>
    internal EnvironmentInstaller Environment { get; } = new();

    /// <summary>环境状态变化（已切回 UI 线程）</summary>
    internal event Action? EnvironmentChanged;

    /// <summary>环境就绪后确认并启动连接（安装完成由 UI 调用）</summary>
    internal void StartAfterEnvironmentReady() => StartReconnectLoop();

    /// <summary>
    /// 壳退出时收尾：先尽力让后端优雅退出（app.quit，后端据此释放 TqApi 连接），
    /// 再兜底 Kill，避免孤儿后端常驻。
    /// </summary>
    internal void Shutdown()
    {
        // 退出路径可能被多次触发（Application.Exit + Window.Closed），只执行一次
        if (Interlocked.Exchange(ref _shutdown, 1) == 1)
        {
            return;
        }
        _lifetime.Cancel();

        // 优雅退出：给 app.quit 一点时间；失败或超时再强杀
        try
        {
            if (_client is not null && ConnState != ConnState.Stopped)
            {
                _client.CallAsync("app.quit").Wait(TimeSpan.FromSeconds(2));
            }
        }
        catch
        {
            // 连接已断/后端已退出：交给下面的 Kill 兜底
        }

        try
        {
            _client?.DisposeAsync().AsTask().Wait(TimeSpan.FromSeconds(1));
        }
        catch
        {
            // 关闭路径异常无需上报
        }
        _client = null;

        _backend?.Terminate();
        _backend?.Dispose();
        _backend = null;
    }

    /// <summary>触发一次重连；已有循环在跑时不重复启动（对齐 macOS 的 reconnectTask 去重）。</summary>
    private void StartReconnectLoop()
    {
        if (Interlocked.Exchange(ref _reconnectLoopRunning, 1) == 1)
        {
            return;
        }
        _ = Task.Run(async () =>
        {
            try
            {
                await ConnectLoopAsync(_lifetime.Token);
            }
            finally
            {
                Interlocked.Exchange(ref _reconnectLoopRunning, 0);
            }
        });
    }

    private async Task ConnectLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                _backend ??= CreateBackend();
                var info = await _backend.ConnectOrStartAsync(ct);

                var rpc = new RpcClient(info);
                rpc.EventReceived += (name, data) => Post(() => HandleEvent(name, data));
                rpc.Disconnected += () => Post(HandleDisconnect);

                try
                {
                    await rpc.ConnectAsync(ct);
                }
                catch
                {
                    _ = rpc.DisposeAsync();
                    throw;
                }
                var previous = Interlocked.Exchange(ref _client, rpc);
                if (previous is not null)
                {
                    _ = previous.DisposeAsync();
                }

                Post(() =>
                {
                    ConnState = ConnState.Connected;
                    HasConnectedOnce = true;
                    // 版本号由壳自身程序集读取，不再依赖后端握手
                    BackendVersion = UpdateService.AppVersion;
                    AppendLog("SUCCESS", $"已连接后端 {info.Version} (pid {info.Pid})");
                    // 更新安装完成后新壳的首次连接：状态回到 idle
                    if (UpdatePhase is UpdatePhase.Ready)
                    {
                        UpdateProgress = -1;
                        UpdateInstalling = false;
                        UpdatePhase = new UpdatePhase.Idle();
                    }
                });
                await RefreshAllAsync(ct);
                // 连接建立后补拉 Token 审批状态：页面进入时的首次拉取可能发生在
                // RPC 连接建立之前（失败静默），若不在此处补拉，已批准的 Token
                // 在壳启动前就已领取、广播事件早已丢失，界面会一直停在「未申请」。
                RefreshTokenStatus();
                // 冷启动预热品种/策略：品种强制绕过当日缓存，取服务器当天的最新列表
                // （新上架/下架品种无需等跨天）；拉取失败时后端会回退旧缓存，不会白屏。
                FetchSymbols(force: true);
                FetchStrategies();
                // 连接成功即启动定时更新检查（首次立即静默探测，之后每小时一次）
                Post(StartPeriodicUpdateCheck);
                Post(StartServerHealthProbe);
                return;
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch (Exception ex)
            {
                Post(() =>
                {
                    ConnState = ConnState.Disconnected;
                    AppendLog("ERROR", $"连接后端失败: {ex.Message}，3 秒后重试");
                });
                try
                {
                    await Task.Delay(TimeSpan.FromSeconds(3), ct);
                }
                catch (OperationCanceledException)
                {
                    return;
                }
            }
        }
    }

    private BackendProcess CreateBackend()
    {
        var proc = new BackendProcess();
        proc.Exited += () => Post(HandleBackendExit);
        return proc;
    }

    private void HandleDisconnect()
    {
        var previous = Interlocked.Exchange(ref _client, null);
        if (previous is not null)
        {
            _ = previous.DisposeAsync();
        }
        if (ConnState == ConnState.Stopped)
        {
            return;
        }
        ConnState = ConnState.Disconnected;
        AppendLog("WARNING", "与后端断开，正在重连…");
        StartReconnectLoop();
    }

    private void HandleBackendExit()
    {
        _client = null;
        if (ConnState == ConnState.Stopped)
        {
            return;
        }
        ConnState = ConnState.Disconnected;
        AppendLog("ERROR", "后端进程已退出，正在重启…");
        // 后端在写出 backend.json 前就崩溃时，它的 stderr 是唯一线索；
        // 没有这行，界面上只会无限重复「后端进程已退出」，无从定位
        var tail = _backend?.OutputTail;
        if (!string.IsNullOrWhiteSpace(tail))
        {
            AppendLog("ERROR", $"后端输出：{tail}");
        }
        AppendLog("ERROR", $"完整日志：{AppPaths.BackendLogFile}");
        StartReconnectLoop();
    }

    // -------- RPC 封装 --------

    internal async Task<JsonObject> CallAsync(string method, JsonObject? parameters = null)
    {
        var rpc = _client ?? throw new RpcException("与后端的连接已断开");
        try
        {
            return await rpc.CallAsync(method, parameters);
        }
        catch (RpcException ex)
        {
            // 换成为界面准备的文案，但保留服务端类型与结构化问题清单
            // （engine.start 的预检问题就靠 Issues 传出去）
            throw new RpcException(ex.DisplayMessage, ex.ServerType, ex.Issues);
        }
    }

    private async Task RunActionAsync(string method, JsonObject? parameters = null)
    {
        try
        {
            Post(() => LastActionError = "");
            _ = await CallAsync(method, parameters);
        }
        catch (Exception ex)
        {
            Post(() =>
            {
                LastActionError = ex.Message;
                AppendLog("ERROR", $"{method} 失败: {ex.Message}");
            });
        }
    }

    private async Task RefreshAllAsync(CancellationToken ct)
    {
        try
        {
            var status = await CallAsync("app.status");
            Post(() =>
            {
                if (status["config"] is JsonObject cfg)
                {
                    Config = ConfigInfo.From(cfg);
                }
                Accounts = JsonHelpers.ObjectList(status["accounts"]).Select(AccountInfo.From).OfType<AccountInfo>().ToList();
                if (status["engines"] is JsonObject engines)
                {
                    EngineStatus = EngineStatusModel.From(engines);
                }
            });
        }
        catch (Exception ex)
        {
            Post(() => AppendLog("ERROR", $"刷新状态失败: {ex.Message}"));
        }
    }

    // -------- 事件处理 --------

    private void HandleEvent(string name, JsonObject data)
    {
        switch (name)
        {
            case "log":
                AppendLog(
                    data["level"]?.GetValue<string>() ?? "INFO",
                    data["message"]?.GetValue<string>() ?? "");
                break;
            case "status":
                var engine = EngineStatus;
                engine.TradingActive = data["trading_active"]?.GetValue<bool>() ?? engine.TradingActive;
                // 心跳广播只带全局 server_online（无 account_id）；引擎广播两者都带
                if (data["server_online"]?.GetValue<bool>() is { } online)
                {
                    engine.ServerOnline = online;
                }
                if (data["server_error"]?.GetValue<string>() is { } serverError)
                {
                    engine.ServerError = serverError;
                }
                if (data["account_id"]?.GetValue<string>() is { } accountId)
                {
                    var runtime = engine.Accounts.FirstOrDefault(a => a.Id == accountId);
                    if (runtime is not null)
                    {
                        runtime.ServerConnected = data["server_connected"]?.GetValue<bool>() ?? false;
                    }
                }
                break;
            case "trading_started":
            case "trading_stopped":
                _ = RefreshEngineOnlyAsync();
                break;
            case "config_changed":
                _ = RefreshAllAsync(_lifetime.Token);
                break;
            case "token_status":
                ApplyTokenStatus(data);
                break;
            case "signal_received":
                if (data["signal"] is JsonObject signal)
                {
                    // target_position 是 JSON 数字，GetValue<string>() 会抛异常
                    AppendLog("INFO", $"收到信号: {signal["symbol"]?.GetValue<string>() ?? "?"} 目标仓位 {JsonHelpers.Int(signal["target_position"])?.ToString() ?? "?"}");
                }
                break;
            case "trade_executed":
                AppendLog("SUCCESS", $"交易已执行: {data["symbol"]?.GetValue<string>() ?? "?"} 仓位 {data["target_position"]?.GetValue<string>() ?? "?"}");
                // 补单成功 / 新信号执行成功后，之前那条失败记录会从标记里消失
                FetchFailedSignals();
                break;
            case "trade_failed":
                AppendLog("ERROR", $"交易失败: {data["symbol"]?.GetValue<string>() ?? "?"} {data["error"]?.GetValue<string>() ?? ""}");
                // K 线失败标记随失败信号刷新（后端已按「方向未变」过滤）
                FetchFailedSignals();
                break;
            case "klines":
                {
                    // K 线推送：只接受与当前订阅一致的迟到事件（切换请求后的旧增量丢弃）。
                    // 实际合约精确匹配、主连按品种码对齐（后端会把裸品种码规范化为主连符号）
                    var symbol = data["symbol"]?.GetValue<string>() ?? "";
                    var duration = data["duration"]?.GetValue<string>() ?? "";
                    if (!AcceptsKline(EffectiveKlineSymbol, KlineDuration, symbol, duration))
                    {
                        break;
                    }
                    var bars = JsonHelpers.ObjectList(data["bars"]).Select(KlineBar.From).OfType<KlineBar>().ToList();
                    if (data["full"]?.GetValue<bool>() == true)
                    {
                        KlineBars = bars;
                    }
                    else if (bars.Count > 0)
                    {
                        // 增量只带尾部几根且按时间递增：直接替换末尾，不再每轮 ToDictionary + 全量排序。
                        // 窗口上限与后端 KLINE_COUNT（4000）一致
                        var start = bars[0].Datetime;
                        var idx = KlineBars.Count;
                        while (idx > 0 && KlineBars[idx - 1].Datetime >= start) { idx--; }
                        KlineBars = KlineBars.Take(idx).Concat(bars).TakeLast(4000).ToList();
                    }
                    ApplyOldContract(
                        data["old_contract"]?.GetValue<string>() ?? "",
                        JsonHelpers.ObjectList(data["old_bars"]).Select(KlineBar.From).OfType<KlineBar>().ToList());
                    KlineError = "";
                    KlineTradingTime = TradingTimeTable.From(data["trading_time"] as JsonObject);
                    if (KlineBars.Count > 0)
                    {
                        KlineWaitStartedAt = null;
                    }
                    KlinesUpdated?.Invoke();
                }
                break;
            case "trading_records_updated":
                var recordKind = data["kind"]?.GetValue<string>() ?? "";
                if (data["record"] is JsonObject recordObj && AccountRecords.From(recordObj) is { } newRec)
                {
                    List<AccountRecords> list;
                    lock (_cachedRecords)
                    {
                        if (!_cachedRecords.TryGetValue(recordKind, out list!))
                        {
                            list = [];
                            _cachedRecords[recordKind] = list;
                        }
                        var idx = list.FindIndex(r => r.Id == newRec.Id);
                        if (idx >= 0)
                        {
                            list[idx] = newRec;
                        }
                        else
                        {
                            list.Add(newRec);
                        }
                    }
                    RecordsUpdated?.Invoke(recordKind, list);
                    // 状态栏右下角的浮动盈亏跟模拟账户推送实时走（与 mac 壳同口径）
                    if (recordKind == "sim" || recordKind == "live")
                    {
                        ApplyPushedRecord(recordKind, newRec);
                    }
                }
                break;
            case "engine_start_progress":
                // 只在开关操作进行中采纳：过期事件（如别的客户端发起的启停）不该
                // 让本机顶栏显示一个不存在的进度
                if (StartChecking)
                {
                    StartProgressText = data["text"]?.GetValue<string>() ?? "";
                    var pct = JsonHelpers.Int(data["pct"]) ?? -1;
                    var ceil = JsonHelpers.Int(data["ceil"]) ?? -1;
                    if (pct >= 0)
                    {
                        StartProgressPct = Math.Max(StartProgressPct, pct);
                    }
                    _startCreepCts?.Cancel();
                    if (ceil > StartProgressPct && ceil <= 99)
                    {
                        var cts = new CancellationTokenSource();
                        _startCreepCts = cts;
                        _ = Task.Run(async () =>
                        {
                            while (!cts.Token.IsCancellationRequested)
                            {
                                try
                                {
                                    await Task.Delay(800, cts.Token);
                                }
                                catch (OperationCanceledException)
                                {
                                    break;
                                }
                                if (!StartChecking || cts.Token.IsCancellationRequested) break;
                                Post(() =>
                                {
                                    if (StartChecking && StartProgressPct < ceil && StartProgressPct < 99)
                                    {
                                        StartProgressPct++;
                                    }
                                });
                            }
                        }, cts.Token);
                    }
                }
                break;
            case "backend_stopping":
                AppendLog("WARNING", $"后端正在退出（{data["reason"]?.GetValue<string>() ?? ""}）");
                // 后端 quit：壳一并退出，避免壳还在跑却连不上后端
                ConnState = ConnState.Stopped;
                _ = Task.Delay(1500).ContinueWith(_ => Post(() => ExitRequested?.Invoke()));
                break;
        }
    }

    private async Task RefreshEngineOnlyAsync()
    {
        try
        {
            var engines = await CallAsync("engine.status");
            Post(() => EngineStatus = EngineStatusModel.From(engines));
        }
        catch
        {
            // 刷新失败静默：下一次事件或重连会再来
        }
    }

    /// <summary>
    /// 追加一条会话日志。自身负责切回 UI 线程：调用点既有 UI 线程（事件处理）
    /// 也有后台线程（RPC 失败路径），统一在这里 marshalling，调用方无需关心。
    /// </summary>
    private void AppendLog(string level, string message) => Post(() =>
    {
        Logs.Add(new LogLine(DateTime.Now, level, message));
        while (Logs.Count > 500)
        {
            Logs.RemoveAt(0);
        }
    });

    // -------- 业务动作 --------

    /// <summary>启动前账户表单本地即时校验（缺项直接 0ms 弹窗拦截，不发无效 RPC）</summary>
    public IReadOnlyList<string> PreflightAccountIssues(string? kind)
    {
        var issues = new List<string>();
        var enabledAccounts = Accounts.Where(a => a.Enabled && (kind == null || a.Kind == kind)).ToList();
        if (enabledAccounts.Count == 0)
        {
            if (kind != null)
            {
                var label = kind == "sim" ? "模拟" : "实盘";
                issues.Add($"没有已启用或已配置的{label}账户，请先在{label}交易页配置并启用账户");
            }
            else
            {
                issues.Add("没有已启用的账户，请先在模拟/实盘页启用至少一个账户");
            }
            return issues;
        }
        foreach (var acc in enabledAccounts)
        {
            var label = string.IsNullOrEmpty(acc.Label) ? acc.Id : acc.Label;
            if (string.IsNullOrWhiteSpace(acc.TqAccount))
            {
                issues.Add($"账户「{label}」未配置快期账号");
            }
            if (!acc.HasTqPassword && acc.TqPasswordLength == 0)
            {
                issues.Add($"账户「{label}」未配置快期密码");
            }
            if (acc.Symbols.Count == 0)
            {
                issues.Add($"账户「{label}」未选择交易品种");
            }
            if (string.IsNullOrWhiteSpace(acc.Strategy))
            {
                issues.Add($"账户「{label}」未选择交易策略");
            }
            if (acc.Kind == "live")
            {
                if (string.IsNullOrWhiteSpace(acc.Broker))
                {
                    issues.Add($"实盘账户「{label}」未选择期货公司");
                }
                if (string.IsNullOrWhiteSpace(acc.TradeAccount))
                {
                    issues.Add($"实盘账户「{label}」未填写资金账号");
                }
                if (!acc.HasTradePassword && acc.TradePasswordLength == 0)
                {
                    issues.Add($"实盘账户「{label}」未填写交易密码");
                }
            }
        }
        return issues;
    }

    /// <summary>
    /// 自动交易开关。开启时前端即时预检阻断，后端做二次兜底：
    /// 不通过则发布到 <see cref="StartBlockedIssues"/> 由主窗口弹窗拦住。
    /// 支持按 kind 分别开关（"sim" 或 "live"）。
    /// </summary>
    internal void ToggleTrading(bool on, string? kind = null)
    {
        if (StartChecking)
        {
            return;
        }
        if (on)
        {
            var localIssues = PreflightAccountIssues(kind);
            if (localIssues.Count > 0)
            {
                StartBlockedIssues = localIssues;
                var kindLabel = kind == "sim" ? "模拟" : (kind == "live" ? "实盘" : "");
                AppendLog("WARNING", $"{kindLabel}自动交易未启动：共 {localIssues.Count} 项检查未通过");
                return;
            }
        }
        StartChecking = true;
        StartBlockedIssues = [];
        ResetStartProgress();
        _ = Task.Run(async () =>
        {
            try
            {
                Post(() => LastActionError = "");
                var p = new JsonObject();
                if (!string.IsNullOrEmpty(kind))
                {
                    p["kind"] = kind;
                }
                _ = await CallAsync(on ? "engine.start" : "engine.stop", p);
            }
            catch (RpcException ex)
            {
                if (ex.Issues.Count > 0)
                {
                    Post(() => StartBlockedIssues = ex.Issues);
                    var kindLabel = kind == "sim" ? "模拟" : (kind == "live" ? "实盘" : "");
                    // AppendLog 自带 UI 线程调度，不必再套一层 Post
                    AppendLog("WARNING", $"{kindLabel}自动交易未启动：共 {ex.Issues.Count} 项检查未通过");
                }
                else
                {
                    Post(() => LastActionError = ex.DisplayMessage);
                    AppendLog("ERROR", $"engine.start 失败: {ex.DisplayMessage}");
                }
            }
            catch (Exception ex)
            {
                Post(() => LastActionError = ex.Message);
                AppendLog("ERROR", $"engine.start 失败: {ex.Message}");
            }
            finally
            {
                await RefreshEngineOnlyAsync();
                Post(() =>
                {
                    StartChecking = false;
                    _startCreepCts?.Cancel();
                    _startCreepCts = null;
                    ResetStartProgress();
                });
            }
        });
    }

    /// <summary>判定某种类型（sim 或 live）的账户当前是否有引擎在运行</summary>
    public bool IsKindRunning(string kind) =>
        EngineStatus.Accounts.Any(acc =>
            acc.Running && Accounts.FirstOrDefault(a => a.Id == acc.Id)?.Kind == kind);

    internal void SetAutoTrade(bool value) => _ = Task.Run(() =>
        RunActionAsync("engine.set_auto_trade", new JsonObject { ["value"] = value }));

    internal void SaveConfig(string? serverUrl, string? proxyUrl)
    {
        var parameters = new JsonObject();
        if (serverUrl is not null) parameters["server_url"] = serverUrl;
        if (proxyUrl is not null) parameters["proxy_url"] = proxyUrl;
        _ = Task.Run(async () =>
        {
            await RunActionAsync("config.save", parameters);
            if (serverUrl is not null)
            {
                await ProbeServerHealthAsync();
            }
        });
    }

    /// <summary>服务器健康自驱动探测：每 10 秒直接向服务器 /api/health 发起请求（超时 5s）</summary>
    internal void StartServerHealthProbe()
    {
        _serverProbeCts?.Cancel();
        var cts = new CancellationTokenSource();
        _serverProbeCts = cts;
        _ = Task.Run(async () =>
        {
            while (!cts.Token.IsCancellationRequested)
            {
                await ProbeServerHealthAsync();
                try
                {
                    await Task.Delay(10000, cts.Token);
                }
                catch (OperationCanceledException)
                {
                    break;
                }
            }
        }, cts.Token);
    }

    internal async Task ProbeServerHealthAsync()
    {
        var rawUrl = (Config.ServerUrl ?? "").Trim();
        if (string.IsNullOrEmpty(rawUrl))
        {
            if (EngineStatus.ServerOnline)
            {
                Post(() =>
                {
                    EngineStatus.ServerOnline = false;
                    EngineStatus.ServerError = "服务器地址未配置";
                    OnPropertyChanged(nameof(EngineStatus));
                });
            }
            return;
        }
        var normalized = rawUrl;
        if (!normalized.StartsWith("http://", StringComparison.OrdinalIgnoreCase) &&
            !normalized.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            normalized = "http://" + normalized;
        }
        normalized = normalized.TrimEnd('/');
        try
        {
            using var response = await _healthHttp.GetAsync(normalized + "/api/health");
            var is200 = response.IsSuccessStatusCode;
            var error = is200 ? "" : $"服务器返回 HTTP {(int)response.StatusCode}";
            UpdateServerStatus(is200, error, normalized);
        }
        catch (TaskCanceledException)
        {
            UpdateServerStatus(false, "请求超时", normalized);
        }
        catch (Exception ex)
        {
            UpdateServerStatus(false, $"无法建立连接（{ex.Message}）", normalized);
        }
    }

    private void UpdateServerStatus(bool online, string error, string baseUrl)
    {
        Post(() =>
        {
            if (EngineStatus.ServerOnline != online || EngineStatus.ServerError != error)
            {
                var wasOnline = EngineStatus.ServerOnline;
                EngineStatus.ServerOnline = online;
                EngineStatus.ServerError = error;
                OnPropertyChanged(nameof(EngineStatus));
                if (!string.IsNullOrEmpty(baseUrl) && wasOnline != online)
                {
                    AppendLog(
                        online ? "INFO" : "WARNING",
                        online ? "服务器已连接" : $"服务器连接断开: {baseUrl}（{error}）"
                    );
                }
            }
        });
    }

    private const string SymbolsCacheDateKey = "symbols.cacheDate";
    private const string SymbolsCacheDataKey = "symbols.cacheData";
    private int _symbolsFetchingFlag;
    private int _strategiesFetchingFlag;

    private static string BeijingTodayString()
    {
        var beijing = TimeZoneInfo.CreateCustomTimeZone("Beijing", TimeSpan.FromHours(8), "Beijing", "Beijing");
        var now = TimeZoneInfo.ConvertTimeFromUtc(DateTime.UtcNow, beijing);
        return now.ToString("yyyy-MM-dd");
    }

    /// <summary>force=true 时绕过本地每日缓存，立即向服务器拉取（冷启动预热用）。</summary>
    internal void FetchSymbols(bool force = false)
    {
        // 原子防重入：ConnectLoopAsync（后台线程）与 NavigateTo（UI 线程）可能在冷启动并发调用
        if (Interlocked.CompareExchange(ref _symbolsFetchingFlag, 1, 0) != 0)
        {
            return;
        }
        if (!force && TryReadSymbolsCache(out var cachedSymbols, out var cachedNames))
        {
            Volatile.Write(ref _symbolsFetchingFlag, 0);
            Post(() =>
            {
                ServerSymbols = cachedSymbols;
                ServerSymbolNames = cachedNames;
                SymbolsMessage = $"获取成功，共 {cachedSymbols.Count} 个品种（本地缓存）";
            });
            return;
        }
        // 所有 PropertyChanged 必须切回 UI 线程触发：在后台线程直接赋值会同步调用
        // 视图刷新访问 XAML 控件，抛出 RPC_E_WRONG_THREAD 并把 Fetching 标志永久卡死
        Post(() => SymbolsFetching = true);
        _ = Task.Run(async () =>
        {
            try
            {
                Post(() => LastActionError = "");
                var parameters = new JsonObject();
                if (force) parameters["force"] = true;
                var resp = await CallAsync("symbols.fetch", parameters);
                var symbols = new List<string>();
                var names = new Dictionary<string, string>();
                if (resp["symbols"] is JsonArray list)
                {
                    foreach (var item in list)
                    {
                        // 新后端：{symbol, name}；旧后端：纯代码字符串
                        if (item is JsonObject obj)
                        {
                            var symbol = obj["symbol"]?.GetValue<string>() ?? "";
                            if (symbol.Length == 0) continue;
                            symbols.Add(symbol);
                            if (obj["name"]?.GetValue<string>() is { Length: > 0 } name)
                            {
                                names[symbol] = name;
                            }
                        }
                        else if (item?.GetValue<string>() is { Length: > 0 } legacy)
                        {
                            symbols.Add(legacy);
                        }
                    }
                }
                Post(() =>
                {
                    ServerSymbols = symbols;
                    ServerSymbolNames = names;
                    SymbolsMessage = resp["message"]?.GetValue<string>() ?? "";
                });
                if (symbols.Count > 0)
                {
                    var today = BeijingTodayString();
                    var arr = new JsonArray();
                    foreach (var sym in symbols)
                    {
                        names.TryGetValue(sym, out var n);
                        arr.Add(new JsonObject { ["symbol"] = sym, ["name"] = n ?? "" });
                    }
                    ShellPrefs.Set(SymbolsCacheDateKey, today);
                    ShellPrefs.Set(SymbolsCacheDataKey, arr.ToJsonString());
                }
            }
            catch (Exception ex)
            {
                Post(() =>
                {
                    if (ServerSymbols.Count > 0)
                    {
                        SymbolsMessage = $"刷新失败，使用本地缓存（{ex.Message}）";
                    }
                    else
                    {
                        SymbolsMessage = $"获取失败: {ex.Message}";
                    }
                });
            }
            finally
            {
                Volatile.Write(ref _symbolsFetchingFlag, 0);
                Post(() => SymbolsFetching = false);
            }
        });
    }

    private static bool TryReadSymbolsCache(out List<string> symbols, out Dictionary<string, string> names)
    {
        symbols = [];
        names = [];
        var today = BeijingTodayString();
        if (ShellPrefs.Get(SymbolsCacheDateKey) != today)
        {
            return false;
        }
        var cachedRaw = ShellPrefs.Get(SymbolsCacheDataKey);
        if (string.IsNullOrEmpty(cachedRaw))
        {
            return false;
        }
        try
        {
            if (JsonNode.Parse(cachedRaw) is not JsonArray arr || arr.Count == 0)
            {
                return false;
            }
            foreach (var item in arr)
            {
                if (item is JsonObject obj)
                {
                    var sym = obj["symbol"]?.GetValue<string>() ?? "";
                    if (sym.Length == 0) continue;
                    symbols.Add(sym);
                    if (obj["name"]?.GetValue<string>() is { Length: > 0 } name)
                    {
                        names[sym] = name;
                    }
                }
            }
            return symbols.Count > 0;
        }
        catch
        {
            // 损坏的缓存不影响，降级拉取
            symbols = [];
            names = [];
            return false;
        }
    }

    internal void FetchStrategies()
    {
        if (Interlocked.CompareExchange(ref _strategiesFetchingFlag, 1, 0) != 0)
        {
            return;
        }
        Post(() => StrategiesFetching = true);
        _ = Task.Run(async () =>
        {
            try
            {
                Post(() => LastActionError = "");
                var resp = await CallAsync("strategies.fetch");
                var list = JsonHelpers.ObjectList(resp["strategies"])
                    .Select(item =>
                    {
                        var id = item["id"]?.GetValue<string>() ?? "";
                        var name = item["name"]?.GetValue<string>() ?? "";
                        var alias = item["alias"]?.GetValue<string>() ?? (name.Length > 0 ? name : id);
                        return new StrategyInfo
                        {
                            Id = id,
                            Name = name.Length > 0 ? name : alias,
                            Alias = alias,
                            Description = item["description"]?.GetValue<string>() ?? "",
                            IsDefault = item["is_default"]?.GetValue<bool>() ?? false,
                        };
                    })
                    .Where(s => s.Id.Length > 0)
                    .ToList();
                Post(() =>
                {
                    ServerStrategies = list;
                    StrategiesMessage = resp["message"]?.GetValue<string>() ?? "";
                });
            }
            catch (Exception ex)
            {
                Post(() =>
                {
                    ServerStrategies = [];
                    StrategiesMessage = $"获取失败: {ex.Message}";
                });
            }
            finally
            {
                Volatile.Write(ref _strategiesFetchingFlag, 0);
                Post(() => StrategiesFetching = false);
            }
        });
    }

    /// <summary>品种显示文本：有中文名时「代码｜中文」，否则纯代码</summary>
    internal string DisplaySymbol(string symbol) =>
        ServerSymbolNames.TryGetValue(symbol, out var name) && name.Length > 0
            ? $"{symbol}｜{name}"
            : symbol;

    // -------- K 线行情（模拟页行情区，直连天勤） --------

    /// <summary>订阅品种默认上证50股指期货主连；周期默认 15 分钟；选择持久化</summary>
    internal const string DefaultKlineSymbol = "KQ.m@CFFEX.IH";

    private string _klineSymbol = ShellPrefs.Get("kline.symbol") ?? DefaultKlineSymbol;
    public string KlineSymbol
    {
        get => _klineSymbol;
        private set
        {
            if (Set(ref _klineSymbol, value))
            {
                ShellPrefs.Set("kline.symbol", value);
            }
        }
    }

    /// <summary>实际用于 K 线订阅与叠加层过滤的合约：恒等于 KlineSymbol（用户所选品种，通常是主连）。
    /// 曾跟随持仓合约（0.7.53~0.8.73），但那样会把同品种其它合约的历史成交整体过滤掉、
    /// 换月后图上只剩当前合约那几笔三角形，故改回按品种显示（0.8.74）。
    /// 不持久化：重启后由 KlineSymbol 重新推导。</summary>
    private string _effectiveKlineSymbol = ShellPrefs.Get("kline.symbol") ?? DefaultKlineSymbol;
    public string EffectiveKlineSymbol
    {
        get => _effectiveKlineSymbol;
        private set => Set(ref _effectiveKlineSymbol, value);
    }

    /// <summary>品种变化后重算订阅目标。K 线恒按用户所选品种显示（见 EffectiveKlineSymbol），
    /// 所以这里只在 KlineSymbol 本身变化时才重订阅；持仓与成交变化不再影响订阅目标。</summary>
    internal void SyncEffectiveKlineSymbol()
    {
        if (KlineSymbol == EffectiveKlineSymbol)
        {
            return;
        }
        EffectiveKlineSymbol = KlineSymbol;
        KlineBars = [];
        OldContract = "";
        OldBars = [];
        KlineTradingTime = TradingTimeTable.Empty;
        KlineError = "";
        KlineWaitStartedAt = DateTime.UtcNow;
        KlinesUpdated?.Invoke();
        SubscribeKlines();
        // 换品种后失败标记要换成新物种的记录（trades.failed 按当前品种查）
        FetchFailedSignals();
    }

    // 同名实例属性会遮蔽 KlineDuration 配置类，这里必须写全限定名取默认值
    private string _klineDuration = ShellPrefs.Get("kline.duration") ?? XTrader.Shell.State.KlineDuration.Default;
    public string KlineDuration
    {
        get => _klineDuration;
        private set
        {
            if (Set(ref _klineDuration, value))
            {
                ShellPrefs.Set("kline.duration", value);
            }
        }
    }

    private IReadOnlyList<KlineBar> _klineBars = [];
    public IReadOnlyList<KlineBar> KlineBars
    {
        get => _klineBars;
        private set => Set(ref _klineBars, value);
    }

    /// <summary>换月旧合约叠加（与服务端 0.4.122 同口径）：主连换月后旧合约 K 线继续
    /// 底层淡色显示 1 个月；OldContract 为空表示当前没有可叠加的旧合约。</summary>
    private string _oldContract = "";
    public string OldContract
    {
        get => _oldContract;
        private set => Set(ref _oldContract, value);
    }

    private IReadOnlyList<KlineBar> _oldBars = [];
    public IReadOnlyList<KlineBar> OldBars
    {
        get => _oldBars;
        private set => Set(ref _oldBars, value);
    }

    /// <summary>合并换月旧合约 K 线：换合约整体替换，同合约按 datetime 线性覆盖合并
    /// （两条序列都按 datetime 升序）。旧合约段最多 1 个月，O(n) 合并开销可忽略。</summary>
    private void ApplyOldContract(string contract, IReadOnlyList<KlineBar> incoming)
    {
        if (contract != OldContract)
        {
            OldContract = contract;
            OldBars = incoming;
            return;
        }
        if (incoming.Count == 0)
        {
            return;
        }
        var existing = OldBars;
        var merged = new List<KlineBar>(existing.Count + incoming.Count);
        int i = 0, j = 0;
        while (i < existing.Count && j < incoming.Count)
        {
            if (existing[i].Datetime < incoming[j].Datetime)
            {
                merged.Add(existing[i++]);
            }
            else if (existing[i].Datetime > incoming[j].Datetime)
            {
                merged.Add(incoming[j++]);
            }
            else
            {
                merged.Add(incoming[j]);
                i++;
                j++;
            }
        }
        while (i < existing.Count) merged.Add(existing[i++]);
        while (j < incoming.Count) merged.Add(incoming[j++]);
        OldBars = merged;
    }

    private string _klineError = "";
    public string KlineError
    {
        get => _klineError;
        private set => Set(ref _klineError, value);
    }

    private bool _klineLoading;
    public bool KlineLoading
    {
        get => _klineLoading;
        private set => Set(ref _klineLoading, value);
    }

    /// <summary>等待行情的起点（切品种/周期、首次订阅时记下，首帧 bars 到齐后置 null）。
    /// 图表中央的加载动画按它读秒；不在状态里每秒改值，避免带动整页刷新。</summary>
    private DateTime? _klineWaitStartedAt;
    public DateTime? KlineWaitStartedAt
    {
        get => _klineWaitStartedAt;
        private set => Set(ref _klineWaitStartedAt, value);
    }

    /// <summary>后端未就绪时 error 字段给的就是这句等待文案（不是错误）</summary>
    internal const string KlineConnectingText = "正在连接天勤获取行情…";

    /// <summary>是否处于等待行情状态：bars 为空且正在加载或后端回报连接中</summary>
    internal bool IsWaitingForQuotes =>
        KlineBars.Count == 0 && (KlineLoading || KlineError == KlineConnectingText);

    /// <summary>进入等待：已有起点则保留（不重置读秒），没有才记下当前时刻</summary>
    internal void MarkKlineWaitingIfNeeded()
    {
        if (KlineBars.Count == 0 && KlineWaitStartedAt is null)
        {
            KlineWaitStartedAt = DateTime.UtcNow;
        }
    }

    /// <summary>当前订阅品种的交易时段（状态栏时间条用）。K 线 tick 不碰它，
    /// 只有时段表真正变化时才发 PropertyChanged。</summary>
    private TradingTimeTable _klineTradingTime = TradingTimeTable.Empty;
    public TradingTimeTable KlineTradingTime
    {
        get => _klineTradingTime;
        private set => Set(ref _klineTradingTime, value);
    }

    /// <summary>K 线序列变化通知（画布重绘用，避免整列表绑定）</summary>
    public event Action? KlinesUpdated;

    /// <summary>行情页当前所属账户类别（sim / live）：K 线叠加层、持仓合约跟随与明细表都按它取数。
    /// 进入模拟 / 实盘页时由 ActivateKline 切换。</summary>
    private string _activeKlineKind = "sim";
    public string ActiveKlineKind
    {
        get => _activeKlineKind;
        private set => Set(ref _activeKlineKind, value);
    }

    /// <summary>模拟页 / 实盘页各自的弹窗状态（仅内存，按 tag 独立）。
    /// 切页会重建 SimulationPage，弹窗开着切去另一页再切回来要还在，故提到 App 级持有。</summary>
    public PagePopupState SimPagePopups { get; } = new();
    public PagePopupState LivePagePopups { get; } = new();

    /// <summary>按页面 tag 取对应的弹窗状态容器</summary>
    public PagePopupState PagePopupsFor(string tag) =>
        tag == "live" ? LivePagePopups : SimPagePopups;

    /// <summary>当前行情页对应账户的全部历史成交（K 线标记、连线与明细表共用）</summary>
    public IReadOnlyList<TradeRecord> ActiveTradeHistory =>
        ActiveKlineKind == "live" ? LiveTradeHistory : SimTradeHistory;

    /// <summary>当前行情页对应账户的持仓快照（K 线本单三角形用真实持仓判定，不靠成交序列启发式）</summary>
    public IReadOnlyList<PositionRecord> ActivePositions =>
        ActiveKlineKind == "live" ? LivePositions : SimPositions;

    /// <summary>当前行情页对应的失败信号（K 线失败标记与点击补单用）</summary>
    public IReadOnlyList<FailedSignalRecord> ActiveFailedSignals =>
        ActiveKlineKind == "live" ? LiveFailedSignals : SimFailedSignals;

    /// <summary>进入模拟 / 实盘页时调用：切换行情数据所属账户类别并补拉该类别的全历史成交，
    /// 并补订阅 K 线（对齐 mac ChartView 的 onAppear / connState 变化时补订阅）。
    /// 0.8.74 把 K 线改回按所选品种显示后去掉了订阅调用，而冷启动时页面进入早于后端连接建立、
    /// 首次订阅会被跳过，之后又没有持仓变化再触发重订阅，界面就一直停在「暂无行情数据」。
    /// 重复订阅同请求在后端是幂等的。</summary>
    internal void ActivateKline(string kind)
    {
        ActiveKlineKind = kind;
        FetchActiveTradeHistory();
        FetchFailedSignals(kind);
        SubscribeKlines();
    }

    internal void FetchActiveTradeHistory()
    {
        if (ActiveKlineKind == "live")
        {
            FetchLiveTradeHistory();
        }
        else
        {
            FetchSimTradeHistory();
        }
    }

    /// <summary>模拟 / 实盘页各自的失败信号（后端 trades.failed 已按「方向未变、
    /// 未被后续执行信号取代」过滤）。拉不到时保留上一次结果，避免偶发 RPC 失败让红标整片消失。</summary>
    private IReadOnlyList<FailedSignalRecord> _simFailedSignals = [];
    public IReadOnlyList<FailedSignalRecord> SimFailedSignals
    {
        get => _simFailedSignals;
        private set => Set(ref _simFailedSignals, value);
    }

    private IReadOnlyList<FailedSignalRecord> _liveFailedSignals = [];
    public IReadOnlyList<FailedSignalRecord> LiveFailedSignals
    {
        get => _liveFailedSignals;
        private set => Set(ref _liveFailedSignals, value);
    }

    /// <summary>拉取失败信号（进入行情页 / 交易失败 / 交易成功后刷新）。
    /// 后端在引擎未启动时会退回直接查库，因此这里不判断引擎状态。</summary>
    internal void FetchFailedSignals(string? kind = null)
    {
        var targetKind = kind ?? ActiveKlineKind;
        // 账户与品种在 UI 线程先取好：后台线程只做 RPC，不读可能触发视图逻辑的属性
        var accountId = ActiveAccountId;
        var symbol = EffectiveKlineSymbol;
        _ = Task.Run(async () =>
        {
            try
            {
                var resp = await CallAsync("trades.failed", new JsonObject
                {
                    ["account_id"] = accountId,
                    // 只查当前行情页在看的品种：失败标记只画在图上，
                    // 别的品种的失败信号带回来也没地方显示
                    ["symbols"] = new JsonArray { symbol },
                });
                var rows = JsonHelpers.ObjectList(resp["failed"])
                    .Select(FailedSignalRecord.From).OfType<FailedSignalRecord>().ToList();
                Post(() =>
                {
                    if (targetKind == "live")
                    {
                        LiveFailedSignals = rows;
                    }
                    else
                    {
                        SimFailedSignals = rows;
                    }
                    KlinesUpdated?.Invoke();
                });
            }
            catch
            {
                // 拉不到就保留上一次结果：偶发 RPC 失败不该让失败标记整片消失
            }
        });
    }

    /// <summary>当前行情页对应的账户 id（补单 RPC 要落到具体账户上）。
    /// 模拟恒为那个唯一模拟账户；实盘取该类别第一个启用账户。</summary>
    public string ActiveAccountId
    {
        get
        {
            var matched = Accounts.Where(a => a.Kind == ActiveKlineKind && a.Enabled).ToList();
            if (matched.Count > 0)
            {
                return matched[0].Id;
            }
            return Accounts.FirstOrDefault(a => a.Kind == ActiveKlineKind)?.Id ?? "";
        }
    }

    /// <summary>对某条失败信号补单（后端会先校验服务器当前方向是否仍一致）。
    /// 返回 null 表示成功，否则返回给用户看的失败原因。</summary>
    internal async Task<string?> RetryFailedSignalAsync(FailedSignalRecord signal, string accountId)
    {
        try
        {
            await CallAsync("trades.retry", new JsonObject
            {
                ["account_id"] = accountId,
                ["signal_id"] = signal.SignalId,
            });
            FetchFailedSignals();
            FetchActiveTradeHistory();
            return null;
        }
        catch (Exception e)
        {
            return e.Message;
        }
    }

    /// <summary>模拟账户全部历史成交（行情区逐笔明细表与 K 线标记共用）</summary>
    private IReadOnlyList<TradeRecord> _simTradeHistory = [];
    public IReadOnlyList<TradeRecord> SimTradeHistory
    {
        get => _simTradeHistory;
        private set => Set(ref _simTradeHistory, value);
    }

    /// <summary>模拟账户当前浮动盈亏（TqSdk float_profit，与账户信息页同源）；未就绪为 null。
    /// 底部状态栏右下角显示用。</summary>
    private double? _simFloatProfit;
    public double? SimFloatProfit
    {
        get => _simFloatProfit;
        private set => Set(ref _simFloatProfit, value);
    }

    /// <summary>模拟账户当前持仓快照（K 线本单三角形用真实持仓判定，不靠成交序列启发式）</summary>
    private IReadOnlyList<PositionRecord> _simPositions = [];
    public IReadOnlyList<PositionRecord> SimPositions
    {
        get => _simPositions;
        private set => Set(ref _simPositions, value);
    }

    /// <summary>实盘账户全部历史成交（实盘页 K 线标记、连线与明细表共用；多实盘账户合并）</summary>
    private IReadOnlyList<TradeRecord> _liveTradeHistory = [];
    public IReadOnlyList<TradeRecord> LiveTradeHistory
    {
        get => _liveTradeHistory;
        private set => Set(ref _liveTradeHistory, value);
    }

    /// <summary>实盘账户当前持仓快照（按账户合并，推送单账户快照时只替换该账户的行）</summary>
    private IReadOnlyList<PositionRecord> _livePositions = [];
    public IReadOnlyList<PositionRecord> LivePositions
    {
        get => _livePositions;
        private set => Set(ref _livePositions, value);
    }

    /// <summary>实盘持仓按账户分开存，合并后给 LivePositions</summary>
    private readonly Dictionary<string, IReadOnlyList<PositionRecord>> _livePositionsByAccount = new();

    /// <summary>最近一次推送快照里的实盘成交 id 集合，按 account_id 分别记（可多个实盘账户）</summary>
    private readonly Dictionary<string, HashSet<string>> _lastPushedLiveTradeIds = new();

    private static string SimPositionsKey(IReadOnlyList<PositionRecord> positions) =>
        string.Join(";", positions.Select(p =>
            $"{p.Symbol}|{p.Direction}|{p.Volume}|{p.OpenPrice ?? 0}|{p.LastPrice ?? 0}"));

    /// <summary>推送快照到达：按账户类别更新行情页数据。
    /// 成交集合变化才重拉全历史；持仓变化才重算有效合约（K 线跟随持仓合约）。</summary>
    private void ApplyPushedRecord(string kind, AccountRecords newRec)
    {
        if (kind == "sim")
        {
            SimFloatProfit = newRec.Account.FloatProfit;
            // 推送快照的成交集合变了（含首份快照，_lastPushedSimTradeIds 为 null）
            // 才补拉全历史：冷启动时壳连上后端时监听会话可能尚未就绪、拉到的
            // 是空快照，之后没有这条链路就永远停在「暂无成交记录」（对齐 mac）。
            // 资金 tick 占绝大多数推送，成交 id 集合不变时不该反复查全历史。
            var incomingIds = new HashSet<string>(newRec.Trades.Select(t => t.Id));
            if (_lastPushedSimTradeIds is null || !incomingIds.SetEquals(_lastPushedSimTradeIds))
            {
                _lastPushedSimTradeIds = incomingIds;
                FetchSimTradeHistory();
            }
            // 本单三角形必须看真实持仓，不能依赖「最后一笔成交是开仓」的启发式
            //（换月残仓 / 多合约持仓时该启发式会误判）。持仓没变就不赋值，避免每 tick 触发重绘
            if (SimPositionsKey(SimPositions) != SimPositionsKey(newRec.Positions))
            {
                SimPositions = newRec.Positions;
                // 持仓合约变了：K 线跟随持仓合约（换月残仓时看旧合约，平仓后回主连）
                if (ActiveKlineKind == "sim")
                {
                    SyncEffectiveKlineSymbol();
                }
            }
        }
        else if (kind == "live")
        {
            var incomingIds = new HashSet<string>(newRec.Trades.Select(t => t.Id));
            if (!_lastPushedLiveTradeIds.TryGetValue(newRec.Id, out var previous)
                || !incomingIds.SetEquals(previous))
            {
                _lastPushedLiveTradeIds[newRec.Id] = incomingIds;
                // 多实盘账户共用同一份明细：按 id 增量合并，保留已加载的历史
                var byId = LiveTradeHistory.ToDictionary(t => t.Id);
                foreach (var t in newRec.Trades)
                {
                    byId[t.Id] = t;
                }
                LiveTradeHistory = byId.Values.OrderBy(t => t.TradeTime, StringComparer.Ordinal).ToList();
            }
            // 持仓只替换该账户的行，其余账户保留
            _livePositionsByAccount.TryGetValue(newRec.Id, out var oldPositions);
            if (SimPositionsKey(oldPositions ?? []) != SimPositionsKey(newRec.Positions))
            {
                _livePositionsByAccount[newRec.Id] = newRec.Positions;
                LivePositions = _livePositionsByAccount.Values.SelectMany(p => p).ToList();
                if (ActiveKlineKind == "live")
                {
                    SyncEffectiveKlineSymbol();
                }
            }
        }
    }

    /// <summary>切换订阅目标（品种 / 周期）；null 表示沿用当前值</summary>
    internal void SetKlineRequest(string? symbol = null, string? duration = null)
    {
        if (!string.IsNullOrEmpty(symbol))
        {
            KlineSymbol = symbol;
        }
        if (!string.IsNullOrEmpty(duration))
        {
            KlineDuration = duration;
        }
        EffectiveKlineSymbol = KlineSymbol;
        // 切换即清空旧数据：旧品种 K 线不该继续显示，图表立即转加载态
        KlineBars = [];
        OldContract = "";
        OldBars = [];
        KlineTradingTime = TradingTimeTable.Empty;
        KlineError = "";
        KlineWaitStartedAt = DateTime.UtcNow;
        KlinesUpdated?.Invoke();
        SubscribeKlines();
    }

    /// <summary>「获取失败: &lt;详情&gt;」消息的详情部分（去掉前缀）；不是获取失败消息时返回空串。
    /// 界面统一「××失败：」一行 + 详情另起一行红字显示，错误详情不再跟在提示语后面。</summary>
    internal static string FetchFailureDetail(string? message)
    {
        const string prefix = "获取失败: ";
        return message is not null && message.StartsWith(prefix, StringComparison.Ordinal)
            ? message[prefix.Length..]
            : "";
    }

    /// <summary>实际合约（带交易所前缀、非主连/指数）：CZCE.SA701 是，KQ.m@CZCE.SA / SA 不是</summary>
    internal static bool IsConcreteContract(string symbol) =>
        symbol.Contains('.') && !symbol.StartsWith("KQ.");

    /// <summary>K 线订阅是否接受该 (symbol, duration) 的回包/推送：实际合约精确匹配，
    /// 主连/裸码按品种码对齐且排除实际合约的迟到包（同品种主连与各合约品种码相同）。</summary>
    internal static bool AcceptsKline(string expectedSymbol, string expectedDuration,
        string incomingSymbol, string incomingDuration)
    {
        if (incomingDuration != expectedDuration)
        {
            return false;
        }
        if (IsConcreteContract(expectedSymbol))
        {
            return incomingSymbol == expectedSymbol;
        }
        if (IsConcreteContract(incomingSymbol))
        {
            return false;
        }
        return ChartTool.Variety(incomingSymbol) == ChartTool.Variety(expectedSymbol);
    }

    /// <summary>订阅 K 线：返回当前快照（首次含全量序列），后续增量经 klines 事件推送</summary>
    internal void SubscribeKlines()
    {
        if (EffectiveKlineSymbol.Length == 0 || ConnState != ConnState.Connected)
        {
            return;
        }
        var requestedSymbol = EffectiveKlineSymbol;
        var requestedDuration = KlineDuration;
        _ = Task.Run(async () =>
        {
            Post(() =>
            {
                MarkKlineWaitingIfNeeded();
                KlineLoading = true;
            });
            try
            {
                var resp = await CallAsync("klines.subscribe", new JsonObject
                {
                    ["symbol"] = requestedSymbol,
                    ["duration"] = requestedDuration,
                });
                Post(() =>
                {
                    // 期间请求可能又切换了：只接受与当前请求一致的响应（实际合约精确、
                    // 主连按品种码对齐；后端会把裸品种码规范化为主连符号）
                    var symbol = resp["symbol"]?.GetValue<string>() ?? "";
                    var duration = resp["duration"]?.GetValue<string>() ?? "";
                    if (!AcceptsKline(EffectiveKlineSymbol, KlineDuration, symbol, duration))
                    {
                        return;
                    }
                    KlineBars = JsonHelpers.ObjectList(resp["bars"]).Select(KlineBar.From).OfType<KlineBar>().ToList();
                    ApplyOldContract(
                        resp["old_contract"]?.GetValue<string>() ?? "",
                        JsonHelpers.ObjectList(resp["old_bars"]).Select(KlineBar.From).OfType<KlineBar>().ToList());
                    KlineTradingTime = TradingTimeTable.From(resp["trading_time"] as JsonObject);
                    KlineError = resp["error"]?.GetValue<string>() ?? "";
                    if (KlineBars.Count > 0)
                    {
                        KlineWaitStartedAt = null;
                    }
                    else
                    {
                        MarkKlineWaitingIfNeeded();
                    }
                    KlinesUpdated?.Invoke();
                });
            }
            catch (Exception ex)
            {
                Post(() =>
                {
                    KlineBars = [];
                    OldContract = "";
                    OldBars = [];
                    KlineTradingTime = TradingTimeTable.Empty;
                    KlineError = ex.Message;
                    KlinesUpdated?.Invoke();
                });
            }
            finally
            {
                Post(() => KlineLoading = false);
            }
        });
    }

    /// <summary>拉取模拟账户全部历史成交（进入行情区 / 成交变动时调用）</summary>
    internal void FetchSimTradeHistory()
    {
        _ = Task.Run(async () =>
        {
            try
            {
                var resp = await CallAsync("trading.records", new JsonObject
                {
                    ["kind"] = "sim",
                    ["date_range"] = "all",
                });
                var accounts = JsonHelpers.ObjectList(resp["accounts"]).ToList();
                var trades = accounts.Count > 0
                    ? JsonHelpers.ObjectList(accounts[0]["trades"]).Select(TradeRecord.From).OfType<TradeRecord>().ToList()
                    : [];
                trades.Sort((a, b) => string.CompareOrdinal(a.TradeTime, b.TradeTime));
                // 同一响应里带账户快照，顺带取浮动盈亏，避免为标签再发一次 RPC
                double? floatProfit = accounts.Count > 0
                    && accounts[0]["account"] is JsonObject account
                        ? JsonHelpers.Double(account["float_profit"])
                        : null;
                // 同响应里的持仓也一并更新：冷启动时首份快照未必推全持仓
                var positions = accounts.Count > 0
                    ? JsonHelpers.ObjectList(accounts[0]["positions"]).Select(PositionRecord.From).OfType<PositionRecord>().ToList()
                    : [];
                Post(() =>
                {
                    SimTradeHistory = trades;
                    SimFloatProfit = floatProfit;
                    SimPositions = positions;
                    // 冷启动/补拉拿到持仓后，K 线跟随持仓合约（若变了会重订阅）
                    if (ActiveKlineKind == "sim")
                    {
                        SyncEffectiveKlineSymbol();
                    }
                });
            }
            catch (Exception ex)
            {
                // 取数失败保留旧数据；清掉推送基线（UI 线程，与 HandleEvent 同线程），
                // 下一次成交推送会再次触发补拉
                Post(() => _lastPushedSimTradeIds = null);
                AppendLog("ERROR", $"拉取模拟成交历史失败: {ex.Message}");
            }
        });
    }

    /// <summary>拉取全部实盘账户的全历史成交与持仓（进入实盘页 / 推送成交变化时调用）</summary>
    internal void FetchLiveTradeHistory()
    {
        _ = Task.Run(async () =>
        {
            try
            {
                var resp = await CallAsync("trading.records", new JsonObject
                {
                    ["kind"] = "live",
                    ["date_range"] = "all",
                });
                var accounts = JsonHelpers.ObjectList(resp["accounts"]).ToList();
                var trades = new List<TradeRecord>();
                var positionsByAccount = new Dictionary<string, IReadOnlyList<PositionRecord>>();
                foreach (var acc in accounts)
                {
                    var accountId = acc["account_id"]?.GetValue<string>() ?? "";
                    trades.AddRange(JsonHelpers.ObjectList(acc["trades"])
                        .Select(TradeRecord.From).OfType<TradeRecord>());
                    positionsByAccount[accountId] = JsonHelpers.ObjectList(acc["positions"])
                        .Select(PositionRecord.From).OfType<PositionRecord>().ToList();
                }
                trades.Sort((a, b) => string.CompareOrdinal(a.TradeTime, b.TradeTime));
                Post(() =>
                {
                    // 用 id 合并，保留已加载的历史成交
                    var byId = LiveTradeHistory.ToDictionary(t => t.Id);
                    foreach (var t in trades)
                    {
                        byId[t.Id] = t;
                    }
                    LiveTradeHistory = byId.Values.OrderBy(t => t.TradeTime, StringComparer.Ordinal).ToList();
                    _livePositionsByAccount.Clear();
                    foreach (var (k, v) in positionsByAccount)
                    {
                        _livePositionsByAccount[k] = v;
                    }
                    LivePositions = positionsByAccount.Values.SelectMany(p => p).ToList();
                    // 冷启动/补拉拿到持仓后，K 线跟随持仓合约（若变了会重订阅）
                    if (ActiveKlineKind == "live")
                    {
                        SyncEffectiveKlineSymbol();
                    }
                });
            }
            catch (Exception ex)
            {
                AppendLog("ERROR", $"拉取实盘成交历史失败: {ex.Message}");
            }
        });
    }

    /// <summary>测试快期账户：密码留空时后端沿用该账户已存密码（accountId 用于定位）</summary>
    internal async Task<string> TestTqAuthAsync(string account, string password, string? accountId = null)
    {
        try
        {
            var parameters = new JsonObject
            {
                ["account"] = account,
                ["password"] = password,
            };
            if (accountId is not null)
            {
                parameters["account_id"] = accountId;
            }
            var resp = await CallAsync("accounts.test_tq_auth", parameters);
            // 验证通过即记下这组凭据：模拟页步骤 3 胶囊据此显示绿色，切页面回来仍有效
            var verified = new VerifiedTqCredentials(account, password);
            Post(() => VerifiedTqCredentials = verified);
            return resp["message"]?.GetValue<string>() ?? "连接成功";
        }
        catch (Exception ex)
        {
            Post(() => VerifiedTqCredentials = null);
            return $"连接失败: {ex.Message}";
        }
    }

    /// <summary>
    /// 新密码落库、输入框随之清空后调用：落库的正是刚验证过的那份密码时，
    /// 把验证记录改写成「沿用已存密码」的形态，绿色继续有效；
    /// 否则凭据已经变了，清掉验证记录。
    /// </summary>
    internal void SettleVerifiedTqCredentials(string afterSavingPassword, string account)
    {
        var verified = VerifiedTqCredentials;
        if (verified is null)
        {
            return;
        }
        var next = verified.Matches(account, afterSavingPassword)
            ? new VerifiedTqCredentials(account, "")
            : null;
        Post(() => VerifiedTqCredentials = next);
    }

    /// <summary>读取已存密码明文（用户点击眼睛图标时受控调用）；失败返回空串</summary>
    internal async Task<string> GetAccountPasswordAsync(
        string? accountId = null,
        string? kind = null,
        string field = "tq_password")
    {
        try
        {
            var parameters = new JsonObject { ["field"] = field };
            if (accountId is not null) parameters["account_id"] = accountId;
            if (kind is not null) parameters["kind"] = kind;
            var resp = await CallAsync("accounts.get_password", parameters);
            return resp["password"]?.GetValue<string>() ?? "";
        }
        catch
        {
            // 取不到明文时由调用方保留掩码显示，不弹错误打断流程
            return "";
        }
    }

    /// <summary>保存账户；成功返回 null，失败返回错误文案供页面弹窗展示</summary>
    internal async Task<string?> SaveAccountAsync(JsonObject parameters)
    {
        try
        {
            _ = await CallAsync("accounts.save", parameters);
            return null;
        }
        catch (Exception ex)
        {
            return ex.Message;
        }
    }

    /// <summary>删除账户；成功返回 null，失败返回错误文案</summary>
    internal async Task<string?> DeleteAccountAsync(string accountId)
    {
        try
        {
            _ = await CallAsync("accounts.delete", new JsonObject { ["account_id"] = accountId });
            return null;
        }
        catch (Exception ex)
        {
            return ex.Message;
        }
    }

    internal async Task<string> TestServerAsync(string? url)
    {
        try
        {
            var parameters = new JsonObject();
            if (url is not null) parameters["server_url"] = url;
            var resp = await CallAsync("server.test", parameters);
            return resp["message"]?.GetValue<string>() ?? "连接成功";
        }
        catch (Exception ex)
        {
            return $"连接失败: {ex.Message}";
        }
    }

    internal void RefreshTokenStatus() => _ = Task.Run(async () =>
    {
        try
        {
            var resp = await CallAsync("tokens.status");
            Post(() => ApplyTokenStatus(resp));
        }
        catch
        {
            // 状态刷新失败静默，用户可手动重试
        }
    });

    /// <summary>开启 Token 状态按需轮询（弹窗打开或处于待审核状态时调用；持有者归零且非待审核时自动停止）</summary>
    internal void StartTokenPolling()
    {
        _tokenPollingHolders++;
        if (_tokenPollCts != null) return;
        var cts = new CancellationTokenSource();
        _tokenPollCts = cts;
        _ = Task.Run(async () =>
        {
            while (!cts.Token.IsCancellationRequested)
            {
                RefreshTokenStatus();
                try
                {
                    await Task.Delay(4000, cts.Token);
                }
                catch (OperationCanceledException)
                {
                    break;
                }
                if (_tokenPollingHolders <= 0 && (TokenStatus.Contains("已通过") || TokenStatus.Contains("已拒绝")))
                {
                    break;
                }
            }
            _tokenPollCts = null;
        }, cts.Token);
    }

    /// <summary>释放 Token 轮询持有者（弹窗关闭时调用）</summary>
    internal void StopTokenPolling()
    {
        _tokenPollingHolders = Math.Max(0, _tokenPollingHolders - 1);
        if (_tokenPollingHolders == 0)
        {
            if (!TokenStatus.Contains("待审核") && !TokenStatus.Contains("已提交申请"))
            {
                _tokenPollCts?.Cancel();
                _tokenPollCts = null;
            }
        }
    }

    private void ApplyTokenStatus(JsonObject data)
    {
        TokenStatus = data["status"]?.GetValue<string>() ?? "";
        TokenRecords = JsonHelpers.ObjectList(data["records"]).Select(TokenRecord.From).OfType<TokenRecord>().ToList();
        // 空字符串按「无生效记录」处理：后端的 null 与 "" 语义一致
        var active = data["active_token_id"]?.GetValue<string>();
        ActiveTokenId = string.IsNullOrEmpty(active) ? null : active;
        CachedTokenIds = JsonHelpers.StringList(data["cached_token_ids"]).ToHashSet(StringComparer.Ordinal);
        if (TokenStatus.Contains("待审核") || TokenStatus.Contains("已提交申请"))
        {
            StartTokenPolling();
        }
    }

    internal void RequestToken(string description) => _ = Task.Run(async () =>
    {
        try
        {
            var resp = await CallAsync("tokens.request", new JsonObject { ["description"] = description });
            Post(() =>
            {
                TokenStatus = resp["status"]?.GetValue<string>() ?? "";
                StartTokenPolling();
            });
        }
        catch (Exception ex)
        {
            Post(() => AppendLog("ERROR", $"tokens.request 失败: {ex.Message}"));
        }
    });

    /// <summary>提交 Token 申请并返回回执文案（模拟页第 5 步就地显示结果，不再弹窗）</summary>
    internal async Task<string> RequestTokenResultAsync(string description)
    {
        try
        {
            var resp = await CallAsync("tokens.request", new JsonObject { ["description"] = description });
            var status = resp["status"]?.GetValue<string>() ?? "已提交申请";
            Post(() =>
            {
                TokenStatus = status;
                StartTokenPolling();
            });
            return status;
        }
        catch (Exception ex)
        {
            return $"申请失败: {ex.Message}";
        }
    }

    /// <summary>删除一条申请记录；成功返回 null，失败返回错误文案供页面弹窗展示</summary>
    internal async Task<string?> DeleteTokenRecordAsync(string tokenId)
    {
        try
        {
            var resp = await CallAsync("tokens.delete", new JsonObject { ["token_id"] = tokenId });
            Post(() => ApplyTokenStatus(resp));
            return null;
        }
        catch (Exception ex)
        {
            return ex.Message;
        }
    }

    /// <summary>
    /// 切换当前使用的 Token；成功返回 null，失败返回错误文案。
    /// 后端切换后会停掉引擎（信号流请求头固定了旧 token），因此顺带刷新引擎状态。
    /// </summary>
    internal async Task<string?> SwitchTokenAsync(string tokenId)
    {
        try
        {
            var resp = await CallAsync("tokens.switch", new JsonObject { ["token_id"] = tokenId });
            Post(() => ApplyTokenStatus(resp));
            await RefreshEngineOnlyAsync();
            return null;
        }
        catch (Exception ex)
        {
            return ex.Message;
        }
    }

    /// <summary>
    /// 启动定时静默更新检查：连接成功后立即探测一次，之后在应用运行期间每小时检查一次。
    /// 失败不打扰用户——顶栏点版本胶囊仍可手动检查。
    /// </summary>
    private void StartPeriodicUpdateCheck()
    {
        if (Interlocked.Exchange(ref _periodicUpdateStarted, 1) == 1)
        {
            // 已有常驻定时循环，重连成功时顺带静默探测一次
            _ = PerformSilentUpdateCheckAsync();
            return;
        }

        _ = Task.Run(async () =>
        {
            // 首次连接成功后立即探测一次
            await PerformSilentUpdateCheckAsync();

            while (!_lifetime.IsCancellationRequested)
            {
                try
                {
                    await Task.Delay(TimeSpan.FromHours(1), _lifetime.Token);
                }
                catch (OperationCanceledException)
                {
                    break;
                }
                await PerformSilentUpdateCheckAsync();
            }
        }, _lifetime.Token);
    }

    /// <summary>
    /// 执行一次静默更新检查。
    /// 仅在未处于更新流程（未发现新版、未下载、未安装）时发起，失败保持静默。
    /// </summary>
    private async Task PerformSilentUpdateCheckAsync()
    {
        if (UpdatePhase is not (UpdatePhase.Idle or UpdatePhase.Latest or UpdatePhase.Failed))
        {
            return;
        }

        try
        {
            var result = await _updateService.CheckAsync(silent: true, _lifetime.Token);
            if (result is UpdateService.CheckResult.Available available)
            {
                Post(() =>
                {
                    if (UpdatePhase is UpdatePhase.Idle or UpdatePhase.Latest or UpdatePhase.Failed)
                    {
                        UpdatePhase = new UpdatePhase.Available(available.Version, available.FullUrl);
                    }
                });
            }
        }
        catch
        {
            // 静默检查失败保持现状：用户点版本胶囊可手动重试
        }
    }

    /// <summary>
    /// 手动检查更新。只查不下载：发现新版本由壳弹确认框，用户确认后才走
    /// <see cref="ConfirmUpdate"/>。
    /// </summary>
    internal void CheckUpdate() => _ = Task.Run(async () =>
    {
        Post(() => UpdatePhase = new UpdatePhase.Checking());
        try
        {
            var result = await _updateService.CheckAsync(silent: false, _lifetime.Token);
            Post(() => UpdatePhase = result switch
            {
                UpdateService.CheckResult.Available a => new UpdatePhase.Available(a.Version, a.FullUrl),
                UpdateService.CheckResult.RateLimited r => new UpdatePhase.RateLimited(r.Message, r.DownloadUrl),
                UpdateService.CheckResult.Latest l => new UpdatePhase.Latest(l.Message),
                UpdateService.CheckResult.None n => new UpdatePhase.Failed(n.Message),
                UpdateService.CheckResult.Error e => new UpdatePhase.Failed(e.Message),
                _ => new UpdatePhase.Failed("未找到可用更新"),
            });
        }
        catch (Exception ex)
        {
            Post(() => UpdatePhase = new UpdatePhase.Failed(ex.Message));
        }
    });

    /// <summary>用户在确认框里点了「更新」：下载并安装重启。</summary>
    internal void ConfirmUpdate()
    {
        if (UpdatePhase is not UpdatePhase.Available available)
        {
            return;
        }
        StartDownload(available.FullUrl, autoApply: true);
    }

    private void StartDownload(string fullUrl, bool autoApply)
    {
        // 立即进入下载态：调用方（顶栏胶囊）据此马上给出反馈
        Post(() =>
        {
            UpdateProgress = -1;
            UpdatePhase = new UpdatePhase.Downloading();
        });
        _ = Task.Run(async () =>
        {
            try
            {
                var staged = await _updateService.DownloadAndStageAsync(
                    fullUrl,
                    fraction => Post(() => UpdateProgress = (int)(fraction * 100)),
                    _lifetime.Token);
                _stagedUpdateDir = staged;
                Post(() =>
                {
                    UpdateProgress = -1;
                    UpdatePhase = new UpdatePhase.Ready("完整更新包");
                });
                if (autoApply)
                {
                    ApplyUpdate();
                }
            }
            catch (Exception ex)
            {
                Post(() =>
                {
                    UpdateProgress = -1;
                    UpdatePhase = new UpdatePhase.Failed(ex.Message);
                });
            }
        });
    }

    /// <summary>
    /// 取消下载：进度与状态回 idle。下载任务用共享的 _lifetime 令牌，
    /// 取消后下次检查会重新开始。
    /// </summary>
    internal void CancelUpdate()
    {
        Post(() =>
        {
            UpdateProgress = -1;
            UpdatePhase = new UpdatePhase.Idle();
        });
    }

    /// <summary>替换安装物、拉起新壳，然后本进程退出。</summary>
    internal void ApplyUpdate() => _ = Task.Run(async () =>
    {
        var staged = _stagedUpdateDir;
        if (staged is null)
        {
            Post(() => UpdatePhase = new UpdatePhase.Failed("找不到已下载的更新包，请重新检查更新"));
            return;
        }
        Post(() => UpdateInstalling = true);
        try
        {
            _updateService.ApplyAndRelaunch(staged);
            // 引导器临时副本已在等待旧壳退出、执行 swap 并拉起新壳；壳延时退出
            Post(() => ConnState = ConnState.Stopped);
            await Task.Delay(1500);
            Post(() => ExitRequested?.Invoke());
        }
        catch (Exception ex)
        {
            // 安装失败（如 Windows 目录被占用）要把原因回给弹窗，
            // 否则用户只看到界面停在「正在安装」
            Post(() =>
            {
                UpdateInstalling = false;
                UpdatePhase = new UpdatePhase.Failed($"安装更新失败：{ex.Message}");
            });
        }
    });

    internal void QuitBackend()
    {
        ConnState = ConnState.Stopped;
        _ = Task.Run(() => RunActionAsync("app.quit"));
    }

    // -------- 基础设施 --------

    /// <summary>切回 UI 线程执行（属性变更与集合更新必须在 UI 线程）。</summary>
    private void Post(Action action)
    {
        if (_dispatcher.HasThreadAccess)
        {
            action();
        }
        else
        {
            _dispatcher.TryEnqueue(() => action());
        }
    }

    /// <summary>
    /// 属性赋值 + 变更通知。约定：所有调用点都必须在 UI 线程——要么本就在 UI
    /// 线程（事件处理、Post 回调内），要么经 <see cref="Post"/> 切回后再赋值。
    /// </summary>
    /// <returns>值确有变化并已发出通知时返回 true；调用方可据此连带刷新派生属性。</returns>
    private bool Set<T>(ref T field, T value, [CallerMemberName] string? propertyName = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value))
        {
            return false;
        }
        field = value;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));
        return true;
    }

    private void OnPropertyChanged([CallerMemberName] string? propertyName = null)
    {
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));
    }

    // ---- 成交来源展示（历史成交表 / 行情明细双击弹窗共用）----

    /// <summary>策略别名：服务器策略目录匹配 id/name/alias 后取 alias，兜底 supertrend → 1003</summary>
    public string StrategyAlias(string key)
    {
        var trimmed = key?.Trim() ?? "";
        if (string.IsNullOrEmpty(trimmed)) return "";
        var matched = ServerStrategies.FirstOrDefault(s =>
            string.Equals(s.Id, trimmed, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(s.Name, trimmed, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(s.Alias, trimmed, StringComparison.OrdinalIgnoreCase));
        if (matched is not null)
        {
            if (!string.IsNullOrEmpty(matched.Alias)) return matched.Alias;
            if (!string.IsNullOrEmpty(matched.Name) && !string.Equals(matched.Name, matched.Id, StringComparison.OrdinalIgnoreCase))
            {
                return matched.Name;
            }
            return matched.Id;
        }
        if (string.Equals(trimmed, "supertrend", StringComparison.OrdinalIgnoreCase)) return "1003";
        return trimmed;
    }

    /// <summary>来源显示：策略｜1003 格式，手动显示为 手动。kind 用于「智能信号」时取该类账户策略</summary>
    public string DisplaySource(string source, string kind)
    {
        var trimmed = source?.Trim() ?? "";
        if (string.IsNullOrEmpty(trimmed) || trimmed is "手动/外部" or "手动") return "手动";
        if (trimmed.StartsWith("策略｜")) return "策略｜" + StrategyAlias(trimmed[3..]);
        if (trimmed.StartsWith("策略|")) return "策略｜" + StrategyAlias(trimmed[3..]);
        if (trimmed.StartsWith("策略 | ")) return "策略｜" + StrategyAlias(trimmed[5..]);
        if (trimmed == "智能信号")
        {
            var acc = Accounts.FirstOrDefault(a => a.Kind == kind);
            if (!string.IsNullOrEmpty(acc?.Strategy)) return $"策略｜{StrategyAlias(acc.Strategy)}";
            var first = ServerStrategies.FirstOrDefault();
            if (!string.IsNullOrEmpty(first?.Alias)) return $"策略｜{first.Alias}";
            if (!string.IsNullOrEmpty(first?.Name)) return $"策略｜{first.Name}";
            return "策略｜智能信号";
        }
        return $"策略｜{StrategyAlias(trimmed)}";
    }
}

/// <summary>JsonNode 读取小工具（协议里的列表字段形态不固定）。</summary>
internal static class JsonHelpers
{
    internal static IReadOnlyList<string> StringList(JsonNode? node)
    {
        if (node is not JsonArray array)
        {
            return [];
        }
        var result = new List<string>();
        foreach (var item in array)
        {
            if (item?.GetValue<string>() is { Length: > 0 } value)
            {
                result.Add(value);
            }
        }
        return result;
    }

    internal static IEnumerable<JsonObject> ObjectList(JsonNode? node) =>
        node is JsonArray array ? array.OfType<JsonObject>() : [];

    /// <summary>可空数值：JSON null（后端把 TqSdk 的 nan 转成了 null）返回 null。</summary>
    internal static double? Double(JsonNode? node) =>
        node is JsonValue value && value.TryGetValue<double>(out var number) ? number : null;

    /// <summary>可空整数：JSON 数字可能是 long 或 double，统一按数值解析。</summary>
    internal static int? Int(JsonNode? node) =>
        Double(node) is { } number ? (int)number : null;
}
