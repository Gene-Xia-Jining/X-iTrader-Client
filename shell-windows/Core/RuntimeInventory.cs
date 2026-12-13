using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace XTrader.Shell.Core;

/// <summary>一个已安装的依赖包（user site 里一个 dist-info 目录）。</summary>
internal sealed record InstalledPackage(
    string Name,
    string Version,
    string Summary,
    long Bytes);

/// <summary>
/// 运行环境清单：解释器与已装依赖的只读快照。
///
/// 用途是「设置 → 运行环境」页：把壳实际使用的解释器、全部依赖（名称 / 版本 /
/// 体积 / 简介）逐个列出来。依赖来源是 user site 里的 <c>*.dist-info</c>——
/// pip 自己写下的安装记录，比重新解析 requirements 更贴近「机器上真实装了什么」。
///
/// 与安装判定（<see cref="EnvironmentInstaller"/>）职责分开：那边只关心「缺不缺」，
/// 这边只关心「有什么」，两者互不影响。
/// </summary>
internal static class RuntimeInventory
{
    /// <summary>扫描当前环境。纯文件系统读取，可能因磁盘 IO 略慢，调用方应在后台线程跑。</summary>
    internal static Inventory Scan()
    {
        var python = RuntimeEnvironment.PythonPath;
        var site = RuntimeEnvironment.UserSiteRoot;

        // 运行时目录取锁定版本的实体目录（与版本展示一致）。解释器若由浮动链接
        // 指向其他 3.14.x，其实际目录可能与这里不同，但展示用锁定目录更稳定。
        var runtimeDir = RuntimeEnvironment.RuntimeDirectory;

        return new Inventory(
            PythonPath: python,
            PythonVersion: RuntimeEnvironment.PythonVersion,
            RuntimeBytes: python is null ? null : DirectorySize(runtimeDir),
            SitePackagesPath: site,
            Packages: ScanPackages(site));
    }

    internal sealed record Inventory(
        string? PythonPath,
        string PythonVersion,
        long? RuntimeBytes,
        string SitePackagesPath,
        IReadOnlyList<InstalledPackage> Packages)
    {
        public bool Installed => PythonPath is not null;

        public long PackagesBytes => Packages.Sum(p => p.Bytes);
    }

    /// <summary>扫描 user site 下的 <c>*.dist-info</c>，得到已装依赖清单。</summary>
    ///
    /// 体积来自 RECORD（pip 逐文件写的相对路径），读不到时退化为 0——
    /// 只是少一个数字，不影响清单本身。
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
                Bytes: RecordBytes(Path.Combine(dir, "RECORD"))));
        }
        return result
            .OrderBy(p => p.Name, StringComparer.OrdinalIgnoreCase)
            .ToList();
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
