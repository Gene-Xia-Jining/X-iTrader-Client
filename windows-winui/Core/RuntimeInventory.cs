using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace XTrader.Shell.Core;

/// <summary>一条依赖要求（requirements.txt 的一行）。</summary>
internal sealed record PackageRequirement(
    string Name,
    string Specifier,
    string? Lower,
    string? Upper,
    string? Exact)
{
    /// <summary>PEP 503 规范化名：小写、<c>-</c>/<c>_</c>/<c>.</c> 归一为 <c>-</c>。</summary>
    internal string CanonicalName => Canonical(Name);

    /// <summary>给定已装版本是否满足本要求。</summary>
    internal bool IsSatisfiedBy(string version)
    {
        if (Exact is not null)
        {
            return CompareVersions(version, Exact) == 0;
        }
        if (Lower is not null && CompareVersions(version, Lower) < 0)
        {
            return false;
        }
        if (Upper is not null && CompareVersions(version, Upper) >= 0)
        {
            return false;
        }
        return true;
    }

    /// <summary>PEP 503 规范化：连续分隔符合并为一个 <c>-</c>，小写。</summary>
    internal static string Canonical(string name)
    {
        var sb = new System.Text.StringBuilder(name.Length);
        var lastSep = false;
        foreach (var ch in name.ToLowerInvariant())
        {
            if (ch is '-' or '_' or '.')
            {
                if (!lastSep)
                {
                    sb.Append('-');
                }
                lastSep = true;
            }
            else
            {
                sb.Append(ch);
                lastSep = false;
            }
        }
        return sb.ToString();
    }

    /// <summary>
    /// 版本比较：按 <c>.</c> 分段，数字段数值比较，非数字段字典序，数字段优先。
    /// 覆盖清单实际出现的格式（<c>3.14.5</c>、<c>1.0.5.post0</c>、<c>18</c>），
    /// 不做 PEP 440 全量解析——约束只有区间上下界，够用即可。
    /// </summary>
    internal static int CompareVersions(string a, string b)
    {
        var sa = a.Split('.');
        var sb = b.Split('.');
        var n = Math.Max(sa.Length, sb.Length);
        for (var i = 0; i < n; i++)
        {
            var va = i < sa.Length ? sa[i] : "";
            var vb = i < sb.Length ? sb[i] : "";
            var ha = int.TryParse(va, out var ia);
            var hb = int.TryParse(vb, out var ib);
            if (ha && hb)
            {
                if (ia != ib)
                {
                    return ia < ib ? -1 : 1;
                }
            }
            else if (ha || hb)
            {
                // 一段是数字、一段不是：数字段优先（版本号主体在数字段上）
                return ha ? 1 : -1;
            }
            else if (va != vb)
            {
                return string.CompareOrdinal(va, vb) < 0 ? -1 : 1;
            }
        }
        return 0;
    }
}

/// <summary>依赖相对其要求的满足状态。</summary>
internal enum PackageStatus
{
    /// <summary>已装且版本满足要求</summary>
    Satisfied,
    /// <summary>要求里有但未安装</summary>
    Missing,
    /// <summary>已装但版本不满足要求</summary>
    OutOfRange,
    /// <summary>已装但不在要求清单（共享安装，由其他应用带入）</summary>
    NotRequired,
}

/// <summary>一个已安装的依赖包（user site 里一个 dist-info 目录）。</summary>
internal sealed record InstalledPackage(
    string Name,
    string Version,
    string Summary,
    long Bytes,
    string Path,
    PackageRequirement? Requirement,
    PackageStatus Status);

/// <summary>
/// 运行环境清单：解释器与已装依赖的只读快照，并与构建期要求清单对比。
///
/// 用途是「设置 → 运行环境」页：把壳实际使用的解释器、全部依赖（名称 / 版本 /
/// 体积 / 简介）逐个列出来，同时标注构建期 requirements.txt 的约束要求，
/// 给出「已满足 / 未安装 / 版本不符」的结论。
///
/// 依赖来源是 user site 里的 <c>*.dist-info</c>——pip 自己写下的安装记录，
/// 比重新解析 requirements 更贴近「机器上真实装了什么」。要求来源是包内
/// requirements.txt（构建期生成的区间约束）。两边对比即「要求 vs 现状」。
///
/// 与安装判定（<see cref="EnvironmentInstaller"/>）职责分开：那边只关心「缺不缺」，
/// 这边只关心「有什么 + 是否满足要求」，两者互不影响。
/// </summary>
internal static class RuntimeInventory
{
    /// <summary>扫描当前环境。纯文件系统读取，可能因磁盘 IO 略慢，调用方应在后台线程跑。</summary>
    internal static Inventory Scan()
    {
        var python = RuntimeEnvironment.PythonPath;
        var site = RuntimeEnvironment.UserSiteRoot;

        var actualVersion = python is null ? null : ProbeInterpreterVersion(python);

        // 运行时目录按解释器实际所在的版本取，这样动态装到 3.14.11 时体积统计
        // 也指向那个目录，而不是构建期锁定的 3.14.3。
        var runtimeDir = python is null
            ? RuntimeEnvironment.RuntimeDirectory
            : RuntimeEnvironment.RuntimeDirectoryFor(actualVersion ?? RuntimeEnvironment.PythonVersion);

        var (requirements, available) = LoadRequirements();
        var installed = ScanPackages(site);

        // 逐个已装包匹配要求并判定状态：有要求则判满足/超界，无要求则记为共享安装
        var packages = installed.Select(pkg =>
        {
            var req = requirements.FirstOrDefault(r =>
                r.CanonicalName == PackageRequirement.Canonical(pkg.Name));
            PackageStatus status;
            if (req is null)
            {
                status = PackageStatus.NotRequired;
            }
            else if (!req.IsSatisfiedBy(pkg.Version))
            {
                status = PackageStatus.OutOfRange;
            }
            else
            {
                status = PackageStatus.Satisfied;
            }
            return pkg with { Requirement = req, Status = status };
        }).ToList();

        return new Inventory(
            PythonPath: python,
            PythonVersion: RuntimeEnvironment.PythonVersion,
            PythonActualVersion: actualVersion,
            RuntimeBytes: python is null ? null : DirectorySize(runtimeDir),
            SitePackagesPath: site,
            Packages: packages,
            Requirements: requirements,
            RequirementsAvailable: available);
    }

    /// <summary>让解释器自报版本（<c>sys.version_info</c> → <c>3.14.5</c>），失败返回 null。</summary>
    ///
    /// 展示「要求 vs 现状」时现状必须是真实版本：uv 的浮动链接可能指向任意
    /// 3.14.x，与构建期锁定的 3.14.3 不一定相同。
    private static string? ProbeInterpreterVersion(string python)
    {
        try
        {
            var psi = new System.Diagnostics.ProcessStartInfo(python)
            {
                ArgumentList = { "-E", "-c", "import sys; print('%d.%d.%d' % sys.version_info[:3])" },
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true,
            };
            using var proc = System.Diagnostics.Process.Start(psi);
            if (proc is null)
            {
                return null;
            }
            var output = proc.StandardOutput.ReadToEnd().Trim();
            proc.WaitForExit(15000);
            return output.Length == 0 ? null : output;
        }
        catch
        {
            return null;
        }
    }

    internal sealed record Inventory(
        string? PythonPath,
        string PythonVersion,
        string? PythonActualVersion,
        long? RuntimeBytes,
        string SitePackagesPath,
        IReadOnlyList<InstalledPackage> Packages,
        IReadOnlyList<PackageRequirement> Requirements,
        bool RequirementsAvailable)
    {
        internal bool Installed => PythonPath is not null;

        internal long PackagesBytes => Packages.Sum(p => p.Bytes);

        /// <summary>
        /// 运行时要求：只设下界（3.14.3）。同 minor 的更高补丁版 ABI 兼容（cp314），
        /// 低于下界才算不符；换 minor 才需要重装。
        /// </summary>
        internal string PythonRequirementSpecifier => $">={RuntimeEnvironment.PythonVersion}";

        /// <summary>运行时现状：真实解析到的版本；探测失败时退回最低要求版本</summary>
        internal string? PythonCurrentVersion =>
            PythonPath is null ? null : (PythonActualVersion ?? PythonVersion);

        /// <summary>运行时相对要求的结论：未装 / 低于下界或 minor 不符 / 满足</summary>
        internal PackageStatus PythonStatus
        {
            get
            {
                if (PythonPath is null)
                {
                    return PackageStatus.Missing;
                }
                var current = PythonActualVersion ?? PythonVersion;
                if (MinorOf(current) != RuntimeEnvironment.PythonMinor)
                {
                    return PackageStatus.OutOfRange;
                }
                return PackageRequirement.CompareVersions(current, RuntimeEnvironment.PythonVersion) >= 0
                    ? PackageStatus.Satisfied
                    : PackageStatus.OutOfRange;
            }
        }

        /// <summary>要求清单里未满足的项数（未安装 + 版本不符），不含运行时</summary>
        internal int UnmetDependencyCount =>
            Requirements.Count(r => DepFor(r)?.Status != PackageStatus.Satisfied);

        /// <summary>全部要求项数：依赖要求 + 运行时 1 项</summary>
        internal int TotalRequirementCount => Requirements.Count + 1;

        /// <summary>未满足总项数（含运行时）</summary>
        internal int UnmetCount =>
            UnmetDependencyCount + (PythonStatus == PackageStatus.Satisfied ? 0 : 1);

        /// <summary>要求清单里未安装的项数（不含运行时）</summary>
        internal int MissingCount => Requirements.Count(r => DepFor(r) is null);

        /// <summary>要求清单里已装但版本不符的项数（不含运行时）</summary>
        internal int OutOfRangeCount =>
            Requirements.Count(r => DepFor(r)?.Status == PackageStatus.OutOfRange);

        /// <summary>按规范化名取该要求对应的已装依赖</summary>
        private InstalledPackage? DepFor(PackageRequirement req) =>
            Packages.FirstOrDefault(p => p.Requirement?.CanonicalName == req.CanonicalName);
    }

    /// <summary>"3.14.5" -> "3.14"；取不到返回原串。</summary>
    internal static string MinorOf(string version)
    {
        var parts = version.Split('.');
        return parts.Length >= 2 ? $"{parts[0]}.{parts[1]}" : version;
    }

    /// <summary>扫描 user site 下的 <c>*.dist-info</c>。返回项不带要求，由 Scan 统一判定。</summary>
    internal static List<InstalledPackage> ScanPackages(string sitePackages)
    {
        if (!Directory.Exists(sitePackages))
        {
            return [];
        }

        var result = new List<InstalledPackage>();
        foreach (var dir in Directory.EnumerateDirectories(sitePackages, "*.dist-info", SearchOption.TopDirectoryOnly))
        {
            var meta = ReadMetadata(Path.Combine(dir, "METADATA"));
            var dirName = Path.GetFileName(dir);
            var parts = ParseNameVersion(dirName);
            result.Add(new InstalledPackage(
                Name: meta.Name ?? parts.Name,
                Version: meta.Version ?? parts.Version,
                Summary: meta.Summary ?? "",
                Bytes: RecordBytes(Path.Combine(dir, "RECORD")),
                Path: dir,
                Requirement: null,
                Status: PackageStatus.NotRequired));
        }
        return result
            .OrderBy(p => p.Name, StringComparer.OrdinalIgnoreCase)
            .ToList();
    }

    /// <summary>读取包内 requirements.txt 并解析成约束清单。读不到返回空清单。</summary>
    internal static (List<PackageRequirement> Requirements, bool Available) LoadRequirements()
    {
        var path = Path.Combine(AppContext.BaseDirectory, AppPaths.BackendDirName, RuntimeEnvironment.RequirementsName);
        if (!File.Exists(path))
        {
            return ([], false);
        }
        try
        {
            var list = ParseRequirements(File.ReadAllText(path, System.Text.Encoding.UTF8));
            return (list, list.Count > 0);
        }
        catch
        {
            return ([], false);
        }
    }

    /// <summary>
    /// 解析 requirements.txt：每行 <c>name&lt;spec&gt;[,&lt;spec&gt;...]</c>。
    /// 只取构建期实际会生成的 <c>&gt;=</c> / <c>&lt;</c> / <c>==</c>；其余操作符忽略。
    /// </summary>
    internal static List<PackageRequirement> ParseRequirements(string text)
    {
        var list = new List<PackageRequirement>();
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0 || line.StartsWith('#'))
            {
                continue;
            }
            var idx = line.IndexOfAny(new[] { '<', '>', '=', '!', '~' });
            if (idx <= 0)
            {
                continue;
            }
            var name = line[..idx].Trim();
            var specifier = line[idx..].Trim();

            string? lower = null, upper = null, exact = null;
            foreach (var part in specifier.Split(','))
            {
                var p = part.Trim();
                if (p.Length == 0)
                {
                    continue;
                }
                if (p.StartsWith(">=", StringComparison.Ordinal))
                {
                    lower = p[2..].Trim();
                }
                else if (p.StartsWith("<=", StringComparison.Ordinal))
                {
                    upper = p[2..].Trim();
                }
                else if (p.StartsWith("==", StringComparison.Ordinal))
                {
                    exact = p[2..].Trim();
                }
                else if (p.StartsWith("<", StringComparison.Ordinal))
                {
                    upper = p[1..].Trim();
                }
                else if (p.StartsWith(">", StringComparison.Ordinal))
                {
                    lower = p[1..].Trim();
                }
            }
            list.Add(new PackageRequirement(name, specifier, lower, upper, exact));
        }
        return list;
    }

    private sealed record Metadata(string? Name, string? Version, string? Summary);

    /// <summary>从 dist-info 目录名兜底解析包名与版本（PEP 503 规范化，最后一个分隔符前为包名）。</summary>
    private static (string Name, string Version) ParseNameVersion(string dirName)
    {
        var stem = dirName.EndsWith(".dist-info", StringComparison.Ordinal)
            ? dirName[..^".dist-info".Length]
            : dirName;
        var dash = stem.LastIndexOf('-');
        return dash < 0
            ? (stem, "")
            : (stem[..dash], stem[(dash + 1)..]);
    }

    /// <summary>METADATA 是 RFC 822 头：<c>Key: Value</c>，遇空行进入正文（正文这里不读）。</summary>
    private static Metadata ReadMetadata(string path)
    {
        if (!File.Exists(path))
        {
            return new Metadata(null, null, null);
        }
        var name = default(string?);
        var version = default(string?);
        var summary = default(string?);
        foreach (var raw in File.ReadAllLines(path, System.Text.Encoding.UTF8))
        {
            if (raw.Length == 0)
            {
                break;   // 头部结束
            }
            var colon = raw.IndexOf(':');
            if (colon < 0)
            {
                continue;
            }
            var key = raw[..colon].Trim();
            var value = raw[(colon + 1)..].Trim();
            switch (key)
            {
                case "Name": name = value; break;
                case "Version": version = value; break;
                case "Summary": summary = value; break;
            }
        }
        return new Metadata(name, version, summary);
    }

    /// <summary>累加 RECORD 里列出的文件体积。每行格式：<c>相对路径,sha256=...,长度</c>。</summary>
    private static long RecordBytes(string recordPath)
    {
        if (!File.Exists(recordPath))
        {
            return 0;
        }
        long total = 0;
        foreach (var raw in File.ReadAllLines(recordPath, System.Text.Encoding.UTF8))
        {
            var comma = raw.LastIndexOf(',');
            if (comma < 0)
            {
                continue;
            }
            if (long.TryParse(raw[(comma + 1)..].Trim(), out var size) && size > 0)
            {
                total += size;
            }
        }
        return total;
    }

    /// <summary>目录（含子孙文件）的字节数。用于展示运行时体积。</summary>
    private static long DirectorySize(string path)
    {
        if (!Directory.Exists(path))
        {
            return 0;
        }
        long total = 0;
        foreach (var file in Directory.EnumerateFiles(path, "*", SearchOption.AllDirectories))
        {
            try
            {
                total += new FileInfo(file).Length;
            }
            catch
            {
                // 单个文件读不到（属性、权限、已删除）忽略，只影响体积这一个数字
            }
        }
        return total;
    }
}
