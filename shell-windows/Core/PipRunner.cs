using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace XTrader.Shell.Core;

/// <summary>
/// 依赖检测与安装：把 pip 当子进程用，不自己解析依赖树。
///
/// 版本约束是区间（pandas&gt;=3.0.5,&lt;4），由 pip 判定「已满足 / 需安装」：
/// - 检测：pip install --dry-run --report &lt;json&gt;，install 数组为空即齐全；
/// - 安装：pip install --user --break-system-packages --no-deps。
///
/// 两个必须知道的坑：
/// 1. --dry-run 退出码恒为 0，不能据退出码判断，只能读报告；
/// 2. 运行时自带 EXTERNALLY-MANAGED，不加 --break-system-packages 会被 PEP 668 拦下。
/// 另外必须带 --no-deps：清单已含全部传递依赖，不带的话 pip 会因 tqsdk 声明的
/// scipy 把 99M 真身装进来（sitecustomize 已提供 stub）。
/// </summary>
internal static class PipRunner
{
    private const string IndexUrl = "https://pypi.tuna.tsinghua.edu.cn/simple";

    internal sealed class MissingInfo
    {
        internal int Count => Names.Count;
        internal List<string> Names { get; } = new();
        internal long DownloadBytes { get; set; }
    }

    internal static async Task<MissingInfo> MissingPackagesAsync(
        string python, string requirements, CancellationToken ct)
    {
        var report = Path.Combine(Path.GetTempPath(), $"xtrader-dep-{Guid.NewGuid():N}.json");
        try
        {
            var (_, stderr) = await RunAsync(python, new[]
            {
                "-m", "pip", "install", "--dry-run", "--no-deps",
                "--report", report,
                "--disable-pip-version-check",
                "--index-url", IndexUrl,
                "-r", requirements,
            }, ct);

            if (!File.Exists(report))
            {
                throw new InvalidOperationException("依赖检测报告缺失，pip 可能未正常运行");
            }
            using var doc = JsonDocument.Parse(await File.ReadAllTextAsync(report, ct));
            var names = new List<string>();
            if (doc.RootElement.TryGetProperty("install", out var install))
            {
                foreach (var item in install.EnumerateArray())
                {
                    if (item.TryGetProperty("metadata", out var meta)
                        && meta.TryGetProperty("name", out var name))
                    {
                        names.Add(name.GetString() ?? "");
                    }
                }
            }
            // 体积从 pip 的下载提示行累加；拿不到就按包数粗估（48 个约 70MB）
            var measured = ParseDownloadBytes(stderr);
            var bytes = measured > 0 ? measured : names.Count * 1_500_000L;
            var info = new MissingInfo { DownloadBytes = bytes };
            info.Names.AddRange(names.Where(n => n.Length > 0));
            return info;
        }
        finally
        {
            try { File.Delete(report); } catch { /* 临时文件删不掉不影响结果 */ }
        }
    }

    internal static async Task InstallAsync(
        string python, string requirements,
        Action<string> progress, CancellationToken ct)
    {
        var args = new List<string>
        {
            "-m", "pip", "install", "--user", "--break-system-packages", "--no-deps",
            "--disable-pip-version-check", "--progress-bar", "off",
            "--no-warn-script-location",
            "--index-url", IndexUrl,
            "-r", requirements,
        };

        var psi = new ProcessStartInfo
        {
            FileName = python,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        foreach (var a in args)
        {
            psi.ArgumentList.Add(a);
        }

        var tail = new Queue<string>();
        void Capture(string? line)
        {
            if (string.IsNullOrWhiteSpace(line))
            {
                return;
            }
            lock (tail)
            {
                tail.Enqueue(line);
                while (tail.Count > 30)
                {
                    tail.Dequeue();
                }
            }
            if (StageLabel(line) is { } label)
            {
                progress(label);
            }
        }

        using var proc = new Process { StartInfo = psi, EnableRaisingEvents = true };
        proc.OutputDataReceived += (_, e) => Capture(e.Data);
        proc.ErrorDataReceived += (_, e) => Capture(e.Data);
        proc.Start();
        proc.BeginOutputReadLine();
        proc.BeginErrorReadLine();
        await proc.WaitForExitAsync(ct);

        if (proc.ExitCode != 0)
        {
            string[] lines;
            lock (tail)
            {
                lines = tail.ToArray();
            }
            throw new InvalidOperationException(
                $"pip 退出码 {proc.ExitCode}{Environment.NewLine}{string.Join(Environment.NewLine, lines)}");
        }
        progress("依赖安装完成");
    }

    /// <summary>把 pip 输出行翻译成一句可读的阶段说明；认不出返回 null。</summary>
    internal static string? StageLabel(string line)
    {
        var trimmed = line.Trim();
        if (trimmed.StartsWith("Collecting ", StringComparison.Ordinal))
        {
            var name = trimmed.Substring("Collecting ".Length).Split(' ').FirstOrDefault() ?? "";
            return name.Length == 0 ? "正在下载依赖…" : $"正在下载 {name}…";
        }
        if (trimmed.Contains("Installing collected packages", StringComparison.Ordinal))
        {
            return "正在安装依赖…";
        }
        if (trimmed.StartsWith("Successfully installed", StringComparison.Ordinal))
        {
            return "依赖安装完成";
        }
        return null;
    }

    /// <summary>从 pip 输出累加 (12.3 MB) / (140 kB) 形式的体积。</summary>
    internal static long ParseDownloadBytes(string text)
    {
        double total = 0;
        foreach (var raw in text.Split('\n'))
        {
            if (!raw.Contains("Downloading") && !raw.Contains("Using cached"))
            {
                continue;
            }
            var open = raw.LastIndexOf('(');
            var close = raw.LastIndexOf(')');
            if (open < 0 || close <= open)
            {
                continue;
            }
            var inner = raw.Substring(open + 1, close - open - 1).Trim();
            var parts = inner.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length != 2 || !double.TryParse(parts[0], out var value))
            {
                continue;
            }
            total += parts[1].ToLowerInvariant() switch
            {
                "kb" => value * 1024,
                "mb" => value * 1024 * 1024,
                "gb" => value * 1024 * 1024 * 1024,
                "b" => value,
                _ => 0,
            };
        }
        return (long)total;
    }

    private static async Task<(int code, string stderr)> RunAsync(
        string python, IEnumerable<string> args, CancellationToken ct)
    {
        var psi = new ProcessStartInfo
        {
            FileName = python,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardErrorEncoding = Encoding.UTF8,
        };
        foreach (var a in args)
        {
            psi.ArgumentList.Add(a);
        }
        using var proc = new Process { StartInfo = psi };
        var err = new StringBuilder();
        proc.ErrorDataReceived += (_, e) => { if (e.Data is not null) err.AppendLine(e.Data); };
        proc.OutputDataReceived += (_, _) => { };
        proc.Start();
        proc.BeginOutputReadLine();
        proc.BeginErrorReadLine();
        await proc.WaitForExitAsync(ct);
        return (proc.ExitCode, err.ToString());
    }
}
