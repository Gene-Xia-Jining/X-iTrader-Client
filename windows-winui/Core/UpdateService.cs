using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net.Http;
using System.Reflection;
using System.Text.Json;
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
/// Windows 的替换由随包 Setup.exe 的 `--apply &lt;staging&gt;` 分支完成：壳把 Setup.exe
/// 复制到 %TEMP% 再启动临时副本，这样执行替换的进程不在安装目录内运行，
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
    private const string ReleasesApi = $"https://api.github.com/repos/{GithubRepo}/releases/latest";
    private const string ReleasePage = $"https://github.com/{GithubRepo}/releases/latest";
    private const string DefaultLocalSource = "/Users/xiajining/Desktop/Dev/X-iTrader";
    private const string ShellExe = "X-iTrader.exe";
    private const string SetupExe = "Setup.exe";

    private readonly HttpClient _http = new();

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

        // 校验解压结果：根级必须有壳 X-iTrader.exe（否则不是有效的全量包）
        if (!File.Exists(Path.Combine(extractRoot, ShellExe)))
        {
            throw new InvalidOperationException("更新包中未找到 X-iTrader.exe");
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
    /// 启动 Setup.exe 临时副本执行替换（--apply &lt;staging&gt;），返回后调用方应尽快退出壳。
    /// Setup.exe 会等待旧壳退出、swap 目录、拉起新壳。
    /// </summary>
    internal void ApplyAndRelaunch(string stagedDir)
    {
        var installRoot = InstallRoot();
        if (installRoot is null)
        {
            throw new InvalidOperationException("无法定位当前安装位置");
        }
        var setupSrc = Path.Combine(installRoot, SetupExe);
        if (!File.Exists(setupSrc))
        {
            throw new InvalidOperationException($"未找到 {SetupExe}");
        }

        // 复制到 %TEMP%：执行替换的进程不在安装目录内运行，避免 Windows 锁定
        var helperDir = Path.Combine(Path.GetTempPath(), $"xtrader-update-{Guid.NewGuid():N}");
        Directory.CreateDirectory(helperDir);
        var setupCopy = Path.Combine(helperDir, SetupExe);
        File.Copy(setupSrc, setupCopy, overwrite: true);

        var psi = new ProcessStartInfo
        {
            FileName = setupCopy,
            Arguments = $"--apply \"{stagedDir}\" --root \"{installRoot}\"",
            UseShellExecute = false,
            CreateNoWindow = true,
            WorkingDirectory = helperDir,
        };
        Process.Start(psi);
    }

    /// <summary>安装根：根级 X-iTrader.exe 所在目录（AppContext.BaseDirectory）。</summary>
    internal static string? InstallRoot()
    {
        var dir = AppContext.BaseDirectory;
        return File.Exists(Path.Combine(dir, ShellExe)) ? dir : null;
    }

    /// <summary>当前安装根路径（公开给调用方做暂存/清理）。</summary>
    internal static string? CurrentInstallRoot => InstallRoot();

    // -------- GitHub / 本地源 --------

    private async Task<CheckResult> FetchLatestReleaseAsync(bool silent, CancellationToken ct)
    {
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, ReleasesApi);
            req.Headers.TryAddWithoutValidation("Accept", "application/vnd.github+json");
            using var resp = await _http.SendAsync(req, ct);
            var status = (int)resp.StatusCode;
            if (status == 403 && resp.Headers.TryGetValues("x-ratelimit-remaining", out var remain)
                && remain.FirstOrDefault() == "0")
            {
                var resetAt = 0;
                if (resp.Headers.TryGetValues("x-ratelimit-reset", out var resetVals))
                {
                    _ = int.TryParse(resetVals.FirstOrDefault(), out resetAt);
                }
                return new CheckResult.RateLimited(RateLimitMessage(resetAt), ReleasePage);
            }
            resp.EnsureSuccessStatusCode();
            var body = await resp.Content.ReadAsStringAsync(ct);
            using var doc = JsonDocument.Parse(body);
            var root = doc.RootElement;
            var version = root.TryGetProperty("tag_name", out var tag) ? tag.GetString() ?? "" : "";
            if (version.Length == 0)
            {
                return silent ? new CheckResult.Error("未找到可用的更新包") : new CheckResult.None("未找到可用的更新包");
            }
            if (!root.TryGetProperty("assets", out var assets) || assets.ValueKind != JsonValueKind.Array)
            {
                return silent ? new CheckResult.Error("未找到 Windows 更新包") : new CheckResult.None("未找到 Windows 更新包");
            }
            foreach (var asset in assets.EnumerateArray())
            {
                var name = asset.TryGetProperty("name", out var n) ? n.GetString() ?? "" : "";
                var url = asset.TryGetProperty("browser_download_url", out var u) ? u.GetString() ?? "" : "";
                if (name.Length == 0 || url.Length == 0)
                {
                    continue;
                }
                var lower = name.ToLowerInvariant();
                if (lower.EndsWith(".zip") && lower.Contains("windows"))
                {
                    return ResultFor(new Release(version, url), AppVersion);
                }
            }
            return silent ? new CheckResult.Error("未找到 Windows 更新包") : new CheckResult.None("未找到 Windows 更新包");
        }
        catch (Exception ex)
        {
            return new CheckResult.Error(ex.Message);
        }
    }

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

    private static string RateLimitMessage(int resetAt)
    {
        const string baseMsg = "GitHub 更新接口匿名请求额度已用尽，请到下载页手动下载安装，或等待额度恢复后再试。";
        if (resetAt <= 0)
        {
            return baseMsg;
        }
        var beijing = DateTimeOffset.FromUnixTimeSeconds(resetAt).ToOffset(TimeSpan.FromHours(8));
        return $"{baseMsg}\n额度预计于北京时间 {beijing:HH:mm} 恢复。";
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
