using System;
using System.Collections.Generic;
using System.Linq;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using XTrader.Shell.Theme;

namespace XTrader.Shell.Views;

/// <summary>
/// 应用内文档的轻量 Markdown 渲染：块级自己解析，行内用 TextBlock.Inlines
/// 解析粗体 / 行内代码 / 链接，表格用原生 Grid 逐格渲染。
///
/// 只支持文档实际用到的语法：标题 / 段落 / 无序列表 / 有序列表 / 表格 /
/// 代码块 / 分隔线 / 空行。纯文本正文（旧条目的 • 与 1，列表）照常显示。
/// 与 mac 壳 DocMarkdownView.swift 对应。
/// </summary>
internal static class DocMarkdown
{
    /// <summary>把 markdown 渲染进目标容器（先清空）。</summary>
    public static void Render(string markdown, Panel target, Palette palette, bool isDark)
    {
        target.Children.Clear();
        var blocks = Parse(markdown);
        if (blocks.Count == 0) return;

        foreach (var block in blocks)
        {
            target.Children.Add(block.ToUI(palette, isDark));
        }
    }

    private static List<Block> Parse(string markdown)
    {
        var normalized = markdown.Replace("\r\n", "\n").Replace("\r", "\n");
        var lines = normalized.Split('\n');
        var blocks = new List<Block>();
        int i = 0;

        void AppendBlank()
        {
            if (blocks.Count == 0) return;
            if (blocks[^1] is BlankBlock) return;
            blocks.Add(new BlankBlock());
        }

        while (i < lines.Length)
        {
            var trimmed = lines[i].Trim();

            if (trimmed.Length == 0)
            {
                AppendBlank();
                i++;
                continue;
            }

            // 围栏代码块
            if (trimmed.StartsWith("```", StringComparison.Ordinal) ||
                trimmed.StartsWith("~~~", StringComparison.Ordinal))
            {
                var marker = trimmed.StartsWith("```", StringComparison.Ordinal) ? "```" : "~~~";
                var code = new List<string>();
                i++;
                while (i < lines.Length)
                {
                    var candidate = lines[i].Trim();
                    if (candidate.StartsWith(marker, StringComparison.Ordinal))
                    {
                        i++;
                        break;
                    }
                    code.Add(lines[i]);
                    i++;
                }
                blocks.Add(new CodeBlock(string.Join("\n", code)));
                continue;
            }

            // 表格：表头 + 下一行 |---|---| 分隔行
            if (trimmed.StartsWith("|", StringComparison.Ordinal) &&
                i + 1 < lines.Length && IsTableDivider(lines[i + 1]))
            {
                var header = TableCells(trimmed);
                i += 2;
                var rows = new List<List<string>>();
                while (i < lines.Length)
                {
                    var row = lines[i].Trim();
                    if (!row.StartsWith("|", StringComparison.Ordinal)) break;
                    rows.Add(TableCells(row));
                    i++;
                }
                blocks.Add(new TableBlock(header, rows));
                continue;
            }

            // 标题
            if (Heading(trimmed) is (int level, string text))
            {
                blocks.Add(new HeadingBlock(level, text));
                i++;
                continue;
            }

            // 分隔线
            if (IsRule(trimmed))
            {
                blocks.Add(new RuleBlock());
                i++;
                continue;
            }

            // 无序列表
            if (BulletItem(trimmed) is string bullet)
            {
                blocks.Add(new BulletBlock(bullet));
                i++;
                continue;
            }

            // 有序列表
            if (OrderedItem(trimmed) is (int number, string ordered))
            {
                blocks.Add(new OrderedBlock(number, ordered));
                i++;
                continue;
            }

            blocks.Add(new TextBlock2(lines[i]));
            i++;
        }

        return blocks;
    }

    // ---- 块模型 ----

    private abstract class Block
    {
        public abstract UIElement ToUI(Palette palette, bool isDark);
    }

    private sealed class TextBlock2 : Block
    {
        private readonly string _text;
        public TextBlock2(string text) => _text = text;
        public override UIElement ToUI(Palette palette, bool isDark) => MakeText(_text, palette, 12);
    }

    private sealed class HeadingBlock : Block
    {
        private readonly int _level;
        private readonly string _text;
        public HeadingBlock(int level, string text) { _level = level; _text = text; }
        public override UIElement ToUI(Palette palette, bool isDark) =>
            MakeText(_text, palette, _level <= 2 ? 14 : 13, bold: true, ink: true, topMargin: 4);
    }

    private sealed class BulletBlock : Block
    {
        private readonly string _text;
        public BulletBlock(string text) => _text = text;
        public override UIElement ToUI(Palette palette, bool isDark)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            row.Children.Add(new TextBlock
            {
                Text = "•",
                FontSize = 12,
                Foreground = new SolidColorBrush(palette.Dim),
            });
            row.Children.Add(MakeText(_text, palette, 12));
            return row;
        }
    }

    private sealed class OrderedBlock : Block
    {
        private readonly int _number;
        private readonly string _text;
        public OrderedBlock(int number, string text) { _number = number; _text = text; }
        public override UIElement ToUI(Palette palette, bool isDark)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            row.Children.Add(new TextBlock
            {
                Text = $"{_number}.",
                FontSize = 12,
                FontWeight = FontWeights.Medium,
                Foreground = new SolidColorBrush(palette.Dim),
            });
            row.Children.Add(MakeText(_text, palette, 12));
            return row;
        }
    }

    private sealed class RuleBlock : Block
    {
        public override UIElement ToUI(Palette palette, bool isDark) => new Rectangle
        {
            Height = 1,
            Fill = new SolidColorBrush(palette.Hairline),
            Margin = new Thickness(0, 4, 0, 4),
        };
    }

    private sealed class BlankBlock : Block
    {
        public override UIElement ToUI(Palette palette, bool isDark) =>
            new Rectangle { Height = 6, Fill = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
    }

    private sealed class CodeBlock : Block
    {
        private readonly string _code;
        public CodeBlock(string code) => _code = code;
        public override UIElement ToUI(Palette palette, bool isDark)
        {
            var text = new TextBlock
            {
                Text = _code,
                FontFamily = new FontFamily("Consolas"),
                FontSize = 12,
                Foreground = new SolidColorBrush(palette.Ink),
                IsTextSelectionEnabled = true,
                TextWrapping = TextWrapping.Wrap,
            };
            return new Border
            {
                Child = text,
                Padding = new Thickness(10),
                Background = new SolidColorBrush(palette.Soft),
                BorderBrush = new SolidColorBrush(palette.Hairline),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
            };
        }
    }

    private sealed class TableBlock : Block
    {
        private readonly List<string> _header;
        private readonly List<List<string>> _rows;
        public TableBlock(List<string> header, List<List<string>> rows) { _header = header; _rows = rows; }

        public override UIElement ToUI(Palette palette, bool isDark)
        {
            var grid = new Grid { BorderBrush = new SolidColorBrush(palette.Hairline), BorderThickness = new Thickness(1) };
            int width = Math.Max(_header.Count, _rows.Count == 0 ? 0 : _rows.Max(r => r.Count));
            for (int c = 0; c < width; c++)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            }

            for (int c = 0; c < width; c++)
            {
                var cell = MakeCell(c < _header.Count ? _header[c] : "", palette, isHeader: true);
                Grid.SetColumn(cell, c);
                grid.Children.Add(cell);
            }

            for (int r = 0; r < _rows.Count; r++)
            {
                grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                for (int c = 0; c < width; c++)
                {
                    var cell = MakeCell(c < _rows[r].Count ? _rows[r][c] : "", palette, isHeader: false);
                    Grid.SetColumn(cell, c);
                    Grid.SetRow(cell, r + 1);
                    grid.Children.Add(cell);
                }
            }

            var scroll = new ScrollViewer
            {
                Content = grid,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            };
            return scroll;
        }

        private static FrameworkElement MakeCell(string text, Palette palette, bool isHeader)
        {
            var block = new TextBlock
            {
                TextWrapping = TextWrapping.Wrap,
                FontSize = 11,
                FontWeight = isHeader ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = new SolidColorBrush(isHeader ? palette.Ink : palette.Dim),
                MaxLines = 4,
            };
            AddInlines(block, text, palette);
            return new Border
            {
                Child = block,
                Padding = new Thickness(8, 6, 8, 6),
                MinWidth = 56,
                MaxWidth = 260,
            };
        }
    }

    // ---- 行内渲染 ----

    private static TextBlock MakeText(string text, Palette palette, double fontSize,
        bool bold = false, bool ink = false, double topMargin = 0)
    {
        var block = new TextBlock
        {
            FontSize = fontSize,
            FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal,
            Foreground = new SolidColorBrush(ink ? palette.Ink : palette.Dim),
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            LineHeight = fontSize + 8,
            LineStackingStrategy = LineStackingStrategy.MaxHeight,
            Margin = new Thickness(0, topMargin, 0, 0),
        };
        AddInlines(block, text, palette);
        return block;
    }

    /// <summary>解析 *粗体* / `代码` / [文字](url)，其余按原文输出。</summary>
    private static void AddInlines(TextBlock block, string text, Palette palette)
    {
        block.Inlines.Clear();
        // 依次扫描 **粗体**、`代码`、[文字](url)
        int i = 0;
        while (i < text.Length)
        {
            int bold = text.IndexOf("**", i, StringComparison.Ordinal);
            int code = text.IndexOf('`', i);
            int link = text.IndexOf('[', i);

            int next = MinPositive(bold, code, link);
            if (next < 0)
            {
                block.Inlines.Add(new Run { Text = text[i..] });
                break;
            }
            if (next > i)
            {
                block.Inlines.Add(new Run { Text = text[i..next] });
            }

            if (next == bold)
            {
                int end = text.IndexOf("**", bold + 2, StringComparison.Ordinal);
                if (end < 0)
                {
                    block.Inlines.Add(new Run { Text = text[bold..] });
                    break;
                }
                block.Inlines.Add(new Run
                {
                    Text = text[(bold + 2)..end],
                    FontWeight = FontWeights.SemiBold,
                });
                i = end + 2;
            }
            else if (next == code)
            {
                int end = text.IndexOf('`', code + 1);
                if (end < 0)
                {
                    block.Inlines.Add(new Run { Text = text[code..] });
                    break;
                }
                block.Inlines.Add(new Run
                {
                    Text = text[(code + 1)..end],
                    FontFamily = new FontFamily("Consolas"),
                    Foreground = new SolidColorBrush(palette.Ink),
                });
                i = end + 1;
            }
            else // link
            {
                int mid = text.IndexOf("](", link + 1, StringComparison.Ordinal);
                int end = mid < 0 ? -1 : text.IndexOf(')', mid + 2);
                if (end < 0)
                {
                    block.Inlines.Add(new Run { Text = text[link..] });
                    break;
                }
                var label = text[(link + 1)..mid];
                var url = text[(mid + 2)..end];
                var hyperlink = new Hyperlink
                {
                    Foreground = new SolidColorBrush(Color.FromArgb(0xFF, 0x00, 0x78, 0xD7)),
                };
                if (Uri.TryCreate(url, UriKind.Absolute, out var uri))
                {
                    hyperlink.NavigateUri = uri;
                }
                hyperlink.Inlines.Add(new Run { Text = label });
                block.Inlines.Add(hyperlink);
                i = end + 1;
            }
        }
    }

    private static int MinPositive(params int[] values)
    {
        int result = -1;
        foreach (var v in values)
        {
            if (v < 0) continue;
            if (result < 0 || v < result) result = v;
        }
        return result;
    }

    // ---- 解析工具 ----

    private static (int, string)? Heading(string line)
    {
        int hashes = 0;
        while (hashes < line.Length && line[hashes] == '#') hashes++;
        if (hashes == 0 || hashes > 6) return null;
        if (hashes >= line.Length || (line[hashes] != ' ' && line[hashes] != '\t')) return null;
        var body = line[hashes..].Trim();
        if (body.EndsWith('#')) body = body[..^1].TrimEnd();
        return (hashes, body);
    }

    private static bool IsRule(string line)
    {
        var marks = new string(line.Where(c => !char.IsWhiteSpace(c)).ToArray());
        if (marks.Length < 3) return false;
        char first = marks[0];
        if ("-*_".IndexOf(first) < 0) return false;
        return marks.All(c => c == first);
    }

    private static string? BulletItem(string line)
    {
        if (line.Length < 2) return null;
        char first = line[0];
        if ("-*+".IndexOf(first) < 0 || line[1] != ' ') return null;
        return line[2..].Trim();
    }

    private static (int, string)? OrderedItem(string line)
    {
        int digits = 0;
        while (digits < line.Length && char.IsDigit(line[digits])) digits++;
        if (digits == 0 || !int.TryParse(line[..digits], out int number)) return null;
        if (digits >= line.Length || (line[digits] != '.' && line[digits] != ')')) return null;
        if (digits + 1 >= line.Length || line[digits + 1] != ' ') return null;
        return (number, line[(digits + 2)..].Trim());
    }

    private static bool IsTableDivider(string line)
    {
        var trimmed = line.Trim();
        if (!trimmed.StartsWith('|') && !trimmed.EndsWith('|')) return false;
        if (!trimmed.Contains('-')) return false;
        return trimmed.All(c => "|-: ".IndexOf(c) >= 0);
    }

    private static List<string> TableCells(string line)
    {
        var body = line.Trim();
        if (body.StartsWith('|')) body = body[1..];
        if (body.EndsWith('|')) body = body[..^1];
        return body.Split('|').Select(c => c.Trim()).ToList();
    }
}
