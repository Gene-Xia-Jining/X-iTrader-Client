using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using XTrader.Shell.State;

namespace XTrader.Shell.Views;

/// <summary>
/// 逐笔交易明细表（行情区右侧栏，外观按设计稿复刻）：合约/类型/时间/价格/盈亏/
/// 盈亏%/手续费/余额/备注 九列，窄栏放不下时横向滚动。数据装配见
/// <see cref="TradeDetailBuilder.Build"/>，行元素每次清空重建。
/// </summary>
internal sealed class TradeDetailTable : Grid
{
    private const double RowHeight = 34;

    // 列宽（总宽超出右栏时横向滚动，与设计稿一致）
    private static readonly (string Title, double Width)[] Columns =
    [
        ("合约", 92), ("类型", 56), ("时间", 150), ("价格", 64),
        ("盈亏", 64), ("盈亏%", 64), ("手续费", 60), ("余额", 64), ("备注", 56),
    ];

    private readonly TextBlock _title = new()
    {
        Text = "逐笔交易明细",
        FontSize = 12,
        FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
        Foreground = new SolidColorBrush(StyleHelper.FromHex("#FFD8DCE6")),
        Margin = new Thickness(12, 12, 12, 8),
    };
    private readonly Grid _header = new();
    private readonly StackPanel _body = new();

    /// <summary>行单击：传该行成交的毫秒时间（解析失败不触发），页面接住后让 K 线图跳转</summary>
    public event Action<long>? RowClicked;

    private string? _selectedId;
    private IReadOnlyList<TradeRecord> _lastTrades = Array.Empty<TradeRecord>();
    private double? _lastBalance;
    private string? _lastVariety;

    public TradeDetailTable()
    {
        Background = new SolidColorBrush(StyleHelper.FromHex("#FF2A2E39"));

        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        Children.Add(_title);

        BuildHeader();
        Grid.SetRow(_header, 1);
        Children.Add(_header);

        var scroll = new ScrollViewer
        {
            Content = _body,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        };
        Grid.SetRow(scroll, 2);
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
        _title.Text = $"逐笔交易明细（{rows.Count} 笔）";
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

            AddCell(grid, 0, row.Trade.Symbol, info);
            AddCell(grid, 1, row.TypeText, row.IsLong ? up : down);
            AddCell(grid, 2, row.Trade.TradeTime, info);
            AddCell(grid, 3, row.Trade.Price is { } price ? $"{price:0}" : "", info);
            AddCell(grid, 4, row.Trade.RealizedProfit is { } profit ? ChartTool.FormatProfit(profit) : "",
                row.Trade.RealizedProfit is { } p ? (p >= 0 ? up : down) : info);
            AddCell(grid, 5, row.ProfitPercent is { } percent ? $"{percent:+0.00;-0.00}%" : "",
                row.ProfitPercent is { } q ? (q >= 0 ? up : down) : info);
            AddCell(grid, 6, row.Trade.Commission is { } c ? $"{c:0}" : "0", dim);
            AddCell(grid, 7, row.Balance is { } b ? $"{b:0}" : "", info);
            AddCell(grid, 8, "", info);

            _body.Children.Add(grid);
        }
    }

    /// <summary>行单击：记录选中态（重建行刷新底色）并通知页面跳图</summary>
    private void SelectRow(TradeRecord trade)
    {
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
