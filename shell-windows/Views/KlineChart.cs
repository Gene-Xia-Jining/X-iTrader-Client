using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using System.Globalization;
using Windows.UI;
using XTrader.Shell.State;

namespace XTrader.Shell.Views;

/// <summary>
/// 行情 K 线图（固定深色底，不随主题切换）：顶部信息行 + 蜡烛主图 + 成交量副图 +
/// 底部时间轴 + 右上角缩放控件，外观按设计稿逐像素复刻。
///
/// 客户端只画 K 线原始数据与本账户成交标记（开仓价虚线 / 多开▲空开▼ / 平仓盈亏点），
/// 不做任何策略指标计算。数据与订阅状态来自 <see cref="AppState"/>，数据到达后调
/// <see cref="Redraw"/>；绘制元素每次清空重建（约千级 Shape，事件节流 ~1 秒一次，可承受）。
/// </summary>
internal sealed class KlineChart : Grid
{
    private const string BackgroundHex = "#FF2A2E39";
    private static readonly Color InfoColor = FromHex("#FFD8DCE6");
    private static readonly Color DimColor = FromHex("#FF8A919E");
    private static readonly Color AxisColor = FromHex("#FF9AA1AC");
    private static readonly Color UpColor = FromHex("#FFE0524D");
    private static readonly Color DownColor = FromHex("#FF4EB87A");

    // 与设计稿一致的比例
    private const double AxisWidth = 58;
    private const double TimeAxisHeight = 22;
    private const double LeftInset = 8;

    private const double DefaultCandleWidth = 8;
    private const double MinCandleWidth = 3;
    private const double MaxCandleWidth = 16;

    private readonly AppState _state;
    private readonly Canvas _plot = new();
    private readonly TextBlock _infoText = new()
    {
        FontSize = 12,
        FontWeight = Microsoft.UI.Text.FontWeights.Medium,
        HorizontalAlignment = HorizontalAlignment.Right,
        VerticalAlignment = VerticalAlignment.Center,
        Margin = new Thickness(0, 0, 12, 0),
    };
    private readonly TextBlock _symbolLabel = new() { FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock _periodLabel = new() { FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _symbolButton = new();
    private readonly Button _periodButton = new();
    private readonly TextBlock _overlayText = new()
    {
        FontSize = 12,
        Foreground = new SolidColorBrush(DimColor),
        HorizontalAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Center,
        Visibility = Visibility.Collapsed,
    };

    private double _candleWidth = DefaultCandleWidth;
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

    /// <summary>品种胶囊点击：页面层接住并弹行情品种选择弹层</summary>
    public event Action? SymbolPickerRequested;

    public KlineChart(AppState state)
    {
        _state = state;
        Background = new SolidColorBrush(FromHex(BackgroundHex));

        // ---- 顶部信息行：品种胶囊 + 周期菜单 | 悬停/最新根 OHLC + 持仓 ----
        _symbolButton.Content = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            Children =
            {
                _symbolLabel,
                new TextBlock { Text = "▾", FontSize = 10, VerticalAlignment = VerticalAlignment.Center, Foreground = new SolidColorBrush(DimColor) },
            },
        };
        StyleHelper.SetupCapsuleChip(_symbolButton);
        _symbolButton.Click += (_, _) => SymbolPickerRequested?.Invoke();

        _periodButton.Content = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            Children =
            {
                _periodLabel,
                new TextBlock { Text = "▾", FontSize = 10, VerticalAlignment = VerticalAlignment.Center, Foreground = new SolidColorBrush(DimColor) },
            },
        };
        StyleHelper.SetupCapsuleChip(_periodButton);
        var periodMenu = new MenuFlyout();
        foreach (var duration in KlineDuration.All)
        {
            var item = new MenuFlyoutItem { Text = duration.Title };
            var captured = duration;
            item.Click += (_, _) => _state.SetKlineRequest(duration: captured.Code);
            periodMenu.Items.Add(item);
        }
        _periodButton.Flyout = periodMenu;

        var infoRow = new Grid
        {
            Height = 30,
            ColumnSpacing = 10,
            Margin = new Thickness(12, 0, 0, 0),
        };
        infoRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        infoRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        infoRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        infoRow.Children.Add(_symbolButton);
        Grid.SetColumn(_periodButton, 1);
        infoRow.Children.Add(_periodButton);
        Grid.SetColumn(_infoText, 2);
        infoRow.Children.Add(_infoText);

        // ---- 图区：Canvas + 错误/空态覆盖 + 右上角缩放控件 ----
        _plot.SizeChanged += (_, e) =>
        {
            _plotWidth = e.NewSize.Width;
            _plotHeight = e.NewSize.Height;
            Redraw();
        };

        var zoomPanel = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 8, (int)AxisWidth + 10, 0),
        };
        zoomPanel.Children.Add(ZoomCircleButton("+", () => _candleWidth = Math.Min(MaxCandleWidth, _candleWidth + 2)));
        zoomPanel.Children.Add(ZoomCircleButton("−", () => _candleWidth = Math.Max(MinCandleWidth, _candleWidth - 2)));
        zoomPanel.Children.Add(ZoomTextButton("适应", FitAllBars));
        zoomPanel.Children.Add(ZoomTextButton("重置", () => { _candleWidth = DefaultCandleWidth; _endOffset = 0; }));

        var chartArea = new Grid();
        chartArea.Children.Add(_plot);
        chartArea.Children.Add(_overlayText);
        chartArea.Children.Add(zoomPanel);
        // 透明画刷保证画布空白区也参与指针命中（悬停 + 拖拽平移）
        _plot.Background = new SolidColorBrush(Windows.UI.Colors.Transparent);
        _plot.PointerPressed += OnPlotPointerPressed;
        _plot.PointerMoved += OnPlotPointerMoved;
        _plot.PointerReleased += OnPlotPointerReleased;
        _plot.PointerCaptureLost += OnPlotPointerReleased;
        _plot.PointerExited += (_, _) => { _hoverIndex = null; UpdateInfoRow(); };

        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        Children.Add(infoRow);
        Grid.SetRow(chartArea, 1);
        Children.Add(chartArea);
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

    /// <summary>全部根铺满图宽</summary>
    private void FitAllBars()
    {
        var plot = _plotWidth - AxisWidth - LeftInset;
        if (_state.KlineBars.Count == 0 || plot <= 0)
        {
            return;
        }
        _candleWidth = Math.Min(MaxCandleWidth, Math.Max(MinCandleWidth, plot / _state.KlineBars.Count));
        _endOffset = 0;
    }

    /// <summary>数据或布局变化后重绘整个图区（信息行一并刷新）</summary>
    public void Redraw()
    {
        UpdateInfoRow();
        _plot.Children.Clear();
        _overlayText.Visibility = Visibility.Collapsed;

        var duration = KlineDuration.FromCode(_state.KlineDuration);
        _periodLabel.Text = duration.Title;
        _symbolLabel.Text = SymbolShortLabel();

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

        var plotWidth = _plotWidth - AxisWidth;
        // 成交量带占绘图区（去掉时间轴）的 24%，与 server 回测图一致
        var volumeHeight = (_plotHeight - TimeAxisHeight) * 0.24;
        var priceAreaBottom = _plotHeight - volumeHeight - TimeAxisHeight;
        if (plotWidth <= 0 || priceAreaBottom <= 40)
        {
            return;
        }

        var visibleCount = Math.Max(1, (int)((plotWidth - LeftInset) / _candleWidth));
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
        if (lastOpen is not null)
        {
            priceHigh = Math.Max(priceHigh, lastOpen.Price);
            priceLow = Math.Min(priceLow, lastOpen.Price);
        }
        // 连线端点也纳入值域：一端在视口外时，线才能伸出边界不被截断
        var lines = ChartTool.LinesFrom(marks, bars)
            .Where(l => (l.OpenIdx >= start && l.OpenIdx < end) || (l.CloseIdx >= start && l.CloseIdx < end))
            .ToList();
        foreach (var line in lines)
        {
            priceHigh = Math.Max(priceHigh, Math.Max(line.OpenPrice, line.ClosePrice));
            priceLow = Math.Min(priceLow, Math.Min(line.OpenPrice, line.ClosePrice));
        }
        if (priceHigh <= priceLow)
        {
            return;
        }
        var pad = (priceHigh - priceLow) * 0.08;
        priceHigh += pad;
        priceLow -= pad;

        double PriceY(double p) => 6 + (priceHigh - p) / (priceHigh - priceLow) * (priceAreaBottom - 12);
        double X(int i) => LeftInset + i * _candleWidth + _candleWidth / 2;

        // ---- 价格网格与右轴两档标注（可见区 K 线本身的最高/最低价）----
        foreach (var value in new[] { candleHigh, candleLow })
        {
            var y = PriceY(value);
            _plot.Children.Add(new Line { X1 = 0, Y1 = y, X2 = plotWidth, Y2 = y, Stroke = new SolidColorBrush(FromHex("#12FFFFFF")), StrokeThickness = 1 });
            _plot.Children.Add(new TextBlock
            {
                Text = ChartTool.FormatPrice(value),
                FontSize = 11,
                Foreground = new SolidColorBrush(AxisColor),
                RenderTransform = new TranslateTransform { X = plotWidth + 4, Y = y - 7 },
            });
        }

        // ---- 交易连线：开仓价 → 平仓价，多红空绿圆点虚线。先加入画布，让蜡烛盖在上层保证可读 ----
        double XGlobal(int idx) => X(idx - start);
        foreach (var line in lines)
        {
            _plot.Children.Add(new Line
            {
                X1 = XGlobal(line.OpenIdx),
                Y1 = PriceY(line.OpenPrice),
                X2 = XGlobal(line.CloseIdx),
                Y2 = PriceY(line.ClosePrice),
                Stroke = new SolidColorBrush(line.IsLong ? UpColor : DownColor),
                StrokeThickness = 2.5,
                StrokeStartLineCap = PenLineCap.Round,
                StrokeEndLineCap = PenLineCap.Round,
                StrokeDashArray = new DoubleCollection { 0.5, 5 },
            });
        }

        // ---- 蜡烛 ----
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

        // ---- 本单开仓价虚线：多红空绿，从开仓根延伸到图右缘，线上标价格 ----
        if (lastOpen is not null)
        {
            var y = PriceY(lastOpen.Price);
            var startX = 0.0;
            for (var i = 0; i < visible.Count; i++)
            {
                var start = visible[i].Datetime;
                var end = i + 1 < visible.Count ? visible[i + 1].Datetime : start + duration.Seconds * 1000L;
                if (lastOpen.TimeMs >= start && lastOpen.TimeMs < end)
                {
                    startX = X(i);
                    break;
                }
            }
            var dash = new Line
            {
                X1 = startX,
                Y1 = y,
                X2 = plotWidth,
                Y2 = y,
                Stroke = new SolidColorBrush(lastOpen.IsLong ? UpColor : DownColor),
                StrokeThickness = 1,
                StrokeDashArray = new DoubleCollection { 4, 3 },
            };
            _plot.Children.Add(dash);
            _plot.Children.Add(new TextBlock
            {
                Text = ChartTool.FormatPrice(lastOpen.Price),
                FontSize = 10,
                Foreground = new SolidColorBrush(lastOpen.IsLong ? UpColor : DownColor),
                RenderTransform = new TranslateTransform { X = plotWidth - 56, Y = y - 18 },
            });
        }

        // ---- 成交点标记：多开▲下方、空开▼上方；平仓画圆圈并标盈亏 ----
        foreach (var mark in marks)
        {
            int? markIndex = null;
            for (var i = 0; i < visible.Count; i++)
            {
                var start = visible[i].Datetime;
                var end = i + 1 < visible.Count ? visible[i + 1].Datetime : start + duration.Seconds * 1000L;
                if (mark.TimeMs >= start && mark.TimeMs < end)
                {
                    markIndex = i;
                    break;
                }
            }
            if (markIndex is not { } idx)
            {
                continue;
            }
            var x = X(idx);
            var color = new SolidColorBrush(mark.IsLong ? UpColor : DownColor);
            if (mark.IsOpen)
            {
                var anchor = mark.IsLong ? visible[idx].Low ?? mark.Price : visible[idx].High ?? mark.Price;
                var y = PriceY(anchor) + (mark.IsLong ? 10 : -10);
                var r = 4;
                // Polygon 三角形：多开尖朝下、空开尖朝上
                var triangle = new Polygon
                {
                    Fill = color,
                    Points = mark.IsLong
                        ? new PointCollection { new Windows.Foundation.Point(x, y + r), new Windows.Foundation.Point(x - r, y - r), new Windows.Foundation.Point(x + r, y - r) }
                        : new PointCollection { new Windows.Foundation.Point(x, y - r), new Windows.Foundation.Point(x - r, y + r), new Windows.Foundation.Point(x + r, y + r) },
                };
                _plot.Children.Add(triangle);
            }
            else
            {
                var y = PriceY(mark.Price);
                _plot.Children.Add(new Ellipse
                {
                    Width = 7,
                    Height = 7,
                    Stroke = color,
                    StrokeThickness = 1.5,
                    RenderTransform = new TranslateTransform { X = x - 3.5, Y = y - 3.5 },
                });
                if (mark.Profit is { } profit)
                {
                    _plot.Children.Add(new TextBlock
                    {
                        Text = ChartTool.FormatProfit(profit),
                        FontSize = 9,
                        Foreground = new SolidColorBrush(profit >= 0 ? UpColor : DownColor),
                        RenderTransform = new TranslateTransform { X = x - 20, Y = y + 8 },
                    });
                }
            }
        }

        // ---- 明细表跳转焦点：顶部时间标签 + 一条虚线延伸到该根最高点上方 ----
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
                var tagX = Math.Min(Math.Max(LeftInset, fx - tagWidth / 2), plotWidth - tagWidth);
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
                    ? Math.Max(guideTop + 4, PriceY(h) - 6)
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

        // ---- 成交量副图 ----
        var volTop = priceAreaBottom + 4;
        var volBottom = _plotHeight - TimeAxisHeight - 4;
        var volHeight = Math.Max(8, volBottom - volTop);
        var volMax = visible.Where(b => b.Volume is { }).Select(b => b.Volume!.Value).DefaultIfEmpty(0).Max();
        if (volMax > 0)
        {
            foreach (var fraction in new[] { 1.0, 0.5 })
            {
                var y = volBottom - volHeight * fraction;
                var grid = new Line
                {
                    X1 = 0, Y1 = y, X2 = plotWidth, Y2 = y,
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
                    RenderTransform = new TranslateTransform { X = plotWidth + 4, Y = y - 7 },
                });
            }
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
                RenderTransform = new TranslateTransform { X = x - 24, Y = _plotHeight - TimeAxisHeight + 3 },
            });
        }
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
        var visibleCount = Math.Max(1, (int)((_plotWidth - AxisWidth - LeftInset) / _candleWidth));
        var idx = (int)((position.X - LeftInset) / _candleWidth);
        _hoverIndex = idx >= 0 && idx < visibleCount ? idx : null;
        UpdateInfoRow();
    }

    private void OnPlotPointerReleased(object sender, PointerRoutedEventArgs e)
    {
        _pointerDown = false;
        _panning = false;
        _plot.ReleasePointerCapture(e.Pointer);
    }

    /// <summary>视口右端能左移的最大根数</summary>
    private int MaxEndOffset =>
        Math.Max(0, _state.KlineBars.Count - Math.Max(1, (int)((_plotWidth - AxisWidth - LeftInset) / _candleWidth)));

    /// <summary>明细表单击跳转：目标根移到视口中央并画焦点高亮</summary>
    public void JumpTo(long timeMs)
    {
        var bars = _state.KlineBars;
        if (bars.Count == 0)
        {
            return;
        }
        var idx = ChartTool.GlobalBarIndex(bars, timeMs);
        var visibleCount = Math.Max(1, (int)((_plotWidth - AxisWidth - LeftInset) / _candleWidth));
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

    /// <summary>信息行：悬停根（或最新根）的时间与 OHLC + 持仓段（浮盈按红绿着色）</summary>
    private void UpdateInfoRow()
    {
        var bars = _state.KlineBars;
        var duration = KlineDuration.FromCode(_state.KlineDuration);
        var visibleCount = Math.Max(1, (int)((_plotWidth - AxisWidth - LeftInset) / _candleWidth));
        KlineBar? bar = null;
        if (bars.Count > 0)
        {
            var offset = Math.Max(0, bars.Count - visibleCount - _endOffset);
            bar = _hoverIndex is { } idx && offset + idx < bars.Count ? bars[offset + idx] : bars[^1];
        }

        _infoText.Inlines.Clear();
        if (bar is not null)
        {
            var time = DateTimeOffset.FromUnixTimeMilliseconds(bar.Datetime).AddHours(8).DateTime;
            var format = duration == KlineDuration.Day ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm";
            var parts = new List<string> { time.ToString(format, CultureInfo.InvariantCulture) };
            if (bar.Open is { } o) parts.Add($"O {ChartTool.FormatPrice(o)}");
            if (bar.High is { } h) parts.Add($"H {ChartTool.FormatPrice(h)}");
            if (bar.Low is { } l) parts.Add($"L {ChartTool.FormatPrice(l)}");
            if (bar.Close is { } c) parts.Add($"C {ChartTool.FormatPrice(c)}");
            if (bar.Volume is { } v) parts.Add($"量 {ChartTool.FormatVolume(v)}");
            _infoText.Inlines.Add(new Run { Text = string.Join("  ", parts), Foreground = new SolidColorBrush(InfoColor) });
        }
        var position = _state.GetCachedRecords("sim").FirstOrDefault()?.Positions
            .FirstOrDefault(p => ChartTool.Variety(p.Symbol) == ChartTool.Variety(_state.KlineSymbol) && p.Volume > 0);
        if (position is not null)
        {
            _infoText.Inlines.Add(new Run { Text = $"    持 {position.Volume} {(position.Direction == "BUY" ? "多" : "空")}", Foreground = new SolidColorBrush(InfoColor) });
            if (position.FloatProfit is { } profit)
            {
                _infoText.Inlines.Add(new Run
                {
                    Text = $"  浮 {ChartTool.FormatProfit(profit)}",
                    Foreground = new SolidColorBrush(profit >= 0 ? UpColor : DownColor),
                });
            }
        }
    }

    /// <summary>信息行左侧品种短文案：代码 | 中文名（同设计稿「SA | 纯碱」）</summary>
    private string SymbolShortLabel()
    {
        var symbol = _state.KlineSymbol;
        var variety = ChartTool.Variety(symbol);
        return _state.ServerSymbolNames.TryGetValue(symbol, out var name) && name.Length > 0
            ? $"{variety} | {name}"
            : variety;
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
