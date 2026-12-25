import json
import logging
import sqlite3
import time
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Iterator, Optional

import aiosqlite

from ...domain.entities import PositionState, TradeCommand, TradeCommandStatus
from ...domain.repositories import (
    PositionStateRepository,
    TradeCommandRepository,
    TradeHistoryRepository,
)

logger = logging.getLogger(__name__)

_BEIJING = timezone(timedelta(hours=8))


class SQLiteTradeCommandRepository(TradeCommandRepository):
    def __init__(self, db_path: str):
        self.db_path = db_path
        Path(db_path).parent.mkdir(parents=True, exist_ok=True)

    async def init(self):
        async with aiosqlite.connect(self.db_path) as db:
            await db.execute("""
                CREATE TABLE IF NOT EXISTS trade_commands (
                    account_id TEXT NOT NULL DEFAULT '',
                    id TEXT NOT NULL,
                    symbol TEXT NOT NULL,
                    side TEXT,
                    price REAL NOT NULL,
                    target_position INTEGER NOT NULL,
                    received_at INTEGER NOT NULL,
                    status TEXT NOT NULL,
                    executed_at INTEGER,
                    order_id TEXT,
                    error TEXT,
                    PRIMARY KEY (account_id, id)
                )
            """)
            await db.execute("""
                CREATE INDEX IF NOT EXISTS idx_trade_commands_symbol
                ON trade_commands(symbol)
            """)
            await db.execute("""
                CREATE INDEX IF NOT EXISTS idx_trade_commands_status
                ON trade_commands(status)
            """)
            await self._migrate_account_id(db)
            await self._migrate_actual_target(db)
            await self._migrate_exec_fields(db)
            await db.commit()

    @staticmethod
    async def _migrate_exec_fields(db) -> None:
        """为 trade_commands 补信号成交定位列（K 线失败标记用）。

        老数据两列都是 NULL：那时没落库，失败信号只能按 received_at 近似定位。
        """
        cursor = await db.execute("PRAGMA table_info(trade_commands)")
        columns = {row[1] for row in await cursor.fetchall()}
        if "exec_time" not in columns:
            await db.execute("ALTER TABLE trade_commands ADD COLUMN exec_time INTEGER")
        if "exec_price" not in columns:
            await db.execute("ALTER TABLE trade_commands ADD COLUMN exec_price REAL")

    @staticmethod
    async def _migrate_actual_target(db) -> None:
        """为 trade_commands 表补实际调仓手数列（实际下发 target_position）。"""
        cursor = await db.execute("PRAGMA table_info(trade_commands)")
        columns = {row[1] for row in await cursor.fetchall()}
        if "actual_target" not in columns:
            await db.execute("ALTER TABLE trade_commands ADD COLUMN actual_target INTEGER")

    @staticmethod
    async def _migrate_account_id(db) -> None:
        """把旧版单账户表（id PRIMARY KEY）重建为 (account_id, id) 复合主键。

        SQLite 不支持 ALTER PRIMARY KEY，只能重建表。历史数据回填 account_id=''。
        """
        cursor = await db.execute("PRAGMA table_info(trade_commands)")
        columns = {row[1] for row in await cursor.fetchall()}
        if "account_id" in columns:
            return
        await db.execute("PRAGMA foreign_keys=OFF")
        await db.execute("""
            CREATE TABLE trade_commands_new (
                account_id TEXT NOT NULL DEFAULT '',
                id TEXT NOT NULL,
                symbol TEXT NOT NULL,
                side TEXT,
                price REAL NOT NULL,
                target_position INTEGER NOT NULL,
                received_at INTEGER NOT NULL,
                status TEXT NOT NULL,
                executed_at INTEGER,
                order_id TEXT,
                error TEXT,
                PRIMARY KEY (account_id, id)
            )
        """)
        await db.execute("""
            INSERT INTO trade_commands_new (
                account_id, id, symbol, side, price, target_position,
                received_at, status, executed_at, order_id, error
            )
            SELECT '', id, symbol, side, price, target_position,
                   received_at, status, executed_at, order_id, error
            FROM trade_commands
        """)
        await db.execute("DROP TABLE trade_commands")
        await db.execute("ALTER TABLE trade_commands_new RENAME TO trade_commands")
        await db.execute("""
            CREATE INDEX idx_trade_commands_symbol
            ON trade_commands(symbol)
        """)
        await db.execute("""
            CREATE INDEX idx_trade_commands_status
            ON trade_commands(status)
        """)
        await db.execute("PRAGMA foreign_keys=ON")

    async def exists(self, account_id: str, command_id: str) -> bool:
        async with aiosqlite.connect(self.db_path) as db:
            cursor = await db.execute(
                "SELECT 1 FROM trade_commands WHERE account_id = ? AND id = ? LIMIT 1",
                (account_id, command_id),
            )
            return await cursor.fetchone() is not None

    async def add(self, command: TradeCommand) -> None:
        async with aiosqlite.connect(self.db_path) as db:
            await db.execute(
                """
                INSERT INTO trade_commands (
                    account_id, id, symbol, side, price, target_position, received_at,
                    status, actual_target, exec_time, exec_price
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    command.account_id,
                    command.id,
                    command.symbol,
                    command.side,
                    command.price,
                    command.target_position,
                    command.received_at,
                    command.status.value,
                    command.actual_target,
                    command.exec_time,
                    command.exec_price,
                ),
            )
            await db.commit()

    async def get(self, account_id: str, command_id: str) -> Optional[TradeCommand]:
        async with aiosqlite.connect(self.db_path) as db:
            db.row_factory = aiosqlite.Row
            cursor = await db.execute(
                "SELECT * FROM trade_commands WHERE account_id = ? AND id = ? LIMIT 1",
                (account_id, command_id),
            )
            row = await cursor.fetchone()
            if row is None:
                return None
            return self._row_to_command(row)

    async def latest_executed(self, account_id: str, symbol: str) -> Optional[TradeCommand]:
        """该账户该品种最近一条已执行信号（按 received_at 取最新）。

        换月对账用它取「维持仓位」的目标手数：最近一次有效调仓的结果。
        """
        async with aiosqlite.connect(self.db_path) as db:
            db.row_factory = aiosqlite.Row
            cursor = await db.execute(
                """
                SELECT * FROM trade_commands
                WHERE account_id = ? AND symbol = ? AND status = ?
                ORDER BY received_at DESC, rowid DESC LIMIT 1
                """,
                (account_id, symbol, TradeCommandStatus.EXECUTED.value),
            )
            row = await cursor.fetchone()
            if row is None:
                return None
            return self._row_to_command(row)

    async def failed_recent(
        self, account_id: str, symbols: list[str], limit: int = 50
    ) -> list[TradeCommand]:
        """该账户在指定品种上最近失败、且还没被后续执行信号取代的记录。

        供 K 线失败标记与「重试」使用。按 received_at 升序返回：壳端按时间顺序
        逐个画标记，重试时也按时间顺序补，保证与信号发生顺序一致。

        「还没被后续执行信号取代」的判定放在调用方（引擎）：这里只按品种筛出
        全部失败记录，由引擎比对每条之后是否有更新的 executed 信号——否则同一
        根 K 线先失败后成功，图上会同时留一个红标和一个绿三角，看着像两笔单。
        """
        if not symbols:
            return []
        placeholders = ",".join("?" for _ in symbols)
        async with aiosqlite.connect(self.db_path) as db:
            db.row_factory = aiosqlite.Row
            cursor = await db.execute(
                f"""
                SELECT * FROM trade_commands
                WHERE account_id = ? AND status = ? AND symbol IN ({placeholders})
                ORDER BY received_at ASC, rowid ASC LIMIT ?
                """,
                (account_id, TradeCommandStatus.FAILED.value, *symbols, limit),
            )
            rows = await cursor.fetchall()
        return [self._row_to_command(row) for row in rows]

    @staticmethod
    def _row_to_command(row) -> TradeCommand:
        return TradeCommand(
            account_id=row["account_id"],
            id=row["id"],
            symbol=row["symbol"],
            side=row["side"],
            price=row["price"],
            target_position=row["target_position"],
            received_at=row["received_at"],
            status=TradeCommandStatus(row["status"]),
            executed_at=row["executed_at"],
            order_id=row["order_id"],
            error=row["error"],
            actual_target=row["actual_target"] if "actual_target" in row.keys() else None,
            exec_time=row["exec_time"] if "exec_time" in row.keys() else None,
            exec_price=row["exec_price"] if "exec_price" in row.keys() else None,
        )

    async def set_status(
        self,
        account_id: str,
        command_id: str,
        status: TradeCommandStatus,
        error: Optional[str] = None,
        order_id: Optional[str] = None,
        actual_target: Optional[int] = None,
    ) -> None:
        async with aiosqlite.connect(self.db_path) as db:
            if status == TradeCommandStatus.EXECUTING:
                if actual_target is not None:
                    await db.execute(
                        "UPDATE trade_commands SET status = ?, actual_target = ? WHERE account_id = ? AND id = ?",
                        (status.value, actual_target, account_id, command_id),
                    )
                else:
                    await db.execute(
                        "UPDATE trade_commands SET status = ? WHERE account_id = ? AND id = ?",
                        (status.value, account_id, command_id),
                    )
            elif status == TradeCommandStatus.EXECUTED:
                if actual_target is not None:
                    await db.execute(
                        """
                        UPDATE trade_commands
                        SET status = ?, executed_at = ?, order_id = ?, actual_target = ?
                        WHERE account_id = ? AND id = ?
                        """,
                        (status.value, int(time.time()), order_id, actual_target, account_id, command_id),
                    )
                else:
                    await db.execute(
                        """
                        UPDATE trade_commands
                        SET status = ?, executed_at = ?, order_id = ?
                        WHERE account_id = ? AND id = ?
                        """,
                        (status.value, int(time.time()), order_id, account_id, command_id),
                    )
            elif status == TradeCommandStatus.FAILED:
                if error is None:
                    raise ValueError("错误信息不能为空")
                await db.execute(
                    """
                    UPDATE trade_commands
                    SET status = ?, error = ?
                    WHERE account_id = ? AND id = ?
                    """,
                    (status.value, error, account_id, command_id),
                )
            elif status == TradeCommandStatus.PENDING:
                await db.execute(
                    "UPDATE trade_commands SET status = ? WHERE account_id = ? AND id = ?",
                    (status.value, account_id, command_id),
                )
            else:
                raise ValueError(f"未知状态: {status}")
            await db.commit()


class SQLiteTradeHistoryRepository(TradeHistoryRepository):
    """本地 SQLite 历史成交仓储。

    用于持久化沉淀 TqSdk 当日成交并在跨交易日后提供追溯查询能力。
    采用标准库 sqlite3 同步接口以在常驻守护线程与 RPC 事件流中安全复用。
    """

    def __init__(self, db_path: str):
        self.db_path = db_path
        Path(db_path).parent.mkdir(parents=True, exist_ok=True)
        self.init()

    @contextmanager
    def _connect(self) -> Iterator[sqlite3.Connection]:
        conn = sqlite3.connect(self.db_path, timeout=10.0)
        try:
            conn.row_factory = sqlite3.Row
            yield conn
        finally:
            conn.close()

    def init(self) -> None:
        with self._connect() as conn:
            conn.execute("""
                CREATE TABLE IF NOT EXISTS trade_history (
                    account_id TEXT NOT NULL,
                    trade_id TEXT NOT NULL,
                    order_id TEXT NOT NULL DEFAULT '',
                    symbol TEXT NOT NULL,
                    direction TEXT NOT NULL,
                    direction_text TEXT NOT NULL DEFAULT '',
                    offset TEXT NOT NULL,
                    offset_text TEXT NOT NULL DEFAULT '',
                    price REAL NOT NULL,
                    volume INTEGER NOT NULL,
                    trade_time TEXT NOT NULL,
                    trade_date TEXT NOT NULL,
                    commission REAL,
                    realized_profit REAL,
                    open_price REAL,
                    open_time TEXT,
                    source TEXT NOT NULL DEFAULT '',
                    PRIMARY KEY (account_id, trade_id)
                )
            """)
            conn.execute("""
                CREATE INDEX IF NOT EXISTS idx_trade_history_account_date
                ON trade_history(account_id, trade_date)
            """)
            # 老库迁移：trade_history 增加配对开仓字段（壳端 K 线连线用）
            existing_cols = {row[1] for row in conn.execute("PRAGMA table_info(trade_history)")}
            if "open_price" not in existing_cols:
                conn.execute("ALTER TABLE trade_history ADD COLUMN open_price REAL")
            if "open_time" not in existing_cols:
                conn.execute("ALTER TABLE trade_history ADD COLUMN open_time TEXT")
            conn.commit()
        self.backfill_trade_pairing()

    def backfill_trade_pairing(self) -> None:
        """一次性回填旧数据的 FIFO 配对字段（open_price/open_time）。

        0.7.34 前落库的平仓行没有配对信息，壳端 K 线连线因此缺数据不画。
        用与实时配对相同的 FIFO 规则（按账户+品种分组、时间升序，开仓入队、
        平仓出队首）重放补齐；已有 open_time 的行只消耗池子不重算，池空配
        不出的行保持 NULL，下次启动对剩余 NULL 行继续尝试。幂等。
        """
        with self._connect() as conn:
            rows = conn.execute(
                """
                SELECT account_id, trade_id, symbol, direction, offset,
                       price, volume, trade_time, open_time
                FROM trade_history
                ORDER BY trade_time ASC, trade_id ASC
                """
            ).fetchall()
            pools: dict[tuple[str, str], dict[str, list[dict]]] = {}
            updates: list[tuple[float, str, str, str]] = []
            for row in rows:
                key = (row["account_id"], row["symbol"])
                pools.setdefault(key, {"BUY": [], "SELL": []})
                if row["offset"] == "OPEN":
                    pools[key][row["direction"]].append(
                        {"price": row["price"], "volume": row["volume"], "time": row["trade_time"]}
                    )
                    continue
                # 平仓：平多（SELL）消耗 BUY 池，平空（BUY）消耗 SELL 池
                pool = pools[key]["BUY" if row["direction"] == "SELL" else "SELL"]
                remaining = row["volume"]
                matched_cost = 0.0
                matched_volume = 0
                first_open_time = None
                while pool and remaining > 0:
                    head = pool[0]
                    if first_open_time is None:
                        first_open_time = head["time"]
                    take = min(head["volume"], remaining)
                    matched_cost += head["price"] * take
                    matched_volume += take
                    head["volume"] -= take
                    remaining -= take
                    if head["volume"] <= 0:
                        pool.pop(0)
                if matched_volume > 0 and row["open_time"] is None:
                    updates.append(
                        (round(matched_cost / matched_volume, 2), first_open_time, row["account_id"], row["trade_id"])
                    )
            if updates:
                conn.executemany(
                    "UPDATE trade_history SET open_price = ?, open_time = ? WHERE account_id = ? AND trade_id = ?",
                    updates,
                )
                conn.commit()

    def save_trades(self, account_id: str, trades: list[dict]) -> None:
        """批量保存或更新成交记录（幂等 upsert）。"""
        if not trades or not account_id:
            return
        today_str = datetime.now(_BEIJING).strftime("%Y-%m-%d")
        rows = []
        for t in trades:
            trade_id = str(t.get("trade_id") or "")
            if not trade_id:
                continue
            trade_time = str(t.get("trade_time") or "")
            trade_date = trade_time[:10] if len(trade_time) >= 10 else today_str
            rows.append(
                (
                    account_id,
                    trade_id,
                    str(t.get("order_id") or ""),
                    str(t.get("symbol") or ""),
                    str(t.get("direction") or ""),
                    str(t.get("direction_text") or ""),
                    str(t.get("offset") or ""),
                    str(t.get("offset_text") or ""),
                    float(t.get("price") or 0.0),
                    int(t.get("volume") or 0),
                    trade_time,
                    trade_date,
                    t.get("commission"),
                    t.get("realized_profit"),
                    t.get("open_price"),
                    t.get("open_time"),
                    str(t.get("source") or ""),
                )
            )
        if not rows:
            return
        with self._connect() as conn:
            conn.executemany(
                """
                INSERT INTO trade_history (
                    account_id, trade_id, order_id, symbol, direction,
                    direction_text, offset, offset_text, price, volume,
                    trade_time, trade_date, commission, realized_profit,
                    open_price, open_time, source
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, trade_id) DO UPDATE SET
                    order_id=excluded.order_id,
                    symbol=excluded.symbol,
                    direction=excluded.direction,
                    direction_text=excluded.direction_text,
                    offset=excluded.offset,
                    offset_text=excluded.offset_text,
                    price=excluded.price,
                    volume=excluded.volume,
                    trade_time=excluded.trade_time,
                    trade_date=excluded.trade_date,
                    commission=COALESCE(excluded.commission, trade_history.commission),
                    realized_profit=COALESCE(excluded.realized_profit, trade_history.realized_profit),
                    open_price=COALESCE(excluded.open_price, trade_history.open_price),
                    open_time=COALESCE(NULLIF(excluded.open_time, ''), trade_history.open_time),
                    source=COALESCE(NULLIF(excluded.source, ''), trade_history.source)
                """,
                rows,
            )
            conn.commit()

    def query_trades(
        self, account_id: str, date_range: str = "today", limit: int = 500
    ) -> list[dict]:
        """按日期范围查询成交历史。

        date_range 选项：
        - "all": 全部日期
        - "1y": 一年
        - "30d": 30天
        - "today": 今日
        """
        now = datetime.now(_BEIJING)
        where_clause = "account_id = ?"
        params: list = [account_id]

        if date_range == "today":
            where_clause += " AND trade_date >= ?"
            params.append(now.strftime("%Y-%m-%d"))
        elif date_range == "30d":
            start_date = (now - timedelta(days=29)).strftime("%Y-%m-%d")
            where_clause += " AND trade_date >= ?"
            params.append(start_date)
        elif date_range == "1y":
            start_date = (now - timedelta(days=365)).strftime("%Y-%m-%d")
            where_clause += " AND trade_date >= ?"
            params.append(start_date)
        elif date_range == "3d":
            start_date = (now - timedelta(days=2)).strftime("%Y-%m-%d")
            where_clause += " AND trade_date >= ?"
            params.append(start_date)
        elif date_range == "7d":
            start_date = (now - timedelta(days=6)).strftime("%Y-%m-%d")
            where_clause += " AND trade_date >= ?"
            params.append(start_date)
        # "all" 不添加日期下限

        sql = f"""
            SELECT trade_id, order_id, symbol, direction, direction_text,
                   offset, offset_text, price, volume, trade_time,
                   commission, realized_profit, open_price, open_time, source
            FROM trade_history
            WHERE {where_clause}
            ORDER BY trade_time DESC, trade_id DESC
            LIMIT ?
        """
        params.append(limit)

        with self._connect() as conn:
            cursor = conn.execute(sql, params)
            results = []
            for row in cursor.fetchall():
                results.append(
                    {
                        "trade_id": row["trade_id"],
                        "order_id": row["order_id"],
                        "symbol": row["symbol"],
                        "direction": row["direction"],
                        "direction_text": row["direction_text"],
                        "offset": row["offset"],
                        "offset_text": row["offset_text"],
                        "price": row["price"],
                        "volume": row["volume"],
                        "trade_time": row["trade_time"],
                        "commission": row["commission"],
                        "realized_profit": row["realized_profit"],
                        "open_price": row["open_price"],
                        "open_time": row["open_time"],
                        "source": row["source"],
                    }
                )
            return results


class SQLitePositionStateRepository(PositionStateRepository):
    """仓位管理状态 SQLite 仓储。

    表结构详见应用内文档「系统设计 → 仓位管理」。读不到时返回初始状态（units=1,
    total_profit=0, high_water=0），不强制调用方先做存在性校验。
    """

    def __init__(self, db_path: str):
        self.db_path = db_path
        Path(db_path).parent.mkdir(parents=True, exist_ok=True)

    async def init(self) -> None:
        async with aiosqlite.connect(self.db_path) as db:
            await db.execute("""
                CREATE TABLE IF NOT EXISTS position_state (
                    account_id  TEXT NOT NULL,
                    symbol      TEXT NOT NULL,
                    units       INTEGER NOT NULL DEFAULT 1,
                    total_profit REAL NOT NULL DEFAULT 0,
                    high_water  REAL NOT NULL DEFAULT 0,
                    updated_at  INTEGER NOT NULL,
                    pending_profits TEXT NOT NULL DEFAULT '[]',
                    PRIMARY KEY (account_id, symbol)
                )
            """)
            # 旧库补列（ALTER 不能带 IF NOT EXISTS）
            cursor = await db.execute("PRAGMA table_info(position_state)")
            columns = {row[1] for row in await cursor.fetchall()}
            if "pending_profits" not in columns:
                await db.execute(
                    "ALTER TABLE position_state ADD COLUMN pending_profits TEXT NOT NULL DEFAULT '[]'"
                )
            # 高水位（最高余额，初始 0）：旧库默认 0 → 判据退化为「累计 ≥ 0」
            if "high_water" not in columns:
                await db.execute(
                    "ALTER TABLE position_state ADD COLUMN high_water REAL NOT NULL DEFAULT 0"
                )
            await db.commit()

    async def get(self, account_id: str, symbol: str) -> PositionState:
        async with aiosqlite.connect(self.db_path) as db:
            db.row_factory = aiosqlite.Row
            cursor = await db.execute(
                "SELECT * FROM position_state WHERE account_id = ? AND symbol = ? LIMIT 1",
                (account_id, symbol),
            )
            row = await cursor.fetchone()
            if row is None:
                return PositionState(account_id=account_id, symbol=symbol, units=1, total_profit=0.0, updated_at=0)
            keys = row.keys()
            pending: list[float] = []
            if "pending_profits" in keys and row["pending_profits"]:
                try:
                    pending = [float(v) for v in json.loads(row["pending_profits"])]
                except (TypeError, ValueError):
                    # 列坏了按「没有待结算」处理并留下痕迹：这一个字段不该让整个仓位状态读不出来
                    logger.warning("position_state_pending_corrupt account=%s symbol=%s", account_id, symbol)
                    pending = []
            return PositionState(
                account_id=row["account_id"],
                symbol=row["symbol"],
                units=max(1, int(row["units"])),
                total_profit=float(row["total_profit"]),
                high_water=float(row["high_water"]) if "high_water" in keys else 0.0,
                updated_at=int(row["updated_at"]),
                pending_profits=pending,
            )

    async def save(self, state: PositionState) -> None:
        async with aiosqlite.connect(self.db_path) as db:
            await db.execute(
                """
                INSERT INTO position_state
                    (account_id, symbol, units, total_profit, high_water, updated_at, pending_profits)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, symbol) DO UPDATE SET
                    units = excluded.units,
                    total_profit = excluded.total_profit,
                    high_water = excluded.high_water,
                    updated_at = excluded.updated_at,
                    pending_profits = excluded.pending_profits
                """,
                (
                    state.account_id,
                    state.symbol,
                    max(1, int(state.units)),
                    float(state.total_profit),
                    float(state.high_water),
                    int(time.time()),
                    json.dumps([float(v) for v in state.pending_profits]),
                ),
            )
            await db.commit()


