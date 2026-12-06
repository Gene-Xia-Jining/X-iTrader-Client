using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using XTrader.Shell.State;
using XTrader.Shell.Theme;

namespace XTrader.Shell.Views;

/// <summary>
/// 偏好设置弹窗：代理服务器配置（原「设置」页内容，由托盘右键菜单「偏好设置…」弹出）。
/// 服务器地址与测试连接在顶栏服务器弹窗（点击服务器状态胶囊）；
/// 软件更新在顶栏版本胶囊（点击即检查更新）。
///
/// 与 mac 壳的 PreferencesSheet 一一对应。没有保存按钮：切换选项 / 输入完成
/// （回车或失焦）即落库；config_changed 引起的外部变更回填表单。
/// </summary>
internal sealed class PreferencesDialog : IDisposable
{
    private readonly AppState _state;
    private readonly RadioButton _direct;
    private readonly RadioButton _system;
    private readonly RadioButton _custom;
    private readonly TextBox _proxyBox;

    private bool _filling;
    /// <summary>表单当前展示值对应的已落库值：既用于「未改动才回填」，也用于避免重复提交</summary>
    private string _savedProxy = "";

    public ContentDialog Dialog { get; }

    public PreferencesDialog(AppState state, bool isDark, XamlRoot xamlRoot)
    {
        _state = state;
        var palette = ThemeTokens.For(isDark);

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

        var content = new StackPanel { Spacing = 14, MinWidth = 460 };
        content.Children.Add(label);
        var radios = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16 };
        radios.Children.Add(_direct);
        radios.Children.Add(_system);
        radios.Children.Add(_custom);
        content.Children.Add(radios);
        content.Children.Add(_proxyBox);
        content.Children.Add(hint);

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

        Dialog = new ContentDialog
        {
            XamlRoot = xamlRoot,
            RequestedTheme = isDark ? ElementTheme.Dark : ElementTheme.Light,
            Title = "偏好设置",
            Content = content,
            CloseButtonText = "关闭",
            DefaultButton = ContentDialogButton.Close,
        };

        _state.PropertyChanged += OnStateChanged;
        FillFromConfig();
    }

    private enum ProxyMode { Direct, System, Custom }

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

    public void Dispose()
    {
        _state.PropertyChanged -= OnStateChanged;
    }
}
