using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using XTrader.Shell.Theme;

namespace XTrader.Shell.Views;

/// <summary>
/// 跃迁隧道等待动画：星点从中心向四周放射飞出，中心读秒，下方一行提示文字。
/// 用于启动页各等待阶段与行情图等待；与服务端壳、mac 壳同口径（粒子数、速度、半透明上限一致）。
///
/// 所有动态量都是「当前时间 − 起点」的纯函数（固定种子预生成粒子），不保存逐帧状态：
/// 掉帧 / 切后台回来不会跳变。
/// </summary>
public sealed class TunnelLoadingView : Grid
{
    private const double InnerRadius = 18;
    private const double MaxRadius = 86;
    private const double CanvasSize = 190;
    private const int MaxDots = 70;

    private readonly record struct Seed(double Angle, double Speed, double Offset, double Size, bool IsAccent);

    private static readonly Seed[] Seeds = BuildSeeds();

    private readonly Canvas _canvas = new()
    {
        Width = CanvasSize,
        Height = CanvasSize,
        HorizontalAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Center,
        IsHitTestVisible = false,
    };
    private readonly TextBlock _seconds = new()
    {
        FontSize = 16,
        FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
        HorizontalAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Center,
        IsHitTestVisible = false,
    };
    private readonly TextBlock _title = new()
    {
        FontSize = 12,
        HorizontalAlignment = HorizontalAlignment.Center,
        TextAlignment = TextAlignment.Center,
    };
    /// <summary>星点池：复用 Ellipse，每帧只改位置与颜色，不重建元素</summary>
    private readonly Ellipse[] _dots = new Ellipse[MaxDots];

    private DateTime _startedAt = DateTime.UtcNow;
    private DispatcherQueueTimer? _timer;
    private bool _dark;
    private Color _tint;
    private bool _running;
    private string _titleText = "";

    /// <summary>固定种子随机数（SplitMix64），保证粒子参数每次启动一致。</summary>
    private static Seed[] BuildSeeds()
    {
        var state = 0x3206UL;
        double Next()
        {
            state += 0x9E3779B97F4A7C15UL;
            var z = state;
            z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL;
            z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL;
            z ^= z >> 31;
            return (z >> 11) / (double)(1UL << 53);
        }
        var seeds = new Seed[MaxDots];
        for (var i = 0; i < seeds.Length; i++)
        {
            seeds[i] = new Seed(
                Next() * 2 * Math.PI,
                0.25 + Next() * 0.45,
                Next(),
                0.8 + Next() * 1.4,
                i % 6 == 0);
        }
        return seeds;
    }

    public TunnelLoadingView()
    {
        var stack = new StackPanel { Spacing = 6 };
        var dial = new Grid
        {
            Width = CanvasSize,
            Height = CanvasSize,
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        for (var i = 0; i < MaxDots; i++)
        {
            var dot = new Ellipse { Visibility = Visibility.Collapsed };
            _dots[i] = dot;
            _canvas.Children.Add(dot);
        }
        dial.Children.Add(_canvas);
        dial.Children.Add(_seconds);
        stack.Children.Add(dial);
        stack.Children.Add(_title);
        Children.Add(stack);
        Visibility = Visibility.Collapsed;
    }

    /// <summary>刷新主题与阶段色，重绘当前帧。</summary>
    internal void Refresh(bool dark, Color tint)
    {
        _dark = dark;
        _tint = tint;
        _title.Foreground = new SolidColorBrush(ChartPalette.DimText(dark));
        _seconds.Foreground = new SolidColorBrush(tint);
        if (_running)
        {
            Render();
        }
    }

    /// <summary>设置下方提示文字（阶段内 detail 变化时调用，不重置读秒）。</summary>
    internal void SetTitle(string title)
    {
        if (_titleText == title)
        {
            return;
        }
        _titleText = title;
        _title.Text = title;
    }

    /// <summary>重置读秒起点（进入新阶段时调用）。</summary>
    internal void Reset()
    {
        _startedAt = DateTime.UtcNow;
        Render();
    }

    /// <summary>开始读秒（视图挂入界面后调用，重复调用幂等）。</summary>
    internal void Start() => Start(_startedAt);

    /// <summary>从指定起点开始读秒：起点不变时幂等，起点变化（切换品种/周期）时从新起点计。</summary>
    internal void Start(DateTime startedAt)
    {
        if (_running && _startedAt == startedAt)
        {
            return;
        }
        _startedAt = startedAt;
        _running = true;
        if (_timer is null)
        {
            var timer = DispatcherQueue.CreateTimer();
            timer.Interval = TimeSpan.FromMilliseconds(33);
            timer.IsRepeating = true;
            timer.Tick += (_, _) => Render();
            _timer = timer;
        }
        _timer.Start();
        Render();
    }

    internal void Stop()
    {
        _running = false;
        _timer?.Stop();
        _timer = null;
    }

    private void Render()
    {
        var elapsed = Math.Max(0, (DateTime.UtcNow - _startedAt).TotalSeconds);
        var visible = elapsed >= 0.35;
        Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
        if (!visible)
        {
            return;
        }
        _seconds.Text = ((int)elapsed).ToString();
        _seconds.FontSize = (int)elapsed >= 100 ? 13 : 16;

        var center = CanvasSize / 2;
        var ink = ChartPalette.InfoText(_dark);
        var accent = ChartPalette.FailedMark(_dark);
        for (var i = 0; i < MaxDots; i++)
        {
            var seed = Seeds[i];
            var dot = _dots[i];
            var f = (elapsed * seed.Speed + seed.Offset) % 1;
            var radius = InnerRadius + Math.Pow(f, 1.6) * (MaxRadius - InnerRadius);
            var x = center + Math.Cos(seed.Angle) * radius;
            var y = center + Math.Sin(seed.Angle) * radius;
            var alpha = (byte)(Math.Min(1, f * 2.5) * 0.55 * 255);
            var r = seed.Size * (0.5 + f * 1.2);
            var color = seed.IsAccent ? accent : ink;
            dot.Width = r * 2;
            dot.Height = r * 2;
            dot.Fill = new SolidColorBrush(Color.FromArgb(alpha, color.R, color.G, color.B));
            Canvas.SetLeft(dot, x - r);
            Canvas.SetTop(dot, y - r);
            dot.Visibility = Visibility.Visible;
        }
    }
}
