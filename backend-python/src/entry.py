"""生产启动入口：在共享 Python 运行时下拉起后端。

运行时与依赖都在包外（见 backend-python/build.py 与壳的 RuntimeEnvironment）：
- 解释器：uv 的标准位置（macOS `~/.local/share/uv/python/`，Windows `%APPDATA%/uv/python/`）
- 依赖：解释器自身的 user site

壳以 `<python> -E -X pycache_prefix=<数据根>/pycache <本文件>` 启动，因此
user site 自动在 sys.path 里（没有 `-s`），无需在这里手工加路径。

其中 -X pycache_prefix 把字节码缓存引到数据根：往签过名的包里写 .pyc 会让签名
失效。它只能放在解释器启动参数上——-E 会忽略 PYTHONPYCACHEPREFIX 环境变量，
而在这个文件里设 sys.pycache_prefix 已经太晚。

本文件做两件事：把包含 `src/` 的目录放进模块搜索路径（使 `import src` 可解析），
然后在导入 tqsdk 之前显式补上 scipy stub，最后以完整包路径导入 src.backend.__main__
并运行。数据根 chdir、日志等在 __main__ 里统一处理，与开发态走同一条代码路径。

包内布局（macOS 与 Windows 同构，仅相对 .app / 程序目录的位置不同）：

    backend/
      code/      src/ 源码（含本文件 entry.py + sitecustomize.py）+ VERSION
      runtime-plan.json   运行时下载地址 + sha256
      requirements.txt    依赖的区间约束
"""

import os
import sys
from pathlib import Path

# 壳用 -E 启动（忽略 PYTHONPATH 等环境变量），搜索路径只能在这里补：
# 本文件位于 src/ 内，`import src` 需要 src/ 的父目录（打包态为 code/、开发态为
# backend-python/）在 path 上，因此取本文件的上两级目录。
_HERE = Path(__file__).resolve().parent.parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))


def install_scipy_stub() -> None:
    """补上 scipy.stats 的最小实现。

    tqsdk 顶层 `from scipy import stats`，但客户端只调 TqApi/TargetPosTask，
    不触发期权定价。依赖清单因此不含 scipy（pip 会因 tqsdk 声明而装上 99M 真身），
    由 src/sitecustomize.py 提供等价 stub。

    依赖外置后 sitecustomize 不在任何 site-packages 里，site.py 不会自动执行它，
    必须在这里、且早于 tqsdk 导入之前手动跑一次。
    """
    try:
        import scipy.stats  # noqa: F401  真 scipy 已装（开发态 .venv）就不动
    except ImportError:
        from src import sitecustomize  # noqa: F401  该模块导入时即完成 stub 注册


def main() -> None:
    # 打包标记：替代 sys.frozen 判定（嵌入运行时不是 frozen 进程）
    os.environ["ITRADER_PACKAGED"] = "1"
    install_scipy_stub()

    import importlib

    importlib.import_module("src.backend.__main__").main()


if __name__ == "__main__":
    main()
