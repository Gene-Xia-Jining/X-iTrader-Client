# Windows 本机打包：Rust 壳（release）+ 后端拼装，封装 Windows 全量包。
#
# 产物只出 Windows：../X-iTrader-Client-{version}-Windows.zip（与 mac 的 .app 同位置，
# 本地更新源目录就是安装包所在目录，Windows 侧本地源认 zip）。
# 包内布局：根级 X-iTrader.exe（Rust 壳，静态 CRT 单 exe）+ backend\（code\ 源码
# + 清单）+ Assets\ + LICENSE.txt，与 CI 的 Assemble package 保持同一布局。
#
# macOS 侧打包见 build-mac.sh（只出 .app）。
#
# 用法: powershell -ExecutionPolicy Bypass -File build-windows.ps1
#       （PowerShell 7 用 pwsh -File build-windows.ps1；也可双击 build-windows.cmd）
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
# PowerShell 的 Set-Location 只改 PowerShell 自己的位置，不改 Win32 当前目录；
# 工具从 UNC 路径（如 \\Mac\Home\...）拉起时子进程会继承 UNC cwd，导致相对路径
# 解析成 UNC 并在网络共享上踩 uv/SMB 的坑，这里把 Win32 cwd 也钉到仓库根。
[Environment]::CurrentDirectory = $PSScriptRoot

# cargo 可能不在当前 shell 的 PATH（rustup 默认装到 %USERPROFILE%\.cargo\bin）
if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
    $cargoBin = Join-Path $env:USERPROFILE ".cargo\bin"
    if (Test-Path $cargoBin) { $env:Path = "$cargoBin;$env:Path" }
}
if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
    Write-Error "未找到 cargo，请先安装 Rust 工具链（rustup）"
    exit 1
}

$version = (Get-Content VERSION -Raw).Trim()

Write-Host "==> 拼装后端（backend-python/build.py）"
# 构建期运行时缓存：仓库在本地磁盘时沿用 build/py-runtime（CI 走同一路径做缓存）；
# 仓库在共享盘（Parallels 的 Z: 映射等 SMB 共享）上时，uv 在 SMB 上装依赖会因
# 硬链接/删除目录不支持而失败，改放本机 NTFS 目录。
$runtimeCache = "build/py-runtime"
try {
    $root = [System.IO.Path]::GetPathRoot($PSScriptRoot)
    $isNetwork = $root.StartsWith("\\") -or ([System.IO.DriveInfo]::new($root).DriveType -eq [System.IO.DriveType]::Network)
    if ($isNetwork) {
        $runtimeCache = Join-Path $env:LOCALAPPDATA "X-iTrader-Client\py-runtime"
    }
} catch { }
if (Get-Command uv -ErrorAction SilentlyContinue) {
    uv run --python 3.14 --no-project -- backend-python/build.py --output build/backend --runtime-cache $runtimeCache
} elseif (Get-Command python -ErrorAction SilentlyContinue) {
    python backend-python/build.py --output build/backend --runtime-cache $runtimeCache
} else {
    Write-Error "未找到 uv 或 python，无法拼装后端"
    exit 1
}
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
foreach ($p in @(
        "build/backend/code/src/entry.py",
        "build/backend/runtime-plan.json",
        "build/backend/requirements.txt",
        "build/backend/requirements.lock")) {
    if (-not (Test-Path $p)) { Write-Error "后端产物不完整，缺少 $p"; exit 1 }
}

Write-Host "==> 编译 Rust 壳（windows-rust）"
# 默认编译目标与 crt-static 统一写在 windows-rust/.cargo/config.toml（所有 cargo
# 调用共用，避免 IDE 与脚本的 RUSTFLAGS 不一致各存一份产物）；crt-static 让
# MSVC target 静态链接 CRT，单 exe 不依赖 VC++ 运行库。
# 进 windows-rust 目录再编译：rust-toolchain.toml 按当前目录向上查找来钉工具链版本。
Push-Location "windows-rust"
try {
    # 本机没装 Visual Studio / MSVC 构建工具时走 cargo-xwin：它下载 MSVC CRT/SDK
    # 的导入库并用 LLVM 的 clang-cl / lld-link / llvm-lib / llvm-rc 链接。
    if (Get-Command cargo-xwin -ErrorAction SilentlyContinue) {
        cargo xwin build --release --target x86_64-pc-windows-msvc
    } else {
        cargo build --release --target x86_64-pc-windows-msvc
    }
    $code = $LASTEXITCODE
} finally {
    Pop-Location
}
if ($code -ne 0) { exit $code }
$exe = "windows-rust/target/x86_64-pc-windows-msvc/release/X-iTrader.exe"
if (-not (Test-Path $exe)) { Write-Error "未找到 Rust 壳产物 $exe"; exit 1 }
$mb = [math]::Round((Get-Item $exe).Length / 1MB, 1)
Write-Host "X-iTrader.exe（Rust 单 exe）: $mb MB"

Write-Host "==> 组装 Windows 程序目录（build/pkg）"
$stage = "build/pkg"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
Copy-Item $exe "$stage/X-iTrader.exe" -Force
Copy-Item "build/backend" "$stage/backend" -Recurse -Force
# 应用图标候选（设置页 20 枚 + 托盘/任务栏切换用）
Copy-Item "windows-winui/Assets" "$stage/Assets" -Recurse -Force
# AGPL-3.0 第 4 节：分发目标码时须附带许可证副本
Copy-Item "LICENSE" "$stage/LICENSE.txt" -Force

# 自检：壳、后端源码与清单、图标资源齐备才算可发布
foreach ($p in @(
        "X-iTrader.exe",
        "backend/code/src/entry.py",
        "backend/runtime-plan.json",
        "backend/requirements.txt",
        "backend/requirements.lock")) {
    if (-not (Test-Path "$stage/$p")) { Write-Error "成果物缺少 $p"; exit 1 }
}
if (@(Get-ChildItem "$stage/Assets/app-icons" -Filter *.ico).Count -ne 20 -or
    @(Get-ChildItem "$stage/Assets/app-icons" -Filter *.png).Count -ne 20) {
    Write-Error "成果物缺少完整图标候选（应为 20 ICO + 20 PNG）"; exit 1
}

Write-Host "==> 打包 zip 到仓库上一级（与 .app 同位置）"
$outDir = Split-Path -Parent $PSScriptRoot
$zipName = "X-iTrader-Client-$version-Windows.zip"
$zipPath = Join-Path $outDir $zipName
$tmpZip = "$zipPath.tmp"
if (Test-Path $tmpZip) { Remove-Item -Force $tmpZip }
# -Path "$stage/*" 让 zip 根下直接是程序目录内容（解压即安装根）；
# 若多套一层目录，updater 的根级 X-iTrader.exe 校验会认不出来。
Compress-Archive -Path "$stage/*" -DestinationPath $tmpZip -Force
# 先写临时文件再改名替换，避免更新检查读到写了一半的包
Move-Item -Force $tmpZip $zipPath

Write-Host "完成: $zipPath"
