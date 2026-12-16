"""把后端拼装成「源码 + 安装清单」，运行时与依赖都在包外按需安装。

产物布局（macOS / Windows 同构，只是相对 .app 或程序目录的位置不同）：

    backend/
      code/       backend_entry.py + src/(源码从 backend-python/src 拷来) + sitecustomize.py
      runtime-plan.json   运行时下载地址 + sha256 + 体积
      requirements.txt    依赖的最小版本约束（壳交给 pip 解析与安装）
      requirements.lock   依赖的精确锁定版本（导入探针失败时的回退基准）

运行时与依赖都不在包内，由壳在首次启动时安装到标准共享位置：
- 解释器：uv 的标准位置（macOS `~/.local/share/uv/python/`，Windows `%APPDATA%/uv/python/`）
- 依赖：解释器自身的 user site（macOS `~/.local/lib/python3.14/site-packages`，
  Windows `%APPDATA%/Python/Python314/site-packages`）

两处都是 Python/uv 的标准位置，与服务端同构、共用同一套安装逻辑，也便于其他
使用同一运行时的应用复用。

为什么不在包内带运行时：.app 体积从 ~115M 降到 ~1M。代价是首次启动需联网下载
运行时（~18MB）并安装依赖。

依赖 uv 与网络（构建期需下载运行时压缩包以计算 sha256，之后复用 build/py-runtime 缓存）。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import urllib.request
from pathlib import Path
from typing import Optional

# 不用 Path.resolve()：Windows 上它会把映射的网络盘（如 Parallels 的 Z:）解析成
# \\Mac\Home\... 的 UNC 路径，而 Python 的 sys.path 不支持 UNC（导入直接失败），
# uv 在 UNC 上解包/装依赖也会报错。os.path.abspath 只做字面规范化，保留盘符。
ROOT = Path(os.path.abspath(__file__)).parent.parent
SPECS = ROOT / "specs"

# Windows 上 stdout/stderr 默认按控制台代码页（cp1252）编码，本脚本的日志是中文，
# 第一次 print 就 UnicodeEncodeError 把构建打断。日志只求可见，统一按 UTF-8 输出。
for _stream in (sys.stdout, sys.stderr):
    if hasattr(_stream, "reconfigure"):
        _stream.reconfigure(encoding="utf-8", errors="replace")

PYTHON_VERSION = "3.14.3"
PBS_TAG = "20260303"

# 构建期只走国内镜像：PyPI 直连实测极慢（冷缓存首装 7 分钟）。可用环境变量覆盖。
DEFAULT_INDEX = "https://pypi.tuna.tsinghua.edu.cn/simple"

# python-build-standalone 资产名按平台区分（均为 install_only 包，内部顶层是 python/）
PLATFORM_ASSETS = {
    "darwin": f"cpython-{PYTHON_VERSION}+{PBS_TAG}-aarch64-apple-darwin-install_only.tar.gz",
    "win32": f"cpython-{PYTHON_VERSION}+{PBS_TAG}-x86_64-pc-windows-msvc-install_only.tar.gz",
}
PBS_BASE = f"https://github.com/astral-sh/python-build-standalone/releases/download/{PBS_TAG}"


def log(msg: str) -> None:
    print(f"==> {msg}", flush=True)


def fail(msg: str) -> None:
    print(f"错误: {msg}", file=sys.stderr, flush=True)
    raise SystemExit(1)


def _find_python(runtime: Path) -> Optional[Path]:
    """运行时里的解释器；找不到返回 None。仅构建期验证用，运行时不进包。"""
    if os.name == "nt":
        python = runtime / "python.exe"
        return python if python.is_file() else None
    # 排除 python3.14-config：它是编译扩展用的脚本，不是解释器
    matches = sorted(
        p for p in runtime.glob("bin/python3.*")
        if p.is_file() and not p.name.endswith("-config")
    )
    return matches[-1] if matches else None


def cached_runtime(cache_dir: Path) -> Optional[Path]:
    """uv 缓存里已下载的运行时根目录。"""
    if os.name == "nt":
        pattern = f"cpython-{PYTHON_VERSION}-*win*"
    else:
        pattern = f"cpython-{PYTHON_VERSION}-*macos-*"
    for name in sorted(cache_dir.glob(pattern)):
        if _find_python(name):
            return name
    return None


def ensure_runtime(cache_dir: Path) -> Path:
    """返回 pbs 运行时根目录，必要时下载。

    构建期需要运行时只为两件事：装依赖做验证、生成清单时算校验值。运行时本身
    不进包。UV_PYTHON_INSTALL_DIR 把运行时钉在仓库内（build/py-runtime），便于
    CI 缓存，也不污染用户全局的 uv 运行时目录。
    """
    cached = cached_runtime(cache_dir)
    if cached is not None:
        log(f"复用已缓存的 Python {PYTHON_VERSION} 运行时（{cached.name}）")
        return cached

    env = {**os.environ, "UV_PYTHON_INSTALL_DIR": str(cache_dir)}
    log(f"准备 Python {PYTHON_VERSION} 运行时（{cache_dir}）")
    subprocess.run(
        ["uv", "python", "install", PYTHON_VERSION],
        check=True,
        env=env,
    )
    found = subprocess.run(
        ["uv", "python", "find", PYTHON_VERSION],
        check=True,
        capture_output=True,
        text=True,
        env=env,
    )
    python = Path(found.stdout.strip())
    if not python.is_file():
        fail(f"uv python find 返回的解释器不存在: {python}")
    # pbs 的目录布局因平台而异：posix 是 <root>/bin/python3.x，Windows 是
    # <root>/python.exe。一律取 parent.parent 在 Windows 上会退到缓存目录，
    # 拷出来的 runtime 里根本没有解释器。
    root = python.parent.parent if python.parent.name == "bin" else python.parent
    if not _find_python(root):
        fail(f"运行时根目录中找不到解释器: {root}")
    return root


def site_packages_of(runtime: Path) -> Path:
    """定位运行时的 site-packages。

    macOS/Linux 版是 lib/pythonX.Y/site-packages，Windows 版是 Lib/site-packages。
    """
    if os.name == "nt":
        path = runtime / "Lib" / "site-packages"
    else:
        matches = sorted(runtime.glob("lib/python3.*/site-packages"))
        if not matches:
            fail(f"运行时中找不到 site-packages: {runtime}")
        path = matches[-1]
    path.mkdir(parents=True, exist_ok=True)
    return path


def install_deps(runtime: Path, site_packages: Path) -> None:
    """构建期把依赖装进运行时，供验证用。运行时不进包，这步只服务构建期自检。

    保留 pip：运行时外置后，运行时压缩包自带 pip（install_only 包含 pip），
    运行期壳用它做依赖检测与安装。构建期裁剪 pip 会让运行时缺 pip。
    """
    log("安装依赖（uv pip install --target）")
    python = _find_python(runtime)
    if python is None:
        fail(f"运行时中找不到解释器: {runtime}")
    env = {**os.environ}
    env.setdefault("UV_DEFAULT_INDEX", DEFAULT_INDEX)
    subprocess.run(
        [
            "uv", "pip", "install",
            "-r", str(ROOT / "requirements.txt"),
            "--target", str(site_packages),
            "--python", str(python),
        ],
        check=True,
        env=env,
    )


def prune_runtime(runtime: Path) -> None:
    """裁剪运行时里构建期验证不需要的东西（运行时不进包，这步只让验证更快）。"""
    stdlib = runtime / "lib" / f"python{PYTHON_VERSION.rsplit('.', 1)[0]}"
    if not stdlib.is_dir() and os.name == "nt":
        stdlib = runtime / "Lib"
    if stdlib.is_dir():
        for rel in ("ensurepip", "idlelib", "tkinter", "test", "turtledemo", "pydoc_data"):
            shutil.rmtree(stdlib / rel, ignore_errors=True)


def copy_code(output: Path) -> None:
    """源码与资源：code/ 下与仓库根同构，backend_entry.py 据此补 sys.path。"""
    log("拷贝源码")
    code = output / "code"
    code.mkdir(parents=True, exist_ok=True)
    shutil.copytree(
        ROOT / "backend-python" / "src",
        code / "src",
        ignore=shutil.ignore_patterns("__pycache__", "*.pyc", ".DS_Store"),
    )
    shutil.copy2(SPECS / "backend_entry.py", code / "backend_entry.py")
    # VERSION 随源码走：src/__init__.py 在运行时从上一级找 VERSION 作为版本真源；
    # 打包态 code/VERSION 与 code/src/ 同级，正好命中 here.parent.parent/VERSION。
    shutil.copy2(ROOT / "VERSION", code / "VERSION")
    # sitecustomize 随源码走：依赖外置后它不在 site-packages 里，由 backend_entry.py
    # 在导入 tqsdk 之前显式导入（见其 install_scipy_stub）。
    shutil.copy2(SPECS / "sitecustomize.py", code / "sitecustomize.py")


def generate_runtime_plan(output: Path, runtime_cache: Path) -> None:
    """生成运行时下载清单：URL + sha256 + 体积。

    sha256 与体积从真实资产计算。缓存压缩包避免每次构建都下载。
    """
    asset = PLATFORM_ASSETS[sys.platform]
    url = f"{PBS_BASE}/{asset}"
    cache_file = runtime_cache / asset

    if not cache_file.exists():
        log(f"下载运行时清单校验源（{asset}）")
        runtime_cache.mkdir(parents=True, exist_ok=True)
        tmp = cache_file.with_suffix(".part")
        urllib.request.urlretrieve(url, tmp)
        tmp.replace(cache_file)

    sha256 = hashlib.sha256(cache_file.read_bytes()).hexdigest()
    size = cache_file.stat().st_size

    plan = {
        "python": {
            "version": PYTHON_VERSION,
            "url": url,
            "sha256": sha256,
            "bytes": size,
            "top_level": "python",
        }
    }
    (output / "runtime-plan.json").write_text(
        json.dumps(plan, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    log(f"运行时清单: {asset} ({size / 1024 / 1024:.1f}M) sha256={sha256[:12]}...")


def generate_requirements(output: Path) -> None:
    """生成两份依赖清单：最小约束（主用）与精确锁定（回退基准）。

    - `requirements.txt`：只设下界 `>=已验证版本`，**不设上界**。用户机器上已有
      更高版本就不再重装，pip 的 `--upgrade` 也能装到满足要求的最新版。
    - `requirements.lock`：构建期锁定版本的 `==` 清单。去掉上界后最新版可能与
      应用不兼容，import 冒烟探针失败时壳用这份清单回退到已验证组合。

    scipy 显式排除：tqsdk 声明了它，pip 会当传递依赖装上（实测 99M），
    而 sitecustomize 已提供等价 stub。
    """
    skip = {"scipy"}
    floors: list[str] = []
    locks: list[str] = []
    for line in (ROOT / "requirements.txt").read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        m = re.match(r"^([A-Za-z0-9_.\-]+)==([0-9][^;]*)$", line)
        if not m:
            # 非 `==` 行原样进两份清单（当前清单全是锁定行，这里只是兜底）
            floors.append(line)
            locks.append(line)
            continue
        name, version = m.group(1), m.group(2)
        if name.lower() in skip:
            continue
        floors.append(f"{name}>={version}")
        locks.append(f"{name}=={version}")
    (output / "requirements.txt").write_text("\n".join(floors) + "\n", encoding="utf-8")
    (output / "requirements.lock").write_text("\n".join(locks) + "\n", encoding="utf-8")
    log(f"依赖清单 {len(floors)} 项（最小约束 + 精确锁定，已排除 scipy）")


def clean_pycache(path: Path) -> None:
    """清除 verify 阶段真实启动 import 重新生成的 pyc。"""
    for cache in path.rglob("__pycache__"):
        shutil.rmtree(cache, ignore_errors=True)
    for pyc in path.rglob("*.pyc"):
        pyc.unlink(missing_ok=True)


def dir_size(path: Path) -> str:
    total = sum(p.stat().st_size for p in path.rglob("*") if p.is_file())
    return f"{total / 1024 / 1024:.1f}M"


def verify(output: Path, runtime: Path) -> None:
    """真实启动一次后端模块导入，确保源码与依赖清单可行。

    运行时不进包，用构建期缓存的运行时做验证。只验证 import 链
    （tqsdk → pandas → scipy stub），不启动 RPC 服务。
    """
    log("验证后端可导入")
    python = _find_python(runtime)
    if python is None:
        fail(f"构建期运行时中找不到解释器: {runtime}")
    probe = (
        # 内存吃紧的机器（如 6G 的 Windows 开发虚拟机）上 OpenBLAS 默认按核数开线程会
        # 申请失败（Memory allocation still failed），验证阶段单线程即可。
        "import os;os.environ.setdefault('OPENBLAS_NUM_THREADS','1');"
        "import sys;"
        "sys.path.insert(0, sys.argv[1]);"
        "sys.path.insert(0, sys.argv[2]);"
        "import backend_entry;"
        "backend_entry.install_scipy_stub();"
        "import src.backend.__main__;"
        "import tqsdk;"
        "assert 'scipy' in sys.modules;"
        "print('后端导入链 OK')"
    )
    result = subprocess.run(
        # -X utf8：-E 会屏蔽 PYTHONIOENCODING，只能靠命令行开关让子进程按 UTF-8 输出
        [str(python), "-E", "-X", "utf8", "-c", probe,
         str(output / "code"), str(output / "code")],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if result.returncode != 0:
        print(result.stdout, file=sys.stderr)
        print(result.stderr, file=sys.stderr)
        fail("后端导入链验证失败")
    log(result.stdout.strip().splitlines()[-1])


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", default=str(ROOT / "build" / "backend"))
    parser.add_argument("--runtime-cache", default=str(ROOT / "build" / "py-runtime"))
    parser.add_argument("--skip-verify", action="store_true")
    args = parser.parse_args()

    output = Path(os.path.abspath(args.output))
    if output.exists():
        shutil.rmtree(output)
    output.mkdir(parents=True)

    runtime_cache = Path(os.path.abspath(args.runtime_cache))
    runtime = ensure_runtime(runtime_cache)
    site_packages = site_packages_of(runtime)
    install_deps(runtime, site_packages)
    prune_runtime(runtime)

    # 包内不再带运行时，只带源码与两份清单
    copy_code(output)
    generate_runtime_plan(output, runtime_cache)
    generate_requirements(output)

    if not args.skip_verify:
        verify(output, runtime)
    clean_pycache(output)

    log(f"完成: {output} ({dir_size(output)})")


if __name__ == "__main__":
    main()
