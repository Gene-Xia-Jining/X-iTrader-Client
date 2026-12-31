using System.Text.Json.Nodes;

namespace XTrader.Shell.State;

// MARK: - 交易记录模型（协议字段见 src/backend/PROTOCOL.md 的 trading.records）

/// <summary>
/// 账户资金快照。TqSdk 未就绪的字段后端转 null，因此全部可空。
/// </summary>
public sealed class AccountSnapshot
{
    public double? Balance { get; init; }
    public double? Available { get; init; }
    public double? Margin { get; init; }
    public double? FloatProfit { get; init; }
    public double? PositionProfit { get; init; }
    public double? CloseProfit { get; init; }
    public double? Commission { get; init; }
    public double? RiskRatio { get; init; }
    public double? PreBalance { get; init; }
    public double? StaticBalance { get; init; }

    public static AccountSnapshot From(JsonObject? dict)
    {
        if (dict is null)
        {
            return new AccountSnapshot();
        }
        return new AccountSnapshot
        {
            Balance = JsonHelpers.Double(dict["balance"]),
            Available = JsonHelpers.Double(dict["available"]),
            Margin = JsonHelpers.Double(dict["margin"]),
            FloatProfit = JsonHelpers.Double(dict["float_profit"]),
            PositionProfit = JsonHelpers.Double(dict["position_profit"]),
            CloseProfit = JsonHelpers.Double(dict["close_profit"]),
            Commission = JsonHelpers.Double(dict["commission"]),
            RiskRatio = JsonHelpers.Double(dict["risk_ratio"]),
            PreBalance = JsonHelpers.Double(dict["pre_balance"]),
            StaticBalance = JsonHelpers.Double(dict["static_balance"]),
        };
    }
}

/// <summary>持仓行：一个合约的多空各成一行</summary>
public sealed class PositionRecord
{
    public string Symbol { get; init; } = "";
    public string Direction { get; init; } = "";
    public int Volume { get; init; }
    public double? OpenPrice { get; init; }
    public double? PositionPrice { get; init; }
    public double? LastPrice { get; init; }
    public double? FloatProfit { get; init; }
    public double? Commission { get; init; }
    public double? Margin { get; init; }

    public static PositionRecord? From(JsonObject dict)
    {
        if (dict["symbol"]?.GetValue<string>() is not { Length: > 0 } symbol)
        {
            return null;
        }
        return new PositionRecord
        {
            Symbol = symbol,
            Direction = dict["direction"]?.GetValue<string>() ?? "",
            Volume = JsonHelpers.Int(dict["volume"]) ?? 0,
            OpenPrice = JsonHelpers.Double(dict["open_price"]),
            PositionPrice = JsonHelpers.Double(dict["position_price"]),
            LastPrice = JsonHelpers.Double(dict["last_price"]),
            FloatProfit = JsonHelpers.Double(dict["float_profit"]),
            Commission = JsonHelpers.Double(dict["commission"]),
            Margin = JsonHelpers.Double(dict["margin"]),
        };
    }
}

/// <summary>委托单行</summary>
public sealed class OrderRecord
{
    public string Id { get; init; } = "";
    public string Symbol { get; init; } = "";
    public string DirectionText { get; init; } = "";
    public string OffsetText { get; init; } = "";
    public int VolumeOrigin { get; init; }
    public int VolumeLeft { get; init; }
    public double? LimitPrice { get; init; }
    public double? TradePrice { get; init; }
    public string StatusText { get; init; } = "";
    public string LastMsg { get; init; } = "";
    public string InsertTime { get; init; } = "";
    public string Source { get; init; } = "智能信号";

    public static OrderRecord? From(JsonObject dict)
    {
        if (dict["order_id"]?.GetValue<string>() is not { Length: > 0 } id)
        {
            return null;
        }
        return new OrderRecord
        {
            Id = id,
            Symbol = dict["symbol"]?.GetValue<string>() ?? "",
            DirectionText = dict["direction_text"]?.GetValue<string>() ?? "",
            OffsetText = dict["offset_text"]?.GetValue<string>() ?? "",
            VolumeOrigin = JsonHelpers.Int(dict["volume_orign"]) ?? 0,
            VolumeLeft = JsonHelpers.Int(dict["volume_left"]) ?? 0,
            LimitPrice = JsonHelpers.Double(dict["limit_price"]),
            TradePrice = JsonHelpers.Double(dict["trade_price"]),
            StatusText = dict["status_text"]?.GetValue<string>() ?? "",
            LastMsg = dict["last_msg"]?.GetValue<string>() ?? "",
            InsertTime = dict["insert_time"]?.GetValue<string>() ?? "",
            Source = dict["source"]?.GetValue<string>() ?? "智能信号",
        };
    }
}

/// <summary>成交行</summary>
public sealed class TradeRecord
{
    public string Id { get; init; } = "";
    public string OrderId { get; init; } = "";
    public string Symbol { get; init; } = "";
    public string DirectionText { get; init; } = "";
    public string OffsetText { get; init; } = "";
    public double? Price { get; init; }
    public int Volume { get; init; }
    public string TradeTime { get; init; } = "";
    public double? RealizedProfit { get; init; }
    public double? Commission { get; init; }
    public double? OpenPrice { get; init; }     // 平仓行的 FIFO 配对开仓均价（开仓单 / 配不满为 null）
    public string OpenTime { get; init; } = ""; // 配对的队首开仓时间（可空）
    public string Source { get; init; } = "智能信号";

    public static TradeRecord? From(JsonObject dict)
    {
        if (dict["trade_id"]?.GetValue<string>() is not { Length: > 0 } id)
        {
            return null;
        }
        return new TradeRecord
        {
            Id = id,
            OrderId = dict["order_id"]?.GetValue<string>() ?? "",
            Symbol = dict["symbol"]?.GetValue<string>() ?? "",
            DirectionText = dict["direction_text"]?.GetValue<string>() ?? "",
            OffsetText = dict["offset_text"]?.GetValue<string>() ?? "",
            Price = JsonHelpers.Double(dict["price"]),
            Volume = JsonHelpers.Int(dict["volume"]) ?? 0,
            TradeTime = dict["trade_time"]?.GetValue<string>() ?? "",
            RealizedProfit = JsonHelpers.Double(dict["realized_profit"]),
            Commission = JsonHelpers.Double(dict["commission"]),
            OpenPrice = JsonHelpers.Double(dict["open_price"]),
            OpenTime = dict["open_time"]?.GetValue<string>() ?? "",
            Source = dict["source"]?.GetValue<string>() ?? "智能信号",
        };
    }
}

/// <summary>
/// 一条失败信号（K 线失败标记 + 点击补单的数据源）。
///
/// ExecTime / ExecPrice 来自信号本身（收盘确认策略）：服务器按上一根收盘价判定、
/// 下一根开盘成交，ExecTime 就是那根「可成交」K 线的起点。逐 tick 策略
/// （1006 包络 / 比价回归）盘中即成交、不带这两个字段，Locator 为 "received"，
/// 壳端按 ReceivedAt 近似到最近一根并在标记上注明位置为近似。
/// </summary>
public sealed class FailedSignalRecord
{
    public string SignalId { get; init; } = "";
    public string Symbol { get; init; } = "";
    public string Side { get; init; } = "";
    public double? Price { get; init; }
    public int TargetPosition { get; init; }
    public int ReceivedAt { get; init; }
    public string Error { get; init; } = "";
    public int? ExecTime { get; init; }
    public double? ExecPrice { get; init; }
    /// <summary>"exec" = 信号自带定位；"received" = 按收到时间近似</summary>
    public string Locator { get; init; } = "received";

    public bool IsShort => Side == "short" || TargetPosition < 0;
    public bool IsApproximate => Locator != "exec";

    public static FailedSignalRecord? From(JsonObject dict)
    {
        if (dict["signal_id"]?.GetValue<string>() is not { Length: > 0 } id)
        {
            return null;
        }
        if (dict["symbol"]?.GetValue<string>() is not { Length: > 0 } symbol)
        {
            return null;
        }
        return new FailedSignalRecord
        {
            SignalId = id,
            Symbol = symbol,
            Side = dict["side"]?.GetValue<string>() ?? "",
            Price = JsonHelpers.Double(dict["price"]),
            TargetPosition = JsonHelpers.Int(dict["target_position"]) ?? 0,
            ReceivedAt = JsonHelpers.Int(dict["received_at"]) ?? 0,
            Error = dict["error"]?.GetValue<string>() ?? "",
            ExecTime = JsonHelpers.Int(dict["exec_time"]),
            ExecPrice = JsonHelpers.Double(dict["exec_price"]),
            Locator = dict["locator"]?.GetValue<string>() ?? "received",
        };
    }
}


/// <summary>单个账户的交易记录快照（取数失败时 Error 非空，其余为空）</summary>
public sealed class AccountRecords
{
    public string Id { get; init; } = "";
    public string Kind { get; init; } = "";
    public string Label { get; init; } = "";
    public string Error { get; init; } = "";
    public AccountSnapshot Account { get; init; } = new();
    public IReadOnlyList<PositionRecord> Positions { get; init; } = [];
    public IReadOnlyList<OrderRecord> Orders { get; init; } = [];
    public IReadOnlyList<TradeRecord> Trades { get; init; } = [];

    public static AccountRecords? From(JsonObject dict)
    {
        if (dict["account_id"]?.GetValue<string>() is not { Length: > 0 } id)
        {
            return null;
        }
        return new AccountRecords
        {
            Id = id,
            Kind = dict["kind"]?.GetValue<string>() ?? "",
            Label = dict["label"]?.GetValue<string>() ?? id,
            Error = dict["error"]?.GetValue<string>() ?? "",
            Account = AccountSnapshot.From(dict["account"] as JsonObject),
            Positions = JsonHelpers.ObjectList(dict["positions"]).Select(PositionRecord.From).OfType<PositionRecord>().ToList(),
            Orders = JsonHelpers.ObjectList(dict["orders"]).Select(OrderRecord.From).OfType<OrderRecord>().ToList(),
            Trades = JsonHelpers.ObjectList(dict["trades"]).Select(TradeRecord.From).OfType<TradeRecord>().ToList(),
        };
    }
}

// MARK: - K 线行情模型（后端 klines RPC 契约）与图表工具

/// <summary>K 线单根数据（datetime 为毫秒时间戳）</summary>
public sealed class KlineBar
{
    public long Datetime { get; init; }
    public double? Open { get; init; }
    public double? High { get; init; }
    public double? Low { get; init; }
    public double? Close { get; init; }
    public double? Volume { get; init; }

    public static KlineBar? From(JsonObject dict)
    {
        if (dict["datetime"]?.GetValue<long>() is not { } dt)
        {
            return null;
        }
        return new KlineBar
        {
            Datetime = dt,
            Open = JsonHelpers.Double(dict["open"]),
            High = JsonHelpers.Double(dict["high"]),
            Low = JsonHelpers.Double(dict["low"]),
            Close = JsonHelpers.Double(dict["close"]),
            Volume = JsonHelpers.Double(dict["volume"]),
        };
    }
}

/// <summary>品种交易时段表（来源：tqsdk quote 的 trading_time）。day = 白盘、night = 夜盘，
/// 每项为 ["HH:MM:SS", "HH:MM:SS"]。tqsdk 夜盘跨零点有把次日时间加 24 小时的写法
/// （如 "25:00:00"），也兼容 end 早于 start 的写法；两者都归一到 00:00–24:00 轴，
/// 跨零点拆成两段。</summary>
public sealed class TradingTimeTable : IEquatable<TradingTimeTable>
{
    public static readonly TradingTimeTable Empty = new([], []);

    public IReadOnlyList<string[]> Day { get; }
    public IReadOnlyList<string[]> Night { get; }

    public TradingTimeTable(IReadOnlyList<string[]> day, IReadOnlyList<string[]> night)
    {
        Day = day;
        Night = night;
    }

    public bool IsEmpty => Day.Count == 0 && Night.Count == 0;

    public static TradingTimeTable From(JsonObject? dict)
    {
        if (dict is null)
        {
            return Empty;
        }
        return new TradingTimeTable(ParseSide(dict["day"]), ParseSide(dict["night"]));
    }

    private static IReadOnlyList<string[]> ParseSide(JsonNode? node)
    {
        if (node is not JsonArray array)
        {
            return [];
        }
        var result = new List<string[]>();
        foreach (var item in array)
        {
            if (item is JsonArray pair && pair.Count >= 2 &&
                pair[0]?.GetValue<string>() is { } start &&
                pair[1]?.GetValue<string>() is { } end)
            {
                result.Add([start, end]);
            }
        }
        return result;
    }

    /// <summary>交易时段映射到 00:00–24:00 分钟轴（0..1440，左闭右开）的区间：
    /// 直接时段为单段；跨零点拆成 [start,1440] 与 [0,end-1440] 两段。</summary>
    public IReadOnlyList<(double Start, double End)> MinuteRanges()
    {
        var result = new List<(double, double)>();
        foreach (var side in new[] { Day, Night })
        {
            foreach (var pair in side)
            {
                if (pair.Length < 2 ||
                    Minutes(pair[0]) is not { } start ||
                    Minutes(pair[1]) is not { } end)
                {
                    continue;
                }
                if (end <= start)
                {
                    end += 1440;
                }
                if (end <= 1440)
                {
                    result.Add((start, end));
                }
                else
                {
                    result.Add((start, 1440));
                    result.Add((0, end - 1440));
                }
            }
        }
        return result;
    }

    /// <summary>不可交易时段：00:00–24:00 去掉可交易时段（合并重叠后）的补集，按起点升序。
    /// 时段表为空 / 全部解析失败时返回整段 [0,1440]（整条显示不可交易）。
    /// 红绿分区各自独立铺色，不再把绿半透明叠在红底上（叠加会混成灰绿，颜色发闷）。</summary>
    public IReadOnlyList<(double Start, double End)> NonTradingRanges()
    {
        var clipped = new List<(double Start, double End)>();
        foreach (var seg in MinuteRanges())
        {
            var start = Math.Max(0, Math.Min(1440, seg.Start));
            var end = Math.Max(0, Math.Min(1440, seg.End));
            if (end > start)
            {
                clipped.Add((start, end));
            }
        }
        clipped.Sort((a, b) => a.Start.CompareTo(b.Start));
        var merged = new List<(double Start, double End)>();
        foreach (var seg in clipped)
        {
            if (merged.Count > 0 && seg.Start <= merged[^1].End)
            {
                merged[^1] = (merged[^1].Start, Math.Max(merged[^1].End, seg.End));
            }
            else
            {
                merged.Add(seg);
            }
        }
        var result = new List<(double Start, double End)>();
        var cursor = 0.0;
        foreach (var seg in merged)
        {
            if (seg.Start > cursor)
            {
                result.Add((cursor, seg.Start));
            }
            cursor = Math.Max(cursor, seg.End);
        }
        if (cursor < 1440)
        {
            result.Add((cursor, 1440));
        }
        return result;
    }

    /// <summary>"HH:MM:SS" / "HH:MM" → 自 00:00 起的分钟数；小时可 ≥ 24（tqsdk 跨零点写法）。</summary>
    public static double? Minutes(string text)
    {
        var parts = text.Split(':');
        if (parts.Length < 2 ||
            !int.TryParse(parts[0], out var hour) ||
            !int.TryParse(parts[1], out var minute) ||
            hour < 0 || minute < 0 || minute >= 60)
        {
            return null;
        }
        return hour * 60 + minute;
    }

    /// <summary>红绿交界处（每段交易时段的起止点，去重升序）与对应的时分文案（如 "09:00"），
    /// 轴两端固定标出起止时间（00:00 / 24:00）。</summary>
    public IReadOnlyList<(double Minutes, string Text)> BoundaryLabels()
    {
        var seen = new HashSet<int>();
        var result = new List<(double, string)>();
        foreach (var seg in MinuteRanges())
        {
            foreach (var m in new[] { seg.Start, seg.End })
            {
                if (seen.Add((int)Math.Round(m)))
                {
                    result.Add((m, FormatMinutes(m)));
                }
            }
        }
        foreach (var m in new[] { 0.0, 1440.0 })
        {
            if (seen.Add((int)m))
            {
                result.Add((m, FormatMinutes(m)));
            }
        }
        result.Sort((a, b) => a.Item1.CompareTo(b.Item1));
        return result;
    }

    public static string FormatMinutes(double minutes)
    {
        var total = (int)Math.Round(minutes);
        return $"{total / 60:00}:{total % 60:00}";
    }

    public bool Equals(TradingTimeTable? other)
    {
        if (other is null)
        {
            return false;
        }
        return Signature(this) == Signature(other);
    }

    public override bool Equals(object? obj) => obj is TradingTimeTable other && Equals(other);

    public override int GetHashCode() => Signature(this).GetHashCode();

    private static string Signature(TradingTimeTable table) =>
        string.Join("|", new[] { table.Day, table.Night }
            .Select(side => string.Join(",", side.Select(pair => string.Join("~", pair)))));
}

/// <summary>行情区周期档位（与后端 DURATIONS 一一对应；Code 即工具条胶囊文案）</summary>
public sealed class KlineDuration
{
    public static readonly KlineDuration Day = new("1d", 86_400);
    public static readonly KlineDuration Hour = new("1h", 3_600);
    public static readonly KlineDuration M30 = new("30m", 1_800);
    public static readonly KlineDuration M15 = new("15m", 900);
    public static readonly KlineDuration M5 = new("5m", 300);

    // 周期按钮从左到右按「短周期 → 长周期」排列（5M 15M 30M 1H 1D）
    public static readonly IReadOnlyList<KlineDuration> All = [M5, M15, M30, Hour, Day];
    public const string Default = "15m";

    public string Code { get; }
    public int Seconds { get; }

    private KlineDuration(string code, int seconds)
    {
        Code = code;
        Seconds = seconds;
    }

    public static KlineDuration FromCode(string? code) =>
        All.FirstOrDefault(d => d.Code == code) ?? M15;
}

/// <summary>画在 K 线上的成交标记（本单开仓价线 + 成交点）</summary>
public sealed class ChartTradeMark
{
    public string Id { get; init; } = "";
    public string Symbol { get; init; } = "";
    public long TimeMs { get; init; }
    public bool IsOpen { get; init; }
    public bool IsLong { get; init; }
    public double Price { get; init; }
    public int Volume { get; init; }
    public double? Profit { get; init; }
}

/// <summary>当前持仓对应的「本单」信息（本单三角形 / 开仓价线数据源）。
/// 取账户快照里的真实持仓，不靠「该品种最后一笔成交是开仓」的启发式——
/// 主力换月后旧合约残仓仍在、或同时持多个合约时，启发式会把别的合约平仓误判为本单已结束。</summary>
public sealed class ChartPositionMark
{
    public string Symbol { get; init; } = "";
    public bool IsLong { get; init; }
    public double OpenPrice { get; init; }
    public long? OpenTimeMs { get; init; }   // 从成交标记里配到的同合约同方向开仓时间，配不到为 null
}

/// <summary>画在 K 线上的一笔交易连线（开仓价 → 平仓价，FIFO 配对）</summary>
public sealed class ChartTradeLine
{
    public string Id { get; init; } = "";
    public bool IsLong { get; init; }
    public int OpenIdx { get; init; }
    public double OpenPrice { get; init; }
    public int CloseIdx { get; init; }
    public double ClosePrice { get; init; }
}

/// <summary>
/// 历史交易三角并入 K 线图纵轴值域时，只算「视口内实际画出来的部分」。
/// 与服务端 0.4.125 / mac 端 iTraderCore.ChartTradeRange 同口径：三角横贯视口
/// （开仓根在视口左外）时，开仓价常远离当前 K 线区间；若把视口外的开仓价并入
/// 值域，纵轴会被撑大数倍、K 线被压扁。斜边按视口根下标区间裁剪取价格范围——
/// 竖边与底边从视口外的开仓价出发，超出值域的部分由绘图区 clip 掉，不参与值域。
/// </summary>
public static class ChartTradeRange
{
    /// <summary>
    /// 一条线段 (ix1, p1) → (ix2, p2) 裁到视口根下标区间 [lo, hi] 后的价格范围
    /// （Low, High）；与视口无交返回 null。竖边（ix1 == ix2）在视口内时返回两端价。
    /// </summary>
    public static (double Low, double High)? SegmentRange(
        double ix1, double p1, double ix2, double p2, double lo, double hi)
    {
        if (ix1 == ix2)
        {
            return ix1 >= lo && ix1 <= hi ? (Math.Min(p1, p2), Math.Max(p1, p2)) : null;
        }
        var left = Math.Min(ix1, ix2);
        var right = Math.Max(ix1, ix2);
        var clipLo = Math.Max(left, lo);
        var clipHi = Math.Min(right, hi);
        if (clipLo > clipHi) return null;
        double PriceAt(double x) => p1 + (p2 - p1) * (x - ix1) / (ix2 - ix1);
        var a = PriceAt(clipLo);
        var b = PriceAt(clipHi);
        return (Math.Min(a, b), Math.Max(a, b));
    }

    /// <summary>
    /// 视口左/右边界换算成根下标坐标：第 start 根蜡烛左沿在 start-0.5，
    /// 第 end-1 根蜡烛右沿在 end-0.5（与 XGlobal 的 +candleWidth/2 口径一致）。
    /// </summary>
    private static (double Lo, double Hi) ClipLimits(int start, int end) =>
        (start - 0.5, end - 0.5);

    /// <summary>
    /// 已配对三角在视口内画出来的价格范围（值域并入用）。
    /// 斜边按视口根下标区间裁剪后取价格范围；竖边不并入：它的一端就是开仓价，
    /// 并入等于把视口外的开仓价又撑回值域。
    /// </summary>
    public static (double Low, double High)? TradeRange(
        int openIdx, double openPrice, int closeIdx, double closePrice, int start, int end)
    {
        var (lo, hi) = ClipLimits(start, end);
        return SegmentRange(openIdx, openPrice, closeIdx, closePrice, lo, hi);
    }

    /// <summary>
    /// 本单持仓三角（开仓根 → 最新根）在视口内画出来的价格范围。
    /// 绘制语义：开仓根在视口左外时三角从视口左缘以开仓价起笔（x 钳到视口左缘、
    /// 价格仍是开仓价），不是按斜边插值，所以价格范围就是两端价的 min/max；
    /// 开仓根在视口右外（视口平移到开仓之前的历史）时不画三角，不并入值域。
    /// </summary>
    public static (double Low, double High)? PositionRange(
        int openIdx, double openPrice, int lastIdx, double? lastClose, int start, int end)
    {
        if (lastClose is not { } close) return null;
        if (openIdx >= end) return null;
        return (Math.Min(openPrice, close), Math.Max(openPrice, close));
    }
}

/// <summary>行情区图表与明细表共用的工具（品种码对齐 / 格式化）</summary>
public static class ChartTool
{
    /// <summary>
    /// 品种码：KQ.m@CZCE.SA / CZCE.SA505 / SA → sa（取最后一段的字母前缀并统一小写，
    /// 与后端 _extract_variety 同规则：裸码、主连、实际合约归一到同一品种码）。
    /// K 线是主连、成交是实际合约，二者按品种码对齐。
    /// 必须小写：服务器下发的裸码是大写（AU），天勤主连符号是 KQ.m@SHFE.au，
    /// 不统一大小写会让两者判为不同品种，把后端返回的 K 线全部过滤掉。
    /// </summary>
    public static string Variety(string symbol)
    {
        var parts = symbol.Split('.');
        var code = parts.Length > 0 ? parts[^1] : symbol;
        var letters = new System.Text.StringBuilder();
        foreach (var ch in code)
        {
            if (char.IsLetter(ch))
            {
                letters.Append(ch);
            }
            else if (letters.Length > 0)
            {
                break;
            }
        }
        return letters.ToString().ToLowerInvariant();
    }

    /// <summary>成交/持仓的 symbol 是否属于当前 K 线显示目标：
    /// K 线看实际合约（contractSymbol 非空）时精确匹配该合约；看主连/裸码时按品种码匹配。</summary>
    public static bool MatchesKlineTarget(string symbol, string varietyCode, string? contractSymbol) =>
        !string.IsNullOrEmpty(contractSymbol)
            ? symbol == contractSymbol
            : Variety(symbol) == varietyCode;

    /// <summary>成交类型：开多 / 开空 / 平多 / 平空（多=红、空=绿的配色口径）</summary>
    public static (string Text, bool IsLong) TradeTypeText(string directionText, string offsetText)
    {
        var isBuy = directionText.Contains("买");
        var isOpen = offsetText.Contains("开");
        var isLong = isOpen ? isBuy : !isBuy;
        return ($"{(isOpen ? "开" : "平")}{(isLong ? "多" : "空")}", isLong);
    }

    /// <summary>
    /// 成交时间是否落在指定日期范围，口径对齐后端 trading.records 的 date_range：
    /// today=北京时间当日、30d=最近 29 天（含今日）、1y=最近 365 天（含今日）、all=不限、
    /// custom=自定义起止日期（含起止当天，传入按北京时间格式化的 yyyy-MM-dd）。
    /// 日期串 yyyy-MM-dd 字典序即时间序，直接比较即可。
    /// </summary>
    public static bool IsTradeInRange(
        string tradeTime, string dateRange, string? customStartDay = null, string? customEndDay = null)
    {
        if (dateRange == "all") return true;
        var day = tradeTime.Length >= 10 ? tradeTime[..10] : "";
        if (day.Length != 10) return false;
        if (dateRange == "custom")
        {
            if (string.IsNullOrEmpty(customStartDay) || string.IsNullOrEmpty(customEndDay)) return true;
            var (lo, hi) = string.CompareOrdinal(customStartDay, customEndDay) <= 0
                ? (customStartDay, customEndDay)
                : (customEndDay, customStartDay);
            return string.CompareOrdinal(day, lo) >= 0 && string.CompareOrdinal(day, hi) <= 0;
        }
        var now = DateTimeOffset.UtcNow.ToOffset(TimeSpan.FromHours(8)).DateTime.Date;
        return dateRange switch
        {
            "today" => day == now.ToString("yyyy-MM-dd"),
            "30d" => string.CompareOrdinal(day, now.AddDays(-29).ToString("yyyy-MM-dd")) >= 0,
            "1y" => string.CompareOrdinal(day, now.AddDays(-365).ToString("yyyy-MM-dd")) >= 0,
            _ => true,
        };
    }

    /// <summary>把日期按北京时间格式化为 yyyy-MM-dd（自定义区间过滤用，与成交时间的日期串同口径）</summary>
    public static string BeijingDay(DateTimeOffset date) =>
        date.ToOffset(TimeSpan.FromHours(8)).ToString("yyyy-MM-dd");

    /// <summary>成交量格式：≥1万 显示 x.x万，否则整数（对齐设计稿 20.4万 / 63758）</summary>
    public static string FormatVolume(double v) =>
        v >= 10_000
            ? (v / 10_000 >= 100 ? $"{(int)(v / 10_000)}万" : $"{v / 10_000:0.0}万")
            : $"{(int)v}";

    /// <summary>
    /// 拆成交时间为日期 / 时间两列：后端格式 "yyyy-MM-dd HH:mm:ss[.FFF]"（空格分隔），
    /// 无空格时整串当日期、时间留空。与 mac 端 ChartTool.splitTradeTime 同口径。
    /// </summary>
    public static (string Date, string Time) SplitTradeTime(string text)
    {
        var space = text.IndexOf(' ');
        return space < 0
            ? (text, "")
            : (text[..space], text[(space + 1)..]);
    }

    /// <summary>成交详情价格：期货小数位不定，最多三位后去掉多余尾零（与账户信息页同口径）</summary>
    public static string DetailPrice(double? value)
    {
        if (value is not { } v) return "—";
        var text = v.ToString("0.000", System.Globalization.CultureInfo.InvariantCulture).TrimEnd('0');
        return text.EndsWith('.') ? text[..^1] : text;
    }

    /// <summary>成交详情金额/盈亏：两位小数，空值显示 —</summary>
    public static string DetailMoney(double? value) =>
        value is { } v ? v.ToString("0.00", System.Globalization.CultureInfo.InvariantCulture) : "—";

    public static string DetailSigned(double? value) =>
        value is { } v ? v.ToString("+0.00;-0.00", System.Globalization.CultureInfo.InvariantCulture) : "—";

    /// <summary>价格格式：一位小数（与设计稿 1007.0 一致）</summary>
    public static string FormatPrice(double v) => $"{v:0.0}";

    /// <summary>盈亏带符号格式：+300 / -340</summary>
    public static string FormatProfit(double v) => $"{v:+0;-0;+0}";

    /// <summary>后端 trade_time（yyyy-MM-dd HH:mm:ss[.FFF]，北京时间）→ 毫秒时间戳</summary>
    public static long? ParseTradeTime(string text)
    {
        // 中国无夏令时，固定 +8 偏移（同后端 _time_text 口径），不依赖系统时区。
        // 天勤成交时间带毫秒段（22:00:00.807），精确解析失败再退无毫秒格式。
        // 输入串是北京时间：AssumeUniversal 会把它当 UTC（少 8 小时），导致成交/开仓
        // 根比真实时间晚 8 根小时、历史三角形端点越出数据范围画不出来——
        // 对齐 mac 端 parseTradeTime 的「解析后减 8 小时」口径
        if (!DateTimeOffset.TryParseExact(
                text,
                new[] { "yyyy-MM-dd HH:mm:ss.FFF", "yyyy-MM-dd HH:mm:ss" },
                System.Globalization.CultureInfo.InvariantCulture,
                System.Globalization.DateTimeStyles.AssumeUniversal,
                out var parsed))
        {
            return null;
        }
        return parsed.AddHours(-8).ToUnixTimeMilliseconds();
    }

    /// <summary>成交记录 → K 线标记（按 K 线显示目标过滤：实际合约精确、主连按品种码）。
    /// 按成交时间升序输出：后端推送为最新在前（明细表展示序），而 FIFO 配对与「最后一笔开仓」都要求升序</summary>
    public static IReadOnlyList<ChartTradeMark> MarksFrom(IEnumerable<TradeRecord> trades, string varietyCode, string? contractSymbol = null) =>
        trades
            .Where(t => MatchesKlineTarget(t.Symbol, varietyCode, contractSymbol)
                        && t.Price is { } price
                        && ParseTradeTime(t.TradeTime) is { } timeMs)
            .Select(t =>
            {
                // Where 已保证二者非空；模式变量作用域不延续到本 lambda，这里重新取值
                var price = t.Price ?? 0;
                var timeMs = ParseTradeTime(t.TradeTime) ?? 0;
                var (text, isLong) = TradeTypeText(t.DirectionText, t.OffsetText);
                return new ChartTradeMark
                {
                    Id = t.Id,
                    Symbol = t.Symbol,
                    TimeMs = timeMs,
                    IsOpen = text.StartsWith("开"),
                    IsLong = isLong,
                    Price = price,
                    Volume = t.Volume,
                    Profit = t.RealizedProfit,
                };
            })
            .OrderBy(m => m.TimeMs)
            .ToList();

    /// <summary>
    /// 平仓行（带后端 FIFO 配对均价与队首开仓时间）→ 开→平连线，映射到 K 线根下标。
    /// 配对来自后端（含跨日历史开仓），壳端只有当日成交、无法自行重放出一致配对。
    /// bars 为空时返回空表。
    /// </summary>
    public static IReadOnlyList<ChartTradeLine> LinesFrom(IReadOnlyList<TradeRecord> trades, string varietyCode, IReadOnlyList<KlineBar> bars, int durationSeconds, string? contractSymbol = null)
    {
        var lines = new List<ChartTradeLine>();
        if (bars.Count == 0)
        {
            return lines;
        }
        foreach (var t in trades)
        {
            if (!MatchesKlineTarget(t.Symbol, varietyCode, contractSymbol)
                || t.Price is not { } price
                || t.OpenPrice is not { } openPrice
                || ParseTradeTime(t.OpenTime) is not { } openMs
                || ParseTradeTime(t.TradeTime) is not { } closeMs)
            {
                continue;
            }
            // 连线端点用严格区间匹配：数据外的成交不编造到数据边界（跳转的 GlobalBarIndex 仍就近钳制）
            var openIdx = StrictBarIndex(bars, openMs, durationSeconds);
            var closeIdx = StrictBarIndex(bars, closeMs, durationSeconds);
            if (openIdx is null || closeIdx is null)
            {
                continue;
            }
            var (_, isLong) = TradeTypeText(t.DirectionText, t.OffsetText);
            lines.Add(new ChartTradeLine
            {
                Id = t.Id,
                IsLong = isLong,
                OpenIdx = openIdx.Value,
                OpenPrice = openPrice,
                CloseIdx = closeIdx.Value,
                ClosePrice = price,
            });
        }
        return lines;
    }

    /// <summary>成交必须落在数据范围内（首根开盘 ≤ 成交 < 末根收盘），数据外返回 null</summary>
    private static int? StrictBarIndex(IReadOnlyList<KlineBar> bars, long timeMs, int durationSeconds)
    {
        if (timeMs < bars[0].Datetime || timeMs >= bars[^1].Datetime + durationSeconds * 1000L)
        {
            return null;
        }
        return GlobalBarIndex(bars, timeMs);
    }

    /// <summary>timeMs 所在根的下标：最后一个 datetime &lt;= timeMs 的位置，越界钳制到两端</summary>
    public static int GlobalBarIndex(IReadOnlyList<KlineBar> bars, long timeMs)
    {
        if (timeMs < bars[0].Datetime)
        {
            return 0;
        }
        if (timeMs >= bars[^1].Datetime)
        {
            return bars.Count - 1;
        }
        int lo = 0, hi = bars.Count - 1;
        while (lo < hi)
        {
            var mid = (lo + hi + 1) / 2;
            if (bars[mid].Datetime <= timeMs)
            {
                lo = mid;
            }
            else
            {
                hi = mid - 1;
            }
        }
        return lo;
    }

    /// <summary>
    /// 失败信号 → 图上标记。符号按品种码对齐 K 线，与成交标记同一套匹配规则。
    /// 定位：收盘确认策略按信号自带 ExecTime 落到「可成交那根」（服务器按上一根
    /// 收盘价判定、下一根开盘成交）；逐 tick 策略没有 ExecTime，按 ReceivedAt 近似。
    /// </summary>
    public static IReadOnlyList<ChartFailedMark> FailedMarksFrom(
        IReadOnlyList<FailedSignalRecord> signals, string varietyCode,
        IReadOnlyList<KlineBar> bars, int durationSeconds, string? contractSymbol = null)
    {
        var marks = new List<ChartFailedMark>();
        if (bars.Count == 0)
        {
            return marks;
        }
        foreach (var s in signals)
        {
            if (!MatchesKlineTarget(s.Symbol, varietyCode, contractSymbol))
            {
                continue;
            }
            long? locateMs = s.ExecTime is { } execTime
                ? execTime * 1000L
                : s.ReceivedAt > 0 ? s.ReceivedAt * 1000L : null;
            if (locateMs is not { } ms)
            {
                continue;
            }
            var idx = StrictBarIndex(bars, ms, durationSeconds);
            if (idx is null)
            {
                continue;
            }
            marks.Add(new ChartFailedMark
            {
                Id = s.SignalId,
                BarIdx = idx.Value,
                Price = s.ExecPrice ?? s.Price ?? bars[idx.Value].Close,
                IsShort = s.IsShort,
                IsApproximate = s.IsApproximate,
            });
        }
        return marks;
    }
}

/// <summary>画在 K 线上的失败信号标记（信号没成交，与成交三角形区分开）</summary>
public sealed class ChartFailedMark
{
    public string Id { get; init; } = "";
    public int BarIdx { get; init; }
    public double? Price { get; init; }
    public bool IsShort { get; init; }
    /// <summary>逐 tick 策略没有信号自带定位，位置是按收到时间近似的</summary>
    public bool IsApproximate { get; init; }
}

/// <summary>逐笔交易明细表行：类型 / 盈亏% 在装配时算好</summary>
public sealed class TradeDetailRow
{
    public TradeRecord Trade { get; init; } = new();
    public string TypeText { get; init; } = "";
    public bool IsLong { get; init; }
    public double? ProfitPercent { get; init; }
}

/// <summary>逐笔明细装配：FIFO 开仓价池算盈亏%</summary>
public static class TradeDetailBuilder
{
    public static IReadOnlyList<TradeDetailRow> Build(
        IEnumerable<TradeRecord> trades, string? varietyCode,
        string dateRange = "all", bool newestFirst = true,
        string? customStartDay = null, string? customEndDay = null)
    {
        var filtered = trades
            .Where(t => (varietyCode is null || ChartTool.Variety(t.Symbol) == varietyCode)
                        && ChartTool.IsTradeInRange(t.TradeTime, dateRange, customStartDay, customEndDay))
            .ToList();

        var pools = new Dictionary<bool, List<double>> { [true] = [], [false] = [] };

        var rows = new List<TradeDetailRow>();
        foreach (var trade in filtered)
        {
            var (text, isLong) = ChartTool.TradeTypeText(trade.DirectionText, trade.OffsetText);
            double? percent = null;
            if (text.StartsWith("开"))
            {
                if (trade.Price is { } openPrice)
                {
                    pools[isLong].Add(openPrice);
                }
            }
            else if (trade.Price is { } closePrice && pools[isLong].Count > 0)
            {
                var firstOpen = pools[isLong][0];
                pools[isLong].RemoveAt(0);
                if (firstOpen != 0)
                {
                    percent = (closePrice - firstOpen) / firstOpen * (isLong ? 1 : -1) * 100;
                }
            }
            rows.Add(new TradeDetailRow
            {
                Trade = trade,
                TypeText = text,
                IsLong = isLong,
                ProfitPercent = percent,
            });
        }
        return newestFirst ? rows.AsEnumerable().Reverse().ToList() : rows;
    }
}
