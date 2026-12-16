using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace XTrader.Shell.Core;

/// <summary>
/// 运行时最新版本的在线发现。
///
/// <c>runtime-plan.json</c> 是构建期写死的精确版本（含 sha256），只能装那一个
/// 版本。运行时只设最低要求、可以装最新，于是这里在启动检查时顺带问一次上游：
/// 拿 python-build-standalone 的最新 release tag，再从该 release 的
/// <c>SHA256SUMS</c> 里挑出平台匹配、3.14.x 里补丁号最大的资产。
///
/// 为什么不用 GitHub API：<c>/releases/latest</c> 的 JSON 接口按 IP 限流
/// （实测直接 403），而 release 页面重定向与 <c>SHA256SUMS</c> 是普通下载链接，
/// 不受影响。
///
/// 校验链保持完整：sha256 取自同一 release 的 <c>SHA256SUMS</c>，与资产同源。
/// </summary>
internal static class RuntimeDiscovery
{
    private const string LatestReleaseUrl =
        "https://github.com/astral-sh/python-build-standalone/releases/latest";
    private const string DownloadBase =
        "https://github.com/astral-sh/python-build-standalone/releases/download";

    /// <summary>查一次最新运行时。失败返回 null，调用方退回包内清单的精确版本。</summary>
    internal static async Task<RuntimePlanEntry?> DiscoverLatestAsync(
        string minimum, CancellationToken ct = default)
    {
        try
        {
            var tag = await LatestTagAsync(ct);
            if (tag is null)
            {
                return null;
            }
            var sums = await FetchSumsAsync(tag, ct);
            if (sums is null)
            {
                return null;
            }

            var platform = PlatformSuffix();
            var minor = MinorPrefix(minimum);
            var pattern = new Regex(
                $@"^cpython-(\d+\.\d+\.\d+)\+[^-]+-{Regex.Escape(platform)}-install_only\.tar\.gz$",
                RegexOptions.CultureInvariant);

            (string Version, string Sha, string Asset)? best = null;
            foreach (var (sha, asset) in sums)
            {
                var match = pattern.Match(asset);
                if (!match.Success)
                {
                    continue;
                }
                var version = match.Groups[1].Value;
                // 只收同一 minor 且不低于最低要求的版本
                if (MinorPrefix(version) != minor
                    || PackageRequirement.CompareVersions(version, minimum) < 0)
                {
                    continue;
                }
                if (best is { } current
                    && PackageRequirement.CompareVersions(version, current.Version) <= 0)
                {
                    continue;
                }
                best = (version, sha, asset);
            }

            if (best is not { } chosen)
            {
                return null;
            }
            var url = $"{DownloadBase}/{tag}/{chosen.Asset}";
            var bytes = await RemoteSizeAsync(url, ct);
            return new RuntimePlanEntry
            {
                Version = chosen.Version,
                Url = url,
                Sha256 = chosen.Sha,
                Bytes = bytes,
                TopLevel = "python",
            };
        }
        catch
        {
            // 网络不可用/解析失败都只是「发现失败」，不影响用包内清单安装
            return null;
        }
    }

    /// <summary>从 <c>/releases/latest</c> 的 302 Location 里取末段 tag。</summary>
    /// <remarks>
    /// 不让 HttpClient 自动跟随重定向：.NET 在内部重定向时不会更新
    /// <c>RequestMessage.RequestUri</c>，跟随之后读到的还是原始 URL，拿不到 tag。
    /// 因此手动关掉自动跟随，直接读 Location 头。
    /// </remarks>
    private static async Task<string?> LatestTagAsync(CancellationToken ct)
    {
        using var handler = new HttpClientHandler { AllowAutoRedirect = false };
        using var http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(30) };
        using var resp = await http.GetAsync(LatestReleaseUrl, ct);
        var location = resp.Headers.Location?.ToString();
        if (string.IsNullOrEmpty(location))
        {
            return null;
        }
        var tag = location!.TrimEnd('/').Split('/').LastOrDefault();
        return string.IsNullOrEmpty(tag) || tag == "latest" ? null : tag;
    }

    /// <summary><c>SHA256SUMS</c> 每行 <c>&lt;sha256&gt;  &lt;文件名&gt;</c>。</summary>
    private static async Task<List<(string Sha, string Asset)>?> FetchSumsAsync(
        string tag, CancellationToken ct)
    {
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(60) };
        var text = await http.GetStringAsync($"{DownloadBase}/{tag}/SHA256SUMS", ct);
        var pairs = new List<(string, string)>();
        foreach (var raw in text.Split('\n'))
        {
            var parts = raw.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length == 2)
            {
                pairs.Add((parts[0], parts[1]));
            }
        }
        return pairs.Count == 0 ? null : pairs;
    }

    /// <summary>资产体积：HEAD 响应里的 Content-Length；拿不到按 0 处理（仅影响显示）。</summary>
    private static async Task<long> RemoteSizeAsync(string url, CancellationToken ct)
    {
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
        using var req = new HttpRequestMessage(HttpMethod.Head, url);
        using var resp = await http.SendAsync(req, ct);
        return resp.Content.Headers.ContentLength ?? 0;
    }

    /// <summary>python-build-standalone 的资产平台段。</summary>
    private static string PlatformSuffix()
    {
        return Environment.Is64BitOperatingSystem ? "x86_64-pc-windows-msvc" : "i686-pc-windows-msvc";
    }

    private static string MinorPrefix(string version)
    {
        var parts = version.Split('.');
        return parts.Length >= 2 ? $"{parts[0]}.{parts[1]}" : version;
    }
}
