"""headless 后端服务。

从 AppController（Qt）中抽取与 UI 无关的应用逻辑：配置/账户管理、引擎启停、
token 管理、自动更新。方法被 rpc 层以「方法名 → 协程」注册表方式调用，
EventBus 事件经 _on_event 序列化后广播给所有已连接的 RPC 客户端。

与 Qt 版的行为差异（刻意的）：
- accounts.list 不返回密码字段，客户端表单留空 = 不修改（save_account 沿用旧值）；
- 引擎状态含每账户 server_connected，供远端 UI 展示连接状态。
"""

import asyncio
import datetime
import inspect
import logging
import os
import shutil
import threading
from dataclasses import fields
from pathlib import Path
from typing import Any, Optional

from .. import __version__
from ..application.bootstrap import Bootstrap
from ..application.trading_engine import TradingEngine
from ..domain.entities import Account, TradingConfiguration
from ..domain.trading_hours import beijing_now
from ..domain.events import (
    ConfigChangedEvent,
    EventBus,
    LogEvent,
    LogLevel,
    SignalReceivedEvent,
    StatusChangedEvent,
    TradeExecutedEvent,
    TradeFailedEvent,
    TradingStartedEvent,
    TradingStoppedEvent,
)
from ..infrastructure.api.client import (
    aclose_shared_client,
    check_server_health,
    describe_server_error,
    fetch_server_strategies,
    fetch_server_symbols,
    reset_shared_client,
)
from ..infrastructure.proxy import apply_proxy_environment, server_host
from ..infrastructure.trading.tqsdk_executor import test_account_session, test_tq_auth_connection
from ..infrastructure.trading.tqsdk_klines import (
    DEFAULT_DURATION,
    DURATIONS,
    KlineWatcher,
    to_kline_symbol,
)
from ..infrastructure.trading.tqsdk_records import (
    AccountRecordsManager,
    fetch_account_records,
)
from ..infrastructure.db.repositories import SQLiteTradeHistoryRepository
from ..infrastructure.updater import (
    RELEASE_PAGE_URL,
    GitHubRateLimitedError,
    ReleaseInfo,
    apply_update_and_restart,
    cleanup_stale_backups,
    download_release,
    extract_update,
    fetch_latest_release,
    is_newer,
)


# 品种列表本地缓存键（data/client.db 的 app_cache 表）
_SYMBOLS_CACHE_KEY = "server.symbols"


def _cache_date(updated_at: int) -> datetime.date:
    """把缓存的 Unix 秒时间戳换算成北京时间日期。

    与 beijing_now() 同口径：固定 UTC+8（Windows 无系统 tz 数据库）。
    """
    beijing = datetime.timezone(datetime.timedelta(hours=8))
    return datetime.datetime.fromtimestamp(updated_at, tz=datetime.timezone.utc).astimezone(beijing).date()


def _rate_limit_message(reset_at: int) -> str:
    """GitHub 限流提示文案：带北京时间重置时刻，双端逐字一致地展示。

    reset_at 是 GitHub 返回的 Unix 秒（额度恢复时刻），换算到北京时间输出，
    方便用户判断何时可以「稍后重试」。时间戳无效时省略该句。
    """
    base = "GitHub 更新接口匿名请求额度已用尽，请到下载页手动下载安装，或等待额度恢复后再试。"
    if reset_at <= 0:
        return base
    try:
        beijing = datetime.timezone(datetime.timedelta(hours=8))
        reset_text = datetime.datetime.fromtimestamp(
            reset_at, tz=datetime.timezone.utc
        ).astimezone(beijing).strftime("%H:%M")
    except (ValueError, OSError, OverflowError):
        return base
    return f"{base}\n额度预计于北京时间 {reset_text} 恢复。"


def _cached_symbols(cached, today: datetime.date) -> tuple[list, bool]:
    """从缓存记录里取出可用品种列表，并判断是否当天刷新过。

    返回 (symbols, fresh)。空列表或结构不对视为不可用，让调用方重新拉取——
    否则「缓存了空列表」会让弹窗退回只剩兜底品种，正是本功能要修的问题。
    """
    if cached is None:
        return [], False
    payload, updated_at = cached
    if not isinstance(payload, list) or not payload:
        return [], False
    try:
        fresh = _cache_date(int(updated_at)) == today
    except (TypeError, ValueError, OSError, OverflowError):
        fresh = False
    return payload, fresh


class EngineStartBlockedError(RuntimeError):
    """自动交易启动被预检拦截。message 为分号连接的问题摘要，
    issues 字段保留结构化问题列表供 UI 展示。"""

    def __init__(self, issues: list[str]):
        self.issues = list(issues)
        super().__init__("；".join(self.issues) if self.issues else "启动被拦截")

    def to_payload(self) -> dict:
        return {"data": {"issues": self.issues}}


def _dataclass_dict(obj) -> dict:
    """dataclass → JSON dict；datetime 转 ISO 字符串，其余字段原样。"""
    result = {}
    for f in fields(obj):
        value = getattr(obj, f.name)
        if hasattr(value, "isoformat"):
            value = value.isoformat()
        result[f.name] = value
    return result


# 启动各阶段在总进度里的权重（按经验耗时分配，非精确计时）：
# 天勤握手要连天勤并校验账户，是唯一可能耗时数十秒的阶段，占主要份额；
# 其余阶段基本是毫秒到数秒。改这里的比例只会影响进度条推进的快慢观感。
_START_STAGE_WEIGHTS = {
    "server": 10,   # /api/health，超时 5s
    "accounts": 5,  # 纯本地字段校验
    "tqsdk": 55,    # 登录 + 网关探测 + TqApi 构造，最慢
    "engines": 30,  # 建会话 + 起信号流
}

# 进度空档期的爬行：天勤握手、更新包的本地复制与解压都拿不到细粒度进度，
# 期间若只等真实事件，界面上的百分比会长时间停住，看上去像卡死。
# 每秒推进 1% 是经验值——肉眼能看出在动，又不至于在真实进度到来前冲得太远。
_PROGRESS_CREEP_INTERVAL = 1.0
_PROGRESS_CREEP_STEP = 1
# 爬行永远不走满 100：100 只留给真实完成事件，否则壳会在操作真正结束前
# 就切到「已开启 / 已下载」的完成态
_PROGRESS_CREEP_MAX = 99
# 下载字节进度在整次更新里的份额：下载完还要解压/复制安装物（本地目录源
# 复制整个 .app 尤其慢），余下的由解压阶段的爬行填满。若下载直接映射到
# 100%，解压那几秒数字就会顶在 99% 不动，又是「停住」的观感。
_UPDATE_DOWNLOAD_SPAN = 85


class _ProgressCreep:
    """在真实进度事件的空档期按固定步长缓慢推进百分比。

    真实进度只前进不后退（取两者较大值），所以界面上的数字始终单调；
    爬行上限由调用方给出，走到上限即自行停下。
    """

    def __init__(self, interval: float, step: int, emit) -> None:
        self._interval = interval
        self._step = step
        self._emit = emit  # fn(pct: int) -> None
        self._pct = 0
        self._ceiling = 0
        self._task: Optional[asyncio.Task] = None
        self._loop: Optional[asyncio.AbstractEventLoop] = None

    def reset(self) -> None:
        """开始一次新操作：清空进度并停掉上一次的爬行。"""
        self._stop()
        self._pct = 0
        self._ceiling = 0

    def report(self, pct: Optional[int], ceiling: int) -> int:
        """记录一次真实进度，返回界面应展示的百分比。

        pct 为 None 表示这一次没有真实进度（如本地复制整个 .app 时拿不到
        字节数），只是把爬行的上限抬高后继续缓慢推进。
        """
        self._ceiling = max(0, min(ceiling, _PROGRESS_CREEP_MAX))
        if pct is not None:
            if pct > self._pct:
                self._pct = pct
        elif self._pct == 0 and self._ceiling > 0:
            # 只有上限、没有真实进度时从 1% 起步：0% 的填充宽度为 0，
            # 用户第一眼看到的是「没开始」
            self._pct = 1
        self._ensure_task()
        return self._pct

    def stop(self) -> None:
        self._stop()

    def _ensure_task(self) -> None:
        if self._pct >= self._ceiling:
            return  # 已到本次上限，没有可爬的空间
        try:
            loop = asyncio.get_running_loop()
        except RuntimeError:
            return  # 不在事件循环里（如单测直接调用）：只报真实值，不爬行
        if self._task is not None and not self._task.done() and self._loop is loop:
            return
        self._loop = loop
        self._task = loop.create_task(self._crawl())

    async def _crawl(self) -> None:
        while True:
            await asyncio.sleep(self._interval)
            if self._pct >= self._ceiling:
                return
            self._pct = min(self._pct + self._step, self._ceiling)
            self._emit(self._pct)

    def _stop(self) -> None:
        task, self._task = self._task, None
        if task is not None and not task.done():
            task.cancel()


# LogLevel（含 SUCCESS 这种只存在于界面的级别）→ 标准 logging 级别
_LOG_LEVELS = {
    LogLevel.INFO: logging.INFO,
    LogLevel.SUCCESS: logging.INFO,
    LogLevel.WARNING: logging.WARNING,
    LogLevel.ERROR: logging.ERROR,
}

_ORIGINAL_FETCH_ACCOUNT_RECORDS = fetch_account_records


class BackendService:
    def __init__(self, workdir: Path):
        self.workdir = workdir
        self.bootstrap = Bootstrap(str(workdir / "data/client.db"))
        self.event_bus = self.bootstrap.event_bus
        self._loop: Optional[asyncio.AbstractEventLoop] = None
        # 每个启用账户一个引擎，可同时运行
        self._engines: dict[str, TradingEngine] = {}
        self._engine_tasks: dict[str, asyncio.Task] = {}
        self._auto_trade = False
        # 本地 SQLite 历史成交仓储
        self._trade_history_repo = SQLiteTradeHistoryRepository(str(workdir / "data/client.db"))
        # 交易记录常驻监听与内存快照
        self._records_manager = AccountRecordsManager(
            on_update=self._on_records_updated,
            history_repo=self._trade_history_repo,
        )
        # 各账户最近一次已广播的记录快照：完全相同的快照不重复广播。
        # watcher 层已做过一次快照比较，这里再挡一层：广播是多条路径的汇聚点
        # （推送 / 补拉 / 账户重建），重复广播会让壳无谓重建整页视图。
        self._last_broadcast_records: dict[str, dict] = {}
        # K 线行情常驻会话（模拟页行情区）：纯行情 TqAuth 会话，凭据取自模拟账户，
        # 按需懒启动；账户凭据变化时停掉旧会话，下次订阅重建
        self._kline_watcher: Optional[KlineWatcher] = None
        self._kline_lock = threading.Lock()
        # 服务器连通性：常驻心跳任务周期探测 /api/health，启动即连、断线自动恢复
        self._server_online = False
        # 最近一次探测失败的原因（在线时为空串），随 status 事件与 engine.status 下发
        self._server_error = ""
        self._server_watch_task: Optional[asyncio.Task] = None
        # save_config 置位后心跳立即探测一次（新地址即时生效，不等下个周期）
        self._server_check_now = asyncio.Event()
        # token 领取：无本地 token 时周期轮询服务器，已批准则领取并加密落库
        self._token_watch_task: Optional[asyncio.Task] = None
        # 申请 token 后置位立即查一次，不等下个轮询周期
        self._token_check_now = asyncio.Event()
        # 已有本地 token 只需校验一次，避免每轮轮询都打服务器
        self._token_validated = False
        # 设备登记每次进程只尝试一次（失败也不反复打服务器）
        self._device_registered = False
        # 自动更新状态：已发现的版本 / 下载任务 / 暂存路径 / 包类型
        self._release: Optional[ReleaseInfo] = None
        self._update_task: Optional[asyncio.Task] = None
        self._staged_item: Optional[Path] = None

        # RPC 广播函数由 rpc 层注入：fn(event_name, data_dict)
        self._broadcast_fn = None
        # Token 轮询错误去重：只在错误首次/变化时记日志，避免每 5 秒刷一条
        self._last_token_error = ""
        # 本次启动各阶段在总进度里的区间，_begin_start_progress 填充
        self._start_progress_bounds: dict[str, tuple[float, float]] = {}
        # 最近一次启动进度的阶段与文案：空档期爬行推高百分比时要沿用它们
        self._start_progress_stage = ""
        self._start_progress_text = ""
        # 启动进度的空档期爬行（天勤握手等长阶段没有细粒度进度）
        self._start_creep = _ProgressCreep(
            _PROGRESS_CREEP_INTERVAL, _PROGRESS_CREEP_STEP, self._emit_start_creep
        )
        # 更新下载进度的空档期爬行（本地目录源与解压阶段拿不到字节进度）
        self._update_creep = _ProgressCreep(
            _PROGRESS_CREEP_INTERVAL, _PROGRESS_CREEP_STEP, self._emit_update_progress
        )
        # 上一次广播的下载百分比与最近一次真实字节数（爬行推高时沿用）
        self._update_last_pct = -1
        self._update_bytes = {"received": 0, "total": 0}
        # update_apply / quit 完成清理后置位，主循环据此优雅退出
        self.exit_requested = asyncio.Event()

    # -------- 生命周期 --------

    async def startup(self) -> None:
        self._loop = asyncio.get_running_loop()
        # 清理上次更新遗留的 .old-* 备份（失败不影响启动）
        cleanup_stale_backups()
        self._apply_proxy_env(self.bootstrap.config)
        self._subscribe_events()
        self._records_manager.sync_accounts(self.bootstrap.accounts)
        self._server_watch_task = asyncio.create_task(self._server_watch_loop())
        self._token_watch_task = asyncio.create_task(self._token_watch_loop())

    async def shutdown(self) -> None:
        await self.stop_engines()
        self._records_manager.close()
        with self._kline_lock:
            if self._kline_watcher is not None:
                self._kline_watcher.stop()
                self._kline_watcher = None
        # 进度爬行是常驻小任务，退出前收掉，避免事件循环关闭时留 pending 任务
        self._start_creep.stop()
        self._update_creep.stop()
        for task in (self._server_watch_task, self._token_watch_task):
            if task is None:
                continue
            task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass
        await aclose_shared_client()
        await self.bootstrap.shutdown()

    # -------- 服务器心跳 --------

    async def _server_watch_loop(self) -> None:
        """周期探测服务器连通性。状态变化时广播 status 事件并写日志。"""
        while True:
            try:
                await self.probe_server()
            except asyncio.CancelledError:
                raise
            except Exception as e:
                self._log(f"服务器心跳异常: {e}", LogLevel.WARNING)
            try:
                await asyncio.wait_for(self._server_check_now.wait(), timeout=10)
            except asyncio.TimeoutError:
                pass
            self._server_check_now.clear()

    async def probe_server(self) -> None:
        server_url = self.bootstrap.config.server_url
        online = False
        error = ""
        if server_url:
            try:
                await check_server_health(server_url)
                online = True
            except Exception as e:
                # 失败原因留给界面展示：只有布尔值的话用户只能看到「未连接」，
                # 无法区分地址写错、网络不通还是服务端 5xx
                error = describe_server_error(e)
        if online != self._server_online or error != self._server_error:
            was_online = self._server_online
            self._server_online = online
            self._server_error = error
            if server_url and online != was_online:
                self._log(
                    "服务器已连接" if online else f"服务器连接断开: {server_url}（{error}）",
                    LogLevel.INFO if online else LogLevel.WARNING,
                )
            self._broadcast(
                "status",
                {"server_online": online, "server_error": error},
            )

    # -------- Token 领取 --------

    async def _token_watch_loop(self) -> None:
        """周期尝试领取已批准的 token，与心跳同构的常驻任务。"""
        while True:
            try:
                await self._watch_token_once()
            except asyncio.CancelledError:
                raise
            except Exception as e:
                msg = str(e)
                if msg != self._last_token_error:
                    self._log(f"Token 轮询异常: {msg}", LogLevel.WARNING)
                    self._last_token_error = msg
            else:
                if self._last_token_error:
                    self._log("Token 轮询已恢复", LogLevel.INFO)
                    self._last_token_error = ""
            try:
                await asyncio.wait_for(self._token_check_now.wait(), timeout=5)
            except asyncio.TimeoutError:
                pass
            self._token_check_now.clear()

    async def _watch_token_once(self) -> None:
        """本地无 token 时尝试领取；领到即广播通知界面刷新。

        本地已有 token 时只做一次启动校验（无效则清除，交给后续轮询重领），
        之后不再打断，避免每轮都打服务器。

        领 token 之前先确保设备已登记：服务器据此把 token 绑到可验证的设备上
        （见服务端 doc/IDENTITY.md R2）。登记失败不阻断领取，退回纯 client_id。
        """
        token_service = self.bootstrap.token_service
        store = token_service.token_store

        if store.have_token():
            if self._token_validated:
                return
            self._token_validated = True
            try:
                valid = await token_service.validate_token(store.load_token())
            except Exception:
                # 网络异常不代表 token 失效，保留本地值，下次启动再校验
                return
            if valid:
                return
            store.delete_token()
            self._log("本地 token 已失效，将重新领取", LogLevel.WARNING)
            return

        # 服务器不可达时静默跳过，交给心跳恢复后再领（避免每轮刷失败日志）
        if not self._server_online:
            return

        # 幂等：已登记直接返回，未登记才会真的发请求
        if not self._device_registered:
            self._device_registered = await self.bootstrap.ensure_device_registered()

        if not await self._claim_and_save():
            return
        self._log("Token 审批已通过，已自动领取并保存", LogLevel.SUCCESS)
        payload = await self._token_status_payload(try_claim=False)
        self._broadcast("token_status", payload)

    async def _claim_and_save(self, token_id: Optional[str] = None, strict: bool = False) -> bool:
        """领取已批准 token 并加密落库；无待领取记录返回 False。

        token_id 为空时领取最新一条待领取记录（启动时的自动领取），
        指定时只领取该条（用户在记录列表里切换当前使用的 Token）。
        strict=True 时网络异常向上抛，避免把「连不上服务器」说成
        「记录没有可领取的明文」。
        """
        if not self.bootstrap.config.server_url:
            return False
        token_service = self.bootstrap.token_service
        try:
            result = await token_service.claim_token(token_id)
        except Exception as e:
            self._log(f"Token 领取失败: {e}", LogLevel.WARNING)
            if strict:
                raise
            return False
        if not result or not result.get("token"):
            return False
        token_service.token_store.save_token(result["token"], result.get("token_id"))
        return True

    async def _token_status_payload(self, try_claim: bool = True) -> dict:
        """归纳审批状态文案并附带申请记录；已通过但无本地 token 时就地领取一次。"""
        token_service = self.bootstrap.token_service
        if not self.bootstrap.config.server_url:
            return self._payload("未配置服务器", [])

        try:
            records = await token_service.list_token_requests()
        except Exception as e:
            return self._payload(f"查询失败: {e}", [])

        if token_service.token_store.have_token():
            return self._payload("已通过，token 已加密保存", records)
        if not records:
            return self._payload("未申请", records)

        # 记录按 created_at 倒序，首条即最新一次申请
        state = records[0].get("status") or "pending"
        if state == "pending":
            return self._payload("待审核", records)
        if state == "rejected":
            return self._payload("已拒绝", records)

        if try_claim and await self._claim_and_save():
            self._log("Token 审批已通过，已自动领取并保存", LogLevel.SUCCESS)
            return self._payload("已通过，token 已加密保存", records)
        return self._payload("已通过，但服务器未返回 token", records)

    def _payload(self, status: str, records: list[dict]) -> dict:
        """状态文案 + 记录 + 当前生效记录 id + 本地有缓存的记录 id。

        后两项供界面标出「使用中」并判断哪些行可以切换。
        """
        store = self.bootstrap.token_service.token_store
        return {
            "status": status,
            "records": records,
            "active_token_id": store.load_token_id(),
            "cached_token_ids": sorted(store.cached_token_ids()),
        }

    async def switch_token(self, params: dict) -> dict:
        """把指定申请记录的 Token 设为当前使用。

        服务器对已签发 Token 只保存 hash，明文仅在「批准 → 领取」窗口内
        存在一次。因此优先用本地缓存（曾经用过的那份明文），缓存里没有时
        再向服务器领取；两者都不行才报错，而不是让界面显示切换成功。
        """
        token_id = (params.get("token_id") or "").strip()
        if not token_id:
            raise ValueError("缺少 token_id")
        if not self.bootstrap.config.server_url:
            raise ValueError("未配置服务器地址")

        token_service = self.bootstrap.token_service
        store = token_service.token_store
        if store.load_token_id() == token_id and store.have_token():
            raise ValueError("该记录已是当前使用的 Token")

        if store.activate_cached_token(token_id):
            self._log("已切换 Token（使用本地缓存凭据）", LogLevel.INFO)
        elif not await self._claim_and_save(token_id, strict=True):
            raise ValueError(
                "该记录没有可用的明文 Token（首次领取后服务器不再保留，"
                "本地也没有使用记录），请在服务器端重新批准后再切换"
            )

        # 新 token 已落库：重置校验标记，让下一次心跳按新凭据重新校验
        self._token_validated = False
        await self._reset_engines_after_token_change()
        self._log(f"已切换 Token（记录 {token_id[:8]}…）", LogLevel.SUCCESS)
        payload = await self._token_status_payload(try_claim=False)
        self._broadcast("token_status", payload)
        return payload

    async def _reset_engines_after_token_change(self) -> None:
        """切换凭据后停掉并重建引擎：信号流的请求头在建立时固定了旧 token，
        不重建就会一直用旧凭据（服务器 401 后也不会自愈）。停引擎走
        engine_stop 的同一路径，避免界面仍显示自动交易运行中。"""
        if not self._engines:
            return
        self.set_auto_trade({"value": False})
        await self.stop_engines()
        self.bootstrap.reset_stream_clients()
        self._log("Token 已变更，自动交易已停止，请重新开启", LogLevel.WARNING)

    # -------- 查询 --------

    async def app_status(self, params: dict) -> dict:
        return {
            "version": __version__,
            "pid": os.getpid(),
            "config": self.config_dict(),
            "accounts": self.accounts_list(),
            "engines": self.engine_status(),
        }

    def config_dict(self) -> dict:
        return _dataclass_dict(self.bootstrap.config)

    def accounts_list(self) -> list[dict]:
        # 不回传密码：客户端表单留空 = 不修改，与 save_account 的沿用语义配套
        # 附带「是否已设置密码」与密码长度，供客户端在密码框按真实长度显示掩码圆点
        result = []
        for account in self.bootstrap.accounts:
            item = _dataclass_dict(account)
            item["has_tq_password"] = bool(account.tq_password)
            item["has_trade_password"] = bool(account.trade_password)
            item["tq_password_length"] = len(account.tq_password)
            item["trade_password_length"] = len(account.trade_password)
            item.pop("tq_password")
            item.pop("trade_password")
            result.append(item)
        return result

    def engine_status(self) -> dict:
        accounts = [
            {
                "account_id": account_id,
                "running": engine.is_running,
                "server_connected": engine.server_connected,
            }
            for account_id, engine in self._engines.items()
        ]
        return {
            "auto_trade": self._auto_trade,
            "trading_active": any(e.is_running for e in self._engines.values()),
            "server_online": self._server_online,
            "server_error": self._server_error,
            "accounts": accounts,
        }

    # -------- 配置 --------

    def _apply_proxy_env(self, config: TradingConfiguration):
        """按配置设置代理环境变量（默认不走代理）。"""
        hosts = [server_host(config.server_url)] if config.server_url else []
        apply_proxy_environment(config.proxy_url, hosts)
        # httpx 只在构造 client 时读代理环境变量，常驻连接必须重建才生效
        reset_shared_client()

    async def save_config(self, params: dict) -> dict:
        """保存全局配置（与账户无关的项），未提供的字段沿用当前值。"""
        current = self.bootstrap.config
        new_config = TradingConfiguration(
            server_url=params.get("server_url", current.server_url),
            auto_trade=current.auto_trade,
            proxy_url=params.get("proxy_url", current.proxy_url),
            skipped_version=params.get("skipped_version", current.skipped_version),
            database_path=current.database_path,
        )
        self.bootstrap.save_config(new_config)
        self._apply_proxy_env(new_config)
        self._server_check_now.set()  # 新地址立即探测，不等下个心跳周期
        # token 客户端与校验结果都绑定旧地址，换地址后重建/重校验
        self.bootstrap.reset_token_service()
        self._token_validated = False
        self._token_check_now.set()
        await self._on_accounts_changed()
        return {}

    async def save_account(self, params: dict) -> dict:
        """新增或更新账户记录，未提供的字段沿用已有值。

        kind 必填；未携带 account_id 时落到固定 id（sim→legacy、live→legacy-live），
        与旧版单账户配置的迁移记录对齐。
        """
        kind = params.get("kind")
        if kind not in ("sim", "live"):
            raise ValueError("kind 必须是 sim 或 live")
        symbols_raw = params.get("symbols")
        if isinstance(symbols_raw, str):
            symbols = [s.strip() for s in symbols_raw.split(",") if s.strip()]
        elif isinstance(symbols_raw, list):
            symbols = [str(s) for s in symbols_raw]
        else:
            symbols = None  # 未提供时沿用已有账户的品种
        strategy_raw = params.get("strategy")
        strategy = strategy_raw.strip() if isinstance(strategy_raw, str) else None

        account_id = params.get("account_id") or ("legacy" if kind == "sim" else "legacy-live")
        existing = self.bootstrap.config_service.get_account(account_id)
        lot_multiplier_raw = params.get("lot_multiplier")
        if lot_multiplier_raw is not None:
            try:
                lot_multiplier = max(0, int(lot_multiplier_raw))
            except (ValueError, TypeError):
                lot_multiplier = 0
        else:
            lot_multiplier = existing.lot_multiplier if existing else 0

        account = Account(
            id=account_id,
            kind=kind,
            label=params.get("label") or (existing.label if existing else ("模拟账户" if kind == "sim" else "实盘账户")),
            tq_account=params.get("tq_account") or (existing.tq_account if existing else ""),
            tq_password=params.get("tq_password") or (existing.tq_password if existing else ""),
            broker=params.get("broker") or (existing.broker if existing else ""),
            trade_account=params.get("trade_account") or (existing.trade_account if existing else ""),
            trade_password=params.get("trade_password") or (existing.trade_password if existing else ""),
            symbols=symbols if symbols is not None else (list(existing.symbols) if existing else []),
            strategy=strategy if strategy is not None else (existing.strategy if existing else ""),
            enabled=params.get("enabled", existing.enabled if existing else True),
            lot_multiplier=lot_multiplier,
        )
        self.bootstrap.save_account(account)
        await self._on_accounts_changed()
        return {"account_id": account_id}

    async def delete_account(self, params: dict) -> dict:
        account_id = params.get("account_id")
        if not account_id:
            raise ValueError("account_id 不能为空")
        self.bootstrap.delete_account(account_id)
        await self._on_accounts_changed()
        return {}

    async def position_state_get(self, params: dict) -> dict:
        """查询某账户品种当前的仓位管理状态（units / total_profit）。"""
        account_id = (params.get("account_id") or "").strip()
        symbol = (params.get("symbol") or "").strip()
        if not account_id or not symbol:
            raise ValueError("account_id 和 symbol 不能为空")
        repo = await self.bootstrap.init_position_state_repo()
        state = await repo.get(account_id, symbol)
        return {
            "account_id": state.account_id,
            "symbol": state.symbol,
            "units": state.units,
            "total_profit": state.total_profit,
            "updated_at": state.updated_at,
        }

    async def position_state_reset(self, params: dict) -> dict:
        """手动复位某账户品种的仓位管理状态（units 回到 1，total_profit 归零）。"""
        account_id = (params.get("account_id") or "").strip()
        symbol = (params.get("symbol") or "").strip()
        if not account_id or not symbol:
            raise ValueError("account_id 和 symbol 不能为空")
        repo = await self.bootstrap.init_position_state_repo()
        state = await repo.reset(account_id, symbol)
        self._log(
            f"手动复位仓位状态: {account_id} {symbol} → 1 单位，累计盈亏归零",
            LogLevel.INFO,
        )
        return {
            "account_id": state.account_id,
            "symbol": state.symbol,
            "units": state.units,
            "total_profit": state.total_profit,
            "updated_at": state.updated_at,
        }

    async def trading_records(self, params: dict) -> dict:
        """查询账户当日交易数据：资金、持仓、委托、成交。

        kind 用于「账户信息」页的模拟/实盘 tab；指定 account_id 时以它为准。
        同时可能有多个实盘账户，故返回 accounts 数组而不是单个账户。
        每个账户读各自的快期模拟/实盘账户（TqKq / TqAccount），与引擎的账户选择一致。
        支持 date_range 参数 ("today" | "3d" | "7d" | "all") 进行历史成交追溯。
        """
        kind = params.get("kind")
        account_id = (params.get("account_id") or "").strip()
        date_range = params.get("date_range") or "today"
        if date_range not in ("all", "1y", "30d", "today", "3d", "7d"):
            date_range = "today"

        if kind is not None and kind not in ("sim", "live"):
            raise ValueError("kind 必须是 sim 或 live")

        accounts = list(self.bootstrap.accounts)
        if account_id:
            accounts = [a for a in accounts if a.id == account_id]
            if not accounts:
                raise ValueError(f"未知账户: {account_id}")
        elif kind:
            accounts = [a for a in accounts if a.kind == kind]

        if not accounts:
            hint = "模拟" if kind == "sim" else "实盘" if kind == "live" else ""
            raise ValueError(f"尚未配置{hint}账户")

        # 优先读取常驻监听快照（0ms 响应，推拉结合）；
        # 若管理器未就绪或 fetch_account_records 被单测打桩替换，则优雅走兼容分支
        if self._records_manager is not None and fetch_account_records is _ORIGINAL_FETCH_ACCOUNT_RECORDS:
            records = self._records_manager.get_records(
                accounts, wait_timeout=0.6, date_range=date_range
            )
            return {"accounts": records}

        # TqApi 构造与取数是阻塞网络调用，放线程池避免卡住 asyncio 事件循环；
        # 单账户失败不阻断其余账户，按账户分别回传错误
        def _fetch(acc):
            try:
                return fetch_account_records(
                    acc,
                    (acc.tq_account, acc.tq_password),
                    history_repo=self._trade_history_repo,
                )
            except TypeError:
                return fetch_account_records(
                    acc,
                    (acc.tq_account, acc.tq_password),
                )

        results = await asyncio.gather(
            *(
                asyncio.to_thread(_fetch, acc)
                for acc in accounts
            ),
            return_exceptions=True,
        )


        records: list[dict] = []
        for acc, result in zip(accounts, results):
            if isinstance(result, BaseException):
                records.append(
                    {
                        "account_id": acc.id,
                        "kind": acc.kind,
                        "label": acc.label or acc.id,
                        "error": str(result),
                        "account": {},
                        "positions": [],
                        "orders": [],
                        "trades": [],
                    }
                )
            else:
                record = result
                if date_range != "today" and self._trade_history_repo is not None:
                    try:
                        record["trades"] = self._trade_history_repo.query_trades(
                            acc.id, date_range=date_range
                        )
                    except Exception as e:
                        _logger.warning("降级查询历史成交失败: %s", e)
                records.append(record)
        return {"accounts": records}


    # -------- K 线行情（模拟页行情区，直连天勤不走服务器） --------

    def _kline_auth_account(self) -> Optional[Account]:
        """K 线行情凭据来源：只需 TqAuth 行情权限。优先模拟账户，否则用任一启用账户的快期凭据。"""
        usable = [
            a for a in self.bootstrap.accounts
            if a.enabled and a.tq_account and a.tq_password
        ]
        for acc in usable:
            if acc.kind == "sim":
                return acc
        return usable[0] if usable else None

    def _on_kline_updated(self, data: dict) -> None:
        """K 线 watcher 推送到达（watcher 侧已按 ~1s 节流，每次带尾部两根）。"""
        self._broadcast("klines", data)

    async def klines_subscribe(self, params: dict) -> dict:
        """订阅 K 线行情：返回当前快照（首次订阅含全量序列）。

        品种 / 周期切换再次调用即可；重复调用同请求是幂等的。后续增量经
        klines 事件推送。行情凭据来自模拟账户配置，未配置时明确报错，
        由界面引导去「快速开始」补配置。
        """
        symbol = to_kline_symbol((params.get("symbol") or "").strip())
        if not symbol:
            raise ValueError("symbol 不能为空")
        duration = (params.get("duration") or DEFAULT_DURATION).strip()
        if duration not in DURATIONS:
            duration = DEFAULT_DURATION

        account = self._kline_auth_account()
        if account is None:
            raise ValueError("尚未配置模拟账户，请先在「快速开始」里保存账户")

        with self._kline_lock:
            watcher = self._kline_watcher
            if watcher is not None and watcher.fingerprint != (account.tq_account, account.tq_password):
                watcher.stop()
                watcher = None
                self._kline_watcher = None
            if watcher is None:
                watcher = KlineWatcher(
                    (account.tq_account, account.tq_password),
                    on_update=self._on_kline_updated,
                )
                self._kline_watcher = watcher
                watcher.start()
            watcher.set_request(symbol, duration)

        # get_snapshot 内部等首截面是阻塞调用，放线程池避免卡事件循环
        return await asyncio.to_thread(watcher.get_snapshot, 2.0)

    def _stop_kline_watcher_if_credentials_changed(self) -> None:
        """账户凭据变化后旧行情会话作废；下次 klines.subscribe 按新凭据重建。"""
        account = self._kline_auth_account()
        with self._kline_lock:
            if self._kline_watcher is None:
                return
            expected = (account.tq_account, account.tq_password) if account else None
            if expected is None or self._kline_watcher.fingerprint != expected:
                self._kline_watcher.stop()
                self._kline_watcher = None

    async def _on_accounts_changed(self) -> None:
        """配置或账户变更后的状态同步。引擎运行中不重建（下次启动生效）。"""
        # 账户可能被重建为新的 watcher 会话：旧的广播快照不再代表当前会话，
        # 不清掉的话新会话首份快照若与旧的一致会被去重挡掉，壳就收不到初始数据
        self._last_broadcast_records.clear()
        self._records_manager.sync_accounts(self.bootstrap.accounts)
        self._stop_kline_watcher_if_credentials_changed()
        self.event_bus.publish(ConfigChangedEvent())
        if any(e.is_running for e in self._engines.values()):
            self._log("配置已更新（下次启动生效）", LogLevel.WARNING)
        else:
            self.bootstrap.reset_engine()
            self._engines.clear()
            self._engine_tasks.clear()
            self._log("配置已保存", LogLevel.INFO)

    # -------- 连接测试与品种 --------

    async def test_tq_auth(self, params: dict) -> dict:
        account = params.get("account", "")
        password = params.get("password", "")
        if not account:
            raise ValueError("account 不能为空")
        if not password:
            account_id = params.get("account_id")
            existing = self.bootstrap.config_service.get_account(account_id) if account_id else None
            if not existing:
                existing = next((a for a in self.bootstrap.accounts if a.tq_account == account), None)
            if existing and existing.tq_password:
                password = existing.tq_password
        if not password:
            raise ValueError("密码不能为空")
        # TqApi 构造是阻塞网络调用，放线程池避免卡住 asyncio 事件循环
        await asyncio.to_thread(test_tq_auth_connection, account, password)
        return {"message": "连接成功，账户密码验证通过"}

    async def get_account_password(self, params: dict) -> dict:
        """获取指定账户的保存密码，供客户端在用户点击明文查看时受控读取。"""
        account_id = params.get("account_id")
        kind = params.get("kind")
        field = params.get("field", "tq_password")  # "tq_password" 或 "trade_password"
        if not account_id and not kind:
            raise ValueError("必须提供 account_id 或 kind")

        target = None
        if account_id:
            target = self.bootstrap.config_service.get_account(account_id)
        if not target and kind:
            target = next((a for a in self.bootstrap.accounts if a.kind == kind), None)

        if not target:
            return {"password": ""}

        val = getattr(target, field, "") if hasattr(target, field) else ""
        return {"password": val or ""}

    async def test_server(self, params: dict) -> dict:
        server_url = params.get("server_url") or self.bootstrap.config.server_url
        await check_server_health(server_url)
        return {"message": "连接成功"}

    async def fetch_symbols(self, params: dict) -> dict:
        """服务器品种列表，带本地每日缓存。

        当天已成功拉取过就直接回缓存（避免网络失败时只剩兜底品种）；跨天或
        force 时重新拉取并落盘。刷新失败时保留旧缓存，让界面仍有完整列表可用。
        """
        config_service = self.bootstrap.config_service
        today = beijing_now().date()
        cached, fresh = _cached_symbols(config_service.load_cache(_SYMBOLS_CACHE_KEY), today)
        force = bool(params.get("force"))

        if fresh and not force:
            return {
                "symbols": cached,
                "message": f"获取成功，共 {len(cached)} 个品种（本地缓存）",
            }

        server_url = self.bootstrap.config.server_url
        if not server_url:
            # 无服务器地址时仍可用旧缓存顶上，不把界面打回只剩兜底品种
            if cached:
                return {"symbols": cached, "message": f"使用本地缓存，共 {len(cached)} 个品种"}
            raise ValueError("未配置服务器地址")
        try:
            symbols = await fetch_server_symbols(
                server_url, token_service=self.bootstrap.token_service
            )
        except Exception as e:
            # 拉取失败：保留旧缓存并说明原因；完全没有缓存时才把错误抛给界面
            if cached:
                return {
                    "symbols": cached,
                    "message": f"刷新失败，使用本地缓存（{e}）",
                }
            raise
        if symbols:
            config_service.save_cache(_SYMBOLS_CACHE_KEY, symbols)
        return {"symbols": symbols, "message": f"获取成功，共 {len(symbols)} 个品种"}

    async def fetch_strategies(self, params: dict) -> dict:
        server_url = self.bootstrap.config.server_url
        if not server_url:
            raise ValueError("未配置服务器地址")
        strategies = await fetch_server_strategies(
            server_url, token_service=self.bootstrap.token_service
        )
        return {"strategies": strategies, "message": f"获取成功，共 {len(strategies)} 个策略"}

    # -------- Token --------

    async def token_status(self, params: dict) -> dict:
        """审批状态文案 + 该客户端的申请记录列表（供 UI 展示）。"""
        return await self._token_status_payload()

    async def request_token(self, params: dict) -> dict:
        await self._request_token_with_recovery(
            params.get("description") or "iTrader 智能交易系统"
        )
        # 立即盯一次审批，不等下个轮询周期
        self._token_check_now.set()
        return {"status": "已提交申请，等待服务器审核"}

    async def _request_token_with_recovery(self, description: str) -> dict:
        """申请 token；设备凭据被拒时先重新握手再重试一次。

        设备被管理员撤销后，本地旧密钥会被服务端拒绝（401 device_revoked）。
        这不是故障而是管理员的明确意图，用户预期是「这台机器重新握手」，
        所以这里静默自愈：重新登记拿新密钥，然后重试一次申请，全程不打扰
        用户，只在日志里留痕（便于事后追查「凭据什么时候被换过」）。

        只重试一次：若重新登记后仍被拒，说明问题不在可自愈范围内，
        必须把错误抛出去让用户看到，而不是无限循环。
        """
        from ..infrastructure.api.client import DeviceCredentialError

        try:
            return await self.bootstrap.token_service.request_token(description)
        except DeviceCredentialError as exc:
            if not exc.recoverable:
                # 密钥不匹配：本地数据有问题，清凭据重登记会掩盖真正的原因
                self._log(
                    f"设备凭据无效（{exc.code}），请检查本机配置或在服务器端确认设备状态",
                    LogLevel.ERROR,
                )
                raise
            self._log(
                f"设备凭据已失效（{exc.code}），正在重新登记本机设备…",
                LogLevel.WARNING,
            )

        if not await self.bootstrap.recover_device_credentials():
            raise RuntimeError(
                "本机设备凭据已被服务器撤销，重新登记失败。"
                "请让管理员在服务器「用户」页确认后重试。"
            )

        self._log("本机设备已重新登记，凭据已更新", LogLevel.SUCCESS)
        return await self.bootstrap.token_service.request_token(description)

    async def delete_token_request(self, params: dict) -> dict:
        """删除一条申请记录并回传刷新后的状态与记录列表。

        删掉的若是当前生效记录，服务器会立即判定本地 token 失效；这里顺手
        校验一次并清掉本地凭据，避免自动交易预检仍显示「已领取」。
        """
        token_id = (params.get("token_id") or "").strip()
        if not token_id:
            raise ValueError("缺少 token_id")
        if not self.bootstrap.config.server_url:
            raise ValueError("未配置服务器地址")
        token_service = self.bootstrap.token_service
        await token_service.delete_token_request(token_id)

        store = token_service.token_store
        store.delete_cached_token(token_id)
        if store.load_token_id() == token_id:
            # 删掉的正是当前生效记录：本地凭据已无对应记录，直接作废
            store.delete_token()
            self._token_validated = False
            self._log("当前使用的 Token 记录已被删除，本地凭据已作废", LogLevel.WARNING)
        elif store.have_token():
            try:
                valid = await token_service.validate_token(store.load_token())
            except Exception:
                # 网络异常不代表 token 失效，保留本地值，交给下次启动校验
                valid = True
            if not valid:
                store.delete_token()
                self._token_validated = False
                self._log("本地 token 已失效（对应申请记录已删除）", LogLevel.WARNING)

        payload = await self._token_status_payload()
        self._broadcast("token_status", payload)
        return payload

    # -------- 引擎 --------

    def _log(self, message: str, level: LogLevel = LogLevel.INFO) -> None:
        self.event_bus.publish(LogEvent(message=message, level=level))

    def _start_progress_stages(self, target_accounts: Optional[list[Account]] = None) -> list[str]:
        """本次启动实际会经过的阶段。没有可握手的凭据时跳过 tqsdk，
        否则该阶段的权重会白白占掉一段进度、让进度条冲到一半后停住。"""
        enabled = target_accounts if target_accounts is not None else [a for a in self.bootstrap.accounts if a.enabled]
        stages = ["server", "accounts"]
        if any(a.tq_account and a.tq_password for a in enabled):
            stages.append("tqsdk")
        stages.append("engines")
        return stages

    def _begin_start_progress(self, target_accounts: Optional[list[Account]] = None) -> None:
        """按本次实际阶段算出各阶段在总进度里的区间（0-100）。

        用跨阶段总进度而不是阶段内的 step/total：单账户时 step/total 只会在
        0/1 与 1/1 之间跳两次，进度条几乎看不到。权重按经验耗时分配，
        让可能耗时数十秒的天勤握手占据主要一段。
        """
        stages = self._start_progress_stages(target_accounts)
        total_weight = sum(_START_STAGE_WEIGHTS[s] for s in stages)
        bounds: dict[str, tuple[float, float]] = {}
        acc = 0.0
        for stage in stages:
            span = _START_STAGE_WEIGHTS[stage] / total_weight * 100
            bounds[stage] = (acc, acc + span)
            acc += span
        self._start_progress_bounds = bounds
        self._start_creep.reset()

    def _emit_start_creep(self, pct: int) -> None:
        """空档期由爬行推高百分比：阶段与文案沿用最近一次真实进度。"""
        self._broadcast(
            "engine_start_progress",
            {"stage": self._start_progress_stage, "text": self._start_progress_text, "pct": pct},
        )

    def _start_progress(self, stage: str, text: str, done: int = 0, total: int = 0) -> None:
        """广播启动进度。engine.start 是单次 RPC 调用，过程中壳拿不到任何状态，
        只能靠事件推送。

        pct 是折算到整次启动的百分比，-1 表示该阶段没有可展示的进度
        （如停止，没有细分阶段），此时壳只显示文案不画进度条。

        阶段内的真实进度只会在「一项做完」时跳一格；天勤握手这类一项就要
        几十秒的阶段，两次跳变之间界面会停住不动。因此把下一个真实节点
        作为上限交给爬行逻辑，让百分比在空档期按 1%/秒 缓慢推进。
        """
        self._start_progress_stage = stage
        self._start_progress_text = text
        bounds = self._start_progress_bounds.get(stage)
        if bounds is None:
            self._start_creep.stop()
            self._broadcast(
                "engine_start_progress", {"stage": stage, "text": text, "pct": -1}
            )
            return
        start, end = bounds
        ratio = (done / total) if total > 0 else 0.0
        ratio = max(0.0, min(1.0, ratio))
        # 下限 1%：阶段刚开始时 ratio 为 0，若如实报 0 则进度条宽度为 0，
        # 在界面上完全看不见——用户会以为压根没开始
        real = max(1, int(round(start + (end - start) * ratio)))
        # 下一个真实节点：再做一项（done+1）；已做满时就是阶段终点
        next_ratio = min(1.0, ((done + 1) / total) if total > 0 else 1.0)
        ceiling = max(real, int(round(start + (end - start) * next_ratio)))
        pct = self._start_creep.report(real, ceiling)
        self._broadcast(
            "engine_start_progress", {"stage": stage, "text": text, "pct": pct}
        )

    def _enabled_account_ids(self) -> list[str]:
        return [a.id for a in self.bootstrap.accounts if a.enabled]

    def set_auto_trade(self, params: dict) -> dict:
        value = bool(params.get("value"))
        for engine in self._engines.values():
            engine.set_auto_trade(value)
        self._auto_trade = value
        return {}

    async def engine_start(self, params: dict) -> dict:
        """开启自动交易：先做启动前预检，任一检查不过则拒绝启动并返回问题列表。

        支持按 kind 分别开启（params.get("kind") 为 "sim" 或 "live"），不传则全部开启。

        预检项：
        - 服务器连通（/api/health）；
        - 已启用账户非空，且每个账户的品种、策略、实盘资金账号等关键字段已填；
        - 本地 API token 已领取（否则 SSE 信号流会被服务器 401 拒绝）；
        - 每个启用账户的快期权限账户能完成 TqApi 握手（含账户权限校验）。

        预检全过后才置 auto_trade=True 并启动引擎；启动阶段若仍有账户失败，
        同样回滚并抛出问题列表。
        """
        kind = params.get("kind")
        if kind and kind not in ("sim", "live"):
            raise ValueError(f"未知账户类型: {kind}")
        kind = kind or None

        target_accounts = [
            a for a in self.bootstrap.accounts
            if a.enabled and (kind is None or a.kind == kind)
        ]

        # 先算出本次会经过哪些阶段，后续各阶段据此折算成整次启动的百分比
        self._begin_start_progress(target_accounts)
        try:
            issues = await self._preflight_start_checks(target_accounts, kind=kind)
            if issues:
                # 拼成多行文案便于日志；结构化 issues 经异常 type 字段回传 UI
                raise EngineStartBlockedError(issues)

            target_ids = [a.id for a in target_accounts]
            # 预检通过后启动；启动期失败也按问题列表抛出，由本方法回滚
            try:
                self.set_auto_trade({"value": True})
                if inspect.signature(self._start_engines).parameters:
                    await self._start_engines(target_ids)
                else:
                    await self._start_engines()
            except EngineStartBlockedError:
                if inspect.signature(self.stop_engines).parameters:
                    await self.stop_engines(target_ids)
                else:
                    await self.stop_engines()
                if not any(e.is_running for e in self._engines.values()):
                    self.set_auto_trade({"value": False})
                raise
            except Exception as e:
                # 启动期非预期异常：同样回滚，避免半启动状态
                if inspect.signature(self.stop_engines).parameters:
                    await self.stop_engines(target_ids)
                else:
                    await self.stop_engines()
                if not any(e.is_running for e in self._engines.values()):
                    self.set_auto_trade({"value": False})
                raise EngineStartBlockedError([f"启动过程发生未预期错误: {e}"]) from e
            return self.engine_status()
        finally:
            # 本次启动已结束：停掉空档期爬行，否则它会继续用最后一条阶段文案
            # 往后推百分比，界面看到的是一个已经结束却还在动的进度条
            self._start_creep.stop()

    async def _preflight_start_checks(
        self, target_accounts: Optional[list[Account]] = None, kind: Optional[str] = None
    ) -> list[str]:
        """启动前预检，返回人类可读的问题列表（空列表 = 通过）。

        单个账户的 TqApi 握手是阻塞网络调用，放线程池并发执行；任一账户
        失败记一条问题，不阻断其余账户的检查（让用户一次看到全部问题）。

        各检查项按执行顺序广播 engine_start_progress：天勤握手可能耗时数十秒，
        壳若只显示「检查中」用户无从判断是卡住了还是在跑。
        """
        issues: list[str] = []
        config = self.bootstrap.config

        # 1) 服务器连通
        self._start_progress("server", "检查服务器连通…")
        try:
            await check_server_health(config.server_url)
        except Exception as e:
            issues.append(f"服务器未连接: {e}")
        self._start_progress("server", "检查服务器连通…", 1, 1)

        # 2) 已启用账户与关键字段
        self._start_progress("accounts", "检查账户配置…")
        enabled_accounts = (
            target_accounts
            if target_accounts is not None
            else [a for a in self.bootstrap.accounts if a.enabled]
        )
        if not enabled_accounts:
            if kind:
                label = "模拟" if kind == "sim" else "实盘"
                issues.append(f"没有已启用或已配置的{label}账户，请先在{label}交易页配置并启用账户")
            else:
                issues.append("没有已启用的账户，请先在模拟/实盘页启用至少一个账户")
        for acc in enabled_accounts:
            label = acc.label or acc.id
            if not acc.tq_account:
                issues.append(f"账户「{label}」未配置快期账号")
            if not acc.tq_password:
                issues.append(f"账户「{label}」未配置快期密码")
            if not acc.symbols:
                issues.append(f"账户「{label}」未选择交易品种")
            # 策略决定订阅哪一路信号，未选时服务器会按默认策略推送，与用户预期不一致
            if not acc.strategy:
                issues.append(f"账户「{label}」未选择交易策略")
            if acc.kind == "live":
                if not acc.broker:
                    issues.append(f"实盘账户「{label}」未选择期货公司")
                if not acc.trade_account:
                    issues.append(f"实盘账户「{label}」未填写资金账号")
                if not acc.trade_password:
                    issues.append(f"实盘账户「{label}」未填写交易密码")
                    issues.append(f"实盘账户「{label}」未填写交易密码")

        # 3) 本地 API token（SSE 信号流需要）
        token_service = self.bootstrap.token_service
        if not token_service.token_store.have_token():
            issues.append("本地 API token 未领取，请在 Token 管理页申请并等待服务器审批")
        self._start_progress("accounts", "检查账户配置…", 1, 1)

        # 4) 天勤账户握手（字段齐全才试，避免重复报密码错误）
        to_probe = [
            acc for acc in enabled_accounts
            if acc.tq_account and acc.tq_password
        ]
        if to_probe:
            # 并发执行，但不能用 gather 一把等：单个账户握手可能数十秒，
            # 逐条广播完成数才能让界面上的计数真的在动
            tasks = {
                asyncio.create_task(
                    asyncio.to_thread(
                        test_account_session,
                        acc,
                        (acc.tq_account, acc.tq_password),
                    )
                ): acc
                for acc in to_probe
            }
            total = len(tasks)

            # 单账户时不显示「0/1」——看上去像没动；多账户才逐个头
            def probe_text(n: int) -> str:
                return "测试天勤连接…" if total <= 1 else f"测试天勤连接 {n}/{total}…"

            self._start_progress("tqsdk", probe_text(0), 0, total)
            done = 0
            pending = set(tasks)
            while pending:
                finished, pending = await asyncio.wait(
                    pending, return_when=asyncio.FIRST_COMPLETED
                )
                for task in finished:
                    acc = tasks[task]
                    exc = task.exception()
                    if exc is not None:
                        label = acc.label or acc.id
                        issues.append(f"账户「{label}」天勤连接失败: {exc}")
                    done += 1
                    self._start_progress("tqsdk", probe_text(done), done, total)

        return issues

    async def engine_stop(self, params: dict) -> dict:
        # 停止要等每个引擎退出（单账户最多 5 秒），同样给个阶段提示。
        # 文案不带「自动交易」前缀：壳展示时会加上「自动交易：」。
        # pct 恒为 -1（停止没有细分阶段），壳此时只显示文案不画进度条
        kind = params.get("kind")
        if kind and kind not in ("sim", "live"):
            raise ValueError(f"未知账户类型: {kind}")
        kind = kind or None

        if kind:
            label = "模拟" if kind == "sim" else "实盘"
            self._start_progress("stop", f"正在停止{label}自动交易…")
            target_ids = [a.id for a in self.bootstrap.accounts if a.kind == kind]
            if inspect.signature(self.stop_engines).parameters:
                await self.stop_engines(target_ids)
            else:
                await self.stop_engines()
            if not any(e.is_running for e in self._engines.values()):
                self.set_auto_trade({"value": False})
        else:
            self._start_progress("stop", "正在停止…")
            self.set_auto_trade({"value": False})
            await self.stop_engines()
        return self.engine_status()

    async def _start_engines(self, target_account_ids: Optional[list[str]] = None) -> None:
        """启动指定或全部已启用账户的引擎。

        预检已过，但 build_engine 仍可能在 tqsdk 会话构造阶段失败（预检握手
        与正式会话是两次独立连接，偶发网络问题仍可能在此冒出）。任一账户
        失败视为启动不完整，抛 EngineStartBlockedError 让 engine_start 回滚。
        """
        started_ids: list[str] = []
        failures: list[str] = []
        # 与预检一致用 label 展示（无 label 时回落到 id），避免弹窗里
        # 同一账户在两条问题中出现两种称呼
        labels = {a.id: (a.label or a.id) for a in self.bootstrap.accounts}
        candidate_ids = (
            target_account_ids
            if target_account_ids is not None
            else self._enabled_account_ids()
        )
        pending = [
            account_id
            for account_id in candidate_ids
            if not (account_id in self._engines and self._engines[account_id].is_running)
        ]
        total = len(pending)
        for done, account_id in enumerate(pending):
            # 首个账户的 build_engine 会一次性构造所有账户的 TqApi（执行器是共享的），
            # 所以这里会停在起始位置一段时间——文案用「启动交易会话」而非「账户已启动」。
            # 单账户时不显示计数（「0/1」看着像没动），多账户才逐个头。
            text = "启动交易会话…" if total <= 1 else f"启动交易会话 {done}/{total}…"
            self._start_progress("engines", text, done, total)
            try:
                engine = await self.bootstrap.build_engine(account_id)
                engine.set_auto_trade(self._auto_trade)
                self._engines[account_id] = engine
                self._engine_tasks[account_id] = asyncio.create_task(engine.start())
                started_ids.append(account_id)
            except Exception as e:
                failures.append(f"账户「{labels.get(account_id, account_id)}」启动失败: {e}")
        if total:
            # 收尾推到阶段终点，避免进度条停在 100% 之前一点点
            text = "启动交易会话…" if total <= 1 else f"启动交易会话 {total}/{total}…"
            self._start_progress("engines", text, total, total)
        if failures:
            # 已启动的引擎交由 engine_stop 回滚，这里只汇总问题抛出
            raise EngineStartBlockedError(failures)
        if started_ids:
            self._log("自动交易已开启", LogLevel.SUCCESS)

    async def stop_engines(self, target_account_ids: Optional[list[str]] = None) -> None:
        """停止指定或全部账户引擎。执行器由 shutdown 统一关闭。"""
        stopped = False
        candidates = [
            acc_id
            for acc_id in (
                target_account_ids
                if target_account_ids is not None
                else list(self._engines.keys())
            )
            if acc_id in self._engines
        ]
        for account_id in candidates:
            engine = self._engines.get(account_id)
            if engine is None:
                continue
            try:
                await engine.stop()
                task = self._engine_tasks.get(account_id)
                if task is not None and not task.done():
                    try:
                        await asyncio.wait_for(task, timeout=5)
                    except Exception:
                        pass
                stopped = True
            except Exception as e:
                self._log(f"停止账户 {account_id} 失败: {e}", LogLevel.ERROR)
            finally:
                self._engines.pop(account_id, None)
                self._engine_tasks.pop(account_id, None)
                # 引擎、流客户端、执行器会话一起丢弃：只关会话不清引擎缓存，
                # 下次启动会命中旧引擎跳过 ensure_session，调仓时报「未知账户」
                self.bootstrap.drop_engine(account_id)
        if stopped:
            if not self._engines:
                self._log("自动交易已停止", LogLevel.INFO)
            else:
                self._log("已停止指定账户的自动交易", LogLevel.INFO)

    # -------- 自动更新 --------

    async def update_check(self, params: dict) -> dict:
        silent = bool(params.get("silent"))
        try:
            release = await fetch_latest_release()
        except GitHubRateLimitedError as e:
            # GitHub 匿名额度用尽：给出明确提示和下载页地址，让用户自行下载安装，
            # 或等额度恢复后再点版本胶囊重试。静默检查不上报，避免限流期间反复打扰。
            if silent:
                return {"status": "error", "message": str(e)}
            return {
                "status": "rate_limited",
                "message": _rate_limit_message(e.reset_at),
                "download_url": RELEASE_PAGE_URL,
                "reset_at": e.reset_at,
            }
        except Exception as e:
            if not silent:
                raise RuntimeError(f"检查更新失败: {e}") from e
            return {"status": "error", "message": str(e)}
        if release is None:
            if not silent:
                raise RuntimeError("未找到可用的更新包")
            return {"status": "none", "message": "未找到可用的更新包"}
        if not is_newer(release.version, __version__):
            return {"status": "latest", "message": f"已是最新版本（{__version__}）"}
        # 静默检查尊重「跳过此版本」；手动检查不受影响
        if silent and release.version == self.bootstrap.config.skipped_version:
            return {"status": "skipped", "message": f"已跳过版本 {release.version}"}
        self._release = release
        # has_patch 恒为 false：外置后全量包只有 ~5M，差量更新已移除。
        # 字段保留是为了兼容旧壳的解析（它读 has_patch 决定文案）。
        return {
            "status": "available",
            "message": f"发现新版本 {release.version}",
            "version": release.version,
            "has_patch": False,
        }

    async def update_download(self, params: dict) -> dict:
        release = self._release
        if release is None:
            raise ValueError("请先检查更新")
        if self._update_task is not None and not self._update_task.done():
            raise RuntimeError("已有下载任务进行中")
        self._update_task = asyncio.create_task(self._download_update(release.full_url))
        return {"status": "downloading"}

    def _emit_update_progress(self, pct: int) -> None:
        """更新进度只有一条广播路径：真实进度与空档期爬行都从这里出去，
        保证数字单调且不会因两条路径各自判重而重复推送。"""
        if pct == self._update_last_pct:
            return
        self._update_last_pct = pct
        self._broadcast(
            "update_progress",
            {"pct": pct, "received": self._update_bytes["received"], "total": self._update_bytes["total"]},
        )

    async def _download_update(self, url: str) -> None:
        stage_dir = self.workdir / "data" / "update"
        # 爬行推高数字时没有新的 received/total 可报，沿用最近一次真实值
        self._update_last_pct = -1
        self._update_bytes = {"received": 0, "total": 0}
        self._update_creep.reset()

        def report(pct: Optional[int], ceiling: int, received: int, total: int) -> None:
            """上报一次进度：pct=None 表示只有上限（拿不到细粒度进度）。"""
            self._update_bytes["received"], self._update_bytes["total"] = received, total
            self._emit_update_progress(self._update_creep.report(pct, ceiling))

        try:
            # 本地目录源（复制整个 .app）与网络下载前无法预知字节数：先让爬行
            # 跑起来，否则这段等待里胶囊数字完全不动。上限压在下载体份额内，
            # 真实字节进度到来时随时盖掉它（只进不退）
            report(None, _UPDATE_DOWNLOAD_SPAN, 0, 0)

            def progress(received: int, total: int):
                if total <= 0:
                    # 总大小未知（如服务器未给 content-length）：没有真实进度可折算，
                    # 保持爬行，数字仍会缓慢推进
                    return
                pct = min(_UPDATE_DOWNLOAD_SPAN, int(received * _UPDATE_DOWNLOAD_SPAN / total))
                report(pct, _UPDATE_DOWNLOAD_SPAN, received, total)

            archive_path = await download_release(url, stage_dir, progress_cb=progress)
            # 下载完还有解压/复制安装物这一步，同样没有细粒度进度：把上限放开
            # 到 99 交给爬行填满，用户看到的是「还在装」而不是停在 85%
            report(None, _PROGRESS_CREEP_MAX, self._update_bytes["received"], self._update_bytes["total"])
            self._staged_item = await asyncio.to_thread(extract_update, archive_path, stage_dir)
        except asyncio.CancelledError:
            self._clear_stage_dir()
            self._broadcast("update_cancelled", {})
            raise
        except Exception as e:
            self._clear_stage_dir()
            self._broadcast("update_failed", {"message": f"下载更新失败: {e}"})
            return
        finally:
            self._update_creep.stop()
        self._broadcast(
            "update_ready",
            {
                # 只剩全量更新；mode 字段保留兼容旧壳
                "kind": "完整更新包",
                "mode": "full",
            },
        )

    def update_cancel(self, params: dict) -> dict:
        if self._update_task is not None:
            self._update_task.cancel()
        return {}

    async def update_apply(self, params: dict) -> dict:
        """先停引擎释放连接，再替换安装物并启动新进程，最后退出后端。"""
        if self._staged_item is None:
            raise ValueError("没有已下载的更新包")
        await self.stop_engines()
        await self.bootstrap.shutdown()
        try:
            apply_update_and_restart(self._staged_item)
        except Exception as e:
            raise RuntimeError(f"安装更新失败: {e}") from e
        self._broadcast("backend_stopping", {"reason": "update"})
        self.exit_requested.set()
        return {}

    def _clear_stage_dir(self):
        # 暂存目录只存可重新下载的更新包，清理失败仅占磁盘，不影响功能
        shutil.rmtree(self.workdir / "data" / "update", ignore_errors=True)
        self._staged_item = None

    # -------- 退出 --------

    async def quit(self, params: dict) -> dict:
        await self.shutdown()
        self._broadcast("backend_stopping", {"reason": "quit"})
        self.exit_requested.set()
        return {}

    # -------- 事件桥 --------

    def attach_broadcast(self, fn) -> None:
        """注入广播函数 fn(event_name: str, data: dict)。"""
        self._broadcast_fn = fn

    def _broadcast(self, event_name: str, data: dict) -> None:
        if self._broadcast_fn is None:
            return
        if self._loop is not None and not self._loop.is_closed():
            try:
                if asyncio.get_running_loop() is self._loop:
                    self._broadcast_fn(event_name, data)
                    return
            except RuntimeError:
                pass
            self._loop.call_soon_threadsafe(self._broadcast_fn, event_name, data)
        else:
            self._broadcast_fn(event_name, data)

    def _on_records_updated(self, account_id: str, kind: str, record: dict) -> None:
        """常驻 Watcher 监听到快期柜台推送并生成新快照时，向客户端广播更新。"""
        # 完全相同的快照不重复广播：常驻监听在资金/持仓每次跳动时都会生成快照，
        # 其中大量快照内容与上一次一致（watcher 已比较过，这里是汇聚点的兜底）
        key = f"{kind}:{account_id}"
        if self._last_broadcast_records.get(key) == record:
            return
        self._last_broadcast_records[key] = record
        self._broadcast("trading_records_updated", {
            "kind": kind,
            "account_id": account_id,
            "record": record,
        })

    def _subscribe_events(self) -> None:
        self.event_bus.subscribe(LogEvent, self._on_event(LogEvent, "log"))
        self.event_bus.subscribe(LogEvent, self._persist_log)
        self.event_bus.subscribe(StatusChangedEvent, self._on_event(StatusChangedEvent, "status"))
        self.event_bus.subscribe(TradingStartedEvent, self._on_event(TradingStartedEvent, "trading_started"))
        self.event_bus.subscribe(TradingStoppedEvent, self._on_event(TradingStoppedEvent, "trading_stopped"))
        self.event_bus.subscribe(SignalReceivedEvent, self._on_event(SignalReceivedEvent, "signal_received"))
        self.event_bus.subscribe(TradeExecutedEvent, self._on_event(TradeExecutedEvent, "trade_executed"))
        self.event_bus.subscribe(TradeFailedEvent, self._on_event(TradeFailedEvent, "trade_failed"))
        self.event_bus.subscribe(ConfigChangedEvent, self._on_event(ConfigChangedEvent, "config_changed"))

    def _persist_log(self, event: LogEvent) -> None:
        """业务日志同时落盘：界面那 500 行重启即失，事后排查只能靠文件。"""
        logging.getLogger("event").log(
            _LOG_LEVELS.get(event.level, logging.INFO), "%s", event.message
        )

    def _on_event(self, event_type: type, name: str):
        def handler(event) -> None:
            data = _dataclass_dict(event) if event.__dataclass_fields__ else {}
            if isinstance(event, SignalReceivedEvent):
                data = {"signal": _dataclass_dict(event.signal)}
            self._broadcast(name, data)
        return handler


# RPC 方法注册表：method 名 → 协程（params dict 为唯一入参）。
# 纯同步方法在此包成协程，rpc 层无需区分。
def build_routes(service: BackendService) -> dict:
    async def accounts_list(params: dict) -> dict:
        return {"accounts": service.accounts_list()}

    async def engine_status(params: dict) -> dict:
        return service.engine_status()

    async def set_auto_trade(params: dict) -> dict:
        return service.set_auto_trade(params)

    async def update_cancel(params: dict) -> dict:
        return service.update_cancel(params)

    return {
        "app.status": service.app_status,
        "config.save": service.save_config,
        "accounts.list": accounts_list,
        "accounts.save": service.save_account,
        "accounts.delete": service.delete_account,
        "accounts.get_password": service.get_account_password,
        "accounts.test_tq_auth": service.test_tq_auth,
        "server.test": service.test_server,
        "symbols.fetch": service.fetch_symbols,
        "strategies.fetch": service.fetch_strategies,
        "tokens.status": service.token_status,
        "tokens.request": service.request_token,
        "tokens.delete": service.delete_token_request,
        "tokens.switch": service.switch_token,
        "engine.start": service.engine_start,
        "engine.stop": service.engine_stop,
        "engine.set_auto_trade": set_auto_trade,
        "engine.status": engine_status,
        "trading.records": service.trading_records,
        "klines.subscribe": service.klines_subscribe,
        "position.state.get": service.position_state_get,
        "position.state.reset": service.position_state_reset,
        "update.check": service.update_check,
        "update.download": service.update_download,
        "update.cancel": update_cancel,
        "update.apply": service.update_apply,
        "app.quit": service.quit,
    }
