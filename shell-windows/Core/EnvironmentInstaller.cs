using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace XTrader.Shell.Core;

/// <summary>运行环境准备阶段。与 macOS 壳的 EnvironmentInstaller.Phase 对齐。</summary>
internal abstract record EnvPhase
{
    public sealed record Idle : EnvPhase;
    public sealed record Checking : EnvPhase;
    /// <summary>缺东西，等待用户确认一次安装；两字段各自可空（缺运行时无法预判依赖）</summary>
    public sealed record NeedsSetup(long? RuntimeBytes, string? DepSummary) : EnvPhase;
    public sealed record Installing : EnvPhase;
    public sealed record Ready : EnvPhase;
    public sealed record Failed(string Message) : EnvPhase;
}

/// <summary>
/// 运行环境准备：检测 → 一键安装（运行时 + 依赖）→ 就绪。
///
/// 运行时与依赖都在包外，首次启动需安装。顺序不能反：检测依赖要跑解释器自带
/// 的 pip，没有运行时连检测都做不了。
/// </summary>
internal sealed class EnvironmentInstaller
{
    private readonly HttpClient _http = new();

    internal EnvPhase Phase { get; private set; } = new EnvPhase.Idle();
    /// <summary>0...1，下载阶段进度；装依赖阶段为 null</summary>
    internal double? Progress { get; private set; }
    internal string Detail { get; private set; } = "";
    internal long PendingDependencyBytes { get; private set; }
    internal string? PythonPath { get; private set; }

    /// <summary>状态变化回调（在调用方线程上触发，UI 负责切回 UI 线程）</summary>
    internal event Action? Changed;

    private static string BackendRoot => Path.Combine(AppContext.BaseDirectory, "backend");

    private void Set(EnvPhase phase, string? detail = null, double? progress = null)
    {
        Phase = phase;
        if (detail is not null) Detail = detail;
        Progress = progress;
        Changed?.Invoke();
    }

    // -------- 检测 --------

    internal async Task CheckAsync(CancellationToken ct = default)
    {
        Set(new EnvPhase.Checking(), "正在检查运行环境…");
        var plan = LoadPlan();
        if (plan is null)
        {
            Set(new EnvPhase.Failed($"包内缺少运行时清单（backend\\{RuntimeEnvironment.ManifestName}），安装包可能不完整。"));
            return;
        }

        PythonPath = RuntimeEnvironment.PythonPath;
        if (PythonPath is null)
        {
            PendingDependencyBytes = 0;
            Set(new EnvPhase.NeedsSetup(plan.Python.Bytes, null), "未安装 Python 运行时");
            return;
        }

        await InspectDependenciesAsync(ct);
    }

    private async Task InspectDependenciesAsync(CancellationToken ct)
    {
        var requirements = Path.Combine(BackendRoot, RuntimeEnvironment.RequirementsName);
        if (!File.Exists(requirements))
        {
            Set(new EnvPhase.Failed($"包内缺少依赖清单（backend\\{RuntimeEnvironment.RequirementsName}），安装包可能不完整。"));
            return;
        }
        Set(new EnvPhase.Checking(), "正在检查依赖…");
        try
        {
            var missing = await PipRunner.MissingPackagesAsync(PythonPath!, requirements, ct);
            if (missing.Count == 0)
            {
                Set(new EnvPhase.Ready(), "运行环境就绪");
            }
            else
            {
                PendingDependencyBytes = missing.DownloadBytes;
                var names = missing.Names.OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToList();
                var preview = string.Join("、", names.Take(3));
                var summary = names.Count <= 3 ? preview : $"{preview} 等 {names.Count} 个包";
                Set(new EnvPhase.NeedsSetup(null, summary), $"缺少 {names.Count} 个依赖");
            }
        }
        catch (Exception e)
        {
            Set(new EnvPhase.Failed($"依赖检测失败：{e.Message}"));
        }
    }

    // -------- 一键安装 --------

    /// <summary>补齐运行环境：运行时（若缺）→ 依赖（若缺）。每步先判是否需要，天然幂等。</summary>
    internal async Task InstallAllAsync(CancellationToken ct = default)
    {
        var plan = LoadPlan();
        if (plan is null)
        {
            Set(new EnvPhase.Failed($"包内缺少运行时清单（backend\\{RuntimeEnvironment.ManifestName}），安装包可能不完整。"));
            return;
        }
        Set(new EnvPhase.Installing(), "正在下载运行时…", 0);
        try
        {
            if (RuntimeEnvironment.PythonPath is null)
            {
                await DownloadRuntimeAsync(plan.Python, ct);
            }

            // 重新解析：刚装完的运行时不能被旧的空值缓存住
            PythonPath = RuntimeEnvironment.PythonPath
                ?? throw new InvalidOperationException("运行时安装后仍无法启动解释器，请重试或检查磁盘空间");

            var requirements = Path.Combine(BackendRoot, RuntimeEnvironment.RequirementsName);
            if (!File.Exists(requirements))
            {
                throw new FileNotFoundException(
                    $"包内缺少依赖清单（backend\\{RuntimeEnvironment.RequirementsName}）");
            }
            Set(new EnvPhase.Installing(), "正在安装依赖…", null);
            await PipRunner.InstallAsync(PythonPath!, requirements, text =>
            {
                Set(new EnvPhase.Installing(), text, null);
            }, ct);

            await CheckAsync(ct);
        }
        catch (Exception e)
        {
            Set(new EnvPhase.Failed($"运行环境安装失败：{e.Message}"), null, null);
        }
    }

    private async Task DownloadRuntimeAsync(RuntimePlanEntry entry, CancellationToken ct)
    {
        var root = RuntimeEnvironment.UvPythonRoot;
        Directory.CreateDirectory(root);
        var tmp = Path.Combine(Path.GetTempPath(), $"xtrader-runtime-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tmp);
        try
        {
            var archive = Path.Combine(tmp, "runtime.zip");
            await DownloadWithProgressAsync(entry.Url, archive, entry.Bytes, ct);

            // 校验
            Set(new EnvPhase.Installing(), "正在校验…", 1);
            var actual = await Sha256Async(archive);
            if (!string.Equals(actual, entry.Sha256, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidOperationException("下载文件校验失败（sha256 不匹配），请重试或检查网络");
            }

            // 解压（install_only 包顶层是 python/，zip 与 macOS 的 tar.gz 内容同构）
            Set(new EnvPhase.Installing(), "正在解压运行时…", null);
            ZipFile.ExtractToDirectory(archive, tmp, overwriteFiles: true);

            var unpacked = Path.Combine(tmp, entry.TopLevel);
            if (!Directory.Exists(unpacked))
            {
                throw new DirectoryNotFoundException($"压缩包内未找到 {entry.TopLevel}/ 目录");
            }

            var target = RuntimeEnvironment.RuntimeDirectory;
            if (Directory.Exists(target))
            {
                Directory.Delete(target, recursive: true);
            }
            Directory.Move(unpacked, target);

            // 浮动链接：只在不存在时补建，绝不覆盖 uv 已有的指向
            var link = RuntimeEnvironment.FloatingLink;
            if (!Directory.Exists(link) && !File.Exists(link))
            {
                try
                {
                    // Windows 建目录 junction（等价 macOS 的软链），失败不影响使用
                    Directory.CreateSymbolicLink(link, target);
                }
                catch
                {
                    // 无权限/文件系统不支持：运行时仍可按完整版本目录使用
                }
            }
        }
        finally
        {
            try { Directory.Delete(tmp, recursive: true); } catch { /* 清理失败只占磁盘 */ }
        }
    }

    private async Task DownloadWithProgressAsync(
        string url, string destination, long expectedBytes, CancellationToken ct)
    {
        using var resp = await _http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, ct);
        resp.EnsureSuccessStatusCode();
        var total = resp.Content.Headers.ContentLength ?? expectedBytes;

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
                var fraction = Math.Min(1.0, (double)received / total);
                Set(new EnvPhase.Installing(),
                    $"正在下载 {Format(received)} / {Format(total)}", fraction);
            }
        }
    }

    private static string Format(long bytes) =>
        $"{bytes / 1024.0 / 1024.0:F1} MB";

    private static async Task<string> Sha256Async(string path)
    {
        await using var stream = File.OpenRead(path);
        var hash = await SHA256.HashDataAsync(stream);
        return Convert.ToHexString(hash).ToLowerInvariant();
    }

    private static RuntimePlan? LoadPlan()
    {
        var path = Path.Combine(BackendRoot, RuntimeEnvironment.ManifestName);
        if (!File.Exists(path))
        {
            return null;
        }
        try
        {
            return JsonSerializer.Deserialize<RuntimePlan>(File.ReadAllText(path));
        }
        catch
        {
            return null;
        }
    }
}
