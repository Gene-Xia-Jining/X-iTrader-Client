using System;
using System.Collections.Generic;
using System.Linq;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using XTrader.Shell.Theme;

namespace XTrader.Shell.Views;

/// <summary>
/// 应用内文档弹窗：用户手册 / 系统设计，三栏下钻（节目录 → 条目 → 正文）。
/// 与 mac 壳的 HelpView / SystemDesignView 同构，内容来自 <see cref="DocContent"/>。
///
/// 用 ContentDialog 承载（与 SettingsDialog 同一种窗口形态），三栏内容自绘在 Grid 里。
/// 节目录顺序固定、不可拖动（与 mac 侧一致）。
/// </summary>
internal sealed class DocDialog : IDisposable
{
    private readonly Palette _palette;
    private readonly bool _isDark;
    private readonly IReadOnlyList<TopicEntry> _topics;
    private readonly Func<int, IReadOnlyList<DocItem>> _itemsFor;
    private readonly List<TopicRow> _topicRows = [];
    private readonly StackPanel _itemStack;
    private readonly ScrollViewer _itemScroll;
    private readonly ColumnDefinition _itemColumn;
    private readonly ColumnDefinition _itemDividerColumn;
    private readonly Rectangle _itemDivider;
    private readonly TextBlock _detailTitle;
    private readonly StackPanel _detailBody;

    private int _topicIndex;
    private string? _selectedItemId;

    /// <summary>条目栏最小宽度（与设置弹窗左栏、mac 壳同值）。</summary>
    private const double ItemMinWidth = 148;

    public ContentDialog Dialog { get; }

    /// <summary>一个节目录项：显示名 + 字形。</summary>
    private sealed record TopicEntry(string Title, string Glyph);

    /// <summary>一个节目录行：可刷新选中外观。</summary>
    private sealed class TopicRow
    {
        public required Button Button { get; init; }
        public required Border Background { get; init; }
        public required TextBlock Label { get; init; }
        public required FontIcon Icon { get; init; }
    }

    private DocDialog(
        string title,
        IReadOnlyList<TopicEntry> topics,
        Func<int, IReadOnlyList<DocItem>> itemsFor,
        Palette palette,
        XamlRoot xamlRoot,
        bool isDark)
    {
        _palette = palette;
        _isDark = isDark;
        _topics = topics;
        _itemsFor = itemsFor;

        var topicCol = BuildTopicColumn();
        _itemStack = new StackPanel { Spacing = 2, Padding = new Thickness(8) };
        _itemScroll = new ScrollViewer
        {
            Content = _itemStack,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Background = new SolidColorBrush(WithAlpha(palette.Soft, isDark ? 0.5 : 0.45)),
        };

        _detailTitle = new TextBlock
        {
            FontSize = 15,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(palette.Ink),
            TextWrapping = TextWrapping.Wrap,
        };
        _detailBody = new StackPanel { Spacing = 4 };
        var detailStack = new StackPanel { Spacing = 10 };
        detailStack.Children.Add(_detailTitle);
        detailStack.Children.Add(_detailBody);
        var detailScroll = new ScrollViewer
        {
            Content = detailStack,
            Padding = new Thickness(16),
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };

        // 三栏骨架：152 / 条目栏（按内容自适应，最小 148）/ 其余。固定高度让三栏各自滚动，
        // 不随正文长短把对话框撑得忽高忽低。560 是内容区高度，加上 ContentDialog 的标题行与
        // 按钮行后总高约 670，对齐 mac 侧整个弹窗的 700（mac 的 700 含标题行，口径不同）。
        // 条目栏宽度在 RebuildItems 里量最长标题后重设；只有一条条目时整栏（含分隔线）折叠。
        var body = new Grid { Height = 560 };
        _itemColumn = new ColumnDefinition { Width = new GridLength(ItemMinWidth) };
        _itemDividerColumn = new ColumnDefinition { Width = new GridLength(1) };
        _itemDivider = new Rectangle
        {
            Width = 1,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Stretch,
            Fill = new SolidColorBrush(palette.Hairline),
        };
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(152) });
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
        body.ColumnDefinitions.Add(_itemColumn);
        body.ColumnDefinitions.Add(_itemDividerColumn);
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        AddColumn(body, topicCol, 0);
        AddDivider(body, 1);
        AddColumn(body, _itemScroll, 2);
        body.Children.Add(_itemDivider);
        Grid.SetColumn(_itemDivider, 3);
        AddColumn(body, detailScroll, 4);

        Dialog = new ContentDialog
        {
            XamlRoot = xamlRoot,
            RequestedTheme = isDark ? ElementTheme.Dark : ElementTheme.Light,
            Title = title,
            Content = body,
            CloseButtonText = "关闭",
            DefaultButton = ContentDialogButton.Close,
        };
        // 文档比设置更宽：三栏要横向空间（960 为 ContentDialog 外框宽，含系统内边距，
        // 内容净宽与 mac 侧 1000 的弹窗接近；锁死避免正文长短把宽度撑变）
        Dialog.Resources["ContentDialogMaxWidth"] = 960.0;
        Dialog.Resources["ContentDialogMinWidth"] = 960.0;

        SelectTopic(0);
    }

    /// <summary>用户手册弹窗。</summary>
    public static DocDialog ForManual(Palette palette, XamlRoot xamlRoot, bool isDark)
    {
        var topics = Enum.GetValues<HelpTopic>()
            .Select(t => new TopicEntry(DocTopicInfo.Title(t), DocTopicInfo.Glyph(t)))
            .ToList();
        return new DocDialog(
            "用户手册", topics,
            i => DocContent.Items((HelpTopic)i),
            palette, xamlRoot, isDark);
    }

    /// <summary>系统设计弹窗。</summary>
    public static DocDialog ForDesign(Palette palette, XamlRoot xamlRoot, bool isDark)
    {
        var topics = Enum.GetValues<DesignTopic>()
            .Select(t => new TopicEntry(DocTopicInfo.Title(t), DocTopicInfo.Glyph(t)))
            .ToList();
        return new DocDialog(
            "系统设计", topics,
            i => DocContent.Items((DesignTopic)i),
            palette, xamlRoot, isDark);
    }

    // ---- 构建 ----

    private StackPanel BuildTopicColumn()
    {
        var col = new StackPanel { Spacing = 2, Padding = new Thickness(8) };
        for (var i = 0; i < _topics.Count; i++)
        {
            var entry = _topics[i];
            var label = new TextBlock
            {
                Text = entry.Title,
                FontSize = 12,
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = new SolidColorBrush(_palette.Dim),
            };
            var icon = new FontIcon
            {
                Glyph = entry.Glyph,
                FontSize = 11,
                Foreground = new SolidColorBrush(_palette.Dim),
                Width = 16,
                Margin = new Thickness(0, 0, 9, 0),
            };
            var inner = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 0,
                HorizontalAlignment = HorizontalAlignment.Stretch,
            };
            inner.Children.Add(icon);
            inner.Children.Add(label);
            var bg = new Border
            {
                Child = inner,
                Padding = new Thickness(10, 6, 10, 6),
                CornerRadius = new CornerRadius(7),
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            };
            var btn = new Button
            {
                Content = bg,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            };
            if (Application.Current?.Resources.TryGetValue("SidebarNavItemStyle", out var style) == true)
            {
                btn.Style = style as Style;
            }
            var index = i;
            btn.Click += (_, _) => SelectTopic(index);
            _topicRows.Add(new TopicRow { Button = btn, Background = bg, Label = label, Icon = icon });
            col.Children.Add(btn);
        }
        return col;
    }

    private void SelectTopic(int index)
    {
        _topicIndex = index;
        _selectedItemId = null;
        for (var i = 0; i < _topicRows.Count; i++)
        {
            var row = _topicRows[i];
            var selected = i == index;
            row.Label.Foreground = new SolidColorBrush(selected ? _palette.Ink : _palette.Dim);
            row.Label.FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal;
            row.Icon.Foreground = new SolidColorBrush(selected ? _palette.Ink : _palette.Dim);
            row.Background.Background = selected
                ? new SolidColorBrush(_palette.Soft)
                : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        }
        RebuildItems();
    }

    /// <summary>重建第二栏条目：分组变化处插一行小标题。顺手按最长标题重设栏宽。</summary>
    private void RebuildItems()
    {
        _itemStack.Children.Clear();
        var items = _itemsFor(_topicIndex);
        // 单条目时不显示条目栏：那一行与正文标题完全重复
        var showItemColumn = items.Count > 1;
        _itemScroll.Visibility = showItemColumn ? Visibility.Visible : Visibility.Collapsed;
        _itemDivider.Visibility = showItemColumn ? Visibility.Visible : Visibility.Collapsed;
        _itemColumn.Width = new GridLength(showItemColumn ? ItemColumnWidth(items) : 0);
        _itemDividerColumn.Width = new GridLength(showItemColumn ? 1 : 0);
        // 当前选中项：用上次点选的；没有（或不在本列表）则取第一条
        var current = items.FirstOrDefault(i => i.Id == _selectedItemId) ?? items.FirstOrDefault();
        _selectedItemId = current?.Id;
        string? previousGroup = null;
        foreach (var item in items)
        {
            if (item.Group is { } group && group != previousGroup)
            {
                var groupLabel = new TextBlock
                {
                    Text = group,
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = new SolidColorBrush(_palette.Dim),
                    Margin = new Thickness(8, 8, 8, 2),
                };
                _itemStack.Children.Add(groupLabel);
            }
            previousGroup = item.Group;
            _itemStack.Children.Add(MakeItemRow(item, item.Id == _selectedItemId));
        }
        ShowDetail(current);
    }

    /// <summary>
    /// 条目栏宽度：最长标题实测宽 + 行内左右各 8 + 列内左右各 8，最小 148。
    /// 与 mac 侧 DocItemColumn.width(for:) 同一算法。
    /// </summary>
    private double ItemColumnWidth(IReadOnlyList<DocItem> items)
    {
        var widest = 0.0;
        foreach (var item in items)
        {
            var probe = new TextBlock { Text = item.Title, FontSize = 12 };
            probe.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
            widest = Math.Max(widest, probe.DesiredSize.Width);
        }
        return Math.Max(ItemMinWidth, Math.Ceiling(widest) + 32);
    }

    private Button MakeItemRow(DocItem item, bool isSelected)
    {
        var label = new TextBlock
        {
            Text = item.Title,
            FontSize = 12,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var bg = new Border
        {
            Child = label,
            Padding = new Thickness(8, 0, 8, 0),
            Height = 26,
            CornerRadius = new CornerRadius(6),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        ApplyItemSelection(label, bg, isSelected);
        var btn = new Button
        {
            Content = bg,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            Padding = new Thickness(0),
            BorderThickness = new Thickness(0),
        };
        btn.Click += (_, _) =>
        {
            _selectedItemId = item.Id;
            // 直接重建第二栏：选中态回填最稳，无需按标题反查行
            RebuildItems();
        };
        return btn;
    }

    private void ApplyItemSelection(TextBlock label, Border bg, bool selected)
    {
        label.Foreground = new SolidColorBrush(selected ? _palette.Ink : _palette.Dim);
        label.FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal;
        bg.Background = selected
            ? new SolidColorBrush(WithAlpha(_palette.Primary, 0.10))
            : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    private void ShowDetail(DocItem? item)
    {
        _detailTitle.Text = item?.Title ?? "";
        DocMarkdown.Render(
            item?.Detail ?? "在左侧选一条目查看说明。",
            _detailBody,
            _palette,
            _isDark);
    }

    // ---- 小工具 ----

    private static void AddColumn(Grid grid, FrameworkElement child, int column)
    {
        grid.Children.Add(child);
        Grid.SetColumn(child, column);
    }

    private void AddDivider(Grid grid, int column)
    {
        var line = new Rectangle
        {
            Width = 1,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Stretch,
            Fill = new SolidColorBrush(_palette.Hairline),
        };
        grid.Children.Add(line);
        Grid.SetColumn(line, column);
    }

    private static Color WithAlpha(Color color, double alpha) =>
        Color.FromArgb((byte)Math.Round(alpha * 255), color.R, color.G, color.B);

    public void Dispose()
    {
        _topicRows.Clear();
    }
}
