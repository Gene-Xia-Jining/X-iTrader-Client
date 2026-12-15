"""iTrader 智能交易系统。

版本号真源是仓库根的 VERSION 文件。打包脚本、CI、关于对话框都从这里读取；
本模块在运行时从 VERSION 读出，保证后端与壳、构建链版本一致。
"""

import pathlib


def _read_version() -> str:
    # 打包态下 VERSION 随 code/ 一起分发到 backend-python/src 的同级，
    # 因此先查包内位置，再回退到包外根目录（开发态）。
    here = pathlib.Path(__file__).resolve().parent
    candidates = [
        here.parent / "VERSION",           # 打包态 code/VERSION（与 src/ 同级）
        here.parent.parent / "VERSION",   # 仓库根（开发态 VERSION）
        here / "VERSION",                  # src 包内 VERSION（兜底）
    ]
    for path in candidates:
        if path.is_file():
            return path.read_text(encoding="utf-8").strip()
    return "0.0.0"


__version__ = _read_version()
