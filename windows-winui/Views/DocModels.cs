using System.Collections.Generic;

namespace XTrader.Shell.Views;

/// <summary>
/// 应用内文档：用户手册 / 系统设计的条目模型与内容。
/// 与 mac 壳 DocModels.swift 逐条对应（两端的文案必须一致，见 AGENTS.md）。
/// 内容写死在 C# 里，不经资源文件，与 mac 侧同样做法。
/// </summary>
internal sealed record DocItem(string Id, string? Group, string Title, string Detail);

/// <summary>用户手册的节目录（固定顺序）。</summary>
internal enum HelpTopic
{
    Start,
    Chart,
    Account,
    AutoTrade,
    Settings,
    Knowledge,
    Faq,
}

/// <summary>系统设计的节目录（固定顺序）。</summary>
internal enum DesignTopic
{
    Overview,
    Layers,
    Execution,
    Sizing,
    Storage,
    Rpc,
    Release,
    Boundary,
}

internal static class DocTopicInfo
{
    public static string Title(HelpTopic t) => t switch
    {
        HelpTopic.Start => "开始使用",
        HelpTopic.Chart => "行情图",
        HelpTopic.Account => "账户与成交",
        HelpTopic.AutoTrade => "自动交易",
        HelpTopic.Settings => "设置与更新",
        HelpTopic.Knowledge => "期货知识",
        HelpTopic.Faq => "常见问题",
        _ => "",
    };

    public static string Glyph(HelpTopic t) => t switch
    {
        HelpTopic.Start => "\uE768",      // Play
        HelpTopic.Chart => "\uE9D2",      // Chart/area
        HelpTopic.Account => "\uE8FD",    // List
        HelpTopic.AutoTrade => "\uE945",  // Lightning
        HelpTopic.Settings => "\uE713",   // Settings
        HelpTopic.Knowledge => "\uE8FD",  // List/book
        HelpTopic.Faq => "\uE897",        // Help
        _ => "\uE8A5",
    };

    public static string Title(DesignTopic t) => t switch
    {
        DesignTopic.Overview => "总览",
        DesignTopic.Layers => "分层",
        DesignTopic.Execution => "信号与执行",
        DesignTopic.Sizing => "仓位管理",
        DesignTopic.Storage => "数据与存储",
        DesignTopic.Rpc => "RPC 协议",
        DesignTopic.Release => "更新与打包",
        DesignTopic.Boundary => "设计边界",
        _ => "",
    };

    public static string Glyph(DesignTopic t) => t switch
    {
        DesignTopic.Overview => "\uE946",     // Info
        DesignTopic.Layers => "\uE81E",       // Map/layers
        DesignTopic.Execution => "\uE8AB",    // Switch
        DesignTopic.Sizing => "\uE8EF",       // Calculator-ish (multiply)
        DesignTopic.Storage => "\uE8F1",      // Save/database
        DesignTopic.Rpc => "\uE8AB",          // arrows
        DesignTopic.Release => "\uE7B8",      // Package
        DesignTopic.Boundary => "\uE72E",     // Shield/lock
        _ => "\uE8A5",
    };
}
