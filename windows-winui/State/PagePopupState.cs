namespace XTrader.Shell.State;

/// <summary>入口弹窗种类：快速开始 / 账户信息 / 历史成交 / 当日委托（对齐 mac 壳 SimDialog）。
/// 当日委托由页顶入口行「⋯」按钮的浮层进入。</summary>
public enum DialogKind { Start, Account, Trades, Orders }

/// <summary>
/// 行情页（模拟 / 实盘共用 SimulationPage）的弹窗状态，按页面 tag 各自独立、仅内存持有。
/// 切页会新建 SimulationPage 实例，页面字段随之丢失；弹窗开着切去另一页再切回来要还在，
/// 所以把「开着哪个入口弹窗」「成交明细浮层开没开 + 日期/排序筛选」提到 AppState 级持有。
/// </summary>
public sealed class PagePopupState
{
    /// <summary>当前打开的入口弹窗；null 表示都关着</summary>
    public DialogKind? ActiveDialog { get; set; }
    /// <summary>页顶入口行「⋯」浮层是否展开（切页重建后仍保留，对齐 mac SimPagePopupState.showEntryMore）</summary>
    public bool EntryMoreShown { get; set; }
    /// <summary>成交明细浮层是否展开</summary>
    public bool DetailShown { get; set; }
    /// <summary>明细表日期范围（all/1y/30d/today/custom）与排序</summary>
    public string DetailDateRange { get; set; } = "all";
    public bool DetailNewestFirst { get; set; }
    /// <summary>明细表自定义区间起止日期（北京时间日粒度，含起止当天）</summary>
    public DateTimeOffset DetailCustomStart { get; set; } = DateTimeOffset.Now.AddYears(-1);
    public DateTimeOffset DetailCustomEnd { get; set; } = DateTimeOffset.Now;
}
