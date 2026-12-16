"""scipy.stats 的最小 stub，避免 pip 把 ~99M 的 scipy 真身装进用户环境。

tqsdk/tafunc.py 顶层 `from scipy import stats`，但仅有的两处用法
（stats.norm.cdf / stats.norm.pdf）位于期权定价的私有函数里，客户端不会调用。
依赖清单因此不含 scipy，改由本文件提供等价实现。

自运行时与依赖外置后，本文件不再位于任何 site-packages 中，site.py 不会自动
加载它；由同目录的 entry.py（`from src import sitecustomize`）在导入 tqsdk 之前显式导入。

与服务端 specs/sitecustomize.py 同源：两端都只调 TqApi/TargetPosTask 的
下单与行情路径，不触发期权定价。
"""

import math
import sys
import types

try:
    import scipy.stats  # noqa: F401
except ImportError:
    import numpy as np

    class _Norm:
        """scipy.stats.norm 的最小替代（只用 cdf / pdf）。"""

        @staticmethod
        def cdf(x):
            arr = np.asarray(x, dtype=float)
            return 0.5 * (1.0 + np.vectorize(math.erf)(arr / math.sqrt(2.0)))

        @staticmethod
        def pdf(x):
            arr = np.asarray(x, dtype=float)
            return np.exp(-0.5 * arr * arr) / math.sqrt(2.0 * math.pi)

    stats = types.ModuleType("scipy.stats")
    stats.norm = _Norm()
    scipy = types.ModuleType("scipy")
    scipy.stats = stats
    sys.modules["scipy"] = scipy
    sys.modules["scipy.stats"] = stats
