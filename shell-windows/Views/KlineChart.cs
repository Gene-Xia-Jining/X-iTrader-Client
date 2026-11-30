using Microsoft.UI.Text;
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

namespace XTrader.Shell.Views;

/// <summary>
/// 行情 K 线图（无底色，透出页面背景）：蜡烛主图 + 成交量副图 + 底部时间轴 +
/// 左侧价格/成交量两档标注 + 右缘最新价/量 + 右上角缩放控件。
///
/// 客户端只画 K 线原始数据与本账户成交标记（开仓价虚线 / 开平交易连线），
/// 不做任何策略指标计算。数据与订阅状态来自 <see cref="AppState"/>，数据到达后调
/// <see cref="Redraw"/>；绘制元素每次清空重建（约千级 Shape，事件节流 ~1 秒一次，可承受）。
/// </summary>
internal sealed class KlineChart : Grid
{
    // 深底色仅剩明细表跳转标签文字在用（K 线图已改透明底）
    private const string BackgroundHex = "#FF2A2E39";
    private static readonly Color InfoColor = FromHex("#FFD8DCE6");
    private static readonly Color DimColor = FromHex("#FF8A919E");
    private static readonly Color AxisColor = FromHex("#FF9AA1AC");
    private static readonly Color UpColor = FromHex("#FFE0524D");
    private static readonly Color DownColor = FromHex("#FF4EB87A");

    // 比例：左右各留一档标注区（左画高低刻度、右画最新价/量），中间为蜡烛区
    private const double AxisWidth = 58;
    private const double TimeAxisHeight = 12; // 底部时间轴（日期贴底缘，图形整体下移）
    private const double LeftInset = 8;   // 蜡烛区左缘留白（左标注区内侧）
    private const double RightInset = 8;  // 蜡烛区右缘留白（右标注区内侧）
    // 主图与成交量副图之间的横带：周期 / OHLC / 缩放同排落在这里（替代原页面级隐形工具条）
    private const double MidBandHeight = 32;

    private const double DefaultCandleWidth = 8;
    // 下限 0.2：让「适应」能把全部 4000 根铺进图宽（约 0.31/根），与 mac 端一致；
    // 1 点/根在 5 分钟档只能回看约 20 个交易日，仍看不到更早的交易连线
    private const double MinCandleWidth = 0.2;
    private const double MaxCandleWidth = 16;

    private readonly AppState _state;
    private readonly Canvas _plot = new();
    // 主图/副图之间的横带：周期胶囊 + OHLC 信息 + 缩放，跟随绘图区高度定位
    private readonly Grid _midBand = new()
    {
        VerticalAlignment = VerticalAlignment.Top,
        ColumnSpacing = 12,
    };
    private readonly TextBlock _klineInfoText = new()
    {
        FontSize = 12,
        FontWeight = Microsoft.UI.Text.FontWeights.Medium,
        TextTrimming = TextTrimming.CharacterEllipsis,
        VerticalAlignment = VerticalAlignment.Center,
    };
    private readonly List<Button> _klinePeriodButtons = new();
    private readonly TextBlock _overlayText = new()
    {
        FontSize = 12,
        Foreground = new SolidColorBrush(DimColor),
        HorizontalAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Center,
        Visibility = Visibility.Collapsed,
    };

    private double _candleWidth = ReadSavedCandleWidth();
    // 成交标记叠加层显隐：以顶栏开关为准，每次重绘读存档，切换时由顶栏触发重绘
    private bool _showTradeMarks = ReadSavedShowTradeMarks();
    /// 顶栏「显示交易」切换后触发，让所有图表实例按新偏好重绘
    public static event Action? TradeMarksVisibilityChanged;
    private double _plotWidth;
    private double _plotHeight;
    private int? _hoverIndex;
    // 视口偏移：右端往左移的根数（0 = 跟随最新）；跳转历史位置或拖拽平移后 > 0
    private int _endOffset;
    // 明细表单击跳转的焦点时刻（画顶部时间标签 + 定位虚线）
    private long? _focusTimeMs;
    // 指针拖拽平移状态（小幅按住仍按悬停处理）
    private bool _pointerDown;
    private bool _panning;
    private Windows.Foundation.Point _pressPoint;
    private int _pressOffset;
    private int _panLastOffset = -1;

    public KlineChart(AppState state)
    {
        _state = state;
        // 透明底：透出页面背景；同时保证画布空白区参与指针命中（悬停 + 拖拽平移）
        Background = new SolidColorBrush(Windows.UI.Colors.Transparent);

        // ---- 图区：Canvas + 错误/空态覆盖 + 主图/副图之间的横带 ----
        // 周期 / OHLC / 缩放同排落在横带里；悬停解析也在本控件内，信息直接写 _klineInfoText。
        _plot.SizeChanged += (_, e) =>
        {
            _plotWidth = e.NewSize.Width;
            _plotHeight = e.NewSize.Height;
            // 平移/跳转历史时开仓价横线与盈亏三角形锚定视口外的最新一根，线段伸出画布；
            // Canvas 不裁剪子元素，须显式裁剪（与 mac 端 SwiftUI Canvas 自带裁剪一致）
            _plot.Clip = new RectangleGeometry { Rect = new Rect(0, 0, e.NewSize.Width, e.NewSize.Height) };
            PositionMidBand();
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

        // 横带三列：周期贴左 / OHLC 信息吃中间 / 缩放贴右
        _midBand.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        _midBand.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        _midBand.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        // 周期胶囊组（档位平铺直接点选）
        var periodGroup = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        foreach (var duration in KlineDuration.All)
        {
            var chip = new Button { Tag = duration.Code, MinHeight = 24 };
            chip.Click += OnKlinePeriodChipClick;
            chip.Content = new TextBlock
            {
                Text = duration.Code.ToUpperInvariant(),
                FontSize = 12,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center,
            };
            periodGroup.Children.Add(chip);
            _klinePeriodButtons.Add(chip);
        }
        Grid.SetColumn(periodGroup, 0);
        _midBand.Children.Add(periodGroup);

        var infoHolder = new Grid { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        infoHolder.Children.Add(_klineInfoText);
        Grid.SetColumn(infoHolder, 1);
        _midBand.Children.Add(infoHolder);

        var zoomPanel = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
        };
        zoomPanel.Children.Add(ZoomCircleButton("+", () => SetCandleWidth(_candleWidth + 2)));
        zoomPanel.Children.Add(ZoomCircleButton("−", () => SetCandleWidth(_candleWidth - 2)));
        zoomPanel.Children.Add(ZoomTextButton("适应", FitAllBars));
        zoomPanel.Children.Add(ZoomTextButton("重置", () => { SetCandleWidth(DefaultCandleWidth); _endOffset = 0; }));
        Grid.SetColumn(zoomPanel, 2);
        _midBand.Children.Add(zoomPanel);

        var chartArea = new Grid();
        chartArea.Children.Add(_plot);
        chartArea.Children.Add(_overlayText);
        chartArea.Children.Add(_midBand);
        // 透明画刷保证画布空白区也参与指针命中（悬停 + 拖拽平移）
        _plot.Background = new SolidColorBrush(Windows.UI.Colors.Transparent);
        _plot.PointerPressed += OnPlotPointerPressed;
        _plot.PointerMoved += OnPlotPointerMoved;
        _plot.PointerReleased += OnPlotPointerReleased;
        _plot.PointerCaptureLost += OnPlotPointerReleased;
        _plot.PointerExited += (_, _) => { _hoverIndex = null; UpdateInfoRow(); };

        Children.Add(chartArea);
        RefreshKlinePeriodSelection();
    }

    /// <summary>把横带定位到主图底边与副图顶边之间（与主图/副图共用同一纵向切分口径）</summary>
    private void PositionMidBand()
    {
        var contentHeight = _plotHeight - TimeAxisHeight - MidBandHeight;
        var priceAreaBottom = contentHeight - contentHeight * 0.24;
        var inset = AxisWidth + LeftInset;
        _midBand.Margin = new Thickness(inset, priceAreaBottom, inset, 0);
        _midBand.Height = MidBandHeight;
    }

    private static Windows.UI.Color FromHex(string hex) => StyleHelper.FromHex(hex);

    private Button ZoomCircleButton(string label, Action action)
    {
        var button = new Button
        {
            Content = new TextBlock { Text = label, FontSize = 13, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = new SolidColorBrush(InfoColor) },
            Width = 24,
            Height = 24,
            MinWidth = 24,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(12),
            Background = new SolidColorBrush(Windows.UI.Colors.Transparent),
            BorderThickness = new Thickness(1),
            BorderBrush = new SolidColorBrush(FromHex("#B08A919E")),
        };
        button.Click += (_, _) => { action(); Redraw(); };
        return button;
    }

    private Button ZoomTextButton(string label, Action action)
    {
        var button = new Button
        {
            Content = new TextBlock { Text = label, FontSize = 12, Foreground = new SolidColorBrush(InfoColor) },
            Padding = new Thickness(4, 0, 4, 0),
            MinHeight = 24,
            Background = new SolidColorBrush(Windows.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            CornerRadius = new CornerRadius(4),
        };
        button.Click += (_, _) => { action(); Redraw(); };
        return button;
    }

    /// <summary>蜡烛绘图区左右缘：左右各占一档标注区 + 缘留白，中间为蜡烛区</summary>
    private double PlotLeft => AxisWidth + LeftInset;
    private double PlotRight => _plotWidth - AxisWidth - RightInset;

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

    /// <summary>顶栏切换「显示交易」：写存档并通知所有图表实例重绘</summary>
    internal static void SetTradeMarksVisibility(bool show)
    {
        ShellPrefs.Set("kline.showTradeMarks", show.ToString());
        TradeMarksVisibilityChanged?.Invoke();
    }

    /// <summary>数据或布局变化后重绘整个图区（信息行一并刷新）</summary>
    public void Redraw()
    {
        UpdateInfoRow();
        _plot.Children.Clear();
        _overlayText.Visibility = Visibility.Collapsed;

        if (!string.IsNullOrEmpty(_state.KlineError))
        {
            _overlayText.Text = _state.KlineError;
            _overlayText.Visibility = Visibility.Visible;
            return;
        }
        var bars = _state.KlineBars;
        if (bars.Count == 0)
        {
            _overlayText.Text = _state.KlineLoading ? "正在连接天勤获取行情…" : "暂无行情数据";
            _overlayText.Visibility = Visibility.Visible;
            return;
        }

        var plotLeft = PlotLeft;
        var plotRight = PlotRight;
        var plotWidth = plotRight - plotLeft;
        // 主图/副图之间留出 MidBand 放周期/OHLC/缩放；成交量带占剩余绘图区的 24%
        var contentHeight = _plotHeight - TimeAxisHeight - MidBandHeight;
        var volumeHeight = contentHeight * 0.24;
        var priceAreaBottom = contentHeight - volumeHeight;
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

        var marks = ChartTool.MarksFrom(_state.SimTradeHistory, ChartTool.Variety(_state.KlineSymbol));
        var lastOpen = marks.LastOrDefault(m => m.IsOpen);

        double priceLow = double.MaxValue, priceHigh = double.MinValue;
        foreach (var bar in visible)
        {
            if (bar.High is { } h) priceHigh = Math.Max(priceHigh, h);
            if (bar.Low is { } l) priceLow = Math.Min(priceLow, l);
        }
        // 价格轴标注取可见 K 线本身的裸高低（不含开仓价与连线端点，与 server 回测图一致）
        double candleHigh = priceHigh, candleLow = priceLow;
        // 标记层隐藏时纵轴只按可见 K 线 + 最新价标注走，不被标记端点撑开
        if (_showTradeMarks && lastOpen is not null)
        {
            priceHigh = Math.Max(priceHigh, lastOpen.Price);
            priceLow = Math.Min(priceLow, lastOpen.Price);
        }
        // 最新一根（平移/跳转历史时在视口外）的收盘始终纳入值域：右缘最新价标注独立于标记层
        if (bars[^1].Close is { } newestClose)
        {
            priceHigh = Math.Max(priceHigh, newestClose);
            priceLow = Math.Min(priceLow, newestClose);
        }
        // 连线端点也纳入值域：一端在视口外时，线才能伸出边界不被截断。
        // 视口过滤按「交易区间与视口相交」而非端点在视口内：持仓区间横贯视口（两端点都在
        // 视口外）时也要画，否则视口末端左移跨过端点根的瞬间三角形整笔消失；
        // 与本单三角形语义对齐（左外照画、右外不画）
        var lines = ChartTool.LinesFrom(_state.SimTradeHistory, ChartTool.Variety(_state.KlineSymbol), bars, duration.Seconds)
            .Where(l => l.OpenIdx < end && l.CloseIdx >= start)
            .ToList();
        if (_showTradeMarks)
        {
            foreach (var line in lines)
            {
                priceHigh = Math.Max(priceHigh, Math.Max(line.OpenPrice, line.ClosePrice));
                priceLow = Math.Min(priceLow, Math.Min(line.OpenPrice, line.ClosePrice));
            }
        }
        if (priceHigh <= priceLow)
        {
            return;
        }
        var pad = (priceHigh - priceLow) * 0.08;
        priceHigh += pad;
        priceLow -= pad;

        double PriceY(double p) => 6 + (priceHigh - p) / (priceHigh - priceLow) * (priceAreaBottom - 12);
        double X(int i) => plotLeft + i * _candleWidth + _candleWidth / 2;

        // ---- 价格网格与左轴两档标注（可见区 K 线本身的最高/最低价）----
        foreach (var value in new[] { candleHigh, candleLow })
        {
            var y = PriceY(value);
            _plot.Children.Add(new Line { X1 = AxisWidth, Y1 = y, X2 = plotRight + RightInset, Y2 = y, Stroke = new SolidColorBrush(FromHex("#12FFFFFF")), StrokeThickness = 1 });
            _plot.Children.Add(new TextBlock
            {
                Text = ChartTool.FormatPrice(value),
                FontSize = 11,
                Foreground = new SolidColorBrush(AxisColor),
                RenderTransform = new TranslateTransform { X = 4, Y = y - 7 },
            });
        }

        // ---- 交易连线：配对开仓价 → 平仓价，多红空绿实线（三边统一实线样式）。先加入画布，让蜡烛盖在上层保证可读 ----
        // 持仓区间横贯视口时端点在画布外（x 可为负或超右缘），而 Canvas 不裁剪子元素，
        // 会渗入左右轴区并越过首尾 K 线——形状各自带绘图区 Clip，只画到首尾 K 线为止
        double XGlobal(int idx) => X(idx - start);
        Rect PlotRect() => new Rect(plotLeft, 6, plotWidth, priceAreaBottom - 12);
        if (_showTradeMarks)
        {
            foreach (var line in lines)
            {
                _plot.Children.Add(new Line
                {
                    X1 = XGlobal(line.OpenIdx),
                    Y1 = PriceY(line.OpenPrice),
                    X2 = XGlobal(line.CloseIdx),
                    Y2 = PriceY(line.ClosePrice),
                    Stroke = new SolidColorBrush(line.IsLong ? UpColor : DownColor) { Opacity = 0.4 },
                    StrokeThickness = 1,
                    StrokeStartLineCap = PenLineCap.Round,
                    StrokeEndLineCap = PenLineCap.Round,
                    Clip = new RectangleGeometry { Rect = PlotRect() },
                });
            }
        }

        // ---- 蜡烛。亚像素宽度（「适应」铺满全部根时 <1/根）逐根画会整屏重叠成实心块且对象过多，
        //      改按像素列聚合：每列一根高低竖线，颜色取列内最后一根的开收色 ----
        if (_candleWidth < 1)
        {
            var col = -1;
            double colX = 0, colHigh = 0, colLow = 0;
            var colColor = UpColor;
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
                colColor = close >= open ? UpColor : DownColor;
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
                var color = new SolidColorBrush(close >= open ? UpColor : DownColor);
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

        // ---- 历史交易三角形：底边（开仓价横线 开仓根→平仓根）+ 竖边（平仓根封口）+ 填充，
        //      与交易连线（斜边，蜡烛之下）围成封闭三角形；三边统一实线，
        //      填充按该笔盈亏着色（盈红亏绿）。面积远小于持仓三角形，填充透明度需更高才能看清。
        //      同连线裁进绘图区：区间包含视口时两端点在画布外，不裁会整幅越界出 K 线范围 ----
        if (_showTradeMarks)
        {
            foreach (var line in lines)
            {
                var edgeBrush = new SolidColorBrush(line.IsLong ? UpColor : DownColor) { Opacity = 0.4 };
                var profit = line.IsLong ? line.ClosePrice - line.OpenPrice : line.OpenPrice - line.ClosePrice;
                var fillBrush = new SolidColorBrush(profit >= 0 ? UpColor : DownColor) { Opacity = 0.12 };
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
                _plot.Children.Add(new Line
                {
                    X1 = xO, Y1 = yO,
                    X2 = xC, Y2 = yO,
                    Stroke = edgeBrush, StrokeThickness = 1,
                    Clip = new RectangleGeometry { Rect = PlotRect() },
                });
                _plot.Children.Add(new Line
                {
                    X1 = xC, Y1 = yC,
                    X2 = xC, Y2 = yO,
                    Stroke = edgeBrush, StrokeThickness = 1,
                    Clip = new RectangleGeometry { Rect = PlotRect() },
                });
            }
        }

        // ---- 本单开仓价线（仅持仓中）+ 盈亏三角形：横线（开仓根→最新根）多空色实线为三角形底边，
        //      开仓根不在视口内时不画横线（避免看似贯穿图表）；图外段（最新根→右缘标注）中性色，
        //      与最新价指示线同款。已平仓由历史三角形表达，不再画本单开仓价线与标注 ----
        double? FindOpenX()
        {
            for (var i = 0; i < visible.Count; i++)
            {
                var s = visible[i].Datetime;
                var e = i + 1 < visible.Count ? visible[i + 1].Datetime : s + duration.Seconds * 1000L;
                if (lastOpen.TimeMs >= s && lastOpen.TimeMs < e)
                {
                    return X(i);
                }
            }
            return null;
        }
        if (_showTradeMarks && lastOpen is not null && marks.Count > 0 && marks[^1].IsOpen)
        {
            var openColor = lastOpen.IsLong ? UpColor : DownColor;
            var y = PriceY(lastOpen.Price);
            // 锚定数据最新一根（平移/跳转历史时在视口外，线伸出画布被裁剪，拖回跟随最新正好接上）
            var xLast = XGlobal(bars.Count - 1);
            // 图内段：开仓根可见才画，裁进绘图区（端点在视口外时不画进左右轴区）
            if (FindOpenX() is { } startX)
            {
                _plot.Children.Add(new Line
                {
                    X1 = startX,
                    Y1 = y,
                    X2 = xLast,
                    Y2 = y,
                    Stroke = new SolidColorBrush(openColor) { Opacity = 0.4 },
                    StrokeThickness = 1,
                    Clip = new RectangleGeometry { Rect = PlotRect() },
                });
            }
            // 图外段：最新根向右到标注，中性色实线；裁进绘图区，线止于 K 线右缘、只有价格文字留在轴区
            _plot.Children.Add(new Line
            {
                X1 = xLast,
                Y1 = y,
                X2 = _plotWidth - LabelW(ChartTool.FormatPrice(lastOpen.Price)) - 5,
                Y2 = y,
                Stroke = new SolidColorBrush(AxisColor) { Opacity = 0.5 },
                StrokeThickness = 1,
                Clip = new RectangleGeometry { Rect = PlotRect() },
            });
            AddRightLabel(ChartTool.FormatPrice(lastOpen.Price), y, AxisColor);
            // 开仓根在视口左外时从视口最左起笔（三角形向右延伸到最新根，语义正确，左缘裁剪）；
            // 在右外（视口平移到开仓之前的历史）则不画——三角形会覆盖开仓之前的时间段
            double? startX = FindOpenX();
            if (startX is null && ChartTool.GlobalBarIndex(bars, lastOpen.TimeMs) < end)
            {
                startX = 0;
            }
            if (bars[^1].Close is { } lastClose && startX is { } sx)
            {
                var yLast = PriceY(lastClose);
                // 边线多空色实线；填充按本单浮动盈亏着色（盈红亏绿），高度透明
                var profit = lastOpen.IsLong ? lastClose - lastOpen.Price : lastOpen.Price - lastClose;
                var fillBrush = new SolidColorBrush(profit >= 0 ? UpColor : DownColor) { Opacity = 0.05 };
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
            _plot.Children.Add(new TextBlock
            {
                Text = ChartTool.FormatPrice(lastOpen.Price),
                FontSize = 10,
                Foreground = new SolidColorBrush(lastOpen.IsLong ? UpColor : DownColor),
                RenderTransform = new TranslateTransform { X = plotRight - 56, Y = y - 18 },
            });
        }

        // ---- 明细表跳转焦点：顶部时间标签 + 一条虚线延伸到该根最高点上方 ----
        // 成交点标记不再绘制（圆圈/盈亏/箭头都去掉，与 server 回测图一致，只留开→平连线与开仓价虚线）
        if (_focusTimeMs is { } focusMs && bars.Count > 0)
        {
            var idx = ChartTool.GlobalBarIndex(bars, focusMs);
            if (idx >= start && idx < end)
            {
                var fx = X(idx - start);
                var durationForLabel = KlineDuration.FromCode(_state.KlineDuration);
                var label = DateTimeOffset.FromUnixTimeMilliseconds(focusMs).AddHours(8)
                    .ToString(durationForLabel == KlineDuration.Day ? "MM-dd" : "HH:mm", CultureInfo.InvariantCulture);
                var tagWidth = label.Length * 6 + 10;
                var tagX = Math.Min(Math.Max(plotLeft, fx - tagWidth / 2), plotRight - tagWidth);
                const double tagY = 4, tagHeight = 15;
                _plot.Children.Add(new Rectangle
                {
                    Width = tagWidth,
                    Height = tagHeight,
                    RadiusX = 3,
                    RadiusY = 3,
                    Fill = new SolidColorBrush(InfoColor),
                    RenderTransform = new TranslateTransform { X = tagX, Y = tagY },
                });
                _plot.Children.Add(new TextBlock
                {
                    Text = label,
                    FontSize = 9,
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    Foreground = new SolidColorBrush(FromHex(BackgroundHex)),
                    RenderTransform = new TranslateTransform { X = tagX, Y = tagY + 2 },
                });
                var guideTop = tagY + tagHeight + 2;
                var guideBottom = visible[idx - start].High is { } h
                    ? Math.Max(guideTop + 4, PriceY(h) - 18)
                    : guideTop + 20;
                _plot.Children.Add(new Line
                {
                    X1 = fx, Y1 = guideTop, X2 = fx, Y2 = guideBottom,
                    Stroke = new SolidColorBrush(FromHex("#B3D8DCE6")),
                    StrokeThickness = 1.2,
                    StrokeDashArray = new DoubleCollection { 3, 3 },
                });
            }
        }

        // ---- 成交量副图（落在中间横带下方）----
        var volTop = priceAreaBottom + MidBandHeight + 4;
        var volBottom = _plotHeight - TimeAxisHeight - 4;
        var volHeight = Math.Max(8, volBottom - volTop);
        // 最新一根不在视口内时（平移/跳转）其量也纳入基准，右缘量标注才不越过量带顶
        var volMax = Math.Max(
            visible.Where(b => b.Volume is { }).Select(b => b.Volume!.Value).DefaultIfEmpty(0).Max(),
            bars[^1].Volume ?? 0);
        if (volMax > 0)
        {
            foreach (var fraction in new[] { 1.0, 0.5 })
            {
                var y = volBottom - volHeight * fraction;
                var grid = new Line
                {
                    X1 = AxisWidth, Y1 = y, X2 = plotRight + RightInset, Y2 = y,
                    Stroke = new SolidColorBrush(FromHex("#12FFFFFF")),
                    StrokeThickness = 1,
                    StrokeDashArray = new DoubleCollection { 2, 3 },
                };
                _plot.Children.Add(grid);
                _plot.Children.Add(new TextBlock
                {
                    Text = ChartTool.FormatVolume(volMax * fraction),
                    FontSize = 11,
                    Foreground = new SolidColorBrush(AxisColor),
                    RenderTransform = new TranslateTransform { X = 4, Y = y - 7 },
                });
            }
            if (_candleWidth < 1)
            {
                // 亚像素列聚合：每列取最大成交量画 1 像素竖线，与蜡烛同色规则
                var col = -1;
                double colX = 0, colVol = 0;
                var colColor = UpColor;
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
                    colColor = close >= open ? UpColor : DownColor;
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
                    var color = new SolidColorBrush(close >= open ? UpColor : DownColor);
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

        // ---- 右缘最新值：最新一根的收盘价（对应价格高度）与成交量（量条顶端高度），红涨绿跌 ----
        // 平移/跳转历史时最新一根在视口外，标注仍显示它的值（与顶栏 OHLC 同源），指示线从视口最后一根伸到右缘
        var lastBar = bars[^1];
        if (lastBar.Close is { } lastClose)
        {
            var lastColor = BarColor(lastBar.Open, lastClose);
            // 指示线：从视口最后一根中心连到标注文字左缘前 4px（中性浅灰实线，文字宽估算同 AddRightLabel）
            double LabelW(string t) => t.Sum(ch => ch > 127 ? 11 : 6.6);
            var lastX = X(visible.Count - 1);
            var guideBrush = new SolidColorBrush(AxisColor) { Opacity = 0.5 };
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
            AddRightLabel(ChartTool.FormatPrice(lastClose), PriceY(lastClose), lastColor);
            if (lastBar.Volume is { } v2 && v2 > 0)
            {
                AddRightLabel(ChartTool.FormatVolume(v2), vy, lastColor);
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
                Foreground = new SolidColorBrush(AxisColor),
                RenderTransform = new TranslateTransform { X = x - 24, Y = _plotHeight - TimeAxisHeight - 2 },
            });
        }
    }

    /// <summary>K 线涨跌色：收 ≥ 开红涨、否则绿跌；开盘缺失时按涨色处理</summary>
    private static Color BarColor(double? open, double close)
        => open is { } o && o > close ? DownColor : UpColor;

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

    private void OnPlotPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        _pointerDown = true;
        _panning = false;
        _pressPoint = e.GetCurrentPoint(_plot).Position;
        _pressOffset = _endOffset;
        _panLastOffset = -1;
        _plot.CapturePointer(e.Pointer);
    }

    private void OnPlotPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        var position = e.GetCurrentPoint(_plot).Position;
        if (_pointerDown)
        {
            // 横向位移超过阈值才进入平移，小幅按住仍按悬停处理
            if (!_panning && Math.Abs(position.X - _pressPoint.X) <= 6)
            {
                return;
            }
            _panning = true;
            // 拖左看历史、拖右回最新（与 mac 端、server 回测图一致）
            var target = _pressOffset - (int)((position.X - _pressPoint.X) / _candleWidth);
            _endOffset = Math.Max(0, Math.Min(MaxEndOffset, target));
            if (_endOffset != _panLastOffset)
            {
                _panLastOffset = _endOffset;
                _hoverIndex = null;
                Redraw();
            }
            return;
        }
        var idx = (int)((position.X - PlotLeft) / _candleWidth);
        _hoverIndex = idx >= 0 && idx < VisibleCount ? idx : null;
        UpdateInfoRow();
    }

    private void OnPlotPointerReleased(object sender, PointerRoutedEventArgs e)
    {
        _pointerDown = false;
        _panning = false;
        _plot.ReleasePointerCapture(e.Pointer);
    }

    /// <summary>视口右端能左移的最大根数</summary>
    private int MaxEndOffset => Math.Max(0, _state.KlineBars.Count - VisibleCount);

    /// <summary>明细表单击跳转：目标根移到视口中央并画焦点高亮</summary>
    public void JumpTo(long timeMs)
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
        _focusTimeMs = timeMs;
        Redraw();
    }

    /// <summary>品种/周期切换：视口回跟随最新并清掉旧焦点</summary>
    public void ResetView()
    {
        _endOffset = 0;
        _focusTimeMs = null;
        _pointerDown = false;
        _panning = false;
        Redraw();
    }

    /// <summary>横带信息文本：悬停根（或最新根）的时间与 OHLC + 持仓段，浮盈红绿着色</summary>
    private void UpdateInfoRow()
    {
        var bars = _state.KlineBars;
        var duration = KlineDuration.FromCode(_state.KlineDuration);
        var visibleCount = VisibleCount;
        KlineBar? bar = null;
        if (bars.Count > 0)
        {
            var offset = Math.Max(0, bars.Count - visibleCount - _endOffset);
            bar = _hoverIndex is { } idx && offset + idx < bars.Count ? bars[offset + idx] : bars[^1];
        }

        var parts = new List<string>();
        if (bar is not null)
        {
            var time = DateTimeOffset.FromUnixTimeMilliseconds(bar.Datetime).AddHours(8).DateTime;
            var format = duration == KlineDuration.Day ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm";
            parts.Add(time.ToString(format, CultureInfo.InvariantCulture));
            if (bar.Open is { } o) parts.Add($"O {ChartTool.FormatPrice(o)}");
            if (bar.High is { } h) parts.Add($"H {ChartTool.FormatPrice(h)}");
            if (bar.Low is { } l) parts.Add($"L {ChartTool.FormatPrice(l)}");
            if (bar.Close is { } c) parts.Add($"C {ChartTool.FormatPrice(c)}");
            if (bar.Volume is { } v) parts.Add($"量 {ChartTool.FormatVolume(v)}");
        }
        var position = _state.GetCachedRecords("sim").FirstOrDefault()?.Positions
            .FirstOrDefault(p => ChartTool.Variety(p.Symbol) == ChartTool.Variety(_state.KlineSymbol) && p.Volume > 0);
        if (position is not null)
        {
            parts.Add($"    持 {position.Volume} {(position.Direction == "多" ? "多" : "空")}");
        }
        _klineInfoText.Inlines.Clear();
        _klineInfoText.Inlines.Add(new Run { Text = string.Join("  ", parts), Foreground = new SolidColorBrush(FromHex("#FFD8DCE6")) });
        if (position?.FloatProfit is { } profit)
        {
            _klineInfoText.Inlines.Add(new Run
            {
                Text = $"  浮 {ChartTool.FormatProfit(profit)}",
                Foreground = new SolidColorBrush(profit >= 0 ? UpColor : DownColor),
            });
        }
    }

    // ---- 横带周期胶囊 ----

    /// <summary>周期档位点击 → 切换周期（数据链路与原页面工具条一致）</summary>
    private void OnKlinePeriodChipClick(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not string code) return;
        _state.SetKlineRequest(duration: code);
    }

    /// <summary>刷新周期档位选中态（主题由控件固定配色，选中=主题色淡底）</summary>
    private void RefreshKlinePeriodSelection()
    {
        foreach (var chip in _klinePeriodButtons)
        {
            var selected = chip.Tag is string code && code == _state.KlineDuration;
            chip.Background = new SolidColorBrush(selected ? FromHex("#14DEE2E8") : Windows.UI.Colors.Transparent);
            chip.BorderThickness = new Thickness(0);
            chip.CornerRadius = new CornerRadius(6);
            chip.Padding = new Thickness(8, 3, 8, 3);
            chip.Foreground = new SolidColorBrush(selected ? InfoColor : DimColor);
        }
    }

    /// <summary>品种/周期切换后由页面调用，刷新横带周期选中态与视口</summary>
    public void OnKlineRequestChanged()
    {
        RefreshKlinePeriodSelection();
    }
}

/// <summary>K 线图内部的小样式助手</summary>
internal static class StyleHelper
{
    /// <summary>信息行胶囊（品种 / 周期）：透明底细描边，对齐 mac 壳的信息行胶囊</summary>
    public static void SetupCapsuleChip(Button button)
    {
        button.Background = new SolidColorBrush(FromHex("#14D8DCE6"));
        button.BorderThickness = new Thickness(0);
        button.CornerRadius = new CornerRadius(6);
        button.Padding = new Thickness(10, 3, 10, 3);
        button.MinHeight = 24;
        button.Foreground = new SolidColorBrush(FromHex("#FFD8DCE6"));
    }

    public static Color FromHex(string hex)
    {
        var argb = Convert.ToUInt32(hex.TrimStart('#'), 16);
        return Windows.UI.Color.FromArgb(
            (byte)((argb >> 24) & 0xFF),
            (byte)((argb >> 16) & 0xFF),
            (byte)((argb >> 8) & 0xFF),
            (byte)(argb & 0xFF));
    }
}
