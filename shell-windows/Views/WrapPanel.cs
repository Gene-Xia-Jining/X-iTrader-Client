using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace XTrader.Shell.Views;

/// <summary>
/// 流式布局：子元素保持自然宽度从左到右排列，放不下时换行。
///
/// WinUI 只有 GridView 用的 ItemsWrapGrid，不适用于「品种/策略胶囊」这类
/// 非虚拟化的静态集合；这里用一个最小 Panel 实现等价的换行逻辑。
/// </summary>
public sealed class WrapPanel : Panel
{
    public static readonly DependencyProperty SpacingProperty = DependencyProperty.Register(
        nameof(Spacing), typeof(double), typeof(WrapPanel),
        new PropertyMetadata(10.0, OnLayoutPropertyChanged));

    public double Spacing
    {
        get => (double)GetValue(SpacingProperty);
        set => SetValue(SpacingProperty, value);
    }

    private static void OnLayoutPropertyChanged(DependencyObject d, DependencyPropertyChangedEventArgs e) =>
        ((WrapPanel)d).InvalidateMeasure();

    protected override Size MeasureOverride(Size availableSize)
    {
        var maxWidth = double.IsInfinity(availableSize.Width) ? double.MaxValue : availableSize.Width;
        double x = 0, y = 0, rowHeight = 0, widest = 0;

        foreach (var child in Children)
        {
            child.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            var size = child.DesiredSize;
            if (x > 0 && x + Spacing + size.Width > maxWidth)
            {
                widest = Math.Max(widest, x);
                y += rowHeight + Spacing;
                x = 0;
                rowHeight = 0;
            }
            x += (x > 0 ? Spacing : 0) + size.Width;
            rowHeight = Math.Max(rowHeight, size.Height);
        }

        widest = Math.Max(widest, x);
        var height = y + rowHeight;
        return new Size(double.IsInfinity(availableSize.Width) ? widest : Math.Min(widest, availableSize.Width), height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var maxWidth = double.IsInfinity(finalSize.Width) ? double.MaxValue : finalSize.Width;
        double x = 0, y = 0, rowHeight = 0;

        foreach (var child in Children)
        {
            var size = child.DesiredSize;
            if (x > 0 && x + Spacing + size.Width > maxWidth)
            {
                y += rowHeight + Spacing;
                x = 0;
                rowHeight = 0;
            }
            x += x > 0 ? Spacing : 0;
            child.Arrange(new Rect(x, y, size.Width, size.Height));
            x += size.Width;
            rowHeight = Math.Max(rowHeight, size.Height);
        }
        return finalSize;
    }

    /// <summary>
    /// 取胶囊按钮样式。样式定义在 App.xaml；查不到时返回 null 由调用方退回默认
    /// Button 样式，而不是在界面构建时抛异常。
    /// </summary>
    internal static Style? CapsuleStyle() =>
        Application.Current?.Resources.TryGetValue("CapsuleButtonStyle", out var style) == true
            ? style as Style
            : null;
}

/// <summary>
/// 等宽多列瀑布流：子元素等宽，按顺序落进「当前最矮的列」。
///
/// 与 <see cref="WrapPanel"/> 的区别：WrapPanel 按行排（行高取该行最高项），
/// 短卡下方留大片空白；这里逐列堆叠，卡片高度差异大时能明显省垂直空间。
/// 用于「设置 → 运行环境」的依赖清单。
///
/// 列数固定，不做按宽度自动改列——与 macOS 壳的 MasonryLayout 规则保持一致。
/// </summary>
public sealed class MasonryPanel : Panel
{
    public static readonly DependencyProperty ColumnsProperty = DependencyProperty.Register(
        nameof(Columns), typeof(int), typeof(MasonryPanel),
        new PropertyMetadata(2, OnLayoutPropertyChanged));

    public static readonly DependencyProperty SpacingProperty = DependencyProperty.Register(
        nameof(Spacing), typeof(double), typeof(MasonryPanel),
        new PropertyMetadata(12.0, OnLayoutPropertyChanged));

    /// <summary>列数（至少 1）</summary>
    public int Columns
    {
        get => (int)GetValue(ColumnsProperty);
        set => SetValue(ColumnsProperty, value);
    }

    /// <summary>列间距与行间距（两者取同值）</summary>
    public double Spacing
    {
        get => (double)GetValue(SpacingProperty);
        set => SetValue(SpacingProperty, value);
    }

    private static void OnLayoutPropertyChanged(DependencyObject d, DependencyPropertyChangedEventArgs e) =>
        ((MasonryPanel)d).InvalidateMeasure();

    /// <summary>当前最矮列的下标；测量与排布两趟用同一规则，结果才一致。</summary>
    private static int LowestIndex(double[] heights)
    {
        var index = 0;
        for (var i = 1; i < heights.Length; i++)
        {
            if (heights[i] < heights[index])
            {
                index = i;
            }
        }
        return index;
    }

    private static double ColumnWidth(double totalWidth, int columns, double spacing)
    {
        // 宽度未定（NaN / Infinity）时无从分列：由 Arrange 阶段拿到的最终宽度决定，
        // 这里返回 0 作为占位，避免算出宽度为负的列。
        if (double.IsInfinity(totalWidth) || double.IsNaN(totalWidth) || columns <= 0)
        {
            return 0;
        }
        return Math.Max(0, (totalWidth - spacing * (columns - 1)) / columns);
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        var columns = Math.Max(1, Columns);
        var columnWidth = ColumnWidth(availableSize.Width, columns, Spacing);
        var heights = new double[columns];
        var maxHeight = 0.0;

        foreach (var child in Children)
        {
            child.Measure(new Size(columnWidth, double.PositiveInfinity));
            var column = LowestIndex(heights);
            heights[column] += child.DesiredSize.Height + Spacing;
            maxHeight = Math.Max(maxHeight, heights[column]);
        }

        // 每列末尾多算了一个行间距，扣掉
        var height = maxHeight > 0 ? maxHeight - Spacing : 0;
        var width = double.IsInfinity(availableSize.Width) ? columnWidth * columns + Spacing * (columns - 1) : availableSize.Width;
        return new Size(width, height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var columns = Math.Max(1, Columns);
        var columnWidth = ColumnWidth(finalSize.Width, columns, Spacing);
        var offsets = new double[columns];

        foreach (var child in Children)
        {
            var column = LowestIndex(offsets);
            var x = column * (columnWidth + Spacing);
            var height = child.DesiredSize.Height;
            child.Arrange(new Rect(x, offsets[column], columnWidth, height));
            offsets[column] += height + Spacing;
        }

        return finalSize;
    }
}
