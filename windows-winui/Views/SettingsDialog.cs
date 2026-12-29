using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using XTrader.Shell.Core;
using XTrader.Shell.State;
using XTrader.Shell.Theme;

namespace XTrader.Shell.Views;

/// <summary>
/// 设置弹窗：左侧分类导航 + 右侧内容，由托盘右键菜单「设置…」弹出。
///
/// 四个分类：
/// - 通用：代理服务器配置（原「偏好设置」页内容）；
/// - 外观：毛玻璃效果开关；
/// - 运行环境：解释器与已装依赖的清单（只读展示）；
/// - 应用图标：从 20 枚候选里挑一枚。
///
/// 服务器地址与测试连接在顶栏服务器弹窗（点击服务器状态胶囊）；
/// 软件更新在顶栏版本胶囊（点击即检查更新）。
///
/// 与 mac 壳的 SettingsSheet 一一对应。没有保存按钮：切换选项 / 输入完成
/// （回车或失焦）即落库；config_changed 引起的外部变更回填表单。
/// </summary>
internal sealed class SettingsDialog : IDisposable
{
    private readonly AppState _state;
    private readonly RadioButton _direct;
    private readonly RadioButton _system;
    private readonly RadioButton _custom;
    private readonly TextBox _proxyBox;
    private readonly StackPanel _generalPanel;
    private readonly ScrollViewer _appearancePanel;
    private readonly Grid _environmentPanel;
    private readonly ScrollViewer _appIconPanel;
    private readonly ToggleSwitch _glassToggle;
    private readonly TextBlock _envTitle;
    private readonly TextBlock _envDetail;
    private readonly StackPanel _envStack;
    private readonly List<NavButton> _navButtons = [];
    private readonly DispatcherQueue _dispatcher;

    private bool _filling;
    /// <summary>代理模式：0.9.1 从 PreferencesDialog 迁来时漏带枚举定义，补回</summary>
    private enum ProxyMode { Direct, System, Custom }

    /// <summary>表单当前展示值对应的已落库值：既用于「未改动才回填」，也用于避免重复提交</summary>
    private string _savedProxy = "";
    private bool _envScanned;

    private readonly Palette _palette;
    private Tab _tab;

    /// <summary>ContentDialog 的遮罩层（popup 里的 SmokeLayerBackground Rectangle）：挂着点外关闭</summary>
    private Microsoft.UI.Xaml.Shapes.Rectangle? _smokeLayer;
    /// <summary>遮罩层的点击处理器：用 AddHandler(handledEventsToo) 挂，避免被子控件标记已处理后收不到</summary>
    private Microsoft.UI.Xaml.Input.PointerEventHandler? _smokeLayerClickHandler;

    public ContentDialog Dialog { get; }

    /// <summary>设置分类（与 mac 壳 SettingsSheet.Tab 一一对应）。</summary>
    private enum Tab { General, Appearance, Environment, AppIcon }

    /// <summary>导航按钮的可刷新外观引用。</summary>
    private sealed class NavButton
    {
        public required Button Btn;
        public required TextBlock Label;
        public required FontIcon Icon;
        public required Tab Target;
    }

    public SettingsDialog(AppState state, bool isDark, XamlRoot xamlRoot)
    {
        _state = state;
        _dispatcher = DispatcherQueue.GetForCurrentThread();
        var palette = ThemeTokens.For(isDark);
        _palette = palette;

        // ---- 通用：代理表单（原 PreferencesDialog 内容）----
        _direct = new RadioButton { Content = "直连（默认）", GroupName = "proxy", IsChecked = true };
        _system = new RadioButton { Content = "系统代理", GroupName = "proxy" };
        _custom = new RadioButton { Content = "自定义", GroupName = "proxy" };
        _proxyBox = new TextBox
        {
            IsEnabled = false,
            PlaceholderText = "http://127.0.0.1:7890 或 socks5://127.0.0.1:1080",
        };

        var label = new TextBlock
        {
            Text = "代理服务器:",
            Foreground = new SolidColorBrush(palette.Ink),
        };
        var hint = new TextBlock
        {
            Text = "仅影响天勤行情/交易连接，iTrader 服务器始终直连；直连会忽略系统代理。socks5 代理需安装 python-socks",
            Foreground = new SolidColorBrush(palette.Dim),
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
        };

        _generalPanel = new StackPanel { Spacing = 14, MinWidth = 520 };
        _generalPanel.Children.Add(label);
        var radios = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16 };
        radios.Children.Add(_direct);
        radios.Children.Add(_system);
        radios.Children.Add(_custom);
        _generalPanel.Children.Add(radios);
        _generalPanel.Children.Add(_proxyBox);
        _generalPanel.Children.Add(hint);

        _proxyBox.LostFocus += (_, _) => SaveProxyIfChanged();
        _proxyBox.KeyDown += (_, e) =>
        {
            if (e.Key == Windows.System.VirtualKey.Enter)
            {
                SaveProxyIfChanged();
            }
        };
        _direct.Checked += (_, _) => OnProxyModeChecked(ProxyMode.Direct);
        _system.Checked += (_, _) => OnProxyModeChecked(ProxyMode.System);
        _custom.Checked += (_, _) => OnProxyModeChecked(ProxyMode.Custom);

        // ---- 外观：毛玻璃效果开关 ----
        _glassToggle = new ToggleSwitch
        {
            // 先设初值再订阅：初值来自已落库的偏好，不能反向写库
            IsOn = MainWindow.ReadGlassPreference(),
            VerticalAlignment = VerticalAlignment.Center,
        };
        _glassToggle.Toggled += OnGlassToggled;
        _appearancePanel = BuildAppearancePanel(palette);

        // ---- 运行环境：解释器与依赖清单 ----
        _envTitle = new TextBlock { Text = "正在读取运行环境…", Foreground = new SolidColorBrush(palette.Dim), FontSize = 12 };
        _envDetail = new TextBlock { Text = "", Foreground = new SolidColorBrush(palette.Dim), FontSize = 11, TextWrapping = TextWrapping.Wrap };
        _envStack = new StackPanel
        {
            Spacing = 12,
            Margin = new Thickness(20, 0, 20, 16),
        };
        var envScroll = new ScrollViewer
        {
            Content = _envStack,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        // 弹窗高度固定：头部固定、清单占满剩余空间（超长时页内滚动）
        _environmentPanel = new Grid();
        _environmentPanel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _environmentPanel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _environmentPanel.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        var envHeader = new StackPanel { Spacing = 4, Margin = new Thickness(20, 16, 20, 12) };
        envHeader.Children.Add(_envTitle);
        envHeader.Children.Add(_envDetail);
        _environmentPanel.Children.Add(envHeader);
        Grid.SetRow(envHeader, 0);
        _environmentPanel.Children.Add(envScroll);
        Grid.SetRow(envScroll, 2);

        // ---- 应用图标：20 枚候选网格 ----
        _appIconPanel = BuildAppIconPanel(palette);

        // ---- 左右布局 ----
        // 无标题行（不设 ContentDialog.Title）：左导航 + 分隔线 + 右内容三列。
        var body = new Grid();
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        // 左列：导航宽度随内容自适应（minWidth 兜底），不铺底色，
        // 选中项靠实底高亮区分
        var navCol = new Border
        {
            Child = BuildNav(),
            MinWidth = 148,
            VerticalAlignment = VerticalAlignment.Stretch,
        };
        body.Children.Add(navCol);
        Grid.SetColumn(navCol, 0);

        // 左栏与右列之间一条发丝线（对齐 mac 壳 sidebar 右侧的 Rectangle）
        var divider = new Border
        {
            Width = 1,
            Background = new SolidColorBrush(palette.Hairline),
            VerticalAlignment = VerticalAlignment.Stretch,
        };
        body.Children.Add(divider);
        Grid.SetColumn(divider, 1);

        // 右列：内容区用 Grid 撑满，内部的 ScrollViewer 才能拿到确定高度并滚动。
        var contentCol = new Grid();
        contentCol.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var panes = new Grid();
        var generalScroll = new ScrollViewer
        {
            Content = _generalPanel,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            // 无标题行，这里补回原页头提供的上留白
            Margin = new Thickness(20, 16, 20, 0),
        };
        panes.Children.Add(generalScroll);
        panes.Children.Add(_appearancePanel);
        panes.Children.Add(_environmentPanel);
        panes.Children.Add(_appIconPanel);
        contentCol.Children.Add(panes);
        Grid.SetRow(panes, 0);

        body.Children.Add(contentCol);
        Grid.SetColumn(contentCol, 2);

        // 无标题行（对齐 mac 壳 SettingsSheet）：不设 Title 与 CloseButtonText——
        // ContentDialog 模板在无 Title 时折叠标题区、无按钮时折叠按钮区，内容直接铺满弹窗。
        // Esc 关闭由 ContentDialog 自身处理（ProcessLayoutRootKey → ExecuteCloseAction，
        // 无 CloseButton 时直接 HideInternal），无需另挂键盘处理。
        Dialog = new ContentDialog
        {
            XamlRoot = xamlRoot,
            RequestedTheme = isDark ? ElementTheme.Dark : ElementTheme.Light,
            Content = body,
        };
        // 尺寸对齐 mac 壳 SettingsSheet：宽固定 720 居中，高 = 主窗口内容区高度 - 100（下限 420）。
        //
        // 必须覆盖主题资源 ContentDialogMin/MaxWidth/Height，不能设 ContentDialog 自身的
        // MinWidth/MaxWidth/MinHeight/MaxHeight 属性：模板把外框（BackgroundElement）的尺寸
        // 直接绑在 ThemeResource 上（默认 320/548/184/756），不读控件属性——设属性等于没设，
        // 弹窗仍按内容自然尺寸排、高度被 756 夹住。锁 Min=Max 把宽高都夹成定值。
        //
        // 内容区（body）不设显式高度：模板给内容的约束就是「弹窗高 - 标题栏 - 按钮区」，
        // body 里的 Grid 自动吃满，内部 ScrollViewer 才拿得到确定高度去滚动（与 mac 一致）。
        const double targetWidth = 720;
        var targetHeight = Math.Max(420, xamlRoot.Size.Height - 100);
        Dialog.Resources["ContentDialogMinWidth"] = targetWidth;
        Dialog.Resources["ContentDialogMaxWidth"] = targetWidth;
        Dialog.Resources["ContentDialogMinHeight"] = targetHeight;
        Dialog.Resources["ContentDialogMaxHeight"] = targetHeight;
        // 内容区必须显式 Stretch：ContentDialog 模板的 ContentPresenter 按
        // VerticalContentAlignment 对齐，默认 Top，内容会按自然高度排、底部留一大块空白。
        Dialog.VerticalContentAlignment = VerticalAlignment.Stretch;

        // 点弹窗外关闭（对齐 mac 壳 SettingsSheet 的 SheetOutsideClickMonitor）：
        // WinUI 的 ContentDialog 遮罩层（SmokeLayerBackground）没有自带 light-dismiss，
        // 点空白只会被吞掉。弹窗打开后从 XamlRoot 的打开 popup 里找到这层 Rectangle 挂 PointerPressed。
        Dialog.Opened += OnDialogOpened;
        Dialog.Closed += OnDialogClosed;

        SelectTab(Tab.General);

        _state.PropertyChanged += OnStateChanged;
        FillFromConfig();
    }

    /// <summary>打开后给遮罩层挂点外关闭（弹窗的 popup 由 ContentDialog 内部创建，只能经 OpenPopups 找）</summary>
    private void OnDialogOpened(ContentDialog sender, ContentDialogOpenedEventArgs args)
    {
        if (!TryHookSmokeLayer())
        {
            // 遮罩 popup 由 DeferredOpenPopup 打开，极端情况下晚一帧才出现在 OpenPopups 里
            _dispatcher.TryEnqueue(() => TryHookSmokeLayer());
        }
    }

    private bool TryHookSmokeLayer()
    {
        if (_smokeLayer is not null)
        {
            return true;
        }
        var xamlRoot = Dialog.XamlRoot;
        if (xamlRoot is null)
        {
            return false;
        }
        var popups = VisualTreeHelper.GetOpenPopupsForXamlRoot(xamlRoot);
        // 必须按索引访问，不能 foreach：WinRT 集合的 IReadOnlyList 投影在 unpackaged 下枚举会抛
        for (var i = 0; i < popups.Count; i++)
        {
            // 遮罩 popup 的 Child 是模板里的 SmokeLayerBackground 矩形（与卡片主 popup 分开）
            if (popups[i]?.Child is Microsoft.UI.Xaml.Shapes.Rectangle rect
                && rect.Name == "SmokeLayerBackground")
            {
                _smokeLayer = rect;
                _smokeLayerClickHandler ??= OnSmokeLayerPressed;
                rect.AddHandler(UIElement.PointerPressedEvent, _smokeLayerClickHandler, true);
                return true;
            }
        }
        return false;
    }

    private void OnSmokeLayerPressed(object sender,
        Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        // 点在卡外（遮罩）上：关闭设置弹窗（对齐 mac 的 onClose）
        e.Handled = true;
        Dialog.Hide();
    }

    private void UnhookSmokeLayer()
    {
        if (_smokeLayer is null)
        {
            return;
        }
        if (_smokeLayerClickHandler is not null)
        {
            _smokeLayer.RemoveHandler(UIElement.PointerPressedEvent, _smokeLayerClickHandler);
        }
        _smokeLayer = null;
    }

    private void OnDialogClosed(ContentDialog sender, ContentDialogClosedEventArgs args)
    {
        UnhookSmokeLayer();
    }

    /// <summary>
    /// 外观面板：目前只有「毛玻璃效果」一张卡（与 mac 壳 AppearanceSettingsPane 同款布局）：
    /// 图标 + 标题与说明 + 右侧系统开关。开启后窗口合成桌面壁纸，顶栏 / 状态栏 / 窗口底
    /// 呈半透明；关闭后全部为不透明实色。切换即时生效并落偏好。
    /// </summary>
    private ScrollViewer BuildAppearancePanel(Palette palette)
    {
        var icon = new FontIcon
        {
            Glyph = "\uE790",   // Color（调色板）
            FontSize = 14,
            Foreground = new SolidColorBrush(palette.Dim),
            Width = 24,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var texts = new StackPanel { Spacing = 2 };
        texts.Children.Add(new TextBlock
        {
            Text = "毛玻璃效果",
            FontSize = 12,
            Foreground = new SolidColorBrush(palette.Ink),
        });
        texts.Children.Add(new TextBlock
        {
            Text = "开启后窗口合成桌面壁纸（默认开启）；关闭后使用不透明实色背景，文字与表格更清晰。",
            FontSize = 11,
            Foreground = new SolidColorBrush(palette.Dim),
            TextWrapping = TextWrapping.Wrap,
        });

        // 三列网格而不是水平 StackPanel：说明文字要拿到确定的剩余宽度才能正确换行
        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(icon);
        texts.Margin = new Thickness(12, 0, 12, 0);
        row.Children.Add(texts);
        Grid.SetColumn(texts, 1);
        row.Children.Add(_glassToggle);
        Grid.SetColumn(_glassToggle, 2);

        var inner = new StackPanel { Margin = new Thickness(14) };
        inner.Children.Add(row);
        var content = new StackPanel();
        content.Children.Add(MakeCardBorder(inner, palette));
        return new ScrollViewer
        {
            Content = content,
            Margin = new Thickness(20, 16, 20, 0),
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
    }

    /// <summary>毛玻璃开关切换：落偏好并立即应用到主窗口（Acrylic 与骨架层半透明一起切）。</summary>
    private void OnGlassToggled(object sender, RoutedEventArgs e)
    {
        // ToggleSwitch.Toggled 的事件参数是 RoutedEventArgs（没有 On 字段），开关状态从控件读
        var isOn = sender is ToggleSwitch toggle && toggle.IsOn;
        ShellPrefs.Set(MainWindow.GlassPrefKey, isOn ? "1" : "0");
        if (Application.Current is App app)
        {
            app.ApplyGlassEffect();
        }
    }

    /// <summary>
    /// 应用图标选择面板：说明文字 + WrapPanel 铺 20 枚候选。
    /// 每张卡是「预览 PNG + 名称」，选中项用主色描边与浅底。点选即落偏好，
    /// 并经 App 持有的主窗口应用（任务栏 + 托盘一起换）。
    /// </summary>
    private ScrollViewer BuildAppIconPanel(Palette palette)
    {
        return new ScrollViewer
        {
            Content = BuildAppIconPanelContent(palette),
            Margin = new Thickness(20, 16, 20, 0),
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
    }

    /// <summary>
    /// 单枚图标卡：预览 + 名称。不能用 SidebarNavItemStyle —— 那个样式把 Button 固定成
    /// 高 32 的胶囊，会把 56px 预览图与名称整块裁掉（只剩底板外形）。这里用自带的
    /// 不裁切模板，只保留透明底与圆角焦点框。
    /// </summary>
    private Button AppIconCard(AppIconCatalog.Candidate candidate, bool selected, Palette palette)
    {
        var image = new Image
        {
            Width = 56,
            Height = 56,
            Source = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage
            {
                UriSource = new Uri(AppIconCatalog.PreviewUri(candidate.Id)),
            },
        };
        var label = new TextBlock
        {
            Text = candidate.Title,
            FontSize = 11,
            Foreground = new SolidColorBrush(selected ? palette.Primary : palette.Ink),
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        var inner = new StackPanel { Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center };
        inner.Children.Add(image);
        inner.Children.Add(label);

        var border = new Border
        {
            Child = inner,
            Width = 104,
            Padding = new Thickness(0, 10, 0, 10),
            CornerRadius = new CornerRadius(8),
            Background = new SolidColorBrush(selected ? palette.Soft : palette.Card),
            BorderThickness = new Thickness(selected ? 2 : 1),
            BorderBrush = new SolidColorBrush(selected ? palette.Primary : palette.Hairline),
        };
        var btn = new Button
        {
            Content = border,
            HorizontalAlignment = HorizontalAlignment.Center,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        if (Application.Current?.Resources.TryGetValue("IconCardButtonStyle", out var style) == true)
        {
            btn.Style = style as Style;
        }
        btn.Click += (_, _) => SelectAppIcon(candidate.Id, palette);
        return btn;
    }

    /// <summary>选中图标：落偏好 + 应用到主窗口与托盘，并刷新卡片选中态。</summary>
    private void SelectAppIcon(string id, Palette palette)
    {
        if (!AppIconCatalog.Select(id))
        {
            return;
        }
        if (Application.Current is App app)
        {
            app.ApplyAppIcon(id);
        }
        // 重建面板以刷新选中描边（20 张卡的轻量重建，切换不频繁）
        _appIconPanel.Content = BuildAppIconPanelContent(palette);
    }

    /// <summary>与 BuildAppIconPanel 共用内容构建，供选中态刷新复用。</summary>
    private StackPanel BuildAppIconPanelContent(Palette palette)
    {
        var hint = new StackPanel { Spacing = 4, Margin = new Thickness(0, 0, 0, 4) };
        hint.Children.Add(new TextBlock
        {
            Text = "选择应用图标",
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(palette.Ink),
        });
        hint.Children.Add(new TextBlock
        {
            Text = "选中后立即生效，影响任务栏图标与托盘图标，下次启动自动保持。图标为程序自绘几何图形，不使用系统字体符号。",
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap,
            Foreground = new SolidColorBrush(palette.Dim),
        });
        var grid = new WrapPanel { Spacing = 12, Margin = new Thickness(0, 0, 0, 16) };
        var current = AppIconCatalog.CurrentId();
        foreach (var candidate in AppIconCatalog.All)
        {
            grid.Children.Add(AppIconCard(candidate, candidate.Id == current, palette));
        }
        var stack = new StackPanel { Spacing = 12 };
        stack.Children.Add(hint);
        stack.Children.Add(grid);
        return stack;
    }

    /// <summary>左栏导航：通用 / 外观 / 运行环境 / 应用图标。宽度随内容自适应，选中项实底高亮。</summary>
    private StackPanel BuildNav()
    {
        // 顶部留白对齐右列内容的起始位置（标题栏由 ContentDialog 拉通，这里不再重复「设置」）
        var nav = new StackPanel { Spacing = 2, Margin = new Thickness(0, 16, 0, 0) };

        nav.Children.Add(MakeNavButton("通用", "\uE8A8", Tab.General));
        nav.Children.Add(MakeNavButton("外观", "\uE790", Tab.Appearance));
        nav.Children.Add(MakeNavButton("运行环境", "\uE8B8", Tab.Environment));
        nav.Children.Add(MakeNavButton("应用图标", "\uE8B7", Tab.AppIcon));
        return nav;
    }

    private Button MakeNavButton(string title, string glyph, Tab target)
    {
        var label = new TextBlock
        {
            Text = title,
            FontSize = 12,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = new SolidColorBrush(_palette.Dim),
        };
        var icon = new FontIcon
        {
            Glyph = glyph,
            FontSize = 11,
            Foreground = new SolidColorBrush(_palette.Dim),
            Width = 16,
            Margin = new Thickness(0, 0, 9, 0),
        };
        var inner = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 9,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        inner.Children.Add(icon);
        inner.Children.Add(label);

        var border = new Border
        {
            Child = inner,
            Padding = new Thickness(10, 6, 10, 6),
            CornerRadius = new CornerRadius(7),
            Margin = new Thickness(8, 2, 8, 2),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        // 复用导航项样式：纯边框模板，不叠系统 PointerOver 灰底
        var btn = new Button
        {
            Content = border,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        if (Application.Current?.Resources.TryGetValue("SidebarNavItemStyle", out var style) == true)
        {
            btn.Style = style as Style;
        }
        btn.Click += (_, _) => SelectTab(target);

        var nav = new NavButton
        {
            Btn = btn,
            Label = label,
            Icon = icon,
            Target = target,
        };
        _navButtons.Add(nav);
        return btn;
    }

    /// <summary>切换分类：面板互斥显示，切到运行环境时启动一次扫描。</summary>
    private void SelectTab(Tab tab)
    {
        _tab = tab;
        foreach (var nav in _navButtons)
        {
            bool selected = nav.Target == tab;
            nav.Label.Foreground = new SolidColorBrush(selected ? _palette.Ink : _palette.Dim);
            nav.Label.FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal;
            nav.Icon.Foreground = new SolidColorBrush(selected ? _palette.Ink : _palette.Dim);
            var border = (Border)nav.Btn.Content;
            border.Background = new SolidColorBrush(selected ? _palette.Soft : Microsoft.UI.Colors.Transparent);
        }
        _generalPanel.Visibility = tab == Tab.General ? Visibility.Visible : Visibility.Collapsed;
        _appearancePanel.Visibility = tab == Tab.Appearance ? Visibility.Visible : Visibility.Collapsed;
        _environmentPanel.Visibility = tab == Tab.Environment ? Visibility.Visible : Visibility.Collapsed;
        _appIconPanel.Visibility = tab == Tab.AppIcon ? Visibility.Visible : Visibility.Collapsed;
        if (tab == Tab.Environment && !_envScanned)
        {
            StartEnvironmentScan();
        }
    }

    private void OnStateChanged(object? sender, System.ComponentModel.PropertyChangedEventArgs e)
    {
        if (!_filling)
        {
            // 配置事件（config_changed）引起的外部变更回填表单
            FillFromConfig();
        }
    }

    /// <summary>
    /// 用当前配置回填表单：正在编辑（与已落库值不同）的字段不回填，
    /// 免得 config_changed 把输入到一半的内容覆盖掉。
    /// </summary>
    private void FillFromConfig()
    {
        _filling = true;
        var proxy = _state.Config.ProxyUrl.Trim();
        var trimmedProxy = _proxyBox.Text.Trim();
        // 自定义模式下输入框为空：用户刚切过来还没填，别把单选跳回直连
        var awaitingCustomInput = _custom.IsChecked == true && trimmedProxy.Length == 0;
        var editingProxy = trimmedProxy.Length > 0 && trimmedProxy != _savedProxy;
        if (!awaitingCustomInput && !editingProxy)
        {
            switch (proxy)
            {
                case "system":
                    _system.IsChecked = true;
                    _proxyBox.Text = "";
                    break;
                case "":
                    _direct.IsChecked = true;
                    _proxyBox.Text = "";
                    break;
                default:
                    _custom.IsChecked = true;
                    _proxyBox.Text = proxy;
                    break;
            }
        }
        _savedProxy = proxy;
        _proxyBox.IsEnabled = _custom.IsChecked == true;
        _filling = false;
    }

    /// <summary>代理模式切换即保存；自定义模式的地址还没填时不落库，等输入完成。</summary>
    private void OnProxyModeChecked(ProxyMode mode)
    {
        if (_filling)
        {
            return;
        }
        _proxyBox.IsEnabled = mode == ProxyMode.Custom;
        switch (mode)
        {
            case ProxyMode.Direct:
                _proxyBox.Text = "";
                CommitProxy("");
                break;
            case ProxyMode.System:
                _proxyBox.Text = "";
                CommitProxy("system");
                break;
            case ProxyMode.Custom:
                // 直连/系统代理没有可回填的地址，输入框留空等用户填写
                _proxyBox.Text = _savedProxy == "system" ? "" : _savedProxy;
                break;
        }
    }

    /// <summary>代理地址输入完成（回车或失焦）即保存；只在自定义模式下生效，空值视为放弃修改。</summary>
    private void SaveProxyIfChanged()
    {
        if (_custom.IsChecked != true)
        {
            return;
        }
        var value = _proxyBox.Text.Trim();
        if (value.Length == 0)
        {
            _proxyBox.Text = _savedProxy == "system" ? "" : _savedProxy;
            return;
        }
        if (_proxyBox.Text != value)
        {
            _proxyBox.Text = value;
        }
        CommitProxy(value);
    }

    private void CommitProxy(string value)
    {
        if (value == _savedProxy)
        {
            return;
        }
        _savedProxy = value;
        _state.SaveConfig(null, value);
    }

    // ---- 运行环境 ----

    private void StartEnvironmentScan(bool force = false)
    {
        if (_envScanned && !force)
        {
            return;
        }
        _envScanned = true;
        _envTitle.Text = "正在读取运行环境…";
        _envTitle.Visibility = Visibility.Visible;
        _envDetail.Text = "";
        _envStack.Children.Clear();
        _ = Task.Run(async () =>
        {
            // 目录遍历是阻塞 IO，放后台线程，避免打开设置窗口时卡一下
            var inventory = await Task.Run(RuntimeInventory.Scan);
            _dispatcher.TryEnqueue(() => RenderEnvironment(inventory));
        });
    }

    private void RenderEnvironment(RuntimeInventory.Inventory inventory)
    {
        var palette = _palette;
        // 顶部只留一行安装位置提示；结论与计数都在下面的结论卡里，不在这里重复
        _envTitle.Visibility = Visibility.Collapsed;
        _envDetail.Text = inventory.Installed
            ? $"依赖安装在 {inventory.SitePackagesPath}"
            : "运行时未安装，启动时会在遮罩上提示安装。";
        _envStack.Children.Clear();
        _envStack.Children.Add(MakeConclusionCard(inventory, palette));

        // 瀑布流：卡片按各自高度落进当前最矮的列，短卡下方不再留空白
        var masonry = new MasonryPanel { Columns = 2, Spacing = 12 };
        foreach (var entry in BuildEntries(inventory))
        {
            masonry.Children.Add(MakeEntryCard(entry, palette));
        }
        _envStack.Children.Add(masonry);
    }

    /// <summary>一类条目：运行时或依赖，两类共用同一张卡。</summary>
    private enum EntryKind { Runtime, Dependency }

    /// <summary>网格里的一行（运行时或某个依赖）。</summary>
    private sealed record Entry(
        string Id,
        EntryKind Kind,
        string Name,
        string? Version,
        string Specifier,
        string Summary,
        long? Bytes,
        string Path,
        PackageStatus Status);

    /// <summary>运行时排第一，随后是要求清单（含未安装项），最后是要求外的共享安装。</summary>
    private static List<Entry> BuildEntries(RuntimeInventory.Inventory inventory)
    {
        var list = new List<Entry>
        {
            new(
                Id: "runtime",
                Kind: EntryKind.Runtime,
                Name: "Python 运行时",
                Version: inventory.PythonCurrentVersion,
                Specifier: inventory.PythonRequirementSpecifier,
                Summary: "",
                Bytes: inventory.RuntimeBytes,
                Path: inventory.PythonPath ?? "",
                Status: inventory.PythonStatus),
        };

        foreach (var req in inventory.Requirements)
        {
            var dep = inventory.Packages.FirstOrDefault(p =>
                p.Requirement?.CanonicalName == req.CanonicalName);
            list.Add(new Entry(
                Id: req.CanonicalName,
                Kind: EntryKind.Dependency,
                Name: req.Name,
                Version: dep?.Version,
                Specifier: req.Specifier,
                Summary: dep?.Summary ?? "",
                Bytes: dep?.Bytes,
                Path: dep?.Path ?? "",
                Status: dep?.Status ?? PackageStatus.Missing));
        }
        // 已装但不在要求清单里的（共享安装带入）：附在后面
        foreach (var dep in inventory.Packages.Where(p => p.Requirement is null))
        {
            list.Add(new Entry(
                Id: dep.Name,
                Kind: EntryKind.Dependency,
                Name: dep.Name,
                Version: dep.Version,
                Specifier: "",
                Summary: dep.Summary,
                Bytes: dep.Bytes,
                Path: dep.Path,
                Status: PackageStatus.NotRequired));
        }
        return list;
    }

    /// <summary>要求 vs 现状的总结论卡：全部满足为绿，有缺口为警示色。</summary>
    private Border MakeConclusionCard(RuntimeInventory.Inventory inventory, Palette palette)
    {
        var unmet = inventory.UnmetCount;
        var ok = inventory.RequirementsAvailable && unmet == 0;
        var accent = ok ? palette.Success : (inventory.RequirementsAvailable ? palette.Warning : palette.Dim);

        string title;
        string detail;
        if (!inventory.RequirementsAvailable)
        {
            title = "缺少要求清单，无法对比";
            detail = "未找到包内的 requirements.txt，只展示已安装项。重新安装应用可恢复。";
        }
        else if (unmet == 0)
        {
            title = $"全部满足要求（{inventory.TotalRequirementCount} 项）";
            detail = "运行时与已装依赖均满足要求，后端可直接运行。";
        }
        else
        {
            title = $"有 {unmet} 项不满足要求";
            var parts = new List<string>();
            if (inventory.PythonStatus != PackageStatus.Satisfied)
            {
                parts.Add(inventory.PythonStatus == PackageStatus.Missing
                    ? "运行时未安装" : "运行时版本不符");
            }
            if (inventory.MissingCount > 0)
            {
                parts.Add($"未安装 {inventory.MissingCount} 项");
            }
            if (inventory.OutOfRangeCount > 0)
            {
                parts.Add($"版本不符 {inventory.OutOfRangeCount} 项");
            }
            detail = string.Join("、", parts) + "。点「修复」重装缺失或超界的项。";
        }

        var inner = new StackPanel { Spacing = 6, Margin = new Thickness(10) };
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        row.Children.Add(new TextBlock
        {
            Text = ok ? "\uE73E" : "\uE7BA",   // CheckMark / Warning
            FontFamily = new FontFamily("Segoe MDL2 Assets"),
            FontSize = 12,
            Foreground = new SolidColorBrush(accent),
            VerticalAlignment = VerticalAlignment.Center,
        });
        row.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(ok ? palette.Success : palette.Ink),
            TextWrapping = TextWrapping.Wrap,
            VerticalAlignment = VerticalAlignment.Center,
        });
        // 有缺口时给「修复」入口：复用首次启动的安装流程，pip 只补缺失/超界的包
        if (inventory.RequirementsAvailable && unmet > 0)
        {
            var spacer = new Grid();
            spacer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.Children.Add(spacer);
            var repair = new Button { Content = "修复", Height = 26, Padding = new Thickness(10, 0, 10, 0) };
            repair.Click += (_, _) => RepairDependencies();
            row.Children.Add(repair);
        }
        inner.Children.Add(row);
        inner.Children.Add(new TextBlock
        {
            Text = detail,
            FontSize = 11,
            Foreground = new SolidColorBrush(palette.Dim),
            TextWrapping = TextWrapping.Wrap,
        });
        return MakeCardBorder(inner, palette, accent);
    }

    /// <summary>
    /// 「修复」：复用首次启动的安装流程（pip 只补缺失/超界的包），完成后重扫。
    /// 安装期间主界面会被环境遮罩盖住显示进度，这里只负责收尾刷新。
    /// </summary>
    private async void RepairDependencies()
    {
        _envTitle.Text = "正在修复依赖…";
        await _state.Environment.InstallAllAsync();
        // 安装是异步的：完成后重扫一次，避免展示旧结论
        StartEnvironmentScan(force: true);
    }

    /// <summary>统一卡片：标题 + 分类徽标 + 状态徽标；要求/现状；大小与路径。
    /// 运行时与依赖共用，运行时的要求只锁 minor（3.14.x），同 minor 补丁版 ABI 兼容。</summary>
    private Border MakeEntryCard(Entry entry, Palette palette)
    {
        var statusColor = StatusColor(entry.Status, palette);
        var inner = new StackPanel { Spacing = 5, Margin = new Thickness(10) };

        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        head.Children.Add(new TextBlock
        {
            Text = entry.Name,
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(palette.Ink),
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        head.Children.Add(MakeKindBadge(entry.Kind, palette));
        var spacer = new Grid();
        spacer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.Children.Add(spacer);
        head.Children.Add(MakeBadge(StatusLabel(entry.Status), statusColor));
        inner.Children.Add(head);

        // 要求 vs 现状：冲突时现状标警示色；无要求的共享安装只显示版本
        if (!string.IsNullOrEmpty(entry.Specifier))
        {
            inner.Children.Add(MonoLine("要求", entry.Specifier, palette.Dim, palette));
            inner.Children.Add(MonoLine(
                "现状",
                entry.Version ?? "未安装",
                entry.Status == PackageStatus.Satisfied ? palette.Ink : statusColor,
                palette));
        }
        else if (entry.Version is not null)
        {
            inner.Children.Add(MonoLine("版本", entry.Version, palette.Dim, palette));
        }

        if (!string.IsNullOrEmpty(entry.Summary))
        {
            inner.Children.Add(new TextBlock
            {
                Text = entry.Summary,
                FontSize = 11,
                Foreground = new SolidColorBrush(palette.Dim),
                TextWrapping = TextWrapping.Wrap,
            });
        }

        // 大小与路径：两类都有；未安装的依赖没有这两项
        if (entry.Bytes is { } bytes)
        {
            inner.Children.Add(new TextBlock
            {
                Text = FormatBytes(bytes),
                FontSize = 11,
                Foreground = new SolidColorBrush(palette.Dim),
            });
        }
        if (!string.IsNullOrEmpty(entry.Path))
        {
            inner.Children.Add(new TextBlock
            {
                Text = entry.Path,
                FontSize = 10,
                Foreground = new SolidColorBrush(palette.Dim),
                TextTrimming = TextTrimming.CharacterEllipsis,
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true,
            });
        }
        return MakeCardBorder(inner, palette, statusColor);
    }

    /// <summary>分类徽标：运行时 / 依赖（中性描边，不抢状态色）。</summary>
    private static Border MakeKindBadge(EntryKind kind, Palette palette)
    {
        return new Border
        {
            CornerRadius = new CornerRadius(3),
            Padding = new Thickness(5, 1, 5, 1),
            BorderThickness = new Thickness(1),
            BorderBrush = new SolidColorBrush(palette.Hairline),
            VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock
            {
                Text = kind == EntryKind.Runtime ? "运行时" : "依赖",
                FontSize = 9,
                Foreground = new SolidColorBrush(palette.Dim),
            },
        };
    }

    /// <summary>「标签 + 取值」的等宽小字行。</summary>
    private static TextBlock MonoLine(string label, string value, Color valueColor, Palette palette)
    {
        var tb = new TextBlock
        {
            FontFamily = new FontFamily("Consolas"),
            FontSize = 10,
            TextWrapping = TextWrapping.Wrap,
        };
        tb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
        {
            Text = label + " ",
            Foreground = new SolidColorBrush(palette.Dim),
        });
        tb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
        {
            Text = value,
            Foreground = new SolidColorBrush(valueColor),
        });
        return tb;
    }

    /// <summary>状态徽标：淡底 + 同色文字。</summary>
    private static Border MakeBadge(string text, Color color)
    {
        return new Border
        {
            CornerRadius = new CornerRadius(4),
            Padding = new Thickness(6, 2, 6, 2),
            Background = new SolidColorBrush(Opacity(color, 0.12)),
            Child = new TextBlock
            {
                Text = text,
                FontSize = 10,
                FontWeight = FontWeights.Medium,
                Foreground = new SolidColorBrush(color),
            },
        };
    }

    private static Color StatusColor(PackageStatus status, Palette palette) => status switch
    {
        PackageStatus.Satisfied => palette.Success,
        PackageStatus.Missing or PackageStatus.OutOfRange => palette.Warning,
        _ => palette.Dim,
    };

    private static string StatusLabel(PackageStatus status) => status switch
    {
        PackageStatus.Satisfied => "满足",
        PackageStatus.Missing => "未安装",
        PackageStatus.OutOfRange => "版本不符",
        _ => "共享安装",
    };

    private static Border MakeCardBorder(UIElement child, Palette palette, Color? borderColor = null)
    {
        return new Border
        {
            Child = child,
            CornerRadius = new CornerRadius(8),
            Background = new SolidColorBrush(palette.Card),
            BorderThickness = new Thickness(1),
            BorderBrush = new SolidColorBrush(borderColor ?? palette.Hairline),
        };
    }

    /// <summary>与底色叠一档的半透明色（对应 Swift 侧 Color.opacity）。</summary>
    private static Color Opacity(Color color, double alpha) => Color.FromArgb(
        (byte)(alpha * 255), color.R, color.G, color.B);

    private static string FormatBytes(long bytes) =>
        $"{bytes / 1024.0 / 1024.0:F1} MB";

    public void Dispose()
    {
        _state.PropertyChanged -= OnStateChanged;
    }
}
