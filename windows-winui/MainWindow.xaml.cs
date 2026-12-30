using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Shapes;
using XTrader.Shell.Core;
using XTrader.Shell.State;
using XTrader.Shell.Theme;
using XTrader.Shell.Tray;
using XTrader.Shell.Views;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics;

namespace XTrader.Shell;

/// <summary>
/// 主窗口：顶部操作栏 + 侧边导航 + 底部状态栏（对应 mac 壳的 RootView）。
///
/// 页面切换用 Frame.Navigate；状态指标由 <see cref="AppState"/> 的
/// PropertyChanged 驱动刷新；主题切换与画刷在代码里直接改（不用 x:Bind，
/// 避免 XAML 编译期属性解析的额外风险）。
/// </summary>
public sealed partial class MainWindow : Window
{
    private readonly AppState _state;
    private readonly TrayIcon _tray;
    // 普通窗口铺满工作区（非最大化）：窗口常态即 Overlapped+Restored，圆角才生效。
    // 切真全屏 / 跨屏重铺期间的 Changed 回调靠下面两个标志挡掉，避免递归。
    /// <summary>真全屏 presenter 切换期间置位，挡住 SetPresenter 触发的 Changed。</summary>
    private bool _switchingPresenter;
    /// <summary>跨屏/复原重新 MoveAndResize 铺满期间置位，挡住 Changed 里的再次重铺。</summary>
    private bool _reflowing;
    /// <summary>启动预检拦截弹窗是否已弹出（避免状态刷新重复打开）</summary>
    private bool _issuesDialogOpen;
    /// <summary>首次 Loaded 完成窗口装扮后是否已执行过初始置前激活</summary>
    private bool _initialActivationDone;
    /// <summary>版本胶囊的瞬时提示（已是最新/更新失败）：非空时覆盖版本号</summary>
    private string? _versionHint;
    /// <summary>瞬时提示的序号：定时清除时用它判定期间是否已有新提示</summary>
    private int _versionHintSerial;
    /// <summary>瞬时提示的清除定时器（持引用，避免被 GC 回收后不再触发）</summary>
    private DispatcherQueueTimer? _versionHintTimer;
    /// <summary>「发现新版本」确认框是否已打开（防止重复弹出）</summary>
    private bool _updatePromptOpen;
    /// <summary>本次点击触发的检查是否还在等结果：只有用户主动点出来的新版本才弹确认框</summary>
    private bool _awaitingUpdatePrompt;


    /// <summary>导航项（与 <see cref="_navRoutes"/> 同序），索引即路由</summary>
    private readonly List<Button> _navItems = [];
    private readonly List<TextBlock> _navLabels = [];
    /// <summary>导航项图标：切主题时要重刷彩色（浅色档是更深的一组取值）</summary>
    private readonly List<FontIcon> _navIcons = [];
    /// <summary>当前路由标签（导航项着色据此判定选中态）</summary>
    private string _currentTag = "";
    /// <summary>鼠标悬停中的导航项标签：主题切换后重刷配色时仍要保留悬停态</summary>
    private readonly HashSet<string> _hoveredTags = [];
    /// <summary>鼠标悬停中的顶栏按钮：主题切换后重刷配色时仍要保留悬停态</summary>
    private readonly HashSet<Button> _hoveredTopBarButtons = [];

    // -------- 顶栏三区排序（拖动重排，顺序存 ShellPrefs）--------

    /// <summary>顶栏排序存档键。与 mac 壳同义但独立存档。
    /// v3：窗控改为「退出·最小化·全屏」三枚红黄绿药丸，默认三区与 mac 壳一致
    /// （左=退出/最小化/全屏/版本，中=模拟/实盘/⋯，右=自动交易/服务器/主题）。
    /// v2：默认三区（左=退出/⋯，右=自动交易/服务器/主题/版本）。</summary>
    private const string TopBarOrderKey = "window.topBarOrder.v3";
    /// <summary>上一版存档键：迁移时用来判定用户是否动过排列。</summary>
    private const string LegacyTopBarOrderKey = "window.topBarOrder.v2";
    /// <summary>更早的存档键：v2 也不存在时继续回退。</summary>
    private const string Legacy2TopBarOrderKey = "window.topBarOrder.v1";

    /// <summary>顶栏可排序项，默认三区与 mac 壳逐项一致：
    /// 左=退出·最小化·全屏·版本，中=模拟·实盘·⋯，右=自动交易 / 常见问题 / 服务器 / 主题。
    /// 键即控件 Tag（导航项用路由标签），顺序即默认序。
    /// 系统日志与设置已收进「⋯」，仪表盘已移除。</summary>
    private static readonly string[] TopBarKeys =
        ["quit", "minimize", "zoom", "version", "sim", "live", "more", "autoTrade", "faq", "server", "theme"];

    /// <summary>v2 默认序：老存档迁移时用来判定「用户没动过」。</summary>
    private static readonly string[] LegacyTopBarKeys =
        ["quit", "more", "sim", "live", "autoTrade", "server", "theme", "version"];

    /// <summary>更早（v1）默认序。</summary>
    private static readonly string[] Legacy2TopBarKeys =
        ["version", "server", "sim", "live", "autoTrade", "theme", "quit", "more"];

    /// <summary>默认分界：左区 4 项（退出、最小化、全屏、版本）</summary>
    private const int TopBarDefaultLeadEnd = 4;
    /// <summary>默认分界：中区到 ⋯（模拟、实盘、⋯ 三项）</summary>
    private const int TopBarDefaultCenterEnd = 7;
    /// <summary>v2 默认分界：左区 2 项（退出、⋯），中区到实盘（4）。</summary>
    private const int LegacyTopBarLeadEnd = 2;
    private const int LegacyTopBarCenterEnd = 4;
    /// <summary>v1 默认分界（对应 <see cref="Legacy2TopBarKeys"/>）</summary>
    private const int Legacy2TopBarLeadEnd = 2;
    private const int Legacy2TopBarCenterEnd = 4;
    /// <summary>窗控三项：换存档键时按新语义补位（对齐 mac 的 TopBarPill.controls）。</summary>
    private static readonly string[] WindowControls = ["quit", "minimize", "zoom"];

    private List<string> _topBarOrder = [];
    private int _topBarLeadEnd = TopBarDefaultLeadEnd;
    private int _topBarCenterEnd = TopBarDefaultCenterEnd;
    /// <summary>已收进「⋯」的顶栏项：不占三区位置，但在 <see cref="_topBarOrder"/> 里
    /// 保留原槽位，从「⋯」拖回时直接回到原位（对齐 mac 壳 TopBarOrderStore.collapsed）。</summary>
    private List<string> _topBarCollapsed = [];
    /// <summary>正在拖动的顶栏项键（null 表示没有拖动）</summary>
    private string? _draggingTopBarKey;

    // -------- 顶栏三区排序：实现 --------
    // 三区控件的父容器不同（LeadPanel / NavCenter / TrailingPanel），拖动跨区
    // 就是换父容器 + 按全局序重排。WinUI 拖拽用 DragStarting/DragOver/Drop 事件；
    // 落位规则与 mac 壳 PillStrip 的 onMove 一致：插到指针下那项之前，映射回全局序。

    /// <summary>顶栏排序初始化：读存档 → 挂拖拽 → 首次排布。</summary>
    private void SetupTopBarOrder()
    {
        // v3 默认三区与 mac 壳一致：左=退出·最小化·全屏·版本，中=模拟·实盘·⋯，
        // 右=自动交易·服务器·主题。先读 v3 存档；没有时回退 v2 / v1——
        // 旧档恰好是旧默认的升级成 v3 默认，用户拖过的保留排列，只把新增的
        // 最小化 / 全屏两枚窗控补到「退出」之后。
        var rawV3 = ShellPrefs.Get(TopBarOrderKey);
        // 老 v3 存档没有「常见问题」：Decode 的 Sanitize 会把缺项补到尾部，
        // 这里按原文判断再挪回「服务器」之前（与 mac TopBarLayout.insert 同规则；
        // 原文已含 faq 则原样——用户之后把 faq 拖到别处不会被每次启动拽回）
        var v3HadFaq = rawV3 is not null
            && rawV3.Split(',', StringSplitOptions.RemoveEmptyEntries).Skip(2).Contains("faq");
        var restored = TopBarOrderModel.DecodeWithCollapsed(rawV3, TopBarKeys);
        if (restored is { } snapshot)
        {
            _topBarOrder = snapshot.Order;
            _topBarLeadEnd = snapshot.LeadEnd;
            _topBarCenterEnd = snapshot.CenterEnd;
            _topBarCollapsed = snapshot.Collapsed;
            if (!v3HadFaq)
            {
                (_topBarOrder, _topBarLeadEnd, _topBarCenterEnd) =
                    TopBarOrderModel.MoveBefore(_topBarOrder, _topBarLeadEnd, _topBarCenterEnd, "faq", "server");
                SaveTopBarOrder();
            }
        }
        else
        {
            var legacy = TopBarOrderModel.Decode(
                ShellPrefs.Get(LegacyTopBarOrderKey), LegacyTopBarKeys);
            var legacy2 = legacy ?? TopBarOrderModel.Decode(
                ShellPrefs.Get(Legacy2TopBarOrderKey), Legacy2TopBarKeys);

            // legacy 是 v2 档（非空）时按 v2 默认判定；否则按 v1 默认判定。
            var isOldDefault = legacy is { } l
                ? IsLegacyDefaultArrangement(l.Order, l.LeadEnd, l.CenterEnd)
                : legacy2 is { } l2
                  && IsLegacy2DefaultArrangement(l2.Order, l2.LeadEnd, l2.CenterEnd);

            if (isOldDefault || legacy2 is not { } old)
            {
                // 没动过（或没有任何旧档）：直接换成 v3 默认
                _topBarOrder = TopBarOrderModel.Sanitize(TopBarKeys, TopBarKeys);
                _topBarLeadEnd = TopBarDefaultLeadEnd;
                _topBarCenterEnd = TopBarDefaultCenterEnd;
            }
            else
            {
                // 用户拖过：保留旧排列，再把新增的窗控补到「退出」之后。
                // 补入位置按 WindowControls 逆序 MoveAfter，最终顺序为 quit/minimize/zoom。
                var order = TopBarOrderModel.Sanitize(old.Order, TopBarKeys);
                var lead = old.LeadEnd;
                var center = old.CenterEnd;
                // 旧档项集不含新窗控，Sanitize 会把缺项追加到尾部；先按旧档实际项数收敛分界，
                // 再把窗控从尾部挪到「退出」之后（MoveAfter 同步修正分界）。
                foreach (var control in WindowControls.Skip(1).Reverse())
                {
                    (order, lead, center) = TopBarOrderModel.MoveAfter(
                        order, lead, center, control, "quit");
                }
                // 旧档（v1/v2）同样没有 faq：Sanitize 已把它补到尾部，挪回「服务器」之前
                (order, lead, center) = TopBarOrderModel.MoveBefore(order, lead, center, "faq", "server");
                _topBarOrder = order;
                _topBarLeadEnd = lead;
                _topBarCenterEnd = center;
            }
            SaveTopBarOrder(); // 默认序/迁移结果立即落盘，不拖动也留有存档
        }
        // 防御：控件存在但存档没记的项（例如以后把隐藏的 token 导航加回来）
        // 追加到尾部，否则 ApplyTopBarOrder 清空容器后它就再也不显示了
        var appended = false;
        foreach (var key in TopBarCellByKey().Keys)
        {
            if (!_topBarOrder.Contains(key))
            {
                _topBarOrder.Add(key);
                appended = true;
            }
        }
        if (appended)
        {
            SaveTopBarOrder();
        }
        AttachTopBarDrag();
        ApplyTopBarOrder();
    }

    /// <summary>v2 默认排列判定：旧档恰好是 v2 默认（没拖过）才升级成 v3 默认。</summary>
    private static bool IsLegacyDefaultArrangement(
        IReadOnlyList<string> order, int leadEnd, int centerEnd) =>
        order.SequenceEqual(LegacyTopBarKeys)
        && leadEnd == LegacyTopBarLeadEnd
        && centerEnd == LegacyTopBarCenterEnd;

    /// <summary>v1 默认排列判定。</summary>
    private static bool IsLegacy2DefaultArrangement(
        IReadOnlyList<string> order, int leadEnd, int centerEnd) =>
        order.SequenceEqual(Legacy2TopBarKeys)
        && leadEnd == Legacy2TopBarLeadEnd
        && centerEnd == Legacy2TopBarCenterEnd;

    /// <summary>所有顶栏可排序控件（按控件 Tag 索引）</summary>
    private Dictionary<string, FrameworkElement> TopBarCellByKey()
    {
        var cells = new Dictionary<string, FrameworkElement>
        {
            ["version"] = VersionButton,
            ["more"] = MoreButton,
            ["server"] = ServerPill,
            ["autoTrade"] = AutoTradePill,
            ["faq"] = FaqPill,
            ["theme"] = ThemeButton,
            ["quit"] = QuitButton,
            ["minimize"] = MinimizeButton,
            ["zoom"] = ZoomButton,
        };
        // 导航项在 BuildNav 里生成，Tag 即路由标签
        foreach (var item in _navItems)
        {
            if (item.Tag is string key)
            {
                cells[key] = item;
            }
        }
        return cells;
    }

    private StackPanel ZonePanel(TopBarZone zone) => zone switch
    {
        TopBarZone.Lead => LeadPanel,
        TopBarZone.Center => NavCenter,
        _ => TrailingPanel,
    };

    private TopBarZone ZoneOf(string key)
    {
        var index = _topBarOrder.IndexOf(key);
        if (index < 0 || index >= _topBarCenterEnd) return TopBarZone.Trailing;
        return index < _topBarLeadEnd ? TopBarZone.Lead : TopBarZone.Center;
    }

    /// <summary>区内的可见项：已收进「⋯」的项不显示，但仍在全局序里占原槽位
    /// （拖回时自动回到原位）。分界仍按全局索引算，对齐 mac 壳 zoneItems。</summary>
    private List<string> ZoneKeys(TopBarZone zone) =>
        _topBarOrder.Where(k => ZoneOf(k) == zone && !_topBarCollapsed.Contains(k)).ToList();

    /// <summary>按全局序把每个控件放进它所属区的容器（控件本身不重建，事件绑定不受影响）。</summary>
    private void ApplyTopBarOrder()
    {
        var cells = TopBarCellByKey();
        // 必须先把三个区全部清空再统一添加：跨区移动时控件仍挂在旧容器上，
        // 直接 Add 到新容器会抛「Element is already the child of another element」
        var groups = new[] { TopBarZone.Lead, TopBarZone.Center, TopBarZone.Trailing }
            .Select(zone => (Panel: ZonePanel(zone), Keys: ZoneKeys(zone)))
            .ToList();
        foreach (var (panel, _) in groups)
        {
            panel.Children.Clear();
        }
        foreach (var (panel, keys) in groups)
        {
            foreach (var key in keys)
            {
                if (cells.TryGetValue(key, out var cell))
                {
                    panel.Children.Add(cell);
                }
            }
        }
    }

    // -------- 拖动中的挤压占位（对齐 mac 壳 PillStrip 的 dropSlot）--------

    /// <summary>拖动预览的落点：源键、目标区、区内位次（摘掉源键后的可见序）。</summary>
    private (string Source, TopBarZone Zone, int Index)? _topBarDropSlot;

    /// <summary>占位控件的宽度：按被拖项当前宽度定，落位时不跳。</summary>
    private double _topBarSlotWidth = 72;

    /// <summary>
    /// 拖动中的实时重排：在目标位次插入一个等宽占位，其余药丸让开。
    ///
    /// 与 mac 壳一致——松手前的视觉就是最终结果，而不是只在 Drop 时插一次。
    /// 只重排、不改存档：真正的落位仍由 <see cref="DropOnTopBarKey"/> 提交。
    /// </summary>
    private void ShowTopBarDropSlot(string source, string target)
    {
        var cells = TopBarCellByKey();
        if (!cells.TryGetValue(source, out var sourceCell)) return;

        TopBarZone zone;
        int index;
        if (target == "more")
        {
            // 悬在「⋯」上：收进菜单，不预览落位（「⋯」自身高亮提示即可）
            ClearTopBarDropSlot();
            return;
        }
        zone = ZoneOf(target);
        // 与落位同口径：位次按「摘掉被拖项之后的目标区」算
        var anchors = ZoneKeys(zone).Where(k => k != source).ToList();
        var targetIndex = anchors.IndexOf(target);
        if (targetIndex < 0)
        {
            ClearTopBarDropSlot();
            return;
        }
        // 指针在目标项左半 → 插到它之前；右半 → 之后
        index = targetIndex;
        if (_topBarDropSlot is { } existing
            && existing.Source == source && existing.Zone == zone && existing.Index == index
            && TopBarDropSlotElement is not null)
        {
            return;  // 落点没变：不重建，避免闪烁
        }

        _topBarDropSlot = (source, zone, index);
        _topBarSlotWidth = sourceCell.ActualWidth > 0 ? sourceCell.ActualWidth : _topBarSlotWidth;
        RenderTopBarDropSlot();
    }

    /// <summary>清掉占位并把顶栏恢复成存档里的排列。</summary>
    private void ClearTopBarDropSlot()
    {
        if (_topBarDropSlot is null) return;
        _topBarDropSlot = null;
        RenderTopBarDropSlot();
    }

    /// <summary>占位控件本体（拖动期间复用同一个实例，避免每帧重建）。</summary>
    private Border? TopBarDropSlotElement;

    private void RenderTopBarDropSlot()
    {
        var cells = TopBarCellByKey();
        var groups = new[] { TopBarZone.Lead, TopBarZone.Center, TopBarZone.Trailing }
            .Select(zone => (Panel: ZonePanel(zone), Keys: ZoneKeys(zone)))
            .ToList();
        foreach (var (panel, _) in groups)
        {
            panel.Children.Clear();
        }
        foreach (var (panel, keys) in groups)
        {
            var slot = _topBarDropSlot;
            var zone = ZoneOf(panel);
            // 位次钳进 [0, keys.Count]：落在区末尾之外（拖过最后一枚）也补在末尾
            var slotIndex = slot is { } s && s.Zone == zone ? Math.Clamp(s.Index, 0, keys.Count) : -1;
            for (var i = 0; i <= keys.Count; i++)
            {
                if (i == slotIndex)
                {
                    panel.Children.Add(DropSlotElement());
                }
                if (i < keys.Count && cells.TryGetValue(keys[i], out var cell))
                {
                    panel.Children.Add(cell);
                }
            }
        }
    }

    private Border DropSlotElement()
    {
        if (TopBarDropSlotElement is null)
        {
            TopBarDropSlotElement = new Border
            {
                Height = 32,
                CornerRadius = new CornerRadius(16),
                BorderThickness = new Thickness(1),
                BorderBrush = new SolidColorBrush(ThemeTokens.For(IsDark).Dim),
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                IsHitTestVisible = false,
            };
        }
        TopBarDropSlotElement.Width = _topBarSlotWidth;
        return TopBarDropSlotElement;
    }

    /// <summary>容器 → 区（渲染占位时按面板反查所属区）。</summary>
    private TopBarZone ZoneOf(Panel panel) =>
        panel == LeadPanel ? TopBarZone.Lead
        : panel == NavCenter ? TopBarZone.Center
        : TopBarZone.Trailing;

    private void SaveTopBarOrder() =>
        ShellPrefs.Set(TopBarOrderKey, TopBarOrderModel.Encode(
            _topBarOrder, _topBarLeadEnd, _topBarCenterEnd, _topBarCollapsed));

    /// <summary>给所有顶栏可排序控件挂上拖动事件。启动时调用一次，控件集合此后不再变化。</summary>
    private void AttachTopBarDrag()
    {
        foreach (var cell in TopBarCellByKey().Values)
        {
            // 导航项的 Tag 已用于路由，排序键同为该 Tag，不额外区分
            cell.CanDrag = true;
            cell.AllowDrop = true;

            cell.DragStarting += (_, args) =>
            {
                _draggingTopBarKey = cell.Tag as string;
                args.Data.RequestedOperation = DataPackageOperation.Move;
                args.Data.SetText(_draggingTopBarKey ?? "");
                cell.Opacity = 0.5;
            };
            cell.DragOver += (_, args) =>
            {
                if (_draggingTopBarKey is not null && _draggingTopBarKey != (cell.Tag as string))
                {
                    args.AcceptedOperation = DataPackageOperation.Move;
                    // 实时挤压占位：悬在哪一项上就把占位插到那一侧，其余药丸让开
                    if (cell.Tag is string targetKey)
                    {
                        ShowTopBarDropSlot(_draggingTopBarKey!, targetKey);
                    }
                }
                args.Handled = true;
            };
            cell.Drop += (_, args) =>
            {
                args.Handled = true;
                var source = _draggingTopBarKey;
                _draggingTopBarKey = null;
                ResetTopBarDragVisuals();
                var target = cell.Tag as string;
                if (source is null || target is null || source == target)
                {
                    ClearTopBarDropSlot();
                    return;
                }
                // 先撤占位再提交落位：两者都重建顶栏，顺序反了会丢控件
                ClearTopBarDropSlot();
                DropOnTopBarKey(source, target);
            };
            cell.DropCompleted += (_, _) =>
            {
                // 拖拽取消（Esc）不会走 Drop，这里兜底清掉状态与不透明度
                _draggingTopBarKey = null;
                ResetTopBarDragVisuals();
                ClearTopBarDropSlot();
            };
        }
    }

    /// <summary>把 <paramref name="source"/> 插到 <paramref name="target"/> 之前。
    /// <paramref name="target"/> 为「⋯」时表示收纳：可收纳项收进菜单，位置与排列都不动。</summary>
    private void DropOnTopBarKey(string source, string target)
    {
        if (target == "more")
        {
            CollapseTopBarKey(source);
            return;
        }
        var zone = ZoneOf(target);
        // 落位索引按「摘掉被拖项之后的目标区」计（与 mac 壳 PillStrip.onMove 同语义）：
        // 直接拿含被拖项的可见序算，向后拖时会偏一位、落回原位。
        var anchors = ZoneKeys(zone).Where(k => k != source).ToList();
        var index = anchors.IndexOf(target);
        if (index < 0) return;
        var (order, lead, center) =
            TopBarOrderModel.Move(_topBarOrder, _topBarLeadEnd, _topBarCenterEnd, source, zone, index, anchors);
        // 从「⋯」拖回顶栏：离开收纳列表
        var wasCollapsed = _topBarCollapsed.Remove(source);
        if (!wasCollapsed
            && order.SequenceEqual(_topBarOrder) && lead == _topBarLeadEnd && center == _topBarCenterEnd)
        {
            return;
        }
        _topBarOrder = order;
        _topBarLeadEnd = lead;
        _topBarCenterEnd = center;
        SaveTopBarOrder();
        ApplyTopBarOrder();
    }

    /// <summary>收进「⋯」：只摘出三区显示，全局序里的槽位原样保留，取回即回原位。
    /// 只有可收纳项（除窗控与导航外）能收进去，其余直接忽略。</summary>
    private void CollapseTopBarKey(string key)
    {
        if (!TopBarOrderModel.IsCollapsible(key) || _topBarCollapsed.Contains(key))
        {
            return;
        }
        _topBarCollapsed.Add(key);
        SaveTopBarOrder();
        ApplyTopBarOrder();
        if (MoreOverlay.Visibility == Visibility.Visible)
        {
            RefreshMoreOverlay();
        }
    }

    /// <summary>从「⋯」取回：按它在全局序里保留的槽位回到原来的区与原位。</summary>
    private void RestoreTopBarKey(string key)
    {
        if (!_topBarCollapsed.Remove(key))
        {
            return;
        }
        SaveTopBarOrder();
        ApplyTopBarOrder();
        RefreshMoreOverlay();
    }

    private void ResetTopBarDragVisuals()
    {
        foreach (var cell in TopBarCellByKey().Values)
        {
            cell.Opacity = 1.0;
        }
    }

    /// <summary>路由标签与标题（顺序与 mac 壳的 AppRoute 一致）。
    /// 代理配置与运行环境改由托盘右键菜单「设置…」的弹窗承载，不再单列页面。</summary>
    private static readonly (string Tag, string Title)[] _routes =
    [
        ("token", "Token 管理"),
        ("sim", "模拟交易"),
        ("live", "实盘交易"),
        ("log", "系统日志"),
    ];

    /// <summary>
    /// 侧边栏实际展示的路由。Token 管理暂时隐藏（Token 已在模拟页就地申请、查看）；
    /// 系统日志已收进顶栏「⋯」菜单，不再占导航；仪表盘已移除。
    /// 页面与路由分发保留，后续需要时把对应 tag 从排除项去掉即可。
    /// </summary>
    private static readonly (string Tag, string Title)[] _navRoutes =
        _routes.Where(r => r.Tag != "token" && r.Tag != "log").ToArray();

    /// <summary>导航项彩色图标字形（Segoe MDL2 / Fluent），语义对齐 mac 壳 AppRoute.systemImage。</summary>
    private static string NavGlyph(string tag) => tag switch
    {
        "sim" => "\uE945",       // LightningBolt（mac: bolt.fill）
        "live" => "\uE9D2",      // AreaChart（mac: chart.line.uptrend.xyaxis）
        "log" => "\uE8A5",       // Document（mac: doc.text）
        _ => "\uE8A5",
    };

    /// <summary>导航项彩色图标配色，与 mac 壳 AppRoute.pillTint 同一组取值（按主题取色）。</summary>
    private Windows.UI.Color NavIconColor(string tag) => tag switch
    {
        "sim" => ThemeTokens.IconSim(IsDark),
        "live" => ThemeTokens.IconLive(IsDark),
        "log" => ThemeTokens.IconLog(IsDark),
        _ => ThemeTokens.IconLog(IsDark),
    };

    /// <summary>主题偏好存储键：持久化到 ShellPrefs，重启后保持</summary>
    private const string ThemePrefKey = "theme_is_dark";

    /// <summary>「毛玻璃效果」偏好存储键（与 mac 壳 Preferences.glassKey 同名）</summary>
    internal const string GlassPrefKey = "window.glassEffect.v1";

    /// <summary>当前是否深色（页面据此取色）</summary>
    public bool IsDark { get; private set; }

    /// <summary>当前是否开启毛玻璃效果：开 = Acrylic 毛玻璃底 + 半透明骨架层，
    /// 关 = 全部不透明实色（对齐 mac 壳的 Preferences.isGlassEnabled）</summary>
    public bool IsGlass { get; private set; }

    /// <summary>主题变化通知（页面订阅）</summary>
    public event Action? ThemeChanged;

    /// <summary>从偏好读取毛玻璃开关：无存档默认开启；仅显式存了关闭才关（与 mac 壳同一默认）</summary>
    internal static bool ReadGlassPreference() => ShellPrefs.Get(GlassPrefKey) is not ("0" or "false");

    public MainWindow(AppState state)
    {
        _state = state;
        InitializeComponent();

        Title = "iTrader 智能交易系统";
        // 锁死尺寸：走普通窗口（Overlapped+Restored）而非系统最大化，因为 Windows
        // 最大化窗口强制直角、DWM 圆角属性不生效。与 mac 壳 fitWindowToScreen 的
        // min=max 锁死语义一致，窗口四角才能圆润。首次铺满放在 Loaded 里（HWND 就绪）。
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.IsResizable = false;
        }
        AppWindow.Changed += OnAppWindowChanged;

        // 整窗底（DesktopAcrylic 毛玻璃 / 不透明实色）随「毛玻璃效果」开关切换，
        // 与骨架层一起在 ApplyThemeToChrome 里按 IsGlass 设置

        // 窗口装扮放到 Loaded：SetTitleBar 要求元素已在视觉树中，构造函数里 XamlRoot 尚未就绪；
        // DisplayArea.GetFromWindowId 也要 HWND 就绪才能拿到正确屏。
        RootGrid.Loaded += (_, _) =>
        {
            // 铺满当前屏工作区（非最大化）——窗口四角圆润的前提
            FillCurrentDisplay();
            var titleBar = AppWindow.TitleBar;
            titleBar.ExtendsContentIntoTitleBar = true;
            // 此 Windows App SDK 版本的 AppWindowTitleBar 没有 ButtonVisibility 属性，
            // 用 Win32 去掉标题栏样式 WS_CAPTION：系统的最小化/最大化/关闭按钮与标题
            // 一并消失（由自绘的三色药丸替代），保留边框/缩放与 SetTitleBar 的拖动区域。
            HideNativeTitleBar();
            // 清掉 WS_CAPTION 会影响非客户区，随后设置 DWM 圆角（Win11 生效、Win10 静默忽略）。
            ApplyWindowCorners(round: true);
            // 边框色一并交给 DWM：否则它按系统默认画一圈亮白描边，深色 HUD 上很扎眼。
            ApplyWindowBorderColor();
            SetTitleBar(TopBar);
            // 窗口完成铺满、去标题栏（SWP_FRAMECHANGED）与圆角裁剪后再确保置前激活：
            // 避免 Loaded 前的首次 Activate 被样式/区域重算削弱，或因引导器跨进程启动
            // 未能成为当前活动窗口。只做一次，避免后续意外重载抢用户焦点。
            if (!_initialActivationDone)
            {
                _initialActivationDone = true;
                BringToForeground();
            }
        };

        // 默认深色：仅在 ShellPrefs 无 theme_is_dark 存档（首次启动/偏好丢失）时生效；
        // 用户手动切换后按存档走，不再跟随系统外观。
        var savedTheme = ShellPrefs.Get(ThemePrefKey);
        IsDark = savedTheme is not null
            ? savedTheme is "1" or "true"
            : true;
        // 毛玻璃效果默认开启：未设置过或显式开启即为开，显式关过才关（与 mac 壳一致）
        IsGlass = ReadGlassPreference();
        BuildNav();
        SetupTopBarOrder();
        ApplyThemeToChrome();

        _state.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(AppState.UpdatePhase))
            {
                NotifyUpdatePhase(_state.UpdatePhase);
            }
            if (e.PropertyName == nameof(AppState.HasConnectedOnce))
            {
                RefreshEnvironmentOverlay();
            }
            RefreshStatus();
        };
        RefreshStatus();

        _state.EnvironmentChanged += RefreshEnvironmentOverlay;
        RefreshEnvironmentOverlay();
        StartTradingHoursTimer();

        // 完整更新装好后，updater 已拉起新壳：旧壳自行退出，不再向后端发 quit
        // （此时后端已由 updater 重启，旧壳的连接早已断开）
        _state.ExitRequested += ExitShellSilently;

        // 初始页面：恢复上次打开的页面（存档无效或为隐藏路由时回退模拟页）
        NavigateTo(LastRouteTag());

        // 系统托盘：左键唤窗，右键菜单只有「退出」（设置已收进顶栏「⋯」）
        _tray = new TrayIcon(
            onShow: Restore,
            onQuit: ExitApp);
        // 启动恢复应用图标：在 Add 之前设好托盘图标，避免先闪一下系统默认图标
        ApplyAppIcon(AppIconCatalog.CurrentId());
        _tray.Add();

        Closed += (_, _) =>
        {
            _tray.Dispose();
            if (Application.Current is App app)
            {
                app.OnExiting();
            }
        };
    }

    /// <summary>
    /// 应用图标切换：任务栏/标题栏/Alt-Tab（AppWindow.SetIcon，白底圆角方块）+
    /// 托盘（NIM_MODIFY，透明底彩色图标，不加白底）。
    /// 由启动恢复与设置页选中时调用；偏好由调用方（AppIconCatalog.Select）落盘。
    /// </summary>
    public void ApplyAppIcon(string id)
    {
        var ico = AppIconCatalog.IcoPath(id);
        var trayIco = AppIconCatalog.TrayIcoPath(id);
        if (!File.Exists(ico))
        {
            return;
        }
        try
        {
            // unpackaged 下不走 ms-appx，直接给绝对路径（官方文档支持）。
            // 托盘保持透明底原样（与 mac 菜单栏同口径），用单独的 <id>-tray.ico；缺失时退回主图标。
            AppWindow.SetIcon(ico);
            _tray.SetIcon(File.Exists(trayIco) ? trayIco : ico);
        }
        catch (Exception ex)
        {
            // 图标是纯外观，切换失败（文件占用/系统缓存）不该打断界面；
            // 但要留痕，避免问题被静默掩盖（下一次启动会按偏好重试）
            try
            {
                var log = System.IO.Path.Combine(AppPaths.DataRoot, "data", "logs", "shell-crash.log");
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(log)!);
                File.AppendAllText(log, $"[{DateTime.Now:O}] 应用图标切换失败 ({id}): {ex.Message}\n");
            }
            catch
            {
                // 日志写不进去也不能打断界面，e 已被捕获
            }
        }
    }

    /// <summary>把窗口唤回前台（托盘左键 / 设置弹窗前调用）。
    /// 尺寸锁死态下窗口本身始终铺满，从最小化唤回只需 Restore 解除最小化，
    /// 不需要（也不能）再 Maximize——最大化会丢掉圆角。</summary>
    public void Restore()
    {
        if (AppWindow.Presenter is OverlappedPresenter presenter
            && presenter.State == OverlappedPresenterState.Minimized)
        {
            presenter.Restore();
        }
        BringToForeground();
    }

    /// <summary>将主窗口置为当前前台活动窗口（同步 WinUI 激活态与 Win32 前台置顶）。</summary>
    private void BringToForeground()
    {
        Activate();
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        WindowActivation.BringToFront(hwnd);
    }

    /// <summary>窗口状态/尺寸变更回调：普通窗口铺满工作区，用户拖边/双击已被 IsResizable=false
    /// 锁死。这里只处理"窗口被拖到另一块屏"——按当前所在屏的 WorkArea 重新铺满，
    /// 对应 mac 壳的 screenParametersChanged。全屏切换 / 主动重铺期间靠标志挡掉，避免递归；
    /// 最小化不处理（否则托盘最小化会被强行取消）。</summary>
    private void OnAppWindowChanged(AppWindow sender, AppWindowChangedEventArgs args)
    {
        if (_switchingPresenter || _reflowing
            || AppWindow.Presenter is not OverlappedPresenter presenter
            || presenter.State != OverlappedPresenterState.Restored)
        {
            return;
        }
        // 只在"窗口尺寸或位置偏离当前屏工作区"时重铺：跨屏拖动后位置/尺寸落到旧屏的值，
        // 需要重铺；铺满自身触发的 Changed 已贴合 WorkArea，跳过，避免来回重铺循环。
        var display = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest);
        if (display is null)
        {
            return;
        }
        var work = display.WorkArea;
        var size = AppWindow.Size;
        var pos = AppWindow.Position;
        if (size.Width == work.Width && size.Height == work.Height
            && pos.X == work.X && pos.Y == work.Y)
        {
            return;
        }
        FillCurrentDisplay();
    }

    /// <summary>把窗口铺满当前所在屏的工作区（非最大化，DWM 圆角才生效）。
    /// 用带 DisplayArea 的重载：WorkArea 相对该屏，单参重载在多屏下会落到错误屏。</summary>
    private void FillCurrentDisplay()
    {
        var display = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest);
        if (display is null)
        {
            return;
        }
        _reflowing = true;
        try
        {
            AppWindow.MoveAndResize(display.WorkArea, display);
            // 圆角区域按窗口物理像素尺寸生成，铺满后必须重设一次
            ApplyWindowRounding(round: true);
        }
        finally
        {
            _reflowing = false;
        }
    }

    // -------- 导航 --------

    /// <summary>
    /// 顶栏中区导航项（原侧栏移入）。
    ///
    /// 不用 NavigationView：它的面板宽度是固定值（OpenPaneLength），且选中态由
    /// 主题资源控制、是系统灰底。这里用 Button + 纯边框模板手写（见 App.xaml 的
    /// SidebarNavItemStyle），横向排在顶栏中列、互斥选中；选中态与悬停同一套
    /// 淡底，选中以半粗字重区分。保留 Button 是为了键盘焦点与激活。
    /// </summary>
    private void BuildNav()
    {
        for (var i = 0; i < _navRoutes.Length; i++)
        {
            var (tag, title) = _navRoutes[i];
            var label = new TextBlock
            {
                Text = title,
                FontSize = 12,
                VerticalAlignment = VerticalAlignment.Center,
            };
            // 彩色图标：字形与 mac 壳 AppRoute.systemImage 对应的页面语义一致
            var icon = new FontIcon
            {
                Glyph = NavGlyph(tag),
                FontSize = 12,
                Foreground = new SolidColorBrush(NavIconColor(tag)),
                VerticalAlignment = VerticalAlignment.Center,
            };

            var item = new Button
            {
                Tag = tag,
                // 图标+文字一行，间距同 mac 壳 NavPill 的 6
                Content = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 6,
                    Children = { icon, label },
                },
            };
            if (Application.Current.Resources.TryGetValue("SidebarNavItemStyle", out var style))
            {
                item.Style = (Style)style;
            }
            item.PointerEntered += (_, _) => SetNavHover(tag, true);
            item.PointerExited += (_, _) => SetNavHover(tag, false);
            item.Click += (_, _) =>
            {
                // 系统日志改为弹窗，主页面区只在模拟 / 实盘之间切换
                if (tag is "log")
                {
                    ShowTopBarDialog(tag);
                }
                else
                {
                    NavigateTo(tag);
                }
            };

            _navItems.Add(item);
            _navLabels.Add(label);
            _navIcons.Add(icon);
            NavCenter.Children.Add(item);
        }
    }

    private void SetNavHover(string tag, bool hovering)
    {
        if (hovering)
        {
            _hoveredTags.Add(tag);
        }
        else
        {
            _hoveredTags.Remove(tag);
        }
        ApplyNavItemState(tag);
    }

    /// <summary>
    /// 按当前路由与悬停状态刷新导航项配色。
    ///
    /// 外观对齐 mac 壳的 NavPill：选中与悬停同一套淡底（SidebarHover 底 + Dim 描边），
    /// 未选中为透明底；字重统一常规，选中只靠底色区分。
    /// </summary>
    private void ApplyNavItemState(string tag)
    {
        var index = Array.FindIndex(_navRoutes, r => r.Tag == tag);
        if (index < 0)
        {
            return;
        }

        var palette = ThemeTokens.For(IsDark);
        var selected = tag == _currentTag;
        var hovering = _hoveredTags.Contains(tag);
        _navLabels[index].Foreground = new SolidColorBrush(palette.Dim);
        _navLabels[index].FontWeight = Microsoft.UI.Text.FontWeights.Normal;
        // 对齐 mac NavPill：选中与 hover 同一套淡底（foreground 6%），无描边
        _navItems[index].Background = selected || hovering
            ? TopBarHoverBrush(IsDark)
            : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        // 图标色分深浅两档：切主题时随导航项一起重刷
        _navIcons[index].Foreground = new SolidColorBrush(NavIconColor(tag));
    }

    /// <summary>供页面内按钮切换导航（保留的公开入口，当前无调用方）。</summary>
    public void NavigateToTag(string tag) => NavigateTo(tag);

    /// <summary>某个元素是否属于顶栏导航按钮（模拟 / 实盘等）：页面「点窗外收起」要忽略它——
    /// 点导航是切页，浮层状态要保留（切走再切回弹窗还在），不能先被点外收起关掉。</summary>
    public bool IsNavItemSource(object? source)
    {
        while (source is DependencyObject element)
        {
            if (_navItems.Contains(element)) return true;
            source = VisualTreeHelper.GetParent(element);
        }
        return false;
    }

    /// <summary>持久化键：上次打开的页面，重启后恢复（与 mac 壳同键名）</summary>
    private const string LastRouteKey = "ui_last_route";

    /// <summary>读上次打开的主页面；系统日志已改为弹窗，存档命中也回退模拟页</summary>
    private static string LastRouteTag()
    {
        var saved = ShellPrefs.Get(LastRouteKey);
        return saved is "sim" or "live" ? saved : "sim";
    }

    private void NavigateTo(string tag)
    {
        var pageType = tag switch
        {
            "token" => typeof(TokenManagePage),
            "log" => typeof(TradingLogPage),
            "sim" => typeof(SimulationPage),
            // 实盘页复用模拟页同一套行情主体（K 线 + 入口弹窗），按导航 tag=live 走实盘模式
            "live" => typeof(SimulationPage),
            _ => typeof(SimulationPage),
        };

        // sim/live 进入时预取品种与策略（与 mac 壳一致）
        if (tag is "sim" or "live")
        {
            _state.FetchSymbols();
            _state.FetchStrategies();
        }

        _currentTag = tag;
        // 记住打开的页面，重启后恢复
        ShellPrefs.Set(LastRouteKey, tag);
        foreach (var (routeTag, _) in _navRoutes)
        {
            ApplyNavItemState(routeTag);
        }

        ContentFrame.Navigate(pageType, new PageContext(_state, tag, this));

        // 状态栏左区显示当前页面名，切页后立即更新
        RefreshStatusBar();
    }

    // -------- 系统日志弹窗 --------

    /// <summary>
    /// 顶栏「系统日志」入口：页面本体放进覆盖整窗的弹窗里，
    /// 原 Page 仍走 OnNavigatedTo 订阅状态/主题，因此弹窗开着时数据实时刷新。
    /// 点标题栏关闭或遮罩空白处即关闭；不与主导航的选中态互相干扰。
    /// </summary>
    private void ShowTopBarDialog(string tag)
    {
        var (title, pageType) = tag switch
        {
            "log" => ("系统日志", typeof(TradingLogPage)),
            _ => ("", (Type?)null),
        };
        if (pageType is null) return;

        // 关闭时先把旧 Page 卸掉，确保它从 AppState 退订，避免隐藏后仍在后台刷新
        TopBarDialogFrame.Navigate(typeof(Page));
        TopBarDialogTitle.Text = title;
        TopBarDialogOverlay.Visibility = Visibility.Visible;
        TopBarDialogFrame.Navigate(pageType, new PageContext(_state, tag, this));
        ApplyTopBarDialogTheme();
    }

    private void CloseTopBarDialog()
    {
        TopBarDialogFrame.Navigate(typeof(Page));
        TopBarDialogOverlay.Visibility = Visibility.Collapsed;
    }

    private void OnTopBarDialogCloseClick(object sender, RoutedEventArgs e) => CloseTopBarDialog();

    /// <summary>点卡片外的遮罩即关闭；卡片内的指针事件不会冒泡到遮罩本体。</summary>
    private void OnTopBarDialogOverlayPointerPressed(object sender,
        Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (ReferenceEquals(e.OriginalSource, TopBarDialogOverlay))
        {
            CloseTopBarDialog();
        }
    }

    /// <summary>弹窗容器配色：卡片底用画布色、描边用发丝线，关闭按钮沿用顶栏按钮态。</summary>
    private void ApplyTopBarDialogTheme()
    {
        var palette = ThemeTokens.For(IsDark);
        TopBarDialogCard.Background = new SolidColorBrush(palette.Canvas);
        TopBarDialogCard.BorderBrush = new SolidColorBrush(palette.Hairline);
        TopBarDialogTitle.Foreground = new SolidColorBrush(palette.Ink);
        TopBarDialogDivider.Fill = new SolidColorBrush(palette.Hairline);
        TopBarDialogCloseButton.Foreground = new SolidColorBrush(palette.Dim);
        TopBarDialogCloseButton.BorderBrush = new SolidColorBrush(palette.Hairline);
        TopBarDialogCloseButton.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    // -------- 顶部操作栏 --------

    /// <summary>
    /// 胶囊宽度变化时重算进度填充：文案随阶段变化会让胶囊变宽，
    /// 而进度是按胶囊实际宽度换算的百分比。
    /// 进度用 RenderTransform 表达、与胶囊尺寸解耦，这里不必（也不能）回写 Width。
    /// </summary>
    private void OnAutoTradePillSizeChanged(object sender, SizeChangedEventArgs e)
    {
        ApplyAutoTradeProgress(_state.StartChecking ? _state.StartProgressPct : -1);
    }

    /// <summary>
    /// 版本胶囊宽度变化时重算进度填充：文案随阶段变化（如「取消 37%」）
    /// 会让胶囊变宽，而填充是按胶囊实际宽度换算的百分比。
    /// 同自动交易胶囊，进度走 RenderTransform，不回写 Width。
    /// </summary>
    private void OnVersionPillSizeChanged(object sender, SizeChangedEventArgs e)
    {
        ApplyVersionProgress(UpdateTarget());
    }

    /// <summary>
    /// 用 RenderTransform 的 ScaleX 表达启动进度：0~1 对应 0~100%。
    /// RenderTransform 不参与 measure/arrange，所以进度变化不会反过来改变胶囊宽度，
    /// 从根本上避开「子元素尺寸撑大父级 → SizeChanged 再改子元素」的布局循环。
    /// pct &lt; 0 表示不显示（停止或未开始）。
    /// </summary>
    private void ApplyAutoTradeProgress(int pct)
    {
        if (pct < 0)
        {
            AutoTradeProgress.Visibility = Visibility.Collapsed;
            return;
        }

        var clamped = Math.Clamp(pct, 0, 100);
        if (AutoTradeProgress.RenderTransform is ScaleTransform scale)
        {
            scale.ScaleX = clamped / 100.0;
        }
        // 未走满时压低不透明度保证文字可读，走满转实色与「开」态衔接
        AutoTradeProgress.Opacity = clamped >= 100 ? 1.0 : 0.55;
        AutoTradeProgress.Visibility = Visibility.Visible;
    }

    /// <summary>
    /// 更新流程的目标进度（0~100）。后端只在 downloading 推真实 pct（0~85），
    /// 这里把各阶段映射到整条流程的份额，让填充从点击那一刻就起步：
    /// 检查 5% → 下载 8%~80% → 安装完成 100%。null 表示当前没有进行中的更新。
    /// </summary>
    private double? UpdateTarget()
    {
        var phase = _state.UpdatePhase;
        switch (phase)
        {
            case UpdatePhase.Checking:
                return 5;
            case UpdatePhase.Downloading:
                var pct = _state.UpdateProgress >= 0 ? _state.UpdateProgress : 0;
                return 8 + pct / 85.0 * 72;
            case UpdatePhase.Ready:
                // 进入安装即视为即将完成：安装很快且随后立刻重启新壳，
                // 直接推到 100 让进度条走满，避免停在 96% 就被新壳替换。
                return 100;
            default:
                return null;
        }
    }

    /// <summary>
    /// 用 RenderTransform 的 ScaleX 表达更新进度，机制同 <see cref="ApplyAutoTradeProgress"/>。
    /// 目标值来自 <see cref="UpdateTarget"/>（null 表示当前没有进行中的更新）；ScaleX
    /// 变化交给 WinUI 的 DoubleAnimation 缓动，视觉上连续移动，不用逐帧定时器空转。
    /// 不透明度恒为 0.55（XAML 里固定）：版本胶囊的文字不转白，走满转实色会让末段文字糊掉。
    /// </summary>
    private void ApplyVersionProgress(double? pct)
    {
        if (pct is null)
        {
            VersionProgressFill.Visibility = Visibility.Collapsed;
            return;
        }

        var clamped = Math.Clamp(pct.Value, 0, 100);
        if (VersionProgressFill.RenderTransform is ScaleTransform scale)
        {
            // WinUI 3 用 Storyboard 驱动依赖属性动画（没有 WPF 的 BeginAnimation）
            var anim = new DoubleAnimation
            {
                To = clamped / 100.0,
                Duration = TimeSpan.FromMilliseconds(500),
                EasingFunction = new CubicEase { EasingMode = EasingMode.EaseInOut },
            };
            Storyboard.SetTarget(anim, scale);
            Storyboard.SetTargetProperty(anim, "ScaleX");
            var storyboard = new Storyboard();
            storyboard.Children.Add(anim);
            storyboard.Begin();
        }
        VersionProgressFill.Visibility = Visibility.Visible;
    }

    /// <summary>
    /// 自动交易胶囊点击：按当前状态切换（开→关、关→开）。
    /// 未连接或启动检查进行中不响应，与 mac 壳的 disabled 判断一致。
    /// </summary>
    private void OnAutoTradeClick(object sender, RoutedEventArgs e)
    {
        if (_state.ConnState != ConnState.Connected || _state.StartChecking)
        {
            return;
        }
        _state.ToggleTrading(!_state.EngineStatus.TradingActive);
    }

    private void OnThemeToggleClick(object sender, RoutedEventArgs e)
    {
        IsDark = !IsDark;
        ShellPrefs.Set(ThemePrefKey, IsDark ? "1" : "0");
        ApplyThemeToChrome();
        ThemeChanged?.Invoke();
    }

    /// <summary>「毛玻璃效果」开关变更（设置 → 外观）：重读偏好并重铺整窗底与骨架层。
    /// 由设置弹窗经 App 转交，即时生效；不触发 ThemeChanged——页面配色不随此开关变。</summary>
    public void ApplyGlassEffect()
    {
        IsGlass = ReadGlassPreference();
        ApplyThemeToChrome();
    }

    /// <summary>顶栏药丸 hover 淡底：对齐 mac 的 foreground.opacity(0.06)——
    /// 用前景色 6% 透明度叠在 HUD 顶栏底色上，无描边（胶囊形态靠圆角+固定高）。</summary>
    private static SolidColorBrush TopBarHoverBrush(bool isDark) =>
        new(WithAlpha(ThemeTokens.For(isDark).Ink, 15));

    /// <summary>常见问题胶囊悬停：与服务器/版本胶囊同一套淡底反馈</summary>
    private void OnFaqPillPointerEntered(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        FaqPill.Background = TopBarHoverBrush(IsDark);
    }

    private void OnFaqPillPointerExited(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        FaqPill.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    /// <summary>
    /// 常见问题胶囊点击：切换锚定浮层（问题清单 + 答案详情），无标题栏/关闭按钮，
    /// 宽高按内容自适应；点浮层外空白或再点胶囊收起。与 mac 壳 FaqPopupOverlay 同口径。
    /// </summary>
    private void OnFaqClick(object sender, RoutedEventArgs e)
    {
        if (FaqOverlay.Visibility == Visibility.Visible)
        {
            HideFaqPopup();
            return;
        }
        ShowFaqPopup();
    }

    private void OnFaqScrimTapped(object sender,
        Microsoft.UI.Xaml.Input.TappedRoutedEventArgs e) => HideFaqPopup();

    private void ShowFaqPopup()
    {
        var palette = ThemeTokens.For(IsDark);
        // 宽按最长问题行贴合内容；高度由内容自然撑开（列表超 MaxListHeight 后表内滚动）
        FaqCard.Width = FaqDialog.CardWidth() + FaqDialog.CardPadding * 2;
        FaqCard.Padding = new Thickness(FaqDialog.CardPadding);
        FaqCard.Background = new SolidColorBrush(palette.Card);
        FaqCard.BorderBrush = new SolidColorBrush(palette.Hairline);
        FaqDialog.Render(FaqBody, palette, IsDark, RootGrid.XamlRoot);
        FaqOverlay.Visibility = Visibility.Visible;
        PositionFaqPopup();
    }

    private void HideFaqPopup() => FaqOverlay.Visibility = Visibility.Collapsed;

    /// <summary>
    /// 浮层定位：锚定「常见问题」胶囊下方 8pt，水平按按钮所在半区决定展开方向（左半区向右展开、右半区向左展开）并钳回视口；
    /// 列表高度上限 = 卡片下方剩余空间与 MaxListHeight 的较小值。
    /// </summary>
    private void PositionFaqPopup()
    {
        const double gap = 8;
        const double margin = 16;
        var transform = FaqPill.TransformToVisual(FaqOverlay);
        var button = transform.TransformBounds(
            new Windows.Foundation.Rect(0, 0, FaqPill.ActualWidth, FaqPill.ActualHeight));
        var hostSize = FaqOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            FaqOverlay.ActualWidth, FaqOverlay.ActualHeight);
        var cardWidth = FaqCard.Width;
        var left = PopupAnchorLayout.Left(button, cardWidth, hostSize.Width, margin);

        var top = button.Bottom + gap;
        var available = Math.Max(200, hostSize.Height - top - margin - FaqDialog.CardPadding * 2);
        FaqScroll.MaxHeight = Math.Min(FaqDialog.MaxListHeight, available);
        FaqCard.Margin = new Thickness(left, top, 0, 0);
        FaqScrim.Margin = new Thickness(0, top, 0, 0);
    }

    /// <summary>服务器胶囊悬停：淡底浮现，暗示整颗可点（同 mac 壳的胶囊悬停）</summary>
    private void OnServerPillPointerEntered(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        ServerPill.Background = TopBarHoverBrush(IsDark);
    }

    private void OnServerPillPointerExited(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        ServerPill.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    /// <summary>版本胶囊悬停：与服务器胶囊同一套反馈（淡底），暗示整颗可点</summary>
    private void OnVersionPillPointerEntered(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        VersionButton.Background = TopBarHoverBrush(IsDark);
    }

    private void OnVersionPillPointerExited(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        VersionButton.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    /// <summary>
    /// 自动交易胶囊悬停：与版本胶囊同一套反馈（淡底）。
    /// 胶囊本身没有常驻底色（取消选中态后开/关只靠图标与文字颜色区分）。
    /// 禁用态不改色，避免看起来像可点。
    /// </summary>
    private void OnAutoTradePillPointerEntered(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (!AutoTradePill.IsEnabled)
        {
            return;
        }
        AutoTradePill.Background = TopBarHoverBrush(IsDark);
    }

    private void OnAutoTradePillPointerExited(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        AutoTradePill.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    /// <summary>
    /// 顶栏普通按钮（深浅色 / 刷新 / 退出）悬停：与 mac 的 BarPill 同一套淡底反馈
    /// （foreground 6% 透明，无描边）。顶栏是 Chrome 底色，Canvas 与它几乎同色，
    /// 拿 Canvas 做悬停底等于没有反馈。
    /// </summary>
    private void OnTopBarButtonPointerEntered(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (sender is Button button)
        {
            _hoveredTopBarButtons.Add(button);
            ApplyTopBarButtonState(button);
        }
    }

    private void OnTopBarButtonPointerExited(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        if (sender is Button button)
        {
            _hoveredTopBarButtons.Remove(button);
            ApplyTopBarButtonState(button);
        }
    }

    private void ApplyTopBarButtonState(Button button)
    {
        // 浮层展开时「⋯」保持淡底，与 mac MoreMenuPill 的 isPresented 表现一致
        var hovering = _hoveredTopBarButtons.Contains(button)
            || (button == MoreButton && MoreOverlay.Visibility == Visibility.Visible);
        button.Background = hovering
            ? TopBarHoverBrush(IsDark)
            : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        // 无描边：胶囊观感靠固定高 32 + 圆角 16，常态与 hover 都不画边
    }

    /// <summary>
    /// 服务器状态胶囊点击：弹出服务器信息（地址、连通性、探测方式、失败原因）。
    /// 连通性读后端心跳（每 10 秒探测 /api/health 后推送），不额外发请求；
    /// 改地址走地址行尾部的「编辑」（同 mac 壳）。代理只作用于天勤连接，留在设置页。
    /// </summary>
    private async void OnServerInfoClick(object sender, RoutedEventArgs e)
    {
        if (RootGrid.XamlRoot is null)
        {
            return;
        }

        var palette = ThemeTokens.For(IsDark);
        var online = _state.EngineStatus.ServerOnline;
        var statusColor = online ? ThemeTokens.StatusGreen : ThemeTokens.StatusRed;
        var serverUrl = _state.Config.ServerUrl.Trim();
        // 后端还没探过时 server_error 为空串，此时只能说「尚未探测到结果」
        var serverError = _state.EngineStatus.ServerError;
        var failureReason = serverError.Length == 0 ? "尚未探测到结果" : serverError;

        var rows = new StackPanel();
        ContentDialog? dialog = null;
        var editRequested = false;

        // 一行「标签 + 取值」：标签定宽对齐，地址等长文本允许选中复制。
        // trailing 用于地址行的「编辑」入口，排在取值右侧。
        void AddRow(string label, string value, Windows.UI.Color valueColor, bool selectable = false, FrameworkElement? trailing = null)
        {
            var row = new Grid { Margin = new Thickness(0, 6, 0, 6) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(84) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            row.Children.Add(new TextBlock
            {
                Text = label,
                FontSize = 12,
                Foreground = new SolidColorBrush(palette.Dim),
                VerticalAlignment = VerticalAlignment.Top,
            });
            var valueText = new TextBlock
            {
                Text = value,
                FontSize = 12,
                Foreground = new SolidColorBrush(valueColor),
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = selectable,
            };

            if (trailing is null)
            {
                Grid.SetColumn(valueText, 1);
                row.Children.Add(valueText);
            }
            else
            {
                // 地址与「编辑 / 测试连接」顺序排、整体靠左（同 mac 壳：按钮紧跟地址之后）。
                // 水平 StackPanel 按无限宽测量，换行必须靠 MaxWidth 兜住，
                // 否则超长地址会把弹窗横向撑开。230 给两个按钮留出空间不撑爆 ContentDialog 宽度上限。
                valueText.MaxWidth = 230;
                var valueRow = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 10,
                    HorizontalAlignment = HorizontalAlignment.Left,
                };
                valueRow.Children.Add(valueText);
                valueRow.Children.Add(trailing);
                Grid.SetColumn(valueRow, 1);
                row.Children.Add(valueRow);
            }
            rows.Children.Add(row);
        }

        // 地址行尾部的「编辑」：描边胶囊，与模拟页各步骤的入口胶囊同一形态。
        // 二级对话框不能在 ContentDialog 打开期间叠加，所以先收起本弹窗，
        // 等 ShowAsync 返回后再打开编辑器
        var editButton = new Button
        {
            Content = "编辑",
            FontSize = 12,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = new SolidColorBrush(palette.Primary),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderBrush = new SolidColorBrush(palette.Hairline),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(14, 0, 14, 0),
            MinWidth = 0,
            MinHeight = 0,
            Height = 30,
            CornerRadius = new CornerRadius(15),
            VerticalAlignment = VerticalAlignment.Top,
        };
        editButton.Click += (_, _) =>
        {
            editRequested = true;
            dialog?.Hide();
        };

        // 测试连接结果就地显示（ContentDialog 打开期间不能再叠一个 ContentDialog）
        var testResult = new TextBlock
        {
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Visibility = Visibility.Collapsed,
            Margin = new Thickness(0, 8, 0, 0),
        };
        // 地址行尾部的「测试连接」（原快速开始第 4 步按钮）：测试当前配置的服务器地址
        var testButton = new Button
        {
            Content = "测试连接",
            FontSize = 12,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = new SolidColorBrush(palette.Primary),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderBrush = new SolidColorBrush(palette.Hairline),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(14, 0, 14, 0),
            MinWidth = 0,
            MinHeight = 0,
            Height = 30,
            CornerRadius = new CornerRadius(15),
            VerticalAlignment = VerticalAlignment.Top,
        };
        testButton.Click += async (_, _) =>
        {
            if (serverUrl.Length == 0)
            {
                testResult.Text = "服务器地址不能为空";
                testResult.Foreground = new SolidColorBrush(palette.Danger);
                testResult.Visibility = Visibility.Visible;
                return;
            }
            testButton.IsEnabled = false;
            testButton.Content = "测试中...";
            testResult.Visibility = Visibility.Collapsed;
            var message = await _state.TestServerAsync(serverUrl);
            testButton.Content = "测试连接";
            testButton.IsEnabled = true;
            testResult.Text = message;
            testResult.Foreground = new SolidColorBrush(
                message.StartsWith("连接失败", StringComparison.Ordinal) ? palette.Danger : ThemeTokens.StatusGreen);
            testResult.Visibility = Visibility.Visible;
        };

        var addrTrailing = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
        };
        addrTrailing.Children.Add(editButton);
        addrTrailing.Children.Add(testButton);

        AddRow("服务器类型", "策略信号服务器", palette.Ink);
        AddRow(
            "服务器地址",
            serverUrl.Length == 0 ? "未配置" : serverUrl,
            serverUrl.Length == 0 ? palette.Warning : palette.Ink,
            selectable: true,
            trailing: addrTrailing);
        AddRow("连接状态", online ? "正常" : "不可达", statusColor);
        // 失败原因单独成行并允许选中复制，方便用户排查或发给运维
        if (!online)
        {
            AddRow("失败原因", failureReason, palette.Danger, selectable: true);
        }
        AddRow("探测方式", "每 10 秒请求 /api/health", palette.Ink);

        var content = new StackPanel { Spacing = 0 };

        // 标题行：只有标题文字，右侧是关闭按钮（状态已在「连接状态」行体现）
        var headerText = new TextBlock
        {
            Text = "服务器信息",
            FontSize = 16,
            FontWeight = Microsoft.UI.Text.FontWeights.Normal,
            Foreground = new SolidColorBrush(palette.Ink),
            VerticalAlignment = VerticalAlignment.Center,
        };

        // 与 Token 申请记录等弹窗一致：标题行右侧用文字「关闭」，底部不留按钮行
        var closeButton = new Button
        {
            Content = "关闭",
            FontSize = 12,
            MinHeight = 32,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(8),
            VerticalAlignment = VerticalAlignment.Center,
        };
        closeButton.Click += (_, _) => dialog?.Hide();

        var header = new Grid { Margin = new Thickness(0, 0, 0, 14) };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(headerText);
        Grid.SetColumn(closeButton, 1);
        header.Children.Add(closeButton);

        content.Children.Add(header);
        content.Children.Add(rows);
        content.Children.Add(testResult);

        content.Children.Add(new TextBlock
        {
            Text = "客户端从该服务器获取交易品种、交易策略与交易信号。",
            FontSize = 12,
            Foreground = new SolidColorBrush(palette.Dim),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 10, 0, 0),
        });
        // 原快速开始第 4 步问号里的说明：随服务器信息弹窗展示
        content.Children.Add(new TextBlock
        {
            Text = "这是 iTrader 智能交易服务器的地址，需与服务器部署地址一致，输入完成（回车或点到别处）即时保存生效。",
            FontSize = 12,
            Foreground = new SolidColorBrush(palette.Dim),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 4, 0, 0),
        });

        dialog = new ContentDialog
        {
            XamlRoot = RootGrid.XamlRoot,
            // 弹窗在独立的 popup 根下，不继承窗口根的主题，需要单独指定，
            // 否则深色模式下标签文字与背景会用浅色模板
            RequestedTheme = IsDark ? ElementTheme.Dark : ElementTheme.Light,
            Content = content,
        };
        // 底部按钮行已移除，关闭只走右上角的叉（同 Token 记录 / 下载快期两个弹窗）
        await dialog.ShowAsync();
        if (editRequested)
        {
            // 上一个 ContentDialog 的关闭动画还没走完时再 ShowAsync 会抛
            // 「同一时间只能打开一个 ContentDialog」，等一帧以上再开编辑器
            await Task.Delay(150);
            await ShowServerEditorAsync();
        }
    }

    /// <summary>
    /// 「编辑服务器」二级对话框：改地址 + 测试连接。
    /// 输入完成（回车或失焦）即保存。
    /// </summary>
    private async Task ShowServerEditorAsync()
    {
        if (RootGrid.XamlRoot is null)
        {
            return;
        }

        var palette = ThemeTokens.For(IsDark);

        var serverBox = new TextBox
        {
            Text = _state.Config.ServerUrl,
            FontSize = 12,
            PlaceholderText = "https://itrader.redboil.us.ci",
            VerticalAlignment = VerticalAlignment.Center,
        };
        var savedUrl = _state.Config.ServerUrl.Trim();

        // 输入完成（回车或失焦）即保存；空值视为放弃修改，回退到仍在生效的地址
        void SaveUrl()
        {
            var url = serverBox.Text.Trim();
            if (url.Length == 0)
            {
                serverBox.Text = savedUrl;
                return;
            }
            if (serverBox.Text != url)
            {
                serverBox.Text = url;
            }
            if (url == savedUrl)
            {
                return;
            }
            // 只提交服务器地址，代理沿用设置页里的现有值（后端按未提供字段保留）
            savedUrl = url;
            _state.SaveConfig(url, null);
        }

        serverBox.LostFocus += (_, _) => SaveUrl();

        // 测试结果就地显示在地址下方：ContentDialog 打开期间不能再叠一个 ContentDialog
        var testResult = new TextBlock
        {
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Visibility = Visibility.Collapsed,
            Margin = new Thickness(0, 6, 0, 0),
        };

        var testButton = new Button
        {
            Content = "测试连接",
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(8, 0, 0, 0),
        };
        testButton.Click += async (_, _) =>
        {
            var url = serverBox.Text.Trim();
            if (url.Length == 0)
            {
                testResult.Text = "服务器地址不能为空";
                testResult.Foreground = new SolidColorBrush(palette.Danger);
                testResult.Visibility = Visibility.Visible;
                return;
            }
            testButton.IsEnabled = false;
            testButton.Content = "测试中...";
            testResult.Visibility = Visibility.Collapsed;
            var message = await _state.TestServerAsync(url);
            testButton.Content = "测试连接";
            testButton.IsEnabled = true;
            testResult.Text = message;
            testResult.Foreground = new SolidColorBrush(
                message.StartsWith("连接失败", StringComparison.Ordinal) ? palette.Danger : ThemeTokens.StatusGreen);
            testResult.Visibility = Visibility.Visible;
        };

        var inputRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 0 };
        inputRow.Children.Add(serverBox);
        inputRow.Children.Add(testButton);

        var content = new StackPanel { Spacing = 0 };
        content.Children.Add(inputRow);
        content.Children.Add(testResult);
        content.Children.Add(new TextBlock
        {
            Text = "这是 iTrader 智能交易服务器的地址，需与服务器部署地址一致。输入完成（回车或点到别处）即时保存生效。",
            FontSize = 12,
            Foreground = new SolidColorBrush(palette.Dim),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 8, 0, 0),
        });

        var dialog = new ContentDialog
        {
            XamlRoot = RootGrid.XamlRoot,
            RequestedTheme = IsDark ? ElementTheme.Dark : ElementTheme.Light,
            Title = "编辑服务器",
            Content = content,
            CloseButtonText = "好",
            DefaultButton = ContentDialogButton.Close,
        };
        await dialog.ShowAsync();
        // 关闭（点「好」或按 Esc）即视为输入完成：把没失焦的改动一并保存
        SaveUrl();
    }

    private bool _autoTradeHelpHovering;

    /// <summary>问号是胶囊（Button）内部的元素：按下事件不拦，冒泡到 Button 会连带切换交易。</summary>
    private void OnAutoTradeHelpPointerPressed(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        e.Handled = true;
    }

    /// <summary>自动交易开关旁的问号：说明开关控制什么、启动检查项、关闭是否平仓。
    /// 文案与后端 _preflight_start_checks 的实际检查项逐条对应，改预检时同步这里。</summary>
    private async void OnAutoTradeHelpTapped(object sender, Microsoft.UI.Xaml.Input.TappedRoutedEventArgs e)
    {
        e.Handled = true;
        await ShowHelpAsync("自动交易",
            "开启后客户端接收服务器推送的交易信号并自动下单。\n\n"
            + "开启前会先做启动检查：服务器连通、每个启用账户的品种与策略已选、账户凭据齐全（实盘还需期货公司、资金账号与交易密码）、"
            + "本地 Token 已领取、天勤账户握手通过。任一项不通过会列出全部问题并拒绝启动。\n\n"
            + "关闭只停止接收信号与下单，已持有的仓位不会被自动平仓。运行中修改账户配置需先关闭再重新开启才生效。");
    }

    private void OnAutoTradeHelpPointerEntered(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        _autoTradeHelpHovering = true;
        ApplyAutoTradeHelpStyle();
    }

    private void OnAutoTradeHelpPointerExited(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        _autoTradeHelpHovering = false;
        ApplyAutoTradeHelpStyle();
    }

    private void ApplyAutoTradeHelpStyle()
    {
        var palette = ThemeTokens.For(IsDark);
        // 胶囊不再有选中态底色，问号也回到常规配色：不再有「开态转白」分支
        AutoTradeHelpIcon.Foreground = new SolidColorBrush(
            _autoTradeHelpHovering ? palette.PrimaryHover : palette.Primary);
        AutoTradeHelpRing.BorderBrush = new SolidColorBrush(
            _autoTradeHelpHovering ? palette.Primary : palette.Hairline);
        AutoTradeHelpRing.Background = new SolidColorBrush(
            _autoTradeHelpHovering
                ? Windows.UI.Color.FromArgb((byte)(IsDark ? 55 : 30), palette.Primary.R, palette.Primary.G, palette.Primary.B)
                : Microsoft.UI.Colors.Transparent);
    }

    private async Task ShowHelpAsync(string title, string message)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = RootGrid.XamlRoot,
            Title = title,
            Content = new TextBlock
            {
                Text = message,
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true,
                LineHeight = 24,
                LineStackingStrategy = LineStackingStrategy.MaxHeight,
            },
            CloseButtonText = "好",
        };
        await dialog.ShowAsync();
    }

    /// <summary>设置弹窗是否已打开：同一时间只能开一个 ContentDialog，
    /// 托盘菜单重复触发时直接复用已开的那份。</summary>
    private SettingsDialog? _settingsDialog;

    /// <summary>
    /// 托盘右键「设置…」：弹出分类设置弹窗（通用 / 运行环境）。
    /// 先把窗口唤回前台，再弹窗——托盘菜单点完窗口可能还在最小化。
    /// </summary>
    private async void ShowPreferences()
    {
        if (_settingsDialog is not null || RootGrid.XamlRoot is null)
        {
            return;
        }
        Restore();
        var sheet = new SettingsDialog(_state, IsDark, RootGrid.XamlRoot);
        _settingsDialog = sheet;
        try
        {
            await sheet.Dialog.ShowAsync();
        }
        finally
        {
            sheet.Dispose();
            _settingsDialog = null;
        }
    }

    // -------- 「⋯」更多菜单：移到显示器 / 系统日志 / 设置 / 用户手册 / 系统设计 --------

    /// <summary>文档弹窗是否已打开：同一时间只能开一个 ContentDialog，重复触发直接忽略。</summary>
    private DocDialog? _docDialog;

    /// <summary>
    /// 顶栏「⋯」点击：切换锚定浮层。浮层顶部列出拖进来的顶栏药丸（可直接拖回顶栏），
    /// 下方是窗口级入口——把窗口搬到别的显示器、系统日志、设置，以及用户手册 / 系统设计。
    /// 与 mac 壳 MoreMenuOverlay 同义，条目带彩色图标（与顶栏药丸同一组辨识色，
    /// 字形语义对齐 mac 的 SF Symbol）。
    ///
    /// 0.8.8 起从系统 MenuFlyout 改为自绘浮层：MenuFlyout 是独立弹出窗口，
    /// 装不下可拖拽的「已收纳」药丸。
    /// </summary>
    private void OnMoreClick(object sender, RoutedEventArgs e)
    {
        if (MoreOverlay.Visibility == Visibility.Visible)
        {
            HideMorePopup();
            return;
        }
        ShowMorePopup();
    }

    private void OnMoreScrimTapped(object sender,
        Microsoft.UI.Xaml.Input.TappedRoutedEventArgs e) => HideMorePopup();

    private void ShowMorePopup()
    {
        RefreshMoreOverlay();
        MoreOverlay.Visibility = Visibility.Visible;
        ApplyTopBarButtonState(MoreButton);
        PositionMorePopup();
    }

    private void HideMorePopup()
    {
        MoreOverlay.Visibility = Visibility.Collapsed;
        ApplyTopBarButtonState(MoreButton);
    }

    /// <summary>浮层定位：锚定「⋯」胶囊下方 6pt，水平按按钮所在半区决定展开方向（左半区向右展开、右半区向左展开）并钳回视口
    /// （与 mac MoreMenuOverlay.popupLayout 同口径）。</summary>
    private void PositionMorePopup()
    {
        const double gap = 6;
        const double margin = 16;
        var transform = MoreButton.TransformToVisual(MoreOverlay);
        var button = transform.TransformBounds(
            new Windows.Foundation.Rect(0, 0, MoreButton.ActualWidth, MoreButton.ActualHeight));
        var hostSize = MoreOverlay.XamlRoot?.Size ?? new Windows.Foundation.Size(
            MoreOverlay.ActualWidth, MoreOverlay.ActualHeight);
        var cardWidth = MoreCard.ActualWidth > 0 ? MoreCard.ActualWidth : 240;

        var left = PopupAnchorLayout.Left(button, cardWidth, hostSize.Width, margin);
        var top = button.Bottom + gap;
        MoreCard.Margin = new Thickness(left, top, 0, 0);
        MoreScrim.Margin = new Thickness(0, top, 0, 0);
    }

    /// <summary>重建浮层内容：已收纳区（可拖回顶栏）+ 窗口级入口。</summary>
    private void RefreshMoreOverlay()
    {
        var palette = ThemeTokens.For(IsDark);
        MoreCard.Width = 240;
        MoreCard.Padding = new Thickness(12);
        MoreCard.Background = new SolidColorBrush(palette.Card);
        MoreCard.BorderBrush = new SolidColorBrush(palette.Hairline);
        MoreBody.Children.Clear();

        if (_topBarCollapsed.Count > 0)
        {
            // 已收纳项与下方菜单项同一外观（一行式），排在菜单项之前；
            // 区别只在行为：可拖回顶栏，单击也回原位。
            foreach (var key in _topBarCollapsed)
            {
                MoreBody.Children.Add(MoreCollapsedRow(key));
            }
            MoreBody.Children.Add(new Border
            {
                Height = 1,
                Margin = new Thickness(0, 6, 0, 6),
                Background = new SolidColorBrush(palette.Divider),
            });
        }

        // 窗口动作排最前：只有一块显示器时整组不出现（没别处可去）
        var destinations = DisplayDestinations();
        if (destinations.Count > 1)
        {
            for (var i = 0; i < destinations.Count; i++)
            {
                var (title, displayArea) = destinations[i];
                var target = displayArea;
                MoreBody.Children.Add(MoreMenuRow(
                    title, (string?)null, palette.Dim,
                    () =>
                    {
                        MoveToDisplay(target);
                        HideMorePopup();
                    }));
            }
            MoreBody.Children.Add(new Border
            {
                Height = 1,
                Margin = new Thickness(0, 6, 0, 6),
                Background = new SolidColorBrush(palette.Divider),
            });
        }
        MoreBody.Children.Add(MoreMenuRow("系统日志", "\uE8A5", ThemeTokens.IconLog(IsDark),
            () => { ShowTopBarDialog("log"); HideMorePopup(); }));   // Document（mac: doc.text）
        MoreBody.Children.Add(MoreMenuRow("设置", "\uE713", ThemeTokens.IconSettings(IsDark),
            () => { ShowPreferences(); HideMorePopup(); }));         // Settings（mac: gearshape）
        MoreBody.Children.Add(new Border
        {
            Height = 1,
            Margin = new Thickness(0, 6, 0, 6),
            Background = new SolidColorBrush(palette.Divider),
        });
        MoreBody.Children.Add(MoreMenuRow("用户手册", "\uE736", ThemeTokens.IconManual(IsDark),
            () => { ShowDoc(design: false); HideMorePopup(); }));     // ReadingMode（mac: book）
        MoreBody.Children.Add(MoreMenuRow("系统设计", "\uE81E", ThemeTokens.IconDesign(IsDark),
            () => { ShowDoc(design: true); HideMorePopup(); }));      // MapLayers（mac: square.3.layers.3d）
    }

    /// <summary>浮层里的一行菜单项：彩色图标 + 文字，悬停浅底，圆角对齐 mac 的 5pt 高亮块。</summary>
    private Button MoreMenuRow(string title, string? glyph, Windows.UI.Color iconColor, Action action)
    {
        var palette = ThemeTokens.For(IsDark);
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (glyph is not null)
        {
            content.Children.Add(new FontIcon
            {
                Glyph = glyph,
                FontSize = 12,
                Foreground = new SolidColorBrush(iconColor),
                VerticalAlignment = VerticalAlignment.Center,
                Width = 14,
            });
        }
        content.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = 12,
            Foreground = new SolidColorBrush(palette.Ink),
            VerticalAlignment = VerticalAlignment.Center,
        });

        var row = new Button
        {
            Content = content,
            Height = 26,
            Padding = new Thickness(8, 0, 8, 0),
            BorderThickness = new Thickness(0),
            CornerRadius = new CornerRadius(5),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
        };
        row.PointerEntered += (_, _) => row.Background = TopBarHoverBrush(IsDark);
        row.PointerExited += (_, _) =>
            row.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        row.Click += (_, _) => action();
        return row;
    }

    /// <summary>已收纳项：外观与顶栏药丸一致（图标 + 文字），可拖回顶栏，也可单击恢复。</summary>
    private Button MoreCollapsedRow(string key)
    {
        var (title, glyph, color) = TopBarPillAppearance(key);
        // 外观直接复用菜单行：已收纳项与普通菜单项一致（图标 + 文字 + 悬停浅底），
        // 不带分组标题与胶囊底；区别只在行为——可拖回顶栏，单击也回原位。
        var row = MoreMenuRow(title, glyph, color, () => RestoreTopBarKey(key));

        // 拖回顶栏：拖动期间关掉浮层遮罩的命中，让 Drop 落到下面的顶栏药丸上
        // （顶栏药丸的 Drop 处理读 _draggingTopBarKey，这里只负责把它设上）。
        // 根 Grid 也要临时让开：unpackaged 下拖放命中由 XamlRoot 上的视觉树判定，
        // 浮层铺满整页会吃掉顶栏区域的 Drop。
        row.CanDrag = true;
        row.DragStarting += (_, args) =>
        {
            _draggingTopBarKey = key;
            args.Data.RequestedOperation = DataPackageOperation.Move;
            args.Data.SetText(key);
            row.Opacity = 0.5;
            MoreScrim.IsHitTestVisible = false;
            MoreCard.IsHitTestVisible = false;
        };
        row.DropCompleted += (_, _) =>
        {
            _draggingTopBarKey = null;
            row.Opacity = 1.0;
            MoreScrim.IsHitTestVisible = true;
            MoreCard.IsHitTestVisible = true;
            // 拖出去即视为已离开「⋯」：收起浮层，露出顶栏
            HideMorePopup();
        };
        return row;
    }

    /// <summary>顶栏项的浮层显示名、图标字形与图标色（与顶栏药丸同一组取值）。</summary>
    private (string Title, string Glyph, Windows.UI.Color Color) TopBarPillAppearance(string key) => key switch
    {
        "server" => ("服务器", "\uE86F", ThemeTokens.StatusRed),          // SignalBars4（mac: cellularbars）
        "autoTrade" => ("自动交易", "\uE945", ThemeTokens.For(IsDark).Success), // LightningBolt（mac: bolt.fill）
        "faq" => ("常见问题", "\uE897", ThemeTokens.IconTheme(IsDark)),   // Help（mac: questionmark.circle）
        "version" => ("版本", "\uE946", ThemeTokens.IconSim(IsDark)),      // Info（mac: info.circle）
        "theme" => ("主题", "\uE706", ThemeTokens.IconTheme(IsDark)),      // Brightness（mac: sun.max）
        _ => (key, "\uE946", ThemeTokens.For(IsDark).Dim),
    };

    /// <summary>当前所有显示器（含主屏）。WinUI 的 DisplayArea 拿不到显示器名称，
    /// 按「主显示器 / 显示器 2、3…」编号；窗口当前所在那块在后面标注「当前」。</summary>
    private List<(string Title, DisplayArea DisplayArea)> DisplayDestinations()
    {
        // DisplayArea 在 WASDK 2.x 已无公开 Id 属性：用窗口 Id 取当前显示器实例，
        // 再与 FindAll() 的实例做相等比较来标注「当前」。
        var current = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest);
        var result = new List<(string, DisplayArea)>();
        var index = 0;
        // 必须按索引访问，不能 foreach：FindAll() 返回的是 C#-WinRT 的
        // IReadOnlyList<DisplayArea> 投影，枚举时 GetEnumerator 会去 As<IEnumerable>
        // 拿底层 IVectorView 的投影接口，unpackaged 下取不到，抛
        // InvalidCastException（ClassFactory 无法供应请求的类）。异常被
        // App.UnhandledException 吞掉，表现为「⋯」点了没反应——菜单还没 ShowAt
        // 就在这里断掉了。索引器走 IReadOnlyList 的 Count/this[]，不碰那条路径。
        var displays = DisplayArea.FindAll();
        for (var i = 0; i < displays.Count; i++)
        {
            var display = displays[i];
            index += 1;
            var title = display.IsPrimary ? "主显示器" : $"显示器 {index}";
            if (current is not null && display.Equals(current))
            {
                title += "（当前）";
            }
            result.Add((title, display));
        }
        return result;
    }

    /// <summary>把窗口搬到指定显示器的工作区并保持铺满（与启动时一致）。
    /// 用带 DisplayArea 的重载：WorkArea 的坐标是相对该显示器的，单参重载会按
    /// 屏幕绝对坐标解析，多屏下会落到错误的屏。普通窗口铺满即可，不再 Maximize。</summary>
    private void MoveToDisplay(DisplayArea display)
    {
        _reflowing = true;
        try
        {
            AppWindow.MoveAndResize(display.WorkArea, display);
            // 换屏后 DPI 与尺寸都可能变，圆角区域要按新值重算
            ApplyWindowRounding(round: true);
        }
        finally
        {
            _reflowing = false;
        }
    }

    /// <summary>打开一份应用内文档（三栏下钻）。</summary>
    private async void ShowDoc(bool design)
    {
        if (_docDialog is not null || RootGrid.XamlRoot is null)
        {
            return;
        }
        var palette = ThemeTokens.For(IsDark);
        var sheet = design
            ? DocDialog.ForDesign(palette, RootGrid.XamlRoot, IsDark)
            : DocDialog.ForManual(palette, RootGrid.XamlRoot, IsDark);
        _docDialog = sheet;
        try
        {
            await sheet.Dialog.ShowAsync();
        }
        finally
        {
            sheet.Dispose();
            _docDialog = null;
        }
    }

    /// <summary>
    /// 版本胶囊点击：平时检查更新（发现新版本先弹确认框询问，确认后才下载）；
    /// 下载中表示取消。进度与结果都落在胶囊上。
    /// </summary>
    private void OnVersionClick(object sender, RoutedEventArgs e)
    {
        // 确认框开着或正在安装，忽略点击
        if (_updatePromptOpen || _state.UpdateInstalling)
        {
            return;
        }
        switch (_state.UpdatePhase)
        {
            // 下载中：点击即取消
            case UpdatePhase.Downloading:
                SetVersionHint(null);
                _state.CancelUpdate();
                return;
            // 下载完成即自动安装，此态通常一闪而过；若因取消竞争停在这里，
            // 点击即补上安装，否则用户没有出口
            case UpdatePhase.Ready:
                _state.ApplyUpdate();
                return;
            case UpdatePhase.Checking:
                return;
            // 已知道有新版本（启动静默检查发现的）：直接问，省掉一次网络往返
            case UpdatePhase.Available available:
                SetVersionHint(null);
                ShowUpdatePrompt(available);
                return;
            // 已限流：再点胶囊重弹下载提示，不必重复请求接口
            case UpdatePhase.RateLimited rateLimited:
                SetVersionHint(null);
                ShowRateLimitPrompt(rateLimited);
                return;
        }
        // 清掉上一次的终态提示，进度文案由 RefreshVersionPill 按 phase 显示
        SetVersionHint(null);
        _awaitingUpdatePrompt = true;
        _state.CheckUpdate();
    }

    /// <summary>
    /// 「发现新版本」确认框。用户点「更新」才真正开始下载——没有确认就不下载。
    /// </summary>
    private async void ShowUpdatePrompt(UpdatePhase.Available available)
    {
        if (_updatePromptOpen || RootGrid.XamlRoot is null)
        {
            return;
        }
        _updatePromptOpen = true;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = RootGrid.XamlRoot,
                Title = $"发现新版本 {available.Version}",
                Content = "完整更新包。确认后自动下载并安装，完成后客户端会自动重启。",
                PrimaryButtonText = "更新",
                CloseButtonText = "取消",
                DefaultButton = ContentDialogButton.Primary,
                // 弹窗在独立的 popup 根下，不继承窗口根的主题
                RequestedTheme = IsDark ? ElementTheme.Dark : ElementTheme.Light,
            };
            if (await dialog.ShowAsync() == ContentDialogResult.Primary)
            {
                _state.ConfirmUpdate();
            }
        }
        finally
        {
            _updatePromptOpen = false;
        }
    }

    /// <summary>
    /// GitHub 限流提示框：写明额度恢复时间，提供「打开下载页」让用户在浏览器手动下载安装，
    /// 或「稍后重试」等额度恢复后再点版本胶囊。
    /// </summary>
    private async void ShowRateLimitPrompt(UpdatePhase.RateLimited rateLimited)
    {
        if (_updatePromptOpen || RootGrid.XamlRoot is null)
        {
            return;
        }
        _updatePromptOpen = true;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = RootGrid.XamlRoot,
                Title = "更新受限",
                Content = rateLimited.Message,
                PrimaryButtonText = "打开下载页",
                CloseButtonText = "稍后重试",
                DefaultButton = ContentDialogButton.Primary,
                RequestedTheme = IsDark ? ElementTheme.Dark : ElementTheme.Light,
            };
            var result = await dialog.ShowAsync();
            if (result == ContentDialogResult.Primary && !string.IsNullOrWhiteSpace(rateLimited.DownloadUrl))
            {
                try
                {
                    await Windows.System.Launcher.LaunchUriAsync(new Uri(rateLimited.DownloadUrl));
                }
                catch (Exception ex)
                {
                    await ShowHelpAsync("打开下载页失败", ex.Message);
                }
            }
        }
        finally
        {
            _updatePromptOpen = false;
        }
    }

    /// <summary>
    /// 更新终态的瞬时提示：已是最新/失败时把胶囊文字换成结论并挂上完整原因，
    /// 5 秒后自动回到版本号。检查、下载、安装阶段由胶囊自身的进度文案表达。
    ///
    /// 发现新版本只在「用户刚点了胶囊」时弹确认框；启动静默检查只亮红点。
    /// </summary>
    private void NotifyUpdatePhase(UpdatePhase phase)
    {
        switch (phase)
        {
            case UpdatePhase.Available available:
                if (_awaitingUpdatePrompt)
                {
                    _awaitingUpdatePrompt = false;
                    ShowUpdatePrompt(available);
                }
                break;
            case UpdatePhase.RateLimited rateLimited:
                _awaitingUpdatePrompt = false;
                ShowRateLimitPrompt(rateLimited);
                break;
            case UpdatePhase.Latest latest:
                _awaitingUpdatePrompt = false;
                SetVersionHint("已是最新");
                break;
            case UpdatePhase.Failed failed:
                _awaitingUpdatePrompt = false;
                SetVersionHint("更新失败");
                break;
        }
    }

    /// <summary>设置胶囊瞬时提示；<paramref name="hint"/> 为 null 表示恢复版本号。</summary>
    private void SetVersionHint(string? hint)
    {
        _versionHint = hint;
        var serial = ++_versionHintSerial;
        RefreshVersionPill();
        if (hint is null)
        {
            return;
        }
        // 5 秒后自动恢复；期间若又出现新提示，serial 不匹配则放弃清除
        _versionHintTimer?.Stop();
        var timer = RootGrid.DispatcherQueue.CreateTimer();
        timer.Interval = TimeSpan.FromSeconds(5);
        timer.IsRepeating = false;
        timer.Tick += (_, _) =>
        {
            if (serial != _versionHintSerial)
            {
                return;
            }
            _versionHint = null;
            RefreshVersionPill();
        };
        _versionHintTimer = timer;
        timer.Start();
    }

    /// <summary>按当前更新状态刷新版本胶囊（版本号/进度/提示文案 + 红点）。</summary>
    private void RefreshVersionPill()
    {
        var palette = ThemeTokens.For(IsDark);
        var phase = _state.UpdatePhase;
        string text;
        var color = palette.Dim;
        switch (phase)
        {
            case UpdatePhase.Checking:
                text = "检查中…";
                break;
            case UpdatePhase.Available available:
                text = VersionTextOf();
                break;
            case UpdatePhase.RateLimited:
                text = VersionTextOf();
                color = palette.Warning;
                break;
            case UpdatePhase.Downloading:
                text = _state.UpdateProgress >= 0 ? $"取消 {_state.UpdateProgress}%" : "取消下载";
                color = palette.Warning;
                break;
            case UpdatePhase.Ready:
                text = "安装中…";
                color = palette.Warning;
                break;
            case UpdatePhase.Latest:
            case UpdatePhase.Failed:
                // 终态由瞬时提示接管；提示已过期则回到版本号
                text = _versionHint ?? VersionTextOf();
                color = _versionHint is null
                    ? palette.Dim
                    : (phase is UpdatePhase.Failed ? palette.Danger : palette.Success);
                break;
            default:
                text = _versionHint ?? VersionTextOf();
                break;
        }
        VersionText.Text = text;
        VersionText.Foreground = new SolidColorBrush(color);
        // 版本胶囊的彩色图标（对齐 mac 壳 versionPillIcon / versionPillColor）：
        // 常态信息蓝，发现新版本用上箭头，下载/安装用下箭头；终态随成功/失败变色
        var iconColor = ThemeTokens.IconDashboard(IsDark);
        string iconGlyph;
        switch (phase)
        {
            case UpdatePhase.Available:
                iconGlyph = "\uE898";   // Upload/上箭头（mac: arrow.up.circle.badge）
                break;
            case UpdatePhase.Downloading:
            case UpdatePhase.Ready:
                iconGlyph = "\uE896";   // Download/下箭头（mac: arrow.down.circle）
                iconColor = palette.Warning;
                break;
            case UpdatePhase.RateLimited:
                iconGlyph = "\uE946";   // Info（mac: info.circle）
                iconColor = palette.Warning;
                break;
            case UpdatePhase.Failed:
                iconGlyph = "\uE946";
                if (_versionHint is not null) iconColor = palette.Danger;
                break;
            case UpdatePhase.Latest:
                iconGlyph = "\uE946";
                if (_versionHint is not null) iconColor = palette.Success;
                break;
            default:
                iconGlyph = "\uE946";   // Info（mac: info.circle）
                break;
        }
        VersionIcon.Glyph = iconGlyph;
        VersionIcon.Foreground = new SolidColorBrush(iconColor);
        VersionBadge.Visibility = _state.UpdateBadgeVisible ? Visibility.Visible : Visibility.Collapsed;
        VersionBadge.Fill = new SolidColorBrush(palette.Danger);

        // 更新全程（检查→下载→安装）整颗胶囊从左向右平滑填充，ScaleX 由
        // DoubleAnimation 缓动，不用逐帧定时器空转。
        // 不透明度恒为 0.55：版本胶囊的文字随阶段变色（不转白），走满转实色会让
        // 末段文字糊在填充里
        ApplyVersionProgress(UpdateTarget());
    }

    private string VersionTextOf() => _state.BackendVersion.Length > 0 ? _state.BackendVersion : "-";

    /// <summary>「最小化」药丸：等同系统红绿灯的黄灯，最小化窗口。</summary>
    private void OnMinimizeClick(object sender, RoutedEventArgs e)
    {
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.Minimize();
        }
    }

    /// <summary>「全屏」药丸：切换真正的系统全屏（独立占满整屏），对齐 mac 壳的
    /// toggleFullScreen。进入全屏时圆角消失；退出时回到铺满工作区的普通窗口并恢复圆角。
    /// presenter 切换期间置 _switchingPresenter，挡住 Changed 回调里的跨屏重铺。</summary>
    private void OnZoomClick(object sender, RoutedEventArgs e)
    {
        var enteringFullScreen = AppWindow.Presenter.Kind != AppWindowPresenterKind.FullScreen;
        _switchingPresenter = true;
        try
        {
            if (enteringFullScreen)
            {
                AppWindow.SetPresenter(AppWindowPresenterKind.FullScreen);
                ApplyWindowCorners(round: false);
            }
            else
            {
                AppWindow.SetPresenter(AppWindowPresenterKind.Overlapped);
                if (AppWindow.Presenter is OverlappedPresenter presenter)
                {
                    presenter.IsResizable = false;
                }
                FillCurrentDisplay();
                ApplyWindowCorners(round: true);
            }
        }
        finally
        {
            _switchingPresenter = false;
        }
    }

    private async void OnQuitClick(object sender, RoutedEventArgs e)
    {
        // 交易运行中退出需确认（对应 mac 壳的确认弹窗）
        if (_state.EngineStatus.TradingActive)
        {
            var dialog = new ContentDialog
            {
                XamlRoot = RootGrid.XamlRoot,
                Title = "确认退出",
                Content = "自动交易正在运行，确定要退出吗？",
                PrimaryButtonText = "退出",
                CloseButtonText = "取消",
                DefaultButton = ContentDialogButton.Close,
            };
            if (await dialog.ShowAsync() != ContentDialogResult.Primary)
            {
                return;
            }
        }
        ExitApp();
    }

    private void ExitApp()
    {
        _state.QuitBackend();
        _tray.Dispose();
        Application.Current.Exit();
    }

    /// <summary>
    /// 完整更新后的退出：新壳已由 updater 启动并接管后端，旧壳不能再发 app.quit
    /// （会把新壳刚连上的后端关掉），只做本地收尾。
    /// </summary>
    private void ExitShellSilently()
    {
        _tray.Dispose();
        Application.Current.Exit();
    }

    // -------- 状态刷新 --------

    /// <summary>
    /// 自动交易胶囊的文案与配色（对应 mac 壳 autoTradePill）。
    /// 取消选中态底色：开/关只靠图标与文字颜色区分——开=绿、关=红，
    /// 胶囊本体无底色（仅悬停出现浅底）。检查中是过渡态：图标黄、
    /// 文字保持默认可读色（黄字压在绿色进度填充上看不清）。
    /// 文案随阶段变化（如「天勤握手 1/2…」），让用户知道预检在跑而不是按钮没反应。
    /// </summary>
    private void ApplyAutoTradeAppearance()
    {
        var palette = ThemeTokens.For(IsDark);
        var engine = _state.EngineStatus;

        // 未连接或启动检查进行中时不可点（同 mac 壳的 disabled）。
        // 胶囊用的是退化模板（没有 Disabled 视觉态），禁用态靠透明度降档提示不可点
        var enabled = _state.ConnState == ConnState.Connected && !_state.StartChecking;
        AutoTradePill.IsEnabled = enabled;
        AutoTradePill.Opacity = enabled ? 1.0 : 0.5;

        AutoTradeText.Text = _state.StartChecking
            ? (_state.StartProgressText.Length > 0
                ? $"自动交易：{_state.StartProgressText}"
                : "自动交易：检查中…")
            : (engine.TradingActive ? "自动交易：开" : "自动交易：关");

        AutoTradeIcon.Foreground = new SolidColorBrush(
            _state.StartChecking ? palette.Warning
                : (engine.TradingActive ? palette.Success : palette.Danger));
        // 检查中文字走默认前景色（无底色可覆盖，且要压在绿色进度填充上保持可读）
        AutoTradeText.Foreground = _state.StartChecking
            ? new SolidColorBrush(palette.Ink)
            : new SolidColorBrush(engine.TradingActive ? palette.Success : palette.Danger);
    }

    /// <summary>启动态：运行环境准备中。未就绪时隐藏主界面，就绪后切入主界面。</summary>
    private void RefreshEnvironmentOverlay()
    {
        var env = _state.Environment;
        // 环境就绪后仍停在启动页等后端首次连上：
        // 与服务端壳「检查运行环境 → 启动后端 → 连接天勤」三阶段读秒一致
        var ready = env.Phase is EnvPhase.Ready && _state.HasConnectedOnce;
        EnvironmentOverlay.Visibility = ready ? Visibility.Collapsed : Visibility.Visible;
        TopBar.Visibility = ready ? Visibility.Visible : Visibility.Collapsed;
        ContentArea.Visibility = ready ? Visibility.Visible : Visibility.Collapsed;
        StatusBar.Visibility = ready ? Visibility.Visible : Visibility.Collapsed;
        if (ready)
        {
            EnvLoadingView.Stop();
            return;
        }
        if (env.Phase is EnvPhase.Ready)
        {
            EnvProgressBar.Visibility = Visibility.Collapsed;
            EnvActionButton.Visibility = Visibility.Collapsed;
            EnvTitleText.Text = "";
            EnvDetailText.Text = "";
            StartStageLoading("ready", "运行环境就绪，正在启动…", ThemeTokens.IconDashboard(IsDark));
            return;
        }

        EnvProgressBar.Visibility = Visibility.Collapsed;
        EnvActionButton.Visibility = Visibility.Collapsed;
        EnvTitleText.Text = "";
        EnvDetailText.Text = env.Detail;

        switch (env.Phase)
        {
            case EnvPhase.Idle or EnvPhase.Checking:
                // 等待阶段统一用跃迁隧道读秒：读秒从进入该阶段起算，阶段切换时重建视图归零
                EnvDetailText.Text = "";
                StartStageLoading(
                    "checking",
                    env.Detail.Length > 0 ? env.Detail : "正在检查运行环境…",
                    ThemeTokens.IconManual(IsDark));
                break;

            case EnvPhase.NeedsSetup setup:
                StopStageLoading();
                EnvTitleText.Text = "需要安装运行环境";
                var parts = new List<string>();
                if (setup.RuntimeBytes is { } bytes)
                {
                    parts.Add($"Python 运行时（约 {bytes / 1024.0 / 1024.0:F1} MB）");
                }
                if (setup.DepSummary is { } deps && !string.IsNullOrEmpty(deps))
                {
                    var size = env.PendingDependencyBytes > 0
                        ? $"（约 {env.PendingDependencyBytes / 1024.0 / 1024.0:F1} MB）"
                        : "";
                    parts.Add($"{deps}{size}");
                }
                var what = parts.Count == 0 ? "即将自动安装 Python 运行时与交易核心依赖" : "需安装：" + string.Join("与", parts);
                EnvDetailText.Text = what;
                EnvActionButton.Content = "一键安装";
                EnvActionButton.IsEnabled = true;
                EnvActionButton.Visibility = Visibility.Visible;
                break;

            case EnvPhase.Installing:
                StopStageLoading();
                EnvTitleText.Text = "";
                if (env.Progress is { } pct)
                {
                    EnvProgressBar.IsIndeterminate = false;
                    EnvProgressBar.Value = pct;
                }
                else
                {
                    EnvProgressBar.IsIndeterminate = true;
                }
                EnvProgressBar.Visibility = Visibility.Visible;
                break;

            case EnvPhase.Failed failed:
                StopStageLoading();
                EnvTitleText.Text = "运行环境准备失败";
                EnvDetailText.Text = failed.Message;
                EnvActionButton.Content = "重试";
                EnvActionButton.IsEnabled = true;
                EnvActionButton.Visibility = Visibility.Visible;
                break;
        }
    }

    /// <summary>当前正在用隧道动画展示的启动阶段（阶段切换时才重置读秒）</summary>
    private string? _stageLoadingKey;

    /// <summary>启动页等待阶段：进入新阶段时重置动画起点（从 0 读秒），同阶段内只更新文案与配色。</summary>
    private void StartStageLoading(string phaseKey, string title, Windows.UI.Color tint)
    {
        if (_stageLoadingKey == phaseKey)
        {
            EnvLoadingView.SetTitle(title);
            EnvLoadingView.Refresh(IsDark, tint);
            EnvLoadingView.Start();
            return;
        }
        _stageLoadingKey = phaseKey;
        EnvLoadingView.Reset();
        EnvLoadingView.SetTitle(title);
        EnvLoadingView.Refresh(IsDark, tint);
        EnvLoadingView.Start();
    }

    private void StopStageLoading()
    {
        _stageLoadingKey = null;
        EnvLoadingView.Stop();
        EnvLoadingView.Visibility = Visibility.Collapsed;
    }

    private void OnEnvActionClick(object sender, RoutedEventArgs e)
    {
        EnvActionButton.IsEnabled = false;
        _ = Task.Run(async () =>
        {
            var env = _state.Environment;
            if (env.Phase is EnvPhase.Failed)
            {
                await env.CheckAsync();
            }
            else
            {
                await env.InstallAllAsync(exact: false);
            }
            DispatcherQueue.TryEnqueue(() =>
            {
                EnvActionButton.IsEnabled = true;
                // 安装成功后启动连接循环
                if (env.Phase is EnvPhase.Ready)
                {
                    _state.StartAfterEnvironmentReady();
                }
            });
        });
    }

    private void RefreshStatus()
    {
        var engine = _state.EngineStatus;

        ApplyAutoTradeAppearance();

        // 后端已按各阶段权重折算成整次启动的百分比，从 0 起连续推进。
        // 进度直接填在胶囊里（整颗从左向右）；pct<0（如停止操作）不填充，只显示文案
        ApplyAutoTradeProgress(_state.StartChecking ? _state.StartProgressPct : -1);

        var online = engine.ServerOnline;
        ServerStatusText.Text = $"服务器：{(online ? "已连接" : "未连接")}";
        ServerStatusText.Foreground = new SolidColorBrush(
            online ? ThemeTokens.StatusGreen : ThemeTokens.StatusRed);
        // 顶栏服务器图标固定红色信号格（对齐 mac 壳 topbar serverPill）：不随连通状态变色
        ServerPillIcon.Foreground = new SolidColorBrush(ThemeTokens.StatusRed);

        // 版本胶囊：平时显示后端版本，检查/下载/安装中或刚出结果时显示状态文案
        RefreshVersionPill();

        // 底部状态栏与顶栏同源，一并刷新（后端连接、服务器、自动交易、地址、版本）
        RefreshStatusBar();

        ApplyAutoTradeHelpStyle();

        ShowStartBlockedIssuesIfNeeded();
    }

    /// <summary>
    /// 启动预检未通过时弹出问题清单（对应 mac 壳的 StartBlockedSheet）。
    /// 后端把服务器、账户字段、token、天勤握手的问题一次返回，这里逐条列出
    /// ——用户通常要按提示去多个页面补配置。关闭即清空，下次点击重新预检。
    /// </summary>
    private async void ShowStartBlockedIssuesIfNeeded()
    {
        var issues = _state.StartBlockedIssues;
        if (issues.Count == 0 || _issuesDialogOpen || RootGrid.XamlRoot is null)
        {
            return;
        }

        _issuesDialogOpen = true;
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(new TextBlock
        {
            Text = $"请先处理以下 {issues.Count} 项问题，再重新开启自动交易：",
            TextWrapping = TextWrapping.Wrap,
            Foreground = new SolidColorBrush(ThemeTokens.For(IsDark).Dim),
        });
        var list = new StackPanel { Spacing = 6 };
        for (var i = 0; i < issues.Count; i++)
        {
            list.Children.Add(new Border
            {
                Background = new SolidColorBrush(ThemeTokens.For(IsDark).Soft),
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(12, 8, 12, 8),
                Child = new TextBlock
                {
                    Text = $"{i + 1}. {issues[i]}",
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true,
                },
            });
        }
        panel.Children.Add(new ScrollViewer
        {
            Content = list,
            MaxHeight = 320,
        });

        var dialog = new ContentDialog
        {
            XamlRoot = RootGrid.XamlRoot,
            Title = "自动交易未启动",
            Content = panel,
            CloseButtonText = "好",
        };
        await dialog.ShowAsync();
        _issuesDialogOpen = false;
        _state.ClearStartBlockedIssues();
    }

    // -------- 主题 --------

    private void ApplyThemeToChrome()
    {
        var palette = ThemeTokens.For(IsDark);
        RootGrid.RequestedTheme = IsDark ? ElementTheme.Dark : ElementTheme.Light;
        // 窗口边框/深色模式也随主题走：切浅色时若不复位，边框会残留深色档底色
        ApplyWindowBorderColor();
        // 整窗底与骨架层随「毛玻璃效果」开关走（对齐 mac 壳）：开 = DesktopAcrylic
        // 毛玻璃 + 半透明骨架层；关 = 全部不透明实色。
        // 关的时候 RootGrid 必须不透明：SystemBackdrop 为 null 时窗口默认背景跟随
        // Application 主题（系统浅色），半透明深色叠上去会被浅色底冲淡。
        SystemBackdrop = IsGlass ? new DesktopAcrylicBackdrop() : null;
        // HUD 骨架层：开时半透明浓度对齐 mac HUDTheme（深/浅）
        // （background 0.66/0.30、titleBar 0.40/0.55、topBar 0.62/0.52）
        // 整窗底走 WindowBase（对应 mac HUDTheme.background，与页面层 Canvas 分开）
        RootGrid.Background = new SolidColorBrush(IsGlass
            ? WithAlpha(palette.WindowBase, (byte)(IsDark ? 168 : 77))
            : palette.WindowBase);
        // 环境遮罩：不透明底，盖住主界面；主题切换时同步重设
        EnvironmentOverlay.Background = new SolidColorBrush(WithAlpha(palette.WindowBase, (byte)(IsDark ? 246 : 244)));
        // 启动页隧道动画随主题重刷配色（当前阶段色也要跟着变）
        if (EnvironmentOverlay.Visibility == Visibility.Visible)
        {
            RefreshEnvironmentOverlay();
        }
        TopBar.Background = new SolidColorBrush(IsGlass
            ? WithAlpha(palette.TitleBar, (byte)(IsDark ? 102 : 140))
            : palette.TitleBar);
        TopBar.BorderBrush = new SolidColorBrush(palette.Hairline);
        // 顶栏药丸常态无描边；切主题时底色复位为透明（无描边可复位）
        ServerPill.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        FaqPill.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        // 切主题时指针可能正悬在版本胶囊上：hover 态一并复位，避免残留旧主题的底色
        VersionButton.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        ApplyAutoTradeHelpStyle();
        AutoTradeProgress.Fill = new SolidColorBrush(palette.Success);
        // 自动交易胶囊的三态配色按新色板重算（开绿/关红/检查中黄）
        ApplyAutoTradeAppearance();
        // 版本胶囊的下载填充：蓝色实色（半透明在 XAML 里固定为 0.55）
        VersionProgressFill.Fill = new SolidColorBrush(ThemeTokens.ProgressBlue(IsDark));
        // 顶栏普通按钮：默认态透明底、无描边，悬停中的保持淡底（换主题不丢态）
        foreach (var button in new[] { ThemeButton, QuitButton, MinimizeButton, ZoomButton, MoreButton })
        {
            ApplyTopBarButtonState(button);
        }
        // 「⋯」图标随主题取次要前景色
        MoreIcon.Foreground = new SolidColorBrush(palette.Dim);
        // 三枚窗控：图标固定红黄绿（对齐 mac 的 circle.fill 灯色，不随主题），
        // 文字走常规前景色 Ink（mac BarPill 的文字色），只有图标上灯色。
        QuitIcon.Fill = new SolidColorBrush(ThemeTokens.TrafficRed);
        MinimizeIcon.Fill = new SolidColorBrush(ThemeTokens.TrafficYellow);
        ZoomIcon.Fill = new SolidColorBrush(ThemeTokens.TrafficGreen);
        QuitButtonText.Foreground = new SolidColorBrush(palette.Ink);
        MinimizeButtonText.Foreground = new SolidColorBrush(palette.Ink);
        ZoomButtonText.Foreground = new SolidColorBrush(palette.Ink);
        // 主题按钮显示当前所处主题：深色=月亮(QuietHours)、浅色=太阳(Brightness)，点击切到另一主题
        ThemeIcon.Glyph = IsDark ? "\uE708" : "\uE706";
        ThemeIcon.Foreground = new SolidColorBrush(ThemeTokens.IconTheme(IsDark));
        ThemeButtonText.Foreground = new SolidColorBrush(palette.Dim);
        ThemeButtonText.Text = IsDark ? "深色" : "浅色";
        // 常见问题胶囊：图标金色（同 mac AppTheme.iconTheme），文字走常规前景色
        FaqPillIcon.Foreground = new SolidColorBrush(ThemeTokens.IconTheme(IsDark));
        FaqPillText.Foreground = new SolidColorBrush(palette.Ink);
        // 常见问题浮层：开着时随主题重刷卡片配色与行文字
        if (FaqOverlay.Visibility == Visibility.Visible)
        {
            FaqCard.Background = new SolidColorBrush(palette.Card);
            FaqCard.BorderBrush = new SolidColorBrush(palette.Hairline);
            FaqDialog.Render(FaqBody, palette, IsDark, RootGrid.XamlRoot);
        }
        // 「⋯」浮层：开着时随主题重刷（条目是动态构建的，重建一次即可）
        if (MoreOverlay.Visibility == Visibility.Visible)
        {
            RefreshMoreOverlay();
        }

        // 版本胶囊与角标（文字/圆点配色随主题）
        RefreshVersionPill();

        // 导航项配色随主题重算（选中/未选中/悬停都依主题取色）
        foreach (var (tag, _) in _navRoutes)
        {
            ApplyNavItemState(tag);
        }

        // 底部状态栏走 TopBar 档（对齐 mac/server 壳：状态栏 topBar、顶栏 titleBar）。
        // 开毛玻璃时浓度对齐 mac（深 0.62 / 浅 0.52），关闭时为不透明实色
        StatusBar.Background = new SolidColorBrush(IsGlass
            ? WithAlpha(palette.TopBar, (byte)(IsDark ? 158 : 133))
            : palette.TopBar);
        StatusBar.BorderBrush = new SolidColorBrush(palette.Hairline);
        // 弹窗开着时跟着换主题（页面内部由 ThemedPage 自己刷新）
        if (TopBarDialogOverlay.Visibility == Visibility.Visible)
        {
            ApplyTopBarDialogTheme();
        }
        RefreshStatusBar();
    }

    // -------- 底部状态栏 --------

    /// <summary>
    /// 刷新底部状态栏文案与配色（对应 mac 壳的 StatusBar）。
    /// 左=服务器连通性 + 地址，右=模拟账户浮动盈亏。
    /// </summary>
    private void RefreshStatusBar()
    {
        var palette = ThemeTokens.For(IsDark);
        var muted = new SolidColorBrush(palette.Dim);

        // 左区：服务器连通性（后端 ↔ 交易服务器）+ 紧随其后的地址
        var online = _state.EngineStatus.ServerOnline;
        var statusColor = new SolidColorBrush(online ? ThemeTokens.StatusGreen : ThemeTokens.StatusRed);
        // 状态栏服务器图标固定红色信号格（对齐 mac 壳 StatusBar）：与文字连通色分开
        StatusBarServerIcon.Foreground = new SolidColorBrush(ThemeTokens.StatusRed);
        StatusBarServerLabel.Foreground = muted;
        StatusBarServerValue.Foreground = statusColor;
        StatusBarServerValue.Text = online ? "已连接" : "未连接";
        StatusBarDivider1.Fill = muted;
        StatusBarLinkIcon.Foreground = new SolidColorBrush(ThemeTokens.Link);
        StatusBarServerUrl.Foreground = muted;
        StatusBarServerUrl.Text = _state.Config.ServerUrl.Length > 0 ? _state.Config.ServerUrl : "—";

        // 右区：当前品种 + 策略 + 模拟账户浮动盈亏（口径同 K 线图原先的浮动盈亏标签）。
        // 三个图标都上彩色：品种=仪表盘蓝（grid，同 server 状态栏）、策略=手动青、盈亏=固定红
        StatusBarProfitLabel.Foreground = muted;
        StatusBarSymbolIcon.Foreground = new SolidColorBrush(ThemeTokens.IconDashboard(IsDark));
        StatusBarStrategyIcon.Foreground = new SolidColorBrush(ThemeTokens.IconManual(IsDark));
        StatusBarProfitIcon.Foreground = new SolidColorBrush(ChartPalette.Up); // 固定红：数值本身仍按盈亏着色
        // 当前品种：与 K 线图同源（KlineSymbol），有中文名时「代码｜中文」
        var klineSymbol = _state.KlineSymbol;
        StatusBarSymbolValue.Foreground = muted;
        StatusBarSymbolValue.Text = klineSymbol.Length > 0
            ? _state.DisplaySymbol(klineSymbol)
            : "—";
        // 当前策略：模拟账户配置的策略转别名（账户级配置，不随行情品种变化）；未配置时占位
        var simStrategy = _state.Accounts.FirstOrDefault(a => a.Kind == "sim")?.Strategy ?? "";
        var strategyAlias = _state.StrategyAlias(simStrategy);
        StatusBarStrategyValue.Foreground = muted;
        StatusBarStrategyValue.Text = simStrategy.Length > 0
            ? "策略｜" + (strategyAlias.Length > 0 ? strategyAlias : simStrategy)
            : "—";
        // 当前品种持仓的浮动盈亏合计（只算当前行情品种的持仓，口径同账户信息页 float_profit）；
        // 当前品种没有持仓时占位，不再把别的品种的盈亏显示在当前品种下
        var variety = ChartTool.Variety(_state.EffectiveKlineSymbol);
        string? contract = AppState.IsConcreteContract(_state.EffectiveKlineSymbol)
            ? _state.EffectiveKlineSymbol
            : null;
        var profits = _state.SimPositions
            .Where(p => ChartTool.MatchesKlineTarget(p.Symbol, variety, contract))
            .Where(p => p.FloatProfit is not null)
            .Select(p => p.FloatProfit!.Value)
            .ToList();
        if (profits.Count > 0)
        {
            var profit = profits.Sum();
            StatusBarProfitValue.Text = ChartTool.DetailSigned(profit);
            StatusBarProfitValue.Foreground = new SolidColorBrush(
                profit >= 0 ? ChartPalette.Up : ChartPalette.Down);
        }
        else
        {
            StatusBarProfitValue.Text = "—";
            StatusBarProfitValue.Foreground = muted;
        }

        // 中区：当前品种交易时间条（底色/绿段/指针配色）
        RefreshTradingHoursBar();
    }

    /// <summary>交易时间条当前实际尺寸（0 表示尚未布局）</summary>
    private (double Width, double Height) TradingHoursSize =>
        StatusBarTradingHours.ActualWidth > 0 && StatusBarTradingHours.ActualHeight > 0
            ? (StatusBarTradingHours.ActualWidth, StatusBarTradingHours.ActualHeight)
            : (0, 0);

    /// <summary>当前已渲染的时段表（时段表未变时只刷配色，不重建绿段）</summary>
    private TradingTimeTable? _tradingHoursRenderedTable;
    /// <summary>上次渲染时的尺寸（窗口/栏宽/栏高变化后按新尺寸重画）</summary>
    private (double Width, double Height) _tradingHoursRenderedSize;
    /// <summary>每秒推进时间条指针的定时器（持引用避免被 GC）</summary>
    private DispatcherQueueTimer? _tradingHoursTimer;
    /// <summary>交界时分标签的宽度（与 mac 壳 labelWidth 一致）</summary>
    private const double TradingHoursLabelWidth = 35;

    /// <summary>时间条红 / 绿色块浓度（0..255）：提亮后深 / 浅主题各取一档，
    /// 既鲜艳可辨，又保证时分标签在色块上仍有足够对比度（对齐 mac TradingHoursBar）。</summary>
    private const byte TradingHoursRedAlphaDark = 87;    // 0.34 × 255
    private const byte TradingHoursRedAlphaLight = 66;   // 0.26 × 255
    private const byte TradingHoursGreenAlphaDark = 112; // 0.44 × 255
    private const byte TradingHoursGreenAlphaLight = 87; // 0.34 × 255
    /// <summary>刷新底部状态栏中区的交易时间条：不可交易时段鲜红、可交易时段鲜绿（各自独立铺色，不叠加混色）+
    /// 红绿交界处单行时分标签（左右避让）+ 当前北京时间指针，吃满状态栏高度。
    /// 时段表来自 AppState.KlineTradingTime（与 K 线订阅同源）。</summary>
    private void RefreshTradingHoursBar()
    {
        var palette = ThemeTokens.For(IsDark);
        var table = _state.KlineTradingTime;
        var redAlpha = IsDark ? TradingHoursRedAlphaDark : TradingHoursRedAlphaLight;
        var greenAlpha = IsDark ? TradingHoursGreenAlphaDark : TradingHoursGreenAlphaLight;

        StatusBarTradingHoursBase.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        StatusBarTradingHoursPointer.Fill = new SolidColorBrush(WithAlpha(palette.Ink, (byte)(IsDark ? 235 : 217)));

        var (width, height) = TradingHoursSize;
        var tableChanged = _tradingHoursRenderedTable is null || !_tradingHoursRenderedTable.Equals(table);
        var sizeChanged = width > 0 && height > 0 &&
            (Math.Abs(width - _tradingHoursRenderedSize.Width) > 0.5 ||
             Math.Abs(height - _tradingHoursRenderedSize.Height) > 0.5);
        if (width > 0 && height > 0 && (tableChanged || sizeChanged))
        {
            _tradingHoursRenderedTable = table;
            _tradingHoursRenderedSize = (width, height);
            StatusBarTradingHoursSegments.Children.Clear();
            StatusBarTradingHoursLabels.Children.Clear();
            StatusBarTradingHoursSegments.Clip = new RectangleGeometry
            {
                Rect = new Windows.Foundation.Rect(0, 0, width, height),
            };
            foreach (var seg in table.NonTradingRanges())
            {
                AddTradingHoursSegment(seg.Start, seg.End, width, height, ThemeTokens.StatusRed, redAlpha);
            }
            foreach (var seg in table.MinuteRanges())
            {
                AddTradingHoursSegment(seg.Start, seg.End, width, height, ThemeTokens.StatusGreen, greenAlpha);
            }
            // 红绿交界处时分：单行避让放置（先按交界点居中，再对相邻重叠的标签
            // 前后各让一半——缺口一半把左边的往左推、一半把右边的往右推，迭代松弛到不重叠）；
            // 标签在条内左右各留 4pt 边距，轴端的 00:00 / 24:00 不贴边
            const double edgeInset = 4;
            var boundaries = table.BoundaryLabels();
            if (boundaries.Count > 0)
            {
                var minLeft = Math.Min(edgeInset, Math.Max(0, width - TradingHoursLabelWidth));
                var maxLeft = Math.Max(minLeft, width - TradingHoursLabelWidth - edgeInset);
                var lefts = new double[boundaries.Count];
                for (var i = 0; i < boundaries.Count; i++)
                {
                    var center = boundaries[i].Minutes / 1440.0 * width;
                    lefts[i] = Math.Max(minLeft, Math.Min(maxLeft, center - TradingHoursLabelWidth / 2));
                }
                var needed = TradingHoursLabelWidth + 2;
                if (boundaries.Count > 1)
                {
                    for (var iteration = 0; iteration < 24; iteration++)
                    {
                        var moved = false;
                        for (var i = 0; i < boundaries.Count - 1; i++)
                        {
                            var diff = lefts[i + 1] - lefts[i];
                            if (diff < needed - 0.01)
                            {
                                var half = (needed - diff) / 2;
                                lefts[i] -= half;
                                lefts[i + 1] += half;
                                moved = true;
                            }
                        }
                        for (var i = 0; i < boundaries.Count; i++)
                        {
                            lefts[i] = Math.Max(minLeft, Math.Min(maxLeft, lefts[i]));
                        }
                        if (!moved)
                        {
                            break;
                        }
                    }
                    for (var i = 1; i < boundaries.Count; i++)
                    {
                        lefts[i] = Math.Max(lefts[i], lefts[i - 1] + needed);
                    }
                    if (lefts[^1] > maxLeft)
                    {
                        lefts[^1] = maxLeft;
                        for (var i = boundaries.Count - 2; i >= 0; i--)
                        {
                            lefts[i] = Math.Min(lefts[i], lefts[i + 1] - needed);
                        }
                    }
                }
                for (var i = 0; i < boundaries.Count; i++)
                {
                    var left = Math.Max(minLeft, lefts[i]);
                    var label = new TextBlock
                    {
                        Text = boundaries[i].Text,
                        FontSize = 10,
                        Width = TradingHoursLabelWidth,
                        TextAlignment = TextAlignment.Center,
                        TextWrapping = TextWrapping.NoWrap,
                        FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                        Foreground = new SolidColorBrush(palette.Ink),
                        FontFamily = new FontFamily("Consolas"),
                    };
                    Canvas.SetLeft(label, left);
                    Canvas.SetTop(label, Math.Max(0, (height - 14) / 2));
                    StatusBarTradingHoursLabels.Children.Add(label);
                }
            }
        }

        UpdateTradingHoursPointer();
    }

    /// <summary>时间条背景色块：按分钟区间换算像素并铺到段画布上。</summary>
    private void AddTradingHoursSegment(double startMinute, double endMinute, double width, double height,
        Windows.UI.Color color, byte alpha)
    {
        var rect = new Rectangle
        {
            Width = Math.Max(0, (endMinute - startMinute) / 1440.0 * width),
            Height = height,
            Fill = new SolidColorBrush(WithAlpha(color, alpha)),
        };
        Canvas.SetLeft(rect, startMinute / 1440.0 * width);
        StatusBarTradingHoursSegments.Children.Add(rect);
    }

    /// <summary>把时间条指针移到当前北京时间（UTC+8，不随本机时区）。</summary>
    private void UpdateTradingHoursPointer()
    {
        var (width, _) = TradingHoursSize;
        if (width <= 0)
        {
            return;
        }
        var beijing = DateTime.UtcNow.AddHours(8);
        var minutes = beijing.Hour * 60 + beijing.Minute + beijing.Second / 60.0;
        var x = Math.Max(0, Math.Min(width - 2, minutes / 1440.0 * width - 1));
        StatusBarTradingHoursPointer.Margin = new Thickness(x, 0, 0, 0);
    }

    /// <summary>启动时间条指针的每秒定时器（窗口构造末尾调用一次）。</summary>
    private void StartTradingHoursTimer()
    {
        if (_tradingHoursTimer is not null)
        {
            return;
        }
        // 时间条吃中间剩余宽度与状态栏整高：尺寸变化后按新尺寸重画绿段与标签
        StatusBarTradingHours.SizeChanged += (_, _) => RefreshTradingHoursBar();
        var timer = RootGrid.DispatcherQueue.CreateTimer();
        timer.Interval = TimeSpan.FromSeconds(1);
        timer.IsRepeating = true;
        timer.Tick += (_, _) => UpdateTradingHoursPointer();
        _tradingHoursTimer = timer;
        timer.Start();
    }

    /// <summary>给不透明语义色加 HUD 骨架层浓度</summary>
    private static Windows.UI.Color WithAlpha(Windows.UI.Color color, byte alpha) =>
        Windows.UI.Color.FromArgb(alpha, color.R, color.G, color.B);

    /// <summary>设置窗口圆角：先按 DWM 属性取系统圆角（DWMWA_WINDOW_CORNER_PREFERENCE=33），
    /// 再用窗口区域裁出更大的自定义圆角（系统圆角固定 8px、观感偏方）。
    /// DWMWCP_ROUND(2)=圆角、DONOTROUND(1)=直角。仅 Windows 11（Build 22000+）生效，
    /// Win10 会静默忽略该属性、自动保持直角——与 mac 铺满普通窗口的圆角观感对齐。
    /// 只对非最大化的普通窗口有效，所以进入系统全屏时必须切回 DONOTROUND。</summary>
    private void ApplyWindowCorners(bool round)
    {
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        var preference = round ? DWMWCP_ROUND : DWMWCP_DONOTROUND;
        DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE,
            ref preference, sizeof(int));
        ApplyWindowRounding(round);
    }

    private const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
    private const int DWMWCP_DONOTROUND = 1;
    private const int DWMWCP_ROUND = 2;

    /// <summary>设置窗口边框与深色边框：
    /// - DWMWA_USE_IMMERSIVE_DARK_MODE=20（Win10 2004+）让 DWM 按深色画非客户区；
    /// - DWMWA_BORDER_COLOR=34（Win11 22000+）直接把边框染成给定 COLORREF。
    /// 扩展标题栏后 DWM 仍在客户区外描一圈边框，不设时它按系统默认取亮白——
    /// 深色 HUD 上就是那一圈刺眼的白边。取顶栏底色，与自绘顶栏连成一片。
    /// 属性按系统版本各取所需，不支持的版本静默忽略（Win10 只有深色模式兜底）。</summary>
    private void ApplyWindowBorderColor()
    {
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        if (hwnd == IntPtr.Zero)
        {
            return;
        }
        var useDark = IsDark ? 1 : 0;
        DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref useDark, sizeof(int));
        var palette = ThemeTokens.For(IsDark);
        // COLORREF 的字节序是 0x00BBGGRR，不是 ARGB；边框不吃透明度，取实色
        var border = palette.TitleBar.R | (palette.TitleBar.G << 8) | (palette.TitleBar.B << 16);
        DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, ref border, sizeof(int));
    }

    private const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
    private const int DWMWA_BORDER_COLOR = 34;

    /// <summary>窗口圆角半径（逻辑像素）。DWM 的系统圆角固定 8px 且没有调大接口，
    /// 要更圆只能自己按窗口区域裁剪。</summary>
    private const double WindowCornerRadius = 16;

    /// <summary>按圆角半径裁剪整个窗口区域：Win11 的 DWMWCP_ROUND 固定 8px、
    /// 观感偏方，这里用 SetWindowRgn + 圆角矩形区域裁出更大的圆角，
    /// 顺带把 DWM 在客户区外画的那圈边框一起裁掉。
    /// 区域坐标是物理像素，须按窗口 DPI 换算；窗口尺寸变化后必须重设（区域不跟随缩放）。
    /// 代价：形状窗口不再有 DWM 投影与圆角动画。</summary>
    private void ApplyWindowRounding(bool round)
    {
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        if (hwnd == IntPtr.Zero)
        {
            return;
        }
        if (!round)
        {
            // 传 IntPtr.Zero 清除区域，恢复整块矩形（真全屏时用）
            SetWindowRgn(hwnd, IntPtr.Zero, true);
            return;
        }
        // 真全屏要占满整块屏幕，裁剪圆角会在四角露出下层窗口
        if (AppWindow.Presenter.Kind == AppWindowPresenterKind.FullScreen)
        {
            return;
        }
        if (!GetWindowRect(hwnd, out var rect))
        {
            return;
        }
        var dpi = GetDpiForWindow(hwnd);
        var radius = (int)Math.Round(WindowCornerRadius * dpi / 96.0);
        var diameter = radius * 2;
        // CreateRoundRectRgn 的 right/bottom 是开区间，+1 才不丢最后一列像素
        var region = CreateRoundRectRgn(0, 0, rect.Right - rect.Left + 1,
            rect.Bottom - rect.Top + 1, diameter, diameter);
        if (region == IntPtr.Zero)
        {
            return;
        }
        // SetWindowRgn 成功后区域所有权归系统，不能再 DeleteObject；失败才自行释放
        if (SetWindowRgn(hwnd, region, true) == 0)
        {
            DeleteObject(region);
        }
    }

    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    private struct Win32Rect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr hWnd, out Win32Rect rect);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr hWnd);

    [System.Runtime.InteropServices.DllImport("gdi32.dll")]
    private static extern IntPtr CreateRoundRectRgn(int left, int top, int right,
        int bottom, int ellipseWidth, int ellipseHeight);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern int SetWindowRgn(IntPtr hWnd, IntPtr hRgn, bool redraw);

    [System.Runtime.InteropServices.DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr hObject);

    [System.Runtime.InteropServices.DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute,
        ref int newValue, int valueSize);

    /// <summary>去掉系统标题栏（隐藏原生最小化/最大化/关闭按钮与标题），由自绘的
    /// 三色药丸顶栏接管。用 Win32 改窗口样式而非 AppWindowTitleBar.ButtonVisibility——
    /// 后者在当前引用的 Windows App SDK 版本里不存在。</summary>
    private void HideNativeTitleBar()
    {
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        var style = GetWindowLongPtr(hwnd, GWL_STYLE).ToInt64();
        style &= ~(long)WS_CAPTION;
        SetWindowLongPtr(hwnd, GWL_STYLE, new IntPtr(style));
        // 通知系统窗口样式已变，让边框/非客户区重算
        SetWindowPos(hwnd, IntPtr.Zero, 0, 0, 0, 0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);
    }

    private const int GWL_STYLE = -16;
    private const long WS_CAPTION = 0x00C00000L; // WS_BORDER | WS_DLGFRAME
    private const uint SWP_NOSIZE = 0x0001;
    private const uint SWP_NOMOVE = 0x0002;
    private const uint SWP_NOZORDER = 0x0004;
    private const uint SWP_FRAMECHANGED = 0x0020;

    [System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    private static extern IntPtr GetWindowLongPtr(IntPtr hWnd, int nIndex);

    [System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")]
    private static extern IntPtr SetWindowLongPtr(IntPtr hWnd, int nIndex, IntPtr dwNewLong);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter,
        int x, int y, int cx, int cy, uint uFlags);
}

/// <summary>页面导航参数：状态、路由标签、宿主窗口（供主题与唤窗）。</summary>
public sealed record PageContext(AppState State, string Tag, MainWindow Window);
