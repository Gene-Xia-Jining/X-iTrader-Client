using XTrader.Shell.Theme;
using System.Text.Json.Nodes;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;
using System.Globalization;
using Windows.ApplicationModel.DataTransfer;
using XTrader.Shell.Core;
using XTrader.Shell.State;

namespace XTrader.Shell.Views;

/// <summary>
/// 模拟交易页：快期模拟账户七步引导卡片（对应 mac 壳的 SimulationView）。
///
/// 已存密码不回传明文：后端只给「是否已设置」和长度，密码框按真实长度
/// 自绘圆点掩码；点眼睛时才通过 accounts.get_password 受控取一次明文。
/// </summary>
public sealed partial class SimulationPage : Page
{

    // -------- 页面公共逻辑（状态 / 宿主窗口 / 主题画刷）--------

    private readonly ThemedPage _theme;

    /// <summary>页面模式：sim=模拟交易页（默认）/ live=实盘交易页（复用同一套行情页）</summary>
    private string _tag = "sim";
    private bool IsLive => _tag == "live";

    private AppState State => _theme.State;
    private MainWindow Host => _theme.Host;
    private Palette Palette => _theme.Palette;

    private SolidColorBrush Brush(Windows.UI.Color color) => _theme.Brush(color);

    private static Windows.UI.Color Hex(uint value) => ThemedPage.Hex(value);

    private static Windows.UI.Color LogLevelColor(string level, bool dark) =>
        ThemedPage.LogLevelColor(level, dark);
    // 引导文案里的外链（与 mac 壳一致）
    private const string UrlMobile = "https://www.shinnytech.com/products/app";
    private const string UrlAppStore = "https://itunes.apple.com/us/app/快期小q/id1187762307?l=zh&ls=1&mt=8";
    private const string UrlWindows = "https://www.shinnytech.com/products/q73";
    private const string UrlRegister = "https://account.shinnytech.com/";

    private string _selectedSymbol = "";
    private string _selectedStrategy = "";
    private readonly List<string> _keptSymbols = [];

    private bool _hasStoredPassword;
    private int _storedPasswordLength;
    private bool _passwordVisible;
    private bool _testing;
    /// <summary>眼睛按钮取回的已存明文：按此值回填时不算用户修改</summary>
    private string _revealedPassword = "";
    /// <summary>上一次从账号回填的值：未被编辑时才跟随 accounts 刷新</summary>
    private string _lastAccountPhone = "";
    /// <summary>第 3 步胶囊文字与颜色的签名：没变就不重建 Content，避免状态事件反复重绘按钮</summary>
    private string _accountCapsuleKey = "";
    private bool _accountHintError;
    private bool _serverTesting;
    /// <summary>第 5 步 Token 申请进行中（按钮置灰防重复点击）</summary>
    private bool _tokenRequesting;
    /// <summary>本次申请的回执；为空时提示行改为跟随后端实时状态</summary>
    private string _tokenMessage = "";
    /// <summary>胶囊文字与颜色的签名：没变就不重建 Content，避免状态事件反复重绘按钮</summary>
    private string _tokenCapsuleKey = "";
    /// <summary>上一次从配置回填的服务器地址：输入框未被编辑时才跟随配置刷新</summary>
    private string _lastConfigServerUrl = "";
    private bool _filling;
    /// <summary>乘数保存请求在途数：此时不从账户回填，避免点加减号后刚设的值被旧值盖掉</summary>
    private int _multiplierSaving;
    /// <summary>乘数保存串行化：连点加减号时保证后发的值最后落库，而不是被先发的响应覆盖</summary>
    private readonly SemaphoreSlim _multiplierSaveLock = new(1, 1);

    /// <summary>品种/策略胶囊的重建签名：数据或选中态变化才重建，避免频繁刷界面</summary>
    private string _symbolKey = "";
    private string _strategyKey = "";

    // -------- 入口弹层：快速开始（原 7 步引导）/ 账户信息 / 统计分析 --------
    // 成交明细不走这里：照 server 做成贴按钮下方弹出的浮层（见 ToggleTradeDetailPanel）

    /// <summary>当前打开的入口弹窗（读写 AppState 的 PagePopupState，切页重建后仍保留）</summary>
    private DialogKind? _activeDialog
    {
        get => State?.PagePopupsFor(_tag).ActiveDialog;
        set
        {
            if (State is not null) State.PagePopupsFor(_tag).ActiveDialog = value;
        }
    }

    /// <summary>页顶入口「⋯」浮层是否展开（读写 AppState 的 PagePopupState，切页重建后仍保留）</summary>
    private bool _entryMoreShown
    {
        get => State?.PagePopupsFor(_tag).EntryMoreShown ?? false;
        set
        {
            if (State is not null) State.PagePopupsFor(_tag).EntryMoreShown = value;
        }
    }

    /// <summary>「账户信息」弹窗的主体：懒建一次，关了再开沿用它自己的数据</summary>
    private AccountInfoView? _recordsView;
    /// <summary>实盘页「快速开始」弹窗的主体（账户卡片列表）：懒建一次</summary>
    private LiveAccountConfigView? _liveConfig;
    /// <summary>「统计分析」弹窗的主体：懒建一次，关了再开沿用它自己的数据</summary>
    private AccountInfoView? _tradesView;
    /// <summary>「当日委托」弹窗的主体：懒建一次，关了再开沿用它自己的数据</summary>
    private AccountInfoView? _ordersView;

    /// <summary>行情区：K 线图与逐笔明细表（控件在构造时建，事件驱动重绘）</summary>
    private KlineChart? _klineChart;
    private TradeDetailTable? _tradeDetail;
    /// <summary>「显示交易」文字开关当前状态（与 K 线图共用 kline.showTradeMarks 偏好）</summary>
    private bool _showTradeOn;

    // -------- 页顶入口行：整行可拖动重排，顺序持久化到 ShellPrefs（对齐 mac 的 EntryBarOrderStore）--------

    /// <summary>入口项键：与 XAML 里的 Tag、mac 壳 EntryBarItem.rawValue 一致</summary>
    private string EntryOrderPrefKey => _tag == "live" ? "live.entryOrder.v3" : "sim.entryOrder.v10";
    // 默认分区：左=成交明细/行情品种/交易策略/账户信息/⋯，中=周期，右=快速开始/全景/重置/显示交易（与 mac 壳默认一致）
    // 0.8.6 起常见问题入口移到顶栏，旧存档里的 faq 由 LoadEntryOrder 的 Where(EntryKeys.Contains) 丢弃；
    // 0.8.25 起历史成交移到「⋯」浮层并更名「统计分析」，旧存档里的 trades 同样被丢弃；
    // v10 新增「strategy」入口项（品种与策略按钮分开）
    private static readonly string[] EntryLeadKeys = ["detail", "symbol", "strategy", "account", "more"];
    private static readonly string[] EntryCenterKeys = ["period"];
    private static readonly string[] EntryTrailingKeys = ["start", "fitAll", "reset", "showTrade"];
    private string[] EntryKeys => [.. EntryLeadKeys, .. EntryCenterKeys, .. EntryTrailingKeys];
    /// <summary>当前入口全局序；配合两个分界决定控件落在哪个区</summary>
    private readonly List<string> _entryOrder = [];
    private int _entryLeadEnd;
    private int _entryCenterEnd;
    /// <summary>拖拽中的入口项键</summary>
    private string? _draggingEntry;
    /// <summary>已挂过 Drop 的控件（SetupEntryDrag 会重复调用，避免重复绑定）</summary>
    private readonly HashSet<FrameworkElement> _dropHandlersAttached = [];
    /// <summary>三区容器的 Drop 只挂一次</summary>
    private bool _zonePanelsDropReady;

    /// <summary>成交详情弹窗（明细表行双击）：同一个 ContentDialog 不能并发 ShowAsync</summary>
    private ContentDialog? _tradeDetailDialog;

    // -------- 行情品种选择弹层（页面内遮罩层，与交易品种弹层同形态）--------

    private readonly Dictionary<SymbolFilter, Button> _klineSymbolFilterButtons = [];
    private SymbolFilter _klineSymbolFilter = SymbolFilter.All;

    // -------- 交易策略弹层（锚定到页顶策略按钮）：可选策略 + 仓位乘数 --------

    /// <summary>策略弹层内容重建签名：策略目录 / 选中态 / 提示 / 主题没变就不重建</summary>
    private string _strategyDialogKey = "";

    // -------- 第 1 步的下载链接弹窗（控件在代码里构建，对应 mac 壳的 downloadLinks）--------

    private TextBlock LinkMobile = null!;
    private TextBlock LinkAppStore = null!;
    private TextBlock LinkWindows = null!;
    /// <summary>标题行与链接之间的分隔线</summary>
    private Microsoft.UI.Xaml.Shapes.Rectangle _downloadDivider = null!;

    // -------- 第 3 步的账号弹窗（控件在代码里构建，对应 mac 壳的 accountEditor）--------

    private ContentDialog? _accountDialog;
    /// <summary>同一个 ContentDialog 不能并发 ShowAsync，重复点击直接忽略</summary>
    private bool _accountDialogOpen;
    private TextBlock PhoneLabel = null!;
    private TextBox PhoneBox = null!;
    private TextBlock PasswordLabel = null!;
    private Border PasswordFrame = null!;
    private StackPanel PasswordMask = null!;
    private PasswordBox PasswordHidden = null!;
    private TextBox PasswordShown = null!;
    private Button EyeButton = null!;
    private TextBlock AccountHint = null!;
    /// <summary>弹窗内的「测试连接」结果：ContentDialog 打开时不能再叠一层对话框，只能就地显示</summary>
    private TextBlock TestHint = null!;
    /// <summary>标题行与表单之间的分隔线</summary>
    private Microsoft.UI.Xaml.Shapes.Rectangle _accountDivider = null!;

    // -------- 第 6 步的品种选择弹层（页面内遮罩层，对应 mac 壳的 symbolPicker）--------

    private WrapPanel SymbolPanel = null!;
    private TextBlock SymbolHint = null!;
    private readonly Dictionary<SymbolFilter, Button> _symbolFilterButtons = [];
    /// <summary>品类过滤器（全部品种 / 国内商品 / 股指 / 国债）：单选</summary>
    private SymbolFilter _symbolFilter = SymbolFilter.All;
    /// <summary>「全部品种」那一档的列表高度：弹窗顶边以它为准，切换过滤器只收缩下边距</summary>
    private double _symbolMaxListHeight;

    // -------- 第 5 步的 Token 申请记录弹窗（已申请过时点胶囊打开）--------

    private ContentDialog? _tokenRecordsDialog;
    /// <summary>同一个 ContentDialog 不能并发 ShowAsync，重复点击直接忽略</summary>
    private bool _tokenRecordsDialogOpen;
    private TextBlock TokenRecordsStatus = null!;
    private TextBlock TokenRecordsEmptyHint = null!;
    private Microsoft.UI.Xaml.Shapes.Rectangle TokenRecordsDivider = null!;
    private StackPanel TokenRecordsPanel = null!;

    public SimulationPage()
    {
        InitializeComponent();
        _showTradeOn = KlineChart.ReadSavedShowTradeMarks();
        _theme = new ThemedPage(this, ApplyPalette, OnStateChanged);
        LoadEntryOrder();   // 只恢复顺序与分界；行情区的周期/全景/重置控件建成后再 ApplyEntryOrder
        ApplyEntryOrder();
        SetupEntryDrag();
        BuildDownloadDialog();
        BuildAccountEditor();
        BuildSymbolDialog();
        BuildTokenRecordsDialog();
        BuildKlineSymbolDialog();
        BuildStrategyDialog();
        // 行情区依赖导航注入的 State，改在 OnNavigatedTo 里由 EnsureMarketArea 延迟构建

        SetupCapsuleHover(DownloadCapsule);
        SetupCapsuleHover(AccountCapsule);
        SetupCapsuleHover(TokenCapsule);
        SetupCapsuleHover(SymbolCapsule);
        // 页顶入口行按钮：无描边，仅悬停淡底（默认模板的 PointerOver 会盖掉主题灰底，这里自己管）
        foreach (var button in new[] { StartEntryButton, KlineSymbolEntryButton, StrategyEntryButton, AccountEntryButton,
                                       EntryMoreButton, TradeDetailRevealButton, ShowTradeToggle })
        {
            SetupEntryButtonHover(button);
        }

        ServerBox.LostFocus += (_, _) => SaveServerIfChanged();
        ServerBox.KeyDown += (_, e) =>
        {
            if (e.Key == Windows.System.VirtualKey.Enter)
            {
                SaveServerIfChanged();
            }
        };
        LotMultiplierBox.LostFocus += (_, _) =>
        {
            LotMultiplierFrame.BorderBrush = Brush(Palette.Hairline);
            SaveMultiplierIfChanged();
        };
        LotMultiplierBox.GotFocus += (_, _) => LotMultiplierFrame.BorderBrush = Brush(Palette.Primary);
        LotMultiplierBox.KeyDown += (_, e) => OnCommitKey(e, SaveMultiplierIfChanged);
        SetupStepButtonHover(LotMultiplierMinus);
        SetupStepButtonHover(LotMultiplierPlus);
        // 页面卸载时只卸掉窗口级点击钩子（根元素在页面生命周期内复用）；
        // 弹窗显隐状态留在 AppState 里，切页回来由 RestorePagePopups 恢复，不能在这里清
        // 窗口尺寸变化后入口行「⋯」按钮位置会变：浮层开着时重新贴边
        EntryMoreOverlay.SizeChanged += (_, _) =>
        {
            if (_entryMoreShown)
            {
                PositionEntryMorePopup();
            }
        };
        Unloaded += (_, _) =>
        {
            UnhookTradeDetailWindowClick();
        };
    }

    /// <summary>加减号按钮的悬停底色：默认模板的 PointerOver 灰底会盖掉主题色，这里自己管。</summary>
    private void SetupStepButtonHover(Button button)
    {
        button.PointerEntered += (_, _) => button.Background = Brush(Palette.SidebarHover);
        button.PointerExited += (_, _) =>
            button.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    // -------- 第 3 步的账号弹窗（手机号 / 密码，输入完成即保存）--------

    /// <summary>
    /// 账号弹窗的控件只在构造时建一次：页面本身不再常驻表单，
    /// 关闭弹窗只是隐藏，再次打开沿用同一批控件和已填内容。
    /// </summary>
    private void BuildAccountEditor()
    {
        PhoneBox = new TextBox { PlaceholderText = "手机号", MinHeight = 36, VerticalAlignment = VerticalAlignment.Center };

        PasswordHidden = new PasswordBox { BorderThickness = new Thickness(0), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), Padding = new Thickness(12, 0, 12, 0), MinHeight = 34 };
        PasswordShown = new TextBox { BorderThickness = new Thickness(0), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), Padding = new Thickness(12, 0, 12, 0), MinHeight = 34, Visibility = Visibility.Collapsed };
        PasswordMask = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2.5, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 12, 0), IsHitTestVisible = false };
        EyeButton = new Button
        {
            Width = 40,
            MinWidth = 40,
            Padding = new Thickness(0),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            CornerRadius = new CornerRadius(0),
        };
        EyeButton.Click += OnEyeClick;

        // 密码框 + 眼睛按钮合成一组，边框与底色统一画在外层
        var passwordInner = new Grid();
        passwordInner.Children.Add(PasswordMask);
        passwordInner.Children.Add(PasswordHidden);
        passwordInner.Children.Add(PasswordShown);
        var passwordGrid = new Grid();
        passwordGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        passwordGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        passwordGrid.Children.Add(passwordInner);
        Grid.SetColumn(EyeButton, 1);
        passwordGrid.Children.Add(EyeButton);
        PasswordFrame = new Border
        {
            CornerRadius = new CornerRadius(8),
            BorderThickness = new Thickness(1),
            MinHeight = 36,
            Child = passwordGrid,
        };

        var phoneRow = new Grid { ColumnSpacing = 8 };
        phoneRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        phoneRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        phoneRow.Children.Add(PhoneLabel = AccountFieldLabel("手机号："));
        Grid.SetColumn(PhoneBox, 1);
        phoneRow.Children.Add(PhoneBox);

        var passwordRow = new Grid { ColumnSpacing = 8 };
        passwordRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        passwordRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        passwordRow.Children.Add(PasswordLabel = AccountFieldLabel("密码："));
        Grid.SetColumn(PasswordFrame, 1);
        passwordRow.Children.Add(PasswordFrame);

        AccountHint = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, Visibility = Visibility.Collapsed };
        // 测试结果落在内容区最下方一行、靠左；系统按钮行（测试连接 / 关闭）在其下方贴右
        TestHint = new TextBlock
        {
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            HorizontalAlignment = HorizontalAlignment.Left,
            Visibility = Visibility.Collapsed,
        };

        var content = new StackPanel { Spacing = 12, Width = 400 };
        // 说明文案在胶囊右侧问号里，弹窗内只放字段；
        // 标题仍由 ContentDialog 绘制，分隔线放在内容顶部即标题行之下
        content.Children.Add(_accountDivider = new Microsoft.UI.Xaml.Shapes.Rectangle { Height = 1 });
        content.Children.Add(phoneRow);
        content.Children.Add(passwordRow);
        content.Children.Add(AccountHint);
        content.Children.Add(TestHint);

        var dialog = new ContentDialog
        {
            Title = "填入快期/天勤用户信息",
            Content = content,
            // 测试连接摆在关闭按钮之前：用 Secondary 占位，关闭仍走 Close
            SecondaryButtonText = "测试连接",
            CloseButtonText = "关闭",
            DefaultButton = ContentDialogButton.Close,
        };
        // 测试连接只跑测试，不关闭弹窗（Secondary 按钮默认会关，需 Cancel）
        dialog.SecondaryButtonClick += async (_, args) =>
        {
            args.Cancel = true;
            await TestAccountAsync();
        };
        // 关闭前输入框可能尚未失焦，显式补一次保存
        dialog.Closing += (_, _) => SaveAccountIfChanged();
        _accountDialog = dialog;

        // 输入完成即保存：回车或失焦都算
        PhoneBox.LostFocus += (_, _) => SaveAccountIfChanged();
        PhoneBox.KeyDown += (_, e) => OnCommitKey(e, SaveAccountIfChanged);
        PasswordHidden.LostFocus += (_, _) => SaveAccountIfChanged();
        PasswordShown.LostFocus += (_, _) => SaveAccountIfChanged();
        PasswordHidden.KeyDown += (_, e) => OnCommitKey(e, SaveAccountIfChanged);
        PasswordShown.KeyDown += (_, e) => OnCommitKey(e, SaveAccountIfChanged);

        PasswordHidden.PasswordChanged += (_, _) => UpdatePasswordMask();
        PasswordShown.TextChanged += (_, _) => UpdatePasswordMask();
        PhoneBox.TextChanged += (_, _) => UpdateAccountEntryLabel();
        PasswordHidden.PasswordChanged += (_, _) => UpdateAccountEntryLabel();
        PasswordShown.TextChanged += (_, _) => UpdateAccountEntryLabel();
        PasswordHidden.GotFocus += (_, _) => PasswordFrame.BorderBrush = Brush(Palette.Primary);
        PasswordHidden.LostFocus += (_, _) => PasswordFrame.BorderBrush = Brush(Palette.Hairline);
        PasswordShown.GotFocus += (_, _) => PasswordFrame.BorderBrush = Brush(Palette.Primary);
        PasswordShown.LostFocus += (_, _) => PasswordFrame.BorderBrush = Brush(Palette.Hairline);
    }

    private static void OnCommitKey(Microsoft.UI.Xaml.Input.KeyRoutedEventArgs e, Action commit)
    {
        if (e.Key == Windows.System.VirtualKey.Enter)
        {
            commit();
        }
    }

    /// <summary>弹窗内字段标签：固定宽度右对齐，让两个输入框左边界对齐</summary>
    private static TextBlock AccountFieldLabel(string text) => new()
    {
        Text = text,
        Width = 62,
        VerticalAlignment = VerticalAlignment.Center,
        TextAlignment = TextAlignment.Right,
    };

    /// <summary>
    /// 第 3 步胶囊文案：手机号与密码都填好后改为「当前用户：手机号」，
    /// 免得必须打开弹窗才知道当前登录的是谁。已存密码时输入框留空，按已设置计算。
    /// 测试连接通过后文字转绿；手机号或密码被改动即回落主题色。
    /// </summary>
    private void UpdateAccountEntryLabel()
    {
        var account = PhoneBox.Text.Trim();
        var hasPassword = CurrentPassword.Length > 0 || _hasStoredPassword;
        var title = account.Length > 0 && hasPassword
            ? $"当前用户：{account}"
            : "填入快期/天勤用户信息";
        // 文字颜色放在 TextBlock 上：Button 模板在悬停/按下时会覆盖 Foreground，
        // 直接给 Button 上色会让绿色在鼠标移上去时消失（与第 5 步胶囊一致）
        var color = AccountVerified ? Palette.Success : Palette.Primary;
        var key = $"{title}|{color}";
        if (key == _accountCapsuleKey)
        {
            return;
        }
        _accountCapsuleKey = key;
        AccountEditorButton.Content = new TextBlock
        {
            Text = title,
            FontSize = 12,
            Foreground = Brush(color),
        };
    }

    /// <summary>
    /// 只有「测试连接」通过的那组手机号 / 密码还在时才算已验证：
    /// 改了任一项胶囊立刻回到主题色，避免把旧验证结果当成本次凭据有效。
    /// </summary>
    private bool AccountVerified =>
        PhoneBox.Text.Trim().Length > 0
        && (CurrentPassword.Length > 0 || _hasStoredPassword)
        && State.VerifiedTqCredentials?.Matches(PhoneBox.Text.Trim(), ComparablePassword) == true;

    /// <summary>
    /// 眼睛按钮取回的已存明文与输入框留空指的是同一份凭据，
    /// 比较前统一成空串，免得只是点了一下眼睛就把绿色消掉。
    /// </summary>
    private string ComparablePassword
    {
        get
        {
            var password = CurrentPassword;
            return password == _revealedPassword ? "" : password;
        }
    }

    private async void OnAccountHelpClick(object sender, RoutedEventArgs e)
    {
        await ShowInfoAsync(
            "填入快期/天勤用户信息",
            "填写快期（天勤）账号的注册手机号与密码，客户端用它登录模拟交易账户。输入完成即自动保存。");
    }

    private async void OnAccountEditorClick(object sender, RoutedEventArgs e)
    {
        var dialog = _accountDialog;
        if (dialog is null || _accountDialogOpen)
        {
            return;
        }
        SetTestHint("", isError: false);
        // XamlRoot 在构造时还拿不到（页面尚未挂到窗口），打开时再补
        dialog.XamlRoot = this.XamlRoot;
        _accountDialogOpen = true;
        try
        {
            await dialog.ShowAsync();
        }
        finally
        {
            _accountDialogOpen = false;
        }
    }

    // -------- 第 6 步的品种入口弹窗（胶囊列表，品种多时弹窗内滚动）--------

    /// <summary>
    /// 品种弹层的控件只在构造时建一次：页面本身不再常驻品种列表，
    /// 关闭弹层只是隐藏，再次打开沿用同一批控件。
    /// 遮罩空白处、标题行「关闭」按钮、Esc 都能关闭；选中品种时自动关闭。
    /// </summary>
    private void BuildSymbolDialog()
    {
        SymbolPanel = new WrapPanel { Spacing = 10 };
        SymbolHint = new TextBlock
        {
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            Visibility = Visibility.Collapsed,
        };

        // 品类过滤器只在构造时建一次，切换只是重排胶囊
        foreach (var filter in SymbolFilters.All)
        {
            var chip = new Button
            {
                FontSize = 12,
                MinHeight = 30,
                Padding = new Thickness(14, 0, 14, 0),
                CornerRadius = new CornerRadius(15),
            };
            chip.Click += (_, _) => SelectSymbolFilter(filter);
            _symbolFilterButtons[filter] = chip;
            SymbolFilterBar.Children.Add(chip);
        }

        SymbolDialogBody.Children.Add(SymbolPanel);
        SymbolDialogBody.Children.Add(SymbolHint);

        // 点卡片外的遮罩空白即关闭：只处理命中的是遮罩本身（点到卡片不算）
        SymbolOverlay.Tapped += (_, args) =>
        {
            if (ReferenceEquals(args.OriginalSource, SymbolOverlay))
            {
                HideSymbolDialog();
            }
        };
        // 窗口可以拖得比弹层小，卡片与列表都跟着可用空间收缩
        SymbolOverlay.SizeChanged += (_, args) =>
        {
            SymbolDialogCard.MaxWidth = Math.Max(args.NewSize.Width - 48, 320);
            // 149 = 上下遮罩边距（48）+ 卡片内边距（40）+ 顶栏（36）+ 分隔线（1）+ 两处间距（24）
            // 上限跟随窗口可用高度（对齐 server），不再额外压 460：窗口够高时卡片能放下更多品种
            SymbolScroll.MaxHeight = Math.Max(args.NewSize.Height - 149, 120);
            UpdateSymbolDialogPlacement();
        };
        // 弹层没有独立窗口，Esc 由遮罩层接管（打开时焦点在「关闭」按钮上，事件冒泡到遮罩）
    }

    /// <summary>单选：点哪颗就只看哪一类，「全部品种」不过滤</summary>
    private void SelectSymbolFilter(SymbolFilter filter)
    {
        _symbolFilter = filter;
        // 过滤条件变了必须重建胶囊，跳过「签名没变」的缓存判断
        _symbolKey = "";
        RenderCapsules();
    }

    /// <summary>
    /// 顶边固定：按「全部品种」那一档的卡片高度居中算出上边距，
    /// 之后切换过滤器卡片从同一条顶边往下收，只有下边距变化。
    /// </summary>
    private void UpdateSymbolDialogPlacement()
    {
        var overlayHeight = SymbolOverlay.ActualHeight;
        if (overlayHeight <= 0)
        {
            return;
        }

        // 101 = 卡片上下内边距（40）+ 顶栏（36）+ 分隔线（1）+ 两处间距（24）
        var listHeight = Math.Min(Math.Max(_symbolMaxListHeight, 31), SymbolScroll.MaxHeight);
        var cardHeight = listHeight + 101;
        var top = Math.Max((overlayHeight - cardHeight) / 2, 24);
        SymbolDialogCard.Margin = new Thickness(0, top, 0, 0);
    }

    /// <summary>
    /// 量出「全部品种」那一档的列表高度：临时按全部品种排一次胶囊、量完再恢复当前过滤器。
    /// 只在打开弹窗时做，保证顶边始终按最高档算，切换过滤器只收缩下边距。
    /// </summary>
    private void RefreshSymbolMaxListHeight()
    {
        var current = _symbolFilter;
        if (current != SymbolFilter.All)
        {
            _symbolFilter = SymbolFilter.All;
            _symbolKey = "";
            RenderCapsules();
        }
        // 卡片刚显示时布局可能还没跑完，强制排一次再量
        SymbolPanel.UpdateLayout();
        var height = SymbolPanel.ActualHeight;
        if (height > 0)
        {
            _symbolMaxListHeight = height;
        }
        if (current != SymbolFilter.All)
        {
            _symbolFilter = current;
            _symbolKey = "";
            RenderCapsules();
        }
        UpdateSymbolDialogPlacement();
    }

    /// <summary>选中态实心主题色，未选中透明描边（与品种胶囊一致）</summary>
    private void UpdateSymbolFilterStyles()
    {
        var all = AllSymbols;
        foreach (var (filter, chip) in _symbolFilterButtons)
        {
            var isOn = _symbolFilter == filter;
            // Content 只在数量变化时重设：每次赋新字符串会让按钮重新测量
            var text = $"{filter.Title()} {SymbolFilters.Count(filter, all)}";
            if ((chip.Content as string) != text)
            {
                chip.Content = text;
            }
            // 选中态与 hover 同款：淡底 + 描边 + 常规字色
            chip.Background = Brush(isOn ? Palette.SidebarHover : Microsoft.UI.Colors.Transparent);
            chip.BorderBrush = Brush(isOn ? Palette.Dim : Palette.Hairline);
            chip.BorderThickness = new Thickness(1);
            chip.Foreground = Brush(Palette.Ink);
            chip.FontWeight = isOn ? FontWeights.SemiBold : FontWeights.Normal;
        }
    }

    private void OnSymbolOverlayKeyDown(object sender, Microsoft.UI.Xaml.Input.KeyRoutedEventArgs e)
    {
        if (e.Key == Windows.System.VirtualKey.Escape)
        {
            HideSymbolDialog();
            e.Handled = true;
        }
    }

    // -------- 行情品种选择弹层（K 线订阅目标；与交易品种弹层同形态）--------

    /// <summary>行情可选品种：服务器品种在前，当前订阅品种不在列表则置于首位</summary>
    private List<string> KlineSymbols
    {
        get
        {
            var symbols = new List<string>();
            if (State is not null)
            {
                if (!State.ServerSymbols.Contains(State.KlineSymbol))
                {
                    symbols.Add(State.KlineSymbol);
                }
                symbols.AddRange(State.ServerSymbols);
            }
            return symbols;
        }
    }

    /// <summary>
    /// 行情品种弹层的控件只在构造时建一次：品类过滤器与遮罩行为（点空白 / Esc 关闭）
    /// 与第 6 步交易品种弹层同一套规则，选中品种即切换 K 线订阅并关闭弹层。
    /// </summary>
    private void BuildKlineSymbolDialog()
    {
        foreach (var filter in SymbolFilters.All)
        {
            var chip = new Button
            {
                FontSize = 12,
                MinHeight = 30,
                Padding = new Thickness(14, 0, 14, 0),
                CornerRadius = new CornerRadius(15),
            };
            var captured = filter;
            chip.Click += (_, _) =>
            {
                _klineSymbolFilter = captured;
                RenderKlineSymbolCapsules();
            };
            _klineSymbolFilterButtons[filter] = chip;
            KlineSymbolFilterBar.Children.Add(chip);
        }

        // 点卡片外的遮罩空白即关闭：只处理命中的是遮罩本身（点到卡片不算）
        KlineSymbolOverlay.Tapped += (_, args) =>
        {
            if (ReferenceEquals(args.OriginalSource, KlineSymbolOverlay))
            {
                HideKlineSymbolDialog();
            }
        };
    }

    private void ShowKlineSymbolDialog()
    {
        RenderKlineSymbolCapsules();
        KlineSymbolOverlay.Visibility = Visibility.Visible;
        PositionKlineSymbolDialog();
        KlineSymbolDialogClose.Focus(FocusState.Programmatic);
    }

    /// <summary>
    /// 把品种弹层锚定到入口行品种按钮下方（对齐 server SymbolPickerOverlay.overlayLayout）：
    /// 横向左边先与按钮左边对齐、右侧放不下时改为右边对齐并钳回视口内；
    /// 竖直优先挂按钮下方，下方装不下整张卡片且上方空间更大时翻到按钮上方。
    /// 卡片高度随胶囊内容收缩（不再固定 480），只有超出可用空间才由列表内滚动。
    /// </summary>
    private void PositionKlineSymbolDialog()
    {
        const double cardWidth = 640;
        const double gap = 8;
        const double margin = 16;
        // 卡片非列表部分的固定高度：上下内边距 40 + 顶栏 36 + 分隔线 1 + 两处间距 24
        const double chromeHeight = 101;
        // 列表区最矮也放一行，避免极端窄窗口下卡片塌掉
        const double minList = 31;

        var transform = KlineSymbolEntryButton.TransformToVisual(KlineSymbolOverlay);
        var button = transform.TransformBounds(
            new Windows.Foundation.Rect(0, 0, KlineSymbolEntryButton.ActualWidth, KlineSymbolEntryButton.ActualHeight));

        var hostSize = KlineSymbolOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            KlineSymbolOverlay.ActualWidth, KlineSymbolOverlay.ActualHeight);

        // 横向：先按左对齐，右侧放不下再改右对齐，最后钳回视口内
        var left = button.Left;
        if (left + cardWidth > hostSize.Width - margin)
        {
            left = button.Right - cardWidth;
        }
        left = Math.Clamp(left, margin, Math.Max(margin, hostSize.Width - cardWidth - margin));

        // 内容高度：先放开 MaxHeight 量一次胶囊列表的自然高度
        KlineSymbolDialogCard.Width = cardWidth;
        KlineSymbolDialogCard.MaxHeight = double.PositiveInfinity;
        KlineSymbolScroll.MaxHeight = double.PositiveInfinity;
        KlineSymbolDialogBody.UpdateLayout();
        var naturalList = Math.Max(KlineSymbolDialogBody.ActualHeight, minList);
        var cardNeeded = naturalList + chromeHeight;

        var belowSpace = hostSize.Height - margin - (button.Bottom + gap);
        var aboveSpace = button.Top - gap - margin;
        var maxListTotal = Math.Max(hostSize.Height - margin * 2 - chromeHeight, minList);

        double top;
        double maxList;
        if (belowSpace < cardNeeded && aboveSpace > belowSpace && aboveSpace >= minList + chromeHeight)
        {
            // 翻到按钮上方：卡片底边贴按钮上缘（顶边由卡片实际高度反推）
            maxList = Math.Max(aboveSpace - chromeHeight, minList);
            maxList = Math.Min(maxList, maxListTotal);
            var listHeight = Math.Min(naturalList, maxList);
            var cardHeight = listHeight + chromeHeight;
            KlineSymbolScroll.MaxHeight = listHeight;
            KlineSymbolDialogCard.MaxHeight = cardHeight;
            top = Math.Max(button.Top - gap - cardHeight, margin);
        }
        else
        {
            // 挂在按钮下方：列表高度 = 按钮以下到视口底部的剩余空间
            maxList = Math.Max(belowSpace - chromeHeight, minList);
            maxList = Math.Min(maxList, maxListTotal);
            var listHeight = Math.Min(naturalList, maxList);
            KlineSymbolScroll.MaxHeight = listHeight;
            KlineSymbolDialogCard.MaxHeight = listHeight + chromeHeight;
            top = Math.Max(button.Bottom + gap, margin);
        }

        KlineSymbolDialogCard.Margin = new Thickness(left, top, 0, 0);
    }

    private void OnKlineSymbolDialogCloseClick(object sender, RoutedEventArgs e) => HideKlineSymbolDialog();

    private void HideKlineSymbolDialog() => KlineSymbolOverlay.Visibility = Visibility.Collapsed;

    // -------- 交易策略弹层：可选策略胶囊 + 仓位乘数 --------

    /// <summary>策略弹层控件只在构造时建一次：点卡片外空白 / Esc 关闭，点胶囊即切换当前账户策略。</summary>
    private void BuildStrategyDialog()
    {
        StrategyOverlay.Tapped += (_, args) =>
        {
            if (ReferenceEquals(args.OriginalSource, StrategyOverlay))
            {
                HideStrategyDialog();
            }
        };
        SetupStepButtonHover(StrategyMultiplierMinus);
        SetupStepButtonHover(StrategyMultiplierPlus);
    }

    private void ShowStrategyDialog()
    {
        HideKlineSymbolDialog();
        HideEntryMorePopup();
        HideTradeDetailPanel();
        RenderStrategyDialogCapsules();
        UpdateStrategyMultiplierDisplay();
        StrategyOverlay.Visibility = Visibility.Visible;
        PositionStrategyDialog();
        StrategyDialogClose.Focus(FocusState.Programmatic);
    }

    private void OnStrategyDialogCloseClick(object sender, RoutedEventArgs e) => HideStrategyDialog();

    private void OnStrategyOverlayKeyDown(object sender, Microsoft.UI.Xaml.Input.KeyRoutedEventArgs e)
    {
        if (e.Key == Windows.System.VirtualKey.Escape)
        {
            HideStrategyDialog();
            e.Handled = true;
        }
    }

    private void HideStrategyDialog() => StrategyOverlay.Visibility = Visibility.Collapsed;

    /// <summary>策略按钮 → 策略弹层（与品种弹层共用锚定规则：贴按钮下方，放不下翻到上方）</summary>
    private void OnStrategyEntryClick(object sender, RoutedEventArgs e)
    {
        HideEntryMorePopup();
        HideTradeDetailPanel();
        if (StrategyOverlay.Visibility == Visibility.Visible)
        {
            HideStrategyDialog();
            return;
        }
        ShowStrategyDialog();
    }

    /// <summary>
    /// 把策略弹层锚定到入口行策略按钮下方（规则同 PositionKlineSymbolDialog）：
    /// 卡片高度随内容收缩，超出可用空间时才让策略列表滚动。
    /// </summary>
    private void PositionStrategyDialog()
    {
        const double cardWidth = 460;
        const double gap = 8;
        const double margin = 16;
        // 卡片非列表部分的固定高度：上下内边距 40 + 顶栏 32 + 两条分隔线 2 + 四段间距 48 + 乘数行 30
        const double chromeHeight = 152;
        const double minList = 31;

        var transform = StrategyEntryButton.TransformToVisual(StrategyOverlay);
        var button = transform.TransformBounds(
            new Windows.Foundation.Rect(0, 0, StrategyEntryButton.ActualWidth, StrategyEntryButton.ActualHeight));
        var hostSize = StrategyOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            StrategyOverlay.ActualWidth, StrategyOverlay.ActualHeight);

        var left = button.Left;
        if (left + cardWidth > hostSize.Width - margin)
        {
            left = button.Right - cardWidth;
        }
        left = Math.Clamp(left, margin, Math.Max(margin, hostSize.Width - cardWidth - margin));

        StrategyDialogCard.Width = cardWidth;
        StrategyDialogCard.MaxHeight = double.PositiveInfinity;
        StrategyScroll.MaxHeight = double.PositiveInfinity;
        StrategyDialogCard.UpdateLayout();
        StrategyDialogBody.UpdateLayout();
        var naturalList = Math.Max(StrategyDialogBody.ActualHeight, minList);
        var cardNeeded = naturalList + chromeHeight;

        var belowSpace = hostSize.Height - margin - (button.Bottom + gap);
        var aboveSpace = button.Top - gap - margin;
        var maxListTotal = Math.Max(hostSize.Height - margin * 2 - chromeHeight, minList);

        double top;
        double maxList;
        if (belowSpace < cardNeeded && aboveSpace > belowSpace && aboveSpace >= minList + chromeHeight)
        {
            maxList = Math.Min(Math.Max(aboveSpace - chromeHeight, minList), maxListTotal);
            var listHeight = Math.Min(naturalList, maxList);
            var cardHeight = listHeight + chromeHeight;
            StrategyScroll.MaxHeight = listHeight;
            StrategyDialogCard.MaxHeight = cardHeight;
            top = Math.Max(button.Top - gap - cardHeight, margin);
        }
        else
        {
            maxList = Math.Min(Math.Max(belowSpace - chromeHeight, minList), maxListTotal);
            var listHeight = Math.Min(naturalList, maxList);
            StrategyScroll.MaxHeight = listHeight;
            StrategyDialogCard.MaxHeight = listHeight + chromeHeight;
            top = Math.Max(button.Bottom + gap, margin);
        }
        StrategyDialogCard.Margin = new Thickness(left, top, 0, 0);
    }

    /// <summary>策略弹层：按当前策略目录与选中态重建胶囊（单选，点选即切换，不关闭弹层）</summary>
    private void RenderStrategyDialogCapsules()
    {
        if (State is null)
        {
            return;
        }
        var strategies = State.ServerStrategies;
        var selected = CurrentStrategyId;
        var hint = StrategyHintText();
        var key = string.Join(",", strategies.Select(s => $"{s.Id}:{s.Name}"))
            + $";{selected};{hint};{Host.IsDark}";
        if (key == _strategyDialogKey)
        {
            return;
        }
        _strategyDialogKey = key;
        StrategyDialogBody.Children.Clear();
        var panel = new WrapPanel { Spacing = 10 };
        foreach (var strategy in strategies)
        {
            var isOn = selected == strategy.Id;
            var capsule = new Button
            {
                Content = strategy.Name,
                FontSize = 12,
                MinHeight = 30,
                Padding = new Thickness(14, 0, 14, 0),
                CornerRadius = new CornerRadius(15),
                Background = Brush(isOn ? Palette.SidebarHover : Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(1),
                BorderBrush = Brush(isOn ? Palette.Dim : Palette.Hairline),
                Foreground = Brush(Palette.Ink),
                FontWeight = isOn ? FontWeights.SemiBold : FontWeights.Normal,
            };
            capsule.PointerEntered += (_, _) =>
            {
                capsule.Background = Brush(Palette.SidebarHover);
                capsule.BorderBrush = Brush(Palette.Dim);
            };
            capsule.PointerExited += (_, _) =>
            {
                capsule.Background = Brush(isOn ? Palette.SidebarHover : Microsoft.UI.Colors.Transparent);
                capsule.BorderBrush = Brush(isOn ? Palette.Dim : Palette.Hairline);
            };
            var capturedId = strategy.Id;
            capsule.Click += (_, _) =>
            {
                ApplyStrategyFromPopup(isOn ? "" : capturedId);
                RefreshStrategyEntryLabel();
                RenderStrategyDialogCapsules();
                PositionStrategyDialog();
            };
            panel.Children.Add(capsule);
        }
        if (strategies.Count > 0)
        {
            StrategyDialogBody.Children.Add(panel);
        }
        if (hint.Length > 0 || strategies.Count == 0)
        {
            StrategyDialogBody.Children.Add(new TextBlock
            {
                Text = hint.Length > 0 ? hint : "尚未获取策略",
                FontSize = 12,
                Foreground = Brush(Palette.Dim),
                TextWrapping = TextWrapping.Wrap,
            });
        }
    }

    /// <summary>策略弹层的乘数显示：当前账户乘数（与第 8 步同源）</summary>
    private void UpdateStrategyMultiplierDisplay()
    {
        StrategyMultiplierValue.Text = CurrentMultiplier.ToString(CultureInfo.InvariantCulture);
        StrategyMultiplierValue.Foreground = Brush(Palette.Ink);
        StrategyMultiplierLabel.Foreground = Brush(Palette.Dim);
        StrategyMultiplierFrame.BorderBrush = Brush(Palette.Hairline);
        StrategyMultiplierFrame.Background = Brush(Palette.InputBg);
        StrategyMultiplierMinus.Foreground = Brush(Palette.Ink);
        StrategyMultiplierPlus.Foreground = Brush(Palette.Ink);
        StrategyMultiplierHint.Foreground = Brush(Palette.Dim);
    }

    private void OnStrategyMultiplierMinusClick(object sender, RoutedEventArgs e)
        => ApplyMultiplierFromPopup(CurrentMultiplier - 1);

    private void OnStrategyMultiplierPlusClick(object sender, RoutedEventArgs e)
        => ApplyMultiplierFromPopup(CurrentMultiplier + 1);

    /// <summary>策略弹层里改乘数：与第 8 步同一份保存逻辑（模拟页写 lotMultiplier + 保存，实盘页写账户）</summary>
    private void ApplyMultiplierFromPopup(int value)
    {
        var mult = Math.Max(1, value);
        if (IsLive)
        {
            var account = CurrentAccount;
            if (account is null) return;
            _ = SaveFieldsAsync(new JsonObject
            {
                ["kind"] = "live",
                ["account_id"] = account.Id,
                ["lot_multiplier"] = mult,
            });
            UpdateStrategyMultiplierDisplay();
            return;
        }
        LotMultiplierBox.Text = mult.ToString(CultureInfo.InvariantCulture);
        SaveMultiplierIfChanged();
        UpdateStrategyMultiplierDisplay();
    }

    /// <summary>按当前品类过滤器重建品种胶囊；选中态实心主题色（与交易品种弹层一致）</summary>
    private void RenderKlineSymbolCapsules()
    {
        var symbols = KlineSymbols;
        foreach (var (filter, chip) in _klineSymbolFilterButtons)
        {
            var isOn = _klineSymbolFilter == filter;
            var text = $"{filter.Title()} {SymbolFilters.Count(filter, symbols)}";
            if ((chip.Content as string) != text)
            {
                chip.Content = text;
            }
            // 选中态与 hover 同款：淡底 + 描边 + 常规字色
            chip.Background = Brush(isOn ? Palette.SidebarHover : Microsoft.UI.Colors.Transparent);
            chip.BorderBrush = Brush(isOn ? Palette.Dim : Palette.Hairline);
            chip.BorderThickness = new Thickness(1);
            chip.Foreground = Brush(Palette.Ink);
            chip.FontWeight = isOn ? FontWeights.SemiBold : FontWeights.Normal;
        }

        KlineSymbolDialogBody.Children.Clear();
        var panel = new WrapPanel { Spacing = 10 };
        foreach (var symbol in symbols.Where(s => _klineSymbolFilter.Matches(s)))
        {
            // 订阅品种可能是主连/实际合约，与裸码列表按品种码归一后比较
            var isOn = State is not null && ChartTool.Variety(State.KlineSymbol) == ChartTool.Variety(symbol);
            var capsule = new Button
            {
                Content = State?.DisplaySymbol(symbol) ?? symbol,
                FontSize = 12,
                MinHeight = 30,
                Padding = new Thickness(14, 0, 14, 0),
                CornerRadius = new CornerRadius(15),
                // 选中态与 hover 态同款：淡底 + 描边 + 常规字色
                Background = Brush(isOn ? Palette.SidebarHover : Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(1),
                BorderBrush = Brush(isOn ? Palette.Dim : Palette.Hairline),
                Foreground = Brush(Palette.Ink),
            };
            capsule.PointerEntered += (_, _) =>
            {
                capsule.Background = Brush(Palette.SidebarHover);
                capsule.BorderBrush = Brush(Palette.Dim);
            };
            capsule.PointerExited += (_, _) =>
            {
                capsule.Background = Brush(isOn ? Palette.SidebarHover : Microsoft.UI.Colors.Transparent);
                capsule.BorderBrush = Brush(isOn ? Palette.Dim : Palette.Hairline);
            };
            var captured = symbol;
            capsule.Click += (_, _) =>
            {
                State?.SetKlineRequest(symbol: captured);
                HideKlineSymbolDialog();
            };
            panel.Children.Add(capsule);
        }
        KlineSymbolDialogBody.Children.Add(panel);
    }

    /// <summary>成交详情弹窗（明细表行双击）：字段与账户信息页「成交明细」一致</summary>
    private async void ShowTradeDetailDialog(TradeRecord trade)
    {
        if (_tradeDetailDialog is not null || this.XamlRoot is null) return;

        var panel = new StackPanel { Spacing = 10, MinWidth = 320 };
        void Row(string label, string value, Windows.UI.Color? color = null, bool bold = false)
            => panel.Children.Add(TradeDetailDialogRow(label, value, color, bold));

        Row("合约代码", trade.Symbol, Palette.Primary, bold: true);
        Row("交易品种", ChartTool.Variety(trade.Symbol));
        Row("买卖方向", trade.DirectionText,
            trade.DirectionText == "买" ? Palette.Danger : trade.DirectionText == "卖" ? Palette.Success : null);
        Row("开平性质", trade.OffsetText);
        Row("成交价格", ChartTool.DetailPrice(trade.Price));
        Row("成交手数", $"{trade.Volume} 手");
        if (trade.OffsetText != "开仓" && trade.RealizedProfit is { } profit)
        {
            Row("平仓盈亏", ChartTool.DetailSigned(profit), profit > 0 ? Palette.Danger : profit < 0 ? Palette.Success : null);
        }
        if (trade.Commission is { } commission)
        {
            Row("手续费", ChartTool.DetailMoney(commission));
        }
        var sourceDisplay = _tradeDetail?.SourceFormatter?.Invoke(trade.Source) ?? trade.Source;
        Row("来源策略", sourceDisplay == "手动" ? "手动下单" : sourceDisplay);
        Row("成交时间", trade.TradeTime);
        if (trade.Id.Length > 0) Row("成交编号", trade.Id);
        if (trade.OrderId.Length > 0) Row("委托编号", trade.OrderId);
        Row("所属账户", "模拟账户");

        var dialog = new ContentDialog
        {
            Title = "成交明细",
            Content = panel,
            CloseButtonText = "关闭",
            XamlRoot = this.XamlRoot,
        };
        _tradeDetailDialog = dialog;
        try
        {
            await dialog.ShowAsync();
        }
        finally
        {
            _tradeDetailDialog = null;
        }
    }

    private Grid TradeDetailDialogRow(string label, string value, Windows.UI.Color? color = null, bool bold = false)
    {
        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(80) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var labelBlock = new TextBlock
        {
            Text = label,
            FontSize = 12,
            Foreground = Brush(Palette.Dim),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var valueBlock = new TextBlock
        {
            Text = value,
            FontSize = 12,
            Foreground = new SolidColorBrush(color ?? Palette.Ink),
            FontWeight = bold ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal,
            TextWrapping = TextWrapping.Wrap,
            VerticalAlignment = VerticalAlignment.Center,
        };
        row.Children.Add(labelBlock);
        Grid.SetColumn(labelBlock, 0);
        row.Children.Add(valueBlock);
        Grid.SetColumn(valueBlock, 1);
        return row;
    }

    private void OnSymbolPickerClick(object sender, RoutedEventArgs e)
    {
        RenderCapsules();
        SymbolOverlay.Visibility = Visibility.Visible;
        // 先按「全部品种」量一遍，顶边据此固定；之后切过滤器只收缩下边距
        RefreshSymbolMaxListHeight();
        SymbolDialogClose.Focus(FocusState.Programmatic);
    }

    private void OnSymbolDialogCloseClick(object sender, RoutedEventArgs e) => HideSymbolDialog();

    private void HideSymbolDialog() => SymbolOverlay.Visibility = Visibility.Collapsed;

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        // 页面模式由导航参数决定（sim / live）：先定 _tag 再恢复入口顺序与构建弹窗
        if (e.Parameter is PageContext ctx && (ctx.Tag == "sim" || ctx.Tag == "live"))
        {
            _tag = ctx.Tag;
        }
        _theme.Attach(e);
        if (State is null)
        {
            return;
        }
        LoadEntryOrder();
        ApplyEntryOrder();
        if (IsLive)
        {
            if (Card.Child is ScrollViewer { Content: StackPanel startPanel })
            {
                startPanel.Children.Clear();
                _liveConfig ??= new LiveAccountConfigView();
                _liveConfig.Refresh(State, Host.IsDark);
                startPanel.Children.Add(_liveConfig);
                // 实盘配置内容少时按内容收缩：ScrollViewer 不再固定 MaxHeight 540 撑满大片空白
                var scroll = (ScrollViewer)Card.Child;
                scroll.MaxHeight = _liveConfig.ActualHeight > 0 ? _liveConfig.ActualHeight + 40 : double.PositiveInfinity;
                scroll.SizeChanged -= SyncLiveScrollHeight;
                scroll.SizeChanged += SyncLiveScrollHeight;
            }
            // 「快速开始」弹窗内容用的是实盘账户卡片（不再读取模拟页表单状态）
            _recordsView = null;
            _tradesView = null;
            _ordersView = null;
        }
        else
        {
            FillFromAccount();
            FillServerUrl();
            // 第 5 步要在胶囊后显示当前审批状态，进页面时拉一次
            State.RefreshTokenStatus();
        }
        // 行情区：进入页面即切换当前品类并订阅 K 线 / 历史成交（事件到达时控件自行重绘）
        EnsureMarketArea();
        State.ActivateKline(_tag);
        // 切页重建后恢复弹窗状态（入口弹窗 / 成交明细浮层 + 筛选），切去另一页再回来仍保持
        RestorePagePopups();
    }

    /// <summary>恢复本页上次的弹窗状态（AppState 的 PagePopupState，按 tag 各自独立）：
    /// 入口弹窗（快速开始 / 账户信息 / 统计分析）与成交明细浮层 + 日期/排序筛选。</summary>
    private void RestorePagePopups()
    {
        if (State is null || _tradeDetail is null) return;
        var popups = State.PagePopupsFor(_tag);
        _tradeDetail.RestoreFilter(
            popups.DetailDateRange, popups.DetailNewestFirst,
            popups.DetailCustomStart, popups.DetailCustomEnd);
        if (popups.ActiveDialog is { } dialog)
        {
            ShowDialog(dialog);
        }
        if (popups.EntryMoreShown)
        {
            ShowEntryMorePopup();
        }
        if (popups.DetailShown)
        {
            ShowTradeDetailPanel();
        }
    }

    /// <summary>把明细表当前过滤状态记入 AppState（切页重建后恢复用）</summary>
    private void SaveDetailFilter()
    {
        if (State is null || _tradeDetail is null) return;
        var popups = State.PagePopupsFor(_tag);
        popups.DetailDateRange = _tradeDetail.DateRange;
        popups.DetailNewestFirst = _tradeDetail.NewestFirst;
        popups.DetailCustomStart = _tradeDetail.CustomStart;
        popups.DetailCustomEnd = _tradeDetail.CustomEnd;
    }

    // -------- 行情区（K 线图 + 成交明细弹窗）--------

    /// <summary>行情区控件在页面首次进入时创建（State 由导航参数注入）</summary>
    private void EnsureMarketArea()
    {
        if (State is null || _klineChart is not null)
        {
            return;
        }
        _klineChart = new KlineChart(State, Host.IsDark);
        KlineChartHost.Child = _klineChart;
        // 周期 / 全景 / 重置由 KlineChart 构建，插进页顶入口行（整行可拖拽，顺序按存档分配）。
        // Tag 与 mac 壳 EntryBarItem.rawValue 一致，随后重排一次并补挂拖拽绑定。
        _klineChart.PeriodItem.Tag = "period";
        _klineChart.FitAllItem.Tag = "fitAll";
        _klineChart.ResetItem.Tag = "reset";
        EntryLeadPanel.Children.Add(_klineChart.PeriodItem);
        EntryLeadPanel.Children.Add(_klineChart.FitAllItem);
        EntryLeadPanel.Children.Add(_klineChart.ResetItem);
        ApplyEntryOrder();
        SetupEntryDrag();
        HookTradeDetailPanel();
        // 周期 / 全景 / 重置的点击处理在 KlineChart 内部：这里补一层冒泡订阅，
        // 点它们时先收起成交明细浮层（与 mac 侧入口按钮互斥收起一致）。
        // 用 AddHandler 带 handledEventsToo，避免 KlineChart 自己标记已处理后收不到。
        foreach (var item in new FrameworkElement[] { _klineChart.PeriodItem, _klineChart.FitAllItem, _klineChart.ResetItem })
        {
            item.AddHandler(UIElement.PointerPressedEvent,
                new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => HideTradeDetailPanel()), true);
        }

        _tradeDetail = new TradeDetailTable(Host.IsDark)
        {
            SourceFormatter = source => State.DisplaySource(source, _tag),
        };
        TradeDetailHost.Child = _tradeDetail;
        // 过滤条（日期/最新在前）挂到表格上方的独立 Host，不属于表格本体
        TradeDetailFilterHost.Child = _tradeDetail.FilterBar;
        // 明细表单击 → K 线图跳到该成交对应的根并高亮；双击 → 成交详情弹窗
        _tradeDetail.RowClicked += (ms, price) => _klineChart?.JumpTo(ms, price);
        _tradeDetail.RowDoubleClicked += ShowTradeDetailDialog;
        // 明细表点空白取消选中 → 图表视口回到跟随最新并清掉跳转焦点
        _tradeDetail.SelectionCleared += () => _klineChart?.ResetView();
        // K 线右键菜单「回到最新」→ 清掉明细表选中（图表视口由 KlineChart 自己重置）
        _klineChart.BackToLatestRequested += () => _tradeDetail?.ClearSelection();
        // 日期/排序过滤变更 → 重绘表格并记入 AppState（切页回来仍保留筛选）
        _tradeDetail.FilterChanged += () =>
        {
            SaveDetailFilter();
            _tradeDetail.Render(State.ActiveTradeHistory, ChartTool.Variety(State.KlineSymbol));
        };
        // 页面级：点表格外空白（K 线区四周）→ 取消明细表选中（照 server 信号页）。
        // K 线有 CapturePointer + PointerPressed/Released（等效 server 的 DragGesture），
        // 明细表行/表内空白各自处理；按命中链排除这两块，只有真正的页面空白才清。
        MarketAreaGrid.Tapped += (_, args) =>
        {
            if (IsInside(args.OriginalSource, _tradeDetail) || IsInside(args.OriginalSource, _klineChart))
            {
                return;
            }
            _tradeDetail?.ClearSelection();
        };

        // K 线事件由 AppState 的 Post 投递到 UI 线程，直接重绘即可
        // 品种中文名由服务器异步下发，随 K 线刷新一并重试
        State.KlinesUpdated += () =>
        {
            _klineChart?.Redraw();
            RefreshKlineSymbolLabel();
        };
        State.PropertyChanged += (_, args) =>
        {
            if (args.PropertyName is nameof(AppState.SimTradeHistory) or nameof(AppState.LiveTradeHistory))
            {
                _tradeDetail?.Render(State.ActiveTradeHistory, ChartTool.Variety(State.KlineSymbol));
                // 浮层开着时成交变化会改变行数：重算卡片高度上限（同步更新已打开表格）
                if (_detailShown)
                {
                    DetailOverlay.UpdateLayout();
                    FitTradeDetailInDetailPanel();
                }
            }
            // 持仓快照变化要重绘本单三角形与开仓价线
            else if (args.PropertyName is nameof(AppState.SimPositions) or nameof(AppState.LivePositions))
            {
                _klineChart?.Redraw();
            }
            // 品种/周期切换即数据换血：视口回跟随最新并清掉旧跳转焦点。
            // 监听有效合约（跟随持仓合约）：用户选的品种不变但持仓合约变了也要重置
            else if (args.PropertyName is nameof(AppState.EffectiveKlineSymbol) or nameof(AppState.KlineDuration))
            {
                RefreshKlineSymbolLabel();
                _klineChart?.ResetView();
                _klineChart?.OnKlineRequestChanged();
            }
            // 冷启动进入页面时连接尚未就绪，OnNavigatedTo 里的订阅会被跳过；
            // 连接建立后补订阅 K 线与历史成交（对齐 mac ChartView）
            else if (args.PropertyName == nameof(AppState.ConnState) && State.ConnState == ConnState.Connected)
            {
                State.ActivateKline(_tag);
            }
            // 策略目录加载完成：还没有模拟账户（新建）且用户尚未选择时，预选默认策略
            else if (args.PropertyName == nameof(AppState.ServerStrategies))
            {
                PreselectDefaultStrategyIfNeeded();
            }
        };
        RefreshKlineSymbolLabel();
        _klineChart.Redraw();
        _tradeDetail.Render(State.ActiveTradeHistory, ChartTool.Variety(State.KlineSymbol));
    }

    /// <summary>命中链上是否落在指定控件内（含控件自身），用于页面级点击排除 K 线/明细表</summary>
    private static bool IsInside(object? source, DependencyObject? target)
    {
        if (target is null) return false;
        while (source is DependencyObject element)
        {
            if (ReferenceEquals(element, target)) return true;
            source = VisualTreeHelper.GetParent(element);
        }
        return false;
    }

    // -------- 页顶入口行品种胶囊文案 --------

    /// <summary>刷新页顶入口行的品种胶囊文案（品种切换、进入页面时调用）。
    /// 跟随持仓合约时显示实际合约（如 SA701）而不是用户选的品种码；
    /// 中文名从 ServerSymbolNames 按品种码查（列表里是裸品种码）。</summary>
    private void RefreshKlineSymbolLabel()
    {
        if (State is null)
        {
            return;
        }
        var effective = State.EffectiveKlineSymbol;
        var variety = ChartTool.Variety(effective);
        var code = AppState.IsConcreteContract(effective)
            ? effective.Split('.').Last()
            : variety;
        if (State.ServerSymbolNames.TryGetValue(effective, out var name) && name.Length > 0)
        {
            KlineSymbolEntryLabel.Text = $"{code} | {name}";
        }
        else if (State.ServerSymbolNames.TryGetValue(variety, out var varietyName) && varietyName.Length > 0)
        {
            KlineSymbolEntryLabel.Text = $"{code} | {varietyName}";
        }
        else
        {
            KlineSymbolEntryLabel.Text = code;
        }
    }

    /// <summary>页顶入口行品种胶囊 → 行情品种选择弹层（与 K 线图共用弹层）</summary>
    private void OnKlineSymbolChipClick(object sender, RoutedEventArgs e)
    {
        HideEntryMorePopup();
        HideTradeDetailPanel();
        HideStrategyDialog();
        ShowKlineSymbolDialog();
    }

    // -------- 页顶入口行策略按钮（与品种按钮分开）--------

    /// <summary>当前页面对应的账户：模拟页取模拟账户；实盘页优先取已启用且已选策略的实盘账户，退回第一个实盘账户</summary>
    private AccountInfo? CurrentAccount
    {
        get
        {
            if (State is null) return null;
            var list = State.Accounts.Where(a => a.Kind == (IsLive ? "live" : "sim")).ToList();
            if (IsLive)
            {
                return list.FirstOrDefault(a => a.Enabled && a.Strategy.Length > 0) ?? list.FirstOrDefault();
            }
            return list.FirstOrDefault();
        }
    }

    /// <summary>当前账户已选策略 id：模拟页以页面内的选择为准（与第 7 步同源），实盘页取账户配置</summary>
    private string CurrentStrategyId => IsLive ? (CurrentAccount?.Strategy ?? "") : _selectedStrategy;

    /// <summary>当前账户策略的展示名：策略目录里有就用目录名，否则退回别名/原值</summary>
    private string CurrentStrategyLabel()
    {
        var key = CurrentStrategyId.Trim();
        if (key.Length == 0) return "";
        var matched = State?.ServerStrategies.FirstOrDefault(s => s.Id == key);
        if (matched is not null) return matched.Name;
        return State?.StrategyAlias(key) ?? key;
    }

    /// <summary>当前账户的仓位乘数（策略弹层里展示与调整，与第 8 步同源）：
    /// 有账户时优先取账户已保存的乘数，账户尚未建立时回落到输入框里的值</summary>
    private int CurrentMultiplier
    {
        get
        {
            var account = CurrentAccount;
            if (account is not null && account.LotMultiplier > 0)
            {
                return Math.Max(1, account.LotMultiplier);
            }
            return IsLive ? 1 : ParseMultiplier(LotMultiplierBox.Text);
        }
    }

    /// <summary>策略按钮文案：只显示当前账户已选策略名，未选时显示占位</summary>
    private void RefreshStrategyEntryLabel()
    {
        if (State is null) return;
        var label = CurrentStrategyLabel();
        StrategyEntryLabel.Text = label.Length > 0 ? label : "选择交易策略";
    }

    /// <summary>策略弹层里选中/取消策略：模拟页走页面内的 _selectedStrategy（与第 7 步同源），
    /// 实盘页直接写当前账户的策略；取消传空串清除</summary>
    private void ApplyStrategyFromPopup(string strategyId)
    {
        if (IsLive)
        {
            var account = CurrentAccount;
            if (account is null) return;
            _ = SaveFieldsAsync(new JsonObject
            {
                ["kind"] = "live",
                ["account_id"] = account.Id,
                ["strategy"] = strategyId,
            });
            return;
        }
        OnStrategyToggled(strategyId, strategyId.Length > 0);
    }

    // -------- 入口弹窗（快速开始 / 账户信息 / 统计分析）--------

    /// <summary>「显示交易」文字开关：点一下切换，写偏好并通知图表按新显隐重绘</summary>
    private void OnShowTradeClick(object sender, RoutedEventArgs e)
    {
        HideTradeDetailPanel();
        _showTradeOn = !_showTradeOn;
        KlineChart.SetTradeMarksVisibility(_showTradeOn);
        RefreshShowTradeLabel();
    }

    /// <summary>「显示交易」文字开关文案（普通文字色，不做开/关着色）</summary>
    private void RefreshShowTradeLabel()
    {
        ShowTradeLabel.Text = _showTradeOn ? "显示交易：开" : "显示交易：关";
        ShowTradeLabel.Foreground = Brush(Palette.Ink);
    }

    private void OnStartDialogClick(object sender, RoutedEventArgs e) => ShowDialog(DialogKind.Start);

    private void OnAccountDialogClick(object sender, RoutedEventArgs e) => ShowDialog(DialogKind.Account);

    // -------- 页顶入口「⋯」浮层：锚定到「⋯」按钮下方，放「统计分析 / 当日委托」 --------

    private void OnEntryMoreClick(object sender, RoutedEventArgs e)
    {
        if (EntryMoreOverlay.Visibility == Visibility.Visible)
        {
            HideEntryMorePopup();
            return;
        }
        ShowEntryMorePopup();
    }

    private void OnEntryMoreScrimTapped(object sender,
        Microsoft.UI.Xaml.Input.TappedRoutedEventArgs e) => HideEntryMorePopup();

    private void ShowEntryMorePopup()
    {
        // 同一时刻只开一个弹层：收起入口弹窗、品种弹层、策略弹层与成交明细浮层
        HideDialog();
        HideSymbolDialog();
        HideKlineSymbolDialog();
        HideStrategyDialog();
        HideTradeDetailPanel();
        RefreshEntryMoreOverlay();
        _entryMoreShown = true;
        EntryMoreOverlay.Visibility = Visibility.Visible;
        PositionEntryMorePopup();
    }

    private void HideEntryMorePopup()
    {
        if (EntryMoreOverlay.Visibility != Visibility.Visible && !_entryMoreShown) return;
        _entryMoreShown = false;
        EntryMoreOverlay.Visibility = Visibility.Collapsed;
        EntryMoreBody.Children.Clear();
    }

    /// <summary>浮层定位：锚定「⋯」胶囊下方 6pt，水平左缘对齐按钮、右侧放不下改右对齐，
    /// 最后钳回视口（与 mac EntryMoreOverlay.popupLayout 同口径）。</summary>
    private void PositionEntryMorePopup()
    {
        const double cardWidth = 200;
        const double gap = 6;
        const double margin = 16;
        var transform = EntryMoreButton.TransformToVisual(EntryMoreOverlay);
        var button = transform.TransformBounds(
            new Windows.Foundation.Rect(0, 0, EntryMoreButton.ActualWidth, EntryMoreButton.ActualHeight));
        var hostSize = EntryMoreOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            EntryMoreOverlay.ActualWidth, EntryMoreOverlay.ActualHeight);

        var left = button.Left;
        if (left + cardWidth > hostSize.Width - margin)
        {
            left = button.Right - cardWidth;
        }
        left = Math.Clamp(left, margin, Math.Max(margin, hostSize.Width - cardWidth - margin));
        var top = button.Bottom + gap;
        EntryMoreCard.Margin = new Thickness(left, top, 0, 0);
    }

    /// <summary>重建「⋯」浮层内容：统计分析 / 当日委托两项（彩色图标 + 文字，悬停浅底）。</summary>
    private void RefreshEntryMoreOverlay()
    {
        var palette = Palette;
        EntryMoreCard.Width = 200;
        EntryMoreCard.Padding = new Thickness(10);
        EntryMoreCard.Background = Brush(palette.Card);
        EntryMoreCard.BorderBrush = Brush(palette.Hairline);
        EntryMoreBody.Children.Clear();
        // 统计分析（原「历史成交」入口，0.8.25 移入浮层并更名）：字形 E9F9 柱状图报表（mac: chart.bar.xaxis）
        EntryMoreBody.Children.Add(EntryMoreMenuRow("统计分析", "\uE9F9", ThemeTokens.IconLog(Host.IsDark),
            () => { HideEntryMorePopup(); ShowDialog(DialogKind.Trades); }));
        EntryMoreBody.Children.Add(EntryMoreMenuRow("当日委托", "\uE8FD", ThemeTokens.IconManual(Host.IsDark),
            () => { HideEntryMorePopup(); ShowDialog(DialogKind.Orders); }));
    }

    /// <summary>「⋯」浮层里的一行菜单项：彩色图标 + 文字，悬停浅底，圆角对齐 mac 的 5pt 高亮块。</summary>
    private Button EntryMoreMenuRow(string title, string glyph, Windows.UI.Color iconColor, Action action)
    {
        var palette = Palette;
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        content.Children.Add(new FontIcon
        {
            Glyph = glyph,
            FontSize = 12,
            Foreground = Brush(iconColor),
            VerticalAlignment = VerticalAlignment.Center,
            Width = 14,
        });
        content.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = 12,
            Foreground = Brush(palette.Ink),
            VerticalAlignment = VerticalAlignment.Center,
        });

        var row = new Button
        {
            Content = content,
            Height = 26,
            Padding = new Thickness(8, 0, 8, 0),
            BorderThickness = new Thickness(0),
            CornerRadius = new CornerRadius(5),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
        };
        row.PointerEntered += (_, _) => row.Background = Brush(palette.SidebarHover);
        row.PointerExited += (_, _) =>
            row.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        row.Click += (_, _) => action();
        return row;
    }

    // -------- 页顶入口行：拖动重排（顺序存 ShellPrefs，重启后保持）--------

    /// <summary>从存档恢复顺序与两个分界；缺项补到尾部、未知项丢弃（与 mac 的 EntryBarItem.sanitized 同规则）。
    /// 未找到存档时播种默认排布并立即落盘。</summary>
    private void LoadEntryOrder()
    {
        var saved = ShellPrefs.Get(EntryOrderPrefKey)?.Split(',', StringSplitOptions.RemoveEmptyEntries) ?? [];
        // 旧档里的 faq（0.8.6 移到顶栏）在这里被 EntryKeys.Contains 过滤掉；
        // 分界要按原序里仍保留的项重算，否则会把被丢弃的项仍算在区间里。
        var parsedLead = int.TryParse(ShellPrefs.Get(EntryOrderPrefKey + ".lead"), out var l)
            ? l
            : EntryLeadKeys.Length;
        var parsedCenter = int.TryParse(ShellPrefs.Get(EntryOrderPrefKey + ".center"), out var c)
            ? c
            : EntryLeadKeys.Length + EntryCenterKeys.Length;
        var keptLead = saved.Take(Math.Max(0, parsedLead)).Count(EntryKeys.Contains);
        var keptCenter = saved.Take(Math.Max(0, parsedCenter)).Count(EntryKeys.Contains);

        var clean = saved.Where(EntryKeys.Contains).Distinct().ToList();
        var seeded = clean.Count == 0;
        if (seeded)
        {
            clean = [.. EntryKeys];
        }
        else
        {
            foreach (var key in EntryKeys)
            {
                if (!clean.Contains(key)) clean.Add(key);
            }
        }
        _entryOrder.Clear();
        _entryOrder.AddRange(clean);

        // 分界按原序里保留下来的项数；播种（无存档）时用默认分界
        var lead = seeded ? EntryLeadKeys.Length : keptLead;
        var center = seeded ? EntryLeadKeys.Length + EntryCenterKeys.Length : keptCenter;
        _entryLeadEnd = Math.Clamp(lead, 0, clean.Count);
        _entryCenterEnd = Math.Clamp(center, _entryLeadEnd, clean.Count);
        if (seeded)
        {
            SaveEntryOrder();
        }
    }

    private void SaveEntryOrder()
    {
        ShellPrefs.Set(EntryOrderPrefKey, string.Join(',', _entryOrder));
        ShellPrefs.Set(EntryOrderPrefKey + ".lead", _entryLeadEnd.ToString(CultureInfo.InvariantCulture));
        ShellPrefs.Set(EntryOrderPrefKey + ".center", _entryCenterEnd.ToString(CultureInfo.InvariantCulture));
    }

    private List<string> ZoneKeys(int from, int to) => _entryOrder.GetRange(from, Math.Max(0, to - from));

    private (int from, int to) ZoneRangeOf(FrameworkElement control)
    {
        var zone = ZoneNameOf(control);
        return zone switch
        {
            "center" => (_entryLeadEnd, _entryCenterEnd),
            "trailing" => (_entryCenterEnd, _entryOrder.Count),
            _ => (0, _entryLeadEnd),
        };
    }

    /// <summary>按当前顺序与分界，把控件分到左 / 中 / 右三个 StackPanel（控件不重建，事件绑定不受影响）</summary>
    private void ApplyEntryOrder()
    {
        var all = new[] { EntryLeadPanel, EntryCenterPanel, EntryTrailingPanel }
            .SelectMany(p => p.Children.OfType<FrameworkElement>())
            .Where(c => c.Tag is string)
            .ToList();
        var byKey = new Dictionary<string, FrameworkElement>();
        foreach (var child in all)
        {
            var key = (string)child.Tag!;
            if (byKey.ContainsKey(key)) continue;
            byKey[key] = child;
            // 先全部摘下，再按目标区顺序插回（同区同容器内 Remove/Insert 也可，但跨区必须换容器）
            foreach (var panel in new[] { EntryLeadPanel, EntryCenterPanel, EntryTrailingPanel })
            {
                if (panel.Children.Contains(child)) panel.Children.Remove(child);
            }
        }

        void Fill(StackPanel panel, int from, int to)
        {
            panel.Children.Clear();
            for (var i = from; i < to; i++)
            {
                if (i < 0 || i >= _entryOrder.Count) break;
                if (byKey.TryGetValue(_entryOrder[i], out var child)) panel.Children.Add(child);
            }
        }
        Fill(EntryLeadPanel, 0, _entryLeadEnd);
        Fill(EntryCenterPanel, _entryLeadEnd, _entryCenterEnd);
        Fill(EntryTrailingPanel, _entryCenterEnd, _entryOrder.Count);
    }

    /// <summary>给三区每个控件（含周期 / 全景 / 重置）挂可拖 / 可落，落位时按区内序插到目标位并持久化。
    /// 可重复调用：行情区建成后把 KlineChart 的控件插进来，再调一次即可补齐拖拽绑定。</summary>
    private void SetupEntryDrag()
    {
        foreach (var control in EntryLeadPanel.Children.OfType<FrameworkElement>()
                     .Concat(EntryCenterPanel.Children.OfType<FrameworkElement>())
                     .Concat(EntryTrailingPanel.Children.OfType<FrameworkElement>()))
        {
            if (control.Tag is not string key || key == "") continue;
            if (!control.AllowDrop)   // 只挂一次
            {
                control.CanDrag = true;
                control.AllowDrop = true;
                control.DragStarting += (_, args) =>
                {
                    _draggingEntry = (string)control.Tag!;
                    args.Data.RequestedOperation = DataPackageOperation.Move;
                    args.Data.SetText(_draggingEntry);
                    control.Opacity = 0.5;
                };
                control.DropCompleted += (_, _) =>
                {
                    // 拖拽取消（Esc）不会走 Drop，这里兜底清掉状态与不透明度
                    _draggingEntry = null;
                    ResetEntryDragVisuals();
                };
            }
            AttachDropHandlers(control);
        }
        // 三区容器本身也可落（拖到区内空白 → 追加到该区末尾）
        if (!_zonePanelsDropReady)
        {
            _zonePanelsDropReady = true;
            foreach (var panel in new[] { EntryLeadPanel, EntryCenterPanel, EntryTrailingPanel })
            {
                panel.AllowDrop = true;
                panel.DragOver += (_, args) =>
                {
                    if (_draggingEntry is not null) args.AcceptedOperation = DataPackageOperation.Move;
                    args.Handled = true;
                };
                panel.Drop += (_, args) =>
                {
                    args.Handled = true;
                    var source = _draggingEntry;
                    _draggingEntry = null;
                    ResetEntryDragVisuals();
                    if (source is null) return;
                    var (from, to) = ZoneRangeOf(panel);
                    MoveEntry(source, ZoneNameOf(panel), ZoneKeys(from, to).Where(k => k != source).Count(), from, to);
                };
            }
        }
    }

    /// <summary>元素所在区：容器本身按引用比对；控件按其父容器判定</summary>
    private string ZoneNameOf(FrameworkElement element)
    {
        var container = element.Parent as FrameworkElement ?? element;
        return ReferenceEquals(container, EntryCenterPanel) ? "center"
            : ReferenceEquals(container, EntryTrailingPanel) ? "trailing"
            : "lead";
    }

    /// <summary>拖到某个控件上：按指针落在该项左/右半决定插到它之前还是之后</summary>
    private void AttachDropHandlers(FrameworkElement control)
    {
        if (control.Tag is not string target || target == "") return;
        if (_dropHandlersAttached.Contains(control)) return;
        _dropHandlersAttached.Add(control);

        control.DragEnter += (_, args) =>
        {
            if (_draggingEntry is not null && _draggingEntry != target)
                args.AcceptedOperation = DataPackageOperation.Move;
        };
        control.DragOver += (_, args) =>
        {
            if (_draggingEntry is not null && _draggingEntry != target)
                args.AcceptedOperation = DataPackageOperation.Move;
            args.Handled = true;
        };
        control.Drop += (_, args) =>
        {
            args.Handled = true;
            var source = _draggingEntry;
            _draggingEntry = null;
            ResetEntryDragVisuals();
            if (source is null || source == target) return;

            var (from, to) = ZoneRangeOf(control);
            var visible = ZoneKeys(from, to).Where(k => k != source).ToList();
            var idx = visible.IndexOf(target);
            if (idx < 0) idx = visible.Count;
            else
            {
                // 指针落在目标右半 → 插到目标之后
                var pos = args.GetPosition(control);
                if (pos.X > control.ActualWidth / 2) idx += 1;
            }
            MoveEntry(source, ZoneNameOf(control), idx, from, to);
        };
    }

    /// <summary>把 source 落到目标区可见序的 visibleIndex（不含自身），更新分界并持久化（与 mac 的 move 同逻辑）</summary>
    private void MoveEntry(string source, string zone, int visibleIndex, int zoneFrom, int zoneTo)
    {
        var anchors = ZoneKeys(zoneFrom, zoneTo).Where(k => k != source).ToList();
        var oldPos = _entryOrder.IndexOf(source);
        if (oldPos < 0) return;
        var next = new List<string>(_entryOrder);
        next.RemoveAt(oldPos);
        var lead = _entryLeadEnd - (oldPos < _entryLeadEnd ? 1 : 0);
        var center = _entryCenterEnd - (oldPos < _entryCenterEnd ? 1 : 0);

        int insertAt;
        if (visibleIndex < anchors.Count && next.IndexOf(anchors[visibleIndex]) is var pos && pos >= 0)
            insertAt = pos;
        else if (anchors.Count > 0 && next.IndexOf(anchors[^1]) is var last && last >= 0)
            insertAt = last + 1;
        else
            insertAt = zone switch { "center" => center, "trailing" => next.Count, _ => lead };

        switch (zone)
        {
            case "lead": lead += 1; center += 1; break;
            case "center": center += 1; break;
        }
        next.Insert(Math.Clamp(insertAt, 0, next.Count), source);

        _entryOrder.Clear();
        _entryOrder.AddRange(next);
        _entryLeadEnd = Math.Clamp(lead, 0, next.Count);
        _entryCenterEnd = Math.Clamp(center, _entryLeadEnd, next.Count);
        SaveEntryOrder();
        ApplyEntryOrder();
    }

    private void ResetEntryDragVisuals()
    {
        foreach (var control in EntryLeadPanel.Children.OfType<FrameworkElement>()
                     .Concat(EntryCenterPanel.Children.OfType<FrameworkElement>())
                     .Concat(EntryTrailingPanel.Children.OfType<FrameworkElement>()))
        {
            control.Opacity = 1.0;
        }
    }

    /// <summary>实盘「快速开始」的 ScrollViewer 高度随账户配置卡片自然高度收缩（封顶 540）</summary>
    private void SyncLiveScrollHeight(object sender, SizeChangedEventArgs e)
    {
        if (sender is ScrollViewer scroll && _liveConfig is not null)
        {
            var natural = _liveConfig.ActualHeight + 40;
            scroll.MaxHeight = natural > 0 ? Math.Min(natural, 540) : 540;
        }
    }

    /// <summary>尚未配置这类账户时的引导文案（模拟页第 3 步 / 实盘页「快速开始」）</summary>
    private string NotConfiguredHint => IsLive
        ? "尚未配置实盘账户，请先在「快速开始」里添加账户"
        : "尚未配置模拟账户，请先在「快速开始」里保存账户";

    private void OnDialogCloseClick(object sender, RoutedEventArgs e) => HideDialog();

    /// <summary>点「成交明细」按钮：贴按钮下方弹出明细浮层（照 server，无遮罩、无标题行）</summary>
    private void OnTradeDetailDialogClick(object sender, RoutedEventArgs e) => ToggleTradeDetailPanel();

    /// <summary>入口弹窗宽度：与 mac 壳 SimulationView.dialogWidth 逐项一致。</summary>
    private static double DialogWidthOf(DialogKind kind) => kind switch
    {
        DialogKind.Start => 780,
        DialogKind.Account => 640,
        DialogKind.Trades or DialogKind.Orders => 860,
        _ => 860,
    };

    /// <summary>「快速开始」弹窗宽度下限（与 mac 壳 startDialogWidth 一致）</summary>
    private const double StartDialogMinWidth = 520;
    /// <summary>「快速开始」弹窗宽度上限（与 mac 壳 startDialogMaxWidth 一致）</summary>
    private const double StartDialogMaxWidth = 780;

    /// <summary>
    /// 「快速开始」弹窗宽高按内容自适应（模拟页）：先放开 ScrollViewer 高度、给内容一个足够大的
    /// 测量宽度量出自然宽（长文本不换行时的自然宽度），据此定卡片宽度；再用卡片内容宽度重新
    /// 量一次自然高（文本在最终宽度下折行的高度），封顶到视口可用高度。实盘账户卡片有自己的
    /// 按内容收缩逻辑，不改。
    /// </summary>
    private void FitStartDialog()
    {
        if (IsLive) return;
        var scroll = Card.Child as ScrollViewer;
        var content = scroll?.Content as FrameworkElement;
        if (scroll is null || content is null) return;

        var host = DialogOverlay.XamlRoot?.Size
            ?? new Windows.Foundation.Size(DialogOverlay.ActualWidth, DialogOverlay.ActualHeight);

        // 第一段：放开高度、给一个远超卡片的测量宽度，量出内容自然宽
        scroll.MaxHeight = double.PositiveInfinity;
        content.Measure(new Windows.Foundation.Size(Math.Max(host.Width, 2000), double.PositiveInfinity));
        var naturalWidth = content.DesiredSize.Width;

        // 卡片宽度 = 内容自然宽 + 两层内边距（Card 20×2 + DialogCard 20×2 = 80），钳在 [下限, 上限] 与视口内
        var maxWidth = Math.Min(StartDialogMaxWidth, host.Width - 48);
        var cardWidth = Math.Clamp(naturalWidth + 80, StartDialogMinWidth, Math.Max(StartDialogMinWidth, maxWidth));
        DialogCard.Width = cardWidth;

        // 第二段：用卡片内容宽度重新量自然高（文本按最终宽度折行），封顶到视口可用高度
        content.Measure(new Windows.Foundation.Size(cardWidth - 80, double.PositiveInfinity));
        var naturalHeight = content.DesiredSize.Height;
        var maxCardHeight = Math.Max(220, host.Height * 0.88);
        DialogCard.MaxHeight = maxCardHeight;
        var allowed = Math.Max(120, maxCardHeight - 70 - 40);
        scroll.MaxHeight = Math.Min(naturalHeight, allowed);
    }

    private void ShowDialog(DialogKind kind)
    {
        // 切弹窗时收起品种 / 策略弹层，避免遮罩叠在记录列表上
        HideSymbolDialog();
        HideKlineSymbolDialog();
        HideStrategyDialog();
        HideEntryMorePopup();
        // 成交明细走独立浮层，开其他入口弹窗时一并收起
        HideTradeDetailPanel();
        _activeDialog = kind;
        DialogTitle.Text = kind switch
        {
            DialogKind.Start => "快速开始",
            DialogKind.Account => "账户信息",
            DialogKind.Trades => "统计分析",
            DialogKind.Orders => "当日委托",
            _ => "",
        };
        // 账户信息弹窗不要标题行：点遮罩空白即可关闭（同 mac 壳）
        var showDialogHeader = kind != DialogKind.Account;
        DialogHeader.Visibility = showDialogHeader ? Visibility.Visible : Visibility.Collapsed;
        DialogDivider.Visibility = showDialogHeader ? Visibility.Visible : Visibility.Collapsed;
        Card.Visibility = kind == DialogKind.Start ? Visibility.Visible : Visibility.Collapsed;
        RecordsScroll.Visibility = kind == DialogKind.Account ? Visibility.Visible : Visibility.Collapsed;
        TradesPanel.Visibility = kind == DialogKind.Trades ? Visibility.Visible : Visibility.Collapsed;
        OrdersScroll.Visibility = kind == DialogKind.Orders ? Visibility.Visible : Visibility.Collapsed;
        // 弹窗宽度逐类型对齐 mac 壳 dialogWidth：快速开始 780、账户信息 640、统计分析 / 当日委托 860。
        // 快速开始随后会按内容自适应（FitStartDialog 覆盖宽度与高度）
        DialogCard.Width = DialogWidthOf(kind);
        // 统计分析（原历史成交）弹窗四边留白统一 32（与底边对称、表格整体往里收），当日委托 24，
        // 账户信息无标题行：四边留白统一 16（与底边留白一致），其余沿用 XAML 的 20
        DialogCard.Padding = kind switch
        {
            DialogKind.Trades => new Thickness(32, 20, 32, 32),
            DialogKind.Orders => new Thickness(24, 20, 24, 24),
            DialogKind.Account => new Thickness(16),
            _ => new Thickness(20),
        };
        DialogOverlay.Visibility = Visibility.Visible;
        PositionDialogCard(kind);
        if (kind == DialogKind.Start)
        {
            FitStartDialog();
        }
        if (kind == DialogKind.Account)
        {
            // 账户信息每次打开都重新取数（TqSdk 只给当日快照）
            EnsureRecordsView();
            _recordsView?.Reload();
            // 高度按内容自适应（无标题行），数据到达后 SizeChanged 会再次量高
            FitAccountDialog();
        }
        else if (kind == DialogKind.Trades)
        {
            EnsureTradesView();
            _tradesView?.Reload();
        }
        else if (kind == DialogKind.Orders)
        {
            EnsureOrdersView();
            _ordersView?.Reload();
        }
        if (showDialogHeader)
        {
            DialogClose.Focus(FocusState.Programmatic);
        }
    }

    /// <summary>点遮罩空白关闭入口弹窗（与 mac 壳 dialogMask 同口径）：卡片内点击不会冒泡命中遮罩本身。</summary>
    private void OnDialogOverlayPointerPressed(object sender,
        Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (ReferenceEquals(e.OriginalSource, DialogOverlay))
        {
            HideDialog();
        }
    }

    /// <summary>
    /// 「账户信息」弹窗高度按内容自适应：量出内容自然高度，封顶到锚定弹窗可用高度；
    /// 超出上限时由 RecordsScroll 表内滚动。无标题行，不需要扣标题行高度。
    /// </summary>
    private void FitAccountDialog()
    {
        if (_activeDialog != DialogKind.Account || _recordsView is null) return;
        var padding = DialogCard.Padding;
        var contentWidth = Math.Max(120, DialogWidthOf(DialogKind.Account) - padding.Left - padding.Right);
        RecordsPanel.Measure(new Windows.Foundation.Size(contentWidth, double.PositiveInfinity));
        var natural = RecordsPanel.DesiredSize.Height;
        var maxCardHeight = DialogCard.MaxHeight;
        if (double.IsInfinity(maxCardHeight) || maxCardHeight <= 0)
        {
            maxCardHeight = 700;
        }
        var allowed = Math.Max(120, maxCardHeight - padding.Top - padding.Bottom);
        RecordsScroll.MaxHeight = Math.Min(natural, allowed);
    }

    // ---- 成交明细浮层（照 server signalTablePanel）----

    /// <summary>浮层是否展开（成交明细不走 DialogKind，独立状态；读写 AppState，切页重建后仍保留）</summary>
    private bool _detailShown
    {
        get => State?.PagePopupsFor(_tag).DetailShown ?? false;
        set
        {
            if (State is not null) State.PagePopupsFor(_tag).DetailShown = value;
        }
    }

    /// <summary>浮层宽度与 mac 壳 tradeDetailPanelWidth 一致：表格 636 + 内边距 12×2</summary>
    private const double DetailPanelWidth = 660;
    /// <summary>浮层与「成交明细」按钮的竖直间距（server signalPanelGap）</summary>
    private const double DetailPanelGap = 8;

    private void HookTradeDetailPanel()
    {
        // 点浮层外空白收起：只处理命中的是捕获层本身（点到卡片不算）
        DetailScrim.Tapped += (_, args) =>
        {
            if (ReferenceEquals(args.OriginalSource, DetailScrim))
            {
                HideTradeDetailPanel();
            }
        };
        // 窗口尺寸变化后按钮位置会变：浮层开着时重新贴边
        DetailOverlay.SizeChanged += (_, _) =>
        {
            if (_detailShown)
            {
                PositionDetailCard();
                FitTradeDetailInDetailPanel();
            }
        };
    }

    /// <summary>
    /// 窗口级「点窗外收起」：浮层挂在页面内，捕获层覆盖不到顶栏 / 入口行空白 / 状态栏；
    /// 在窗口根元素上订阅 PointerPressed（handledEventsToo，避免子控件标记已处理后收不到），
    /// 点击落在卡片与「成交明细」按钮之外就收起浮层。
    /// </summary>
    private void HookTradeDetailWindowClick()
    {
        if (_tradeDetailRootClickHooked) return;
        if (this.XamlRoot?.Content is not UIElement root) return;
        _tradeDetailRootClickHandler ??= OnWindowPointerPressed;
        root.AddHandler(UIElement.PointerPressedEvent, _tradeDetailRootClickHandler, true);
        _tradeDetailRootClickHooked = true;
    }

    private void UnhookTradeDetailWindowClick()
    {
        if (!_tradeDetailRootClickHooked) return;
        if (this.XamlRoot?.Content is UIElement root && _tradeDetailRootClickHandler is not null)
        {
            root.RemoveHandler(UIElement.PointerPressedEvent, _tradeDetailRootClickHandler);
        }
        _tradeDetailRootClickHooked = false;
    }

    private void OnWindowPointerPressed(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (!_detailShown) return;
        // 点在卡片或「成交明细」按钮内不算窗外：卡片里的表格/过滤条/行点击照常处理，
        // 按钮自己 toggle 浮层（否则会先被这里收起、再由按钮重新打开）
        if (IsInside(e.OriginalSource, DetailCard) || IsInside(e.OriginalSource, TradeDetailRevealButton))
        {
            return;
        }
        // 点顶栏导航按钮（模拟 / 实盘）也不算窗外：那是切页，浮层状态要保留（切走再切回弹窗还在）
        if (Host.IsNavItemSource(e.OriginalSource))
        {
            return;
        }
        HideTradeDetailPanel();
    }

    private bool _tradeDetailRootClickHooked;
    private Microsoft.UI.Xaml.Input.PointerEventHandler? _tradeDetailRootClickHandler;

    private void ToggleTradeDetailPanel()
    {
        if (_detailShown)
        {
            HideTradeDetailPanel();
            return;
        }
        ShowTradeDetailPanel();
    }

    /// <summary>打开成交明细浮层（切页恢复与点击按钮共用）：先收起其他弹层再定位显示</summary>
    private void ShowTradeDetailPanel()
    {
        // 同一时刻只开一个弹层：收起入口弹窗、品种 / 策略弹层
        HideDialog();
        HideSymbolDialog();
        HideKlineSymbolDialog();
        HideStrategyDialog();
        HideEntryMorePopup();
        _detailShown = true;
        _tradeDetail?.ClearSelection();
        _tradeDetail?.SetAvailableHeight(double.MaxValue);
        _tradeDetail?.Render(State.ActiveTradeHistory, ChartTool.Variety(State.KlineSymbol));
        DetailOverlay.Visibility = Visibility.Visible;
        DetailOverlay.UpdateLayout();
        PositionDetailCard();
        FitTradeDetailInDetailPanel();
        // 打开浮层时滚到最新一端：行集未变时 Render 内的键不触发重滚，这里显式滚一次
        _tradeDetail?.ScrollToNewest();
        // 窗口级点外收起：顶栏 / 入口行空白 / 状态栏点击也收起浮层
        HookTradeDetailWindowClick();
    }

    private void HideTradeDetailPanel()
    {
        if (!_detailShown) return;
        _detailShown = false;
        DetailOverlay.Visibility = Visibility.Collapsed;
        _tradeDetail?.ClearSelection();
        UnhookTradeDetailWindowClick();
    }

    /// <summary>
    /// 浮层定位：贴着「成交明细」按钮下方 8pt 弹出，水平以按钮中心对齐并钳进窗口内
    /// （按钮被拖到哪就跟到哪，靠左/靠右时自然贴边收住）。
    /// 捕获层顶边同步下移到卡片上沿，避免盖住按钮所在的入口行。
    /// </summary>
    private void PositionDetailCard()
    {
        var hostSize = DetailOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            DetailOverlay.ActualWidth, DetailOverlay.ActualHeight);
        // 卡片宽度跟随表格内容宽（客户端 8 列合计会超过 server 基准 660，
        // 固定宽会把右侧 12 内边距挤没）：取「server 基准」与「表格内容宽 + 内边距 24」的较大者
        var panelWidth = Math.Max(DetailPanelWidth, (_tradeDetail?.ContentWidth ?? 636) + 24);
        DetailCard.Width = panelWidth;
        var transform = TradeDetailRevealButton.TransformToVisual(DetailOverlay);
        var button = transform.TransformBounds(new Windows.Foundation.Rect(
            0, 0, TradeDetailRevealButton.ActualWidth, TradeDetailRevealButton.ActualHeight));
        var left = Math.Clamp(button.Left + button.Width / 2 - panelWidth / 2,
            16, Math.Max(16, hostSize.Width - 24 - panelWidth));
        _detailCardTop = button.Bottom + DetailPanelGap;
        // 捕获层顶边让出入口行，避免挡住「成交明细」按钮本身
        DetailScrim.Margin = new Thickness(0, _detailCardTop, 0, 0);
        DetailCard.Margin = new Thickness(left, _detailCardTop, 0, 0);
    }

    /// <summary>卡片上沿（相对窗口），高度封顶计算要用</summary>
    private double _detailCardTop;

    /// <summary>
    /// 浮层打开时让表格按可用高度封顶：先放到无限高量出自然高度，
    /// 超出「按钮下方到窗口底」可用高度就从表格可用高度里扣掉（表内滚动）。
    /// </summary>
    private void FitTradeDetailInDetailPanel()
    {
        if (_tradeDetail is null) return;
        _tradeDetail.SetAvailableHeight(double.MaxValue);
        DetailOverlay.UpdateLayout();

        var hostHeight = DetailOverlay.XamlRoot?.Size.Height ?? 0;
        if (hostHeight <= 0) hostHeight = DetailOverlay.ActualHeight + _detailCardTop;
        // 可用高度 = 窗口高 − 卡片顶边 − 页底留白 16 − 卡片内边距 12×2
        var allowed = Math.Max(200, hostHeight - _detailCardTop - 16 - 24);
        var natural = DetailCard.ActualHeight;
        var tableNatural = _tradeDetail.ActualHeight;
        if (natural > allowed && tableNatural > 0)
        {
            var overhead = natural - tableNatural;
            _tradeDetail.SetAvailableHeight(Math.Max(0, allowed - overhead));
        }
        DetailCard.MaxHeight = allowed + 24;
    }

    /// <summary>
    /// 入口弹窗卡片定位：账户信息锚定到入口按钮下方（窗口矮时收缩卡片高度，
    /// 不把顶边上推到按钮上方），快速开始 / 统计分析内容高且宽，维持水平居中靠上。
    /// 与 mac 壳 anchoredDialogLayout 同口径。
    /// </summary>
    private void PositionDialogCard(DialogKind kind)
    {
        var anchorButton = kind switch
        {
            DialogKind.Account => AccountEntryButton,
            // 当日委托从入口行「⋯」浮层进入，弹窗也锚定到「⋯」按钮下方
            DialogKind.Orders => EntryMoreButton,
            _ => null,
        };
        if (anchorButton is null)
        {
            DialogCard.HorizontalAlignment = HorizontalAlignment.Center;
            DialogCard.Margin = new Thickness(0, 24, 0, 24);
            DialogCard.MaxHeight = double.PositiveInfinity;
            return;
        }

        const double gap = 8;
        const double margin = 16;
        const double minCardHeight = 220;
        // 宽度与 ShowDialog 给卡片设的值一致，否则锚定会按旧宽度算左边界
        var cardWidth = DialogWidthOf(kind);
        // 账户信息内容较高，上限 700（对齐 mac anchoredDialogLayout.accountCardMaxHeight）
        var maxCardHeight = 700;

        var transform = anchorButton.TransformToVisual(DialogOverlay);
        var button = transform.TransformBounds(
            new Windows.Foundation.Rect(0, 0, anchorButton.ActualWidth, anchorButton.ActualHeight));
        var hostSize = DialogOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            DialogOverlay.ActualWidth, DialogOverlay.ActualHeight);

        // 左缘先与按钮左缘对齐，右侧放不下再改右对齐，最后钳回视口内
        var left = button.Left;
        if (left + cardWidth > hostSize.Width - margin)
        {
            left = button.Right - cardWidth;
        }
        left = Math.Clamp(left, margin, Math.Max(margin, hostSize.Width - cardWidth - margin));

        // 顶边贴按钮下方；窗口矮到连最小高度都放不下时上收，保证卡片整块留在视口内
        var top = Math.Min(button.Bottom + gap,
            Math.Max(margin, hostSize.Height - minCardHeight - margin));
        var maxHeight = Math.Clamp(hostSize.Height - top - margin, minCardHeight, maxCardHeight);
        DialogCard.HorizontalAlignment = HorizontalAlignment.Left;
        DialogCard.Margin = new Thickness(left, top, 0, 0);
        DialogCard.MaxHeight = maxHeight;
    }

    private void HideDialog()
    {
        _activeDialog = null;
        DialogOverlay.Visibility = Visibility.Collapsed;
    }

    /// <summary>「账户信息」弹窗的主体在第一次打开时创建</summary>
    private void EnsureRecordsView()
    {
        if (_recordsView is not null)
        {
            return;
        }
        _recordsView = new AccountInfoView(_tag, NotConfiguredHint, AccountInfoMode.Info);
        RecordsPanel.Children.Add(_recordsView);
        // 账户信息数据到达 / 变化后内容高度会变：重新按内容量高、封顶到锚定高度
        _recordsView.SizeChanged += (_, _) =>
        {
            if (_activeDialog == DialogKind.Account)
            {
                FitAccountDialog();
            }
        };
        if (State is not null)
        {
            _recordsView.Refresh(State, Host.IsDark);
        }
    }

    /// <summary>「统计分析」弹窗的主体在第一次打开时创建</summary>
    private void EnsureTradesView()
    {
        if (_tradesView is not null)
        {
            return;
        }
        _tradesView = new AccountInfoView(_tag, NotConfiguredHint, AccountInfoMode.Trades);
        TradesPanel.Children.Add(_tradesView);
        if (State is not null)
        {
            _tradesView.Refresh(State, Host.IsDark);
        }
    }

    /// <summary>「当日委托」弹窗的主体在第一次打开时创建</summary>
    private void EnsureOrdersView()
    {
        if (_ordersView is not null)
        {
            return;
        }
        _ordersView = new AccountInfoView(_tag, NotConfiguredHint, AccountInfoMode.Orders);
        OrdersPanel.Children.Add(_ordersView);
        if (State is not null)
        {
            _ordersView.Refresh(State, Host.IsDark);
        }
    }

    private void SetupCapsuleHover(Border capsule)
    {
        capsule.PointerEntered += (_, _) =>
        {
            capsule.Background = Brush(Palette.SidebarHover);
            capsule.BorderBrush = Brush(Palette.Dim);
        };
        capsule.PointerExited += (_, _) =>
        {
            capsule.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
            capsule.BorderBrush = Brush(Palette.Hairline);
        };
    }

    /// <summary>页顶入口行按钮悬停淡底（无描边，同 mac 入口胶囊）</summary>
    private void SetupEntryButtonHover(Button button)
    {
        button.PointerEntered += (_, _) => button.Background = Brush(Palette.SidebarHover);
        button.PointerExited += (_, _) =>
            button.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    private void ApplyPalette()
    {
        // 先切主题再上色：RequestedTheme 会重算模板资源，后设颜色才不会被覆盖
        this.RequestedTheme = Host.IsDark ? ElementTheme.Dark : ElementTheme.Light;

        // 页顶入口胶囊：无描边（只有悬停淡底，同 mac）
        foreach (var button in new[] { StartEntryButton, KlineSymbolEntryButton, StrategyEntryButton, AccountEntryButton, EntryMoreButton, TradeDetailRevealButton, ShowTradeToggle })
        {
            button.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
            button.BorderThickness = new Thickness(0);
            button.Foreground = Brush(Palette.Ink);
        }
        // 入口胶囊彩色图标：与 mac 壳 EntryBarItem.tint 同一组辨识色（深浅两档）
        StartEntryIcon.Foreground = Brush(ThemeTokens.IconSim(Host.IsDark));
        KlineSymbolEntryIcon.Foreground = Brush(ThemeTokens.IconDashboard(Host.IsDark));
        StrategyEntryIcon.Foreground = Brush(ThemeTokens.IconManual(Host.IsDark));
        AccountEntryIcon.Foreground = Brush(ThemeTokens.IconLive(Host.IsDark));
        // 「⋯」只有图标，配色对齐顶栏「⋯」（dim 中性色）
        EntryMoreIcon.Foreground = Brush(Palette.Dim);
        ShowTradeIcon.Foreground = Brush(ThemeTokens.IconManual(Host.IsDark));
        TradeDetailRevealIcon.Foreground = Brush(ThemeTokens.IconDesign(Host.IsDark));
        // 胶囊内的文字显式上色：Content 换成自绘 StackPanel 后不再从 Button.Foreground 继承
        foreach (var label in new[] { StartEntryLabel, AccountEntryLabel,
                                     KlineSymbolEntryLabel, StrategyEntryLabel, TradeDetailRevealLabel })
        {
            label.Foreground = Brush(Palette.Ink);
        }
        // 显示交易：文字开关文案与开/关配色随主题刷新
        RefreshShowTradeLabel();

        // 入口弹窗卡片：外观随主题
        DialogCard.Background = Brush(Palette.Card);
        DialogCard.BorderBrush = Brush(Palette.Hairline);
        DialogTitle.Foreground = Brush(Palette.Ink);
        DialogClose.Foreground = Brush(Palette.Primary);
        DialogClose.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        DialogClose.BorderBrush = Brush(Palette.Hairline);
        DialogDivider.Fill = Brush(Palette.Divider);

        // 页顶入口「⋯」浮层卡片：与成交明细浮层同一套卡片外观
        EntryMoreCard.Background = Brush(Palette.Card);
        EntryMoreCard.BorderBrush = Brush(Palette.Hairline);
        if (EntryMoreOverlay.Visibility == Visibility.Visible)
        {
            RefreshEntryMoreOverlay();
        }

        // 成交明细浮层卡片：与入口弹窗同一套卡片外观（照 server signalTablePanel）
        DetailCard.Background = Brush(Palette.Card);
        DetailCard.BorderBrush = Brush(Palette.Hairline);

        Card.Background = Brush(Palette.Card);
        Card.BorderBrush = Brush(Palette.Hairline);

        foreach (var text in new[] { Intro, Step1, Step2, Step3, Step4, Step5, Step6, Step7, Step8 })
        {
            text.Foreground = Brush(Palette.Ink);
            text.FontSize = 12;
        }
        // 步进框：外描边单色，加减号与数字同色（聚焦时才变主题蓝）
        LotMultiplierFrame.BorderBrush = Brush(Palette.Hairline);
        LotMultiplierFrame.Background = Brush(Palette.InputBg);
        LotMultiplierMinus.Foreground = Brush(Palette.Ink);
        LotMultiplierPlus.Foreground = Brush(Palette.Ink);
        LotMultiplierMinus.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        LotMultiplierPlus.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        // 问号按钮的悬停底与描边随主题
        SymbolHelpButton.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        ServerHelpButton.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        TokenHelpButton.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);

        // 第 1 步与第 3 步的入口胶囊：外描边单色，内部文字按钮透明、只有主题蓝文字
        DownloadCapsule.BorderBrush = Brush(Palette.Hairline);
        DownloadButton.Foreground = Brush(Palette.Primary);
        AccountCapsule.BorderBrush = Brush(Palette.Hairline);
        // 兜底给 Button 一个前景色；实际文字色由 UpdateAccountEntryLabel 重建的 TextBlock 决定
        AccountEditorButton.Foreground = Brush(Palette.Primary);
        AccountHelpButton.Foreground = Brush(Palette.Primary);
        AccountHelpButton.BorderBrush = Brush(Palette.Hairline);
        SymbolCapsule.BorderBrush = Brush(Palette.Hairline);
        SymbolPickerButton.Foreground = Brush(Palette.Primary);
        SymbolHelpButton.Foreground = Brush(Palette.Primary);
        SymbolHelpButton.BorderBrush = Brush(Palette.Hairline);
        TokenCapsule.BorderBrush = Brush(Palette.Hairline);
        // 兜底给 Button 一个前景色；实际文字色由 UpdateTokenHint 重建的 TextBlock 决定
        TokenRequestButton.Foreground = Brush(Palette.Primary);
        TokenHelpButton.Foreground = Brush(Palette.Primary);
        TokenHelpButton.BorderBrush = Brush(Palette.Hairline);

        SymbolHint.Foreground = Brush(Palette.Dim);
        StrategyHint.Foreground = Brush(Palette.Dim);
        UpdateAccountHint();

        foreach (var label in new[] { PhoneLabel, PasswordLabel })
        {
            label.Foreground = Brush(Palette.Ink);
            label.FontSize = 12;
        }
        PhoneBox.Background = Brush(Palette.InputBg);
        PhoneBox.BorderBrush = Brush(Palette.Hairline);
        PhoneBox.Foreground = Brush(Palette.Ink);
        LotMultiplierBox.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        LotMultiplierBox.Foreground = Brush(Palette.Ink);
        LotMultiplierHint.Foreground = Brush(Palette.Dim);
        ServerBox.Background = Brush(Palette.InputBg);
        ServerBox.BorderBrush = Brush(Palette.Hairline);
        PasswordFrame.Background = Brush(Palette.InputBg);
        PasswordFrame.BorderBrush = Brush(Palette.Hairline);
        TestHint.Foreground = Brush(Palette.Dim);
        // 弹窗在独立的 popup 根下，不继承页面根的主题，需要单独指定
        if (_accountDialog is not null)
        {
            _accountDialog.RequestedTheme = Host.IsDark ? ElementTheme.Dark : ElementTheme.Light;
        }
        if (_downloadDialog is not null)
        {
            _downloadDialog.RequestedTheme = Host.IsDark ? ElementTheme.Dark : ElementTheme.Light;
        }
        if (_tokenRecordsDialog is not null)
        {
            _tokenRecordsDialog.RequestedTheme = Host.IsDark ? ElementTheme.Dark : ElementTheme.Light;
        }
        // 下载 / 账号弹窗标题行下的分隔线（控件在构造时建好，这里只刷颜色）
        _downloadDivider.Fill = Brush(Palette.Divider);
        _accountDivider.Fill = Brush(Palette.Divider);

        // 品种弹层画在页面内（不是 ContentDialog），直接按 Palette 上色
        SymbolDialogCard.Background = Brush(Palette.Card);
        SymbolDialogCard.BorderBrush = Brush(Palette.Hairline);
        SymbolDialogClose.Foreground = Brush(Palette.Primary);
        SymbolDialogClose.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        SymbolDialogClose.BorderBrush = Brush(Palette.Hairline);
        SymbolDialogDivider.Fill = Brush(Palette.Divider);

        // 行情品种弹层与交易品种弹层同一套配色
        KlineSymbolDialogCard.Background = Brush(Palette.Card);
        KlineSymbolDialogCard.BorderBrush = Brush(Palette.Hairline);
        KlineSymbolDialogClose.Foreground = Brush(Palette.Primary);
        KlineSymbolDialogClose.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        KlineSymbolDialogClose.BorderBrush = Brush(Palette.Hairline);
        KlineSymbolDialogDivider.Fill = Brush(Palette.Divider);

        // 交易策略弹层：与品种弹层同一套卡片外观
        StrategyDialogCard.Background = Brush(Palette.Card);
        StrategyDialogCard.BorderBrush = Brush(Palette.Hairline);
        StrategyDialogTitle.Foreground = Brush(Palette.Dim);
        StrategyDialogClose.Foreground = Brush(Palette.Primary);
        StrategyDialogClose.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        StrategyDialogClose.BorderBrush = Brush(Palette.Hairline);
        StrategyDialogDividerTop.Fill = Brush(Palette.Divider);
        StrategyDialogDividerBottom.Fill = Brush(Palette.Divider);
        _strategyDialogKey = "";
        UpdateStrategyMultiplierDisplay();

        foreach (var help in new[] { SymbolHelpButton, ServerHelpButton, TokenHelpButton })
        {
            help.Foreground = Brush(Palette.Primary);
            help.BorderBrush = Brush(Palette.Hairline);
            help.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        }

        BuildLinks();
        BuildDownloadLinks();
        UpdateEyeButton();
        UpdatePasswordMask();
        // 主题切换后语义色也跟着换：清掉签名强制重建胶囊文字
        _tokenCapsuleKey = "";
        UpdateTokenHint();
        // 第 3 步胶囊的绿/蓝同样随主题走，需要按新配色重建一次
        _accountCapsuleKey = "";
        UpdateAccountEntryLabel();

        // 配色变化后胶囊需要重绘
        _symbolKey = "";
        _strategyKey = "";
        RenderCapsules();

        if (_recordsView is not null && State is not null)
        {
            _recordsView.Refresh(State, Host.IsDark);
        }
        if (_tradesView is not null && State is not null)
        {
            _tradesView.Refresh(State, Host.IsDark);
        }
        if (_ordersView is not null && State is not null)
        {
            _ordersView.Refresh(State, Host.IsDark);
        }
        _liveConfig?.Refresh(State, Host.IsDark);
        // 行情区（K 线 + 成交明细弹窗）：配色随主题切换，Refresh 内部已重绘/重渲染
        _klineChart?.Refresh(Host.IsDark);
        _tradeDetail?.Refresh(Host.IsDark);
    }

    private void OnStateChanged()
    {
        // 策略按钮文案含当前账户已选策略：账户/策略变化时跟着刷新
        RefreshStrategyEntryLabel();
        // 策略弹层开着时同步策略区与乘数（策略加载完成或账户策略变化）
        if (StrategyOverlay.Visibility == Visibility.Visible && State is not null)
        {
            RenderStrategyDialogCapsules();
            UpdateStrategyMultiplierDisplay();
            PositionStrategyDialog();
        }
        if (IsLive)
        {
            // 实盘页没有模拟表单；只刷新实盘账户配置卡片与弹窗视图
            _liveConfig?.Refresh(State, Host.IsDark);
            if (_recordsView is not null && State is not null)
            {
                _recordsView.Refresh(State, Host.IsDark);
            }
            if (_tradesView is not null && State is not null)
            {
                _tradesView.Refresh(State, Host.IsDark);
            }
            if (_ordersView is not null && State is not null)
            {
                _ordersView.Refresh(State, Host.IsDark);
            }
            return;
        }
        FillFromAccount();
        FillServerUrl();
        RefreshTransientState();
        // 账户配置变化会改变记录 tab 的提示文案（如刚保存了模拟账户）
        if (_recordsView is not null && State is not null)
        {
            _recordsView.Refresh(State, Host.IsDark);
        }
        if (_tradesView is not null && State is not null)
        {
            _tradesView.Refresh(State, Host.IsDark);
        }
        if (_ordersView is not null && State is not null)
        {
            _ordersView.Refresh(State, Host.IsDark);
        }
        _liveConfig?.Refresh(State, Host.IsDark);
    }

    /// <summary>
    /// 只刷新会随网络请求变化的瞬时状态（品种/策略加载、测试连接按钮），
    /// 不动表单字段——请求返回时的状态广播不该把用户正在输入的内容冲掉。
    /// </summary>
    private void RefreshTransientState()
    {
        RenderCapsules();
        RefreshStrategyEntryLabel();
        SymbolHint.Text = SymbolHintText();
        SymbolHint.Visibility = SymbolHint.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        StrategyHint.Text = StrategyHintText();
        StrategyHint.Visibility = StrategyHint.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        UpdateTokenHint();
        // 验证结果存在 AppState 里，测试连接返回后要跟着刷一次胶囊颜色
        UpdateAccountEntryLabel();
        if (_accountDialog is not null)
        {
            _accountDialog.SecondaryButtonText = _testing ? "测试中..." : "测试连接";
            _accountDialog.IsSecondaryButtonEnabled = !_testing;
        }
        ServerTestButton.Content = _serverTesting ? "测试中..." : "测试连接";
        ServerTestButton.IsEnabled = !_serverTesting;
    }

    // -------- 账户（手机号 / 密码，输入完成即保存）--------

    /// <summary>第 3 步自动保存的结果提示：成功绿 / 失败红，空文案不显示</summary>
    private void UpdateAccountHint()
    {
        AccountHint.Visibility = AccountHint.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        AccountHint.Foreground = Brush(_accountHintError ? Hex(0xE3342F) : Hex(0x34C759));
    }

    private void SetAccountHint(string message, bool isError)
    {
        _accountHintError = isError;
        AccountHint.Text = message;
        UpdateAccountHint();
    }

    /// <summary>
    /// 输入完成即保存（回车或失焦）：手机号/密码任一有变化就提交。
    /// 信息还不完整时静默跳过（不打断输入），失败才在行下方提示。
    /// </summary>
    private void SaveAccountIfChanged()
    {
        var account = PhoneBox.Text.Trim();
        if (PhoneBox.Text != account)
        {
            PhoneBox.Text = account;
        }
        if (account.Length == 0)
        {
            SetAccountHint("", isError: false);
            return;
        }

        // 眼睛按钮取回的已存明文不算用户修改，避免失焦时把同一密码再提交一遍
        var password = CurrentPassword;
        if (password == _revealedPassword)
        {
            password = "";
        }
        var isNew = !State.Accounts.Any(a => a.Kind == "sim");
        // 新账户必须设置密码；已存且已有密码的账户留空沿用旧密码（后端约定）
        if (password.Length == 0 && (isNew || !_hasStoredPassword))
        {
            SetAccountHint("", isError: false);
            return;
        }

        var sim = State.Accounts.FirstOrDefault(a => a.Kind == "sim");
        var lotMult = ParseMultiplier(LotMultiplierBox.Text.Length == 0 ? "1" : LotMultiplierBox.Text);
        var multChanged = (sim?.LotMultiplier ?? 0) != lotMult;
        if (sim is not null && sim.TqAccount == account && password.Length == 0 && !multChanged)
        {
            SetAccountHint("", isError: false);
            return;
        }

        var parameters = new JsonObject
        {
            ["kind"] = "sim",
            ["label"] = "模拟账户",
            ["tq_account"] = account,
            ["lot_multiplier"] = Math.Max(0, lotMult),
        };
        if (sim is not null)
        {
            parameters["account_id"] = sim.Id;
        }
        if (password.Length > 0)
        {
            parameters["tq_password"] = password;
        }
        // 账户尚未建立时品种/策略只在本地选中，随首次保存一起提交
        var symbols = AllSymbols;
        if (symbols.Count > 0 && _selectedSymbol.Length > 0)
        {
            parameters["symbols"] = ToJsonArray([_selectedSymbol]);
        }
        if (_selectedStrategy.Length > 0)
        {
            parameters["strategy"] = _selectedStrategy;
        }

        _ = SaveAccountFieldsAsync(parameters, password);
    }

    private async Task SaveAccountFieldsAsync(JsonObject parameters, string newPassword)
    {
        var error = await State.SaveAccountAsync(parameters);
        if (error is not null)
        {
            SetAccountHint(error, isError: true);
            return;
        }
        if (newPassword.Length > 0)
        {
            // 保存成功后清空输入框、改为掩码显示，长度用刚提交的值
            PasswordHidden.Password = "";
            PasswordShown.Text = "";
            _revealedPassword = "";
            _hasStoredPassword = true;
            _storedPasswordLength = newPassword.Length;
            _passwordVisible = false;
            PasswordHidden.Visibility = Visibility.Visible;
            PasswordShown.Visibility = Visibility.Collapsed;
            UpdateEyeButton();
            UpdatePasswordMask();
            // 输入框已清空、改为沿用已存密码：落库的是刚验证过的那份就继续保持绿色
            State.SettleVerifiedTqCredentials(newPassword, PhoneBox.Text.Trim());
        }
        SetAccountHint("已保存", isError: false);
        UpdateAccountEntryLabel();
    }

    // -------- 服务器地址（与设置页共用同一份配置）--------

    /// <summary>用配置回填服务器地址；输入框已被编辑（与上次回填值不同）时不覆盖</summary>
    private void FillServerUrl()
    {
        var current = State.Config.ServerUrl;
        if (ServerBox.Text.Length == 0 || ServerBox.Text == _lastConfigServerUrl)
        {
            ServerBox.Text = current;
        }
        _lastConfigServerUrl = current;
    }

    /// <summary>
    /// 输入完成即保存（回车或失焦）：与当前生效地址相同则不提交，空值视为放弃修改。
    /// </summary>
    private void SaveServerIfChanged()
    {
        var url = ServerBox.Text.Trim();
        if (url.Length == 0)
        {
            // 空值不落库，回退到仍在生效的地址
            ServerBox.Text = State.Config.ServerUrl;
            _lastConfigServerUrl = ServerBox.Text;
            return;
        }
        if (ServerBox.Text != url)
        {
            ServerBox.Text = url;
        }
        // 与上次回填/提交的值相同则不重复提交
        if (url == _lastConfigServerUrl)
        {
            return;
        }
        // 记为「已回填值」，避免 config_changed 回填把刚保存的地址又覆盖掉
        _lastConfigServerUrl = url;
        // 只提交服务器地址，代理与自动更新沿用设置页里的现有值（后端按未提供字段保留）
        State.SaveConfig(url, null);
    }

    private async void OnTestServerClick(object sender, RoutedEventArgs e)
    {
        var url = ServerBox.Text.Trim();
        if (url.Length == 0)
        {
            await ShowInfoAsync("输入错误", "服务器地址不能为空");
            return;
        }
        _serverTesting = true;
        RefreshTransientState();
        var message = await State.TestServerAsync(url);
        _serverTesting = false;
        RefreshTransientState();
        await ShowInfoAsync("测试连接", message);
    }

    private async void OnServerHelpClick(object sender, RoutedEventArgs e)
    {
        await ShowInfoAsync(
            "服务器地址",
            "这是 iTrader 智能交易服务器的地址，与顶栏「服务器状态」弹窗是同一份配置，输入完成（回车或点到别处）即时保存生效。");
    }

    // -------- 第 8 步：仓位乘数 --------

    private void OnLotMultiplierMinusClick(object sender, RoutedEventArgs e) => StepMultiplier(-1);

    private void OnLotMultiplierPlusClick(object sender, RoutedEventArgs e) => StepMultiplier(1);

    /// <summary>步进一格：下限 1（仓位管理不可关闭），不设上限；改完立即保存。</summary>
    private void StepMultiplier(int delta)
    {
        // 空框按默认值 1 起算，与失焦时的规范化保持一致
        var current = ParseMultiplier(LotMultiplierBox.Text);
        var next = Math.Max(1, current + delta);
        if (next == current && LotMultiplierBox.Text.Trim() == next.ToString())
        {
            return;
        }
        LotMultiplierBox.Text = next.ToString();
        SaveMultiplierIfChanged();
    }

    /// <summary>
    /// 解析输入框里的乘数：留空按默认值 1（新账户的初始值），
    /// 非数字或小于 1 按 1 回落（仓位管理不可关闭），避免脏值被写进账户。
    /// </summary>
    private static int ParseMultiplier(string? text)
    {
        var trimmed = (text ?? "").Trim();
        if (trimmed.Length == 0)
        {
            return 1;
        }
        return int.TryParse(trimmed, out var value) ? Math.Max(1, value) : 1;
    }

    private async void OnLotMultiplierHelpClick(object sender, RoutedEventArgs e)
    {
        await ShowInfoAsync(
            "仓位乘数",
            "仓位乘数决定实际下单手数：实际手数 = 单位数 × 乘数，单位数初始为 1，乘数最小为 1。\n\n"
            + "每平一单结算一次：单位数怎么变由服务器按所选交易策略绑定的仓位管理策略决定"
            + "（如「盈利加仓」累计盈利回到 1 个单位、累计亏损时本单赚加一个单位；「亏损加仓」反之），"
            + "客户端开仓前把自身情况传给服务器换回手数。\n\n"
            + "乘数在保存后对之后的新信号生效，不影响已持有的仓位。");
    }

    /// <summary>乘数改值即保存（加减号 / 回车 / 失焦）：只提交 lot_multiplier，其余字段沿用已有值。</summary>
    private async void SaveMultiplierIfChanged()
    {
        NormalizeMultiplierText();
        _multiplierSaving++;
        // 连点加减号会连发多次保存：排队发送，保证最后落库的是框里的最新值
        await _multiplierSaveLock.WaitAsync();
        try
        {
            var sim = State.Accounts.FirstOrDefault(a => a.Kind == "sim");
            if (sim is null)
            {
                // 账户尚未建立：值留在输入框里，随第 3 步首次保存一并提交
                HideLotMultiplierHint();
                return;
            }
            var mult = ParseMultiplier(LotMultiplierBox.Text);
            if (sim.LotMultiplier == mult)
            {
                HideLotMultiplierHint();
                return;
            }

            var parameters = new JsonObject
            {
                ["kind"] = "sim",
                ["account_id"] = sim.Id,
                ["lot_multiplier"] = mult,
            };
            var error = await State.SaveAccountAsync(parameters);
            if (error is null)
            {
                ShowLotMultiplierHint("已保存", isError: false);
            }
            else
            {
                ShowLotMultiplierHint(error, isError: true);
            }
        }
        finally
        {
            _multiplierSaveLock.Release();
            _multiplierSaving--;
        }
    }

    /// <summary>规范化输入框内容并回显：去空白、空串回到默认值 1、负数/非法回落 0。</summary>
    private void NormalizeMultiplierText()
    {
        var display = ParseMultiplier(LotMultiplierBox.Text).ToString();
        if (LotMultiplierBox.Text != display)
        {
            LotMultiplierBox.Text = display;
        }
    }

    private void ShowLotMultiplierHint(string message, bool isError)
    {
        LotMultiplierHint.Text = message;
        LotMultiplierHint.Foreground = isError ? Brush(Palette.Danger) : Brush(Palette.Success);
        LotMultiplierHint.Visibility = Visibility.Visible;
    }

    private void HideLotMultiplierHint()
    {
        LotMultiplierHint.Visibility = Visibility.Collapsed;
    }

    // -------- Token（未申请时直接提交；已申请过则查看申请记录）--------

    /// <summary>第 5 步胶囊的三种状态：可直接申请 / 已提交待审核 / 已有生效 Token</summary>
    private enum TokenCapsuleState
    {
        NotApplied,
        Pending,
        Active,
    }

    /// <summary>
    /// 已提交未审核、或已有有效 Token 时，胶囊文字改为「Token 管理」并用语义色，
    /// 点击改为弹出申请记录——此时再点「申请」只会重复提交同一用途的申请。
    /// </summary>
    private TokenCapsuleState CurrentTokenState()
    {
        var status = State.TokenStatus;
        // 后端只在本地确实持有凭据时才报「已通过…已加密保存」；
        // 「已通过，但服务器未返回 token」还没拿到，继续按可申请对待
        if (status.Contains("已通过") && !status.Contains("未返回"))
        {
            return TokenCapsuleState.Active;
        }
        // 旧数据可能没有 token_id，凭据本身仍在，按有效处理
        if (State.ActiveTokenId is not null)
        {
            return TokenCapsuleState.Active;
        }
        // 待审核的两种文案：「待审核」「已提交申请，等待服务器审核」
        if (status.Contains("审核"))
        {
            return TokenCapsuleState.Pending;
        }
        // 刚申请完、后端还未推送记录时，靠记录列表兜底
        if (State.TokenRecords.FirstOrDefault()?.Status == "pending")
        {
            return TokenCapsuleState.Pending;
        }
        return TokenCapsuleState.NotApplied;
    }

    private async void OnTokenHelpClick(object sender, RoutedEventArgs e)
    {
        await ShowInfoAsync(
            "申请 Token",
            "客户端连接服务器需要有效的 Token。点「申请 Token」直接向服务器提交申请，"
            + "等待审批通过后客户端会自动领取并保存；已提交或已通过后，点「Token 管理」查看申请记录。");
    }

    private async void OnTokenRequestClick(object sender, RoutedEventArgs e)
    {
        if (_tokenRequesting)
        {
            return;
        }
        // 已申请过就不再重复提交，改为查看进度
        if (CurrentTokenState() != TokenCapsuleState.NotApplied)
        {
            await ShowTokenRecordsAsync();
            return;
        }
        _tokenRequesting = true;
        _tokenMessage = "";
        RefreshTransientState();
        try
        {
            // 走与后端 Token 申请相同的入口：说明留默认值
            _tokenMessage = await State.RequestTokenResultAsync("iTrader 智能交易系统");
        }
        finally
        {
            _tokenRequesting = false;
            RefreshTransientState();
        }
    }

    /// <summary>
    /// 胶囊后的提示：只显示失败回执与「已拒绝」这类异常状态。
    /// 待审核 / 已通过已由胶囊文字与颜色表达，不再占一行重复说明。
    /// </summary>
    private string TokenHintText()
    {
        if (_tokenMessage.Contains("失败"))
        {
            return _tokenMessage;
        }
        var status = State.TokenStatus;
        if (status.Contains("审核") || status.Contains("已通过"))
        {
            return "";
        }
        if (status.Length == 0 || status == "未申请")
        {
            return "";
        }
        return _tokenMessage.Length > 0 ? _tokenMessage : status;
    }

    private void UpdateTokenHint()
    {
        var text = TokenHintText();
        TokenHint.Text = text;
        TokenHint.Visibility = text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        TokenHint.Foreground = Brush(
            text.Contains("失败") || text.Contains("拒绝") || text.Contains("错误")
                ? Hex(0xE3342F)
                : text.Contains("已通过") ? Hex(0x34C759) : Palette.Dim);

        var state = CurrentTokenState();
        var title = _tokenRequesting
            ? "申请中..."
            : state == TokenCapsuleState.NotApplied ? "申请 Token" : "Token 管理";
        // 文字颜色放在 TextBlock 上：Button 模板在悬停/按下时会把 Foreground 换成
        // 默认资源色，直接给 Button 上色会让黄/绿在鼠标移上去时消失
        var capsuleColor = _tokenRequesting
            ? Palette.Primary
            : state switch
            {
                TokenCapsuleState.Pending => Palette.Warning,
                TokenCapsuleState.Active => Palette.Success,
                _ => Palette.Primary,
            };
        // 状态事件很频繁，文案与颜色没变时不重建 Content，避免按钮反复重绘
        var capsuleKey = $"{title}|{capsuleColor}";
        if (capsuleKey != _tokenCapsuleKey)
        {
            _tokenCapsuleKey = capsuleKey;
            TokenRequestButton.Content = new TextBlock
            {
                Text = title,
                FontSize = 12,
                Foreground = Brush(capsuleColor),
            };
        }
        // 申请中虽不重复提交，但也没必要弹记录，直接置灰防误触
        TokenRequestButton.IsEnabled = !_tokenRequesting;
        // 只有弹窗开着时才需要重建记录列表（审批状态变化时同步刷新）
        if (_tokenRecordsDialogOpen)
        {
            RenderTokenRecords();
        }
    }

    /// <summary>Token 申请记录弹窗：只读展示进度，申请入口在步骤 5 的胶囊上。</summary>
    private void BuildTokenRecordsDialog()
    {
        TokenRecordsStatus = new TextBlock
        {
            FontSize = 12,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap,
        };
        TokenRecordsEmptyHint = new TextBlock
        {
            Text = "暂无申请记录",
            FontSize = 12,
            Visibility = Visibility.Collapsed,
        };
        TokenRecordsPanel = new StackPanel { Spacing = 0 };
        TokenRecordsDivider = new Microsoft.UI.Xaml.Shapes.Rectangle { Height = 1 };

        var content = new StackPanel { Spacing = 12, Width = 460 };
        // 标题行自己画在内容顶部：只有这样才能把「刷新状态」「关闭」和标题放进同一行
        content.Children.Add(BuildTokenRecordsTitleRow());
        content.Children.Add(TokenRecordsStatus);
        content.Children.Add(TokenRecordsDivider);
        content.Children.Add(TokenRecordsEmptyHint);
        // 记录多时弹窗内滚动，避免窗口被撑高
        content.Children.Add(new ScrollViewer { Content = TokenRecordsPanel, MaxHeight = 320 });

        // 不再用 ContentDialog 的 Title / CloseButtonText，系统按钮行会另起一行
        _tokenRecordsDialog = new ContentDialog { Content = content };
    }

    /// <summary>
    /// 标题行：标题靠左，「刷新状态」「关闭」靠右（与 mac 壳同布局），
    /// 因此不再使用 ContentDialog 自带的底部按钮行。
    /// </summary>
    private Grid BuildTokenRecordsTitleRow()
    {
        var title = new TextBlock
        {
            Text = "Token 申请记录",
            FontSize = 16,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
        };

        var actions = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var refresh = new Button
        {
            Content = "刷新状态",
            FontSize = 12,
            MinHeight = 32,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(8),
        };
        refresh.Click += (_, _) => State.RefreshTokenStatus();
        var close = new Button
        {
            Content = "关闭",
            FontSize = 12,
            MinHeight = 32,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(8),
        };
        // 按钮不再在底部，关闭只能走这里
        close.Click += (_, _) => _tokenRecordsDialog?.Hide();
        actions.Children.Add(refresh);
        actions.Children.Add(close);

        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.Children.Add(title);
        Grid.SetColumn(actions, 1);
        row.Children.Add(actions);
        return row;
    }

    private async Task ShowTokenRecordsAsync()
    {
        var dialog = _tokenRecordsDialog;
        if (dialog is null || _tokenRecordsDialogOpen)
        {
            return;
        }
        // 打开时开启轮询并拉一次最新审批状态，记录随状态事件刷新
        State.StartTokenPolling();
        RenderTokenRecords();
        dialog.XamlRoot = this.XamlRoot;
        _tokenRecordsDialogOpen = true;
        try
        {
            await dialog.ShowAsync();
        }
        finally
        {
            _tokenRecordsDialogOpen = false;
            State.StopTokenPolling();
        }
    }

    /// <summary>记录行：编号 + 说明/时间 + 状态（与 Token 页同口径，这里只读）</summary>
    private void RenderTokenRecords()
    {
        if (_tokenRecordsDialog is null)
        {
            return;
        }
        TokenRecordsStatus.Text = State.TokenStatus.Length == 0 ? "未申请" : State.TokenStatus;
        TokenRecordsStatus.Foreground = Brush(TokenStatusColor(State.TokenStatus));
        TokenRecordsDivider.Fill = Brush(Palette.Divider);

        var records = State.TokenRecords;
        TokenRecordsEmptyHint.Foreground = Brush(Palette.Dim);
        TokenRecordsEmptyHint.Visibility = records.Count > 0 ? Visibility.Collapsed : Visibility.Visible;
        TokenRecordsPanel.Children.Clear();
        for (var i = 0; i < records.Count; i++)
        {
            if (i > 0)
            {
                TokenRecordsPanel.Children.Add(new Microsoft.UI.Xaml.Shapes.Rectangle
                {
                    Height = 1,
                    Fill = Brush(Palette.Divider),
                });
            }
            // 记录按申请时间倒序（最新在前），正序编号才是「历史第几笔」
            TokenRecordsPanel.Children.Add(BuildTokenRecordRow(records.Count - i, records[i]));
        }
    }

    private Grid BuildTokenRecordRow(int index, TokenRecord record)
    {
        var grid = new Grid { ColumnSpacing = 12, Padding = new Thickness(0, 10, 0, 10) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var number = new TextBlock
        {
            Text = index.ToString(),
            FontSize = 12,
            Foreground = Brush(Palette.Dim),
            TextAlignment = TextAlignment.Right,
        };
        grid.Children.Add(number);

        var detail = new StackPanel { Spacing = 4 };
        detail.Children.Add(new TextBlock
        {
            Text = record.Description.Length == 0 ? "（无说明）" : record.Description,
            FontSize = 12,
            Foreground = Brush(Palette.Ink),
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
        });
        detail.Children.Add(new TextBlock
        {
            Text = "申请 " + (record.CreatedAt?.ToString("yyyy-MM-dd HH:mm") ?? "—")
                + (record.ExpiresAt is { } expires ? "，过期 " + expires.ToString("yyyy-MM-dd HH:mm") : ""),
            FontSize = 12,
            Foreground = Brush(Palette.Dim),
        });
        Grid.SetColumn(detail, 1);
        grid.Children.Add(detail);

        var status = new TextBlock
        {
            Text = record.StatusText,
            FontSize = 12,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = Brush(record.Status switch
            {
                "approved" => Palette.Success,
                "rejected" => Palette.Danger,
                _ => Palette.Warning,
            }),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(status, 2);
        grid.Children.Add(status);
        return grid;
    }

    /// <summary>状态文案语义色（已通过绿 / 失败红 / 其余黄），与 Token 页一致</summary>
    private Windows.UI.Color TokenStatusColor(string status)
    {
        if (status.Length == 0 || status == "未申请") return Palette.Warning;
        if (status.Contains("已通过")) return Palette.Success;
        if (status.Contains("失败") || status.Contains("错误")) return Palette.Danger;
        return Palette.Warning;
    }

    // -------- 引导文案与外链 --------

    private void BuildLinks()
    {
        Intro.Text = "在开始实盘交易之前，您应该通过 1-3 个月的模拟交易建立信心。\n\n我们支持快期的模拟交易，您需要：";
        // 官网链接跟在正文后面，不单独占一行；正文继承 Step2 的主题色与 15px 字号
        SetTextWithLink(Step2, "2，在快期客户端或天勤官网注册：", UrlRegister);
    }

    // -------- 步骤 1 的下载入口弹窗（手机端 / App Store / Windows 三个链接）--------

    private ContentDialog? _downloadDialog;
    /// <summary>同一个 ContentDialog 不能并发 ShowAsync，重复点击直接忽略</summary>
    private bool _downloadDialogOpen;

    /// <summary>
    /// 弹窗内容只在构造时建一次：标题 + 三行链接（配色随主题，链接文字在打开时重建）
    /// </summary>
    private void BuildDownloadDialog()
    {
        // ContentDialog 自身宽度有上限，App Store 那行链接较长，允许换行而不是被裁掉
        LinkMobile = new TextBlock { IsTextSelectionEnabled = true, FontSize = 12, TextWrapping = TextWrapping.Wrap };
        LinkAppStore = new TextBlock { IsTextSelectionEnabled = true, FontSize = 12, TextWrapping = TextWrapping.Wrap };
        LinkWindows = new TextBlock { IsTextSelectionEnabled = true, FontSize = 12, TextWrapping = TextWrapping.Wrap };

        var links = new StackPanel { Spacing = 6 };
        links.Children.Add(LinkMobile);
        links.Children.Add(LinkAppStore);
        links.Children.Add(LinkWindows);

        var content = new StackPanel { Spacing = 12 };
        // 标题行自己画在内容顶部，才能把「关闭」和标题放进同一行（同 Token 申请记录弹窗）
        content.Children.Add(BuildDownloadTitleRow());
        content.Children.Add(_downloadDivider = new Microsoft.UI.Xaml.Shapes.Rectangle { Height = 1 });
        content.Children.Add(links);

        // 不再用 ContentDialog 的 Title / CloseButtonText，系统按钮行会另起一行
        _downloadDialog = new ContentDialog { Content = content };
    }

    /// <summary>标题行：标题靠左，「关闭」靠右（与 mac 壳同布局）</summary>
    private Grid BuildDownloadTitleRow()
    {
        var title = new TextBlock
        {
            Text = "下载快期客户端",
            FontSize = 16,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var close = new Button
        {
            Content = "关闭",
            FontSize = 12,
            MinHeight = 32,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(8),
            HorizontalAlignment = HorizontalAlignment.Right,
        };
        // 标题行是自绘的，没有系统底部按钮行，关闭只能走这里
        close.Click += (_, _) => _downloadDialog?.Hide();

        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.Children.Add(title);
        Grid.SetColumn(close, 1);
        row.Children.Add(close);
        return row;
    }

    private async void OnDownloadClick(object sender, RoutedEventArgs e)
    {
        var dialog = _downloadDialog;
        if (dialog is null || _downloadDialogOpen)
        {
            return;
        }
        // XamlRoot 在构造时还拿不到（页面尚未挂到窗口），打开时再补
        dialog.XamlRoot = this.XamlRoot;
        _downloadDialogOpen = true;
        try
        {
            await dialog.ShowAsync();
        }
        finally
        {
            _downloadDialogOpen = false;
        }
    }

    /// <summary>下载弹窗里的三行链接：构建时与主题切换时各重建一次</summary>
    private void BuildDownloadLinks()
    {
        if (_downloadDialog is null)
        {
            return;
        }
        SetLink(LinkMobile, "手机端：", UrlMobile);
        // App Store 是手机端 iOS 渠道的子项，保留 Qt 版的 4 空格缩进
        SetLink(LinkAppStore, "    App Store：", UrlAppStore);
        SetLink(LinkWindows, "Windows：", UrlWindows);
    }

    /// <summary>
    /// 正文 + 紧跟的外链放在同一个 TextBlock 里：正文颜色跟随 TextBlock（主题切换时统一刷），
    /// 链接本身用主题蓝并带下划线。
    /// </summary>
    private void SetTextWithLink(TextBlock block, string text, string url)
    {
        block.Inlines.Clear();
        block.Inlines.Add(new Run { Text = text });
        block.Inlines.Add(CreateHyperlink(url));
    }

    private Hyperlink CreateHyperlink(string url)
    {
        var link = new Hyperlink { Foreground = new SolidColorBrush(ThemeTokens.Link) };
        link.Inlines.Add(new Run { Text = url });
        link.Click += async (_, _) =>
        {
            try
            {
                await Windows.System.Launcher.LaunchUriAsync(new Uri(url));
            }
            catch (Exception ex)
            {
                await ShowInfoAsync("打开链接失败", ex.Message);
            }
        };
        return link;
    }

    /// <summary>链接行：13px 灰前缀 + 主题蓝下划线链接（点击走系统浏览器）</summary>
    private void SetLink(TextBlock block, string prefix, string url)
    {
        block.Inlines.Clear();
        block.FontSize = 12;
        block.Inlines.Add(new Run { Text = prefix, Foreground = Brush(Palette.Dim) });
        block.Inlines.Add(CreateHyperlink(url));
    }

    // -------- 密码区 --------

    private string CurrentPassword =>
        _passwordVisible ? PasswordShown.Text : PasswordHidden.Password;

    private async void OnEyeClick(object sender, RoutedEventArgs e)
    {
        var nextVisible = !_passwordVisible;
        // 首次查看已存密码：向后端受控取一次明文再切到明文模式
        if (nextVisible && CurrentPassword.Length == 0 && _hasStoredPassword)
        {
            await RevealStoredPasswordAsync();
            return;
        }
        SetPasswordVisible(nextVisible);
    }

    private async Task RevealStoredPasswordAsync()
    {
        var sim = State.Accounts.FirstOrDefault(a => a.Kind == "sim");
        var saved = await State.GetAccountPasswordAsync(sim?.Id, "sim", "tq_password");
        // 先把明文落到两个输入控件，再切到明文模式：SetPasswordVisible 会用
        // 隐藏框的值覆盖明文框，只写明文框会被清掉
        if (saved.Length > 0)
        {
            PasswordHidden.Password = saved;
            PasswordShown.Text = saved;
            // 记为「已取回的明文」：失焦保存时据此判定用户是否真的改了密码
            _revealedPassword = saved;
        }
        // 取回失败时密码仍为空，掩码保留，不让人误以为密码被清空
        SetPasswordVisible(true);
    }

    private void SetPasswordVisible(bool visible)
    {
        _passwordVisible = visible;
        // 两种输入控件各自持有内容，切换时把当前值带过去
        if (visible)
        {
            PasswordShown.Text = PasswordHidden.Password;
            PasswordShown.Visibility = Visibility.Visible;
            PasswordHidden.Visibility = Visibility.Collapsed;
        }
        else
        {
            PasswordHidden.Password = PasswordShown.Text;
            PasswordHidden.Visibility = Visibility.Visible;
            PasswordShown.Visibility = Visibility.Collapsed;
        }
        UpdateEyeButton();
        UpdatePasswordMask();
    }

    private void UpdateEyeButton()
    {
        EyeButton.Content = new FontIcon
        {
            Glyph = _passwordVisible ? "\uED1A" : "\uE890",  // Hide / View
            FontSize = 16,
            Foreground = new SolidColorBrush(ThemeTokens.Link),
        };
    }

    /// <summary>
    /// 掩码显隐：已存密码且当前输入为空时画圆点（直径 6.5、中心间距 9），
    /// 尺寸对齐设计稿；有输入内容时让位给真实输入框。
    /// </summary>
    private void UpdatePasswordMask()
    {
        var showMask = _hasStoredPassword && CurrentPassword.Length == 0;
        PasswordMask.Visibility = showMask ? Visibility.Visible : Visibility.Collapsed;
        if (!showMask)
        {
            return;
        }

        var count = _storedPasswordLength > 0 ? _storedPasswordLength : 10;
        if (PasswordMask.Children.Count != count)
        {
            PasswordMask.Children.Clear();
            for (var i = 0; i < count; i++)
            {
                PasswordMask.Children.Add(new Microsoft.UI.Xaml.Shapes.Ellipse
                {
                    Width = 6.5,
                    Height = 6.5,
                    Fill = Brush(Palette.Ink),
                });
            }
        }
        else
        {
            foreach (var child in PasswordMask.Children.OfType<Microsoft.UI.Xaml.Shapes.Ellipse>())
            {
                child.Fill = Brush(Palette.Ink);
            }
        }
    }

    // -------- 品种 / 策略胶囊 --------

    private void RenderCapsules()
    {
        var symbols = AllSymbols;
        // 入口胶囊：默认「选择交易品种」，选中后优先显示中文品种名（无映射时回退代码）
        SymbolPickerButton.Content = SymbolEntryLabel();
        UpdateSymbolFilterStyles();
        var visible = symbols.Where(s => _symbolFilter.Matches(s)).ToList();
        var symbolKey = string.Join(",", visible) + $";{_selectedSymbol};{Host.IsDark}";
        if (symbolKey != _symbolKey)
        {
            _symbolKey = symbolKey;
            SymbolPanel.Children.Clear();
            foreach (var symbol in visible)
            {
                SymbolPanel.Children.Add(BuildCapsule(
                    State.DisplaySymbol(symbol),
                    isOn: _selectedSymbol == symbol,
                    onToggle: on => OnSymbolToggled(symbol, on)));
            }
            // 过滤后一个都不剩时给出行内提示（加载中 / 失败的状态行由 SymbolHint 负责）
            if (visible.Count == 0 && symbols.Count > 0)
            {
                SymbolPanel.Children.Add(new TextBlock
                {
                    Text = "该分类下暂无可选品种",
                    FontSize = 12,
                    Foreground = Brush(Palette.Dim),
                });
            }
        }

        var strategies = State.ServerStrategies;
        var strategyKey = string.Join(",", strategies.Select(s => $"{s.Id}:{s.Name}"))
            + $";{_selectedStrategy};{Host.IsDark}";
        if (strategyKey != _strategyKey)
        {
            _strategyKey = strategyKey;
            StrategyPanel.Children.Clear();
            foreach (var strategy in strategies)
            {
                StrategyPanel.Children.Add(BuildCapsule(
                    strategy.Name,
                    isOn: _selectedStrategy == strategy.Id,
                    onToggle: on => OnStrategyToggled(strategy.Id, on)));
            }
            // 策略异步到达会改变内容自然宽度：弹窗开着时重新按内容适配尺寸
            if (_activeDialog == DialogKind.Start)
            {
                FitStartDialog();
            }
        }
        // 策略按钮文案随当前账户已选策略同步刷新
        RefreshStrategyEntryLabel();
    }

    /// <summary>入口胶囊文案：未选中显示引导语，选中后与弹窗胶囊一致显示「代码｜中文」</summary>
    private string SymbolEntryLabel()
    {
        return _selectedSymbol.Length == 0
            ? "选择交易品种"
            : $"已选择交易品种：{State.DisplaySymbol(_selectedSymbol)}";
    }

    private Button BuildCapsule(string label, bool isOn, Action<bool> onToggle)
    {
        var button = new Button
        {
            Content = label,
            Style = WrapPanel.CapsuleStyle(),
            Background = new SolidColorBrush(isOn ? Palette.Primary : Microsoft.UI.Colors.Transparent),
            BorderBrush = new SolidColorBrush(isOn ? Palette.Primary : Palette.Hairline),
            Foreground = new SolidColorBrush(isOn ? Palette.PrimaryForeground : Palette.Ink),
        };
        // 再点已选中的胶囊取消选择（与 mac 壳一致）
        button.Click += (_, _) =>
        {
            var next = !isOn;
            onToggle(next);
        };
        return button;
    }

    /// <summary>已有账户时选中/取消即生效；账户尚未建立时只记在本地，等「保存」一起提交</summary>
    private void OnSymbolToggled(string symbol, bool isOn)
    {
        _selectedSymbol = isOn ? symbol : "";
        RenderCapsules();
        // 选中即生效：选完直接关掉弹层（取消选中留给再次打开后取消）
        if (isOn)
        {
            HideSymbolDialog();
        }
        var sim = State.Accounts.FirstOrDefault(a => a.Kind == "sim");
        if (sim is null)
        {
            return;
        }
        _ = SaveFieldsAsync(new JsonObject
        {
            ["kind"] = "sim",
            ["account_id"] = sim.Id,
            ["symbols"] = ToJsonArray(_selectedSymbol.Length == 0 ? [] : [_selectedSymbol]),
        });
    }

    private void OnStrategyToggled(string strategyId, bool isOn)
    {
        _selectedStrategy = isOn ? strategyId : "";
        RenderCapsules();
        var sim = State.Accounts.FirstOrDefault(a => a.Kind == "sim");
        if (sim is null)
        {
            return;
        }
        _ = SaveFieldsAsync(new JsonObject
        {
            ["kind"] = "sim",
            ["account_id"] = sim.Id,
            ["strategy"] = _selectedStrategy,
        });
    }

    private async Task SaveFieldsAsync(JsonObject parameters)
    {
        // 失败原因走对话框；品种弹窗在选中后会先关闭，不会与之叠加
        var error = await State.SaveAccountAsync(parameters);
        if (error is not null)
        {
            await ShowInfoAsync("输入错误", error);
        }
    }

    /// <summary>模拟页可选品种：服务器品种在前；已订阅但不在服务器列表的品种保留显示</summary>
    private List<string> AllSymbols
    {
        get
        {
            var result = State.ServerSymbols.ToList();
            foreach (var symbol in _keptSymbols.Where(s => !result.Contains(s)))
            {
                result.Add(symbol);
            }
            return result;
        }
    }

    /// <summary>品种区状态行：只保留获取中 / 失败 / 尚未获取等瞬时状态，数量提示在问号弹窗内</summary>
    private string SymbolHintText()
    {
        if (State.SymbolsFetching) return "正在获取品种...";
        if (State.SymbolsMessage.StartsWith("获取失败")) return State.SymbolsMessage;
        if (State.ServerSymbols.Count > 0) return "";
        return "尚未获取品种";
    }

    private string StrategyHintText()
    {
        if (State.StrategiesFetching) return "正在获取策略...";
        if (State.StrategiesMessage.StartsWith("获取失败")) return State.StrategiesMessage;
        if (State.ServerStrategies.Count > 0) return "";
        return "尚未获取策略";
    }

    private async void OnSymbolHelpClick(object sender, RoutedEventArgs e)
    {
        var note = "提示：模拟帐户不支持组合/套利和期权交易，仅国内商品和股指国债。";
        if (State.ServerSymbols.Count > 0)
        {
            note += $"\n共 {State.ServerSymbols.Count} 个品种，选择一个订阅，选中即生效";
        }
        await ShowInfoAsync("选择交易品种", note);
    }

    // -------- 数据回填与动作 --------

    /// <summary>
    /// 用已存模拟账户回填（后端不回传密码，密码留空 = 沿用旧值）；
    /// 手机号仅在为空时填充，避免覆盖用户正在编辑的内容。
    /// </summary>
    private void FillFromAccount()
    {
        if (_filling)
        {
            return;
        }
        _filling = true;
        try
        {
            var sim = State.Accounts.FirstOrDefault(a => a.Kind == "sim");
            if (sim is null)
            {
                _hasStoredPassword = false;
                _storedPasswordLength = 0;
                UpdatePasswordMask();
                UpdateAccountEntryLabel();
                RefreshStrategyEntryLabel();
                return;
            }

            _hasStoredPassword = sim.HasTqPassword;
            _storedPasswordLength = sim.TqPasswordLength;
            UpdatePasswordMask();

            if (PhoneBox.Text.Length == 0 || PhoneBox.Text == _lastAccountPhone)
            {
                PhoneBox.Text = sim.TqAccount;
            }
            _lastAccountPhone = sim.TqAccount;
            UpdateAccountEntryLabel();
            // 只在本地还没记下选择时回填，避免状态刷新把用户刚选的品种/策略冲掉
            if (sim.Symbols.Count > 0 && _selectedSymbol.Length == 0)
            {
                _selectedSymbol = sim.Symbols[0];
                if (!State.ServerSymbols.Contains(_selectedSymbol) && _keptSymbols.Count == 0)
                {
                    _keptSymbols.Add(_selectedSymbol);
                }
            }
            if (sim.Strategy.Length > 0 && _selectedStrategy.Length == 0)
            {
                _selectedStrategy = sim.Strategy;
            } else if (_selectedStrategy.Length == 0)
            {
                // 还没有模拟账户（新建）且用户尚未选择时，预选服务器的默认策略
                PreselectDefaultStrategyIfNeeded();
            }
            if (_multiplierSaving == 0 && LotMultiplierBox.FocusState == FocusState.Unfocused)
            {
                LotMultiplierBox.Text = Math.Max(1, sim.LotMultiplier).ToString();
            }
            // 策略按钮文案跟随账户回填后的选择
            RefreshStrategyEntryLabel();
        }
        finally
        {
            _filling = false;
        }
    }

    /// 新建账户时预选服务器管理页「设为默认」的交易策略：还没有模拟账户、且尚未选过时生效；
    /// 用户主动取消选择（空串）后不再被顶回默认值
    private void PreselectDefaultStrategyIfNeeded()
    {
        var hasSim = State.Accounts.Any(a => a.Kind == "sim");
        if (hasSim || _selectedStrategy.Length != 0)
        {
            return;
        }
        var defaultStrategy = State.ServerStrategies.FirstOrDefault(s => s.IsDefault);
        if (defaultStrategy is not null)
        {
            _selectedStrategy = defaultStrategy.Id;
            RefreshStrategyEntryLabel();
        }
    }

    private async Task TestAccountAsync()
    {
        var account = PhoneBox.Text.Trim();
        if (account.Length == 0)
        {
            SetTestHint("手机号不能为空", isError: true);
            return;
        }
        if (CurrentPassword.Length == 0 && !_hasStoredPassword)
        {
            SetTestHint("密码不能为空", isError: true);
            return;
        }

        _testing = true;
        SetTestHint("", isError: false);
        RefreshTransientState();
        try
        {
            var sim = State.Accounts.FirstOrDefault(a => a.Kind == "sim");
            // 密码留空时由后端沿用已存密码；验证通过与否由 AppState 记下，
            // 胶囊文字跟着转绿（失败则清掉验证态）
            var message = await State.TestTqAuthAsync(account, CurrentPassword, sim?.Id);
            // 账号弹窗开着时不能再叠一个 ContentDialog，结果直接显示在弹窗里
            SetTestHint(message, isError: message.StartsWith("连接失败"));
            UpdateAccountEntryLabel();
        }
        finally
        {
            _testing = false;
            RefreshTransientState();
        }
    }

    private void SetTestHint(string message, bool isError)
    {
        TestHint.Text = message;
        TestHint.Foreground = Brush(isError ? Hex(0xE3342F) : Hex(0x34C759));
        TestHint.Visibility = message.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private async Task ShowInfoAsync(string title, string message)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = this.XamlRoot,
            Title = title,
            Content = new TextBlock
            {
                Text = message,
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true,
                LineHeight = 24,
                LineStackingStrategy = LineStackingStrategy.MaxHeight,
            },
            CloseButtonText = "好",
        };
        await dialog.ShowAsync();
    }

    private static JsonArray ToJsonArray(IEnumerable<string> values)
    {
        var array = new JsonArray();
        foreach (var value in values)
        {
            array.Add(value);
        }
        return array;
    }
}

/// <summary>品种品类：模拟账户只支持国内商品与中金所股指 / 国债。</summary>
public enum SymbolCategory
{
    Commodity,
    Index,
    Bond,
}

/// <summary>
/// 品类判定：服务器只给品种代码与中文名、没有分类字段，因此按代码判断——
/// 中金所里 IF/IH/IC/IM 是股指，T/TF/TS/TL 是国债，其余都归国内商品。
/// </summary>
public static class SymbolCategories
{
    private static readonly HashSet<string> IndexCodes = ["IF", "IH", "IC", "IM"];
    private static readonly HashSet<string> BondCodes = ["T", "TF", "TS", "TL"];

    /// <summary>完整合约（SHFE.au2510）取品种码；裸品种码（RB）直接查表。空串按国内商品处理</summary>
    public static SymbolCategory Of(string symbol)
    {
        var code = symbol.Length == 0 ? "" : symbol[(symbol.LastIndexOf('.') + 1)..];
        var product = new string(code.TakeWhile(char.IsLetter).ToArray()).ToUpperInvariant();
        if (IndexCodes.Contains(product))
        {
            return SymbolCategory.Index;
        }
        return BondCodes.Contains(product) ? SymbolCategory.Bond : SymbolCategory.Commodity;
    }
}

/// <summary>弹窗顶部的过滤器：「全部品种」+ 三个品类，单选。</summary>
public enum SymbolFilter
{
    All,
    Commodity,
    Index,
    Bond,
}

public static class SymbolFilters
{
    public static readonly SymbolFilter[] All =
        [SymbolFilter.All, SymbolFilter.Commodity, SymbolFilter.Index, SymbolFilter.Bond];

    public static string Title(this SymbolFilter filter) => filter switch
    {
        SymbolFilter.Commodity => "国内商品",
        SymbolFilter.Index => "股指",
        SymbolFilter.Bond => "国债",
        _ => "全部品种",
    };

    public static bool Matches(this SymbolFilter filter, string symbol) => filter switch
    {
        SymbolFilter.Commodity => SymbolCategories.Of(symbol) == SymbolCategory.Commodity,
        SymbolFilter.Index => SymbolCategories.Of(symbol) == SymbolCategory.Index,
        SymbolFilter.Bond => SymbolCategories.Of(symbol) == SymbolCategory.Bond,
        _ => true,
    };

    // 扩展方法定义在 enum（值类型）上，C# 不允许把它当方法组传给 Where/Count（CS1113），
    // 必须包一层 lambda
    public static int Count(SymbolFilter filter, IEnumerable<string> symbols) =>
        symbols.Count(s => filter.Matches(s));
}
