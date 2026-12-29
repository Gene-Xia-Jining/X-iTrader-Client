using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using XTrader.Shell.Theme;

namespace XTrader.Shell.Views;

/// <summary>
/// 常见问题（顶栏「常见问题」胶囊打开的浮层）：问题清单 + 答案详情。
/// 0.8.6 起入口从模拟页页顶入口行移到顶栏（放在服务器胶囊之前），
/// 与 mac 壳 FaqSheet.swift 逐字一致（条目、答案、浮层形态）。
/// 浮层锚定在「常见问题」胶囊下方、无标题栏/关闭按钮（点浮层外空白收起），
/// 宽按最长问题行贴合内容、高按条目数自适应（超出封顶在 ScrollViewer 内滚动，隐藏滚动条对齐 mac）。
/// </summary>
internal static class FaqDialog
{
    /// <summary>单条问答：列表里只显示问题，答案在弹窗里展开</summary>
    internal sealed record FaqItem(string Question, string Answer);

    internal static readonly FaqItem[] Items =
    [
        new(
            "模拟交易和实盘交易有什么区别？",
            "模拟交易用的是快期模拟账户，资金是虚拟的，与快期客户端 / APP / 专业版里的模拟账户互通。"
            + "把回测和模拟当作实盘前的体检，确认下单、平仓、信号接收都正常后再转到实盘。"),
        new(
            "为什么点击「自动交易」没有开启？",
            "开启前客户端会先做一次启动前预检：服务器连通、账户的手机号 / 密码 / 品种 / 策略是否齐全、"
            + "Token 是否已领取、天勤账户能否登录。任一项不通过都会弹出问题清单，按清单逐项处理后重新开启即可。"),
        new(
            "为什么改了配置要重新开启自动交易？",
            "自动交易运行中修改账户、品种或策略不会立即生效，客户端会在日志里提示「下次启动生效」，"
            + "避免正在持仓的账户策略被中途换掉。想让改动生效，先关掉自动交易再重新开启。"),
        new(
            "自动交易关着的时候收到信号会怎样？",
            "信号会照常记录到交易记录里，但不会下单。这些信号不会在重新开启后补做——"
            + "恢复自动交易只对之后新到的信号生效。"),
        new(
            "交易价格是怎么定的？",
            "方向、目标仓位都由服务器决定，客户端只负责执行；成交价用的是客户端实时行情，"
            + "以对手价优先成交，不沿用信号里的参考价。"),
        new(
            "如何选择交易品种？",
            "第 6 步选的是品种（如螺纹钢、甲醇），不是具体合约：具体月份合约由服务器信号给出，"
            + "客户端只按实时行情以对手价成交。一个账户同一时间只能选一个品种。\n\n"
            + "选品种可以按三点筛：\n"
            + "1，权限。模拟账户只支持国内商品和股指 / 国债，不支持组合、套利和期权。"
            + "铁矿石、棕榈油、PTA、豆粕、原油属于特定品种，股指和国债也要单独开通，"
            + "转实盘前要先在期货公司确认权限，否则下单会报权限不足。\n"
            + "2，流动性。看持仓量和盘口深度，不要只看成交量——成交量最大的品种盘口未必厚，滑点会更大。"
            + "螺纹钢、甲醇、玻璃、纯碱、玉米、热卷、白糖、PVC 等持仓量大、盘口厚，适合起步。\n"
            + "3，单手规模。保证金 = 价格 × 合约单位 × 保证金比例。黄金一手保证金约 18–20 万，"
            + "纯碱只要约 2000 元，相差 90 倍：同样手数下风险完全不同，资金不多时先避开黄金、原油、股指这类大合约。\n\n"
            + "建议先用一个自己熟悉、流动性好的普通商品跑顺流程，稳定后再换成其他品种。"),
        new(
            "期货的交易时间是什么时候？",
            "国内期货按北京时间交易，分白盘和夜盘，周末和法定节假日休市。模拟账户的时段与实盘一致。\n\n"
            + "1，商品期货白盘：09:00–10:15、10:30–11:30、13:30–15:00，上午 10:15–10:30 休息。\n"
            + "2，商品期货夜盘：21:00 开始，收盘时间按品种不同——螺纹钢、热卷、甲醇、玻璃、纯碱、白糖、PVC 等 23:00 收；"
            + "铜、铝、锌、镍等 01:00 收；黄金、白银、原油 02:30 收。\n"
            + "3，中金所股指 / 国债：09:30–11:30、13:00–15:00，国债到 15:15，都没有夜盘。\n\n"
            + "休市时段下单不会成交，会被记为执行失败，开盘后不会自动补做。"
            + "鸡蛋、苹果、红枣、硅铁、锰硅等品种没有夜盘，具体时段以交易所公告为准。"),
        new(
            "期货的手续费如何收取？",
            "国内期货手续费由「交易所基准 + 期货公司加收」两部分构成，按品种分为固定金额和成交比例两种收取方式：\n\n"
            + "1，按固定金额（元/手）：费用固定，与行情涨跌无关。如玉米、豆粕、黄金等，交易一手收取固定的几元手续费。\n"
            + "2，按成交金额比例（万分之几）：费用随价格变动，手续费 = 成交价 × 合约单位 × 手数 × 费率比例。如螺纹钢、白银、股指等，价格越高单手费用越高。\n"
            + "3，开仓、平仓与平今仓：大部分品种开仓和平仓双边收费；部分品种日内「平今仓」免收平仓费，也有少数波动大的品种日内平今仓会惩罚性加收。\n\n"
            + "实盘可在开户时与期货公司协商佣金加收比例；每日交易结算与实际扣除费用以中国期货市场监控中心（CFMMC）结算单为准。"),
        new(
            "同一个信号会被重复执行吗？",
            "不会。每条信号在本地 SQLite 里按账户登记，已执行过的信号再次收到时只记一条日志，不会重复下单。"),
        new(
            "关闭客户端后会继续交易吗？",
            "不会。自动交易不会在下次启动时自动开启，需要手动再点一次；"
            + "关闭客户端期间也不会接收信号，重新开启后不会补做关闭期间的信号。"),
        new(
            "出问题的时候去哪里看？",
            "「系统日志」页有完整的运行日志，包含连接、信号、下单与错误信息；"
            + "交易执行明细可以在本页「账户信息」tab 查看模拟账户，实盘账户在「实盘交易」页的「账户信息」tab 查看。"),
        new(
            "快期免费版和专业版有什么区别？",
            "快期是交易终端，「免费 / 收费」由你拿到的安装包决定，而不是账户分两套：\n\n"
            + "1，单期货公司版本。由期货公司官网提供，只能登录同一家期货公司的账号，可免费使用，"
            + "基础的行情、下单、持仓与结算功能都有。\n"
            + "2，全期货公司版本（快期专业版）。由信易科技官网提供，收费产品，注册快期账户后支持 15 天免费试用。\n\n"
            + "专业版多出来的主要是面向专业交易者的功能：\n"
            + "1，多账户、多柜台同时登录（CTP、易盛、融航、杰宜斯、恒生等）。\n"
            + "2，智能交易：大单拆分算法下单、移仓换月、自定义组合、篮子下单。\n"
            + "3，风险管理：多账户风险预警、实控人分组、电话 / 邮件通知。\n"
            + "4，数据服务：历史 tick 与任意周期 K 线下载、基本面数据，以及本地 API 与天勤 Python API 取数。\n\n"
            + "价格以信易科技官网为准（专业版年费含快期专业版 + 天勤量化专业版两个产品）。"
            + "本客户端只做单账户自动交易，不需要多账户、算法下单这些专业功能，免费版即可跑通。"),
        new(
            "天勤免费版和专业版有什么区别？",
            "天勤量化（TqSdk）是 Python 行情与交易库，大部分功能免费；本客户端就用它来登录行情、下单和读取账户。\n\n"
            + "1，实盘期货公司范围。免费版目前只支持 3 家期货公司：宏源期货、徽商期货、银河期货"
            + "（即「快速开始」里「天勤免费版」那一组）；专业版可选范围大得多，同一家公司还常有多个席位可选。\n"
            + "2，账户数。免费版和专业版都支持一个快期账户绑定 3 个实盘账户，要更多需另外购买。\n"
            + "3，行情。免费版已提供全部期货、商品期权和中金所期权行情；专业版额外提供 A 股股票行情、"
            + "更稳定的行情服务器（免费版先升级、观察后再轮到专业版）。\n"
            + "4，数据与工具。专业版才有 DataDownloader 历史数据下载（tick 级与任意周期 K 线）、"
            + "EDB 数据服务（库存、现货、宏观等基本面指标）和股票模拟交易。\n"
            + "5，服务。专业版年费用户有专属讨论组，工作时间优先答疑。\n"
            + "6，价格。专业版 14888 元/年（原价 19888 元/年），企业版 30000 元/年（原价 50000 元/年），免费版免费；"
            + "具体以信易科技官网的购买页为准。\n\n"
            + "对使用本客户端的意义：单账户、指定名单内期货公司、期货品种自动交易，免费版完全够用；"
            + "只有当你所在的期货公司不在免费名单里，或需要历史数据做回测时，才需要专业版。"),
        new(
            "天勤和快期是什么关系？",
            "两者同属信易科技，是同一套账户体系下的两个产品：快期是给人看盘下单的交易终端"
            + "（客户端 / APP / 专业版），天勤是给程序调用的量化接口（TqSdk，Python 库，负责行情、数据与交易）。\n\n"
            + "1，账户通用。同一个手机号在快期客户端或天勤官网注册的账号，既能登录快期终端，"
            + "也能给天勤 TqSdk 做认证；本客户端填的「快期账号 / 快期密码」就是它。\n"
            + "2，权限只认账号。能登录哪些期货公司由账号本身决定，快期终端和天勤 TqSdk 认的是同一份权限，"
            + "不会各算一套；天勤侧的专属能力（如历史数据下载、股票模拟交易）则只看天勤订阅的版本。\n"
            + "3，模拟账户互通。天勤的模拟账户（TqKq）就是快期模拟账户，本客户端里的模拟下单"
            + "会同步出现在快期客户端和手机 APP 的持仓与成交里。\n"
            + "4，分工不同。本客户端用天勤 TqSdk 在后台登录行情、按信号调仓、读取账户数据；"
            + "你可以随时打开快期终端核对同一个账户的持仓和成交。\n"
            + "5，购买联动。天勤专业版按年订阅，是一份套餐，同时包含等时长的快期专业版客户端权限；"
            + "所以付费之后两边都能用，不需要再单独买一次快期。\n\n"
            + "简单记：天勤是给程序用的接口，快期是给人用的终端，背后的账户和资金是同一份。"),
    ];

    /// <summary>列表区高度上限：条目多时表内滚动（对齐 mac FaqPopup.defaultMaxListHeight）</summary>
    internal const double MaxListHeight = 560;

    /// <summary>卡片内边距（与 mac FaqPopup 列表 padding(20) 一致）</summary>
    internal const double CardPadding = 20;

    /// <summary>按最长问题行计算卡片内容宽度（不含左右内边距，对齐 mac FaqPopup.cardWidth 口径）</summary>
    internal static double CardWidth()
    {
        var widest = 0.0;
        for (var i = 0; i < Items.Length; i++)
        {
            var probe = new TextBlock
            {
                Text = $"{i + 1}. {Items[i].Question}",
                FontSize = 12,
            };
            probe.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
            widest = Math.Max(widest, probe.DesiredSize.Width);
        }
        // 文本 + 列间距 12 + 箭头 12 + Spacer 最小 12 + 余量 8（与 mac 同口径；左右留白另加）
        return Math.Ceiling(widest) + 44;
    }

    /// <summary>重建问题列表（打开浮层与切主题时调用）：只列问题，点行弹答案详情</summary>
    internal static void Render(StackPanel body, Palette palette, bool isDark, XamlRoot? xamlRoot)
    {
        body.Children.Clear();
        for (var i = 0; i < Items.Length; i++)
        {
            if (i > 0)
            {
                body.Children.Add(new Microsoft.UI.Xaml.Shapes.Rectangle
                {
                    Height = 1,
                    Fill = new SolidColorBrush(palette.Divider),
                    Margin = new Thickness(0, 4, 0, 4),
                });
            }
            body.Children.Add(BuildRow(Items[i], i, palette, isDark, xamlRoot));
        }
    }

    /// <summary>一行问题：整行可点（问题较长时会换行），右侧一个右箭头提示可展开</summary>
    private static Button BuildRow(FaqItem item, int index, Palette palette, bool isDark, XamlRoot? xamlRoot)
    {
        var grid = new Grid { ColumnSpacing = 12, Padding = new Thickness(0, 8, 0, 8) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.Children.Add(new TextBlock
        {
            Text = $"{index + 1}. {item.Question}",
            FontSize = 12,
            Foreground = new SolidColorBrush(palette.Ink),
            TextWrapping = TextWrapping.Wrap,
            VerticalAlignment = VerticalAlignment.Center,
        });
        var chevron = new FontIcon
        {
            Glyph = "\uE76C",
            FontSize = 11,
            Foreground = new SolidColorBrush(palette.Dim),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(chevron, 1);
        grid.Children.Add(chevron);

        var row = new Button
        {
            Content = grid,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(8),
        };
        var captured = item;
        row.Click += (_, _) => _ = ShowDetailAsync(captured, palette, isDark, xamlRoot);
        return row;
    }

    /// <summary>问答详情弹窗是否打开：同一个 ContentDialog 不能并发 ShowAsync，重复点击直接忽略</summary>
    private static bool _detailOpen;

    /// <summary>问答详情弹窗：问题作标题，答案按正文；「关闭」放在标题行右侧（同其它弹窗）</summary>
    private static async Task ShowDetailAsync(FaqItem item, Palette palette, bool isDark, XamlRoot? xamlRoot)
    {
        if (_detailOpen || xamlRoot is null)
        {
            return;
        }

        var question = new TextBlock
        {
            Text = item.Question,
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(palette.Ink),
            TextWrapping = TextWrapping.Wrap,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var close = new Button
        {
            Content = "关闭",
            FontSize = 12,
            MinHeight = 32,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(8),
        };
        close.Click += (_, _) => _detailDialog?.Hide();

        var titleRow = new Grid { ColumnSpacing = 12 };
        titleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        titleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        titleRow.Children.Add(question);
        Grid.SetColumn(close, 1);
        titleRow.Children.Add(close);

        var content = new StackPanel { Spacing = 12, Width = 460 };
        content.Children.Add(titleRow);
        content.Children.Add(new Microsoft.UI.Xaml.Shapes.Rectangle { Height = 1, Fill = new SolidColorBrush(palette.Divider) });
        content.Children.Add(new TextBlock
        {
            Text = item.Answer,
            FontSize = 12,
            Foreground = new SolidColorBrush(palette.Dim),
            TextWrapping = TextWrapping.Wrap,
            // 答案多为长段落，默认行距偏挤；26 ≈ 15px 自然行高 + 6，与 mac 的 lineSpacing(6) 对齐
            LineHeight = 26,
            LineStackingStrategy = LineStackingStrategy.MaxHeight,
            IsTextSelectionEnabled = true,
        });

        // 不再用 ContentDialog 的 Title / CloseButtonText，系统按钮行会另起一行
        var dialog = new ContentDialog
        {
            Content = content,
            XamlRoot = xamlRoot,
            RequestedTheme = isDark ? ElementTheme.Dark : ElementTheme.Light,
        };
        _detailDialog = dialog;
        _detailOpen = true;
        try
        {
            await dialog.ShowAsync();
        }
        finally
        {
            _detailOpen = false;
            _detailDialog = null;
        }
    }

    private static ContentDialog? _detailDialog;
}
