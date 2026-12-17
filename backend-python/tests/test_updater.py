import asyncio
import contextlib
import os
import plistlib
import stat
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

import httpx

from src.backend.service import BackendService
from src.infrastructure import updater
from src.infrastructure.updater import (
    RELEASES_API_URL,
    RELEASE_PAGE_URL,
    GitHubRateLimitedError,
    ReleaseInfo,
    apply_update_and_restart,
    cleanup_stale_backups,
    download_release,
    extract_update,
    fetch_latest_release,
    is_newer,
    parse_version,
)


def _make_zip(path: Path, entries: dict) -> None:
    """entries: {zip内路径: 内容字节}；内容为 callable 时按符号链接条目处理。"""
    with zipfile.ZipFile(path, "w") as zf:
        for name, data in entries.items():
            if callable(data):
                info = zipfile.ZipInfo(name)
                info.external_attr = (stat.S_IFLNK | 0o777) << 16
                zf.writestr(info, data())
            else:
                zf.writestr(name, data)


class VersionCompareTest(unittest.TestCase):
    def test_parse_version(self):
        self.assertEqual(parse_version("0.0.2"), (0, 0, 2))
        self.assertEqual(parse_version("v0.1"), (0, 1))
        self.assertEqual(parse_version(" 1.2.3 "), (1, 2, 3))
        self.assertIsNone(parse_version("abc"))
        self.assertIsNone(parse_version(""))

    def test_is_newer(self):
        self.assertTrue(is_newer("0.0.3", "0.0.2"))
        self.assertFalse(is_newer("0.0.2", "0.0.2"))
        self.assertFalse(is_newer("0.0.1", "0.0.2"))
        # 位数不同的按整数比较（不是字符串比较）
        self.assertTrue(is_newer("0.0.10", "0.0.2"))
        self.assertFalse(is_newer("0.0.2", "0.0.10"))
        self.assertTrue(is_newer("0.1", "0.0.2"))
        self.assertTrue(is_newer("1.0.0", "1.0"))
        self.assertTrue(is_newer("v0.0.3", "0.0.2"))
        # 任一版本非法时保守视为不更新
        self.assertFalse(is_newer("bad", "0.0.2"))
        self.assertFalse(is_newer("0.0.3", ""))


class SelectAssetsTest(unittest.TestCase):
    ASSETS = [
        {"name": "X-iTrader-Client-0.0.3-Mac.dmg", "browser_download_url": "https://x/macos.dmg"},
        {"name": "X-iTrader-Client-0.0.3-Windows.zip", "browser_download_url": "https://x/win.zip"},
    ]

    def test_darwin_selects_mac_dmg(self):
        with mock.patch.object(sys, "platform", "darwin"):
            self.assertEqual(updater._select_assets(self.ASSETS), "https://x/macos.dmg")

    def test_windows_selects_windows_zip(self):
        with mock.patch.object(sys, "platform", "win32"):
            self.assertEqual(updater._select_assets(self.ASSETS), "https://x/win.zip")

    def test_unknown_platform_has_no_full(self):
        with mock.patch.object(sys, "platform", "linux"):
            self.assertEqual(updater._select_assets(self.ASSETS), "")

    def test_darwin_requires_dmg_not_zip(self):
        # darwin 只认 dmg；只有 zip 全量包时应视为无可用更新
        assets = [
            {"name": "X-iTrader-Client-0.0.3-Mac.zip", "browser_download_url": "https://x/macos.zip"},
        ]
        with mock.patch.object(sys, "platform", "darwin"):
            self.assertEqual(updater._select_assets(assets), "")

    def test_legacy_macos_naming_still_matches(self):
        # 旧版本 tag 用的是 x-itrader-client-{v}-macos.dmg 命名，升级过渡期仍要能识别
        assets = [
            {"name": "x-itrader-client-0.6.7-macos.dmg", "browser_download_url": "https://x/old.dmg"},
        ]
        with mock.patch.object(sys, "platform", "darwin"):
            self.assertEqual(updater._select_assets(assets), "https://x/old.dmg")


class FetchLatestReleaseTest(unittest.TestCase):
    @staticmethod
    def _payload(assets=None, tag="0.0.3"):
        return {
            "tag_name": tag,
            "body": "release notes",
            "assets": assets
            if assets is not None
            else [
                {"name": "X-iTrader-Client-0.0.3-Mac.dmg", "browser_download_url": "https://x/macos.dmg"},
                {"name": "X-iTrader-Client-0.0.3-Windows.zip", "browser_download_url": "https://x/win.zip"},
            ],
        }

    def setUp(self):
        # 这些用例只验证 GitHub 分支：关掉默认本地源，避免开发者本机的安装包混入结果
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(mock.patch.object(updater, "DEFAULT_LOCAL_SOURCE", ""))

    def _fetch(self, payload, status=200):
        def handler(request: httpx.Request) -> httpx.Response:
            assert str(request.url) == RELEASES_API_URL
            return httpx.Response(status, json=payload)

        return asyncio.run(fetch_latest_release(transport=httpx.MockTransport(handler)))

    def test_parses_release_full_only(self):
        with mock.patch.object(sys, "platform", "darwin"):
            release = self._fetch(self._payload())
        self.assertIsInstance(release, ReleaseInfo)
        self.assertEqual(release.version, "0.0.3")
        self.assertEqual(release.notes, "release notes")
        self.assertEqual(release.full_url, "https://x/macos.dmg")

    def test_returns_none_without_platform_asset(self):
        with mock.patch.object(sys, "platform", "linux"):
            release = self._fetch(self._payload())
        self.assertIsNone(release)

    def test_returns_none_without_tag(self):
        with mock.patch.object(sys, "platform", "darwin"):
            release = self._fetch(self._payload(assets=[], tag=""))
        self.assertIsNone(release)

    def test_http_error_propagates(self):
        with mock.patch.object(sys, "platform", "darwin"):
            with self.assertRaises(httpx.HTTPStatusError):
                self._fetch({}, status=404)

    def test_rate_limit_raises_dedicated_error(self):
        def handler(request: httpx.Request) -> httpx.Response:
            return httpx.Response(
                403,
                json={"message": "API rate limit exceeded"},
                headers={
                    "x-ratelimit-remaining": "0",
                    "x-ratelimit-reset": "1797166294",
                },
            )

        with mock.patch.object(sys, "platform", "darwin"):
            with self.assertRaises(GitHubRateLimitedError) as ctx:
                asyncio.run(
                    fetch_latest_release(transport=httpx.MockTransport(handler))
                )
        self.assertEqual(ctx.exception.reset_at, 1797166294)

    def test_plain_403_without_rate_limit_headers_is_http_error(self):
        def handler(request: httpx.Request) -> httpx.Response:
            return httpx.Response(403, json={"message": "forbidden"})

        with mock.patch.object(sys, "platform", "darwin"):
            with self.assertRaises(httpx.HTTPStatusError):
                asyncio.run(
                    fetch_latest_release(transport=httpx.MockTransport(handler))
                )


class ExtractUpdateTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)
        self.stage = self.dir / "update"
        self.zip_path = self.dir / "update.zip"

    def tearDown(self):
        self._tmp.cleanup()

    def test_mac_full_zip(self):
        _make_zip(self.zip_path, {
            "X-iTrader-Client.app/Contents/Info.plist": b"plist",
            "X-iTrader-Client.app/Contents/MacOS/X-iTrader-Client": b"MZ",
        })
        item = extract_update(self.zip_path, self.stage)
        self.assertEqual(item, self.stage / "stage" / "X-iTrader-Client.app")
        self.assertTrue((item / "Contents" / "MacOS" / "X-iTrader-Client").is_file())

    def test_windows_full_zip(self):
        # Windows 全量包：根级 cmd 引导器 + WinUI 壳（exe/dll）+ bootstrap + backend。
        # 这里的 runtime/python.exe 是历史包形态的残留条目，解压逻辑不区分内容
        _make_zip(self.zip_path, {
            "Start-X-iTrader.cmd": b"@echo off",
            "X-iTrader.exe": b"MZ",
            "X-iTrader.dll": b"MZ",
            "bootstrap/bootstrap.ps1": b"# bootstrap",
            "bootstrap/shell-runtime-plan.json": b"{}",
            "backend/runtime/python.exe": b"MZ",
            "backend/code/src/__init__.py": b"x",
        })
        item = extract_update(self.zip_path, self.stage)
        self.assertEqual(item, self.stage / "stage")
        self.assertTrue((item / "backend" / "code" / "src" / "__init__.py").is_file())
        self.assertTrue((item / "Start-X-iTrader.cmd").is_file())

    def test_app_bundle_staged_by_move(self):
        # 本地 .app 已在 download 阶段 ditto 复制到暂存区，这里只改名就位
        app = self.stage / "update.app"
        (app / "Contents" / "MacOS").mkdir(parents=True)
        (app / "Contents" / "MacOS" / "X-iTrader-Client").write_text("bin")
        item = extract_update(app, self.stage)
        self.assertEqual(item, self.stage / "stage" / "X-iTrader-Client.app")
        self.assertTrue((item / "Contents" / "MacOS" / "X-iTrader-Client").is_file())
        self.assertFalse(app.exists())

    def test_invalid_zip_raises(self):
        _make_zip(self.zip_path, {"random.txt": b"x"})
        with self.assertRaises(ValueError):
            extract_update(self.zip_path, self.stage)

    def test_zip_slip_rejected(self):
        _make_zip(self.zip_path, {
            "X-iTrader-Client.app/Contents/Info.plist": b"plist",
            "../evil.txt": b"evil",
        })
        with self.assertRaises(ValueError) as cm:
            extract_update(self.zip_path, self.stage)
        self.assertIn("非法路径", str(cm.exception))

    def test_symlink_entry_restored(self):
        _make_zip(self.zip_path, {
            "X-iTrader-Client.app/Contents/Info.plist": b"plist",
            "X-iTrader-Client.app/Contents/Resources/target.txt": b"data",
            "X-iTrader-Client.app/Contents/Resources/link": lambda: "target.txt",
        })
        item = extract_update(self.zip_path, self.stage)
        link = item / "Contents" / "Resources" / "link"
        self.assertTrue(link.is_symlink())
        self.assertEqual(os.readlink(link), "target.txt")


class ExtractDmgTest(unittest.TestCase):
    """dmg 分派：mock hdiutil/ditto，验证挂载→复制→卸载的调用与错误处理。"""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)
        self.stage = self.dir / "update"
        self.dmg_path = self.dir / "X-iTrader-Client-0.0.3-Mac.dmg"
        self.dmg_path.write_bytes(b"dmg")

    def tearDown(self):
        self._tmp.cleanup()

    def _attach_stdout(self, mount_point: str) -> bytes:
        return plistlib.dumps({
            "system-entities": [
                {"mount-point": mount_point},
            ]
        })

    def test_dmg_routes_to_hdiutil_and_ditto(self):
        mount = self.dir / "vol"
        # 真实 dmg 挂载点内含 X-iTrader-Client.app（加 Applications 快捷方式）
        (mount / "X-iTrader-Client.app").mkdir(parents=True)

        def fake_run(cmd, **kwargs):
            if cmd[0] == "hdiutil" and cmd[1] == "attach":
                return subprocess.CompletedProcess(cmd, 0, self._attach_stdout(str(mount)), "")
            if cmd[0] == "ditto":
                # 模拟 ditto 复制出 .app
                (Path(cmd[2]) / "Contents").mkdir(parents=True)
                (Path(cmd[2]) / "Contents" / "Info.plist").write_text("plist")
                return subprocess.CompletedProcess(cmd, 0, "", "")
            if cmd[0] == "hdiutil" and cmd[1] == "detach":
                return subprocess.CompletedProcess(cmd, 0, "", "")
            if cmd[0] == "xattr":
                return subprocess.CompletedProcess(cmd, 0, "", "")
            raise AssertionError(f"未预期的命令: {cmd}")

        with mock.patch.object(updater.subprocess, "run", side_effect=fake_run):
            item = extract_update(self.dmg_path, self.stage)

        self.assertEqual(item, self.stage / "stage" / "X-iTrader-Client.app")
        self.assertTrue((item / "Contents" / "Info.plist").is_file())

    def test_dmg_detaches_even_when_app_missing(self):
        mount = self.dir / "vol"
        mount.mkdir()  # 挂载点内没有 .app
        detach_calls = []

        def fake_run(cmd, **kwargs):
            if cmd[0] == "hdiutil" and cmd[1] == "attach":
                return subprocess.CompletedProcess(cmd, 0, self._attach_stdout(str(mount)), "")
            if cmd[0] == "hdiutil" and cmd[1] == "detach":
                detach_calls.append(cmd)
                return subprocess.CompletedProcess(cmd, 0, "", "")
            raise AssertionError(f"未预期的命令: {cmd}")

        with mock.patch.object(updater.subprocess, "run", side_effect=fake_run):
            with self.assertRaises(ValueError):
                extract_update(self.dmg_path, self.stage)

        # 异常路径也必须卸载，避免残留挂载
        self.assertEqual(len(detach_calls), 1)


class ApplyUpdateTest(unittest.TestCase):
    """打包态替换逻辑：mock sys/Popen，在 tmp 目录内真实执行文件操作。"""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def _packaged(self, platform: str, backend_dir: Path):
        """进入打包态模拟，返回 Popen mock。

        打包态判定走环境标记（后端不再是 frozen 进程），模拟时直接 patch
        paths.is_packaged 与 updater 侧的转发名。

        运行时外置后 backend_root() 靠「解释器向上找 code/」已不适用（解释器
        在包外），改为直接 patch 它返回造好的 backend 目录。
        """
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(mock.patch.object(updater, "is_packaged", return_value=True))
        stack.enter_context(mock.patch.object(updater, "is_frozen", return_value=True))
        stack.enter_context(mock.patch.object(sys, "platform", platform))
        stack.enter_context(mock.patch.object(updater, "backend_root", return_value=backend_dir))
        stack.enter_context(mock.patch.object(sys, "executable", str(backend_dir / "code" / "src" / "entry.py")))
        return stack.enter_context(mock.patch.object(updater.subprocess, "Popen"))

    def _backend_layout(self, root: Path, platform: str = "darwin") -> Path:
        """在 root 下造出外置后的 code-only 布局，返回入口脚本路径。

        运行时与依赖已移到包外，包内只剩 code/。安装根由入口脚本位置推导，
        不再依赖 sys.executable（那是包外的共享运行时）。
        """
        backend = root / "Contents" / "Resources" / "backend"
        if platform == "win32":
            backend = root / "backend"
        (backend / "code" / "src").mkdir(parents=True)
        (backend / "code" / "src" / "__init__.py").write_text("old")
        entry = backend / "code" / "src" / "entry.py"
        entry.write_text("entry")
        return backend

    def test_non_packaged_rejected(self):
        item = self.dir / "stage" / "src"
        item.mkdir(parents=True)
        with self.assertRaises(RuntimeError):
            apply_update_and_restart(item)

    def test_full_update_darwin(self):
        app = self.dir / "Applications" / "X-iTrader-Client.app"
        exe = app / "Contents" / "MacOS" / "X-iTrader-Client"
        exe.parent.mkdir(parents=True)
        exe.write_text("old")
        backend = self._backend_layout(app, "darwin")
        new_app = self.dir / "stage" / "X-iTrader-Client.app"
        (new_app / "Contents" / "MacOS").mkdir(parents=True)
        (new_app / "Contents" / "MacOS" / "X-iTrader-Client").write_text("new")

        popen = self._packaged("darwin", backend)
        binary = apply_update_and_restart(new_app)

        # macOS 的 /var 是 /private/var 符号链接，路径统一用 resolve 后比较
        self.assertEqual(binary.resolve(), (app / "Contents" / "MacOS" / "X-iTrader-Client").resolve())
        self.assertEqual((app / "Contents" / "MacOS" / "X-iTrader-Client").read_text(), "new")
        # 旧 .app 改名让位保留，供新进程启动时清理
        backups = list(self.dir.glob("Applications/X-iTrader-Client.app.old-*"))
        self.assertEqual(len(backups), 1)
        self.assertEqual((backups[0] / "Contents" / "MacOS" / "X-iTrader-Client").read_text(), "old")
        popen.assert_called_once()
        cmd_args, kwargs = popen.call_args
        self.assertIn("/usr/bin/open -n", cmd_args[0][2])
        self.assertTrue(kwargs.get("start_new_session"))
        self.assertTrue(kwargs.get("close_fds"))

    def test_full_update_windows(self):
        # Windows 布局：安装根是含壳 X-iTrader.exe 与 cmd 引导器的目录；后端在
        # backend\runtime\ 下，不能取「后端 exe 的父目录」当安装根（那是 backend\runtime）。
        # exe 仍作为安装根定位锚点；启动对象是 Start-X-iTrader.cmd 引导器。
        progdir = self.dir / "X-iTrader-Client"
        progdir.mkdir()
        (progdir / "X-iTrader.exe").write_bytes(b"old-shell")
        (progdir / "Start-X-iTrader.cmd").write_bytes(b"@echo off")
        backend = self._backend_layout(progdir, "win32")
        new_dir = self.dir / "stage"
        new_dir.mkdir()
        (new_dir / "X-iTrader.exe").write_bytes(b"new-shell")
        (new_dir / "Start-X-iTrader.cmd").write_bytes(b"@echo off")
        (new_dir / "backend").mkdir()

        popen = self._packaged("win32", backend)
        binary = apply_update_and_restart(new_dir)

        self.assertEqual(binary.resolve(), (progdir / "Start-X-iTrader.cmd").resolve())
        self.assertEqual((progdir / "X-iTrader.exe").read_bytes(), b"new-shell")
        self.assertEqual((progdir / "Start-X-iTrader.cmd").read_bytes(), b"@echo off")
        backups = list(self.dir.glob("X-iTrader-Client.old-*"))
        self.assertEqual(len(backups), 1)
        popen.assert_called_once()
        cmd_args, kwargs = popen.call_args
        self.assertIn("Start-X-iTrader.cmd", cmd_args[0])
        self.assertTrue(kwargs.get("shell"))

    def test_swap_failure_rolls_back(self):
        app = self.dir / "X-iTrader-Client.app"
        exe = app / "Contents" / "MacOS" / "X-iTrader-Client"
        exe.parent.mkdir(parents=True)
        exe.write_text("old")
        # 新包缺 Contents/MacOS/X-iTrader-Client 导致 _launch_binary_of 抛错，应回滚
        new_app = self.dir / "stage" / "X-iTrader-Client.app"
        new_app.mkdir(parents=True)
        backend = self._backend_layout(app, "darwin")

        popen = self._packaged("darwin", backend)
        with self.assertRaises(RuntimeError):
            apply_update_and_restart(new_app)

        self.assertEqual(exe.read_text(), "old")
        self.assertFalse(list(self.dir.glob("Applications/*.old-*")))
        popen.assert_not_called()


class CleanupStaleBackupsTest(unittest.TestCase):
    def test_removes_old_backups_darwin(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name) / "Applications"
        app = root / "X-iTrader-Client.app"
        # 外置后包内只剩 code/；安装根由入口脚本位置推导
        backend = app / "Contents" / "Resources" / "backend"
        (backend / "code").mkdir(parents=True)
        (backend / "code" / "src").mkdir(parents=True, exist_ok=True)
        (backend / "code" / "src" / "entry.py").write_text("entry")
        stale = root / "X-iTrader-Client.app.old-123"
        stale.mkdir()
        (stale / "junk").write_text("x")

        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(mock.patch.object(sys, "platform", "darwin"))
        stack.enter_context(mock.patch.object(updater, "backend_root", return_value=backend))
        stack.enter_context(mock.patch.object(sys, "executable", str(backend / "code" / "src" / "entry.py")))
        stack.enter_context(mock.patch.object(updater, "is_packaged", return_value=True))
        stack.enter_context(mock.patch.object(updater, "is_frozen", return_value=True))
        updater.cleanup_stale_backups()

        self.assertFalse(stale.exists())
        self.assertTrue(app.exists())

    def test_removes_old_backups_windows(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name) / "Programs"
        progdir = root / "X-iTrader-Client"
        progdir.mkdir(parents=True)
        (progdir / "X-iTrader.exe").write_bytes(b"MZ")
        # 外置后包内只剩 backend\code\；安装根靠根级壳 exe 定位
        backend = progdir / "backend"
        (backend / "code").mkdir(parents=True)
        (backend / "code" / "src").mkdir(parents=True, exist_ok=True)
        (backend / "code" / "src" / "entry.py").write_text("entry")
        stale = root / "X-iTrader-Client.old-456"
        stale.mkdir()
        (stale / "junk").write_text("x")

        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(mock.patch.object(sys, "platform", "win32"))
        stack.enter_context(mock.patch.object(updater, "backend_root", return_value=backend))
        stack.enter_context(
            mock.patch.object(sys, "executable", str(backend / "code" / "src" / "entry.py"))
        )
        stack.enter_context(mock.patch.object(updater, "is_packaged", return_value=True))
        stack.enter_context(mock.patch.object(updater, "is_frozen", return_value=True))
        updater.cleanup_stale_backups()

        self.assertFalse(stale.exists())
        self.assertTrue(progdir.exists())


class LocalSourceTest(unittest.TestCase):
    """本地目录更新源：路径识别、包扫描与本地文件复制。"""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def test_is_local_source(self):
        self.assertTrue(updater.is_local_source("/tmp/releases"))
        self.assertTrue(updater.is_local_source("~/releases"))
        self.assertTrue(updater.is_local_source("./releases"))
        self.assertTrue(updater.is_local_source("releases"))
        self.assertTrue(updater.is_local_source(str(self.dir)))
        # owner/repo 形式才当作 GitHub 仓库
        self.assertFalse(updater.is_local_source("Gene-Xia-Jining/X-iTrader-Client"))
        self.assertFalse(updater.is_local_source(""))

    def _make_app(self, root: Path, name: str, version: str) -> Path:
        app = root / name
        (app / "Contents").mkdir(parents=True)
        (app / "Contents" / "Info.plist").write_bytes(
            plistlib.dumps({"CFBundleShortVersionString": version})
        )
        return app

    def test_find_latest_picks_highest_version(self):
        # macOS 本地源只认 .app 目录，版本取自 Info.plist
        self._make_app(self.dir, "X-iTrader-Client.app", "0.6.1")
        app = self._make_app(self.dir, "X-iTrader-Client-2.app", "0.6.10")
        with mock.patch.object(sys, "platform", "darwin"):
            release = updater.find_latest_in_folder(self.dir)
        # 按整数元组比较，0.6.10 高于 0.6.1
        self.assertEqual(release.version, "0.6.10")
        self.assertEqual(release.full_url, str(app.resolve()))

    def test_find_latest_platform_suffix(self):
        # Windows 只认 zip 全量包，macOS 的 .app 不参与匹配
        self._make_app(self.dir, "X-iTrader-Client.app", "0.6.1")
        (self.dir / "X-iTrader-Client-0.6.2-Windows.zip").write_bytes(b"win")
        with mock.patch.object(sys, "platform", "win32"):
            release = updater.find_latest_in_folder(self.dir)
        self.assertEqual(release.version, "0.6.2")

    def test_find_latest_ignores_dmg_on_macos(self):
        # 本地源不扫 dmg：目录里残留旧 dmg 时，应只看 .app，不能被旧 dmg 遮住
        (self.dir / "x-itrader-client-0.6.1-macos.dmg").write_bytes(b"stale")
        (self.dir / "X-iTrader-Client-0.6.9-Mac.dmg").write_bytes(b"stale")
        app = self._make_app(self.dir, "X-iTrader-Client.app", "0.7.0")
        with mock.patch.object(sys, "platform", "darwin"):
            release = updater.find_latest_in_folder(self.dir)
        self.assertEqual(release.version, "0.7.0")
        self.assertEqual(release.full_url, str(app.resolve()))

    def test_find_latest_only_dmg_returns_none_on_macos(self):
        # 只有 dmg 没有 .app 时，本地源视为没有可用包
        (self.dir / "X-iTrader-Client-0.7.0-Mac.dmg").write_bytes(b"dmg")
        with mock.patch.object(sys, "platform", "darwin"):
            self.assertIsNone(updater.find_latest_in_folder(self.dir))

    def test_find_latest_empty_folder(self):
        self.assertIsNone(updater.find_latest_in_folder(self.dir))
        self.assertIsNone(updater.find_latest_in_folder(self.dir / "missing"))

    def test_find_latest_accepts_app_bundle(self):
        # build-mac.sh 直接产出的 .app 可当全量包，版本取自 Info.plist
        app = self._make_app(self.dir, "X-iTrader-Client.app", "0.7.0")
        with mock.patch.object(sys, "platform", "darwin"):
            release = updater.find_latest_in_folder(self.dir)
        self.assertEqual(release.version, "0.7.0")
        self.assertEqual(release.full_url, str(app.resolve()))

    def test_find_latest_ignores_app_without_version(self):
        # 读不到 Info.plist 版本的目录不能当作可安装的全量包
        app = self.dir / "X-iTrader-Client.app"
        (app / "Contents").mkdir(parents=True)
        with mock.patch.object(sys, "platform", "darwin"):
            self.assertIsNone(updater.find_latest_in_folder(self.dir))

    def test_fetch_from_local_folder(self):
        app = self._make_app(self.dir, "X-iTrader-Client.app", "0.6.2")
        with mock.patch.object(sys, "platform", "darwin"):
            release = asyncio.run(fetch_latest_release(source=str(self.dir)))
        self.assertEqual(release.version, "0.6.2")
        self.assertEqual(release.full_url, str(app.resolve()))

    def test_fetch_missing_local_folder_raises(self):
        with self.assertRaises(FileNotFoundError):
            asyncio.run(fetch_latest_release(source=str(self.dir / "missing")))

    def test_fetch_env_source_overrides_default(self):
        self._make_app(self.dir, "X-iTrader-Client.app", "0.6.3")
        with mock.patch.dict(os.environ, {"ITRADER_UPDATE_SOURCE": str(self.dir)}):
            with mock.patch.object(sys, "platform", "darwin"):
                release = asyncio.run(fetch_latest_release())
        self.assertEqual(release.version, "0.6.3")

    def test_download_copies_local_file(self):
        src = self.dir / "X-iTrader-Client-0.6.2-Mac.dmg"
        src.write_bytes(b"dmg-content")
        stage = self.dir / "stage"
        progress = []
        archive = asyncio.run(
            download_release(str(src), stage, progress_cb=lambda rcv, total: progress.append((rcv, total)))
        )
        self.assertEqual(archive, stage / "update.dmg")
        self.assertEqual(archive.read_bytes(), b"dmg-content")
        self.assertEqual(progress, [(1, 1)])

    def test_download_copies_local_app_bundle(self):
        src = self.dir / "X-iTrader-Client.app"
        (src / "Contents" / "MacOS").mkdir(parents=True)
        (src / "Contents" / "MacOS" / "X-iTrader-Client").write_text("bin")
        stage = self.dir / "stage"
        with mock.patch.object(updater.subprocess, "run") as run:
            archive = asyncio.run(download_release(str(src), stage))

        self.assertEqual(archive, stage / "update.app")
        run.assert_called_once()
        cmd = run.call_args[0][0]
        self.assertEqual(cmd[0], "ditto")
        self.assertEqual(cmd[1], str(src))
        self.assertEqual(cmd[2], str(stage / "update.app"))


class LocalPreferredFetchTest(unittest.TestCase):
    """未显式指定更新源时：先查本地目录，命中即返回；本地没有才查 GitHub。"""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        self.addCleanup(self._tmp.cleanup)
        stack.enter_context(mock.patch.object(updater, "DEFAULT_LOCAL_SOURCE", str(self.dir)))
        stack.enter_context(mock.patch.object(sys, "platform", "darwin"))
        stack.enter_context(mock.patch.dict(os.environ, {}, clear=False))
        os.environ.pop("ITRADER_UPDATE_SOURCE", None)

    def _fetch(self, payload, status=200):
        def handler(request: httpx.Request) -> httpx.Response:
            return httpx.Response(status, json=payload)

        return asyncio.run(fetch_latest_release(transport=httpx.MockTransport(handler)))

    @staticmethod
    def _remote(version: str) -> dict:
        return {
            "tag_name": version,
            "body": "remote notes",
            "assets": [
                {
                    "name": f"X-iTrader-Client-{version}-Mac.dmg",
                    "browser_download_url": f"https://x/{version}.dmg",
                }
            ],
        }

    def _local(self, version: str) -> Path:
        # macOS 本地源只认 .app 目录（不扫 dmg），版本取自 Info.plist
        app = self.dir / "X-iTrader-Client.app"
        (app / "Contents").mkdir(parents=True, exist_ok=True)
        (app / "Contents" / "Info.plist").write_bytes(
            plistlib.dumps({"CFBundleShortVersionString": version})
        )
        return app

    def test_local_package_wins_even_if_remote_newer(self):
        # 本地优先：命中本地包即返回，不再查 GitHub（哪怕远端版本更高）
        local = self._local("0.6.1")
        called = []

        def handler(request: httpx.Request) -> httpx.Response:
            called.append(request)
            return httpx.Response(200, json=self._remote("0.6.2"))

        release = asyncio.run(fetch_latest_release(transport=httpx.MockTransport(handler)))
        self.assertEqual(release.version, "0.6.1")
        self.assertEqual(release.full_url, str(local.resolve()))
        self.assertEqual(called, [])  # 本地命中，GitHub 根本没被请求

    def test_no_local_package_falls_back_to_remote(self):
        release = self._fetch(self._remote("0.6.2"))
        self.assertEqual(release.version, "0.6.2")
        self.assertEqual(release.full_url, "https://x/0.6.2.dmg")

    def test_github_error_raises_when_no_local(self):
        with self.assertRaises(httpx.HTTPStatusError):
            self._fetch({}, status=403)

    def test_both_empty_returns_none(self):
        self.assertIsNone(self._fetch({"tag_name": "", "assets": []}))

    def test_empty_local_source_skips_to_remote(self):
        with mock.patch.object(updater, "DEFAULT_LOCAL_SOURCE", ""):
            self._local("0.6.1")
            release = self._fetch(self._remote("0.6.2"))
        self.assertEqual(release.version, "0.6.2")


class DevModeFullUpdateTest(unittest.TestCase):
    """开发态（非 frozen）下，若能定位上级目录已安装的 .app，则允许全量更新。"""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def test_dev_full_update_swaps_sibling_app(self):
        # 模拟 src/infrastructure/updater.py -> 仓库根 -> 上一级/X-iTrader-Client.app
        repo = self.dir / "X-iTrader-Client"
        fake_module = repo / "src" / "infrastructure" / "updater.py"
        fake_module.parent.mkdir(parents=True)
        fake_module.write_text("x")
        app = self.dir / "X-iTrader-Client.app"
        old_exe = app / "Contents" / "MacOS" / "X-iTrader-Client"
        old_exe.parent.mkdir(parents=True)
        old_exe.write_text("old")

        new_app = self.dir / "stage" / "X-iTrader-Client.app"
        (new_app / "Contents" / "MacOS").mkdir(parents=True)
        (new_app / "Contents" / "MacOS" / "X-iTrader-Client").write_text("new")

        with (
            mock.patch.object(updater, "is_packaged", return_value=False),
            mock.patch.object(updater, "is_frozen", return_value=False),
            mock.patch.object(sys, "platform", "darwin"),
            mock.patch.object(updater, "__file__", str(fake_module)),
            mock.patch.object(updater.subprocess, "Popen") as popen,
        ):
            binary = apply_update_and_restart(new_app)

        self.assertEqual(old_exe.read_text(), "new")
        self.assertEqual(binary.resolve(), old_exe.resolve())
        popen.assert_called_once()

    def test_dev_patch_still_rejected(self):
        item = self.dir / "stage" / "src"
        item.mkdir(parents=True)
        with mock.patch.object(updater, "is_packaged", return_value=False):
            with self.assertRaises(RuntimeError):
                apply_update_and_restart(item)


class ReleaseInfoTest(unittest.TestCase):
    def test_full_url(self):
        self.assertEqual(ReleaseInfo("0.0.3", "", "full").full_url, "full")


class UpdateCheckRateLimitTest(unittest.TestCase):
    """update.check 遇到 GitHub 限流时返回明确提示与下载页地址。"""

    def setUp(self):
        self.service = BackendService(Path(tempfile.mkdtemp()))

    def test_manual_check_returns_rate_limited_with_download_url(self):
        # service 直接 import 了 fetch_latest_release，patch 它的引用命名空间
        with mock.patch(
            "src.backend.service.fetch_latest_release",
            new=mock.AsyncMock(side_effect=GitHubRateLimitedError(1797166294)),
        ):
            resp = asyncio.run(self.service.update_check({}))
        self.assertEqual(resp["status"], "rate_limited")
        self.assertIn("下载页", resp["message"])
        self.assertIn("北京时间", resp["message"])
        self.assertIn("20:51", resp["message"])  # 1797166294 = 北京时间 20:51:34
        self.assertEqual(resp["download_url"], RELEASE_PAGE_URL)
        self.assertEqual(resp["reset_at"], 1797166294)

    def test_silent_check_hides_rate_limit(self):
        with mock.patch(
            "src.backend.service.fetch_latest_release",
            new=mock.AsyncMock(side_effect=GitHubRateLimitedError(1797166294)),
        ):
            resp = asyncio.run(self.service.update_check({"silent": True}))
        self.assertEqual(resp["status"], "error")


if __name__ == "__main__":
    unittest.main()
