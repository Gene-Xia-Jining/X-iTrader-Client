using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using XTrader.Shell.State;
using XTrader.Shell.Theme;

namespace XTrader.Shell.Views;

/// <summary>
/// 逐笔交易明细表（行情区右侧栏）：策略/合约/类型/日期/时间/价格/盈亏/盈亏% 八列，
/// 列宽按内容自适应，末尾一列吃掉剩余宽度。数据装配见
/// <see cref="TradeDetailBuilder.Build"/>，行元素每次清空重建。
/// </summary>
internal sealed class TradeDetailTable : Grid
{
    private const double RowHeight = 34;

    /// <summary>无数据时数据区保留的行数：只留表头会塌成一条窄框，留 3 行放下空态提示</summary>
    private const int EmptyRowCount = 3;

    /// <summary>列定义：Width 为 null 表示吃掉剩余宽度</summary>
    private sealed record ColumnSpec(string Title, double? MinWidth);

    // 列宽按内容自适应（同历史成交表口径）：max(下限, 最大字符宽 × 系数 + 边距)
    private static readonly ColumnSpec[] Columns =
    [
        new("策略", 70), new("合约", 60), new("类型", 44), new("日期", 84), new("时间", 88),
        new("价格", 56), new("盈亏", 56), new("盈亏%", 56), new("", null),
    ];

    private readonly Grid _header = new();
    private readonly StackPanel _body = new();
    private readonly ScrollViewer _scroll = new();
    private string _lastScrollKey = "";
    private StackPanel? _summaryHost;
    private readonly Rectangle _summarySeparator = new() { Height = 1, Margin = new Thickness(12, 0, 12, 0) };
    private readonly TextBlock _summaryText = new()
    {
        FontSize = 12,
    };
    private readonly TextBlock _summaryProfit = new()
    {
        FontSize = 12,
        FontWeight = FontWeights.SemiBold,
    };

    /// <summary>行单击：传跳转目标成交的毫秒时间与关联三角形的平仓成交 id（时间解析失败不触发），
    /// 页面接住后让 K 线图跳转并让对应三角形显示 hover 态</summary>
    public event Action<long, string?>? RowClicked;

    /// <summary>行双击：传整条成交记录，页面弹出成交详情</summary>
    public event Action<TradeRecord>? RowDoubleClicked;

    /// <summary>点击表格空白：页面把 K 线图视口恢复到跟随最新并清掉三角形 hover 态</summary>
    public event Action? SelectionCleared;

    /// <summary>来源显示格式化（详情弹窗用）：由页面注入，复用历史成交表的「策略｜1003」口径</summary>
    public Func<string, string>? SourceFormatter { get; set; }

    /// <summary>当前日期范围与排序（供页面刷新标题笔数）</summary>
    public string DateRange => _dateRange;
    public bool NewestFirst => _newestFirst;
    /// <summary>自定义区间的起止日期（页面切换后恢复过滤状态用）</summary>
    public DateTimeOffset CustomStart => _customStart;
    public DateTimeOffset CustomEnd => _customEnd;

    /// <summary>恢复过滤状态（页面重建后从 AppState 的 PagePopupState 读回）：刷新过滤条选中态并重绘</summary>
    public void RestoreFilter(string dateRange, bool newestFirst, DateTimeOffset customStart, DateTimeOffset customEnd)
    {
        _dateRange = dateRange;
        _newestFirst = newestFirst;
        _customStart = customStart;
        _customEnd = customEnd;
        RefreshFilterBar();
        Render(_lastTrades, _lastVariety);
    }

    private string? _selectedId;
    private string? _relatedSelectedId;
    private bool _dark;
    private IReadOnlyList<TradeRecord> _lastTrades = Array.Empty<TradeRecord>();
    private string? _lastVariety;
    private string _dateRange = "all";
    // 默认最新在后（旧→新，符合阅读顺序）
    private bool _newestFirst = false;
    /// <summary>自定义区间的起止日期（北京时间日粒度，含起止当天）：默认近一年到今日，与 mac 壳同口径</summary>
    private DateTimeOffset _customStart = DateTimeOffset.Now.AddYears(-1);
    private DateTimeOffset _customEnd = DateTimeOffset.Now;

    /// <summary>过滤条件变更：页面据此重绘表格并刷新标题笔数</summary>
    public event Action? FilterChanged;

    /// <summary>共用的分段胶囊样式（App.xaml），取不到时退回默认 Button 模板</summary>
    private static Style? SegmentSliceStyle() =>
        Application.Current?.Resources.TryGetValue("SegmentSliceButtonStyle", out var style) == true
            ? style as Style
            : null;

    // 单击延迟派发，双击命中则取消，避免「跳图 + 弹窗」同时触发
    private readonly DispatcherTimer _singleTapTimer = new() { Interval = TimeSpan.FromMilliseconds(300) };
    private TradeRecord? _pendingSingleTap;
    private string? _lastTapTradeId;
    private long _lastTapTime;

    /// <summary>页面给到的可用高度（表头 + 数据区 + 统计的上限）；NaN = 尚未量到</summary>
    private double _availableHeight = double.NaN;
    /// <summary>本次渲染的行数，供高度封顶计算</summary>
    private int _renderedRowCount;
    /// <summary>防重入：ApplyHeight 会改自身 Height，表头/统计栏随之重排</summary>
    private bool _applyingHeight;

    public TradeDetailTable(bool dark)
    {
        _dark = dark;
        _singleTapTimer.Tick += OnSingleTapTimerTick;
        Background = new SolidColorBrush(ChartPalette.Background(_dark));
        _summaryText.Foreground = new SolidColorBrush(ChartPalette.DimText(_dark));

        // 三行：表头 / 数据区 / 底部统计。过滤条在表格之外，由页面放到表格 Host 上方
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        BuildHeader();
        BuildFilterBar();
        Grid.SetRow(_header, 0);
        Children.Add(_header);

        _scroll.Content = _body;
        // 与 mac 的 ScrollView(.vertical) 一致：只纵向滚动，不显示横向滚动条
        _scroll.HorizontalScrollMode = ScrollMode.Disabled;
        _scroll.HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled;
        _scroll.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        Grid.SetRow(_scroll, 1);
        Children.Add(_scroll);

        var summaryPanel = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 4,
            Padding = new Thickness(12, 8, 12, 8),
        };
        summaryPanel.Children.Add(_summaryText);
        summaryPanel.Children.Add(_summaryProfit);
        // 顶部分隔线（对齐历史成交统计栏）
        _summaryHost = new StackPanel();
        _summarySeparator.Fill = new SolidColorBrush(ChartPalette.Separator(_dark));
        _summaryHost.Children.Add(_summarySeparator);
        _summaryHost.Children.Add(summaryPanel);
        Grid.SetRow(_summaryHost, 2);
        Children.Add(_summaryHost);

        // 点击表行之外（表头/末列空白/统计栏/数据区行间空白）取消选中：
        // 向上遍历命中链，遇到数据行（Tag 标记）即视为行内点击不清；否则清
        Tapped += (_, args) =>
        {
            if (IsBlankTarget(args.OriginalSource)) ClearSelection();
        };

        // 表头 / 统计栏真实高度变化（字号、边距调整）后重算封顶高度，避免硬编码算偏
        SizeChanged += (_, args) =>
        {
            if (args.NewSize.Height > 0) ApplyHeight();
        };
    }

    /// <summary>页面把可用高度（过滤条之外的全部高度）传进来，表格据此封顶；内容更矮则按内容收</summary>
    public void SetAvailableHeight(double available)
    {
        if (double.IsNaN(available) || available <= 0) return;
        if (Math.Abs(available - _availableHeight) < 0.5) return;
        _availableHeight = available;
        ApplyHeight();
    }

    /// <summary>高度自适应：内容高度（表头 + 行 × 34 + 统计）封顶到可用高度</summary>
    private void ApplyHeight()
    {
        if (_applyingHeight || double.IsNaN(_availableHeight)) return;
        var headerHeight = _header.ActualHeight > 0 ? _header.ActualHeight : 30;
        var summaryHeight = _summaryHost is { Visibility: Visibility.Visible } host && host.ActualHeight > 0
            ? host.ActualHeight
            : 0;
        var rowCount = _renderedRowCount == 0 ? EmptyRowCount : _renderedRowCount;
        var content = headerHeight + rowCount * RowHeight + summaryHeight;
        var target = Math.Min(content, Math.Max(headerHeight, _availableHeight));

        if (Math.Abs(target - Height) < 0.5) return;
        _applyingHeight = true;
        Height = target;
        _applyingHeight = false;
    }

    /// <summary>判断是否点在了表行之外的空白处：命中链上带 RowTag 的数据行不算</summary>
    private bool IsBlankTarget(object? source)
    {
        while (source is FrameworkElement element && !ReferenceEquals(element, this))
        {
            if (ReferenceEquals(element.Tag, RowTag)) return false;
            source = VisualTreeHelper.GetParent(element);
        }
        return true;
    }

    private static readonly object RowTag = new();

    /// <summary>过滤条（日期 + 最新在前）：由页面挂到表格上方的独立 Host，不属于表格本体</summary>
    public UIElement FilterBar => _filterBar;

    // 过滤条无底色，与周期档位同款药丸直接融进页面背景；隔离于表格圆角底
    private readonly StackPanel _filterBar = new()
    {
        Orientation = Orientation.Horizontal,
        VerticalAlignment = VerticalAlignment.Center,
    };

    private readonly List<Button> _dateChips = [];
    private Button? _orderChip;
    /// <summary>自定义区间弹窗是否已打开：同一时间只能开一个 ContentDialog，重复点击直接忽略</summary>
    private ContentDialog? _customRangeDialog;

    private void BuildFilterBar()
    {
        var dateGroup = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        // 自定义区间单独渲染：点按只弹窗不改档，确定后才切到 custom，取消（或点弹窗外部）回到之前的档位选择
        var customChip = BuildSegmentChip("custom", "自定义区间", _ => ShowCustomRangePicker());
        _dateChips.Add(customChip);
        dateGroup.Children.Add(customChip);
        foreach (var (key, label) in new[]
                 {
                     ("all", "全部日期"), ("1y", "1 年"), ("30d", "30天"), ("today", "今日"),
                 })
        {
            var chip = BuildSegmentChip(key, label, key =>
            {
                _dateRange = key;
                RefreshFilterBar();
                FilterChanged?.Invoke();
            });
            _dateChips.Add(chip);
            dateGroup.Children.Add(chip);
        }
        _filterBar.Children.Add(dateGroup);

        _orderChip = BuildSegmentChip("order", _newestFirst ? "最新在前" : "最新在后", _ =>
        {
            _newestFirst = !_newestFirst;
            RefreshFilterBar();
            FilterChanged?.Invoke();
        });
        _orderChip.Margin = new Thickness(8, 0, 0, 0);
        _filterBar.Children.Add(_orderChip);
    }

    /// <summary>「自定义区间」日期选择弹窗：选起止日期后确定，按北京时间日粒度过滤（含起止当天）</summary>
    private async void ShowCustomRangePicker()
    {
        if (_customRangeDialog is not null || XamlRoot is null) return;

        var startPicker = new CalendarDatePicker
        {
            Date = _customStart,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        var endPicker = new CalendarDatePicker
        {
            Date = _customEnd,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        var dimBrush = new SolidColorBrush(ChartPalette.DimText(_dark));

        StackPanel Field(string label, CalendarDatePicker picker)
        {
            var column = new StackPanel { Spacing = 3 };
            column.Children.Add(new TextBlock { Text = label, FontSize = 12, Foreground = dimBrush });
            column.Children.Add(picker);
            return column;
        }

        var dates = new Grid { ColumnSpacing = 8 };
        dates.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        dates.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        dates.Children.Add(Field("起始", startPicker));
        var endField = Field("结束", endPicker);
        Grid.SetColumn(endField, 1);
        dates.Children.Add(endField);

        var dialog = new ContentDialog
        {
            Title = "自定义区间",
            Content = dates,
            PrimaryButtonText = "确定",
            CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Primary,
            RequestedTheme = _dark ? ElementTheme.Dark : ElementTheme.Light,
            XamlRoot = XamlRoot,
        };
        dialog.PrimaryButtonClick += (_, _) =>
        {
            if (startPicker.Date is { } start) _customStart = start;
            if (endPicker.Date is { } end) _customEnd = end;
            // 选反时自动交换，避免区间为空
            if (_customEnd < _customStart)
            {
                (_customStart, _customEnd) = (_customEnd, _customStart);
            }
            _dateRange = "custom";
            RefreshFilterBar();
            FilterChanged?.Invoke();
        };
        _customRangeDialog = dialog;
        try
        {
            await dialog.ShowAsync();
        }
        finally
        {
            _customRangeDialog = null;
        }
    }

    /// <summary>过滤条药丸：与周期档位（KlineChart.SetupKlinePeriodChip）同款——高 32 胶囊、选中/悬停淡底、透明底</summary>
    private Button BuildSegmentChip(string key, string label, Action<string> onSelect)
    {
        var btn = new Button
        {
            Style = SegmentSliceStyle(),
            Tag = key,
            Content = new TextBlock { Text = label, FontSize = 12, VerticalAlignment = VerticalAlignment.Center },
            MinHeight = 32,
        };
        btn.Click += (_, _) => onSelect(key);
        btn.PointerEntered += (_, _) => ApplyChipStyle(btn, ChipSelected(btn), hovering: true);
        btn.PointerExited += (_, _) => ApplyChipStyle(btn, ChipSelected(btn), hovering: false);
        ApplyChipStyle(btn, ChipSelected(btn), hovering: false);
        return btn;
    }

    /// <summary>药丸当前是否选中：日期切片按 _dateRange，排序按 _newestFirst</summary>
    private bool ChipSelected(Button chip) =>
        chip.Tag is string key && (key == "order" ? _newestFirst : key == _dateRange);

    /// <summary>刷新过滤条切片选中态：日期切片嵌在 StackPanel 里，用字段列表逐个更新</summary>
    private void RefreshFilterBar()
    {
        foreach (var chip in _dateChips)
        {
            ApplyChipStyle(chip, ChipSelected(chip), hovering: false);
        }
        if (_orderChip is { } order)
        {
            if (order.Content is TextBlock label)
            {
                label.Text = _newestFirst ? "最新在前" : "最新在后";
            }
            ApplyChipStyle(order, ChipSelected(order), hovering: false);
        }
    }

    /// <summary>药丸配色：选中/悬停淡底、半粗字重，未选中透明底（照搬周期档位配色）</summary>
    private void ApplyChipStyle(Button chip, bool selected, bool hovering)
    {
        chip.Background = new SolidColorBrush(selected || hovering
            ? ChartPalette.ChipFill(_dark)
            : Microsoft.UI.Colors.Transparent);
        chip.BorderThickness = new Thickness(0);
        chip.CornerRadius = new CornerRadius(16);
        chip.Padding = new Thickness(13, 0, 13, 0);
        if (chip.Content is TextBlock label)
        {
            label.Foreground = new SolidColorBrush(ChartPalette.DimText(_dark));
            label.FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal;
        }
    }

    private void BuildHeader()
    {
        _header.ColumnSpacing = 0;
        _header.ColumnDefinitions.Clear();
        var widths = ColumnWidths(Array.Empty<TradeDetailRow>());
        for (var i = 0; i < Columns.Length; i++)
        {
            _header.ColumnDefinitions.Add(new ColumnDefinition
            {
                Width = widths[i] is { } w ? new GridLength(w) : new GridLength(1, GridUnitType.Star),
            });
            var cell = new TextBlock
            {
                Text = Columns[i].Title,
                FontSize = 12,
                Foreground = new SolidColorBrush(ChartPalette.InfoText(_dark)),
                Margin = new Thickness(0, 6, 0, 6),
            };
            _header.Children.Add(cell);
            Grid.SetColumn(cell, i);
        }
        _header.Padding = new Thickness(12, 0, 12, 0);
        _header.Background = new SolidColorBrush(ChartPalette.HeaderFill(_dark));
    }

    /// <summary>按当前显示行计算各列宽度：max(下限, 最大字符宽 × 8 + 16)；null 列吃掉剩余</summary>
    private double?[] ColumnWidths(IReadOnlyList<TradeDetailRow> rows)
    {
        var widths = new double?[Columns.Length];
        for (var i = 0; i < Columns.Length; i++)
        {
            var spec = Columns[i];
            if (spec.MinWidth is null) continue;   // 末列 Star
            var maxUnits = TextUnits(spec.Title);
            foreach (var row in rows)
            {
                maxUnits = Math.Max(maxUnits, TextUnits(CellText(i, row)));
            }
            widths[i] = Math.Max(spec.MinWidth.Value, maxUnits * 8.0 + 16);
        }
        return widths;
    }

    /// <summary>最近一次渲染的列宽合计（含行左右内边距 12×2），供页面定浮层宽度。
    /// 客户端 8 列合计可能超过 server 基准 636，硬编码会把右侧内边距挤没。</summary>
    public double ContentWidth { get; private set; } = 636;

    /// <summary>字符显示宽度：中文/全角按 2 个单位，ASCII 按 1 个（对齐历史成交表口径）</summary>
    private static int TextUnits(string text)
    {
        var total = 0;
        foreach (var ch in text) total += ch > 127 ? 2 : 1;
        return total;
    }

    /// <summary>单元格文本（列宽自适应统计与渲染共用同一口径）</summary>
    private string CellText(int column, TradeDetailRow row) => column switch
    {
        0 => SourceFormatter?.Invoke(row.Trade.Source) ?? row.Trade.Source,
        1 => row.Trade.Symbol,
        2 => row.TypeText,
        3 => ChartTool.SplitTradeTime(row.Trade.TradeTime).Date,
        4 => ChartTool.SplitTradeTime(row.Trade.TradeTime).Time,
        5 => row.Trade.Price is { } price ? $"{price:0}" : "",
        6 => row.Trade.RealizedProfit is { } profit ? ChartTool.FormatProfit(profit) : "",
        7 => row.ProfitPercent is { } percent ? $"{percent:+0.00;-0.00}%" : "",
        _ => "",
    };

    /// <summary>滚到最新记录所在端：默认「最新在后」滚到底，切到「最新在前」滚到顶（照 server signalTablePanel）</summary>
    public void ScrollToNewest()
    {
        // 等本次 Render / 高度封顶的重排跑完，ScrollableHeight 才是最新值
        var queue = DispatcherQueue ?? Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        if (queue is null) return;
        queue.TryEnqueue(() =>
        {
            UpdateLayout();
            _scroll.ChangeView(null, _newestFirst ? 0 : _scroll.ScrollableHeight, null);
        });
    }

    /// <summary>触发重滚的键：行集合变化（新成交 / 过滤条件）或切换排序时改变</summary>
    private string ScrollKey(IReadOnlyList<TradeDetailRow> rows) =>
        $"{rows.Count}|{(rows.Count > 0 ? rows[0].Trade.Id : "")}|{(rows.Count > 0 ? rows[^1].Trade.Id : "")}|{_newestFirst}|{RangeKey}";

    /// <summary>当前日期档位的唯一标识：自定义区间带上起止日期，改动日期也能触发重滚与刷新</summary>
    private string RangeKey => _dateRange == "custom"
        ? $"custom/{ChartTool.BeijingDay(_customStart)}/{ChartTool.BeijingDay(_customEnd)}"
        : _dateRange;

    /// <summary>重建行：trades 已由调用方传入全量，品种过滤与 FIFO 盈亏% 在 Build 里完成</summary>
    public void Render(IReadOnlyList<TradeRecord> trades, string? varietyCode)
    {
        _lastTrades = trades;
        _lastVariety = varietyCode;
        var rows = TradeDetailBuilder.Build(
            trades, varietyCode, _dateRange, _newestFirst,
            ChartTool.BeijingDay(_customStart), ChartTool.BeijingDay(_customEnd));
        _body.Children.Clear();
        var widths = ColumnWidths(rows);
        // 记录内容所需宽度（各固定列之和 + 行左右内边距 12×2）：末列是 Star 不计，
        // 页面据此把浮层卡片定宽，避免固定 660 装不下 8 列时挤掉右侧内边距。
        ContentWidth = widths.Where(w => w is not null).Sum(w => w!.Value) + 24;

        // 表头与数据行共用同一套列宽
        _header.ColumnDefinitions.Clear();
        for (var i = 0; i < Columns.Length; i++)
        {
            _header.ColumnDefinitions.Add(new ColumnDefinition
            {
                Width = widths[i] is { } w ? new GridLength(w) : new GridLength(1, GridUnitType.Star),
            });
        }

        foreach (var row in rows)
        {
            var grid = new Grid
            {
                Height = RowHeight,
                Padding = new Thickness(12, 0, 12, 0),
                Tag = RowTag,   // 行内点击不触发「点空白取消选中」
                // 单击选中的行及其开平关联行提亮一档，作为跳图的视觉反馈
                Background = new SolidColorBrush(ChartPalette.RowFill(_dark,
                    row.Trade.Id == _selectedId || row.Trade.Id == _relatedSelectedId)),
            };
            grid.Tapped += (_, _) => SelectRow(row.Trade);
            for (var i = 0; i < Columns.Length; i++)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition
                {
                    Width = widths[i] is { } w ? new GridLength(w) : new GridLength(1, GridUnitType.Star),
                });
            }

            var up = new SolidColorBrush(ChartPalette.Up);
            var down = new SolidColorBrush(ChartPalette.Down);
            // 表行普通文本调暗，与表头（亮字）深浅互换；盈亏红绿不变
            var info = new SolidColorBrush(ChartPalette.DimText(_dark));

            for (var i = 0; i < Columns.Length - 1; i++)   // 末列无内容，只吃剩余
            {
                var brush = i switch
                {
                    2 => row.IsLong ? up : down,
                    6 => row.Trade.RealizedProfit is { } p ? (p >= 0 ? up : down) : info,
                    7 => row.ProfitPercent is { } q ? (q >= 0 ? up : down) : info,
                    _ => info,
                };
                AddCell(grid, i, CellText(i, row), brush);
            }

            _body.Children.Add(grid);
        }

        if (rows.Count == 0)
        {
            // 空态：占满保留的 3 行高度居中提示，只留表头会塌成一条窄框。
            // 用 Grid 而非直接给 TextBlock 设 Height + VerticalAlignment：_body 是
            // StackPanel，子元素高度会被撑满，VerticalAlignment 在其中不生效
            var empty = new Grid { Height = EmptyRowCount * RowHeight };
            empty.Children.Add(new TextBlock
            {
                Text = "暂无成交记录",
                FontSize = 12,
                Foreground = new SolidColorBrush(ChartPalette.DimText(_dark)),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                TextAlignment = TextAlignment.Center,
            });
            _body.Children.Add(empty);
        }

        _renderedRowCount = rows.Count;
        UpdateSummary(rows);
        ApplyHeight();

        // 行集合变化（新成交 / 过滤条件）或切换排序时滚到最新一端；
        // 仅选中行高亮变化（同一批行）不重滚，避免打断用户浏览
        var key = ScrollKey(rows);
        if (key != _lastScrollKey)
        {
            _lastScrollKey = key;
            ScrollToNewest();
        }
    }

    /// <summary>底部统计：与历史成交弹窗同口径，基于当前过滤后的行</summary>
    private void UpdateSummary(IReadOnlyList<TradeDetailRow> rows)
    {
        var totalVol = rows.Sum(r => r.Trade.Volume);
        var openVol = rows.Where(r => r.Trade.OffsetText == "开仓").Sum(r => r.Trade.Volume);
        var closeVol = rows.Where(r => r.Trade.OffsetText != "开仓").Sum(r => r.Trade.Volume);
        var closeProfits = rows.Where(r => r.Trade.RealizedProfit is not null)
            .Select(r => r.Trade.RealizedProfit!.Value).ToList();
        var totalRealized = closeProfits.Sum();

        if (_summaryHost is { } host) host.Visibility = rows.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        _summaryText.Text = rows.Count > 0
            ? $"共 {rows.Count} 笔成交 · 累计 {totalVol} 手（开仓 {openVol} 手 / 平仓 {closeVol} 手）"
            : "";
        if (closeProfits.Count > 0 && rows.Count > 0)
        {
            _summaryProfit.Text = $" · 平仓盈亏合计: {FormatSigned(totalRealized)}";
            _summaryProfit.Foreground = new SolidColorBrush(totalRealized >= 0
                ? ChartPalette.Up : ChartPalette.Down);
        }
        else
        {
            _summaryProfit.Text = "";
        }
    }

    /// <summary>盈亏带符号格式（两位小数，与历史成交统计栏同口径）</summary>
    private static string FormatSigned(double value) => $"{value:+0.00;-0.00}";

    /// <summary>行点击：300ms 内同一行第二次点击判为双击，否则延迟派发单击跳图</summary>
    private void SelectRow(TradeRecord trade)
    {
        var now = Environment.TickCount64;
        var isDouble = trade.Id == _lastTapTradeId && now - _lastTapTime < 300;
        _lastTapTradeId = trade.Id;
        _lastTapTime = now;

        if (isDouble)
        {
            // 双击：取消待派发的单击，只弹详情
            _singleTapTimer.Stop();
            _pendingSingleTap = null;
            _selectedId = trade.Id;
            _relatedSelectedId = null;
            Render(_lastTrades, _lastVariety);
            RowDoubleClicked?.Invoke(trade);
            return;
        }

        // 单击：挂起，等双击窗口过后再跳图
        _singleTapTimer.Stop();
        _pendingSingleTap = trade;
        _singleTapTimer.Start();
    }

    /// <summary>按后端 FIFO 配对字段找关联行：平仓行 open_time ↔ 开仓行 trade_time，同合约、开平相反。
    /// 后端不存开平两侧关联 id；多笔开仓合并成一笔平仓时 open_time 指向队首开仓，
    /// 一笔开仓被分次平仓则可能关联多条平仓行，故返回全部匹配行。</summary>
    private List<TradeRecord> RelatedTrades(TradeRecord trade)
    {
        var trades = _lastTrades;
        if (trade.OffsetText.Contains("开"))
        {
            return trades.Where(t => !t.OffsetText.Contains("开")
                && t.Symbol == trade.Symbol && t.OpenTime == trade.TradeTime).ToList();
        }
        if (string.IsNullOrEmpty(trade.OpenTime)) return new List<TradeRecord>();
        return trades.Where(t => t.OffsetText.Contains("开")
            && t.Symbol == trade.Symbol && t.TradeTime == trade.OpenTime).ToList();
    }

    private void OnSingleTapTimerTick(object? sender, object e)
    {
        _singleTapTimer.Stop();
        if (_pendingSingleTap is not { } trade) return;
        _pendingSingleTap = null;
        // 再点已选中的行 → 取消选中（清双行高亮与三角形 hover 态），双击仍在 300ms 窗口内优先弹详情
        if (_selectedId == trade.Id)
        {
            ClearSelection();
            return;
        }
        var related = RelatedTrades(trade);
        _selectedId = trade.Id;
        _relatedSelectedId = related.FirstOrDefault()?.Id;
        Render(_lastTrades, _lastVariety);
        // 历史三角形以平仓行 trade_id 为标识：点开仓行时跳到其关联平仓根，保证三角形两端在视口内
        var isOpen = trade.OffsetText.Contains("开");
        var target = isOpen ? related.FirstOrDefault() ?? trade : trade;
        var lineId = isOpen ? related.FirstOrDefault()?.Id
            : string.IsNullOrEmpty(trade.OpenTime) ? null : trade.Id;
        if (ChartTool.ParseTradeTime(target.TradeTime) is { } timeMs)
        {
            RowClicked?.Invoke(timeMs, lineId);
        }
    }

    /// <summary>
    /// 点表格空白 / 页面级表格外空白：取消待派发单击、清行高亮并通知页面把图表恢复到跟随最新。
    /// 对齐 server 的 clearSelection：待派发单击与选中行任一有效都要清，避免只残留单击时误判为无效点击。
    /// </summary>
    public void ClearSelection()
    {
        bool hadPending = _pendingSingleTap is not null;
        _singleTapTimer.Stop();
        _pendingSingleTap = null;
        if (!hadPending && _selectedId is null && _relatedSelectedId is null) return;
        _selectedId = null;
        _relatedSelectedId = null;
        Render(_lastTrades, _lastVariety);
        SelectionCleared?.Invoke();
    }

    /// <summary>主题切换：更新表底/表头/统计/过滤条配色，再重渲染数据行。</summary>
    public void Refresh(bool dark)
    {
        _dark = dark;
        Background = new SolidColorBrush(ChartPalette.Background(_dark));
        _summaryText.Foreground = new SolidColorBrush(ChartPalette.DimText(_dark));
        _summarySeparator.Fill = new SolidColorBrush(ChartPalette.Separator(_dark));
        _header.Background = new SolidColorBrush(ChartPalette.HeaderFill(_dark));
        foreach (var child in _header.Children)
        {
            if (child is TextBlock label)
            {
                label.Foreground = new SolidColorBrush(ChartPalette.InfoText(_dark));
            }
        }
        RefreshFilterBar();
        Render(_lastTrades, _lastVariety);
    }

    private static void AddCell(Grid grid, int column, string text, Brush brush)
    {
        var cell = new TextBlock
        {
            Text = text,
            FontSize = 12,
            Foreground = brush,
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        grid.Children.Add(cell);
        Grid.SetColumn(cell, column);
    }
}
