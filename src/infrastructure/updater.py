"""自动更新基础设施（本地目录优先，回退 GitHub Releases）。

主源是本仓库的 GitHub Releases（CI 在 push main 时以 src/__init__.py 的
__version__ 打 tag 并发布）：

- X-iTrader-Client-{version}-Mac.dmg      全量包（内含 X-iTrader-Client.app，拖拽安装）
- X-iTrader-Client-{version}-Windows.zip  全量包（内含程序目录，根级 X-iTrader.exe 壳
                                          + 启动器 cmd + bootstrap/ + backend/code/ 源码；
                                          运行时与依赖在包外）

运行时与依赖都不在包内：Python 运行时与依赖由壳在首次启动时按需装到标准共享位置
（见 specs/build_backend.py 与壳的 RuntimeEnvironment）；Windows 的 .NET / Windows
App SDK 运行时由包根的 PowerShell 引导器（bootstrap/）检测系统已有则复用、缺则
提权安装。因此全量更新只替换 .app 或程序目录，运行时与依赖天然不变。
全量更新后 Windows 拉起 bootstrap 引导器（已就绪则瞬时透传、直接启动壳），而非裸 exe，
以覆盖「从自包含旧版升级、系统尚无运行时」的场景。

本地源是同名安装包所在的目录（默认 DEFAULT_LOCAL_SOURCE，可用
ITRADER_UPDATE_SOURCE 覆盖）。检查更新时先看本地目录，命中就直接返回、不查 GitHub；
本地没有才回退 GitHub Releases。显式指定 source 时只查该源。
这样本地验证时检查更新是瞬时的，不会被 GitHub 接口的慢响应或匿名限流拖住。

macOS 的本地源只认 build.sh 直接产出的 X-iTrader-Client.app 目录（版本取自其
Info.plist），**不扫 dmg**：dmg 是分发物，目录里留着的历史 dmg 会遮住刚打包的
新版本，导致检查更新误报「已是最新」。Windows 本地源仍为 zip。

全量包两种格式都可解：macOS 用 dmg（hdiutil 挂载后复制 .app），Windows 用 zip。
替换采用 rename→move→Popen→退出 模式：旧安装物整体改名让位，新安装物移入原位置，
启动新进程后旧进程退出；新进程启动时调用 cleanup_stale_backups() 清理 .old-* 残留。
开发态（未打包）仅允许全量替换上级目录已安装的 .app。
"""

import asyncio
import os
import plistlib
import re
import shlex
import shutil
import stat
import subprocess
import sys
import zipfile
from dataclasses import dataclass
from pathlib import Path

import httpx

from .paths import is_packaged

GITHUB_REPO = "Gene-Xia-Jining/X-iTrader-Client"
RELEASES_API_URL = f"https://api.github.com/repos/{GITHUB_REPO}/releases/latest"
RELEASE_PAGE_URL = f"https://github.com/{GITHUB_REPO}/releases/latest"

# 默认本地更新源目录（与服务端一致）：
# 非空时优先扫描该目录，命中更新包就不再查 GitHub；置空字符串可关闭默认本地源。
DEFAULT_LOCAL_SOURCE = "/Users/xiajining/Desktop/Dev/X-iTrader"

# 当前平台全量包的 asset 名关键字与扩展名
# （CI 产物 X-iTrader-Client-{version}-Mac.dmg / -Windows.zip）。
# 匹配前 asset 名已转小写，故 macOS 关键字为 "mac"（对应 -Mac.dmg）。
# 扩展名参与匹配，避免把 .zip 全量包误判为其他类型。
_FULL_ASSET_KEYWORDS = {"darwin": ("mac", ".dmg"), "win32": ("windows", ".zip")}

# Windows 全量包根级的壳可执行文件名：程序目录（安装根）即它的父目录。
# 后端在 backend\ 下（含 code/ 子树），不再与壳同级。
_WIN_SHELL_EXE = "X-iTrader.exe"
# 全框架依赖后，全量更新重启走 PowerShell 引导器（检测 .NET/WASDK，缺则装，再拉壳），
# 而非直接拉 exe——保证从自包含旧版升级上来、系统尚无运行时时也能启动。
# 用 ASCII 相对路径 bootstrap\bootstrap.ps1（引导器靠 $PSScriptRoot 定位包根），
# 不使用中文名的启动器 cmd，避开 cmd 代码页下中文文件名乱码的风险。
_WIN_SHELL_BOOTSTRAP = r"bootstrap\bootstrap.ps1"

# macOS 本地打包产物目录：build.sh 直接产出的 .app 可当全量包用
_APP_SUFFIX = ".app"


@dataclass
class ReleaseInfo:
    version: str
    notes: str
    full_url: str


class GitHubRateLimitedError(RuntimeError):
    """GitHub 匿名 API 额度用尽（HTTP 403 且 x-ratelimit-remaining 为 0）。

    携带限流重置的 Unix 时间戳，供界面显示大约何时恢复；下载页不消耗 API
    额度，限流时仍可打开手动下载。
    """

    def __init__(self, reset_at: int = 0):
        self.reset_at = reset_at
        super().__init__("GitHub API 匿名请求额度已用尽")


def _is_rate_limited(resp: httpx.Response) -> bool:
    """判断是否为 GitHub 匿名限流：403 且剩余额度为 0。"""
    if resp.status_code != 403:
        return False
    try:
        return int(resp.headers.get("x-ratelimit-remaining", "1")) == 0
    except (TypeError, ValueError):
        return False


def is_frozen() -> bool:
    """打包态判定的兼容别名（见 paths.is_packaged）。

    名字沿用旧称，但后端已不是 PyInstaller frozen 进程——sys.frozen 恒为
    False，判定改为读打包入口设置的环境标记。
    """
    return is_packaged()


def parse_version(text: str) -> tuple[int, ...] | None:
    """把 "0.0.2" / "v0.1" 解析成可比较的整数元组，非法格式返回 None。"""
    text = (text or "").strip().lstrip("vV")
    if not text:
        return None
    try:
        return tuple(int(part) for part in text.split("."))
    except ValueError:
        return None


def is_newer(remote: str, current: str) -> bool:
    """remote 版本是否严格高于 current；任一版本无法解析时视为不是新版本。"""
    remote_v = parse_version(remote)
    current_v = parse_version(current)
    if remote_v is None or current_v is None:
        return False
    return remote_v > current_v


def _select_assets(assets: list[dict]) -> str:
    """从 Release assets 中选出当前平台全量包的下载地址。

    全量包按 (关键字, 扩展名) 匹配（macOS=dmg / Windows=zip）。
    """
    keyword, ext = _FULL_ASSET_KEYWORDS.get(sys.platform, ("", ""))
    for asset in assets:
        name = str(asset.get("name", "")).lower()
        url = str(asset.get("browser_download_url", ""))
        if not name or not url or not (name.endswith(".zip") or name.endswith(".dmg")):
            continue
        if keyword and ext and name.endswith(ext) and keyword in name:
            return url
    return ""


def is_local_source(source: str) -> bool:
    """判断更新源是否为本地目录路径。"""
    s = (source or "").strip()
    if not s:
        return False
    if s.startswith("~") or s.startswith(("/", "./", "../", ".\\", "..\\")) or "\\" in s:
        return True
    try:
        p = Path(s).expanduser()
        if p.is_dir() or p.exists():
            return True
    except Exception:
        pass
    if "/" not in s:
        return True
    parts = s.split("/")
    if len(parts) != 2 or not all(p for p in parts):
        return True
    return False


def _app_bundle_version(app: Path) -> str:
    """读取 .app 的 CFBundleShortVersionString；读不到返回空串（视为不可用版本）。"""
    try:
        with (app / "Contents" / "Info.plist").open("rb") as f:
            data = plistlib.load(f)
    except (OSError, plistlib.InvalidFileException, ValueError):
        return ""
    return str(data.get("CFBundleShortVersionString") or "").strip()


def find_latest_in_folder(folder: Path) -> ReleaseInfo | None:
    """从本地目录中扫描最新的客户端更新包。

    全量包：macOS 只认 build.sh 直接产出的 .app 目录（版本取自其 Info.plist），
    不扫 dmg——目录里的历史 dmg 会遮住刚打包的新版本；Windows 匹配 .zip。
    """
    if not folder.exists() or not folder.is_dir():
        return None

    if sys.platform == "darwin":
        # 不扫 dmg：本地验证走 .app，dmg 只用于分发，混进来会让版本判断失真
        pattern_full = None
        pattern_app = re.compile(r"x-itrader-client.*\.app$", re.IGNORECASE)
    else:
        pattern_full = re.compile(
            r"x-itrader-client[_-]v?(\d+(?:\.\d+)+).*(?:windows)?.*\.zip$", re.IGNORECASE
        )
        pattern_app = None

    versions: dict[tuple[int, ...], tuple[str, Path | None]] = {}

    for item in folder.iterdir():
        # .app 目录是 macOS 上唯一的本地全量包形态
        is_app = (
            pattern_app is not None
            and item.is_dir()
            and item.suffix.lower() == _APP_SUFFIX
            and pattern_app.search(item.name or "")
        )
        if not item.is_file() and not is_app:
            continue

        if is_app:
            # 打包产物名固定为 X-iTrader-Client.app，版本只能取自 bundle 自身
            ver_str = _app_bundle_version(item)
        elif pattern_full is not None:
            m_full = pattern_full.search(item.name)
            if not m_full:
                continue
            ver_str = m_full.group(1)
        else:
            continue
        parsed = parse_version(ver_str)
        if parsed is not None:
            versions[parsed] = (ver_str, item)

    if not versions:
        return None

    best_ver, best_full = versions[sorted(versions.keys(), reverse=True)[0]]
    return ReleaseInfo(
        version=best_ver,
        notes=f"本地安装包: {best_full.name}",
        full_url=str(best_full.resolve()),
    )


async def _fetch_github_release(
    repo: str, timeout: float = 10.0, transport=None
) -> ReleaseInfo | None:
    """查询 GitHub 最新 Release；无可用全量包时返回 None，网络错误直接抛出。"""
    api_url = f"https://api.github.com/repos/{repo}/releases/latest"
    async with httpx.AsyncClient(
        timeout=timeout, follow_redirects=True, transport=transport
    ) as client:
        resp = await client.get(
            api_url, headers={"Accept": "application/vnd.github+json"}
        )
        if _is_rate_limited(resp):
            try:
                reset_at = int(resp.headers.get("x-ratelimit-reset", "0"))
            except (TypeError, ValueError):
                reset_at = 0
            raise GitHubRateLimitedError(reset_at)
        resp.raise_for_status()
        data = resp.json()

    version = str(data.get("tag_name", "")).strip()
    if not version:
        return None
    full_url = _select_assets(data.get("assets", []))
    if not full_url:
        return None
    return ReleaseInfo(
        version=version,
        notes=str(data.get("body") or ""),
        full_url=full_url,
    )


async def fetch_latest_release(
    source: str = "", timeout: float = 10.0, transport=None
) -> ReleaseInfo | None:
    """查询最新 Release（本地目录优先，本地没有才查 GitHub Releases）。

    - 显式给定 source（入参或 ITRADER_UPDATE_SOURCE）时只查该源：本地目录即扫描目录，
      owner/repo 即查该仓库。
    - 未显式指定时先扫默认本地目录，命中更新包就直接返回（瞬时，不碰网络）；
      本地没有或本地源被置空才查 GITHUB_REPO。
    """
    src = (source or os.environ.get("ITRADER_UPDATE_SOURCE", "")).strip()
    if src:
        if not is_local_source(src):
            return await _fetch_github_release(src, timeout, transport)
        folder = Path(src).expanduser().resolve()
        if not folder.is_dir():
            raise FileNotFoundError(f"本地更新目录不存在: {folder}")
        return find_latest_in_folder(folder)

    default_dir = (DEFAULT_LOCAL_SOURCE or "").strip()
    if default_dir:
        default_p = Path(default_dir).expanduser()
        if default_p.is_dir():
            local_release = await asyncio.to_thread(find_latest_in_folder, default_p)
            if local_release is not None:
                return local_release

    return await _fetch_github_release(GITHUB_REPO, timeout, transport)


def _copy_app_bundle(src: Path, dst: Path) -> None:
    """复制 .app 目录到 dst。

    必须用 ditto 而不是 shutil.copytree：Python.framework 内部大量符号链接，
    ditto 完整保留链接与扩展属性，ad-hoc 签名在复制后仍然有效。
    """
    if dst.exists():
        shutil.rmtree(dst, ignore_errors=True)
    subprocess.run(["ditto", str(src), str(dst)], check=True)


async def download_release(url: str, dest_dir: Path, progress_cb=None) -> Path:
    """下载更新包（支持本地文件/本地 .app 目录与网络下载）。"""
    dest_dir.mkdir(parents=True, exist_ok=True)
    url_path = url.split("?", 1)[0]
    if url_path.lower().endswith(_APP_SUFFIX):
        ext = _APP_SUFFIX
    else:
        ext = ".dmg" if url_path.lower().endswith(".dmg") else ".zip"
    archive_path = dest_dir / f"update{ext}"

    local_path = Path(url)
    if local_path.is_dir() and local_path.suffix.lower() == _APP_SUFFIX:
        # 本地 .app 直接当全量包：复制一份到暂存区，避免安装时源目录被就地改动
        await asyncio.to_thread(_copy_app_bundle, local_path, archive_path)
        if progress_cb is not None:
            progress_cb(1, 1)
        return archive_path

    if local_path.is_file():
        await asyncio.to_thread(shutil.copy2, str(local_path), str(archive_path))
        if progress_cb is not None:
            progress_cb(1, 1)
        return archive_path

    # 下载大文件：connect/pool 短超时，read 允许单个 chunk 间隔最长 60s
    timeout = httpx.Timeout(connect=10.0, read=60.0, write=60.0, pool=10.0)
    async with httpx.AsyncClient(timeout=timeout, follow_redirects=True) as client:
        async with client.stream("GET", url) as resp:
            resp.raise_for_status()
            total = int(resp.headers.get("content-length") or 0)
            received = 0
            with archive_path.open("wb") as f:
                async for chunk in resp.aiter_bytes(65536):
                    f.write(chunk)
                    received += len(chunk)
                    if progress_cb is not None:
                        progress_cb(received, total)
    return archive_path


def _is_mac_full_zip(names: list[str]) -> bool:
    return any(name == "X-iTrader-Client.app/" or name.startswith("X-iTrader-Client.app/") for name in names)


def _extract_dmg(dmg_path: Path, extract_root: Path) -> Path:
    """挂载 dmg、用 ditto 复制出 X-iTrader-Client.app、卸载，返回 .app 路径。

    用 hdiutil attach + ditto 而非 cp -R：ditto 完整保留符号链接（Python.framework
    内部大量使用）与扩展属性，复制后 ad-hoc 签名仍有效。挂载点由 hdiutil 决定
    （/Volumes/<volname>，重名时加后缀），从输出解析而非硬编码。始终 detach，
    异常路径也不残留挂载。
    """
    attach = subprocess.run(
        ["hdiutil", "attach", "-nobrowse", "-readonly", "-plist", str(dmg_path)],
        capture_output=True, text=True, check=True,
    )
    # -plist 输出里取挂载点：<key>mount-point</key><string>/Volumes/...</string>
    # plistlib.loads 同时接受 str/bytes，故不依赖 text= 的返回类型
    info = plistlib.loads(attach.stdout)
    mount_point = ""
    for entity in info.get("system-entities", []):
        if entity.get("mount-point"):
            mount_point = entity["mount-point"]
            break
    if not mount_point:
        raise ValueError("dmg 挂载失败：未找到挂载点")

    try:
        mount = Path(mount_point)
        app_src = mount / "X-iTrader-Client.app"
        if not app_src.is_dir():
            raise ValueError("dmg 中未找到 X-iTrader-Client.app")
        app_dst = extract_root / "X-iTrader-Client.app"
        subprocess.run(["ditto", str(app_src), str(app_dst)], check=True)
        # 移除可能从下载 dmg 继承的 quarantine 隔离属性，避免 Gatekeeper 阻止自启动
        subprocess.run(
            ["xattr", "-r", "-d", "com.apple.quarantine", str(app_dst)],
            capture_output=True,
        )
    finally:
        subprocess.run(
            ["hdiutil", "detach", mount_point, "-force"],
            capture_output=True, text=True,
        )
    return app_dst


def extract_update(archive_path: Path, stage_dir: Path) -> Path:
    """解压更新包到 stage_dir/stage，返回待安装物路径。

    按扩展名分派：.dmg 走 hdiutil 挂载提取（macOS 全量），.app 是本地打包产物
    直接改名就位，.zip 走 zipfile。返回值按包类型分别是：mac 全量=X-iTrader-Client.app
    目录、win 全量=程序目录（根级含 X-iTrader.exe）。
    zipfile 自带 CRC 校验。
    """
    extract_root = stage_dir / "stage"
    # 上次中断的残留暂存；清理失败只影响磁盘占用，后续解压会覆盖同名文件
    shutil.rmtree(extract_root, ignore_errors=True)
    extract_root.mkdir(parents=True, exist_ok=True)

    if archive_path.suffix.lower() == ".dmg":
        return _extract_dmg(archive_path, extract_root)

    if archive_path.suffix.lower() == _APP_SUFFIX and archive_path.is_dir():
        # 暂存区里的 .app 是 download_release 已 ditto 复制好的副本，移到舞台
        # 直接改名（同一分区），避免再复制一次几十 MB 的 bundle
        app_dst = extract_root / "X-iTrader-Client.app"
        shutil.move(str(archive_path), str(app_dst))
        return app_dst

    extract_root_res = extract_root.resolve()
    with zipfile.ZipFile(archive_path) as zf:
        names = zf.namelist()
        if not _is_mac_full_zip(names):
            if _WIN_SHELL_EXE not in names and f"{_WIN_SHELL_EXE}/" not in names:
                raise ValueError("压缩包内容不是有效的 iTrader 更新包")
        # 安全解压：校验每个条目路径，防止 Zip Slip 路径穿越
        for member in zf.infolist():
            target_path = (extract_root / member.filename).resolve()
            if not (target_path == extract_root_res or extract_root_res in target_path.parents):
                raise ValueError(f"压缩包包含非法路径条目: {member.filename}")
        zf.extractall(extract_root)
        # CI 用 zip -ry 打包，可能含符号链接；zipfile 会把链接写成普通文件，需还原
        for info in zf.infolist():
            if stat.S_ISLNK((info.external_attr >> 16) & 0xFFFF):
                link = extract_root / info.filename
                if link.is_file():
                    link_path = zf.read(info).decode("utf-8", "replace")
                    try:
                        link.unlink()
                        os.symlink(link_path, link)
                    except OSError:
                        # Windows 上非管理员权限无 symlink 特权，降级忽略
                        pass

    if _is_mac_full_zip(names):
        item = extract_root / "X-iTrader-Client.app"
    else:
        item = extract_root
    if not item.is_dir():
        raise ValueError(f"压缩包中未找到预期的内容: {item.name}")
    return item


def backend_root() -> Path | None:
    """后端目录（内含 code/），由**本文件位置**推导。

    运行时与依赖外置后包内只剩源码，布局是：

        backend/code/backend_entry.py
        backend/code/src/infrastructure/updater.py   ← 本文件

    不能用 sys.executable：它是包外的共享运行时（~/.local/share/uv/python/...），
    向上找不到包内的 code/。本文件始终位于 backend/code/src/infrastructure/ 下，
    因此向上四级即 backend。
    """
    if not is_packaged():
        return None
    here = Path(__file__).resolve()   # .../backend/code/src/infrastructure/updater.py
    # parents[3] = .../backend（parents[0]=infrastructure, [1]=src, [2]=code）
    candidate = here.parents[3]
    if (candidate / "code" / "backend_entry.py").is_file():
        return candidate
    return None


def app_install_root() -> Path | None:
    """当前安装物的根路径（全量更新的替换对象）：mac=X-iTrader-Client.app，win=程序目录。

    运行时外置后 `sys.executable` 指向共享运行时、不在 .app 内，不能再从解释器
    位置向上找。改为从**入口脚本**位置推导：backend_entry.py 在
    `<安装根>/Contents/Resources/backend/code/`（mac）或 `<安装根>/backend/code/`（win）。
    """
    if not is_packaged():
        return None
    backend = backend_root()
    if backend is None:
        return None
    # backend = <安装根>/Contents/Resources/backend 或 <安装根>/backend
    if sys.platform == "darwin":
        # .../X-iTrader-Client.app/Contents/Resources/backend
        for parent in [backend, *backend.parents]:
            if parent.name == "X-iTrader-Client.app":
                return parent
        return None
    # Windows 扁平布局：安装根是 backend 的父目录（根级含壳 X-iTrader.exe）
    candidate = backend.parent
    if (candidate / _WIN_SHELL_EXE).is_file():
        return candidate
    return None


def _swap_directory(new_item: Path, target: Path) -> None:
    """把 target 原子性地换成 new_item：旧目录改名让位，新目录移入原位置。

    失败时把旧目录改回原名再抛错，保证原安装可用。
    """
    backup = target.with_name(f"{target.name}.old-{os.getpid()}")
    shutil.rmtree(backup, ignore_errors=True)  # 清掉上次替换中断的残留备份
    target.rename(backup)
    try:
        shutil.move(str(new_item), str(target))
    except Exception:
        if target.exists():
            shutil.rmtree(target, ignore_errors=True)
        if backup.exists():
            backup.rename(target)
        raise


def _launch_binary_of(install_root: Path) -> Path:
    if sys.platform == "darwin":
        binary = install_root / "Contents" / "MacOS" / "X-iTrader-Client"
    else:
        # Windows 扁平布局：全框架依赖下壳 X-iTrader.exe 需要系统 .NET/WASDK 才能起。
        # 更新后重启走 PowerShell 引导器（检测运行时、缺则装），再由它拉起壳——
        # 这样即便从旧版（自包含）升级上来、系统还没运行时也能启动；
        # 运行时已就绪时引导器直接透传，无额外开销。
        binary = install_root / _WIN_SHELL_BOOTSTRAP
    if not binary.is_file():
        raise RuntimeError(f"更新包中未找到可执行文件: {binary}")
    return binary


def _relaunch_full_app(target: Path, binary: Path) -> None:
    """脱离当前进程树拉起新版本的完整应用（壳进程）。

    macOS: target 是 X-iTrader-Client.app 目录。
    必须通过 /usr/bin/open -n <app> 启动以获得合法的 LaunchServices GUI 上下文；
    必须延时 2 秒（sleep 2）等旧壳与旧后端完成退出收尾（旧壳收到 stopping 事件后有
    1.5s 退出延迟），避免同 bundle、同端口、同 backend.json 发生重叠冲突；
    必须使用 start_new_session=True 脱离当前进程组与 session，避免被 launchd
    销毁旧 App service 时连坐清理。

    Windows: target 是程序根目录，binary 是 bootstrap\bootstrap.ps1 引导器。
    使用 cmd.exe 延时 2 秒、经 powershell.exe -File 拉起引导器并脱离当前进程树；
    引导器检测 .NET/WASDK 后拉起真正的壳（运行时已就绪时是瞬时透传）。
    -ExecutionPolicy Bypass 保证受限机器上也能执行我们的脚本。
    """
    if sys.platform == "darwin":
        cmd = f"sleep 2 && /usr/bin/open -n {shlex.quote(str(target))}"
        subprocess.Popen(
            ["/bin/sh", "-c", cmd],
            start_new_session=True,
            close_fds=True,
        )
    elif sys.platform == "win32":
        cmd = (
            f'ping 127.0.0.1 -n 3 >nul & '
            f'start "" powershell.exe -NoProfile -ExecutionPolicy Bypass '
            f'-WindowStyle Hidden -File "{binary}"'
        )
        creationflags = (
            getattr(subprocess, "DETACHED_PROCESS", 0)
            | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
        )
        subprocess.Popen(
            cmd,
            shell=True,
            close_fds=True,
            creationflags=creationflags,
        )
    else:
        subprocess.Popen(
            [str(binary)],
            cwd=str(binary.parent),
            close_fds=True,
            start_new_session=True,
        )


def apply_update_and_restart(stage_item: Path) -> Path:
    """安装已暂存的更新并启动新进程，返回拉起新进程的可执行文件路径
    （macOS 是 .app 内二进制；Windows 是 bootstrap 引导脚本，由它再拉起壳）。

    只保留全量更新：替换整个程序目录 / .app，重启壳（由壳再拉起后端）。
    运行时与依赖在包外，替换不影响它们。
    调用方在返回后应尽快退出当前进程。
    开发态（非打包）默认拒绝，避免误改源码/虚拟环境；若能唯一定位上级目录
    已安装的 .app 则允许替换。
    """
    if not is_packaged():
        candidate = Path(__file__).resolve().parents[3] / "X-iTrader-Client.app"
        if candidate.is_dir():
            _launch_binary_of(stage_item)
            _swap_directory(stage_item, candidate)
            binary = _launch_binary_of(candidate)
            _relaunch_full_app(candidate, binary)
            return binary
        raise RuntimeError("开发模式不支持自动安装，请从 GitHub Release 页面手动下载")

    target = app_install_root()
    if target is None:
        raise RuntimeError("无法定位当前安装位置")
    # swap 前先验证新包完整性（可执行文件存在），避免换上残缺包且无法回滚
    _launch_binary_of(stage_item)
    _swap_directory(stage_item, target)
    binary = _launch_binary_of(target)

    _relaunch_full_app(target, binary)
    return binary


def cleanup_stale_backups() -> None:
    """清理上次更新遗留的 .old-* 备份（新进程启动时调用）。

    仅清理改名让位的旧安装物；删除失败（如被占用）不影响运行，属最佳努力。
    """
    if not is_packaged():
        return
    app_root = app_install_root()
    if app_root is None:
        return
    for path in app_root.parent.glob(f"{app_root.name}.old-*"):
        shutil.rmtree(path, ignore_errors=True)
