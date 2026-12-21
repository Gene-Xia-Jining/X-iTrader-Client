namespace XTrader.Shell.Core;

/// <summary>顶栏的三个区：左贴边、居中、右贴边（与 mac 壳 ToolbarZone 同义）。</summary>
internal enum TopBarZone
{
    Lead,
    Center,
    Trailing,
}

/// <summary>
/// 顶栏药丸排列的纯逻辑（不依赖 WinUI，便于单独推理/替换）。
///
/// 存档形态与 mac 壳一致：一份全局序 + 两个分界（leadEnd / centerEnd）落成一个
/// 字符串 "leadEnd,centerEnd,key1,key2,..."。跨区拖动只挪分界，所以这里只做
/// 「把 key 落到目标区第 N 位」的算术，取放控件由 MainWindow 负责。
/// </summary>
internal static class TopBarOrderModel
{
    /// <summary>存档编码：<c>leadEnd,centerEnd,key1,key2,...</c>（一份全局序 + 两个分界）。
    /// 末尾可再跟 <c>|</c> 与已收进「⋯」的键（逗号分隔，与 mac 壳 collapsed 同义）。</summary>
    internal static string Encode(IReadOnlyList<string> order, int leadEnd, int centerEnd) =>
        $"{leadEnd},{centerEnd},{string.Join(',', order)}";

    /// <summary>带收纳列表的编码：<c>leadEnd,centerEnd,key1,...|collapsed1,collapsed2</c>。</summary>
    internal static string Encode(
        IReadOnlyList<string> order, int leadEnd, int centerEnd, IReadOnlyList<string> collapsed) =>
        $"{Encode(order, leadEnd, centerEnd)}|{string.Join(',', collapsed)}";

    /// <summary>
    /// 解码存档。缺失/格式损坏返回 null；未知键丢弃、缺项补齐，分界收敛到合法范围。
    /// </summary>
    internal static (List<string> Order, int LeadEnd, int CenterEnd)? Decode(
        string? serialized,
        IReadOnlyList<string> knownKeys)
    {
        if (DecodeWithCollapsed(serialized, knownKeys) is { } result)
        {
            return (result.Order, result.LeadEnd, result.CenterEnd);
        }
        return null;
    }

    /// <summary>
    /// 解码存档（含「⋯」收纳列表）。存档格式见 <see cref="Encode(IReadOnlyList{string}, int, int, IReadOnlyList{string})"/>；
    /// 老档没有 <c>|</c> 段时收纳列表为空。收纳列表里只保留仍可收纳且仍在已知项里的键。
    /// </summary>
    internal static (List<string> Order, int LeadEnd, int CenterEnd, List<string> Collapsed)?
        DecodeWithCollapsed(string? serialized, IReadOnlyList<string> knownKeys)
    {
        if (string.IsNullOrWhiteSpace(serialized))
        {
            return null;
        }
        var parts = serialized.Split('|', 2);
        var head = parts[0].Split(',', StringSplitOptions.RemoveEmptyEntries);
        if (head.Length < 2
            || !int.TryParse(head[0], out var leadEnd)
            || !int.TryParse(head[1], out var centerEnd))
        {
            return null;
        }
        // 先取出只在已知键里的原始序（未知键丢弃、去重），最后再补缺
        // （补缺会把仍缺的项追加到尾部）。
        var raw = new List<string>();
        var seen = new HashSet<string>();
        foreach (var key in head.Skip(2))
        {
            if (knownKeys.Contains(key) && seen.Add(key))
            {
                raw.Add(key);
            }
        }
        var order = Sanitize(raw, knownKeys);
        var lead = Math.Clamp(leadEnd, 0, order.Count);
        var center = Math.Clamp(centerEnd, lead, order.Count);
        var collapsed = parts.Length > 1
            ? parts[1].Split(',', StringSplitOptions.RemoveEmptyEntries)
                .Where(k => knownKeys.Contains(k) && IsCollapsible(k))
                .Distinct()
                .ToList()
            : [];
        return (order, lead, center, collapsed);
    }

    /// <summary>去重 + 补缺失：未知项丢弃，缺的项按 <paramref name="knownKeys"/> 顺序追加到尾部。</summary>
    internal static List<string> Sanitize(IEnumerable<string> order, IReadOnlyList<string> knownKeys)
    {
        var seen = new HashSet<string>();
        var clean = new List<string>();
        foreach (var key in order)
        {
            if (knownKeys.Contains(key) && seen.Add(key))
            {
                clean.Add(key);
            }
        }
        foreach (var key in knownKeys)
        {
            if (seen.Add(key))
            {
                clean.Add(key);
            }
        }
        return clean;
    }

    /// <summary>能收进「⋯」的键：除窗控（quit/minimize/zoom）、页面导航（sim/live）
    /// 与「⋯」自身之外的顶栏项。对齐 mac 壳 TopBarPill.isCollapsible。</summary>
    internal static bool IsCollapsible(string key) =>
        key is "server" or "autoTrade" or "faq" or "version" or "theme";

    /// <summary>
    /// 把 <paramref name="key"/> 挪到锚点 <paramref name="anchor"/> 之前，并同步挪分区边界。
    /// 用途：某项默认位置改到锚点之前（如顶栏「常见问题」插到「服务器」之前），
    /// 已在锚点之前时结果与入参相同（幂等）。
    /// 分界按新落点位置调整：落在 lead 区 → lead/center 各 +1；落在 center 区 → center +1。
    /// </summary>
    internal static (List<string> Order, int LeadEnd, int CenterEnd) MoveBefore(
        IReadOnlyList<string> order, int leadEnd, int centerEnd,
        string key, string anchor)
    {
        var list = order.ToList();
        var from = list.IndexOf(key);
        var anchorPos = list.IndexOf(anchor);
        // 已在锚点之前（含紧邻）时不动，保证幂等
        if (from < 0 || anchorPos < 0 || key == anchor || from < anchorPos)
        {
            return (list, leadEnd, centerEnd);
        }
        list.RemoveAt(from);
        var lead = leadEnd - (from < leadEnd ? 1 : 0);
        var center = centerEnd - (from < centerEnd ? 1 : 0);
        var anchorIndex = list.IndexOf(anchor);
        list.Insert(anchorIndex, key);
        if (anchorIndex < lead)
        {
            lead += 1;
            center += 1;
        }
        else if (anchorIndex < center)
        {
            center += 1;
        }
        return (list, lead, center);
    }

    /// <summary>
    /// 把 <paramref name="key"/> 挪到锚点 <paramref name="anchor"/> 之后，并同步挪分区边界。
    /// 用途：某项默认位置改了（如顶栏「⋯」从自动交易之前移到窗口动作之后），
    /// 老存档要跟着走。已在锚点之后时结果与入参相同（幂等）。
    /// 新项跟锚点同区：先按原位置是否落在区内收回一格，再按锚点所在区扩一格。
    /// </summary>
    internal static (List<string> Order, int LeadEnd, int CenterEnd) MoveAfter(
        IReadOnlyList<string> order, int leadEnd, int centerEnd,
        string key, string anchor)
    {
        var list = order.ToList();
        var from = list.IndexOf(key);
        var anchorPos = list.IndexOf(anchor);
        if (from < 0 || anchorPos < 0 || key == anchor)
        {
            return (list, leadEnd, centerEnd);
        }
        list.RemoveAt(from);
        var lead = leadEnd - (from < leadEnd ? 1 : 0);
        var center = centerEnd - (from < centerEnd ? 1 : 0);
        var anchorIndex = list.IndexOf(anchor);
        list.Insert(anchorIndex + 1, key);
        // 锚点在原序里的区归属决定新项落区（锚点自身不因摘除 key 而换区）
        if (anchorPos < leadEnd)
        {
            lead += 1;
            center += 1;
        }
        else if (anchorPos < centerEnd)
        {
            center += 1;
        }
        return (list, lead, center);
    }

    /// <summary>
    /// 把 <paramref name="key"/> 落到目标区第 <paramref name="visibleIndex"/> 位（插到该项之前）。
    /// <paramref name="visibleZone"/> 是目标区当前可见序（含被拖项，与 mac 调用方一致），
    /// 内部会先把它摘掉再定位锚点：可见切片可能是全量的子集，这里映射回全局序。
    /// 返回新的（序、左区末位、中区末位）；无变化时三者与入参相同。
    /// </summary>
    internal static (List<string> Order, int LeadEnd, int CenterEnd) Move(
        IReadOnlyList<string> order,
        int leadEnd,
        int centerEnd,
        string key,
        TopBarZone zone,
        int visibleIndex,
        IReadOnlyList<string> visibleZone)
    {
        var oldPos = order.ToList().IndexOf(key);
        if (oldPos < 0)
        {
            return (order.ToList(), leadEnd, centerEnd);
        }

        var anchors = visibleZone.Where(k => k != key).ToList();
        var next = order.ToList();
        next.RemoveAt(oldPos);
        // 摘掉被拖项后，它原位置之后的分界前移
        var lead = leadEnd - (oldPos < leadEnd ? 1 : 0);
        var center = centerEnd - (oldPos < centerEnd ? 1 : 0);

        int insertAt;
        var anchorPos = visibleIndex < anchors.Count ? next.IndexOf(anchors[visibleIndex]) : -1;
        var lastPos = anchors.Count > 0 ? next.IndexOf(anchors[^1]) : -1;
        if (anchorPos >= 0)
        {
            insertAt = anchorPos;
        }
        else if (lastPos >= 0)
        {
            insertAt = lastPos + 1;
        }
        else
        {
            insertAt = zone switch
            {
                TopBarZone.Lead => lead,
                TopBarZone.Center => center,
                _ => next.Count,
            };
        }

        // 落进哪个区，那个区的分界扩一格
        switch (zone)
        {
            case TopBarZone.Lead:
                lead += 1;
                center += 1;
                break;
            case TopBarZone.Center:
                center += 1;
                break;
        }
        next.Insert(Math.Min(Math.Max(insertAt, 0), next.Count), key);

        return (next, lead, center);
    }
}
