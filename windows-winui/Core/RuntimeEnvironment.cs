using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json.Serialization;

namespace XTrader.Shell.Core;

/// <summary>
/// 运行环境的落点与清单。
///
/// 打包产物只带壳与源码，Python 解释器与第三方依赖都在包外：
/// - 解释器：<c>%APPDATA%\uv\python\cpython-3.14.3-windows-x86_64-none\</c>
///   —— uv 的标准位置，uv 管理的其他工具天然共享这一份；
/// - 依赖：该解释器的标准 user site
///   （<c>%APPDATA%\Python\Python314\site-packages</c>），Python 自己的机制，
///   同一运行时家族的应用无需任何约定即可复用。
///
/// 与服务端 X-iTrader-Server 的 RuntimeEnvironment 同构且共用同一套版本：
/// 两边依赖已对齐，共享同一个 user site 不会互相触发重装。
/// </summary>
internal static class RuntimeEnvironment
{
    /// <summary>运行时版本：与 backend-python/build.py 的 PYTHON_VERSION 必须一致。</summary>
    internal const string PythonVersion = "3.14.3";
    internal const string PythonMinor = "3.14";

    internal const string ManifestName = "runtime-plan.json";
    internal const string RequirementsName = "requirements.txt";
    /// <summary>精确锁定清单：导入探针失败时回退到构建期验证过的组合。</summary>
    internal const string LockName = "requirements.lock";

    /// <summary>uv 的 Python 目录（uv 的标准约定）。</summary>
    internal static string UvPythonRoot =>
        Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "uv", "python");

    /// <summary>完整版本目录：uv 用 cpython-&lt;完整版本&gt;-&lt;平台&gt; 存放实体。</summary>
    internal static string RuntimeDirectory => RuntimeDirectoryFor(PythonVersion);

    /// <summary>指定版本的运行时目录。动态发现装到新补丁版时用它的版本号建目录。</summary>
    internal static string RuntimeDirectoryFor(string version) =>
        Path.Combine(UvPythonRoot, $"cpython-{version}-windows-x86_64-none");

    /// <summary>uv 的浮动软链（3.14 → 具体版本目录）。Windows 上可能是 junction。</summary>
    internal static string FloatingLink =>
        Path.Combine(UvPythonRoot, $"cpython-{PythonMinor}-windows-x86_64-none");

    /// <summary>
    /// 解释器实体。运行时目录缺失时返回 null，调用方据此提示安装。
    ///
    /// 查找顺序（复用优先）：
    /// 1. uv 的浮动链接 —— uv 可能已装过任意 3.14.x，直接用它，不重复下载；
    /// 2. 本应用锁定版本的实体目录；
    /// 3. uv 目录下的其他 3.14.x 实体（链接被删时兜底）。
    /// </summary>
    internal static string? PythonPath
    {
        get
        {
            foreach (var candidate in DiscoveryCandidates())
            {
                var exe = Path.Combine(candidate, "python.exe");
                if (File.Exists(exe))
                {
                    return exe;
                }
            }
            return null;
        }
    }

    /// <summary>候选运行时目录，按优先级排列。</summary>
    internal static IEnumerable<string> DiscoveryCandidates()
    {
        yield return FloatingLink;
        yield return RuntimeDirectory;

        var root = UvPythonRoot;
        if (!Directory.Exists(root))
        {
            yield break;
        }
        var entries = Directory.GetDirectories(root);
        Array.Sort(entries, StringComparer.Ordinal);
        var prefix = $"cpython-{PythonMinor}.";
        var floatingPrefix = $"cpython-{PythonMinor}-";
        foreach (var entry in entries)
        {
            var name = Path.GetFileName(entry);
            if (!name.StartsWith(prefix, StringComparison.Ordinal))
            {
                continue;
            }
            // 跳过浮动链接自身（cpython-3.14-windows-...）
            if (name.StartsWith(floatingPrefix, StringComparison.Ordinal))
            {
                continue;
            }
            yield return entry;
        }
    }

    /// <summary>依赖安装位置（该解释器的标准 user site）。</summary>
    internal static string UserSiteRoot =>
        Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "Python",
            $"Python{PythonMinor.Replace(".", "")}",
            "site-packages");
}

/// <summary>构建期生成的运行时下载清单。</summary>
internal sealed class RuntimePlan
{
    [JsonPropertyName("python")] public RuntimePlanEntry Python { get; set; } = new();
}

internal sealed class RuntimePlanEntry
{
    [JsonPropertyName("version")] public string Version { get; set; } = "";
    [JsonPropertyName("url")] public string Url { get; set; } = "";
    [JsonPropertyName("sha256")] public string Sha256 { get; set; } = "";
    [JsonPropertyName("bytes")] public long Bytes { get; set; }
    [JsonPropertyName("top_level")] public string TopLevel { get; set; } = "python";
}
