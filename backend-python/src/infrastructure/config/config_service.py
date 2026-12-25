import json
import sqlite3
import time
from contextlib import contextmanager
from pathlib import Path
from typing import Iterator, Optional

from ...domain.entities import Account, TradingConfiguration
from ..security.crypto import PasswordCipher, load_or_create_key

# 首次运行写入的服务器地址；设置页 / 模拟页都读写同一行配置
DEFAULT_SERVER_URL = "https://itrader.redboil.us.ci"

# 历史版本曾作为「首次运行默认值」写入库的地址。这些是内网/本机地址，
# 只会来自程序自动写入，用户不会主动填回；升级时替换成当前默认值，
# 否则老库里的这一行永远不会跟着代码更新。
LEGACY_DEFAULT_SERVER_URLS = (
    "http://localhost:8000",
    "http://192.168.100.100:3080",
)


class ConfigService:
    """配置持久化到 SQLite（与交易记录共用 data/client.db）。

    app_config 表存放与账户无关的全局配置；accounts 表存放交易账户。
    使用标准库 sqlite3 同步访问，保持与 Bootstrap.config 同步属性兼容。
    密码字段（tq_password/trade_password）入库前加密，load 返回明文，对消费方透明。
    """

    def __init__(self, db_path: str = "data/client.db"):
        self.db_path = str(db_path)
        Path(self.db_path).parent.mkdir(parents=True, exist_ok=True)
        key_path = Path(self.db_path).parent / ".secret.key"
        self._cipher = PasswordCipher(load_or_create_key(key_path))
        self._init_table()

    @contextmanager
    def _conn(self) -> Iterator[sqlite3.Connection]:
        conn = sqlite3.connect(self.db_path)
        try:
            yield conn
        finally:
            conn.close()

    def _init_table(self):
        with self._conn() as db:
            db.execute("""
                CREATE TABLE IF NOT EXISTS app_config (
                    id INTEGER PRIMARY KEY DEFAULT 1,
                    server_url TEXT NOT NULL,
                    symbols TEXT NOT NULL,
                    auto_trade INTEGER NOT NULL,
                    tq_account TEXT NOT NULL,
                    tq_password TEXT NOT NULL,
                    trade_account TEXT NOT NULL DEFAULT '',
                    trade_password TEXT NOT NULL DEFAULT '',
                    initial_balance REAL NOT NULL,
                    database TEXT NOT NULL,
                    CHECK (id = 1)
                )
            """)
            try:
                db.execute("ALTER TABLE app_config ADD COLUMN trade_account TEXT NOT NULL DEFAULT ''")
            except sqlite3.OperationalError:
                pass
            try:
                db.execute("ALTER TABLE app_config ADD COLUMN trade_password TEXT NOT NULL DEFAULT ''")
            except sqlite3.OperationalError:
                pass
            try:
                db.execute("ALTER TABLE app_config ADD COLUMN proxy_url TEXT NOT NULL DEFAULT ''")
            except sqlite3.OperationalError:
                pass
            # 快期账户与模拟账户凭据已合并为 tq_account/tq_password：
            # 先把只在模拟页填过的凭据搬入 tq 列（同密钥，密文直接复制），再删除 sim 列
            try:
                db.execute(
                    "UPDATE app_config SET tq_account = sim_account, tq_password = sim_password"
                    " WHERE id = 1 AND tq_account = '' AND sim_account != ''"
                )
            except sqlite3.OperationalError:
                pass  # 旧库无 sim 列
            for column in ("sim_account", "sim_password"):
                try:
                    db.execute(f"ALTER TABLE app_config DROP COLUMN {column}")
                except sqlite3.OperationalError:
                    pass  # 列已删除或旧 SQLite 不支持 DROP COLUMN（残留无害）

            db.execute("""
                CREATE TABLE IF NOT EXISTS accounts (
                    id TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    label TEXT NOT NULL,
                    tq_account TEXT NOT NULL,
                    tq_password TEXT NOT NULL,
                    broker TEXT NOT NULL DEFAULT '',
                    trade_account TEXT NOT NULL DEFAULT '',
                    trade_password TEXT NOT NULL DEFAULT '',
                    symbols TEXT NOT NULL DEFAULT '[]',
                    strategy TEXT NOT NULL DEFAULT '',
                    enabled INTEGER NOT NULL DEFAULT 1
                )
            """)
            # 账户级交易策略选择（服务器 /api/strategies 的策略 id）
            try:
                db.execute("ALTER TABLE accounts ADD COLUMN strategy TEXT NOT NULL DEFAULT ''")
            except sqlite3.OperationalError:
                pass  # 列已存在
            # 早版实现带 sim_number 列（TqKq 辅模拟账号编号）；模拟账户现固定单账户，删除
            try:
                db.execute("ALTER TABLE accounts DROP COLUMN sim_number")
            except sqlite3.OperationalError:
                pass  # 列不存在，或旧 SQLite 不支持 DROP COLUMN（残留无害）
            # 仓位乘数：实际手数 = 单位数 × 乘数。早版默认 0 表示「关闭仓位管理、
            # 恒 1 手」；仓位管理现在不可关闭（规则在服务器），乘数最小为 1。
            # 新库直接给 1；老库的列保留（DEFAULT 0），下面的迁移把存量 0 改成 1
            try:
                db.execute("ALTER TABLE accounts ADD COLUMN lot_multiplier INTEGER NOT NULL DEFAULT 0")
            except sqlite3.OperationalError:
                pass  # 列已存在
            # 仓位管理状态表（按账户 + 品种独立记录），详见应用内文档「系统设计 → 仓位管理」
            db.execute("""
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
            # 旧库补高水位列（与 SQLitePositionStateRepository.init 的迁移同口径）
            try:
                db.execute("ALTER TABLE position_state ADD COLUMN high_water REAL NOT NULL DEFAULT 0")
            except sqlite3.OperationalError:
                pass  # 列已存在
            # 轻量缓存表：品种列表等低频数据的本地快照，按自然日刷新。
            # payload 为 JSON 字符串，updated_at 为 Unix 秒（与 api_token_history 同范式）。
            db.execute("""
                CREATE TABLE IF NOT EXISTS app_cache (
                    key        TEXT PRIMARY KEY,
                    payload    TEXT NOT NULL,
                    updated_at INTEGER NOT NULL
                )
            """)
            self._migrate_legacy_account(db)
            self._migrate_legacy_default_server_url(db)
            self._migrate_lot_multiplier(db)
            db.commit()

    def _migrate_lot_multiplier(self, db) -> None:
        """仓位管理不可关闭：把存量的乘数 0（旧含义「关闭、恒 1 手」）改成 1。

        幂等：只动小于 1 的值。升级后这些账户不再恒 1 手，开始按交易策略绑定的
        仓位管理策略加仓——这是行为变化，写进发版说明，不在界面弹提示。
        """
        db.execute("UPDATE accounts SET lot_multiplier = 1 WHERE lot_multiplier < 1")

    def _migrate_legacy_default_server_url(self, db) -> None:
        """把库里残留的历史默认服务器地址换成当前默认值。

        旧版本的默认地址是内网/本机地址，用户升级后配置行原样保留，
        模拟页第 4 步会一直显示早已失效的旧地址。只替换与历史默认值
        完全相等的行，用户手工填过的地址不受影响。幂等。
        """
        placeholders = ",".join("?" * len(LEGACY_DEFAULT_SERVER_URLS))
        db.execute(
            f"UPDATE app_config SET server_url = ? WHERE id = 1 AND server_url IN ({placeholders})",
            (DEFAULT_SERVER_URL, *LEGACY_DEFAULT_SERVER_URLS),
        )

    def _migrate_legacy_account(self, db) -> None:
        """把旧版 app_config 里的单账户数据迁移为 accounts 表一条记录。

        旧结构把账户凭据存在 app_config 单行里；新结构账户独立成表，
        支持模拟/实盘各多个。仅在 accounts 为空且旧数据有效时迁移，幂等。
        密码是同密钥密文，直接复制不重加密（与 sim_account→tq_account 迁移同范式）。
        """
        count = db.execute("SELECT COUNT(*) FROM accounts").fetchone()[0]
        if count > 0:
            return
        row = db.execute("SELECT * FROM app_config WHERE id = 1").fetchone()
        if row is None:
            return
        columns = [info[1] for info in db.execute("PRAGMA table_info(app_config)")]
        row = dict(zip(columns, row))
        tq_account = row.get("tq_account", "")
        trade_account = row.get("trade_account", "")
        trade_password = row.get("trade_password", "")
        if not tq_account and not trade_account:
            return
        # 填了资金账号与交易密码即视为实盘，否则视为模拟
        kind = "live" if (trade_account and trade_password) else "sim"
        db.execute(
            """
            INSERT INTO accounts (
                id, kind, label, tq_account, tq_password, broker,
                trade_account, trade_password, symbols, enabled
            ) VALUES (?, ?, ?, ?, ?, '', ?, ?, ?, 1)
            """,
            (
                "legacy" if kind == "sim" else "legacy-live",
                kind,
                "模拟账户" if kind == "sim" else "实盘账户",
                tq_account,
                row.get("tq_password", ""),
                trade_account,
                trade_password,
                row.get("symbols", "[]"),
            ),
        )

    def load(self) -> TradingConfiguration:
        with self._conn() as db:
            db.row_factory = sqlite3.Row
            row = db.execute("SELECT * FROM app_config WHERE id = 1 LIMIT 1").fetchone()
        if row is not None:
            return TradingConfiguration(
                server_url=row["server_url"],
                auto_trade=bool(row["auto_trade"]),
                proxy_url=row["proxy_url"] if "proxy_url" in row.keys() else "",
                database_path=row["database"],
            )
        # 首次运行：写入默认配置
        config = TradingConfiguration(
            server_url=DEFAULT_SERVER_URL,
            auto_trade=False,
            proxy_url="",
            database_path=self.db_path,
        )
        self.save(config)
        return config

    def save(self, config: TradingConfiguration) -> None:
        with self._conn() as db:
            db.execute("""
                INSERT INTO app_config
                    (id, server_url, symbols, auto_trade, tq_account, tq_password, trade_account, trade_password, proxy_url, initial_balance, database)
                VALUES (1, ?, '[]', ?, '', '', '', '', ?, 10000000, ?)
                ON CONFLICT(id) DO UPDATE SET
                    server_url = excluded.server_url,
                    auto_trade = excluded.auto_trade,
                    proxy_url = excluded.proxy_url,
                    database = excluded.database
            """, (
                config.server_url,
                int(config.auto_trade),
                config.proxy_url,
                config.database_path,
            ))
            db.commit()

    def load_accounts(self) -> list[Account]:
        with self._conn() as db:
            db.row_factory = sqlite3.Row
            rows = db.execute("SELECT * FROM accounts ORDER BY kind, id").fetchall()
        return [
            Account(
                id=row["id"],
                kind=row["kind"],
                label=row["label"],
                tq_account=row["tq_account"],
                tq_password=self._cipher.decrypt(row["tq_password"]),
                broker=row["broker"],
                trade_account=row["trade_account"],
                trade_password=self._cipher.decrypt(row["trade_password"]),
                symbols=json.loads(row["symbols"]),
                strategy=row["strategy"],
                enabled=bool(row["enabled"]),
                # 乘数最小 1：旧库缺列或存量 0（已由迁移改成 1）都按 1 处理
                lot_multiplier=max(
                    1, int(row["lot_multiplier"]) if "lot_multiplier" in row.keys() else 1
                ),
            )
            for row in rows
        ]

    def save_account(self, account: Account) -> None:
        """新增或更新账户（按 id 幂等 upsert）。"""
        with self._conn() as db:
            db.execute(
                """
                INSERT INTO accounts (
                    id, kind, label, tq_account, tq_password, broker,
                    trade_account, trade_password, symbols, strategy, enabled, lot_multiplier
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    kind = excluded.kind,
                    label = excluded.label,
                    tq_account = excluded.tq_account,
                    tq_password = excluded.tq_password,
                    broker = excluded.broker,
                    trade_account = excluded.trade_account,
                    trade_password = excluded.trade_password,
                    symbols = excluded.symbols,
                    strategy = excluded.strategy,
                    enabled = excluded.enabled,
                    lot_multiplier = excluded.lot_multiplier
                """,
                (
                    account.id,
                    account.kind,
                    account.label,
                    account.tq_account,
                    self._cipher.encrypt(account.tq_password),
                    account.broker,
                    account.trade_account,
                    self._cipher.encrypt(account.trade_password),
                    json.dumps(account.symbols, ensure_ascii=False),
                    account.strategy,
                    int(account.enabled),
                    int(account.lot_multiplier),
                ),
            )
            db.commit()

    def delete_account(self, account_id: str) -> None:
        with self._conn() as db:
            db.execute("DELETE FROM accounts WHERE id = ?", (account_id,))
            db.commit()

    def get_account(self, account_id: str) -> Optional[Account]:
        for account in self.load_accounts():
            if account.id == account_id:
                return account
        return None

    # -------- 轻量缓存（品种列表等低频数据） --------

    def load_cache(self, key: str) -> Optional[tuple[object, int]]:
        """读取缓存，返回 (payload, updated_at)；不存在或损坏返回 None。

        payload 反序列化失败按未命中处理，让调用方重新拉取一次，
        避免坏数据永久占住缓存。
        """
        with self._conn() as db:
            row = db.execute(
                "SELECT payload, updated_at FROM app_cache WHERE key = ?", (key,)
            ).fetchone()
        if row is None:
            return None
        try:
            return json.loads(row[0]), int(row[1])
        except (ValueError, TypeError):
            return None

    def save_cache(self, key: str, payload: object, now: Optional[int] = None) -> None:
        """写入/覆盖缓存，updated_at 缺省为当前时间（Unix 秒）。"""
        stamp = int(time.time()) if now is None else int(now)
        with self._conn() as db:
            db.execute(
                """
                INSERT INTO app_cache (key, payload, updated_at) VALUES (?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET
                    payload = excluded.payload,
                    updated_at = excluded.updated_at
                """,
                (key, json.dumps(payload, ensure_ascii=False), stamp),
            )
            db.commit()
