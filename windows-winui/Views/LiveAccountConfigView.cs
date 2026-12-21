using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using XTrader.Shell.State;
using XTrader.Shell.Theme;

namespace XTrader.Shell.Views;

/// <summary>
/// 实盘页「快速开始」弹窗的主体：添加账户 + 期货公司说明 + 已保存 / 草稿账户卡片列表。
/// 从原 LiveAccountPage 的「快速开始」tab 整卡搬入弹窗，行为不变。
/// </summary>
public sealed class LiveAccountConfigView : StackPanel
{
    private const string BrokerUrl = "https://www.shinnytech.com/articles/reference/tqsdk-brokers";

    /// <summary>新建未保存卡片的 id（前端生成，保存时传给后端）</summary>
    private readonly List<string> _draftIds = [];
    private readonly List<AccountCard> _cards = [];

    /// <summary>已建卡片的签名：账户列表变化才重建，避免打字时被状态刷新打断</summary>
    private string _accountsKey = "";

    private readonly TextBlock _brokerHint = new() { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
    private readonly StackPanel _cardsPanel = new() { Spacing = 10 };
    private AppState? _state;
    private bool _dark;

    public LiveAccountConfigView()
    {
        Spacing = 12;
        var addButton = new Button
        {
            Content = "＋ 添加实盘账户",
            HorizontalAlignment = HorizontalAlignment.Left,
        };
        addButton.Click += (_, _) => OnAddClick();
        Children.Add(addButton);
        Children.Add(_brokerHint);
        Children.Add(_cardsPanel);
    }

    /// <summary>由宿主页在主题 / 状态变化时调用：重建卡片并着色（与旧 LiveAccountPage 同口径）。</summary>
    internal void Refresh(AppState state, bool dark)
    {
        _state = state;
        _dark = dark;
        var palette = ThemeTokens.For(dark);
        _brokerHint.Foreground = new SolidColorBrush(palette.Dim);
        RebuildBrokerHint(palette, dark);
        RebuildCards(state, dark);
        foreach (var card in _cards)
        {
            card.State = state;
            card.Refresh(dark);
            card.RefreshSymbols();
        }
    }

    private void OnAddClick()
    {
        _draftIds.Add($"live-{Guid.NewGuid():N}"[..13]);
        _accountsKey = "";
        if (_state is not null)
        {
            Refresh(_state, _dark);
        }
    }

    private void RebuildCards(AppState state, bool dark)
    {
        var saved = state.Accounts.Where(a => a.Kind == "live").ToList();
        var key = string.Join("|", saved.Select(a =>
                $"{a.Id}:{a.Label}:{a.Broker}:{a.TradeAccount}:{a.TqAccount}:{a.Enabled}:"
                + $"{string.Join(",", a.Symbols)}:{a.Strategy}"))
            + $";drafts:{string.Join(",", _draftIds)}";
        if (key == _accountsKey)
        {
            return;
        }
        _accountsKey = key;

        _cardsPanel.Children.Clear();
        _cards.Clear();
        foreach (var account in saved)
        {
            var card = new AccountCard(account.Id, account);
            card.State = state;
            card.Refresh(dark);
            _cards.Add(card);
            _cardsPanel.Children.Add(card);
        }
        foreach (var draftId in _draftIds)
        {
            var card = new AccountCard(draftId, null);
            card.State = state;
            card.Refresh(dark);
            card.Dismissed += () => RemoveDraft(draftId);
            _cards.Add(card);
            _cardsPanel.Children.Add(card);
        }
    }

    private void RemoveDraft(string draftId)
    {
        _draftIds.Remove(draftId);
        _accountsKey = "";
        if (_state is not null)
        {
            Refresh(_state, _dark);
        }
    }

    /// <summary>期货公司支持范围说明（带 tqsdk-brokers 外链）</summary>
    private void RebuildBrokerHint(Palette palette, bool dark)
    {
        var link = new Hyperlink { Foreground = new SolidColorBrush(ThemeTokens.Link) };
        link.Inlines.Add(new Run { Text = "tqsdk-brokers" });
        link.Click += async (_, _) =>
        {
            try
            {
                await Windows.System.Launcher.LaunchUriAsync(new Uri(BrokerUrl));
            }
            catch (Exception ex)
            {
                // 打不开浏览器时退回纯文本提示，避免静默失败
                _brokerHint.Inlines.Clear();
                _brokerHint.Inlines.Add(new Run { Text = $"打开链接失败: {ex.Message}" });
            }
        };

        _brokerHint.Inlines.Clear();
        _brokerHint.FontSize = 12;
        _brokerHint.FontWeight = FontWeights.Normal;
        _brokerHint.Inlines.Add(new Run
        {
            Text = "期货公司按天勤版本分组，各账户可独立选择；受限于 TqSdk，支持范围参见：",
            Foreground = new SolidColorBrush(palette.Dim),
        });
        _brokerHint.Inlines.Add(link);
    }
}
