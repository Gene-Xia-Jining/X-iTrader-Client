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

/// <summary>不满足项明细的一行。运行时与依赖共用，靠 Kind 区分。</summary>
internal sealed record UnmetItem(
    string Id,
    UnmetItemKind Kind,
    string Name,
    /// <summary>最低要求，如 3.14.3 或 3.0.5</summary>
    string Minimum,
    /// <summary>当前已装版本；null 表示未安装</summary>
    string? Current,
    /// <summary>额外说明（运行时用来显示最新发现结果）</summary>
    string? Note = null);

internal enum UnmetItemKind
{
    Runtime,
    Dependency,
}

/// <summary>
/// 运行环境准备：检测 → 一键安装（运行时 + 依赖）→ 就绪。
///
/// 运行时与依赖都在包外，首次启动需安装。顺序不能反：检测依赖要跑解释器自带
/// 的 pip，没有运行时连检测都做不了。
///
/// 版本口径只设下界：运行时同 minor 内任意更高补丁版都算满足，依赖满足
/// 最低版本即可。缺失项逐条列出（运行时 + 每个依赖），由用户选择
/// 「装最新」还是「装构建期验证过的精确版本」。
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
    /// <summary>不满足项明细（NeedsSetup 时给出，供界面逐项列出）</summary>
    internal IReadOnlyList<UnmetItem> UnmetItems { get; private set; } = Array.Empty<UnmetItem>();
    /// <summary>在线发现到的最新运行时；null 表示未发现或发现失败（回退包内清单）</summary>
    internal RuntimePlanEntry? LatestRuntime { get; private set; }

    /// <summary>状态变化回调（在调用方线程上触发，UI 负责切回 UI 线程）</summary>
    internal event Action? Changed;

    private static string BackendRoot => Path.Combine(AppContext.BaseDirectory, AppPaths.BackendDirName);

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
            Set(new EnvPhase.Failed($"包内缺少运行时清单（{AppPaths.BackendDirName}\\{RuntimeEnvironment.ManifestName}），安装包可能不完整。"));
            return;
        }

        // 顺带问一次上游最新运行时。失败不影响主流程：退回包内清单的精确版本。
        LatestRuntime ??= await RuntimeDiscovery.DiscoverLatestAsync(
            RuntimeEnvironment.PythonVersion, ct);

        PythonPath = RuntimeEnvironment.PythonPath;
        if (PythonPath is null)
        {
            PendingDependencyBytes = 0;
            UnmetItems = new[] { RuntimeItem(current: null) };
            Set(new EnvPhase.NeedsSetup(
                (LatestRuntime ?? plan.Python).Bytes, null), "未安装 Python 运行时");
            return;
        }

        await InspectDependenciesAsync(ct);
    }

    private async Task InspectDependenciesAsync(CancellationToken ct)
    {
        var requirements = Path.Combine(BackendRoot, RuntimeEnvironment.RequirementsName);
        if (!File.Exists(requirements))
        {
            Set(new EnvPhase.Failed($"包内缺少依赖清单（{AppPaths.BackendDirName}\\{RuntimeEnvironment.RequirementsName}），安装包可能不完整。"));
            return;
        }
        Set(new EnvPhase.Checking(), "正在检查依赖…");
        try
        {
            var missing = await PipRunner.MissingPackagesAsync(PythonPath!, requirements, ct);
            if (missing.Count == 0)
            {
                UnmetItems = Array.Empty<UnmetItem>();
                Set(new EnvPhase.Ready(), "运行环境就绪");
            }
            else
            {
                PendingDependencyBytes = missing.DownloadBytes;
                var names = missing.Names.OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToList();
                var preview = string.Join("、", names.Take(3));
                var summary = names.Count <= 3 ? preview : $"{preview} 等 {names.Count} 个包";
                UnmetItems = DependencyItems(names);
                Set(new EnvPhase.NeedsSetup(null, summary), $"缺少 {names.Count} 个依赖");
            }
        }
        catch (Exception e)
        {
            Set(new EnvPhase.Failed($"依赖检测失败：{e.Message}"));
        }
    }

    // -------- 不满足项明细 --------

    private UnmetItem RuntimeItem(string? current) => new(
        Id: "python",
        Kind: UnmetItemKind.Runtime,
        Name: "Python",
        Minimum: RuntimeEnvironment.PythonVersion,
        Current: current,
        Note: LatestRuntime is { } latest ? $"最新 {latest.Version}" : null);

    /// <summary>依赖明细：缺哪个就列哪个。最低要求取自包内清单，当前版本取自已装记录。</summary>
    private static IReadOnlyList<UnmetItem> DependencyItems(IEnumerable<string> names)
    {
        var requirements = RuntimeInventory.LoadRequirements().Requirements;
        var installed = RuntimeInventory.ScanPackages(RuntimeEnvironment.UserSiteRoot)
            .GroupBy(p => PackageRequirement.Canonical(p.Name))
            .ToDictionary(g => g.Key, g => g.First().Version);
        return names.Select(name =>
        {
            var canonical = PackageRequirement.Canonical(name);
            var minimum = requirements
                .FirstOrDefault(r => r.CanonicalName == canonical)?.Lower ?? "—";
            return new UnmetItem(
                Id: canonical,
                Kind: UnmetItemKind.Dependency,
                Name: name,
                Minimum: minimum,
                Current: installed.GetValueOrDefault(canonical));
        }).ToList();
    }

    // -------- 一键安装 --------

    /// <summary>补齐运行环境：运行时（若缺）→ 依赖（若缺）→ 导入探针。每步先判是否需要，天然幂等。</summary>
    /// <param name="exact">
    /// true 时用包内 requirements.lock 的精确版本（构建期验证过的组合），
    /// 否则用 &gt;= 清单让 pip 自己算最新版。
    /// </param>
    internal async Task InstallAllAsync(bool exact = false, CancellationToken ct = default)
    {
        var plan = LoadPlan();
        if (plan is null)
        {
            Set(new EnvPhase.Failed($"包内缺少运行时清单（{AppPaths.BackendDirName}\\{RuntimeEnvironment.ManifestName}），安装包可能不完整。"));
            return;
        }
        Set(new EnvPhase.Installing(), "正在下载运行时…", 0);
        try
        {
            if (RuntimeEnvironment.PythonPath is null)
            {
                // 装最新发现到的版本，没有则用包内清单
                var entry = LatestRuntime ?? plan.Python;
                Set(new EnvPhase.Installing(), $"正在下载运行时 {entry.Version}…", 0);
                await DownloadRuntimeAsync(entry, ct);
            }

            // 重新解析：刚装完的运行时不能被旧的空值缓存住
            PythonPath = RuntimeEnvironment.PythonPath
                ?? throw new InvalidOperationException("运行时安装后仍无法启动解释器，请重试或检查磁盘空间");

            var requirements = exact
                ? Path.Combine(BackendRoot, RuntimeEnvironment.LockName)
                : Path.Combine(BackendRoot, RuntimeEnvironment.RequirementsName);
            if (!File.Exists(requirements))
            {
                throw new FileNotFoundException(exact
                    ? $"包内缺少精确依赖清单（{AppPaths.BackendDirName}\\{RuntimeEnvironment.LockName}）"
                    : $"包内缺少依赖清单（{AppPaths.BackendDirName}\\{RuntimeEnvironment.RequirementsName}）");
            }
            Set(new EnvPhase.Installing(), "正在安装依赖…", null);
            await PipRunner.InstallAsync(PythonPath!, requirements, upgrade: true, exact: exact, text =>
            {
                Set(new EnvPhase.Installing(), text, null);
            }, ct);

            // 导入探针：去掉上界后装到的可能是与后端不兼容的最新版，
            // 这里用与构建期同一套验证（导入后端 + tqsdk）兜一层。
            Set(new EnvPhase.Installing(), "正在验证依赖…", null);
            await VerifyImportsAsync(PythonPath!, ct);

            await CheckAsync(ct);
        }
        catch (Exception e)
        {
            Set(new EnvPhase.Failed($"运行环境安装失败：{e.Message}"), null, null);
        }
    }

    /// <summary>
    /// 导入链验证：与 backend-python/build.py 的 verify() 同款探针。
    /// 只验证 import 链（后端入口 → tqsdk → scipy stub），不启动 RPC 服务。
    /// </summary>
    private static async Task VerifyImportsAsync(string python, CancellationToken ct)
    {
        var code = Path.Combine(BackendRoot, "code");
        if (!Directory.Exists(code))
        {
            throw new InvalidOperationException($"包内缺少后端源码（{AppPaths.BackendDirName}\\code）");
        }
        const string script = """
            import sys
            sys.path.insert(0, sys.argv[1])
            from src import entry as app_entry
            app_entry.install_scipy_stub()
            import src.backend.__main__
            import tqsdk
            assert 'scipy' in sys.modules
            print('ok')
            """;
        var (ok, output) = await PipRunner.RunProbeAsync(python, code, script, ct);
        if (!ok)
        {
            var tail = output.Length > 600 ? output[^600..] : output;
            throw new InvalidOperationException(
                "依赖安装完成但后端无法导入，最新版可能与当前应用不兼容。"
                + "建议改用「安装已验证版本」。\n" + tail);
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

            // 按清单里的版本号建目录：动态发现装的是新补丁版（如 3.14.11）
            var target = RuntimeEnvironment.RuntimeDirectoryFor(entry.Version);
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
