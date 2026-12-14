using System.Linq;

namespace XTrader.Shell.Core;

/// <summary>
/// 应用图标候选：与 mac 壳 AppIconCandidate 一一对应，标题逐字一致。
///
/// 图标素材由 specs/generate_app_icons.py 自绘生成（不使用字体/SF Symbol 字形）：
/// - Assets/app-icons/&lt;id&gt;.ico —— 无底板多尺寸图标，供 AppWindow.SetIcon（任务栏 /
///   标题栏 / Alt-Tab）与托盘 HICON 使用；
/// - Assets/app-icons/&lt;id&gt;.png —— 带底板预览，供设置页网格展示。
///
/// 偏好存 ShellPrefs（window.appIcon），启动时由 MainWindow 恢复，选中时立即应用
/// 主窗口图标与托盘图标。这里只做「id → 路径 + 偏好」的映射，不碰 UI。
/// </summary>
internal static class AppIconCatalog
{
    /// <summary>偏好键：与 mac 壳 window.appIcon.v1 对应（Windows 侧不升版本，直接存 id）。</summary>
    internal const string PrefKey = "window.appIcon";

    /// <summary>默认图标 id（与 mac 壳 AppIconCandidate.fallback 一致）。</summary>
    internal const string FallbackId = "gauge";

    internal sealed record Candidate(string Id, string Title);

    /// <summary>20 枚候选，顺序与 mac 壳 AppIconCandidate.allCases 一致。</summary>
    internal static readonly IReadOnlyList<Candidate> All = new[]
    {
        new Candidate("trend-up", "上升"),
        new Candidate("bars", "柱状"),
        new Candidate("bolt", "闪电"),
        new Candidate("target", "靶心"),
        new Candidate("gear", "齿轮"),
        new Candidate("eye", "洞察"),
        new Candidate("swap", "切换"),
        new Candidate("clock", "时钟"),
        new Candidate("gauge", "仪表"),
        new Candidate("arrow-up", "上行"),
        new Candidate("candles", "K线"),
        new Candidate("pie", "占比"),
        new Candidate("wave", "波动"),
        new Candidate("shield", "稳健"),
        new Candidate("star", "精选"),
        new Candidate("doc", "文档"),
        new Candidate("network", "连接"),
        new Candidate("layers", "层级"),
        new Candidate("compass", "导航"),
        new Candidate("cube", "模块"),
    };

    /// <summary>读取偏好；存档 id 不在候选列表内时回退默认。返回候选表里的规范 id。</summary>
    internal static string CurrentId() => Find(ShellPrefs.Get(PrefKey))?.Id ?? FallbackId;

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

    /// <summary>ICO 完整路径（unpackaged 下 assets 随产物拷到根级 Assets 目录）。</summary>
    internal static string IcoPath(string id) =>
        Path.Combine(AppContext.BaseDirectory, "Assets", "app-icons", id + ".ico");

    /// <summary>预览 PNG 的 file:// URI（WinUI BitmapImage 从文件加载）。</summary>
    internal static string PreviewUri(string id) =>
        new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "app-icons", id + ".png")).AbsoluteUri;
}
