项目说明

> 这是 iTrader 智能交易系统，使用 Python + TqSdk。
>
> 使用 ./DESIGN.md 作为设计参考。

职责

> 客户端负责：
>
> > 向服务器提交交易品种
> > 获取服务器交易信号
> > 按服务器目标仓位通过 TqSdk 调仓（开仓 / 平仓）
> > 查询并展示账户资金、持仓、委托、成交
> > 使用 SQLite 记录信号执行状态与历史成交
>
> 客户端不负责策略计算。
>

TqSdk 的实际职责

> * **交易执行**：`TargetPosTask` 以 ACTIVE 追价把持仓调到信号的目标手数，持续推进
>   `wait_update` 直到 `get_position` 确认到位才算成功；超时或拒单判失败并撤单。
> * **账户数据**：读取资金 / 持仓 / 委托 / 成交，另有按账户常驻的监听会话推送快照；
>   当日成交会沉淀到本地 SQLite（`trade_history`），支持跨交易日按时间区间查询。
> * **行情元信息**（不做策略计算）：`quote.trading_time` 用于非交易时段门控，
>   `quote.last_price` / `volume_multiple` 用于持仓估值与合约乘数，
>   `quote.underlying_symbol` 用于把主连换成可下单的实际合约。
> * **K 线行情**（模拟页行情区，直连天勤不走服务器）：`get_kline_serial` 订阅主连
>   K 线（`KlineWatcher` 常驻纯行情 TqAuth 会话），只取 OHLCV 原始数据用于界面展示，
>   经 `klines.subscribe` RPC + `klines` 事件推给壳。
> * **认证与连通**：`TqAuth` 登录快期权限账户、启动前交易网关预探测、
>   `TqApi` 握手校验账户权限。
>
> 客户端不计算指标、不重复实现服务器策略；K 线只取原始 OHLCV 用于展示，
> 叠加层只画本账户自己的成交（开仓价线 / 成交点 / 逐笔明细），不画策略线。
>

技术栈

> Python
> TqSdk
> SQLite

平台支持：

> macOS .app
> Windows .exe

规则

> 交易方向由服务器决定。
> 实际交易价格使用客户端实时市场价格（`TargetPosTask` 追价成交，不使用服务器信号价）。
> 主连（`KQ.m@` / `KQ.i@`）只能看行情，下单前必须换成 `underlying_symbol` 的实际合约。
> 交易成功 = 持仓到位；单次 `wait_update` 不代表成交，拒单判定只认本次新产生的委托。
> 不要在客户端重复实现服务器策略。
> 同一个交易信号不要重复执行。
> SQLite 用于记录信号及执行状态。
> 修改交易逻辑后必须进行验证。
> 保持 macOS / Windows 兼容。
> 不要为了小功能引入复杂架构或不必要的依赖。

## 依赖管理

> * 依赖以 `requirements.txt` 为唯一来源（锁定版本，含全部直接依赖与传递依赖）。
> * 不要创建或恢复 `pyproject.toml`，不要引入 poetry / `pip install .` 等包管理工具。
> * 开发态建环境用 uv：`uv venv .venv --python 3.14` + `uv pip install -r requirements.txt`（`.venv` 内也可 `pip install -r requirements.txt`）。
> * 构建期允许用 uv（下载 Python 运行时、往**构建期缓存运行时**的 site-packages 装依赖做导入校验，该运行时位于 `build/py-runtime`、不进包）；uv 只存在于 `build.sh`/`specs/build_backend.py` 与 CI，产物与运行时均不含 uv。

## 构建

> * `./build.sh` 执行 macOS `.app` 打包（SwiftUI 壳 + 嵌入式 Python 后端组装），产物位于仓库上一级：`../X-iTrader-Client.app`。打包在同级隐藏目录 `.X-iTrader-Client.staging` 里完成，签名校验通过后才移到发布位置——发布位置就是更新源，而更新流程不校验签名，打包中途出现的半成品会被原样装走（与服务端同一处理）。
> * 后端不再用 PyInstaller 冻结，改由 `specs/build_backend.py` 拼装：源码外置 + 两份声明文件。产物为 `build/backend/{code/, runtime-plan.json, requirements.txt}`——**运行时与依赖都不在包内**，只带「下载地址 + sha256 + 体积」与「依赖区间约束」两份清单。构建期 `uv python install` 下载的运行时缓存在 `build/py-runtime`，只用于装依赖做导入链校验，不拷进产物。
> * 壳的启动命令是 `<共享运行时>/bin/python3.X -E -X pycache_prefix=<数据根>/pycache code/backend_entry.py`（Windows 为 `python.exe -E code\backend_entry.py`），解释器按版本号探测、不硬编码。**不带 `-s`**：依赖装在解释器的标准 user site 里，`-s` 会关掉用户级 site-packages 导致后端 import 失败。macOS 带 `-X pycache_prefix` 是为了把字节码缓存引到包外：Python 默认把 `.pyc` 写回源码旁的 `__pycache__`，等于往签过名的包里加文件，装好一运行签名校验就不过。这一项只能放在解释器启动参数上（`-E` 会忽略 `PYTHONPYCACHEPREFIX` 环境变量）。Windows 没有代码签名封印，因此不需要该项。
> * `./build_dmg.sh` 把该 `.app` 封装成可分发的 `../X-iTrader-Client-{version}-Mac.dmg`（拖拽安装布局，需先跑 `build.sh`）。本地验证更新不需要它。
> * CI（`.github/workflows/build.yml`）在 push main 时自动构建并发布 Release：macOS 发 `X-iTrader-Client-{version}-Mac.dmg`，Windows 发 `X-iTrader-Client-{version}-Windows.zip`，另在仅 src 变化时发全平台共用的 `x-itrader-client-{version}-src.zip` 补丁包。
> * 客户端自动更新（`src/infrastructure/updater.py`）：GitHub 源 macOS 走 dmg（hdiutil 挂载 + ditto 提取）、Windows 走 zip；**本地源 macOS 只认 `.app` 目录（ditto 复制），不扫 dmg**（历史 dmg 会遮住刚打包的新版本）。补丁包恒为 zip，替换的是 `backend/code/src`。
> * 打包态判定统一用 `paths.is_packaged()`（环境标记 `ITRADER_PACKAGED=1`，由 `backend_entry.py` 设置），**不要再用 `sys.frozen` / `sys._MEIPASS`**——嵌入运行时下两者都不存在。

## 启动与验证顺序（本地排查 / 验收）

> 「先跑壳，壳跑起来之后再检查依赖」——运行环境是**壳的职责**，不是先决条件。排查启动问题时严格按这个顺序，不要反过来先手工验证依赖：
>
> 1. **先起壳**：直接执行 `../X-iTrader-Client.app/Contents/MacOS/X-iTrader-Client`。**不要 `open -a` 同名 app**——LaunchServices 会把同名包重定向到 `/Applications` 那份，跑起来的不是刚打的包。
> 2. **起之前先 `pkill`**：`pkill -f "X-iTrader-Client.app/Contents/MacOS/X-iTrader-Client"` + `pkill -f "Contents/Resources/backend/code/backend_entry.py"`（`/Applications` 那份也一并清）。`BackendProcess.connectOrStart()` 见到 `data/backend.json` 里 pid 还活着就**直接复用不 spawn**，旧后端没杀掉，新壳等于白跑。
> 3. **壳自己过环境**：`AppState.start()` 先 `environment.check()`（`EnvironmentInstaller`：探测解释器 → `pip install --dry-run --report` 判断缺不缺依赖），`phase == .ready` 才 `reconnect()` 连后端。未就绪时主界面被 `EnvironmentSetupOverlay` 盖住（见到「需要安装运行环境」就是没就绪）。
> 4. **壳连后端**：`connectOrStart()` 读/写 `~/.X-iTrader-Client/data/backend.json`，握手成功后 `refreshAll()`。
> 5. **再看依赖结论**：判断依据就是界面有没有那层遮罩 + `phase`，不必先手工跑 pip。
>
> 需要独立复核依赖时（比如怀疑壳的判定），才照第 3 步用同一份清单复现：
> `<共享运行时>/bin/python3.14 -E -m pip install --dry-run --no-deps --report /tmp/r.json --index-url https://pypi.tuna.tsinghua.edu.cn/simple -r <包内>/backend/requirements.txt`，然后读报告的 `install` 数组（**退出码恒为 0，不能据此判断**）。
>
> 探活用裸 TCP（不是 HTTP）：`data/backend.json` 取 `port`/`token`，首行发 `{"token":"..."}` 握手，收到 `{"ok":true,...}` 再发 `{"id":1,"method":"app.status","params":{}}`。常用方法见 `src/backend/service.py` 的 `build_routes`。

## 文档

> * 项目文档只有两份：应用内「用户手册」（`shell/Sources/iTrader/Help/DocModels.swift` 的 `HelpContent`）与「系统设计」（同文件 `DesignContent`），入口在顶栏「⋯」菜单。**不再维护 `doc/REQUIREMENTS.md`**——该文件已删除，内容已并入这两份。
> * 改完代码需要沉淀说明时，写进这两份，不要新建 markdown 需求文档。
> * 双端文案必须**逐字一致**：Windows 侧在 `shell-windows/Views/DocContent.cs`，改完两端要同步并比对字符串。
> * 分流：面向用户的操作写「用户手册」，架构、约束、异常与恢复写「系统设计」；纯本地排查流程（如打包验证）写在本文档，不塞进用户手册。
> * 原 `doc/` 下的参考资料（`FUTURES-PRODUCTS.md`、`POSITION-SIZING.md`、`SHINNY-PRODUCT-LINE.md`）已整合进上述两份应用内文档并删除，`doc/` 目录已清空；面向用户的期货知识与产品设计约束见应用内「用户手册 → 期货知识」「系统设计 → 仓位管理 / 设计边界」。

## 收尾流程

> * 完成代码改动后默认自动收尾：升 `src/__init__.py` 的 `__version__`（补丁位 +1，0→99 后进位）→ `git commit` → `./build.sh`。
> * 本地只跑 `./build.sh`；不跑 `build_dmg.sh`、不推送、不打 tag、不发 Release（这些需用户明确要求）。
> * 纯问答 / 纯调研未改代码时不提交、不打包。

## Windows 壳（WinUI 3）

> * 源码在 `shell-windows/`（C# / .NET 8 的 WinUI 3 工程 `X-iTrader.Shell.csproj`），与 mac 的 SwiftUI 壳平级，同样只做「后端进程管理 + RPC 通信 + 界面」，不含交易逻辑。
> * 发布形态为 **unpackaged + 自包含**（`SelfContained=true` + `WindowsAppSDKSelfContained=true`）：.NET 8 运行时与 Windows App SDK 原生库都打进产物，目标机**无需安装任何运行环境**，解压双击即用；不再随包分发 `安装运行环境.cmd`，根目录 `README.txt` 是面向用户的说明。
> * 自包含模式下 SDK 会自动关闭 bootstrapper 并启用 UndockedRegFreeWinUI，因此不再存在 Windows App Runtime 版本线精确匹配的问题。`Microsoft.WindowsAppSDK.Runtime` 只用于框架依赖部署，自包含时**不引用**（引用它会带进 onnxruntime / DirectML 等无关大文件）。
> * 体积控制：自包含的硬成本是 .NET 运行时（约 70MB）+ WASDK 原生库（约 52MB）。配置层面只做了两件事——用 `SatelliteResourceLanguages` 裁掉非中英文附属程序集，以及在自包含拷贝前排除 WinUI 的 86 种语言 `.mui` 资源（保留 zh-CN / zh-TW / en-us）。`PublishReadyToRun` / `PublishSingleFile` / `PublishTrimmed` 均未开启：前两者不减小体积，后者 WinUI 3 官方不支持。
> * 分发包布局：根级 `X-iTrader.exe`（壳）+ `backend\code\`（源码）+ `backend\` 下两份清单（`runtime-plan.json` / `requirements.txt`），壳的运行时文件散落在根级与子目录。**Python 运行时与依赖都在包外**（`%APPDATA%\uv\python\` 与解释器的标准 user site），由壳首次启动时安装。**安装根靠根级 `X-iTrader.exe` 定位**（`updater.py` 的 `app_install_root()`），不是靠后端入口脚本的父目录——后端已在 `backend\code\` 下。
> * 本地 macOS 无法构建 `net8.0-windows`，Windows 壳的编译与运行只能靠 CI（`windows-latest`）验证。
> * 已知限制：Windows 的**全量**自更新会因目录被占用（壳与后端都在安装目录内且正在运行）而失败，`src` 差量更新不受影响；后续需改为延迟替换或壳侧更新。

