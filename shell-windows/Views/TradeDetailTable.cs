using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using XTrader.Shell.State;

namespace XTrader.Shell.Views;

/// <summary>
/// 逐笔交易明细表（行情区右侧栏，外观按设计稿复刻）：合约/类型/日期/时间/价格/盈亏/
/// 盈亏%/手续费/余额 九列，窄栏放不下时横向滚动。数据装配见
/// <see cref="TradeDetailBuilder.Build"/>，行元素每次清空重建。
/// </summary>
internal sealed class TradeDetailTable : Grid
{
    private const double RowHeight = 34;

    // 列宽（总宽超出右栏时横向滚动，与设计稿一致）；日期+时间两列合计仍是原时间列宽 200
    private static readonly (string Title, double Width)[] Columns =
    [
        ("合约", 92), ("类型", 56), ("日期", 96), ("时间", 104), ("价格", 64),
        ("盈亏", 64), ("盈亏%", 64), ("手续费", 60), ("余额", 64),
    ];

    private readonly Grid _header = new();
    private readonly StackPanel _body = new();

    /// <summary>行单击：传该行成交的毫秒时间（解析失败不触发），页面接住后让 K 线图跳转</summary>
    public event Action<long>? RowClicked;

    /// <summary>行双击：传整条成交记录，页面弹出成交详情</summary>
    public event Action<TradeRecord>? RowDoubleClicked;

    private string? _selectedId;
    private IReadOnlyList<TradeRecord> _lastTrades = Array.Empty<TradeRecord>();
    private double? _lastBalance;
    private string? _lastVariety;

    // 单击延迟派发，双击命中则取消，避免「跳图 + 弹窗」同时触发
    private readonly DispatcherTimer _singleTapTimer = new() { Interval = TimeSpan.FromMilliseconds(300) };
    private TradeRecord? _pendingSingleTap;
    private string? _lastTapTradeId;
    private long _lastTapTime;

    public TradeDetailTable()
    {
        _singleTapTimer.Tick += OnSingleTapTimerTick;
        Background = new SolidColorBrush(StyleHelper.FromHex("#FF2A2E39"));

        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // 标题「逐笔交易明细（N 笔）」已上移到页面级行情工具条（见 SimulationPage）

        BuildHeader();
        Grid.SetRow(_header, 0);
        Children.Add(_header);

        var scroll = new ScrollViewer
        {
            Content = _body,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        };
        Grid.SetRow(scroll, 1);
        Children.Add(scroll);
    }

    private void BuildHeader()
    {
        _header.ColumnSpacing = 0;
        foreach (var (title, width) in Columns)
        {
            _header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(width) });
            _header.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = 12,
                Foreground = new SolidColorBrush(StyleHelper.FromHex("#FF8A919E")),
                Margin = new Thickness(0, 6, 0, 6),
            });
            Grid.SetColumn(_header.Children[^1], _header.ColumnDefinitions.Count - 1);
        }
        _header.Padding = new Thickness(12, 0, 12, 0);
        _header.Background = new SolidColorBrush(Windows.UI.Color.FromArgb(10, 255, 255, 255));
    }

    /// <summary>重建行：trades 已由调用方传入全量，品种过滤与逐笔余额在 Build 里完成</summary>
    public void Render(IReadOnlyList<TradeRecord> trades, double? balance, string? varietyCode)
    {
        _lastTrades = trades;
        _lastBalance = balance;
        _lastVariety = varietyCode;
        var rows = TradeDetailBuilder.Build(trades, varietyCode, balance);
        _body.Children.Clear();

        foreach (var row in rows)
        {
            var grid = new Grid
            {
                Height = RowHeight,
                Padding = new Thickness(12, 0, 12, 0),
                // 单击选中的行提亮一档，作为跳图的视觉反馈
                Background = new SolidColorBrush(Windows.UI.Color.FromArgb(row.Trade.Id == _selectedId ? (byte)20 : (byte)5, 255, 255, 255)),
            };
            grid.Tapped += (_, _) => SelectRow(row.Trade);
            foreach (var column in Columns)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(column.Width) });
            }

            var up = new SolidColorBrush(StyleHelper.FromHex("#FFE0524D"));
            var down = new SolidColorBrush(StyleHelper.FromHex("#FF4EB87A"));
            var info = new SolidColorBrush(StyleHelper.FromHex("#FFD8DCE6"));
            var dim = new SolidColorBrush(StyleHelper.FromHex("#FF8A919E"));

            var (date, time) = ChartTool.SplitTradeTime(row.Trade.TradeTime);
            AddCell(grid, 0, row.Trade.Symbol, info);
            AddCell(grid, 1, row.TypeText, row.IsLong ? up : down);
            AddCell(grid, 2, date, info);
            AddCell(grid, 3, time, info);
            AddCell(grid, 4, row.Trade.Price is { } price ? $"{price:0}" : "", info);
            AddCell(grid, 5, row.Trade.RealizedProfit is { } profit ? ChartTool.FormatProfit(profit) : "",
                row.Trade.RealizedProfit is { } p ? (p >= 0 ? up : down) : info);
            AddCell(grid, 6, row.ProfitPercent is { } percent ? $"{percent:+0.00;-0.00}%" : "",
                row.ProfitPercent is { } q ? (q >= 0 ? up : down) : info);
            AddCell(grid, 7, row.Trade.Commission is { } c ? $"{c:0}" : "0", dim);
            AddCell(grid, 8, row.Balance is { } b ? $"{b:0}" : "", info);

            _body.Children.Add(grid);
        }
    }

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
            Render(_lastTrades, _lastBalance, _lastVariety);
            RowDoubleClicked?.Invoke(trade);
            return;
        }

        // 单击：挂起，等双击窗口过后再跳图
        _singleTapTimer.Stop();
        _pendingSingleTap = trade;
        _singleTapTimer.Start();
    }

    private void OnSingleTapTimerTick(object? sender, object e)
    {
        _singleTapTimer.Stop();
        if (_pendingSingleTap is not { } trade) return;
        _pendingSingleTap = null;
        _selectedId = trade.Id;
        Render(_lastTrades, _lastBalance, _lastVariety);
        if (ChartTool.ParseTradeTime(trade.TradeTime) is { } timeMs)
        {
            RowClicked?.Invoke(timeMs);
        }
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
