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
    private bool _accountHintError;
    /// <summary>第 3 步 Token 申请进行中（按钮置灰防重复点击）</summary>
    private bool _tokenRequesting;
    private bool _filling;
    /// <summary>乘数保存请求在途数：此时不从账户回填，避免点加减号后刚设的值被旧值盖掉</summary>
    private int _multiplierSaving;
    /// <summary>乘数保存串行化：连点加减号时保证后发的值最后落库，而不是被先发的响应覆盖</summary>
    private readonly SemaphoreSlim _multiplierSaveLock = new(1, 1);

    // -------- 入口弹层：快速开始（6 步引导）/ 账户信息 / 统计分析 --------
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
    /// <summary>「非主力合约」文字开关当前状态（与 K 线图共用 kline.showOldContract 偏好，默认开）</summary>
    private bool _showOldContractOn;

    // -------- 页顶入口行：整行可拖动重排，顺序持久化到 ShellPrefs（对齐 mac 的 EntryBarOrderStore）--------

    /// <summary>入口项键：与 XAML 里的 Tag、mac 壳 EntryBarItem.rawValue 一致</summary>
    private string EntryOrderPrefKey => _tag == "live" ? "live.entryOrder.v3" : "sim.entryOrder.v10";
    // 默认分区：左=成交明细/行情品种/交易策略/账户信息/⋯，中=周期，右=快速开始/全景/重置/显示交易/非主力合约（与 mac 壳默认一致）
    // 0.8.6 起常见问题入口移到顶栏，旧存档里的 faq 由 LoadEntryOrder 的 Where(EntryKeys.Contains) 丢弃；
    // 0.8.25 起历史成交移到「⋯」浮层并更名「统计分析」，旧存档里的 trades 同样被丢弃；
    // v10 新增「strategy」入口项（品种与策略按钮分开）；
    // 0.8.19 新增「oldContract」入口项（非主力合约，默认开）。
    private static readonly string[] EntryLeadKeys = ["detail", "symbol", "strategy", "account", "more"];
    private static readonly string[] EntryCenterKeys = ["period"];
    private static readonly string[] EntryTrailingKeys = ["start", "fitAll", "reset", "showTrade", "oldContract"];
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

    // -------- 第 1 步的注册 / 下载浮层（控件在代码里构建，对应 mac 壳的 downloadLinksOverlay）--------

    private TextBlock LinkRegister = null!;
    private TextBlock LinkMobile = null!;
    private TextBlock LinkAppStore = null!;
    private TextBlock LinkWindows = null!;
    /// <summary>浮层是否展开（只读 _activeDialog，快速开始弹窗关掉时一并收起）</summary>
    private bool _downloadLinksShown;

    // -------- 账户信息弹窗顶部的用户信息输入区（原第 2 步弹窗内容；仅模拟页）--------

    private StackPanel AccountEditorPanel = null!;
    private TextBlock AccountHelpNote = null!;
    private Button AccountTestButton = null!;
    private TextBlock PhoneLabel = null!;
    private TextBox PhoneBox = null!;
    private TextBlock PasswordLabel = null!;
    private Border PasswordFrame = null!;
    private StackPanel PasswordMask = null!;
    private PasswordBox PasswordHidden = null!;
    private TextBox PasswordShown = null!;
    private Button EyeButton = null!;
    private TextBlock AccountHint = null!;
    /// <summary>用户信息输入区里的「测试连接」结果：就地显示，不再叠对话框</summary>
    private TextBlock TestHint = null!;

    // -------- 第 3 步的 Token 申请记录弹窗（点步骤 3 的「点这里」打开）--------

    private ContentDialog? _tokenRecordsDialog;
    /// <summary>同一个 ContentDialog 不能并发 ShowAsync，重复点击直接忽略</summary>
    private bool _tokenRecordsDialogOpen;
    private TextBlock TokenRecordsStatus = null!;
    private TextBlock TokenRecordsNote = null!;
    private TextBlock TokenRecordsEmptyHint = null!;
    private Microsoft.UI.Xaml.Shapes.Rectangle TokenRecordsDivider = null!;
    private StackPanel TokenRecordsPanel = null!;
    private Button TokenRecordsApplyButton = null!;

    public SimulationPage()
    {
        InitializeComponent();
        _showTradeOn = KlineChart.ReadSavedShowTradeMarks();
        _showOldContractOn = KlineChart.ReadSavedShowOldContract();
        _theme = new ThemedPage(this, ApplyPalette, OnStateChanged);
        LoadEntryOrder();   // 只恢复顺序与分界；行情区的周期/全景/重置控件建成后再 ApplyEntryOrder
        ApplyEntryOrder();
        SetupEntryDrag();
        BuildDownloadLinksOverlay();
        BuildAccountEditor();
        BuildTokenRecordsDialog();
        BuildKlineSymbolDialog();
        BuildStrategyDialog();
        // 行情区依赖导航注入的 State，改在 OnNavigatedTo 里由 EnsureMarketArea 延迟构建

        // 页顶入口行按钮：无描边，仅悬停淡底（默认模板的 PointerOver 会盖掉主题灰底，这里自己管）
        foreach (var button in new[] { StartEntryButton, KlineSymbolEntryButton, StrategyEntryButton, AccountEntryButton,
                                       EntryMoreButton, TradeDetailRevealButton, ShowTradeToggle, OldContractToggle })
        {
            SetupEntryButtonHover(button);
        }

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

    // -------- 账户信息弹窗顶部的用户信息输入区（原第 2 步弹窗内容；仅模拟页）--------

    /// <summary>
    /// 用户信息输入区（手机号 / 密码 / 眼睛 / 测试连接 / 说明）：原第 2 步弹窗内容，
    /// 现嵌入「账户信息」弹窗顶部；面板在构造时建一次，首次打开模拟页账户信息弹窗时插入 RecordsPanel。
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
            // 固定宽度（含眼睛按钮）：整行按内容排，弹窗宽度自适应时以这一行的自然宽为准
            Width = AccountPasswordWidth,
            Child = passwordGrid,
        };

        // 手机号 / 密码 / 测试连接同排（原「填入快期/天勤用户信息」标题行与分隔线已去掉）
        AccountTestButton = new Button
        {
            Content = "测试连接",
            FontSize = 12,
            MinHeight = 32,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(8),
            VerticalAlignment = VerticalAlignment.Center,
        };
        AccountTestButton.Click += async (_, _) => await TestAccountAsync();

        var editorRow = new Grid { ColumnSpacing = 8 };
        editorRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        editorRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(AccountInputWidth) });
        editorRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        editorRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(AccountPasswordWidth) });
        editorRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        editorRow.Children.Add(PhoneLabel = AccountFieldLabel("手机号："));
        Grid.SetColumn(PhoneBox, 1);
        editorRow.Children.Add(PhoneBox);
        PasswordLabel = AccountFieldLabel("密码：");
        // 密码标签前多留一段空白，和手机号输入框拉开距离
        PasswordLabel.Margin = new Thickness(16, 0, 0, 0);
        Grid.SetColumn(PasswordLabel, 2);
        editorRow.Children.Add(PasswordLabel);
        Grid.SetColumn(PasswordFrame, 3);
        editorRow.Children.Add(PasswordFrame);
        Grid.SetColumn(AccountTestButton, 4);
        editorRow.Children.Add(AccountTestButton);

        AccountHint = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, Visibility = Visibility.Collapsed };
        // 原第 2 步问号里的说明：随账户信息弹窗展示（限宽折行，避免把弹窗撑宽）
        AccountHelpNote = new TextBlock
        {
            Text = "填写快期（天勤）账号的注册手机号与密码，客户端用它登录模拟交易账户。输入完成即自动保存。",
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            MaxWidth = AccountHelpWrapWidth,
            HorizontalAlignment = HorizontalAlignment.Left,
        };
        TestHint = new TextBlock
        {
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            HorizontalAlignment = HorizontalAlignment.Left,
            Visibility = Visibility.Collapsed,
        };

        AccountEditorPanel = new StackPanel { Spacing = 12 };
        AccountEditorPanel.Children.Add(editorRow);
        AccountEditorPanel.Children.Add(AccountHint);
        AccountEditorPanel.Children.Add(TestHint);
        AccountEditorPanel.Children.Add(AccountHelpNote);

        // 输入完成即保存：回车或失焦都算
        PhoneBox.LostFocus += (_, _) => SaveAccountIfChanged();
        PhoneBox.KeyDown += (_, e) => OnCommitKey(e, SaveAccountIfChanged);
        PasswordHidden.LostFocus += (_, _) => SaveAccountIfChanged();
        PasswordShown.LostFocus += (_, _) => SaveAccountIfChanged();
        PasswordHidden.KeyDown += (_, e) => OnCommitKey(e, SaveAccountIfChanged);
        PasswordShown.KeyDown += (_, e) => OnCommitKey(e, SaveAccountIfChanged);

        PasswordHidden.PasswordChanged += (_, _) => UpdatePasswordMask();
        PasswordShown.TextChanged += (_, _) => UpdatePasswordMask();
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

    /// <summary>弹窗内字段标签：左对齐自然宽，整行控件依次从左往右排</summary>
    private static TextBlock AccountFieldLabel(string text) => new()
    {
        Text = text,
        VerticalAlignment = VerticalAlignment.Center,
    };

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
    /// 行情品种弹层的控件只在构造时建一次：品类过滤器与遮罩行为（点空白 / Esc 关闭），
    /// 选中品种即切换 K 线订阅、保存为模拟账户的交易品种并关闭弹层。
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
        KlineSymbolDialogNote.Text = SymbolHelpText();
        KlineSymbolOverlay.Visibility = Visibility.Visible;
        PositionKlineSymbolDialog();
        KlineSymbolDialogClose.Focus(FocusState.Programmatic);
    }

    /// <summary>
    /// 把行情品种弹层锚定到入口行品种按钮下方（竖直对齐 server SymbolPickerOverlay.overlayLayout）：
    /// 横向按按钮所在半区决定展开方向（左半区向右展开、右半区向左展开）并钳回视口内；
    /// 竖直优先挂按钮下方，下方装不下整张卡片且上方空间更大时翻到按钮上方。
    /// 卡片高度随胶囊内容收缩（不再固定 480），只有超出可用空间才由列表内滚动。
    /// </summary>
    private void PositionKlineSymbolDialog()
    {
        const double cardWidth = 640;
        const double gap = 8;
        const double margin = 16;
        // 卡片非列表部分的固定高度：上下内边距 40 + 顶栏 36 + 分隔线 1 + 三处间距 36，
        // 再加上实测下部说明文字的高度（说明可能换行）
        const double chromeBase = 113;
        // 列表区最矮也放一行，避免极端窄窗口下卡片塌掉
        const double minList = 31;
        var chromeHeight = chromeBase;

        var transform = KlineSymbolEntryButton.TransformToVisual(KlineSymbolOverlay);
        var button = transform.TransformBounds(
            new Windows.Foundation.Rect(0, 0, KlineSymbolEntryButton.ActualWidth, KlineSymbolEntryButton.ActualHeight));

        var hostSize = KlineSymbolOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            KlineSymbolOverlay.ActualWidth, KlineSymbolOverlay.ActualHeight);

        // 横向：左半区向右展开、右半区向左展开，贴住按钮朝窗口中间
        var left = PopupAnchorLayout.Left(button, cardWidth, hostSize.Width, margin);

        // 内容高度：先放开 MaxHeight 量一次胶囊列表的自然高度
        KlineSymbolDialogCard.Width = cardWidth;
        KlineSymbolDialogCard.MaxHeight = double.PositiveInfinity;
        KlineSymbolScroll.MaxHeight = double.PositiveInfinity;
        KlineSymbolDialogCard.UpdateLayout();
        KlineSymbolDialogBody.UpdateLayout();
        KlineSymbolDialogNote.UpdateLayout();
        chromeHeight += KlineSymbolDialogNote.ActualHeight;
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
        StrategyOverlay.Focus(FocusState.Programmatic);
    }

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
        // 卡片非列表部分的固定高度：上下内边距 40 + 一条分隔线 1 + 两段间距 24，
        // 再加上实测底部的乘数行 + 乘数说明（说明文字可能换行）
        const double chromeBase = 65;
        const double minList = 31;
        var chromeHeight = chromeBase;

        var transform = StrategyEntryButton.TransformToVisual(StrategyOverlay);
        var button = transform.TransformBounds(
            new Windows.Foundation.Rect(0, 0, StrategyEntryButton.ActualWidth, StrategyEntryButton.ActualHeight));
        var hostSize = StrategyOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            StrategyOverlay.ActualWidth, StrategyOverlay.ActualHeight);

        var left = PopupAnchorLayout.Left(button, cardWidth, hostSize.Width, margin);

        StrategyDialogCard.Width = cardWidth;
        StrategyDialogCard.MaxHeight = double.PositiveInfinity;
        StrategyScroll.MaxHeight = double.PositiveInfinity;
        StrategyDialogCard.UpdateLayout();
        StrategyDialogBody.UpdateLayout();
        chromeHeight += StrategyFooter.ActualHeight;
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
        var error = StrategyErrorText();
        var key = string.Join(",", strategies.Select(s => $"{s.Id}:{s.Name}"))
            + $";{selected};{hint};{error};{Host.IsDark}";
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
        if (error.Length > 0)
        {
            // 错误提示：「获取策略失败：」一行，错误详情另起一行红字显示（不再跟在提示语后面）
            StrategyDialogBody.Children.Add(new TextBlock
            {
                Text = "获取策略失败：\n" + error,
                FontSize = 12,
                Foreground = Brush(Palette.Danger),
                TextWrapping = TextWrapping.Wrap,
            });
        }
        else if (hint.Length > 0 || strategies.Count == 0)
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

    /// <summary>策略弹层的乘数显示：当前账户乘数 + 乘数说明（原快速开始问号内容）</summary>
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
        StrategyMultiplierNote.Text = MultiplierHelpText;
    }

    /// <summary>仓位乘数说明（原「快速开始」里问号的内容，移到策略弹层常驻展示）</summary>
    private const string MultiplierHelpText =
        "仓位乘数决定实际下单手数：实际手数 = 单位数 × 乘数，单位数初始为 1，乘数最小为 1。"
        + "\n\n乘数在保存后对之后的新信号生效，不影响已持有的仓位。";

    private void OnStrategyMultiplierMinusClick(object sender, RoutedEventArgs e)
        => ApplyMultiplierFromPopup(CurrentMultiplier - 1);

    private void OnStrategyMultiplierPlusClick(object sender, RoutedEventArgs e)
        => ApplyMultiplierFromPopup(CurrentMultiplier + 1);

    /// <summary>策略弹层里改乘数：模拟页写本地暂存值 + 保存，实盘页写账户</summary>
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
        _lotMultiplier = mult.ToString(CultureInfo.InvariantCulture);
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
                SaveAccountSymbolSelection(captured);
                HideKlineSymbolDialog();
            };
            panel.Children.Add(capsule);
        }
        KlineSymbolDialogBody.Children.Add(panel);
    }

    /// <summary>页顶行情品种弹层选择品种时，同步保存模拟账户的交易品种（原第 4 步的职责）：
    /// 账户尚未建立时仅本地选中，随第 2 步首次保存一并提交</summary>
    private void SaveAccountSymbolSelection(string symbol)
    {
        if (IsLive) return;
        _selectedSymbol = symbol;
        var sim = State?.Accounts.FirstOrDefault(a => a.Kind == "sim");
        if (sim is null) return;
        _ = SaveFieldsAsync(new JsonObject
        {
            ["kind"] = "sim",
            ["account_id"] = sim.Id,
            ["symbols"] = ToJsonArray(symbol.Length == 0 ? [] : [symbol]),
        });
    }

    /// <summary>成交详情弹窗（明细表行双击）：字段与账户信息页「成交明细」一致</summary>
    private async void ShowTradeDetailDialog(TradeRecord trade)
    {
        if (_tradeDetailDialog is not null || this.XamlRoot is null) return;

        var panel = new StackPanel { Spacing = 10, MinWidth = 320 };
        void Row(string label, string value, Windows.UI.Color? color = null, bool bold = false)
            => panel.Children.Add(TradeDetailDialogRow(label, value, color, bold));

        Row("合约代码", trade.Symbol, Palette.Primary, bold: true);
        Row("交易品种", ChartTool.Variety(trade.Symbol).ToUpperInvariant());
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
            // 快速开始弹窗不再检查 Token：进页面不拉审批状态，
            // 打开 Token 申请记录弹窗时由其自带的轮询按需刷新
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
        _tradeDetail.RowClicked += (ms, lineId) => _klineChart?.JumpTo(ms, lineId);
        _tradeDetail.RowDoubleClicked += ShowTradeDetailDialog;
        // 明细表点空白取消选中 → 图表视口回到跟随最新并清掉三角形 hover 态
        _tradeDetail.SelectionCleared += () => _klineChart?.ResetView();
        // K 线右键菜单「回到最新」→ 清掉明细表选中（图表视口由 KlineChart 自己重置）
        _klineChart.BackToLatestRequested += () => _tradeDetail?.ClearSelection();
        // K 线右键菜单「品种」「策略」→ 复用页顶对应弹层（锚在页顶按钮附近）
        _klineChart.SymbolPickerRequested += OpenSymbolPickerFromMenu;
        _klineChart.StrategyPickerRequested += OpenStrategyPickerFromMenu;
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
            // K 线等待状态变化（开始订阅 / 等待起点变化 / 后端回报连接中 / 错误）→ 重绘覆盖层
            else if (args.PropertyName is nameof(AppState.KlineLoading)
                or nameof(AppState.KlineWaitStartedAt) or nameof(AppState.KlineError))
            {
                _klineChart?.Redraw();
            }
            // 品种/周期切换即数据换血：视口回跟随最新并清掉旧选中态。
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
            : variety.ToUpperInvariant();
        if (State.ServerSymbolNames.TryGetValue(effective, out var name) && name.Length > 0)
        {
            KlineSymbolEntryLabel.Text = $"{code} | {name}";
        }
        else if (State.ServerSymbolNames.TryGetValue(variety.ToUpperInvariant(), out var varietyName) && varietyName.Length > 0)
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

    /// <summary>K 线右键菜单「品种」→ 打开行情品种弹层（复用页顶弹层）</summary>
    private void OpenSymbolPickerFromMenu()
    {
        HideEntryMorePopup();
        HideTradeDetailPanel();
        HideStrategyDialog();
        ShowKlineSymbolDialog();
    }

    /// <summary>K 线右键菜单「策略」→ 打开交易策略弹层（复用页顶弹层）</summary>
    private void OpenStrategyPickerFromMenu()
    {
        HideEntryMorePopup();
        HideTradeDetailPanel();
        ShowStrategyDialog();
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

    /// <summary>当前账户已选策略 id：模拟页以页面内的选择为准（与第 5 步同源），实盘页取账户配置</summary>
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

    /// <summary>当前账户的仓位乘数（策略弹层里展示与调整）：
    /// 有账户时优先取账户已保存的乘数，账户尚未建立时回落到本地暂存值</summary>
    private int CurrentMultiplier
    {
        get
        {
            var account = CurrentAccount;
            if (account is not null && account.LotMultiplier > 0)
            {
                return Math.Max(1, account.LotMultiplier);
            }
            return IsLive ? 1 : ParseMultiplier(_lotMultiplier);
        }
    }

    /// <summary>策略按钮文案：与底部状态栏同口径——「策略｜<策略名>」，未选策略时占位「—」</summary>
    private void RefreshStrategyEntryLabel()
    {
        if (State is null) return;
        var label = CurrentStrategyLabel();
        StrategyEntryLabel.Text = "策略｜" + (label.Length > 0 ? label : "—");
    }

    /// <summary>策略弹层里选中/取消策略：模拟页走页面内的 _selectedStrategy（与第 5 步同源），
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

    /// <summary>模拟页选中/取消策略：记本地 _selectedStrategy 并即时保存到模拟账户
    /// （账户尚未建立时只记本地，随步骤 2 首次保存一并提交）</summary>
    private void OnStrategyToggled(string strategyId, bool isOn)
    {
        _selectedStrategy = isOn ? strategyId : "";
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

    /// <summary>保存账户字段（错误弹输入错误对话框）</summary>
    private async Task SaveFieldsAsync(JsonObject parameters)
    {
        var error = await State.SaveAccountAsync(parameters);
        if (error is not null)
        {
            await ShowInfoAsync("输入错误", error);
        }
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

    /// <summary>「非主力合约」文字开关：点一下切换，写偏好并通知图表按新显隐重绘</summary>
    private void OnOldContractClick(object sender, RoutedEventArgs e)
    {
        HideTradeDetailPanel();
        _showOldContractOn = !_showOldContractOn;
        KlineChart.SetOldContractVisibility(_showOldContractOn);
        RefreshOldContractLabel();
    }

    /// <summary>「非主力合约」文字开关文案（普通文字色，不做开/关着色）</summary>
    private void RefreshOldContractLabel()
    {
        OldContractLabel.Text = _showOldContractOn ? "非主力合约：开" : "非主力合约：关";
        OldContractLabel.Foreground = Brush(Palette.Ink);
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

    /// <summary>浮层定位：锚定「⋯」胶囊下方 6pt，水平按按钮所在半区决定展开方向（左半区向右展开、右半区向左展开）并钳回视口
    /// （与 mac EntryMoreOverlay.popupLayout 同口径）。</summary>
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

        var left = PopupAnchorLayout.Left(button, cardWidth, hostSize.Width, margin);
        var top = button.Bottom + gap;
        EntryMoreCard.Margin = new Thickness(left, top, 0, 0);
        // 遮罩顶边让出入口行，避免挡住「⋯」按钮本身（同 DetailScrim）
        EntryMoreScrim.Margin = new Thickness(0, top, 0, 0);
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
                if (!clean.Contains(key))
                {
                    // 0.8.19 新增的「非主力合约」插在「显示交易」之后（与 mac sanitized 同规则）
                    if (key == "oldContract")
                    {
                        var anchor = clean.IndexOf("showTrade");
                        if (anchor >= 0)
                        {
                            clean.Insert(anchor + 1, key);
                            continue;
                        }
                    }
                    clean.Add(key);
                }
            }
        }
        _entryOrder.Clear();
        _entryOrder.AddRange(clean);

        // 分界按原序里保留下来的项数；播种（无存档）时用默认分界
        var lead = seeded ? EntryLeadKeys.Length : keptLead;
        var center = seeded ? EntryLeadKeys.Length + EntryCenterKeys.Length : keptCenter;
        // 「非主力合约」是旧档不存在的新项：若插入点在分区内，分界右移让它留在原分区
        // （紧邻「显示交易」）；与 mac EntryBarOrderStore.init 同规则
        if (!seeded && !saved.Contains("oldContract") && clean.IndexOf("oldContract") is var oldIdx && oldIdx > 0 && clean[oldIdx - 1] == "showTrade")
        {
            var insertAt = oldIdx;
            if (insertAt <= lead)
            {
                lead += 1;
                center += 1;
            }
            else if (insertAt <= center)
            {
                center += 1;
            }
        }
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

    /// <summary>尚未配置这类账户时的引导文案（模拟页第 2 步 / 实盘页「快速开始」）</summary>
    private string NotConfiguredHint => IsLive
        ? "尚未配置实盘账户，请先在「快速开始」里添加账户"
        : "尚未配置模拟账户，请先在「快速开始」里保存账户";

    private void OnDialogCloseClick(object sender, RoutedEventArgs e) => HideDialog();

    /// <summary>点「成交明细」按钮：贴按钮下方弹出明细浮层（带全透明遮罩（只拦点击、不压暗）、无标题行）</summary>
    private void OnTradeDetailDialogClick(object sender, RoutedEventArgs e) => ToggleTradeDetailPanel();

    /// <summary>入口弹窗宽度：与 mac 壳 SimulationView.dialogWidth 逐项一致。</summary>
    private static double DialogWidthOf(DialogKind kind) => kind switch
    {
        DialogKind.Start => 780,
        DialogKind.Account => 640,
        DialogKind.Trades or DialogKind.Orders => 860,
        _ => 860,
    };

    /// <summary>账户信息弹窗宽度上下限（与 mac 壳 accountDialogMinWidth / accountDialogMaxWidth 一致）</summary>
    private const double AccountDialogMinWidth = 460;
    private const double AccountDialogMaxWidth = 780;
    /// <summary>账户信息说明文案的折行宽度（与 mac 壳 accountHelpWrapWidth 一致）：防止长文案把卡片撑宽</summary>
    internal const double AccountHelpWrapWidth = 420;
    /// <summary>手机号与密码输入框固定宽度（密码框含眼睛按钮，与 mac 壳 accountInputWidth / accountPasswordWidth 一致）</summary>
    private const double AccountInputWidth = 200;
    private const double AccountPasswordWidth = 200;

    /// <summary>快速开始引导正文字号（与 mac 壳 guideFontSize 一致）</summary>
    private const double StartGuideFontSize = 14;
    /// <summary>「快速开始」弹窗宽度下限（与 mac 壳 startDialogWidth 一致）：只兜住极短内容</summary>
    private const double StartDialogMinWidth = 320;
    /// <summary>引导开头那段长文案的折行宽度（与 mac 壳 guideIntroWrapWidth 一致、XAML 里 Intro.MaxWidth 同值）</summary>
    private const double GuideIntroWrapWidth = 340;
    /// <summary>快速开始单层内边距：DialogCard 与内层 Card 各 12，两层合计 24（与 mac 壳一致）</summary>
    private const double StartDialogPadding = 12;
    /// <summary>「快速开始」弹窗宽度上限（与 mac 壳 startDialogMaxWidth 一致）</summary>
    private const double StartDialogMaxWidth = 780;

    /// <summary>
    /// 「快速开始」弹窗宽高按内容自适应（模拟页）：先量内容自然宽（长文本不换行时的自然宽度），
    /// 据此定卡片宽度；再用卡片内容宽度重新量一次自然高（文本在最终宽度下折行的高度），
    /// 封顶到锚定后的可用高度。实盘账户卡片有自己的按内容收缩逻辑，不改。
    /// </summary>
    private void FitStartDialog()
    {
        if (IsLive) return;
        var scroll = Card.Child as ScrollViewer;
        var content = scroll?.Content as FrameworkElement;
        if (scroll is null || content is null) return;

        var host = DialogOverlay.XamlRoot?.Size
            ?? new Windows.Foundation.Size(DialogOverlay.ActualWidth, DialogOverlay.ActualHeight);

        // 锚定到「快速开始」按钮下方（卡片顶部与高度上限依赖当前宽度）
        PositionDialogCard(DialogKind.Start);

        // 第一段：放开高度、量内容自然宽。测量宽度取引导段落的折行宽度而不是一个远超卡片的
        // 大值——那段长文案是卡片的内容宽度基准，给太宽的测量空间它按单行排版会把自然宽顶到上限
        scroll.MaxHeight = double.PositiveInfinity;
        content.Measure(new Windows.Foundation.Size(
            Math.Min(Math.Max(host.Width, 2000), GuideIntroWrapWidth + StartDialogPadding * 2), double.PositiveInfinity));
        var naturalWidth = content.DesiredSize.Width;

        // 卡片宽度 = 内容自然宽 + 两层内边距（Card 20×2 + DialogCard 20×2 = 80），
        // 钳在固定下限与上限之间、并钳进视口
        var maxWidth = Math.Min(StartDialogMaxWidth, host.Width - 48);
        var cardWidth = Math.Clamp(naturalWidth + StartDialogPadding * 2, StartDialogMinWidth, Math.Max(StartDialogMinWidth, maxWidth));
        DialogCard.Width = cardWidth;
        // 宽度变了，重新定位（水平锚定与可用高度都按新宽度重算）
        PositionDialogCard(DialogKind.Start);
        var maxCardHeight = DialogCard.MaxHeight;

        // 第二段：用卡片内容宽度重新量自然高（文本按最终宽度折行），封顶到锚定可用高度
        content.Measure(new Windows.Foundation.Size(Math.Max(120, cardWidth - StartDialogPadding * 2), double.PositiveInfinity));
        var naturalHeight = content.DesiredSize.Height;
        // 无标题行：卡片上下留白 = DialogCard 20×2 + Card 20×2 = 80
        var allowed = Math.Max(120, maxCardHeight - StartDialogPadding * 2);
        scroll.MaxHeight = Math.Min(naturalHeight, allowed);
    }

    private void ShowDialog(DialogKind kind)
    {
        // 切弹窗时收起行情品种 / 策略弹层，避免遮罩叠在记录列表上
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
        // 账户信息 / 快速开始弹窗不要标题行：点遮罩空白即可关闭（同 mac 壳）
        var showDialogHeader = kind != DialogKind.Account && kind != DialogKind.Start;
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
            // 快速开始：内层 Card 也是 12，两层合计 24（与 mac 壳一致）
            DialogKind.Start => new Thickness(12),
            _ => new Thickness(20),
        };
        // 快速开始弹窗不要边框（其余入口弹窗保留）
        DialogCard.BorderThickness = kind == DialogKind.Start ? new Thickness(0) : new Thickness(1);
        DialogOverlay.Visibility = Visibility.Visible;
        // 模拟页快速开始的 ScrollViewer 高度由 FitStartDialog 按内容量出，每次打开先清掉旧约束
        if (!IsLive && kind == DialogKind.Start && Card.Child is ScrollViewer startScroll)
        {
            startScroll.MaxHeight = double.PositiveInfinity;
        }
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
    /// 「账户信息」弹窗宽高按内容自适应：先量内容自然宽（模拟页输入行为基准、指标卡片为星号列不撑宽），
    /// 据此定卡片宽度；再按最终宽度量内容自然高度，封顶到锚定弹窗可用高度，超出时表内滚动。
    /// 无标题行，不需要扣标题行高度。
    /// </summary>
    private void FitAccountDialog()
    {
        if (_activeDialog != DialogKind.Account || _recordsView is null) return;
        var padding = DialogCard.Padding;

        // 第一段：量内容自然宽。指标卡片里的星号列会撑满测量宽，量不出自然宽，
        // 因此只拿自然宽的那部分做基准：用户信息输入行（模拟页）+ 说明文案（限宽折行），
        // 指标卡片按固定下限兜底（AccountDialogMinWidth）。
        var maxWidth = Math.Max(AccountDialogMinWidth, Math.Min(AccountDialogMaxWidth, availableHostWidth()));
        var probeWidth = maxWidth - padding.Left - padding.Right;
        var naturalWidth = AccountDialogMinWidth - padding.Left - padding.Right;
        if (!IsLive && AccountEditorPanel.Parent is not null)
        {
            AccountEditorPanel.Measure(new Windows.Foundation.Size(probeWidth, double.PositiveInfinity));
            naturalWidth = Math.Max(naturalWidth, AccountEditorPanel.DesiredSize.Width);
        }
        AccountHelpNote.Measure(new Windows.Foundation.Size(AccountHelpWrapWidth, double.PositiveInfinity));
        naturalWidth = Math.Max(naturalWidth, AccountHelpNote.DesiredSize.Width);
        // 卡片宽度 = 内容自然宽 + 左右内边距，钳在上下限之间
        var cardWidth = Math.Clamp(naturalWidth + padding.Left + padding.Right,
            AccountDialogMinWidth, maxWidth);
        if (Math.Abs(DialogCard.Width - cardWidth) > 0.5)
        {
            DialogCard.Width = cardWidth;
            // 宽度变了重新定位（水平锚定与可用高度都按新宽度重算）
            PositionDialogCard(DialogKind.Account);
        }

        // 第二段：用最终内容宽重新量自然高度（文本按最终宽度折行），封顶到锚定可用高度
        var contentWidth = Math.Max(120, cardWidth - padding.Left - padding.Right);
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

    /// <summary>视口可用宽（窗口宽减去两侧留白 16×2），失败时退回最小卡片宽</summary>
    private double availableHostWidth()
    {
        var host = DialogOverlay.XamlRoot?.Size
            ?? new Windows.Foundation.Size(DialogOverlay.ActualWidth, DialogOverlay.ActualHeight);
        return Math.Max(AccountDialogMinWidth, host.Width - 32);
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
        // 遮罩顶边让出入口行，避免挡住「成交明细」按钮本身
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
    /// 入口弹窗卡片定位：账户信息 / 快速开始 / 当日委托锚定到入口按钮下方（横向按按钮所在半区决定展开方向（左半区向右展开、右半区向左展开），
    /// 窗口矮时收缩卡片高度，不把顶边上推到按钮上方），统计分析内容高且宽，维持水平居中靠上。
    /// 与 mac 壳 anchoredDialogLayout 同口径。
    /// </summary>
    private void PositionDialogCard(DialogKind kind)
    {
        var anchorButton = kind switch
        {
            DialogKind.Start => StartEntryButton,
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
        var hostSize = DialogOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            DialogOverlay.ActualWidth, DialogOverlay.ActualHeight);
        // 宽度取卡片当前值（ShowDialog / FitStartDialog 会设），否则锚定会按旧宽度算左边界；
        // 窗口不够宽时把卡片宽度一并收窄（不改写 DialogCard.Width 会右侧溢出）
        var cardWidth = double.IsNaN(DialogCard.Width) || DialogCard.Width <= 0
            ? DialogWidthOf(kind)
            : DialogCard.Width;
        var fitWidth = Math.Max(margin * 2 + 120, hostSize.Width - margin * 2);
        if (cardWidth > fitWidth)
        {
            cardWidth = fitWidth;
            DialogCard.Width = cardWidth;
        }
        // 账户信息 / 快速开始内容较高，上限 700（对齐 mac anchoredDialogLayout.accountCardMaxHeight）
        var maxCardHeight = 700;

        var transform = anchorButton.TransformToVisual(DialogOverlay);
        var button = transform.TransformBounds(
            new Windows.Foundation.Rect(0, 0, anchorButton.ActualWidth, anchorButton.ActualHeight));

        // 左半区向右展开、右半区向左展开，贴住按钮朝窗口中间
        var left = PopupAnchorLayout.Left(button, cardWidth, hostSize.Width, margin);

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
        // 下载浮层是从快速开始弹窗里打开的：入口弹窗关闭时一并收起
        HideDownloadLinks();
    }

    /// <summary>「账户信息」弹窗的主体在第一次打开时创建（模拟页顶部先放用户信息输入区）</summary>
    private void EnsureRecordsView()
    {
        if (_recordsView is not null)
        {
            return;
        }
        if (!IsLive && AccountEditorPanel.Parent is null)
        {
            RecordsPanel.Children.Add(AccountEditorPanel);
            RecordsPanel.Children.Add(new Microsoft.UI.Xaml.Shapes.Rectangle { Height = 1 });
            // 输入区内容变化（提示行出现等）同样要重新按内容量高
            AccountEditorPanel.SizeChanged += (_, _) =>
            {
                if (_activeDialog == DialogKind.Account)
                {
                    FitAccountDialog();
                }
            };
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
        foreach (var button in new[] { StartEntryButton, KlineSymbolEntryButton, StrategyEntryButton, AccountEntryButton, EntryMoreButton, TradeDetailRevealButton, ShowTradeToggle, OldContractToggle })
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
        OldContractIcon.Foreground = Brush(ThemeTokens.IconManual(Host.IsDark));
        TradeDetailRevealIcon.Foreground = Brush(ThemeTokens.IconDesign(Host.IsDark));
        // 胶囊内的文字显式上色：Content 换成自绘 StackPanel 后不再从 Button.Foreground 继承
        foreach (var label in new[] { StartEntryLabel, AccountEntryLabel,
                                     KlineSymbolEntryLabel, StrategyEntryLabel, TradeDetailRevealLabel })
        {
            label.Foreground = Brush(Palette.Ink);
        }
        // 显示交易 / 非主力合约：文字开关文案与开/关配色随主题刷新
        RefreshShowTradeLabel();
        RefreshOldContractLabel();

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
        Card.BorderThickness = new Thickness(0);

        // 快速开始引导正文：比正文令牌（12）大一档，引导卡片要能舒服地读
        foreach (var text in new[] { Intro, Step1, Step2, Step3, Step4, Step5 })
        {
            text.Foreground = Brush(Palette.Ink);
            text.FontSize = StartGuideFontSize;
        }
        // 第 1 – 5 步「点这里」链接：主题蓝（与文档/外链同色）
        Step1Link.Foreground = new SolidColorBrush(ThemeTokens.Link);
        Step2Link.Foreground = new SolidColorBrush(ThemeTokens.Link);
        Step3Link.Foreground = new SolidColorBrush(ThemeTokens.Link);
        Step4Link.Foreground = new SolidColorBrush(ThemeTokens.Link);
        Step5Link.Foreground = new SolidColorBrush(ThemeTokens.Link);

        UpdateAccountHint();
        // 账户信息弹窗顶部用户信息输入区：说明 / 测试连接按钮随主题
        AccountHelpNote.Foreground = Brush(Palette.Dim);
        AccountTestButton.Foreground = Brush(Palette.Primary);

        foreach (var label in new[] { PhoneLabel, PasswordLabel })
        {
            label.Foreground = Brush(Palette.Ink);
            label.FontSize = 12;
        }
        PhoneBox.Background = Brush(Palette.InputBg);
        PhoneBox.BorderBrush = Brush(Palette.Hairline);
        PhoneBox.Foreground = Brush(Palette.Ink);
        PasswordFrame.Background = Brush(Palette.InputBg);
        PasswordFrame.BorderBrush = Brush(Palette.Hairline);
        TestHint.Foreground = Brush(Palette.Dim);
        // 弹窗在独立的 popup 根下，不继承页面根的主题，需要单独指定
        if (_tokenRecordsDialog is not null)
        {
            _tokenRecordsDialog.RequestedTheme = Host.IsDark ? ElementTheme.Dark : ElementTheme.Light;
        }
        // 注册 / 下载浮层画在页面内（不是 ContentDialog），直接按 Palette 上色
        DownloadLinksCard.Background = Brush(Palette.Card);
        DownloadLinksCard.BorderBrush = Brush(Palette.Hairline);

        // 行情品种弹层画在页面内（不是 ContentDialog），直接按 Palette 上色
        KlineSymbolDialogCard.Background = Brush(Palette.Card);
        KlineSymbolDialogCard.BorderBrush = Brush(Palette.Hairline);
        KlineSymbolDialogClose.Foreground = Brush(Palette.Primary);
        KlineSymbolDialogClose.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        KlineSymbolDialogClose.BorderBrush = Brush(Palette.Hairline);
        KlineSymbolDialogDivider.Fill = Brush(Palette.Divider);
        KlineSymbolDialogNote.Foreground = Brush(Palette.Dim);

        // 交易策略弹层：无标题行（与账户信息弹窗同款），卡片内直接铺内容
        StrategyDialogCard.Background = Brush(Palette.Card);
        StrategyDialogCard.BorderBrush = Brush(Palette.Hairline);
        StrategyDialogDivider.Fill = Brush(Palette.Divider);
        StrategyMultiplierNote.Foreground = Brush(Palette.Dim);
        _strategyDialogKey = "";
        UpdateStrategyMultiplierDisplay();

        BuildLinks();
        BuildDownloadLinks();
        UpdateEyeButton();
        UpdatePasswordMask();
        RefreshTokenRecordsIfOpen();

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
        RefreshStrategyEntryLabel();
        RefreshTokenRecordsIfOpen();
        AccountTestButton.Content = _testing ? "测试中..." : "测试连接";
        AccountTestButton.IsEnabled = !_testing;
    }

    // -------- 账户（手机号 / 密码，输入完成即保存）--------

    /// <summary>第 2 步自动保存的结果提示：成功绿 / 失败红，空文案不显示</summary>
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
        var lotMult = ParseMultiplier(_lotMultiplier.Length == 0 ? "1" : _lotMultiplier);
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
    }

    // -------- 仓位乘数（策略弹层里调整；账户未建立时随第 2 步首次保存一并提交）--------

    /// <summary>本地暂存的乘数（策略弹层里调整时用，账户未建立时随第 2 步首次保存一并提交）</summary>
    private string _lotMultiplier = "1";

    /// <summary>
    /// 解析乘数：留空按默认值 1（新账户的初始值），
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

    /// <summary>乘数改值即保存（策略弹层里改值走这里）：只提交 lot_multiplier，其余字段沿用已有值。</summary>
    private async void SaveMultiplierIfChanged()
    {
        _multiplierSaving++;
        // 连点加减号会连发多次保存：排队发送，保证最后落库的是框里的最新值
        await _multiplierSaveLock.WaitAsync();
        try
        {
            var sim = State.Accounts.FirstOrDefault(a => a.Kind == "sim");
            if (sim is null)
            {
                // 账户尚未建立：值暂存在本地，随第 2 步首次保存一并提交
                HideStrategyMultiplierHint();
                return;
            }
            var mult = ParseMultiplier(_lotMultiplier);
            if (sim.LotMultiplier == mult)
            {
                HideStrategyMultiplierHint();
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
                ShowStrategyMultiplierHint("已保存", isError: false);
            }
            else
            {
                ShowStrategyMultiplierHint(error, isError: true);
            }
        }
        finally
        {
            _multiplierSaveLock.Release();
            _multiplierSaving--;
        }
    }

    private void ShowStrategyMultiplierHint(string message, bool isError)
    {
        StrategyMultiplierHint.Text = message;
        StrategyMultiplierHint.Foreground = isError ? Brush(Palette.Danger) : Brush(Palette.Success);
        StrategyMultiplierHint.Visibility = Visibility.Visible;
    }

    private void HideStrategyMultiplierHint()
    {
        StrategyMultiplierHint.Visibility = Visibility.Collapsed;
    }

    // -------- Token（第 3 步「点这里」打开申请记录弹窗；未申请时弹窗里提供申请按钮）--------

    /// <summary>Token 说明文案（原第 3 步问号内容，现显示在申请记录弹窗里；与 mac 壳逐字一致）</summary>
    private const string TokenHelpText =
        "客户端连接服务器需要有效的 Token。点「申请 Token」直接向服务器提交申请，"
        + "等待审批通过后客户端会自动领取并保存；申请记录在下方查看。";

    /// <summary>第 3 步 Token 记录的三种状态：可直接申请 / 已提交待审核 / 已有生效 Token</summary>
    private enum TokenCapsuleState
    {
        NotApplied,
        Pending,
        Active,
    }

    /// <summary>当前 Token 状态（决定弹窗里是否显示「申请 Token」按钮）：已申请过就不再重复提交。</summary>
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

    /// <summary>申请 Token（Token 申请记录弹窗里未申请时的按钮）：提交后由状态事件刷新按钮可见性。</summary>
    private async void RequestTokenFromDialog()
    {
        if (_tokenRequesting)
        {
            return;
        }
        _tokenRequesting = true;
        RefreshTransientState();
        try
        {
            // 走与后端 Token 申请相同的入口：说明留默认值（结果由状态事件刷新到记录弹窗）
            await State.RequestTokenResultAsync("iTrader 智能交易系统");
        }
        finally
        {
            _tokenRequesting = false;
            RefreshTransientState();
        }
    }

    /// <summary>
    /// Token 申请记录弹窗开着时同步重建（审批状态变化 / 换主题）。
    /// 快速开始弹窗只做引导，不再检查、也不展示 Token 状态。
    /// </summary>
    private void RefreshTokenRecordsIfOpen()
    {
        if (_tokenRecordsDialogOpen)
        {
            RenderTokenRecords();
        }
    }

    /// <summary>Token 申请记录弹窗：展示状态 / 说明 / 记录；未申请时底部提供「申请 Token」按钮。</summary>
    private void BuildTokenRecordsDialog()
    {
        TokenRecordsStatus = new TextBlock
        {
            FontSize = 12,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap,
        };
        // 原第 3 步问号里的说明：随弹窗展示
        TokenRecordsNote = new TextBlock
        {
            Text = TokenHelpText,
            FontSize = 12,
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
        // 未申请时的申请入口（原第 3 步胶囊点文字即申请的能力移到弹窗里）
        TokenRecordsApplyButton = new Button
        {
            Content = "申请 Token",
            FontSize = 12,
            MinHeight = 32,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(8),
            HorizontalAlignment = HorizontalAlignment.Right,
        };
        TokenRecordsApplyButton.Click += (_, _) => RequestTokenFromDialog();

        var content = new StackPanel { Spacing = 12, Width = 460 };
        // 标题行自己画在内容顶部：只有这样才能把「刷新状态」「关闭」和标题放进同一行
        content.Children.Add(BuildTokenRecordsTitleRow());
        content.Children.Add(TokenRecordsStatus);
        content.Children.Add(TokenRecordsNote);
        content.Children.Add(TokenRecordsDivider);
        content.Children.Add(TokenRecordsEmptyHint);
        // 记录多时弹窗内滚动，避免窗口被撑高
        content.Children.Add(new ScrollViewer { Content = TokenRecordsPanel, MaxHeight = 320 });
        content.Children.Add(TokenRecordsApplyButton);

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
        TokenRecordsNote.Foreground = Brush(Palette.Dim);
        TokenRecordsDivider.Fill = Brush(Palette.Divider);
        // 未申请时显示「申请 Token」按钮；申请中置灰；已申请隐藏
        var state = CurrentTokenState();
        TokenRecordsApplyButton.Visibility = state == TokenCapsuleState.NotApplied
            ? Visibility.Visible
            : Visibility.Collapsed;
        TokenRecordsApplyButton.IsEnabled = !_tokenRequesting;
        TokenRecordsApplyButton.Content = _tokenRequesting ? "申请中..." : "申请 Token";
        TokenRecordsApplyButton.Foreground = Brush(Palette.Primary);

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

    // -------- 引导文案与链接 --------

    private void BuildLinks()
    {
        Intro.Text = "在开始实盘交易之前，您应该通过 1-3 个月的模拟交易建立信心。\n\n我们支持快期的模拟交易，您需要：";
        // 第 1 步「点这里」：点击打开注册 / 下载弹窗（官网注册地址 + 下载地址）
        BuildStep1Link();
        // 第 2 步「点这里」：点击打开账户信息弹窗（用户信息输入与说明都在弹窗里）
        BuildStep2Link();
        // 第 3 步「点这里」：点击打开 Token 申请记录弹窗（说明与申请按钮都在弹窗里）
        BuildStep3Link();
        // 第 4 步「点这里」：点击等同页顶行情品种按钮——先关快速开始弹窗再开行情品种弹层
        BuildStep4Link();
        // 第 5 步「点这里」：点击等同页顶交易策略按钮——先关快速开始弹窗再开策略弹层
        BuildStep5Link();
    }

    /// <summary>第 1 步「点这里」链接：主题蓝下划线，点击打开注册 / 下载弹窗。</summary>
    private void BuildStep1Link()
    {
        Step1Link.Inlines.Clear();
        Step1Link.FontSize = 12;
        var link = new Hyperlink { Foreground = new SolidColorBrush(ThemeTokens.Link) };
        link.Inlines.Add(new Run { Text = "点这里" });
        link.Click += (_, _) => ShowDownloadLinks();
        Step1Link.Inlines.Add(link);
    }

    /// <summary>第 2 步「点这里」链接：主题蓝下划线，点击打开账户信息弹窗（先关快速开始弹窗）。</summary>
    private void BuildStep2Link()
    {
        Step2Link.Inlines.Clear();
        Step2Link.FontSize = 12;
        var link = new Hyperlink { Foreground = new SolidColorBrush(ThemeTokens.Link) };
        link.Inlines.Add(new Run { Text = "点这里" });
        link.Click += (_, _) => ShowDialog(DialogKind.Account);
        Step2Link.Inlines.Add(link);
    }

    /// <summary>第 3 步「点这里」链接：主题蓝下划线，点击打开 Token 申请记录弹窗。</summary>
    private void BuildStep3Link()
    {
        Step3Link.Inlines.Clear();
        Step3Link.FontSize = 12;
        var link = new Hyperlink { Foreground = new SolidColorBrush(ThemeTokens.Link) };
        link.Inlines.Add(new Run { Text = "点这里" });
        link.Click += async (_, _) =>
        {
            await ShowTokenRecordsAsync();
        };
        Step3Link.Inlines.Add(link);
    }

    /// <summary>第 4 步「点这里」链接：主题蓝下划线，点击走行情品种弹层（不打开浏览器）。</summary>
    private void BuildStep4Link()
    {
        Step4Link.Inlines.Clear();
        Step4Link.FontSize = 12;
        var link = new Hyperlink { Foreground = new SolidColorBrush(ThemeTokens.Link) };
        link.Inlines.Add(new Run { Text = "点这里" });
        link.Click += (_, _) =>
        {
            HideDialog();
            ShowKlineSymbolDialog();
        };
        Step4Link.Inlines.Add(link);
    }

    /// <summary>第 5 步「点这里」链接：主题蓝下划线，点击走策略弹层（不打开浏览器）。</summary>
    private void BuildStep5Link()
    {
        Step5Link.Inlines.Clear();
        Step5Link.FontSize = 12;
        var link = new Hyperlink { Foreground = new SolidColorBrush(ThemeTokens.Link) };
        link.Inlines.Add(new Run { Text = "点这里" });
        link.Click += (_, _) =>
        {
            HideDialog();
            ShowStrategyDialog();
        };
        Step5Link.Inlines.Add(link);
    }

    // -------- 步骤 1 的注册 / 下载浮层（官网注册地址 + 手机端 / App Store / Windows 链接）--------

    /// <summary>浮层宽度（与 mac 壳 downloadLinksWidth 一致）：App Store 那行链接最长，窄了会折行</summary>
    private const double DownloadLinksWidth = 660;
    /// <summary>浮层与「点这里」链接的竖直间距（与 mac 壳 downloadLinksGap 一致）</summary>
    private const double DownloadLinksGap = 8;
    /// <summary>浮层距视口左 / 右 / 下边缘的最小留白（与 mac 壳 downloadLinksEdge 一致）</summary>
    private const double DownloadLinksEdge = 16;

    /// <summary>
    /// 浮层内容只在构造时建一次：四行链接（配色随主题，链接文字在主题切换时重建）。
    /// 无标题行，字号取快速开始引导正文（14）、行距取引导步骤间距（12）。
    /// </summary>
    private void BuildDownloadLinksOverlay()
    {
        LinkRegister = new TextBlock { IsTextSelectionEnabled = true, TextWrapping = TextWrapping.Wrap };
        LinkMobile = new TextBlock { IsTextSelectionEnabled = true, TextWrapping = TextWrapping.Wrap };
        LinkAppStore = new TextBlock { IsTextSelectionEnabled = true, TextWrapping = TextWrapping.Wrap };
        LinkWindows = new TextBlock { IsTextSelectionEnabled = true, TextWrapping = TextWrapping.Wrap };
        DownloadLinksBody.Children.Clear();
        DownloadLinksBody.Children.Add(LinkRegister);
        DownloadLinksBody.Children.Add(LinkMobile);
        DownloadLinksBody.Children.Add(LinkAppStore);
        DownloadLinksBody.Children.Add(LinkWindows);
        DownloadLinksCard.SizeChanged += (_, _) => PositionDownloadLinksOverlay();
    }

    private void OnDownloadLinksScrimTapped(object sender,
        Microsoft.UI.Xaml.Input.TappedRoutedEventArgs e) => HideDownloadLinks();

    /// <summary>打开注册 / 下载浮层（第 1 步「点这里」触发）：锚定在该链接下方</summary>
    private void ShowDownloadLinks()
    {
        _downloadLinksShown = true;
        DownloadLinksOverlay.Visibility = Visibility.Visible;
        PositionDownloadLinksOverlay();
        // 焦点移到浮层根，Esc 才能收到（同策略浮层；留在第 1 步链接上时 Esc 冒泡不到这里）
        DownloadLinksOverlay.Focus(FocusState.Programmatic);
    }

    /// <summary>Esc 关闭注册 / 下载浮层（对齐 mac 的 .onExitCommand）</summary>
    private void OnDownloadLinksKeyDown(object sender, Microsoft.UI.Xaml.Input.KeyRoutedEventArgs e)
    {
        if (e.Key == Windows.System.VirtualKey.Escape)
        {
            HideDownloadLinks();
            e.Handled = true;
        }
    }

    private void HideDownloadLinks()
    {
        if (!_downloadLinksShown) return;
        _downloadLinksShown = false;
        DownloadLinksOverlay.Visibility = Visibility.Collapsed;
    }

    /// <summary>
    /// 浮层定位：锚定第 1 步「点这里」链接下方 8pt，水平按链接所在半区决定展开方向（左半区向右展开、右半区向左展开）并钳回视口；
    /// 下方空间不足时上收，保证整张卡片留在视口内（与 mac downloadLinksLayout 同口径）。
    /// </summary>
    private void PositionDownloadLinksOverlay()
    {
        var hostSize = DownloadLinksOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            DownloadLinksOverlay.ActualWidth, DownloadLinksOverlay.ActualHeight);
        var width = Math.Min(DownloadLinksWidth, Math.Max(hostSize.Width - DownloadLinksEdge * 2, 320));
        DownloadLinksCard.Width = width;

        var transform = Step1Link.TransformToVisual(DownloadLinksOverlay);
        var link = transform.TransformBounds(
            new Windows.Foundation.Rect(0, 0, Step1Link.ActualWidth, Step1Link.ActualHeight));

        var left = PopupAnchorLayout.Left(link, width, hostSize.Width, DownloadLinksEdge);

        // 卡片高度按内容量（链接折行时随之加高），据此决定是否需要上收
        DownloadLinksCard.Measure(new Windows.Foundation.Size(width, double.PositiveInfinity));
        var cardHeight = Math.Max(DownloadLinksCard.DesiredSize.Height, 40);
        var maxTop = Math.Max(DownloadLinksEdge, hostSize.Height - cardHeight - DownloadLinksEdge);
        var top = Math.Min(link.Bottom + DownloadLinksGap, maxTop);
        DownloadLinksCard.Margin = new Thickness(left, top, 0, 0);
    }

    /// <summary>下载浮层里的四行链接：构建时与主题切换时各重建一次</summary>
    private void BuildDownloadLinks()
    {
        if (LinkRegister is null)
        {
            return;
        }
        SetLink(LinkRegister, "官网注册：", UrlRegister);
        SetLink(LinkMobile, "手机端：", UrlMobile);
        // App Store 是手机端 iOS 渠道的子项，保留 Qt 版的 4 空格缩进
        SetLink(LinkAppStore, "    App Store：", UrlAppStore);
        SetLink(LinkWindows, "Windows：", UrlWindows);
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

    /// <summary>链接行：前缀与链接同用快速开始的正文色（Ink），链接为主题蓝下划线（点击走系统浏览器）；
    /// 字号取快速开始引导正文（14）与之对齐</summary>
    private void SetLink(TextBlock block, string prefix, string url)
    {
        block.Inlines.Clear();
        block.FontSize = StartGuideFontSize;
        block.Inlines.Add(new Run { Text = prefix, Foreground = Brush(Palette.Ink) });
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

    private string StrategyHintText()
    {
        if (State.StrategiesFetching) return "正在获取策略...";
        if (StrategyErrorText().Length > 0) return "";
        if (State.ServerStrategies.Count > 0) return "";
        return "尚未获取策略";
    }

    /// <summary>策略获取失败的错误详情（空串 = 没失败）：弹层里另起一行红字显示在「获取策略失败：」下方</summary>
    private string StrategyErrorText() => AppState.FetchFailureDetail(State.StrategiesMessage);

    /// <summary>品种说明文案（原快速开始第 5 步问号内容）：显示在行情品种弹窗下部</summary>
    private string SymbolHelpText()
    {
        var note = "提示：模拟帐户不支持组合/套利和期权交易，仅国内商品和股指国债。";
        if (State is not null && State.ServerSymbols.Count > 0)
        {
            note += $"\n共 {State.ServerSymbols.Count} 个品种，选择一个订阅，选中即生效";
        }
        return note;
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
            if (_multiplierSaving == 0)
            {
                _lotMultiplier = Math.Max(1, sim.LotMultiplier).ToString();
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
            // 密码留空时由后端沿用已存密码；验证结果直接显示在输入区下方
            var message = await State.TestTqAuthAsync(account, CurrentPassword, sim?.Id);
            SetTestHint(message, isError: message.StartsWith("连接失败"));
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
