# 客户端仓位管理（乘数与递增加码）

## 1. 背景

服务器只输出**方向基准**：`target_position ∈ {+1, 0, -1}`，表示多 / 平 / 空。
策略（如 SuperTrend）是二元翻转趋势跟踪，本身不含仓位管理，因此每单恒为 1 手。

本功能在**客户端**把方向基准换算成实际手数，规则由用户设定乘数，并根据
**累计已实现盈亏**决定是否递增仓位。

职责边界不变：服务器不感知仓位，客户端不改方向。

---

## 2. 规则

### 2.1 参数

| 参数 | 含义 | 取值 |
|---|---|---|
| `M`（乘数） | 每单位对应的手数 | 正整数；`0` = 关闭本功能，退回原行为 |
| `U`（单位数） | 当前单位的倍数，初值 1 | 正整数，**不设上限** |

实际手数 = `U × M`。

### 2.2 状态转移

每**一单**结束时结算一次，用累计已实现盈亏 `P_total` 与本单盈亏 `P_trade` 决定下一单的 `U`：

| 结算时条件 | 下一单 `U` | 说明 |
|---|---|---|
| `P_total >= 0` | `U = 1` | 总体盈利，复位仓位 |
| `P_total < 0` 且 `P_trade > 0` | `U = U + 1` | 亏损中本单赚，加一个乘数 |
| `P_total < 0` 且 `P_trade <= 0` | `U` 不变 | 亏损中本单也亏，保持仓位 |

其中 `P_total` 在结算时同步累加：`P_total += P_trade`。

### 2.3 目标手数换算

```text
signal.target_position > 0  →  目标 +U×M 手
signal.target_position < 0  →  目标 -U×M 手
signal.target_position = 0  →  目标  0   手   （必须真平仓，不乘 M）
```

最后一行的例外是硬约束：`0` 是离场信号，乘上 `M` 仍是 0，但实现上不能把
`0` 走成 `sign(target) × U × M` 之外的任何分支，也不允许因 `U` 的计算异常
导致平仓被跳过。

方向永远来自服务器的符号，客户端只决定手数。

---

## 3. 关键口径

### 3.1 「一单」的边界

**一单 = 一个持仓周期**，从开仓到该方向持仓归零（或被反向信号平掉）为止。

判定标准是**实际持仓**，不是信号数量：

- 平仓后该方向持仓为 0 → 本单结束；
- 方向翻转（多 → 空）→ 旧单结束，新单开始；
- 同向、仅手数变化 → 仍是同一单，不结算。

不按「收到几条信号」计数，避免信号重投、门控拦截、失败重试把一单拆成多单。

### 3.2 本单盈亏的取数

用**调仓前持仓的开仓均价口径浮动盈亏**，即 `Position.float_profit_long`
或 `Position.float_profit_short`（TqSdk 定义为「相对于开仓价的盈亏」）。

理由：

1. `Trade` 对象**没有**盈亏字段（只有价格、手数、开平标志），柜台也不回传
   单笔成交盈亏，无法直接从成交推算。
2. `Account.close_profit` 是**当日累计**平仓盈亏，跨交易日重置。用它做差分会
   在每日开盘时出现基准漂移，把上一天的累计值当成亏损。
3. 现有 `trade_history.realized_profit` 靠当日成交的开仓池匹配计算，**跨日
   持仓匹配不到开仓价**（例如 10-21 开仓、10-28 平仓），结果为 `None`。

策略为单品种单向持仓，平仓时该方向的 `float_profit` 即为这一单的已实现盈亏。

**口径声明**：不含手续费。若需要更精确，可在结算时减去对应的平仓手续费，
但手续费金额小且柜台口径各异，首版不扣，文档与界面注明「未计手续费」。

### 3.3 累计盈亏与复位

- `P_total` 从 **0** 起算，以启用本功能、下第一单的时刻为起点，**不追溯**历史成交。
- 「从 0 开始」= 复位仓位：`U` 回到 1（即 `1 × M` 手），`P_total` **不重置**。
  后续结算继续使用真实累计值。
- `U` 的初值为 1，任何路径都不会让它小于 1。

### 3.4 结算时机

只有在**调仓成功且确实平掉了持仓**之后才结算。以下情况**不结算、不改状态**：

- 调仓失败（超时、拒单、撤单）；
- 门控拦截（非交易时段、自动交易关闭）；
- 信号因 `signal_id` 已执行而被跳过；
- 同向调仓（未平仓）。

避免一次失败的执行把 `U` 推进一格。

---

## 4. 数据结构

### 4.1 账户配置

`accounts` 表新增一列：

```sql
ALTER TABLE accounts ADD COLUMN lot_multiplier INTEGER NOT NULL DEFAULT 0;
```

`0` 表示关闭（保持现有「1:1 执行目标仓位」行为），迁移后所有存量账户默认关闭，
不影响既有交易。

### 4.2 仓位状态

新增表，按账户 + 品种维度记录：

```sql
CREATE TABLE IF NOT EXISTS position_state (
    account_id  TEXT NOT NULL,
    symbol      TEXT NOT NULL,
    units       INTEGER NOT NULL DEFAULT 1,
    total_profit REAL NOT NULL DEFAULT 0,
    updated_at  INTEGER NOT NULL,
    PRIMARY KEY (account_id, symbol)
);
```

- 维度选 `(account_id, symbol)` 而非仅账户：当前 UI 每个账户只选一个品种，两者
  等价；按品种分记可在将来支持多品种时保持语义清晰（每个品种各自一套累计）。
- `units` 与 `total_profit` 必须持久化。重启丢失会让规则失效，且无法从柜台
  数据反推（`close_profit` 有跨日重置问题）。

### 4.3 交易记录关联

`trade_commands` 记录的是**信号**，其 `target_position` 仍是服务器的方向基准。
实际下单手数建议新增一列留痕，便于事后核对：

```sql
ALTER TABLE trade_commands ADD COLUMN actual_target INTEGER;
```

写入实际下发的目标手数（含符号）。

---

## 5. 接入点

| 位置 | 改动 |
|---|---|
| `src/domain/entities.py` | `Account` 增加 `lot_multiplier: int = 0` |
| `src/domain/entities.py` | 新增 `PositionState` 实体（`units` / `total_profit`） |
| `src/infrastructure/config/config_service.py` | 建表与 `ALTER` 迁移，读写新字段 |
| `src/infrastructure/db/repositories.py` | 新增 `PositionStateRepository`（读 / 写 / 初始化） |
| `src/application/position_sizing.py` | **新增**：纯函数状态机 `next_units()`，便于单测 |
| `src/application/trading_engine.py` | 调仓前换算手数；调仓成功后按返回值结算 |
| `src/infrastructure/trading/tqsdk_executor.py` | `set_target_position` 返回结算信息 |
| `src/backend/service.py` | `accounts.save` 透传 `lot_multiplier`；`position.state.get` / `position.state.reset` |
| `shell/`、`shell-windows/` | 模拟页「快速开始」第 8 步增加乘数输入（实盘账户卡片同样有该字段） |

乘数入口位置：模拟交易页「快速开始」的第 8 步（快速开始现为 8 步）。账号信息弹窗
（第 3 步）只保留手机号与密码；已建账户时在第 8 步改乘数即单独提交 `lot_multiplier`，
账户尚未建立时值暂留在输入框，随第 3 步首次保存一并提交。

### 5.1 执行器返回值

`set_target_position` 原先返回 `None`，现改为返回一个结果对象：

```python
@dataclass
class PositionChange:
    closed_profit: Optional[float]   # 本次平掉的这一单盈亏；未平仓为 None
    closed_volume: int               # 本次平掉的手数；0 表示未平仓
    final_position: int              # 调仓后该合约的实际净持仓
```

实现要点：在 `_set()` 内、调用 `task.set_target_volume()` **之前**读取
`Position.float_profit_long/short` 与持仓手数；调仓确认到位后，若该方向持仓
归零，则把调仓前的 `float_profit` 作为本单盈亏返回。

`PositionChange` 为 `None` 或 `closed_volume == 0` 时，引擎不做结算。

### 5.2 引擎侧流程

```text
收到信号
  → 已有 signal_id 检查 / 落库（不变）
  → 自动交易开关、交易时段门控（不变）
  → 读 position_state(account_id, symbol)，M = account.lot_multiplier
  → 计算 actual_target：
        target == 0            → 0
        target > 0             →  +U×M
        target < 0             →  -U×M
  → executor.set_target_position(actual_target) → PositionChange
  → 若 closed_volume > 0：
        P_trade = closed_profit
        P_total = P_total + P_trade
        按 §2.2 更新 U（P_total >= 0 → U=1）
        写回 position_state
  → 标记 executed（不变）
```

---

## 6. 边界情况

| 场景 | 处理 |
|---|---|
| `M = 0` | 功能关闭，`actual_target = sign(target)`，不读写状态表 |
| 首次运行、`position_state` 无记录 | `U = 1`，`P_total = 0`，正常下单并落库 |
| 服务端推 `0`（如海龟离场） | 真平仓到 0；若平掉持仓则结算 |
| 方向翻转（多 → 空） | 旧单结算，新单用**结算后**的 `U` |
| 同向重复信号 | 手数不变，不结算（`signal_id` 去重仍生效） |
| 调仓失败 | 不结算、`U` 不变、信号记 `failed`，允许重投重试 |
| 中途修改 `M` | `U` 保留，下一单立即用新 `M`；不触发结算 |
| 重启 | 从 `position_state` 恢复 `U` 与 `P_total` |
| 历史 `pending` 信号 | **不回溯结算**，以当前真实持仓与 `U=1` 起步 |
| 手动在快期下单 | 客户端不知情；下次信号按自己的状态表执行，可能与实际持仓不符 |

最后一行是已知限制：本功能只管理策略自己产生的仓位，手动干预后状态不会自动
校正。若需要，可提供「重置仓位状态」入口。

---

## 7. 已知风险

按当前规则（用户明确要求**不设上限**）：

1. **`U` 单调不减**。会增加的只有两个分支，其中一个还要求总体亏损，因此
   `U` 只可能在衰退期上行，且没有回落路径（除 `P_total` 回到 >= 0 时整体复位）。
2. **最大手数无界**。`U` 可无限增长，单次止损的绝对亏损随 `U × M` 线性放大。
   以 SA 为例，一手保证金约 1549 元，`U=5`、`M=1` 时一次约 60 点的止损
   （乘数 20）即 6000 元。
3. **策略特性叠加**。Supertrend 胜率偏低、靠盈亏比取胜，其盈利单多集中在顺畅
   趋势期；「总体亏损中的零星盈利单」恰是最不可靠的一类，规则可能在此处加码。
4. **无减仓分支**。深度回撤时仓位只增不减，最坏情形是最大仓位遇上趋势反转。

界面应展示 `U`、`P_total` 与当前实际手数，让用户能自行监控。若后续需要，
可再补上限或对称减仓分支，本次不做。

---

## 8. 不做的部分

- 不改服务器：服务器继续只输出 `±1 / 0`，不感知仓位。
- 不按账户权益或浮动盈亏做动态仓位（规则只认已实现盈亏）。
- 不追溯历史成交计算初始 `P_total`（从 0 起算）。
- 不做多品种组合层面的合并仓位管理（按 `(account, symbol)` 独立）。
- 不扣手续费结算。
- 不设 `U` 上限、不加减仓分支。

---

## 9. 测试要点

`position_sizing.next_units()` 纯函数覆盖：

- `P_total >= 0` → `U = 1`（含恰好等于 0 的边界）；
- `P_total < 0` 且 `P_trade > 0` → `U + 1`；
- `P_total < 0` 且 `P_trade == 0` / `P_trade < 0` → `U` 不变；
- 连续加码后 `P_total` 转正 → 立即复位为 1。

引擎集成覆盖：

- `M = 0` 时不触碰 `position_state`，行为与改动前一致；
- `target = 0` 映射为真实平仓 0，且平仓后结算；
- 方向翻转时旧单结算、新单手数用结算后的 `U`；
- 调仓失败不写状态（`U`、`P_total` 均不变）；
- 重启后从表恢复 `U` 与 `P_total`。

执行器覆盖（打桩 `TqApi`）：

- 调仓前读到的 `float_profit` 正确作为 `closed_profit` 返回；
- 未平仓（同向调仓）时 `closed_volume = 0`；
- 方向翻转时以旧方向 `float_profit` 为 `closed_profit`。
