using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using System.Globalization;
using Windows.Foundation;
using Windows.UI;
using XTrader.Shell.Core;
using XTrader.Shell.State;
using XTrader.Shell.Theme;

namespace XTrader.Shell.Views;

/// <summary>
/// 行情 K 线图（无底色，透出页面背景）：蜡烛主图 + 成交量副图 + 底部时间轴 +
/// 左侧价格/成交量两档标注 + 右缘最新价/量 + 左上周期 / 右上缩放。
///
/// 客户端只画 K 线原始数据与本账户成交标记（开仓价虚线 / 开平交易连线），
/// 不做任何策略指标计算。数据与订阅状态来自 <see cref="AppState"/>，数据到达后调
/// <see cref="Redraw"/>；绘制元素每次清空重建（约千级 Shape，事件节流 ~1 秒一次，可承受）。
/// 底色与文字随深浅主题走（<see cref="ChartPalette"/>），K 线红涨绿跌为固定色。
/// </summary>
internal sealed class KlineChart : Grid
{
    private bool _dark;
    // 比例：左右各留一档标注区（左画高低刻度、右画最新价/量），中间为蜡烛区
    private const double AxisWidth = 58;
    private const double TimeAxisHeight = 12; // 底部时间轴（日期贴底缘，图形整体下移）
    private const double LeftInset = 8;   // 蜡烛区左缘留白（左标注区内侧）
    private const double RightInset = 8;  // 蜡烛区右缘留白（右标注区内侧）

    private const double DefaultCandleWidth = 4.343;
    // 价格区上下留白：原 6pt 顶部显得空，收到 2pt 让蜡烛更贴近顶部刻度线（与 mac 端一致）
    private const double PriceTopInset = 2;
    // 下限 0.2：让「全景」能把全部 4000 根铺进图宽（约 0.31/根），与 mac 端一致；
    // 1 点/根在 5 分钟档只能回看约 20 个交易日，仍看不到更早的交易连线
    private const double MinCandleWidth = 0.2;
    private const double MaxCandleWidth = 16;
    // 缩放圆钮组尺寸（两枚 24 圆钮 + 8 间距），与 mac 端同一口径
    private const double ZoomGroupHeight = 24 * 2 + 8;

    private readonly AppState _state;
    private readonly Canvas _plot = new();
    // 缩放控件宿主：高度锁定为价格区（最高/最低价之间），内部纵向居中
    private readonly Grid _zoomHost = new();
    private readonly List<Button> _klinePeriodButtons = new();
    private readonly List<Button> _fitButtons = new();
    /// <summary>全景 / 重置药丸（文字取主色，其余周期档位取次要文字色）</summary>
    private readonly HashSet<Button> _primaryTextChips = new();
    private readonly List<Button> _zoomButtons = new();
    // 周期 / 全景 / 重置：构建与样式维护留在本类，控件本身交给页面入口行承载
    // （入口行整行可拖拽排序，所以这里暴露的是「项」而不是固定容器）
    private readonly StackPanel _periodGroup = new()
    {
        Orientation = Orientation.Horizontal,
        Spacing = 2,
        HorizontalAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Center,
    };
    private Button? _fitAllButton;
    private Button? _resetButton;

    /// <summary>入口行周期项（五档整组作为一个可拖项）</summary>
    public FrameworkElement PeriodItem => _periodGroup;
    /// <summary>入口行「全景」项</summary>
    public Button FitAllItem => _fitAllButton!;
    /// <summary>入口行「重置」项</summary>
    public Button ResetItem => _resetButton!;
    private readonly TextBlock _overlayText = new()
    {
        FontSize = 12,
        HorizontalAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Center,
        Visibility = Visibility.Collapsed,
    };
    /// <summary>行情等待时的跃迁隧道动画（bars 为空且无错误时显示）</summary>
    private readonly TunnelLoadingView _loadingView = new()
    {
        HorizontalAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Center,
        IsHitTestVisible = false,
    };

    private double _candleWidth = ReadSavedCandleWidth();
    // 成交标记叠加层显隐：以顶栏开关为准，每次重绘读存档，切换时由顶栏触发重绘
    private bool _showTradeMarks = ReadSavedShowTradeMarks();
    // 非主力合约叠加显隐（换月后旧合约 K 线底层淡色显示 1 个月）：默认开，每次重绘读存档
    private bool _showOldContract = ReadSavedShowOldContract();
    /// 顶栏「显示交易」切换后触发，让所有图表实例按新偏好重绘
    public static event Action? TradeMarksVisibilityChanged;
    /// 入口行「非主力合约」切换后触发，让所有图表实例按新偏好重绘
    public static event Action? OldContractVisibilityChanged;
    /// 右键菜单「回到最新」：页面据此清掉明细表选中（照 server 的 onBackToLatest）
    public event Action? BackToLatestRequested;
    /// 右键菜单「品种」：页面据此打开页顶行情品种弹层（复用页顶弹层，锚在页顶按钮附近）
    public event Action? SymbolPickerRequested;
    /// 右键菜单「策略」：页面据此打开页顶交易策略弹层（复用页顶弹层，锚在页顶按钮附近）
    public event Action? StrategyPickerRequested;
    private double _plotWidth;
    private double _plotHeight;
    // 视口偏移：右端往左移的根数（0 = 跟随最新）；跳转历史位置或拖拽平移后 > 0
    private int _endOffset;
    // 指针拖拽平移状态（小幅按住仍按悬停处理）
    private bool _pointerDown;
    private bool _panning;
    private bool _pointerCaptured;
    private Windows.Foundation.Point _pressPoint;
    private int _pressOffset;
    private int _panLastOffset = -1;
    // 十字光标：单击切换显隐（ShellPrefs 持久化），悬停位置吸附最近根与该根 OHLC
    private bool _crosshairOn = ReadSavedCrosshair();
    private Windows.Foundation.Point? _crosshairPoint;
    // 键盘移动光标时鼠标可能已离开画布：此时 PointerExited 不清坐标，避免光标随焦点丢失
    private bool _crosshairKeyboardActive;
    // 上次悬停/键盘定位到的可见根下标：鼠标移出清坐标后，方向键从此处继续而非跳到最右
    private int? _crosshairAnchorIdx;
    // 当前悬停命中的历史三角形（成交 id）；鼠标移开即失效。本单持仓三角形不参与
    private string? _hoveredLineId;
    // 明细表单击选中的历史三角形（平仓成交 id）：与 hover 共用同一套高亮/指示线渲染，
    // 鼠标悬停命中其它三角形时由 hover 临时接管，移开后恢复
    private string? _selectedLineId;
    // 实际显示 hover 态的三角形：鼠标命中优先，否则回退到表格选中
    private string? HighlightedLineId => _hoveredLineId ?? _selectedLineId;
    // 缓存当前视口的历史三角形几何（与 Redraw 同一口径），供悬停命中检测
    private IReadOnlyList<(string Id, Point Open, Point Close, Point Right)> _hitTriangles = Array.Empty<(string, Point, Point, Point)>();
    // 当前悬停命中的失败标记（signal_id）：加粗 + 近似标注；鼠标移开即失效
    private string? _hoveredFailedId;
    // 缓存当前视口的失败标记几何（与 Redraw 同一口径），供悬停与点击命中
    private IReadOnlyList<(string Id, Point Center)> _hitFailedMarks = Array.Empty<(string, Point)>();
    // 悬停重绘节流：仅吸附根或价格档变化才重绘，避免 PointerMoved 每次重建千级 Shape
    private int _crossLastIdx = -1;
    private double? _crossLastPrice;

    /// <summary>K 线当前显示的目标合约（EffectiveKlineSymbol）：品种码始终是品种码，
    /// 看实际合约时 ContractSymbol 非空（叠加层精确匹配它），看主连/裸码时为 null。</summary>
    private string KlineVarietyCode => ChartTool.Variety(_state.EffectiveKlineSymbol);

    private string? KlineContractSymbol =>
        AppState.IsConcreteContract(_state.EffectiveKlineSymbol) ? _state.EffectiveKlineSymbol : null;

    public KlineChart(AppState state, bool dark)
    {
        _state = state;
        _dark = dark;
        _overlayText.Foreground = new SolidColorBrush(ChartPalette.DimText(_dark));
        // 透明底：透出页面背景；同时保证画布空白区参与指针命中（悬停 + 拖拽平移）
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        // 键盘左右移动十字光标：本控件需可聚焦；点击画布时取得焦点
        IsTabStop = true;
        KeyDown += OnChartKeyDown;

        // ---- 图区：Canvas + 错误/空态覆盖 + 左上周期 / 右上缩放 ----
        _plot.SizeChanged += (_, e) =>
        {
            _plotWidth = e.NewSize.Width;
            _plotHeight = e.NewSize.Height;
            // 平移/跳转历史时开仓价横线与盈亏三角形锚定视口外的最新一根，线段伸出画布；
            // Canvas 不裁剪子元素，须显式裁剪（与 mac 端 SwiftUI Canvas 自带裁剪一致）
            _plot.Clip = new RectangleGeometry { Rect = new Rect(0, 0, e.NewSize.Width, e.NewSize.Height) };
            Redraw();
        };

        // 顶栏「显示交易」切换 → 按新偏好重绘；Unloaded 时退订，避免切页后实例被事件长期持有
        Action onMarksChanged = () =>
        {
            _showTradeMarks = ReadSavedShowTradeMarks();
            Redraw();
        };
        TradeMarksVisibilityChanged += onMarksChanged;
        Unloaded += (_, _) => TradeMarksVisibilityChanged -= onMarksChanged;

        // 入口行「非主力合约」切换 → 按新偏好重绘（与显示交易同款订阅模式）
        Action onOldContractChanged = () =>
        {
            _showOldContract = ReadSavedShowOldContract();
            Redraw();
        };
        OldContractVisibilityChanged += onOldContractChanged;
        Unloaded += (_, _) => OldContractVisibilityChanged -= onOldContractChanged;

        // 全景 / 重置与周期组：按钮构建与配色留在本类，控件本身交给页顶入口行
        // （整行可拖拽排序，见 PeriodItem / FitAllItem / ResetItem）。
        // 全景 / 重置带彩色图标（对齐 mac：全景=青、重置=靛）；周期档位组保持纯文字。
        _fitAllButton = PeriodChip("全景", FitAllBars, "\uE740", ThemeTokens.IconManual(_dark));   // 全屏扩展
        _resetButton = PeriodChip("重置", () => { SetCandleWidth(DefaultCandleWidth); _endOffset = 0; },
                                  "\uE72C", ThemeTokens.IconDesign(_dark));                        // 刷新/重置
        _fitButtons.Add(_fitAllButton);
        _fitButtons.Add(_resetButton);

        foreach (var duration in KlineDuration.All)
        {
            var chip = new Button { Tag = duration.Code, MinHeight = 32 };
            chip.Click += OnKlinePeriodChipClick;
            chip.PointerEntered += (_, _) => SetupKlinePeriodChip(chip, chip.Tag is string c && c == _state.KlineDuration, true);
            chip.PointerExited += (_, _) => SetupKlinePeriodChip(chip, chip.Tag is string c && c == _state.KlineDuration, false);
            chip.Content = new TextBlock
            {
                Text = duration.Code.ToUpperInvariant(),
                FontSize = 12,
                VerticalAlignment = VerticalAlignment.Center,
            };
            _periodGroup.Children.Add(chip);
            _klinePeriodButtons.Add(chip);
        }

        // 缩放控件：左标注区、在可见区最高价/最低价两条标注线之间垂直居中、按钮在该区内水平居中。
        // 宿主高度 = 圆钮组高度，纵向位置由 Redraw 按价格几何写 Margin.Top
        var zoomPanel = new StackPanel
        {
            Orientation = Orientation.Vertical,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        _zoomButtons.Add(ZoomCircleButton("+", () => SetCandleWidth(_candleWidth + 2)));
        _zoomButtons.Add(ZoomCircleButton("−", () => SetCandleWidth(_candleWidth - 2)));
        foreach (var zoom in _zoomButtons) zoomPanel.Children.Add(zoom);
        _zoomHost.Width = AxisWidth;
        _zoomHost.Height = ZoomGroupHeight;
        _zoomHost.HorizontalAlignment = HorizontalAlignment.Left;
        _zoomHost.VerticalAlignment = VerticalAlignment.Top;
        _zoomHost.Children.Add(zoomPanel);

        var chartArea = new Grid();
        chartArea.Children.Add(_plot);
        chartArea.Children.Add(_loadingView);
        chartArea.Children.Add(_overlayText);
        chartArea.Children.Add(_zoomHost);
        // 透明画刷保证画布空白区也参与指针命中（悬停 + 拖拽平移）
        _plot.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        _plot.PointerPressed += OnPlotPointerPressed;
        _plot.PointerMoved += OnPlotPointerMoved;
        _plot.PointerReleased += OnPlotPointerReleased;
        _plot.PointerCaptureLost += OnPlotPointerCaptureLost;
        _plot.PointerExited += OnPlotPointerExited;
        _plot.RightTapped += OnPlotRightTapped;

        Children.Add(chartArea);
        RefreshKlinePeriodSelection();
    }

    private Button ZoomCircleButton(string label, Action action)
    {
        // 符号用几何线条而非 +/− 字形：字体行框上下不对称会让符号视觉偏下，Grid 居中的线条才是几何居中
        var glyph = new Grid
        {
            Width = 10,
            Height = 10,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        glyph.Children.Add(new Rectangle
        {
            Width = 10,
            Height = 1.5,
            Fill = new SolidColorBrush(ChartPalette.InfoText(_dark)),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        });
        if (label == "+")
        {
            glyph.Children.Add(new Rectangle
            {
                Width = 1.5,
                Height = 10,
                Fill = new SolidColorBrush(ChartPalette.InfoText(_dark)),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            });
        }

        var button = new Button
        {
            Content = glyph,
            Width = 24,
            Height = 24,
            MinWidth = 24,
            Padding = new Thickness(0),
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            CornerRadius = new CornerRadius(12),
            Background = new SolidColorBrush(ChartPalette.ZoomButtonFill(_dark, false)),
            BorderThickness = new Thickness(0),
        };
        // 默认模板的 PointerOver 会盖掉主题底色，这里自己管悬停提亮
        button.PointerEntered += (_, _) => button.Background = new SolidColorBrush(ChartPalette.ZoomButtonFill(_dark, true));
        button.PointerExited += (_, _) => button.Background = new SolidColorBrush(ChartPalette.ZoomButtonFill(_dark, false));
        button.Click += (_, _) => { action(); Redraw(); };
        return button;
    }

    /// <summary>蜡烛绘图区左右缘：左右各占一档标注区 + 缘留白，中间为蜡烛区</summary>
    private double PlotLeft => AxisWidth + LeftInset;
    private double PlotRight => _plotWidth - AxisWidth - RightInset;

    /// <summary>缩放圆钮组纵向定位：中心 y 钳在价格区内，写 Margin.Top（宿主高 = 圆钮组高）</summary>
    private void UpdateZoomHostTop(double centerY, double priceAreaBottom)
    {
        var halfHeight = ZoomGroupHeight / 2;
        var minY = 6 + halfHeight;
        var maxY = priceAreaBottom - 6 - halfHeight;
        var mid = minY <= maxY ? Math.Min(Math.Max(centerY, minY), maxY) : priceAreaBottom / 2;
        _zoomHost.Margin = new Thickness(0, Math.Max(0, mid - halfHeight), 0, 0);
    }

    /// <summary>视口可见根数（铺满蜡烛区）</summary>
    private int VisibleCount => Math.Max(1, (int)((PlotRight - PlotLeft) / _candleWidth));

    /// <summary>全部根铺满蜡烛区</summary>
    private void FitAllBars()
    {
        var plot = PlotRight - PlotLeft;
        if (_state.KlineBars.Count == 0 || plot <= 0)
        {
            return;
        }
        SetCandleWidth(plot / _state.KlineBars.Count);
        _endOffset = 0;
    }

    /// <summary>缩放级别写入：收敛到合法范围后生效并存档（跨启动记住用户调的缩放）</summary>
    private void SetCandleWidth(double width)
    {
        _candleWidth = Math.Min(MaxCandleWidth, Math.Max(MinCandleWidth, width));
        ShellPrefs.Set("kline.candleWidth", _candleWidth.ToString(CultureInfo.InvariantCulture));
    }

    /// <summary>读取存档的缩放级别；无存档或越界按默认</summary>
    private static double ReadSavedCandleWidth()
    {
        var saved = ShellPrefs.Get("kline.candleWidth");
        return double.TryParse(saved, NumberStyles.Float, CultureInfo.InvariantCulture, out var width)
            && width >= MinCandleWidth && width <= MaxCandleWidth
            ? width
            : DefaultCandleWidth;
    }

    /// <summary>读取成交标记显隐偏好；无存档按显示</summary>
    internal static bool ReadSavedShowTradeMarks()
    {
        return bool.TryParse(ShellPrefs.Get("kline.showTradeMarks"), out var show) ? show : true;
    }

    /// <summary>读取非主力合约叠加显隐偏好；无存档按显示（默认开）</summary>
    internal static bool ReadSavedShowOldContract()
    {
        return bool.TryParse(ShellPrefs.Get("kline.showOldContract"), out var show) ? show : true;
    }

    /// <summary>入口行切换「非主力合约」：写存档并通知所有图表实例重绘</summary>
    internal static void SetOldContractVisibility(bool show)
    {
        ShellPrefs.Set("kline.showOldContract", show.ToString());
        OldContractVisibilityChanged?.Invoke();
    }

    /// <summary>读取十字光标显隐偏好；无存档按隐藏</summary>
    private static bool ReadSavedCrosshair()
    {
        return bool.TryParse(ShellPrefs.Get("kline.crosshair"), out var on) && on;
    }

    /// <summary>顶栏切换「显示交易」：写存档并通知所有图表实例重绘</summary>
    internal static void SetTradeMarksVisibility(bool show)
    {
        ShellPrefs.Set("kline.showTradeMarks", show.ToString());
        TradeMarksVisibilityChanged?.Invoke();
    }

    /// <summary>数据或布局变化后重绘整个图区</summary>
    public void Redraw()
    {
        _plot.Children.Clear();
        _overlayText.Visibility = Visibility.Collapsed;
        _loadingView.Visibility = Visibility.Collapsed;
        // 无几何（错误/空数据）时缩放组回落到价格区高度中点
        UpdateZoomHostTop(
            (_plotHeight - (_plotHeight - TimeAxisHeight) * 0.24 - TimeAxisHeight) / 2,
            _plotHeight - (_plotHeight - TimeAxisHeight) * 0.24 - TimeAxisHeight);

        if (!string.IsNullOrEmpty(_state.KlineError) && _state.KlineError != AppState.KlineConnectingText)
        {
            _loadingView.Stop();
            _overlayText.Text = _state.KlineError;
            _overlayText.Visibility = Visibility.Visible;
            return;
        }
        var bars = _state.KlineBars;
        // 成交连线端点与开仓根定位都要按当前周期的秒数换算，周期档位由状态驱动
        var duration = KlineDuration.FromCode(_state.KlineDuration);
        if (bars.Count == 0)
        {
            if (_state.IsWaitingForQuotes)
            {
                _loadingView.Refresh(_dark, ChartPalette.FailedMark(_dark));
                _loadingView.SetTitle(AppState.KlineConnectingText);
                _loadingView.Start(_state.KlineWaitStartedAt ?? DateTime.UtcNow);
            }
            else
            {
                _loadingView.Stop();
                _overlayText.Text = "暂无行情数据";
                _overlayText.Visibility = Visibility.Visible;
            }
            return;
        }
        _loadingView.Stop();

        var plotLeft = PlotLeft;
        var plotRight = PlotRight;
        var plotWidth = plotRight - plotLeft;
        // 成交量带占绘图区（去掉时间轴）的 24%，与 server 回测图一致
        var volumeHeight = (_plotHeight - TimeAxisHeight) * 0.24;
        var priceAreaBottom = _plotHeight - volumeHeight - TimeAxisHeight;
        if (plotWidth <= 0 || priceAreaBottom <= 40)
        {
            return;
        }

        var visibleCount = Math.Max(1, (int)(plotWidth / _candleWidth));
        var start = Math.Max(0, bars.Count - visibleCount - _endOffset);
        var end = Math.Min(bars.Count, start + visibleCount);
        var offset = start;
        var visible = bars.Skip(start).Take(end - start).ToList();
        var bodyWidth = Math.Max(1, _candleWidth * 0.66);

        var marks = ChartTool.MarksFrom(_state.ActiveTradeHistory, KlineVarietyCode, KlineContractSymbol);
        // 本单三角形 / 开仓价线看真实持仓快照，不用「最后一笔成交是开仓」的启发式：
        // 主力换月后旧合约残仓仍在、或同时持多个合约时，启发式会把别的合约平仓误判为本单已结束。
        var openPositions = OpenPositions(marks);

        double priceLow = double.MaxValue, priceHigh = double.MinValue;
        foreach (var bar in visible)
        {
            if (bar.High is { } h) priceHigh = Math.Max(priceHigh, h);
            if (bar.Low is { } l) priceLow = Math.Min(priceLow, l);
        }
        // 价格轴标注取可见 K 线本身的裸高低（不含开仓价与连线端点，与 server 回测图一致）
        double candleHigh = priceHigh, candleLow = priceLow;
        // 旧合约叠加的可见段也并入价格值域：否则旧合约价格跑出新合约区间时
        // 会被裁到图外（淡色线看不见）
        if (_showOldContract && _state.OldBars.Count > 0)
        {
            var firstBarTime = bars[0].Datetime;
            foreach (var old in _state.OldBars)
            {
                if (old.Datetime < firstBarTime)
                {
                    continue;
                }
                var gidx = ChartTool.GlobalBarIndex(bars, old.Datetime);
                if (gidx < start || gidx >= end)
                {
                    continue;
                }
                if (old.High is { } oh) priceHigh = Math.Max(priceHigh, oh);
                if (old.Low is { } ol) priceLow = Math.Min(priceLow, ol);
            }
        }
        // 标记层隐藏时纵轴只按可见 K 线 + 最新价标注走，不被标记端点撑开。
        // 本单持仓三角：开仓根在视口左外时从视口左缘以开仓价起笔（不是插值），
        // 两端价（开仓价 / 最新收盘）都要并入，故用 ChartTradeRange.PositionRange 同口径；
        // 开仓根在视口右外（平移到开仓之前的历史）时不画三角，也不撑值域。
        if (_showTradeMarks && bars[^1].Close is { } posLastClose)
        {
            foreach (var pos in openPositions)
            {
                if (pos.OpenTimeMs is not { } openMs)
                {
                    continue;
                }
                var openIdx = ChartTool.GlobalBarIndex(bars, openMs);
                if (ChartTradeRange.PositionRange(
                        openIdx, pos.OpenPrice, bars.Count - 1, posLastClose, start, end) is { } r)
                {
                    priceHigh = Math.Max(priceHigh, r.High);
                    priceLow = Math.Min(priceLow, r.Low);
                }
            }
        }
        // 最新一根的收盘纳入值域（右缘最新价标注用）；平移/跳转历史时它在视口外、标注不画，也不撑值域
        if (end == bars.Count && bars[^1].Close is { } newestClose)
        {
            priceHigh = Math.Max(priceHigh, newestClose);
            priceLow = Math.Min(priceLow, newestClose);
        }
        // 已配对三角并入值域：只算视口内实际画出来的斜边部分（ChartTradeRange，与服务端
        // 0.4.125 同口径）。开仓根在视口外时不再把它的开仓价并入——否则横贯视口的老仓会把
        // 纵轴撑高数倍、K 线被压扁；竖边与底边越出视口的部分由绘图区 clip 掉。
        var lines = ChartTool.LinesFrom(_state.ActiveTradeHistory, KlineVarietyCode, bars, duration.Seconds, KlineContractSymbol)
            .Where(l => l.OpenIdx < end && l.CloseIdx >= start)
            .ToList();
        if (_showTradeMarks)
        {
            foreach (var line in lines)
            {
                if (ChartTradeRange.TradeRange(
                        line.OpenIdx, line.OpenPrice, line.CloseIdx, line.ClosePrice, start, end) is { } r)
                {
                    priceHigh = Math.Max(priceHigh, r.High);
                    priceLow = Math.Min(priceLow, r.Low);
                }
            }
        }
        // 失败标记：只在「显示交易」开着时出现（与成交标记同一个开关），价位也纳入值域，
        // 否则标记可能画在价格区外看不见
        var failedMarks = _showTradeMarks
            ? ChartTool.FailedMarksFrom(_state.ActiveFailedSignals, KlineVarietyCode, bars, duration.Seconds, KlineContractSymbol)
                .Where(m => m.BarIdx >= start && m.BarIdx < end)
                .ToList()
            : new List<ChartFailedMark>();
        foreach (var mark in failedMarks)
        {
            if (mark.Price is { } p)
            {
                priceHigh = Math.Max(priceHigh, p);
                priceLow = Math.Min(priceLow, p);
            }
        }
        if (priceHigh <= priceLow)
        {
            return;
        }
        var pad = (priceHigh - priceLow) * 0.08;
        priceHigh += pad;
        priceLow -= pad;

        double PriceY(double p) => PriceTopInset + (priceHigh - p) / (priceHigh - priceLow) * (priceAreaBottom - PriceTopInset * 2);
        double X(int i) => plotLeft + i * _candleWidth + _candleWidth / 2;
        // 缓存当前值域，供悬停吸附（PriceForCrosshair）用同一口径换算价格
        _crossPriceHigh = priceHigh;
        _crossPriceLow = priceLow;
        _crossPriceAreaBottom = priceAreaBottom;
        // 缩放圆钮组中心 y = 可见区最高价/最低价两条标注线的垂直中点，并钳在价格区内
        // （与 mac 端 zoomCenterY 同一口径）
        UpdateZoomHostTop((PriceY(candleHigh) + PriceY(candleLow)) / 2, priceAreaBottom);

        // ---- 价格网格与左轴两档标注（可见区 K 线本身的最高/最低价）----
        foreach (var value in new[] { candleHigh, candleLow })
        {
            var y = PriceY(value);
            _plot.Children.Add(new Line { X1 = AxisWidth, Y1 = y, X2 = plotRight + RightInset, Y2 = y, Stroke = new SolidColorBrush(ChartPalette.Grid(_dark)), StrokeThickness = 1 });
            _plot.Children.Add(new TextBlock
            {
                Text = ChartTool.FormatPrice(value),
                FontSize = 11,
                Foreground = new SolidColorBrush(ChartPalette.AxisText(_dark)),
                RenderTransform = new TranslateTransform { X = 4, Y = y - 7 },
            });
        }

        // ---- 换月旧合约叠加：在底层用淡色蜡烛把旧合约走势画出来（若隐若现），
        //      画在网格之后、一切其它元素之前，作为背景；新合约 K 线盖在上面。
        //      与服务端 LiveChartView（0.4.122）同一做法：旧合约根按 datetime 对齐
        //      到主连时间轴（GlobalBarIndex），窗口外的旧根不画（钳制会把它们堆在左缘）。
        //      形状裁进绘图区（同交易三角形）。 ----
        if (_showOldContract && _state.OldBars.Count > 0)
        {
            const double oldOpacity = 0.28;
            var oldBodyWidth = Math.Max(1, _candleWidth * 0.66);
            var firstBarTime = bars[0].Datetime;
            // Clip 依赖对象不可共享给多个 Shape（0.7.115 曾因此让整个 Redraw 中断）：每根旧蜡烛各建一个
            foreach (var old in _state.OldBars)
            {
                if (old.Open is not { } oo || old.Close is not { } oc)
                {
                    continue;
                }
                if (old.Datetime < firstBarTime)
                {
                    continue;
                }
                var gidx = ChartTool.GlobalBarIndex(bars, old.Datetime);
                if (gidx < start || gidx >= end)
                {
                    continue;
                }
                var x = plotLeft + (gidx - start) * _candleWidth + _candleWidth / 2;
                var color = new SolidColorBrush(oc >= oo ? ChartPalette.Up : ChartPalette.Down) { Opacity = oldOpacity };
                if (old.High is { } oh && old.Low is { } ol)
                {
                    _plot.Children.Add(new Line
                    {
                        X1 = x, Y1 = PriceY(oh), X2 = x, Y2 = PriceY(ol),
                        Stroke = color, StrokeThickness = 1,
                        Clip = new RectangleGeometry { Rect = new Rect(plotLeft, PriceTopInset, plotWidth, priceAreaBottom - PriceTopInset * 2) },
                    });
                }
                var top = PriceY(Math.Max(oo, oc));
                var bottom = PriceY(Math.Min(oo, oc));
                _plot.Children.Add(new Rectangle
                {
                    Width = oldBodyWidth,
                    Height = Math.Max(1, bottom - top),
                    Fill = color,
                    RenderTransform = new TranslateTransform { X = x - oldBodyWidth / 2, Y = top },
                    Clip = new RectangleGeometry { Rect = new Rect(plotLeft, PriceTopInset, plotWidth, priceAreaBottom - PriceTopInset * 2) },
                });
            }
        }

        // 历史三角形三边：斜边（配对开仓价→平仓价）+ 底边 + 竖边，统一用同一画笔描边，
        //      保证三边颜色/深浅完全一致。先加入画布，让蜡烛盖在上层保证可读 ----
        // 持仓区间横贯视口时端点在画布外（x 可为负或超右缘），而 Canvas 不裁剪子元素，
        // 会渗入左右轴区并越过首尾 K 线——形状各自带绘图区 Clip，只画到首尾 K 线为止
        double XGlobal(int idx) => X(idx - start);
        Rect PlotRect() => new Rect(plotLeft, PriceTopInset, plotWidth, priceAreaBottom - PriceTopInset * 2);
        var hitTriangles = new List<(string Id, Point Open, Point Close, Point Right)>();
        if (_showTradeMarks)
        {
            foreach (var line in lines)
            {
                var hovered = HighlightedLineId == line.Id;
                var edgeBrush = new SolidColorBrush(line.IsLong ? ChartPalette.Up : ChartPalette.Down) { Opacity = hovered ? 0.9 : 0.4 };
                var edgeThickness = hovered ? 2.5 : 1;
                var xO = XGlobal(line.OpenIdx);
                var xC = XGlobal(line.CloseIdx);
                var yO = PriceY(line.OpenPrice);
                var yC = PriceY(line.ClosePrice);
                hitTriangles.Add((line.Id, new Point(xO, yO), new Point(xC, yC), new Point(xC, yO)));
                _plot.Children.Add(new Line
                {
                    X1 = xO, Y1 = yO,
                    X2 = xC, Y2 = yC,
                    Stroke = edgeBrush, StrokeThickness = edgeThickness,
                    Clip = new RectangleGeometry { Rect = PlotRect() },
                });
                _plot.Children.Add(new Line
                {
                    X1 = xO, Y1 = yO,
                    X2 = xC, Y2 = yO,
                    Stroke = edgeBrush, StrokeThickness = edgeThickness,
                    Clip = new RectangleGeometry { Rect = PlotRect() },
                });
                _plot.Children.Add(new Line
                {
                    X1 = xC, Y1 = yC,
                    X2 = xC, Y2 = yO,
                    Stroke = edgeBrush, StrokeThickness = edgeThickness,
                    Clip = new RectangleGeometry { Rect = PlotRect() },
                });
            }
        }
        _hitTriangles = hitTriangles;

        // ---- 蜡烛。亚像素宽度（「全景」铺满全部根时 <1/根）逐根画会整屏重叠成实心块且对象过多，
        //      改按像素列聚合：每列一根高低竖线，颜色取列内最后一根的开收色 ----
        if (_candleWidth < 1)
        {
            var col = -1;
            double colX = 0, colHigh = 0, colLow = 0;
            var colColor = ChartPalette.Up;
            foreach (var (bar, i) in visible.Select((b, i) => (b, i)))
            {
                if (bar.Open is not { } open || bar.Close is not { } close)
                {
                    continue;
                }
                var x = X(i);
                if ((int)x != col)
                {
                    if (col >= 0)
                    {
                        _plot.Children.Add(new Line
                        {
                            X1 = colX, Y1 = PriceY(colHigh), X2 = colX, Y2 = PriceY(colLow),
                            Stroke = new SolidColorBrush(colColor), StrokeThickness = 1,
                        });
                    }
                    col = (int)x;
                    colHigh = double.MinValue;
                    colLow = double.MaxValue;
                }
                colX = x;
                colColor = close >= open ? ChartPalette.Up : ChartPalette.Down;
                if (bar.High is { } high)
                {
                    colHigh = Math.Max(colHigh, high);
                }
                if (bar.Low is { } low)
                {
                    colLow = Math.Min(colLow, low);
                }
            }
            if (col >= 0)
            {
                _plot.Children.Add(new Line
                {
                    X1 = colX, Y1 = PriceY(colHigh), X2 = colX, Y2 = PriceY(colLow),
                    Stroke = new SolidColorBrush(colColor), StrokeThickness = 1,
                });
            }
        }
        else
        {
            foreach (var (bar, i) in visible.Select((b, i) => (b, i)))
            {
                if (bar.Open is not { } open || bar.Close is not { } close)
                {
                    continue;
                }
                var x = X(i);
                var color = new SolidColorBrush(close >= open ? ChartPalette.Up : ChartPalette.Down);
                if (bar.High is { } high && bar.Low is { } low)
                {
                    _plot.Children.Add(new Line { X1 = x, Y1 = PriceY(high), X2 = x, Y2 = PriceY(low), Stroke = color, StrokeThickness = 1 });
                }
                var top = PriceY(Math.Max(open, close));
                var bottom = PriceY(Math.Min(open, close));
                _plot.Children.Add(new Rectangle
                {
                    Width = bodyWidth,
                    Height = Math.Max(1, bottom - top),
                    Fill = color,
                    RenderTransform = new TranslateTransform { X = x - bodyWidth / 2, Y = top },
                });
            }
        }

        // ---- 历史交易三角形填充：三边已在蜡烛前的「三边统一描边」块画过（同色同深浅），
        //      这里只补填充，不再描边，否则边线会被画两遍而更深。
        //      填充按该笔盈亏着色（盈红亏绿）。透明度与持仓中的本单三角形一致（0.12），
        //      同一张图里同类三角形深浅统一。
        //      同三边裁进绘图区：区间包含视口时两端点在画布外，不裁会整幅越界出 K 线范围 ----
        if (_showTradeMarks)
        {
            foreach (var line in lines)
            {
                var tradeProfit = line.IsLong ? line.ClosePrice - line.OpenPrice : line.OpenPrice - line.ClosePrice;
                var fillBrush = new SolidColorBrush(tradeProfit >= 0 ? ChartPalette.Up : ChartPalette.Down) { Opacity = 0.12 };
                var xO = XGlobal(line.OpenIdx);
                var xC = XGlobal(line.CloseIdx);
                var yO = PriceY(line.OpenPrice);
                var yC = PriceY(line.ClosePrice);
                _plot.Children.Add(new Polygon
                {
                    Points = new PointCollection
                    {
                        new Point(xO, yO),
                        new Point(xC, yO),
                        new Point(xC, yC),
                    },
                    Fill = fillBrush,
                    Clip = new RectangleGeometry { Rect = PlotRect() },
                });
            }
        }

        // 右缘标注文字左缘前：指示线连到这里，与文字留一点距离（最新价/量、开仓价共用）
        double LabelW(string t) => t.Sum(ch => ch > 127 ? 11 : 6.6);

        // ---- 失败信号标记：画在该根 K 线右缘（收盘确认策略在下一根开盘成交，信号那根
        //      结束时才成立，与 mac 壳同一口径）。警示黄空心方框 + 叉，与成交三角形区分；
        //      悬停加粗，逐 tick 策略（按收到时间近似定位）在方框右上标「近似」。
        //      与成交标记共用「显示交易」开关 ----
        var hitFailed = new List<(string Id, Point Center)>();
        foreach (var mark in failedMarks)
        {
            if (mark.Price is not { } markPrice)
            {
                continue;
            }
            const double half = 4;
            var rightEdge = XGlobal(mark.BarIdx) + _candleWidth / 2;
            var cx = Math.Min(Math.Max(rightEdge, plotLeft + half), plotRight - half);
            var cy = PriceY(markPrice);
            if (cy < PriceTopInset || cy > priceAreaBottom)
            {
                continue;
            }
            var hovered = _hoveredFailedId == mark.Id;
            var color = ChartPalette.FailedMark(_dark);
            var brush = new SolidColorBrush(color) { Opacity = hovered ? 1.0 : 0.85 };
            var thickness = hovered ? 2 : 1.2;
            hitFailed.Add((mark.Id, new Point(cx, cy)));
            var boxRect = new Rect(cx - half, cy - half, half * 2, half * 2);
            var box = new Rectangle
            {
                Width = half * 2, Height = half * 2,
                Stroke = brush, StrokeThickness = thickness,
                Fill = null,
            };
            Canvas.SetLeft(box, boxRect.Left);
            Canvas.SetTop(box, boxRect.Top);
            _plot.Children.Add(box);
            _plot.Children.Add(new Line
            {
                X1 = boxRect.Left + 1, Y1 = boxRect.Top + 1,
                X2 = boxRect.Right - 1, Y2 = boxRect.Bottom - 1,
                Stroke = brush, StrokeThickness = thickness,
            });
            _plot.Children.Add(new Line
            {
                X1 = boxRect.Right - 1, Y1 = boxRect.Top + 1,
                X2 = boxRect.Left + 1, Y2 = boxRect.Bottom - 1,
                Stroke = brush, StrokeThickness = thickness,
            });
            if (hovered && mark.IsApproximate)
            {
                // 逐 tick 策略没有信号自带定位，位置是按收到时间近似的
                var tag = new Border
                {
                    Background = brush,
                    CornerRadius = new CornerRadius(3),
                    Padding = new Thickness(3, 1, 3, 1),
                    Child = new TextBlock
                    {
                        Text = "近似",
                        FontSize = 9,
                        Foreground = new SolidColorBrush(ChartPalette.Background(_dark)),
                    },
                };
                Canvas.SetLeft(tag, cx + half + 3);
                Canvas.SetTop(tag, cy - 8);
                _plot.Children.Add(tag);
            }
        }
        _hitFailedMarks = hitFailed;

        // ---- 本单开仓价线（仅持仓中）+ 盈亏三角形：横线（开仓根→最新根）多空色实线为三角形底边，
        //      开仓根不在视口内时不画横线（避免看似贯穿图表）；图外段（最新根→右缘标注）中性色，
        //      与最新价指示线同款（连到标注文字前留一点距离）。已平仓由历史三角形表达，不再画本单开仓价线与标注。
        //      数据源是真实持仓快照：同品种可能同时持多个合约（主力换月残仓），逐个画 ----
        double? FindOpenX(long timeMs)
        {
            for (var i = 0; i < visible.Count; i++)
            {
                var s = visible[i].Datetime;
                var e = i + 1 < visible.Count ? visible[i + 1].Datetime : s + duration.Seconds * 1000L;
                if (timeMs >= s && timeMs < e)
                {
                    return X(i);
                }
            }
            return null;
        }
        if (_showTradeMarks)
        {
            foreach (var pos in openPositions)
            {
                var openColor = pos.IsLong ? ChartPalette.Up : ChartPalette.Down;
                var y = PriceY(pos.OpenPrice);
                // 锚定数据最新一根（平移/跳转历史时在视口外，线伸出画布被裁剪，拖回跟随最新正好接上）
                var xLast = XGlobal(bars.Count - 1);
                // 开仓时间来自成交历史里同合约同方向的最后一笔开仓；配不到（历史缺失）就不画三角形
                var openTimeMs = pos.OpenTimeMs;
                // 图内段：开仓根可见才画，裁进绘图区（端点在视口外时不画进左右轴区）
                if (openTimeMs is { } ot && FindOpenX(ot) is { } openX)
                {
                    _plot.Children.Add(new Line
                    {
                        X1 = openX,
                        Y1 = y,
                        X2 = xLast,
                        Y2 = y,
                        Stroke = new SolidColorBrush(openColor) { Opacity = 0.4 },
                        StrokeThickness = 1,
                        Clip = new RectangleGeometry { Rect = PlotRect() },
                    });
                }
                // 图外段：与最新价指示线完全同款——从视口最后一根起笔，连到标注文字前留一点距离；
                // 最新一根不在视口（平移/跳转历史）时，标注与这段线都不画（水平线/三角形保留）；
                // 十字光标开启时隐藏静态标注，避免与光标读数叠在一处；
                // 开仓根在视口右外时三角不画、开仓价未并入值域，y 落在绘图区外：该 tail 与价签也不画。
                if (end == bars.Count && !_crosshairOn && y >= PriceTopInset && y <= priceAreaBottom)
                {
                    var lastVisibleX = X(visible.Count - 1);
                    _plot.Children.Add(new Line
                    {
                        X1 = lastVisibleX,
                        Y1 = y,
                        X2 = _plotWidth - LabelW(ChartTool.FormatPrice(pos.OpenPrice)) - 5,
                        Y2 = y,
                        Stroke = new SolidColorBrush(ChartPalette.AxisText(_dark)) { Opacity = 0.5 },
                        StrokeThickness = 1,
                    });
                    AddRightLabel(ChartTool.FormatPrice(pos.OpenPrice), y, ChartPalette.AxisText(_dark));
                }
                if (openTimeMs is not { } openMs)
                {
                    continue;
                }
                // 开仓根在视口左外时从视口最左起笔（三角形向右延伸到最新根，语义正确，左缘裁剪）；
                // 在右外（视口平移到开仓之前的历史）则不画——三角形会覆盖开仓之前的时间段
                double? startX = FindOpenX(openMs);
                if (startX is null && ChartTool.GlobalBarIndex(bars, openMs) < end)
                {
                    startX = 0;
                }
                // 斜边终点取图表最新一根收盘（与 K 线、右轴最新价同源）：持仓可能在旧合约
                // （换月残仓），用持仓自身的 last_price 会与主连 K 线脱节，看起来像三角形提前收口
                var endPrice = bars[^1].Close;
                if (endPrice is { } triLastClose && startX is { } sx)
                {
                    var yLast = PriceY(triLastClose);
                    // 边线多空色实线；填充按本单浮动盈亏着色（盈红亏绿），
                    // 透明度与历史三角形一致（0.12），避免同一张图里两个同色三角形深浅不一
                    var positionProfit = pos.IsLong ? triLastClose - pos.OpenPrice : pos.OpenPrice - triLastClose;
                    var fillBrush = new SolidColorBrush(positionProfit >= 0 ? ChartPalette.Up : ChartPalette.Down) { Opacity = 0.12 };
                    var edgeBrush = new SolidColorBrush(openColor) { Opacity = 0.4 };
                    _plot.Children.Add(new Polygon
                    {
                        Points = new PointCollection
                        {
                            new Point(sx, y),
                            new Point(xLast, yLast),
                            new Point(xLast, y),
                        },
                        Fill = fillBrush,
                        Clip = new RectangleGeometry { Rect = PlotRect() },
                    });
                    _plot.Children.Add(new Line
                    {
                        X1 = sx, Y1 = y,
                        X2 = xLast, Y2 = yLast,
                        Stroke = edgeBrush, StrokeThickness = 1,
                        Clip = new RectangleGeometry { Rect = PlotRect() },
                    });
                    _plot.Children.Add(new Line
                    {
                        X1 = xLast, Y1 = yLast,
                        X2 = xLast, Y2 = y,
                        Stroke = edgeBrush, StrokeThickness = 1,
                        Clip = new RectangleGeometry { Rect = PlotRect() },
                    });
                }
            }
        }

        // hover 命中历史三角形的开仓价线 / 平仓价线：与右缘最新价指示线同款——
        // 中性轴文字色 0.5 透明度 1pt 实线，从对应端点连到右缘标注文字左缘前
        // （不裁进绘图区，与最新价指示线一样一直连到文字前）；
        // 右缘标注只放价格（避免中文前缀超出 58pt 右标注区）。
        // 命中已要求收口点 C 在绘图区内；开仓点 xO 可在视口左外，起点钳到绘图区左缘。
        // 开仓根在视口外时它的价格未并入值域，y 会落在绘图区外：该端点的指示线、价签
        // 与价差文字都不画，免得横穿别的区域或叠在界面外（与服务端 0.4.125 同口径）。
        if (_showTradeMarks && HighlightedLineId is { } hoverId && lines.FirstOrDefault(l => l.Id == hoverId) is { } hoveredLine)
        {
            var endpoints = new[]
            {
                (X: XGlobal(hoveredLine.OpenIdx), Y: PriceY(hoveredLine.OpenPrice),
                 Price: ChartTool.FormatPrice(hoveredLine.OpenPrice)),
                (X: XGlobal(hoveredLine.CloseIdx), Y: PriceY(hoveredLine.ClosePrice),
                 Price: ChartTool.FormatPrice(hoveredLine.ClosePrice)),
            };
            foreach (var (x, y, price) in endpoints)
            {
                if (y < PriceTopInset || y > priceAreaBottom)
                {
                    continue;
                }
                _plot.Children.Add(new Line
                {
                    X1 = Math.Max(x, plotLeft), Y1 = y,
                    X2 = _plotWidth - LabelW(price) - 5, Y2 = y,
                    Stroke = new SolidColorBrush(ChartPalette.AxisText(_dark)) { Opacity = 0.5 },
                    StrokeThickness = 1,
                });
                AddRightLabel(price, y, ChartPalette.AxisText(_dark));
            }
            // 竖边（直角点→平仓点）右侧显示方向调整后的盈亏价差：带符号一位小数，按盈亏着色；
            // 无底色，位于竖边中点右侧 4pt
            var spread = hoveredLine.IsLong
                ? hoveredLine.ClosePrice - hoveredLine.OpenPrice
                : hoveredLine.OpenPrice - hoveredLine.ClosePrice;
            var spreadText = spread >= 0 ? $"+{spread:0.0}" : $"{spread:0.0}";
            var closeY = PriceY(hoveredLine.ClosePrice);
            var openY = PriceY(hoveredLine.OpenPrice);
            var midY = (openY + closeY) / 2;
            var closeX = XGlobal(hoveredLine.CloseIdx);
            var spreadW = LabelW(spreadText);
            var spreadX = Math.Clamp(closeX + 4, plotLeft, Math.Max(plotLeft, plotRight - spreadW));
            if (midY >= PriceTopInset && midY <= priceAreaBottom)
            {
                _plot.Children.Add(new TextBlock
                {
                    Text = spreadText,
                    FontSize = 11,
                    Foreground = new SolidColorBrush(spread >= 0 ? ChartPalette.Up : ChartPalette.Down),
                    RenderTransform = new TranslateTransform { X = spreadX, Y = midY - 7 },
                });
            }
        }

        // ---- 成交量副图 ----
        // 顶部留 2pt 与价格区分隔（原 4pt，上移一点让量带更贴近主图）
        var volTop = priceAreaBottom + 2;
        // 底部留 11pt：量柱与时间轴日期拉开距离，避免贴字
        var volBottom = _plotHeight - TimeAxisHeight - 11;
        var volHeight = Math.Max(8, volBottom - volTop);
        // 最新一根的量纳入基准（右缘量标注用）；平移/跳转历史时它在视口外、标注不画，也不撑量轴
        var volMax = Math.Max(
            visible.Where(b => b.Volume is { }).Select(b => b.Volume!.Value).DefaultIfEmpty(0).Max(),
            end == bars.Count ? (bars[^1].Volume ?? 0) : 0);
        if (volMax > 0)
        {
            foreach (var fraction in new[] { 1.0, 0.5 })
            {
                var y = volBottom - volHeight * fraction;
                var grid = new Line
                {
                    X1 = AxisWidth, Y1 = y, X2 = plotRight + RightInset, Y2 = y,
                    Stroke = new SolidColorBrush(ChartPalette.Grid(_dark)),
                    StrokeThickness = 1,
                    StrokeDashArray = new DoubleCollection { 2, 3 },
                };
                _plot.Children.Add(grid);
                _plot.Children.Add(new TextBlock
                {
                    Text = ChartTool.FormatVolume(volMax * fraction),
                    FontSize = 11,
                    Foreground = new SolidColorBrush(ChartPalette.AxisText(_dark)),
                    RenderTransform = new TranslateTransform { X = 4, Y = y - 7 },
                });
            }
            if (_candleWidth < 1)
            {
                // 亚像素列聚合：每列取最大成交量画 1 像素竖线，与蜡烛同色规则
                var col = -1;
                double colX = 0, colVol = 0;
                var colColor = ChartPalette.Up;
                foreach (var (bar, i) in visible.Select((b, i) => (b, i)))
                {
                    if (bar.Volume is not { } v || v <= 0 || bar.Open is not { } open || bar.Close is not { } close)
                    {
                        continue;
                    }
                    var x = X(i);
                    if ((int)x != col)
                    {
                        if (col >= 0)
                        {
                            FlushVolColumn();
                        }
                        col = (int)x;
                        colVol = 0;
                    }
                    colX = x;
                    colVol = Math.Max(colVol, v);
                    colColor = close >= open ? ChartPalette.Up : ChartPalette.Down;
                }
                if (col >= 0)
                {
                    FlushVolColumn();
                }

                void FlushVolColumn()
                {
                    var h = volHeight * colVol / volMax;
                    _plot.Children.Add(new Rectangle
                    {
                        Width = 1,
                        Height = h,
                        Fill = new SolidColorBrush(colColor),
                        RenderTransform = new TranslateTransform { X = colX - 0.5, Y = volBottom - h },
                    });
                }
            }
            else
            {
                foreach (var (bar, i) in visible.Select((b, i) => (b, i)))
                {
                    if (bar.Volume is not { } v || v <= 0 || bar.Open is not { } open || bar.Close is not { } close)
                    {
                        continue;
                    }
                    var x = X(i);
                    var h = volHeight * v / volMax;
                    var color = new SolidColorBrush(close >= open ? ChartPalette.Up : ChartPalette.Down);
                    _plot.Children.Add(new Rectangle
                    {
                        Width = bodyWidth,
                        Height = h,
                        Fill = color,
                        RenderTransform = new TranslateTransform { X = x - bodyWidth / 2, Y = volBottom - h },
                    });
                }
            }
        }

        // ---- 右缘最新值：最新一根的收盘价（对应价格高度）与成交量（量条顶端高度），中性色 ----
        // 最新一根不在视口（平移/跳转历史）时不显示标注与指示线，避免标注指向视口外的数据；
        // 十字光标开启时隐藏静态标注，避免与光标读数叠在一处
        var lastBar = bars[^1];
        if (!_crosshairOn && end == bars.Count && lastBar.Close is { } lastClose)
        {
            // 指示线：从视口最后一根中心连到标注文字左缘前（中性浅灰实线，文字宽估算同 AddRightLabel）
            var lastX = X(visible.Count - 1);
            var guideBrush = new SolidColorBrush(ChartPalette.AxisText(_dark)) { Opacity = 0.5 };
            var vy = volBottom - volHeight * (lastBar.Volume ?? 0) / volMax;
            _plot.Children.Add(new Line
            {
                X1 = lastX, Y1 = PriceY(lastClose),
                X2 = _plotWidth - LabelW(ChartTool.FormatPrice(lastClose)) - 5, Y2 = PriceY(lastClose),
                Stroke = guideBrush,
                StrokeThickness = 1,
            });
            if (lastBar.Volume is { } lastVol && lastVol > 0)
            {
                _plot.Children.Add(new Line
                {
                    X1 = lastX, Y1 = vy,
                    X2 = _plotWidth - LabelW(ChartTool.FormatVolume(lastVol)) - 5, Y2 = vy,
                    Stroke = guideBrush,
                    StrokeThickness = 1,
                });
            }
            AddRightLabel(ChartTool.FormatPrice(lastClose), PriceY(lastClose), ChartPalette.AxisText(_dark));
            if (lastBar.Volume is { } v2 && v2 > 0)
            {
                AddRightLabel(ChartTool.FormatVolume(v2), vy, ChartPalette.AxisText(_dark));
            }
        }

        // ---- 底部时间轴：日期变化处标 MM-DD，间距过近时跳过 ----
        var lastLabelX = -1000.0;
        var previousDay = -1;
        foreach (var (bar, i) in visible.Select((b, i) => (b, i)))
        {
            var date = DateTimeOffset.FromUnixTimeMilliseconds(bar.Datetime).AddHours(8).DateTime;
            if (date.Day == previousDay)
            {
                continue;
            }
            previousDay = date.Day;
            var x = X(i);
            if (x - lastLabelX < 80)
            {
                continue;
            }
            lastLabelX = x;
            _plot.Children.Add(new TextBlock
            {
                Text = date.ToString("MM-dd", CultureInfo.InvariantCulture),
                FontSize = 11,
                Foreground = new SolidColorBrush(ChartPalette.AxisText(_dark)),
                // 日期贴时间轴中线；量柱底边抬到 -11 后文字同步上移 7pt（-1.5 → -8.5），保持量柱与日期的留白均衡
                RenderTransform = new TranslateTransform { X = x - 24, Y = _plotHeight - TimeAxisHeight - 8.5 },
            });
        }

        // ---- 十字光标：单击切换显隐；垂直吸附最近根中心、水平吸附该根收盘价（缺失时回落到最接近指针的 OHLC）；
        //      日期时间无底色标在浮动盈亏行、价格对齐最新价样式，二者同源同一根 K 线（信息自洽）。最后加入画布盖在最上层 ----
        if (_crosshairOn && _crosshairPoint is { } hover)
        {
            var raw = (int)Math.Round((hover.X - plotLeft - _candleWidth / 2) / _candleWidth);
            var idx = Math.Clamp(raw, 0, end - start - 1);
            var snapX = X(idx);
            var bar = visible[idx];
            var fallback = new[] { bar.Open, bar.High, bar.Low }
                .Where(v => v.HasValue).Select(v => v!.Value).ToList();
            var snapPrice = bar.Close ?? (fallback.Count > 0
                ? fallback.MinBy(v => Math.Abs(PriceY(v) - hover.Y))
                : (double?)null);
            var snapY = snapPrice.HasValue ? PriceY(snapPrice.Value) : (double?)null;

            var crossBrush = new SolidColorBrush(ChartPalette.AxisText(_dark)) { Opacity = 0.8 };
            // WinUI 的 DoubleCollection 是 DependencyObject，不能共享给多个 Shape：
            // 第二根线赋同一个实例会抛 ArgumentException，导致 Redraw 中断、光标读数与标签全部画不出来
            DoubleCollection Dash() => new() { 3, 3 };
            // 竖线顶部留出周期按钮（顶部居中、高 32 + margin）与光标的距离，避免压在按钮上
            const double crossTopY = 40;
            _plot.Children.Add(new Line
            {
                X1 = snapX, Y1 = crossTopY, X2 = snapX, Y2 = _plotHeight - TimeAxisHeight,
                Stroke = crossBrush, StrokeThickness = 1, StrokeDashArray = Dash(),
            });
            // 水平线从竖线起、连到价格文字左缘前（与最新价指示线同款，字到线留 5pt）
            if (snapPrice is { } hPrice && snapY is { } hy)
            {
                _plot.Children.Add(new Line
                {
                    X1 = snapX, Y1 = hy,
                    X2 = _plotWidth - LabelW(ChartTool.FormatPrice(hPrice)) - 5, Y2 = hy,
                    Stroke = crossBrush, StrokeThickness = 1, StrokeDashArray = Dash(),
                });
            }
            // 成交量水平线：从竖线起、连到成交量文字左缘前（与最新量指示线同款）
            if (volMax > 0 && bar.Volume is { } volume && volume > 0)
            {
                var vy = volBottom - volHeight * volume / volMax;
                _plot.Children.Add(new Line
                {
                    X1 = snapX, Y1 = vy,
                    X2 = _plotWidth - LabelW(ChartTool.FormatVolume(volume)) - 5, Y2 = vy,
                    Stroke = crossBrush, StrokeThickness = 1, StrokeDashArray = Dash(),
                });
            }

            // 日期时间 + 开高低收标签：无底色，仅文字（与浮动盈亏同一行 priceAreaBottom - 33），
            // 水平对齐竖线、靠边 clamp；OHLC 与日期同源同一根 K 线，缺失档位不占位
            var timeText = DateTimeOffset.FromUnixTimeMilliseconds(bar.Datetime).AddHours(8)
                .ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);
            var ohlcParts = new List<string>();
            foreach (var (label, value) in new[]
                     {
                         ("开", bar.Open), ("高", bar.High), ("低", bar.Low), ("收", bar.Close),
                     })
            {
                if (value is { } v)
                {
                    ohlcParts.Add(label + " " + ChartTool.FormatPrice(v));
                }
            }
            if (ohlcParts.Count > 0)
            {
                timeText += "  " + string.Join("  ", ohlcParts);
            }
            // 宽度按真实排版测量后居中到竖线：LabelW 是 11 号轴标注的估算口径，
            // 用在 10 号信息行上偏宽，会把文字推离竖线
            var infoBlock = new TextBlock
            {
                Text = timeText,
                FontSize = 10,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                Foreground = new SolidColorBrush(ChartPalette.AxisText(_dark)),
            };
            _plot.Children.Add(infoBlock);
            infoBlock.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            var timeW = infoBlock.DesiredSize.Width > 0 ? infoBlock.DesiredSize.Width : LabelW(timeText);
            // 最右钳位再兜一次左界：窄窗口下文字比绘图区宽时，不能让标签越过左轴
            var tagX = Math.Min(Math.Max(plotLeft, snapX - timeW / 2), Math.Max(plotLeft, plotRight - timeW));
            infoBlock.RenderTransform = new TranslateTransform { X = tagX, Y = priceAreaBottom - 33 };
            // 价格标签：样式对齐最新价（AddRightLabel 同款：11 号、轴色、右对齐 _plotWidth-4、无背景）
            if (snapPrice is { } price && snapY is { } py)
            {
                AddRightLabel(ChartTool.FormatPrice(price), py, ChartPalette.AxisText(_dark));
            }

            // 成交量标签：样式对齐价格标签（AddRightLabel 同款），落在量条顶端高度
            if (volMax > 0 && bar.Volume is { } vol && vol > 0)
            {
                var vy = volBottom - volHeight * vol / volMax;
                AddRightLabel(ChartTool.FormatVolume(vol), vy, ChartPalette.AxisText(_dark));
            }
        }
    }

    /// <summary>K 线涨跌色：收 ≥ 开红涨、否则绿跌；开盘缺失时按涨色处理</summary>
    private static Color BarColor(double? open, double close)
        => open is { } o && o > close ? ChartPalette.Down : ChartPalette.Up;

    /// <summary>右缘最新值标注：文字右对齐到右标注区内侧（宽度按字符估算：中文全宽、西文约半宽）</summary>
    private void AddRightLabel(string text, double y, Color color)
    {
        var width = text.Sum(ch => ch > 127 ? 11 : 6.6);
        _plot.Children.Add(new TextBlock
        {
            Text = text,
            FontSize = 11,
            Foreground = new SolidColorBrush(color),
            RenderTransform = new TranslateTransform { X = _plotWidth - width - 4, Y = y - 7 },
        });
    }

    /// <summary>K 线右键菜单（照 server）：品种 / 策略 / 回到最新。
    /// 「品种」「策略」点击后复用页顶的对应弹层（锚在页顶按钮附近）；
    /// 「回到最新」视口回跟随最新，并通知页面清掉明细表选中与三角形 hover 态。</summary>
    private void OnPlotRightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        var flyout = new MenuFlyout();

        // 品种 / 策略：彩色图标与页顶入口按钮同源（品种=蓝、策略=青）
        var symbol = new MenuFlyoutItem
        {
            Text = "品种",
            CornerRadius = new CornerRadius(5),
            // 菜单最小宽度：对齐 server 右键菜单的观感，避免条目短时菜单过窄
            MinWidth = 140,
            Icon = new FontIcon
            {
                Glyph = "\uF0E2",   // GridView（mac: square.grid.2x2，同页顶品种按钮）
                FontSize = 12,
                Foreground = new SolidColorBrush(ThemeTokens.IconDashboard(_dark)),
            },
        };
        symbol.Click += (_, _) =>
        {
            // 等右键菜单完全收起后再弹浮层，避免两层模态抢同一帧
            DispatcherQueue.TryEnqueue(() => SymbolPickerRequested?.Invoke());
        };
        flyout.Items.Add(symbol);

        var strategy = new MenuFlyoutItem
        {
            Text = "策略",
            CornerRadius = new CornerRadius(5),
            MinWidth = 140,
            Icon = new FontIcon
            {
                Glyph = "\uE945",   // LightningBolt（mac: wand.and.stars，同页顶策略按钮）
                FontSize = 12,
                Foreground = new SolidColorBrush(ThemeTokens.IconManual(_dark)),
            },
        };
        strategy.Click += (_, _) =>
        {
            DispatcherQueue.TryEnqueue(() => StrategyPickerRequested?.Invoke());
        };
        flyout.Items.Add(strategy);

        flyout.Items.Add(new MenuFlyoutSeparator());

        var latest = new MenuFlyoutItem
        {
            Text = "回到最新",
            CornerRadius = new CornerRadius(5),
            MinWidth = 140,
            Icon = new FontIcon
            {
                Glyph = "\uE72A",   // Forward（mac: arrow.right.to.line）
                FontSize = 12,
                Foreground = new SolidColorBrush(ThemeTokens.IconManual(_dark)),
            },
        };
        latest.Click += (_, _) =>
        {
            BackToLatestRequested?.Invoke();
            ResetView();
        };
        flyout.Items.Add(latest);
        flyout.ShowAt(_plot, e.GetPosition(_plot));
        e.Handled = true;
    }

    private void OnPlotPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        // 点击画布取得焦点，方向键才能驱动十字光标；任何鼠标交互都回到「鼠标控制」态
        Focus(Microsoft.UI.Xaml.FocusState.Programmatic);
        _crosshairKeyboardActive = false;
        _pointerDown = true;
        _panning = false;
        _pressPoint = e.GetCurrentPoint(_plot).Position;
        _pressOffset = _endOffset;
        _panLastOffset = -1;
        _plot.CapturePointer(e.Pointer);
        _pointerCaptured = true;
    }

    /// <summary>键盘操作：左右方向键移动十字光标（光标关闭时平移视口），上下方向键 / 加减键缩放。</summary>
    private void OnChartKeyDown(object sender, Microsoft.UI.Xaml.Input.KeyRoutedEventArgs e)
    {
        if (_state.KlineBars.Count == 0)
        {
            return;
        }

        // 带 Ctrl / Alt 的组合键不抢，留给系统与应用快捷键（Shift 用于输入 + 号，放行）
        const Windows.UI.Core.CoreVirtualKeyStates down = Windows.UI.Core.CoreVirtualKeyStates.Down;
        var ctrl = (Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(
            Windows.System.VirtualKey.Control) & down) == down;
        var alt = (Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(
            Windows.System.VirtualKey.Menu) & down) == down;
        if (ctrl || alt)
        {
            return;
        }

        var key = e.Key;
        // 加减键：主键盘 OemPlus（= 键，Shift 后即 +）/ OemMinus，以及数字键盘 Add / Subtract
        if (key == Windows.System.VirtualKey.Up || key == Windows.System.VirtualKey.Add
            || key == (Windows.System.VirtualKey)0xBB) // VK_OEM_PLUS：主键盘 + 键（WinRT 枚举无命名成员）
        {
            e.Handled = true;
            ZoomByKeyboard(1);
            return;
        }
        if (key == Windows.System.VirtualKey.Down || key == Windows.System.VirtualKey.Subtract
            || key == (Windows.System.VirtualKey)0xBD) // VK_OEM_MINUS：主键盘 - 键（WinRT 枚举无命名成员）
        {
            e.Handled = true;
            ZoomByKeyboard(-1);
            return;
        }

        if (key != Windows.System.VirtualKey.Left && key != Windows.System.VirtualKey.Right)
        {
            return;
        }
        e.Handled = true;
        var step = key == Windows.System.VirtualKey.Left ? -1 : 1;
        // 按住 Shift 加速横移：一次 10 根（光标移动与视口平移同一口径）
        var shift = (Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(
            Windows.System.VirtualKey.Shift) & down) == down;
        if (shift)
        {
            step *= 10;
        }

        if (!_crosshairOn)
        {
            // 光标关闭时左右键平移视口：左键看历史、右键回最新
            _endOffset = Math.Clamp(_endOffset - step, 0, MaxEndOffset);
            _crossLastIdx = -1;
            _crossLastPrice = null;
            Redraw();
            return;
        }

        _crosshairKeyboardActive = true;

        var visibleCount = VisibleCount;
        var currentIdx = _crosshairPoint is { } p
            ? (int)Math.Round((p.X - PlotLeft - _candleWidth / 2) / _candleWidth)
            : _crosshairAnchorIdx ?? (visibleCount - 1);
        var target = currentIdx + step;
        if (target < 0)
        {
            _endOffset = Math.Min(MaxEndOffset, _endOffset - target);
            target = 0;
        }
        else if (target >= visibleCount)
        {
            _endOffset = Math.Max(0, _endOffset - (target - visibleCount + 1));
            target = visibleCount - 1;
        }
        _crosshairAnchorIdx = target;
        // 位置由键盘直接指定，重置悬停节流让下次鼠标移入必定重绘一次
        _crossLastIdx = -1;
        _crossLastPrice = null;
        var y = _crosshairPoint?.Y ?? _plotHeight / 2;
        var x = PlotLeft + target * _candleWidth + _candleWidth / 2;
        _crosshairPoint = new Windows.Foundation.Point(x, y);
        Redraw();
    }

    /// <summary>上下方向键 / 加减键缩放：方向与左侧缩放圆钮一致（+ 放大、− 缩小），步进同为 2 点。</summary>
    private void ZoomByKeyboard(int direction)
    {
        SetCandleWidth(_candleWidth + direction * 2);
        // 缩小后可见根数变多，视口偏移要收回合法范围，避免右端越界
        _endOffset = Math.Clamp(_endOffset, 0, MaxEndOffset);
        _crossLastIdx = -1;
        _crossLastPrice = null;
        Redraw();
    }

    private void OnPlotPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        var position = e.GetCurrentPoint(_plot).Position;
        if (!_pointerDown)
        {
            // 鼠标重新移入即由鼠标接管光标，退出键盘保留模式
            _crosshairKeyboardActive = false;
            // 悬停命中历史三角形：驱动高亮与开/平仓价线，仅命中 id 变化才重绘
            var hoverId = HitTestTradeLine(position);
            // 失败标记优先：命中时加粗 + 近似标注
            var failedId = HitTestFailedMark(position);
            if (hoverId != _hoveredLineId || failedId != _hoveredFailedId)
            {
                _hoveredLineId = hoverId;
                _hoveredFailedId = failedId;
                Redraw();
            }
            // 悬停：更新十字光标位置（受吸附节流，仅目标变化才重绘）
            if (_crosshairOn) UpdateCrosshair(position);
            return;
        }
        // 横向位移超过阈值才进入平移
        if (!_panning && Math.Abs(position.X - _pressPoint.X) <= 6)
        {
            return;
        }
        _panning = true;
        // 拖左看历史、拖右回最新（与 mac 端、server 回测图一致）
        var target = _pressOffset - (int)((position.X - _pressPoint.X) / _candleWidth);
        _endOffset = Math.Max(0, Math.Min(MaxEndOffset, target));
        // 拖动中光标仍跟随指针（看盘习惯）
        if (_crosshairOn) UpdateCrosshair(position);
        if (_endOffset != _panLastOffset)
        {
            _panLastOffset = _endOffset;
            Redraw();
        }
    }

    private void OnPlotPointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (!_panning)
        {
            // 命中失败标记则先弹确认（补单会真下单，不能误点即执行）；
            // 否则维持既有行为：切换十字光标显隐（三角形已改 hover 驱动）
            var failedId = HitTestFailedMark(_pressPoint);
            if (failedId is not null)
            {
                _pointerDown = false;
                _panning = false;
                if (_pointerCaptured)
                {
                    _plot.ReleasePointerCapture(e.Pointer);
                    _pointerCaptured = false;
                }
                _ = ConfirmRetryAsync(failedId);
                return;
            }
            _crosshairOn = !_crosshairOn;
            ShellPrefs.Set("kline.crosshair", _crosshairOn.ToString());
            _crossLastIdx = -1;
            _crossLastPrice = null;
            // 开启时立即按按下位置显示光标，无需再动一下鼠标
            if (_crosshairOn) UpdateCrosshair(_pressPoint);
            else
            {
                _crosshairPoint = null;
                _crosshairAnchorIdx = null;
            }
        }
        _pointerDown = false;
        _panning = false;
        if (_pointerCaptured)
        {
            _plot.ReleasePointerCapture(e.Pointer);
            _pointerCaptured = false;
        }
        Redraw();
    }

    private void OnPlotPointerCaptureLost(object sender, PointerRoutedEventArgs e)
    {
        _pointerDown = false;
        _panning = false;
        _pointerCaptured = false;
    }

    /// <summary>
    /// 点击失败标记：先弹确认（补单会真下单），确认后调 trades.retry。
    /// 后端会二次校验服务器当前方向是否仍与失败信号一致，不一致直接拒绝并回原因。
    /// </summary>
    private async Task ConfirmRetryAsync(string signalId)
    {
        var signal = _state.ActiveFailedSignals.FirstOrDefault(s => s.SignalId == signalId);
        if (signal is null)
        {
            return;
        }
        var xamlRoot = XamlRoot;
        if (xamlRoot is null)
        {
            return;
        }
        var lines = new List<string>
        {
            $"品种：{ChartTool.Variety(signal.Symbol).ToUpperInvariant()}",
            $"方向：{(signal.IsShort ? "空" : "多")} {Math.Abs(signal.TargetPosition)} 手（信号价 {signal.Price?.ToString("0.##") ?? "—"}）",
        };
        if (signal.IsApproximate)
        {
            lines.Add("该策略盘中即成交，图上位置为按收到时间近似。");
        }
        if (signal.Error.Length > 0)
        {
            lines.Add($"失败原因：{signal.Error}");
        }
        lines.Add("补单按当前市场价成交，执行前会核对服务器当前方向是否仍一致。");

        var content = new StackPanel { Spacing = 6 };
        content.Children.Add(new TextBlock
        {
            Text = "补做失败信号？",
            FontSize = 16,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = new SolidColorBrush(ChartPalette.InfoText(_dark)),
        });
        foreach (var line in lines)
        {
            content.Children.Add(new TextBlock
            {
                Text = line,
                FontSize = 12,
                Foreground = new SolidColorBrush(ChartPalette.DimText(_dark)),
                TextWrapping = TextWrapping.Wrap,
            });
        }

        var confirm = new ContentDialog
        {
            XamlRoot = xamlRoot,
            RequestedTheme = _dark ? ElementTheme.Dark : ElementTheme.Light,
            Content = content,
            PrimaryButtonText = "确认补单",
            CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Close,
        };
        ContentDialogResult result;
        try
        {
            result = await confirm.ShowAsync();
        }
        catch
        {
            // 同一时间只能打开一个 ContentDialog；被占用时放弃本次点击
            return;
        }
        if (result != ContentDialogResult.Primary)
        {
            return;
        }

        var error = await _state.RetryFailedSignalAsync(signal, _state.ActiveAccountId);
        var notice = error is null
            ? $"补单已完成：{ChartTool.Variety(signal.Symbol).ToUpperInvariant()} "
                + (signal.IsShort ? "空" : "多") + $" {Math.Abs(signal.TargetPosition)} 手"
            : $"补单失败：{error}";
        if (XamlRoot is not { } rootAfter)
        {
            return;
        }
        var noticeDialog = new ContentDialog
        {
            XamlRoot = rootAfter,
            RequestedTheme = _dark ? ElementTheme.Dark : ElementTheme.Light,
            Content = new TextBlock
            {
                Text = notice,
                FontSize = 13,
                Foreground = new SolidColorBrush(ChartPalette.InfoText(_dark)),
                TextWrapping = TextWrapping.Wrap,
            },
            CloseButtonText = "好",
        };
        try
        {
            await noticeDialog.ShowAsync();
        }
        catch
        {
            // 结果提示弹不出来不影响补单本身，忽略
        }
    }

    private void OnPlotPointerExited(object sender, PointerRoutedEventArgs e)
    {
        // 键盘操控期间鼠标可能不在图上，保留光标位置不随移出清空
        if (_crosshairKeyboardActive)
        {
            return;
        }
        _crosshairPoint = null;
        // 鼠标移出图区即取消 hover 高亮（三角形与失败标记都要清）
        var hadHover = _hoveredLineId is not null || _hoveredFailedId is not null;
        _hoveredLineId = null;
        _hoveredFailedId = null;
        if (hadHover || _crosshairOn) Redraw();
    }

    /// <summary>
    /// 命中坐标 → 历史三角形（点在三条边同侧；多命中取面积最小者）。
    /// 仅直角点 R 与平仓点 C 两个端点都落在绘图区内才参与命中——hover 高亮与指示线共用此门槛。
    /// 使用 Redraw 缓存的几何（与绘图同一口径），本单持仓三角形不在其中。
    /// </summary>
    private string? HitTestTradeLine(Point p)
    {
        static double Sign(Point a, Point b, Point q)
            => (a.X - q.X) * (b.Y - q.Y) - (a.Y - q.Y) * (b.X - q.X);

        string? hit = null;
        var hitArea = double.MaxValue;
        foreach (var (id, o, c, r) in _hitTriangles)
        {
            bool InPlot(Point q)
                => q.X >= PlotLeft && q.X <= PlotRight && q.Y >= PriceTopInset && q.Y <= _crossPriceAreaBottom;
            // 只要求收口点 c 在绘图区内且鼠标点在绘图区；不再要求直角点 r 的 y 也在绘图区内：
            // 开仓根在视口外时开仓价不并入值域，r.y（=开仓价 y）会落在绘图区外，
            // 而该三角在视口内画出的部分依然可点（与服务端 0.4.125 同口径）。
            if (!InPlot(c) || !InPlot(p)) continue;
            var d1 = Sign(o, c, p);
            var d2 = Sign(c, r, p);
            var d3 = Sign(r, o, p);
            var hasNeg = d1 < 0 || d2 < 0 || d3 < 0;
            var hasPos = d1 > 0 || d2 > 0 || d3 > 0;
            if (hasNeg && hasPos) continue;
            var area = Math.Abs(c.X - o.X) * Math.Abs(c.Y - o.Y) / 2;
            if (area < hitArea)
            {
                hitArea = area;
                hit = id;
            }
        }
        return hit;
    }

    /// <summary>
    /// 命中坐标 → 失败标记（方框外扩 3pt 容差，标记本身很小；多命中取最近）。
    /// 使用 Redraw 缓存的几何（与绘图同一口径）。
    /// </summary>
    private string? HitTestFailedMark(Point p)
    {
        const double reach = 4 + 3;
        string? hit = null;
        var best = double.MaxValue;
        foreach (var (id, center) in _hitFailedMarks)
        {
            var dx = Math.Abs(p.X - center.X);
            var dy = Math.Abs(p.Y - center.Y);
            if (dx > reach || dy > reach) continue;
            var distance = dx * dx + dy * dy;
            if (distance < best)
            {
                best = distance;
                hit = id;
            }
        }
        return hit;
    }

    /// <summary>
    /// 悬停位置 → 十字光标吸附结果。竖线吸附最近根中心、水平线吸附该根 OHLC 中最接近指针的一档；
    /// 仅在吸附目标变化时才重绘，避免 PointerMoved 高频重建整个图区。
    /// </summary>
    private void UpdateCrosshair(Windows.Foundation.Point position)
    {
        var bars = _state.KlineBars;
        if (bars.Count == 0)
        {
            return;
        }
        var visibleCount = VisibleCount;
        var start = Math.Max(0, bars.Count - visibleCount - _endOffset);
        var end = Math.Min(bars.Count, start + visibleCount);
        // 指针 x 归到可见窗口内的最近一根
        var raw = (int)Math.Round((position.X - PlotLeft - _candleWidth / 2) / _candleWidth);
        var idx = Math.Clamp(raw, 0, end - start - 1);
        var bar = bars[start + idx];
        // 该根 open/high/low/close 中最接近指针 y 的价格档
        var candidates = new[] { bar.Open, bar.High, bar.Low, bar.Close }
            .Where(v => v.HasValue).Select(v => v!.Value).ToList();
        double? price = candidates.Count == 0 ? null
            : candidates.MinBy(v => Math.Abs(PriceForCrosshair(v) - position.Y));

        var changed = idx != _crossLastIdx || price != _crossLastPrice;
        _crosshairPoint = position;
        _crosshairAnchorIdx = idx;
        if (!changed) return;
        _crossLastIdx = idx;
        _crossLastPrice = price;
        Redraw();
    }

    /// <summary>与 Redraw 内 PriceY 同口径（价格 → y），供悬停吸附复用；参数来自 Redraw 当前值域。</summary>
    private double _crossPriceHigh, _crossPriceLow, _crossPriceAreaBottom;
    private double PriceForCrosshair(double p) =>
        _crossPriceHigh > _crossPriceLow
            ? PriceTopInset + (_crossPriceHigh - p) / (_crossPriceHigh - _crossPriceLow) * (_crossPriceAreaBottom - PriceTopInset * 2)
            : 0;

    /// <summary>视口右端能左移的最大根数</summary>
    private int MaxEndOffset => Math.Max(0, _state.KlineBars.Count - VisibleCount);

    /// <summary>明细表单击跳转：目标根移到视口中央，
    /// 同时让 lineId 对应的历史三角形显示 hover 态</summary>
    public void JumpTo(long timeMs, string? lineId = null)
    {
        var bars = _state.KlineBars;
        if (bars.Count == 0)
        {
            return;
        }
        var idx = ChartTool.GlobalBarIndex(bars, timeMs);
        var visibleCount = VisibleCount;
        var start = Math.Max(0, idx - visibleCount / 2);
        _endOffset = Math.Max(0, bars.Count - start - visibleCount);
        _selectedLineId = lineId;
        Redraw();
    }

    /// <summary>品种/周期切换：视口回跟随最新</summary>
    public void ResetView()
    {
        _endOffset = 0;
        _selectedLineId = null;
        _pointerDown = false;
        _panning = false;
        _pointerCaptured = false;
        // 品种/周期切换后视口已换，清掉光标避免错位（鼠标重新移入再接管）
        _crosshairKeyboardActive = false;
        _crosshairPoint = null;
        _crosshairAnchorIdx = null;
        _crossLastIdx = -1;
        _crossLastPrice = null;
        Redraw();
    }

    // ---- 图内左上角周期胶囊 ----

    /// <summary>周期档位点击 → 切换周期（数据链路与原页面工具条一致）</summary>
    private void OnKlinePeriodChipClick(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not string code) return;
        _state.SetKlineRequest(duration: code);
    }

    /// <summary>顶部全景/重置胶囊：与周期药丸同款样式，但不参与选中态。
    /// 可选彩色图标（全景 / 重置带图标；周期档位组是分段选择、保持纯文字）。</summary>
    private Button PeriodChip(string text, Action action, string? glyph = null, Color? iconTint = null)
    {
        var content = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 5,
            VerticalAlignment = VerticalAlignment.Center,
        };
        if (glyph is not null)
        {
            content.Children.Add(new FontIcon
            {
                Glyph = glyph,
                FontSize = 12,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = new SolidColorBrush(iconTint ?? ChartPalette.DimText(_dark)),
            });
        }
        content.Children.Add(new TextBlock
        {
            Text = text,
            FontSize = 12,
            VerticalAlignment = VerticalAlignment.Center,
        });
        var chip = new Button { Content = content, MinHeight = 32 };
        if (glyph is not null) _primaryTextChips.Add(chip);
        chip.Click += (_, _) => { action(); Redraw(); };
        chip.PointerEntered += (_, _) => SetupKlinePeriodChip(chip, false, true);
        chip.PointerExited += (_, _) => SetupKlinePeriodChip(chip, false, false);
        SetupKlinePeriodChip(chip, false, false);
        return chip;
    }

    /// <summary>刷新周期档位选中态（样式同顶栏导航药丸：高 32 胶囊、选中/悬停淡底）</summary>
    private void RefreshKlinePeriodSelection()
    {
        foreach (var chip in _klinePeriodButtons)
        {
            SetupKlinePeriodChip(chip, chip.Tag is string code && code == _state.KlineDuration, false);
        }
    }

    /// <summary>周期药丸配色：选中/悬停淡底、半粗字重，未选中透明底；Tag 是档位码，不动它。
    /// 全景 / 重置的文字取主色，与同行入口胶囊（成交明细等）一致，图标仍保持彩色。</summary>
    private void SetupKlinePeriodChip(Button chip, bool selected, bool hovering)
    {
        chip.Background = new SolidColorBrush(selected || hovering
            ? ChartPalette.ChipFill(_dark)
            : Microsoft.UI.Colors.Transparent);
        chip.BorderThickness = new Thickness(0);
        chip.CornerRadius = new CornerRadius(16);
        chip.Padding = new Thickness(13, 0, 13, 0);
        chip.Foreground = new SolidColorBrush(_primaryTextChips.Contains(chip)
            ? ThemeTokens.For(_dark).Primary
            : ChartPalette.DimText(_dark));
        if (chip.Content is StackPanel stack)
        {
            foreach (var child in stack.Children)
            {
                if (child is TextBlock label)
                {
                    label.FontWeight = selected
                        ? Microsoft.UI.Text.FontWeights.SemiBold
                        : Microsoft.UI.Text.FontWeights.Normal;
                }
            }
        }
        else if (chip.Content is TextBlock label)
        {
            label.FontWeight = selected
                ? Microsoft.UI.Text.FontWeights.SemiBold
                : Microsoft.UI.Text.FontWeights.Normal;
        }
    }

    /// <summary>品种/周期切换后由页面调用，刷新周期选中态</summary>
    public void OnKlineRequestChanged()
    {
        RefreshKlinePeriodSelection();
    }

    /// <summary>当前品种的持仓（真实持仓快照，不靠成交序列启发式）：本单三角形 / 开仓价线的数据源。
    /// 只取仍有手数、且带开仓价的持仓行；开仓时间从成交标记里配同合约同方向的最后一笔开仓。
    /// K 线看实际合约时只取该合约，看主连时按品种码取全部合约。</summary>
    private IReadOnlyList<ChartPositionMark> OpenPositions(IReadOnlyList<ChartTradeMark> marks)
    {
        var variety = KlineVarietyCode;
        var contract = KlineContractSymbol;
        var result = new List<ChartPositionMark>();
        foreach (var pos in _state.ActivePositions)
        {
            if (!ChartTool.MatchesKlineTarget(pos.Symbol, variety, contract) || pos.Volume <= 0 || pos.OpenPrice is not { } openPrice)
            {
                continue;
            }
            var isLong = pos.Direction == "多";
            var openMark = marks.LastOrDefault(m => m.IsOpen && m.Symbol == pos.Symbol && m.IsLong == isLong);
            result.Add(new ChartPositionMark
            {
                Symbol = pos.Symbol,
                IsLong = isLong,
                OpenPrice = openPrice,
                OpenTimeMs = openMark?.TimeMs,
            });
        }
        return result;
    }

    /// <summary>主题切换：更新构造时创建、Redraw 不重建的控件配色，再整体重绘 K 线。</summary>
    public void Refresh(bool dark)
    {
        _dark = dark;
        _overlayText.Foreground = new SolidColorBrush(ChartPalette.DimText(_dark));
        foreach (var zoom in _zoomButtons)
        {
            // 符号是几何线条：主题切换要逐条改 Fill，不能只改 Button 底色
            if (zoom.Content is Grid glyph)
            {
                foreach (var child in glyph.Children)
                {
                    if (child is Rectangle bar)
                    {
                        bar.Fill = new SolidColorBrush(ChartPalette.InfoText(_dark));
                    }
                }
            }
            zoom.Background = new SolidColorBrush(ChartPalette.ZoomButtonFill(_dark, false));
        }
        RefreshKlinePeriodSelection();
        foreach (var fit in _fitButtons) SetupKlinePeriodChip(fit, false, false);
        Redraw();
    }
}

/// <summary>K 线图内部的小样式助手</summary>
internal static class StyleHelper
{
    /// <summary>信息行胶囊（品种 / 周期）：透明底细描边，对齐 mac 壳的信息行胶囊</summary>
    public static void SetupCapsuleChip(Button button, bool dark)
    {
        button.Background = new SolidColorBrush(WithAlpha(ChartPalette.InfoText(dark), 0x14));
        button.BorderThickness = new Thickness(0);
        button.CornerRadius = new CornerRadius(6);
        button.Padding = new Thickness(10, 3, 10, 3);
        button.MinHeight = 24;
        button.Foreground = new SolidColorBrush(ChartPalette.InfoText(dark));
    }

    private static Color WithAlpha(Color c, byte a) => Color.FromArgb(a, c.R, c.G, c.B);
}
