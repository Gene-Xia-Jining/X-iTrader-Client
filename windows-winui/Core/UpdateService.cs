using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net.Http;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace XTrader.Shell.Core;

/// <summary>
/// 应用自动更新（壳侧）。
///
/// 后端已不参与更新：检查、下载、解压、替换安装物、拉起新壳全部在壳侧完成。
/// 更新源沿用后端旧行为——本地目录优先（默认 ~/Desktop/Dev/X-iTrader，
/// 可用 ITRADER_UPDATE_SOURCE 覆盖），命中即返回，否则查 GitHub Releases。
///
/// Windows 的替换由随包引导器 X-iTrader.exe 的 `--apply &lt;staging&gt;` 分支完成：壳把
/// 引导器复制到 %TEMP% 再启动临时副本，这样执行替换的进程不在安装目录内运行，
/// 规避「运行中的 exe 被系统锁定」这一 Windows 全量更新失败根因。
/// </summary>
internal sealed class UpdateService
{
    internal sealed record Release(string Version, string FullUrl);

    internal abstract record CheckResult
    {
        internal sealed record Available(string Version, string FullUrl) : CheckResult;
        internal sealed record Latest(string Message) : CheckResult;
        internal sealed record RateLimited(string Message, string DownloadUrl) : CheckResult;
        internal sealed record None(string Message) : CheckResult;
        internal sealed record Error(string Message) : CheckResult;
    }

    private const string GithubRepo = "Gene-Xia-Jining/X-iTrader-Client";
    // 不用 api.github.com 的 /releases/latest JSON 接口：缺 User-Agent 一律 403，
    // 且按出口 IP 匿名限流（每小时 60 次，共享出口很容易打满）。改走 github.com
    // 普通页面（与 RuntimeDiscovery 同一取舍）：/releases/latest 的 302 Location
    // 尾段即最新 tag，资产列表从 releases/expanded_assets/{tag} 的 HTML 解析。
    private const string ReleasesPage = $"https://github.com/{GithubRepo}/releases";
    private const string ReleasePage = $"{ReleasesPage}/latest";
    private const string DefaultLocalSource = "/Users/xiajining/Desktop/Dev/X-iTrader";
    /// <summary>根级引导器：用户日常双击的入口，也是 --apply 替换的执行者。</summary>
    private const string LauncherExe = "X-iTrader.exe";
    /// <summary>真正的壳程序（本进程）：随引导器拉起，不进日常双击路径。</summary>
    private const string ShellExe = "X-iTrader-Shell.exe";

    private readonly HttpClient _http = CreateClient(TimeSpan.FromSeconds(100), allowAutoRedirect: true);

    /// <summary>
    /// 建一个带 User-Agent 的 HttpClient：GitHub 要求所有请求带 UA（缺了直接 403），
    /// 下载重定向到 release-assets 时同样带上，避免被中间网关拦截。
    /// </summary>
    private static HttpClient CreateClient(TimeSpan timeout, bool allowAutoRedirect)
    {
        // 自动重定向后 .NET 不更新 RequestMessage.RequestUri（同 RuntimeDiscovery），
        // 所以取 Location 的调用要显式关掉重定向。
        var handler = new HttpClientHandler { AllowAutoRedirect = allowAutoRedirect };
        var client = new HttpClient(handler) { Timeout = timeout };
        var version = AppVersion;
        client.DefaultRequestHeaders.UserAgent.ParseAdd(
            string.IsNullOrEmpty(version) ? "X-iTrader-Client" : $"X-iTrader-Client/{version}");
        return client;
    }

    internal static string AppVersion =>
        typeof(UpdateService).Assembly
            .GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion
            ?.Split('+')[0]
        ?? typeof(UpdateService).Assembly.GetName().Version?.ToString(3)
        ?? "";

    /// <summary>检查最新 Release。本地源优先，命中就不碰网络。</summary>
    internal async Task<CheckResult> CheckAsync(bool silent, CancellationToken ct = default)
    {
        var source = (Environment.GetEnvironmentVariable("ITRADER_UPDATE_SOURCE") ?? "")
            .Trim();
        var folder = source.Length == 0 ? DefaultLocalSource : source;
        if (folder.Length > 0 && Directory.Exists(folder))
        {
            var local = FindLatestInFolder(folder);
            if (local is not null)
            {
                return ResultFor(local, AppVersion);
            }
        }
        return await FetchLatestReleaseAsync(silent, ct);
    }

    private static CheckResult ResultFor(Release release, string current)
    {
        return CompareVersions(release.Version, current) > 0
            ? new CheckResult.Available(release.Version, release.FullUrl)
            : new CheckResult.Latest($"已是最新版本（{current}）");
    }

    /// <summary>下载/复制安装物并解压成可直接替换的程序目录，返回其路径。</summary>
    internal async Task<string> DownloadAndStageAsync(
        string fullUrl, Action<double> progress, CancellationToken ct = default)
    {
        var stageRoot = Path.Combine(AppPaths.DataRoot, "data", "update");
        Directory.CreateDirectory(stageRoot);
        var tmp = Path.Combine(stageRoot, $"stage-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmp);

        var isLocalFile = fullUrl.StartsWith("file://", StringComparison.OrdinalIgnoreCase)
            || File.Exists(fullUrl);
        string archive;
        if (isLocalFile)
        {
            var localPath = fullUrl.StartsWith("file://", StringComparison.OrdinalIgnoreCase)
                ? new Uri(fullUrl).LocalPath
                : fullUrl;
            archive = Path.Combine(tmp, "update.zip");
            File.Copy(localPath, archive, overwrite: true);
            progress(1.0);
        }
        else
        {
            archive = Path.Combine(tmp, "update.zip");
            await DownloadWithProgressAsync(fullUrl, archive, progress, ct);
        }

        var extractRoot = Path.Combine(tmp, "stage");
        Directory.CreateDirectory(extractRoot);
        ExtractZipSafely(archive, extractRoot);

        // 校验解压结果：根级必须有引导器与壳（否则不是有效的全量包）
        if (!File.Exists(Path.Combine(extractRoot, LauncherExe)))
        {
            throw new InvalidOperationException("更新包中未找到 X-iTrader.exe");
        }
        if (!File.Exists(Path.Combine(extractRoot, ShellExe)))
        {
            throw new InvalidOperationException("更新包中未找到 X-iTrader-Shell.exe");
        }
        return extractRoot;
    }

    private async Task DownloadWithProgressAsync(
        string url, string destination, Action<double> progress, CancellationToken ct)
    {
        using var resp = await _http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, ct);
        resp.EnsureSuccessStatusCode();
        var total = resp.Content.Headers.ContentLength ?? 0;
        await using var input = await resp.Content.ReadAsStreamAsync(ct);
        await using var output = File.Create(destination);
        var buffer = new byte[81920];
        long received = 0;
        int read;
        while ((read = await input.ReadAsync(buffer, ct)) > 0)
        {
            await output.WriteAsync(buffer.AsMemory(0, read), ct);
            received += read;
            if (total > 0)
            {
                progress(Math.Min(1.0, (double)received / total));
            }
        }
        progress(1.0);
    }

    /// <summary>
    /// 启动引导器临时副本执行替换（--apply &lt;staging&gt;），返回后调用方应尽快退出壳。
    /// 引导器会等待旧壳退出、swap 目录、拉起新引导器（再由它静默拉起新壳）。
    /// </summary>
    internal void ApplyAndRelaunch(string stagedDir)
    {
        var installRoot = InstallRoot();
        if (installRoot is null)
        {
            throw new InvalidOperationException("无法定位当前安装位置");
        }
        // 尾部分隔符必须去掉：AppContext.BaseDirectory 以 '\' 结尾，拼进带引号的
        // 命令行会形成 "\\\\"，CommandLineToArgvW 把转义后的引号当作字面量，
        // 导致 --root 参数被截断、引导器报「无法定位当前安装目录」。
        var installRootArg = Path.TrimEndingDirectorySeparator(installRoot);
        var launcherSrc = Path.Combine(installRoot, LauncherExe);
        if (!File.Exists(launcherSrc))
        {
            throw new InvalidOperationException($"未找到 {LauncherExe}");
        }

        // 复制到 %TEMP%：执行替换的进程不在安装目录内运行，避免 Windows 锁定
        var helperDir = Path.Combine(Path.GetTempPath(), $"xtrader-update-{Guid.NewGuid():N}");
        Directory.CreateDirectory(helperDir);
        var launcherCopy = Path.Combine(helperDir, LauncherExe);
        File.Copy(launcherSrc, launcherCopy, overwrite: true);

        var psi = new ProcessStartInfo
        {
            FileName = launcherCopy,
            Arguments = $"--apply \"{stagedDir}\" --root \"{installRootArg}\"",
            UseShellExecute = false,
            CreateNoWindow = true,
            WorkingDirectory = helperDir,
        };
        var proc = Process.Start(psi);
        if (proc is not null)
        {
            try
            {
                // 旧壳即将退出，显式把前台激活权转交给 --apply 临时副本，
                // 再由临时副本经新引导器一路传给新版壳，避免更新重启后新窗口落在后台。
                if (proc.Id > 0)
                {
                    AllowSetForegroundWindow((uint)proc.Id);
                }
            }
            catch
            {
                // 尽力转交前台权限，失败不影响替换流程
            }
            proc.Dispose();
        }
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool AllowSetForegroundWindow(uint dwProcessId);

    /// <summary>安装根：根级同时有引导器与壳的目录（AppContext.BaseDirectory）。</summary>
    internal static string? InstallRoot()
    {
        var dir = AppContext.BaseDirectory;
        return File.Exists(Path.Combine(dir, LauncherExe)) && File.Exists(Path.Combine(dir, ShellExe))
            ? dir
            : null;
    }

    /// <summary>当前安装根路径（公开给调用方做暂存/清理）。</summary>
    internal static string? CurrentInstallRoot => InstallRoot();

    // -------- GitHub / 本地源 --------

    private async Task<CheckResult> FetchLatestReleaseAsync(bool silent, CancellationToken ct)
    {
        try
        {
            var tag = await FetchLatestTagAsync(ct);
            if (string.IsNullOrEmpty(tag))
            {
                return silent ? new CheckResult.Error("未找到可用的更新包") : new CheckResult.None("未找到可用的更新包");
            }
            var url = await FindWindowsAssetUrlAsync(tag, ct);
            if (string.IsNullOrEmpty(url))
            {
                return silent ? new CheckResult.Error("未找到 Windows 更新包") : new CheckResult.None("未找到 Windows 更新包");
            }
            return ResultFor(new Release(tag, url), AppVersion);
        }
        catch (Exception ex)
        {
            return new CheckResult.Error(ex.Message);
        }
    }

    /// <summary>从 /releases/latest 的 302 Location 里取末段 tag。</summary>
    private async Task<string?> FetchLatestTagAsync(CancellationToken ct)
    {
        using var http = CreateClient(TimeSpan.FromSeconds(30), allowAutoRedirect: false);
        using var resp = await http.GetAsync(ReleasePage, ct);
        var location = resp.Headers.Location?.ToString();
        if (string.IsNullOrEmpty(location))
        {
            return null;
        }
        const string tagMarker = "/releases/tag/";
        var index = location.IndexOf(tagMarker, StringComparison.Ordinal);
        if (index < 0)
        {
            return null;
        }
        var tag = location[(index + tagMarker.Length)..].TrimEnd('/');
        return tag.Length == 0 ? null : Uri.UnescapeDataString(tag);
    }

    /// <summary>
    /// 从 releases/expanded_assets/{tag} 的 HTML 里取 Windows 全量包地址。
    /// 页面里的链接是仓库相对路径（/Gene-…/releases/download/{tag}/{asset}），
    /// 补成绝对地址给下载与进度展示用。
    /// </summary>
    private async Task<string?> FindWindowsAssetUrlAsync(string tag, CancellationToken ct)
    {
        using var resp = await _http.GetAsync(
            $"{ReleasesPage}/expanded_assets/{Uri.EscapeDataString(tag)}", ct);
        resp.EnsureSuccessStatusCode();
        var html = await resp.Content.ReadAsStringAsync(ct);
        foreach (Match match in AssetLinkRegex.Matches(html))
        {
            var href = match.Groups[1].Value;
            var fileName = href.Split('/').LastOrDefault() ?? "";
            if (!fileName.Contains("windows", StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }
            return href.StartsWith("http", StringComparison.OrdinalIgnoreCase)
                ? href
                : $"https://github.com{href}";
        }
        return null;
    }

    private static readonly Regex AssetLinkRegex = new(
        @"href=""([^""]*?/releases/download/[^""]+?\.zip)""",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    /// <summary>从本地目录扫描最新 Windows zip（文件名含版本号）。</summary>
    internal static Release? FindLatestInFolder(string folder)
    {
        if (!Directory.Exists(folder))
        {
            return null;
        }
        Release? best = null;
        foreach (var path in Directory.EnumerateFiles(folder, "*.zip"))
        {
            var name = Path.GetFileName(path);
            if (!name.ToLowerInvariant().Contains("x-itrader-client"))
            {
                continue;
            }
            var version = ParseVersionFromName(name);
            if (version is null)
            {
                continue;
            }
            if (best is null || CompareVersions(version, best.Version) > 0)
            {
                best = new Release(version, path);
            }
        }
        return best;
    }

    private static string? ParseVersionFromName(string name)
    {
        // X-iTrader-Client-0.7.46-Windows.zip / x-itrader-client_0.7.46_windows.zip
        var lower = name.ToLowerInvariant();
        var idx = lower.IndexOf("x-itrader-client", StringComparison.Ordinal);
        if (idx < 0)
        {
            return null;
        }
        var rest = name[(idx + "x-itrader-client".Length)..].TrimStart('-', '_', 'v', 'V');
        var digits = new List<char>();
        var started = false;
        foreach (var ch in rest)
        {
            if (char.IsDigit(ch) || (ch == '.' && started))
            {
                digits.Add(ch);
                started = true;
            }
            else if (started)
            {
                break;
            }
        }
        var text = new string(digits.ToArray()).Trim('.');
        return text.Length == 0 ? null : text;
    }

    private static int CompareVersions(string a, string b)
    {
        var sa = a.Split('.');
        var sb = b.Split('.');
        var n = Math.Max(sa.Length, sb.Length);
        for (var i = 0; i < n; i++)
        {
            var va = i < sa.Length ? sa[i] : "";
            var vb = i < sb.Length ? sb[i] : "";
            var ia = int.TryParse(va, out var x) ? x : (int?)null;
            var ib = int.TryParse(vb, out var y) ? y : (int?)null;
            if (ia.HasValue && ib.HasValue)
            {
                if (ia.Value != ib.Value) return ia.Value < ib.Value ? -1 : 1;
            }
            else if (ia.HasValue || ib.HasValue)
            {
                return ia.HasValue ? 1 : -1;
            }
            else if (va != vb)
            {
                return string.CompareOrdinal(va, vb) < 0 ? -1 : 1;
            }
        }
        return 0;
    }

    // -------- 安全解压 --------

    /// <summary>Zip Slip 防护：校验每个条目路径都落在 targetRoot 内，再解压。</summary>
    private static void ExtractZipSafely(string archive, string targetRoot)
    {
        var root = Path.GetFullPath(targetRoot);
        using var zip = ZipFile.OpenRead(archive);
        foreach (var entry in zip.Entries)
        {
            var dest = Path.GetFullPath(Path.Combine(root, entry.FullName));
            if (!dest.StartsWith(root + Path.DirectorySeparatorChar, StringComparison.Ordinal)
                && dest != root)
            {
                throw new InvalidOperationException($"压缩包包含非法路径条目: {entry.FullName}");
            }
        }
        zip.ExtractToDirectory(root, overwriteFiles: true);
    }
}
