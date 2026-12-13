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
    /// <summary>存档编码：<c>leadEnd,centerEnd,key1,key2,...</c>（一份全局序 + 两个分界）。</summary>
    internal static string Encode(IReadOnlyList<string> order, int leadEnd, int centerEnd) =>
        $"{leadEnd},{centerEnd},{string.Join(',', order)}";

    /// <summary>
    /// 解码存档。缺失/格式损坏返回 null；未知键丢弃、缺项补齐，分界收敛到合法范围。
    /// <paramref name="anchorBefore"/> 非 null 时，先把它指定的新项归位到
    /// <paramref name="anchorKey"/> 之前，再做补缺——老存档没有新项时也能落在设计位置。
    /// </summary>
    internal static (List<string> Order, int LeadEnd, int CenterEnd)? Decode(
        string? serialized,
        IReadOnlyList<string> knownKeys,
        string? anchorKey = null,
        string? anchorBefore = null)
    {
        if (string.IsNullOrWhiteSpace(serialized))
        {
            return null;
        }
        var parts = serialized.Split(',', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length < 2
            || !int.TryParse(parts[0], out var leadEnd)
            || !int.TryParse(parts[1], out var centerEnd))
        {
            return null;
        }
        // 先把只在已知键里的原始序取出来（未知键丢弃、去重），再按需把新项归位，
        // 最后才补缺（补缺会把仍缺的项追加到尾部）。
        var raw = new List<string>();
        var seen = new HashSet<string>();
        foreach (var key in parts.Skip(2))
        {
            if (knownKeys.Contains(key) && seen.Add(key))
            {
                raw.Add(key);
            }
        }
        var order = raw;
        if (anchorKey is not null && anchorBefore is not null)
        {
            (order, leadEnd, centerEnd) = InsertBefore(
                raw, leadEnd, centerEnd, anchorKey, anchorBefore);
        }
        order = Sanitize(order, knownKeys);
        var lead = Math.Clamp(leadEnd, 0, order.Count);
        var center = Math.Clamp(centerEnd, lead, order.Count);
        return (order, lead, center);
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

    /// <summary>
    /// 把后加的 <paramref name="key"/> 插到锚点 <paramref name="anchor"/> 之前，并同步挪分区边界。
    /// 用途：老存档没有新项（如顶栏「⋯」），直接补缺会落到尾部，这里先归位到设计位置。
    /// 已含该 key（新装或已迁移），或不含锚点时原样返回。
    /// 分区边界按新项落点的索引判断：落在 lead 区 → lead/center 各 +1，
    /// 落在 center 区 → center +1，落在 trailing 区 → 分界不变。
    /// </summary>
    internal static (List<string> Order, int LeadEnd, int CenterEnd) InsertBefore(
        IReadOnlyList<string> order, int leadEnd, int centerEnd,
        string key, string anchor)
    {
        var anchorPos = order.ToList().IndexOf(anchor);
        if (order.Contains(key) || anchorPos < 0)
        {
            return (order.ToList(), leadEnd, centerEnd);
        }
        var next = order.ToList();
        next.Insert(anchorPos, key);
        var lead = leadEnd;
        var center = centerEnd;
        if (anchorPos < leadEnd)
        {
            lead += 1;
            center += 1;
        }
        else if (anchorPos < centerEnd)
        {
            center += 1;
        }
        return (next, lead, center);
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
