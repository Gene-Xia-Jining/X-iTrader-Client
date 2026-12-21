using System.Linq;

namespace XTrader.Shell.Core;

/// <summary>
/// 应用图标候选：与 mac 壳 AppIconCandidate 一一对应，标题逐字一致。
///
/// 图标素材由 mac-swift/tools/generate_app_icons.swift 自绘生成（不使用字体/SF Symbol 字形）：
/// - Assets/app-icons/&lt;id&gt;.ico —— 白底圆角方块 + 彩色符号多尺寸图标，供 AppWindow.SetIcon
///   （任务栏 / 标题栏 / Alt-Tab）使用；
/// - Assets/app-icons/&lt;id&gt;-tray.ico —— 透明底彩色多尺寸图标，供系统托盘 HICON 使用
///   （托盘保持透明底原样，不加白底）；
/// - Assets/app-icons/&lt;id&gt;.png —— 白底圆角方块彩色预览，供设置页网格展示。
/// 应用图标与服务器 / X-Ai-Agent 设置页统一为「白底圆角方块 + 彩色符号本体」
/// （白底占画布 80%、圆角 22.5%、四周透明留边，符号占画布 52%）。
///
/// 偏好存 ShellPrefs（window.appIcon），启动时由 MainWindow 恢复，选中时立即应用
/// 主窗口图标与托盘图标。这里只做「id → 路径 + 偏好」的映射，不碰 UI。
/// </summary>
internal static class AppIconCatalog
{
    /// <summary>偏好键：与 mac 壳 window.appIcon.v1 对应（Windows 侧不升版本，直接存 id）。</summary>
    internal const string PrefKey = "window.appIcon";

    /// <summary>默认图标 id（与 mac 壳 AppIconCandidate.fallback 一致）。</summary>
    internal const string FallbackId = "trendup";

    internal sealed record Candidate(string Id, string Title);

    /// <summary>20 枚候选，顺序与 mac 壳 AppIconCandidate.allCases 一致。</summary>
    internal static readonly IReadOnlyList<Candidate> All = new[]
    {
        new Candidate("candlestick", "K线"),
        new Candidate("coins", "金币"),
        new Candidate("balance", "天平"),
        new Candidate("moneybag", "钱袋"),
        new Candidate("rocket", "火箭"),
        new Candidate("calculator", "计算"),
        new Candidate("ledger", "账簿"),
        new Candidate("passbook", "存折"),
        new Candidate("trophy", "奖杯"),
        new Candidate("key", "密钥"),
        new Candidate("bulb", "灵感"),
        new Candidate("hourglass", "沙漏"),
        new Candidate("calendar", "日历"),
        new Candidate("chartboard", "图表"),
        new Candidate("creditcard", "银行卡"),
        new Candidate("vault", "保险箱"),
        new Candidate("gavel", "锤子"),
        new Candidate("telescope", "望远镜"),
        new Candidate("anchor", "锚"),
        new Candidate("trendup", "上升"),
    };

    /// <summary>默认图标改成「上升」的一次性迁移标记（0.7.117，原默认「灯塔」候选已移除）。</summary>
    private const string DefaultMovedKey = "window.appIcon.defaultMovedToTrendUp.v2";

    /// <summary>迁移前的旧默认值：最早默认 K线，0.9.32 起默认灯塔。</summary>
    private static readonly string[] LegacyDefaultIds = { "candlestick", "lighthouse" };

    /// <summary>读取偏好；存档 id 不在候选列表内时回退默认。返回候选表里的规范 id。</summary>
    internal static string CurrentId()
    {
        MigrateLegacyDefaultIfNeeded();
        return Find(ShellPrefs.Get(PrefKey))?.Id ?? FallbackId;
    }

    /// <summary>
    /// 默认图标换成「上升」后的一次性迁移：只有仍停在旧默认（K线 / 灯塔）的存档跟着改；
    /// 迁完落标记，用户之后手动选回旧图标不会被再次覆盖。
    /// 「灯塔」候选已移除，存档仍是 lighthouse 时 Find 返回 null，CurrentId 自然回退默认「上升」。
    /// </summary>
    private static void MigrateLegacyDefaultIfNeeded()
    {
        if (ShellPrefs.Get(DefaultMovedKey) is not null)
        {
            return;
        }
        var saved = Find(ShellPrefs.Get(PrefKey));
        if (saved is not null && LegacyDefaultIds.Contains(saved.Id, StringComparer.OrdinalIgnoreCase))
        {
            ShellPrefs.Set(PrefKey, FallbackId);
        }
        ShellPrefs.Set(DefaultMovedKey, "1");
    }

    /// <summary>选中即落盘，返回是否真的变了（避免重复应用）。</summary>
    internal static bool Select(string id)
    {
        if (Find(id) is null || CurrentId() == id)
        {
            return false;
        }
        ShellPrefs.Set(PrefKey, id);
        return true;
    }

    /// <summary>候选是否存在（大小写不敏感，存档容错）。</summary>
    internal static Candidate? Find(string? id) =>
        id is null ? null : All.FirstOrDefault(c =>
            string.Equals(c.Id, id, StringComparison.OrdinalIgnoreCase));

    /// <summary>应用图标 ICO 完整路径（白底圆角方块，unpackaged 下 assets 随产物拷到根级 Assets 目录）。</summary>
    internal static string IcoPath(string id) =>
        Path.Combine(AppContext.BaseDirectory, "Assets", "app-icons", id + ".ico");

    /// <summary>托盘 ICO 完整路径（透明底彩色符号，不加白底；与 mac 菜单栏同口径保持透明底原样）。</summary>
    internal static string TrayIcoPath(string id) =>
        Path.Combine(AppContext.BaseDirectory, "Assets", "app-icons", id + "-tray.ico");

    /// <summary>预览 PNG 的 file:// URI（WinUI BitmapImage 从文件加载）。</summary>
    internal static string PreviewUri(string id) =>
        new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "app-icons", id + ".png")).AbsoluteUri;
}
