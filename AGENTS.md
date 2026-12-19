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
> * 构建期允许用 uv（下载 Python 运行时、往**构建期缓存运行时**的 site-packages 装依赖做导入校验，该运行时位于 `build/py-runtime`、不进包）；uv 只存在于 `build.sh`/`backend-python/build.py` 与 CI，产物与运行时均不含 uv。

## 构建

> * 构建按平台拆成两份脚本，各出各的产物、互不交叉：mac 执行 `./build-mac.sh`，**只出** macOS `.app`（SwiftUI 壳 + 嵌入式 Python 后端组装），产物位于仓库上一级：`../X-iTrader-Client.app`。打包在同级隐藏目录 `.X-iTrader-Client.staging` 里完成，签名校验通过后才移到发布位置——发布位置就是更新源，而更新流程不校验签名，打包中途出现的半成品会被原样装走（与服务端同一处理）。
> * 后端不再用 PyInstaller 冻结，改由 `backend-python/build.py` 拼装：源码外置 + 两份声明文件。产物为 `build/backend/{code/, runtime-plan.json, requirements.txt}`——**运行时与依赖都不在包内**，只带「下载地址 + sha256 + 体积」与「依赖区间约束」两份清单。构建期 `uv python install` 下载的运行时缓存在 `build/py-runtime`，只用于装依赖做导入链校验，不拷进产物。
> * 壳的启动命令是 `<共享运行时>/bin/python3.X -E -X pycache_prefix=<数据根>/pycache code/src/entry.py`（Windows 为 `python.exe -E code\src\entry.py`），解释器按版本号探测、不硬编码。**不带 `-s`**：依赖装在解释器的标准 user site 里，`-s` 会关掉用户级 site-packages 导致后端 import 失败。macOS 带 `-X pycache_prefix` 是为了把字节码缓存引到包外：Python 默认把 `.pyc` 写回源码旁的 `__pycache__`，等于往签过名的包里加文件，装好一运行签名校验就不过。这一项只能放在解释器启动参数上（`-E` 会忽略 `PYTHONPYCACHEPREFIX` 环境变量）。Windows 没有代码签名封印，因此不需要该项。
> * 本机（Windows，主要开发机）执行 `build-windows.ps1`（或双击 `build-windows.cmd`），**只出** Windows 全量包：拼装后端 → `dotnet publish windows-winui/X-iTrader.Shell.csproj`（`-r win-x64 -p:Platform=x64 --self-contained false`，框架依赖，不带 .NET/WASDK 运行时）→ MSVC 编译 `windows-winui/setup/Setup.cpp` 出 `build/setup/X-iTrader.exe`（原生 C++ 引导器，静态 CRT；图标由 `setup.rc` 经 rc.exe 编进 exe）→ 组装程序目录（根级 `X-iTrader.exe` 引导器 + `X-iTrader-Shell.exe` + `X-iTrader-Shell.dll` + 依赖 DLL + `shell-runtime-plan.json` + `Backend-Python/` + `Assets/` + `LICENSE.txt`）→ `../X-iTrader-Client-{version}-Windows.zip`，与 `.app` 同位置——本地更新源目录就是安装包所在目录，Windows 侧本地源认 zip。需要 .NET 8 SDK + VS2022 C++ 工具链（vswhere/vcvars64 定位）；`windows-rust/` 仅留源码、不再编译。CI 的 Windows 任务复用同一份脚本（另经 `actions/setup-dotnet` 装 8.0.x）。
> * 仓库在共享盘（Parallels 的 Z: 映射）上时有两个坑已在脚本里绕开：`backend-python/build.py` 用 `os.path.abspath` 而非 `Path.resolve()`（后者把映射盘解析成 `\\Mac\Home\...` UNC，Python `sys.path` 不支持 UNC、uv 在 UNC 上装依赖也报错）；构建期运行时缓存放本机 NTFS `%LOCALAPPDATA%\X-iTrader-Client\py-runtime`（uv 在 SMB 上硬链接/删目录失败），仓库在本地盘则仍是 `build/py-runtime`。另外 `verify` 探针里设了 `OPENBLAS_NUM_THREADS=1`，避免 6G 内存的 Windows 虚拟机导入 numpy/scipy 时 OpenBLAS 申请内存失败。
> * 本地 macOS 侧只出 `.app`，**不产 dmg**：dmg 由 CI 在 `Package macOS` 步骤内直接封装（ditto + hdiutil，拖拽安装布局）。仓库里没有 `build_dmg.sh`，本地验证更新也不需要 dmg。
> * CI（`.github/workflows/build.yml`）在 push main 时自动构建并发布 Release：macOS 发 `X-iTrader-Client-{version}-Mac.dmg`，Windows 发 `X-iTrader-Client-{version}-Windows.zip`。**不产 src 补丁包**，所有更新都走全量包。
> * 客户端自动更新（壳侧实现，后端已不参与）：mac 在 `mac-swift/Sources/iTraderCore/UpdateService.swift`，Windows 在 `windows-winui/Core/UpdateService.cs`。GitHub 源 macOS 走 dmg（hdiutil 挂载 + ditto 提取）、Windows 走 zip；**本地源 macOS 只认 `.app` 目录（ditto 复制），不扫 dmg**（历史 dmg 会遮住刚打包的新版本）；本地源默认 `~/Desktop/Dev/X-iTrader`，可用 `ITRADER_UPDATE_SOURCE` 覆盖。macOS 由壳在包内 rename→move 替换 `.app` 后 `open -n` 拉起新壳；Windows 由壳把根级引导器 `X-iTrader.exe` 复制到 `%TEMP%` 后以 `--apply <staging> --root <安装根>` 启动临时副本，等旧壳（`X-iTrader-Shell.exe`）退出后完成目录替换并拉起新引导器（再由它拉起新壳）。
> * 打包态判定统一用 `paths.is_packaged()`（环境标记 `ITRADER_PACKAGED=1`，由 `src/entry.py` 设置），**不要再用 `sys.frozen` / `sys._MEIPASS`**——嵌入运行时下两者都不存在。

## 启动与验证顺序（本地排查 / 验收）

> 「先跑壳，壳跑起来之后再检查依赖」——运行环境是**壳的职责**，不是先决条件。排查启动问题时严格按这个顺序，不要反过来先手工验证依赖：
>
> 1. **先起壳**：直接执行 `../X-iTrader-Client.app/Contents/MacOS/X-iTrader-Client`。**不要 `open -a` 同名 app**——LaunchServices 会把同名包重定向到 `/Applications` 那份，跑起来的不是刚打的包。
> 2. **起之前先 `pkill`**：`pkill -f "X-iTrader-Client.app/Contents/MacOS/X-iTrader-Client"` + `pkill -f "Contents/Resources/backend/code/src/entry.py"`（`/Applications` 那份也一并清）。`BackendProcess.connectOrStart()` 见到 `data/backend.json` 里 pid 还活着就**直接复用不 spawn**，旧后端没杀掉，新壳等于白跑。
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
> * 双端文案必须**逐字一致**：Windows 侧在 `windows-winui/Views/DocContent.cs`，改完两端要同步并比对字符串。
> * 分流：面向用户的操作写「用户手册」，架构、约束、异常与恢复写「系统设计」；纯本地排查流程（如打包验证）写在本文档，不塞进用户手册。
> * 原 `doc/` 下的参考资料（`FUTURES-PRODUCTS.md`、`POSITION-SIZING.md`、`SHINNY-PRODUCT-LINE.md`）已整合进上述两份应用内文档并删除，`doc/` 目录已清空；面向用户的期货知识与产品设计约束见应用内「用户手册 → 期货知识」「系统设计 → 仓位管理 / 设计边界」。

## 收尾流程

> * 完成代码改动后默认自动收尾：升根级 `VERSION`（补丁位 +1，0→99 后进位；壳与后端都从这里读版本）→ `git commit` → 在本机（Windows）执行 `build-windows.ps1` 出 Windows zip（mac 改动则在 mac 执行 `./build-mac.sh` 出 `.app`）。
> * 本机 Windows 只跑 `build-windows.ps1`（只出 Windows zip），mac 只跑 `./build-mac.sh`（只出 `.app`，不出 dmg）；不推送、不打 tag、不发 Release（这些需用户明确要求）。
> * 纯问答 / 纯调研未改代码时不提交、不打包。

## Windows 壳（WinUI 3）

> * 源码在 `windows-winui/`（C# / .NET 8 的 WinUI 3 工程 `X-iTrader.Shell.csproj`），与 mac 的 SwiftUI 壳平级，同样只做「后端进程管理 + RPC 通信 + 界面」，不含交易逻辑。
> * 发布形态为 **unpackaged + 全框架依赖**（`SelfContained=false` + `WindowsAppSDKSelfContained=false`）：包体只带壳与根级引导器 `X-iTrader.exe`，不带 .NET / WASDK 运行时，体积从 ~66MB 降到约 1MB。**用户日常只双击根级 `X-iTrader.exe`**：它是原生 C++ 引导器（`windows-winui/setup/Setup.cpp`，WinUI 壳本身叫 `X-iTrader-Shell.exe`，由 `AssemblyName` 决定），每次启动都检测已有可运行的 .NET/WASDK——有则复用、缺则提权下载安装（弹一次 UAC）——**就绪后静默拉起壳，不弹任何提示**（装完也直接拉起壳）。壳已在运行时再次双击，会多起一个壳进程、由单实例机制唤起已有窗口后退出。壳起来后仍按原链路检测/安装后端 Python 运行时。
> * 框架依赖必须引用 `Microsoft.WindowsAppSDK.Runtime`（NuGet 包约 169MB，但 MSIX 只在 `tools/MSIX/` 供 `AppxPackageRegistration` 用，unpackaged publish **不会**拷进产物，只是 NuGet 缓存占用）。它强制校验三个组件版本与 2.5.1 版本线精确匹配（WinUI 2.3.9 / Foundation 2.3.12 / InteractiveExperiences 2.1.9），升级须一并调整。`<WindowsPackageType>None</WindowsPackageType>` 会自动启用 WASDK bootstrapper auto-initializer。`RollForward=Major` 让 8.x 及更高主版本都能运行，尽量复用系统已有运行时。**不要显式设 `RuntimeFrameworkVersion`**——带 Windows SDK 版本的 TFM 下它会让 `Microsoft.Windows.SDK.NET.Ref` 解析到不存在的 8.0.0（NU1102，实测 CI 失败）。
> * 一次性安装器的配置在 `windows-winui/bootstrap/shell-runtime-plan.json`（纯声明式，随包分发到根级）：**检测门槛用可运行最低版本**（.NET ≥8.0.0、WASDK 2.5.x ≥2.5.1.0），必须下载时 .NET 读官方 release metadata 动态装最新稳定补丁版（SHA512 校验，失败回退清单固定版），WASDK 因微软无可编程可信哈希而固定 2.5.1（sha256 已核实；真机不兼容改清单 URL+sha256 即可上下退）。引导器 `X-iTrader.exe` 用 WinHTTP 下载 + BCrypt 校验、`ShellExecuteEx("runas")` 提权自举、`CreateProcess` 跑静默安装器并在结束时复检；不再依赖 PowerShell。**检测必须多来源**（0.7.88 起）：.NET 桌面运行时按「注册表 `HKLM\SOFTWARE\dotnet\Setup\InstalledVersions\x64\{sharedhost,sdk}` → 安装目录 `shared\Microsoft.WindowsDesktop.App\<版本>` → `dotnet --list-runtimes`」三路任一命中即通过；WASDK 按「当前用户 MSIX 包（`FindPackagesForUser("")`）→ 机器级注册表 `HKLM\SOFTWARE\Microsoft\WindowsAppRuntime\InstalledVersions`」两路。只用单一来源会误判「装完仍检测不到」（用户级安装、PATH 未生效、UAC 提权到另一账户都会漏）。清单 `shell.executable` 填的是壳名 `X-iTrader-Shell.exe`（当前无人消费，仅作声明）。CI 已删除原 Trim mui 步骤（框架依赖产物无 `.mui`）。
> * 分发包布局：根级 `X-iTrader.exe`（引导器，日常入口）+ `X-iTrader-Shell.exe`（WinUI 壳）+ `shell-runtime-plan.json`（清单）+ `Backend-Python\code\`（源码）+ `Backend-Python\` 下清单。**安装根靠根级「引导器 + 壳」同时存在定位**（壳侧 `UpdateService.InstallRoot()` 与 `Setup.cpp` 的 `--root` 参数；全量包校验也要求两者都在）。全量更新后拉起根级引导器 `X-iTrader.exe`，由它过一遍环境检测再拉起新壳。Python 运行时与依赖仍在包外，由壳首次启动时安装。
> * 本地 macOS 无法构建 `net8.0-windows`，Windows 壳的编译与运行只能靠 CI（`windows-latest`）验证；C++ 引导器 `X-iTrader.exe` 的编译（MSVC + rc.exe 图标资源）与提权/安装/拉起壳流程也只能靠 CI + 真机验证。
> * Windows 全量自更新已改为壳侧延迟替换：壳把根级引导器 `X-iTrader.exe` 复制到 `%TEMP%` 后以临时副本启动（`--apply <staging> --root <安装根>`），执行替换的进程不在安装目录内，等旧壳 `X-iTrader-Shell.exe` 退出后 rename→move 替换并拉起新引导器（再拉起新壳），绕开运行中 exe 被系统锁定的限制。**等待的映像名必须是 `X-iTrader-Shell.exe` 而不是 `X-iTrader.exe`**——临时副本自身就是 `X-iTrader.exe`，等它等于等自己（死等 30 秒超时）；`Setup.cpp` 的 `--apply` 分支承担该替换。`Setup.cpp` 的替换流程只能靠 CI + 真机验证。

