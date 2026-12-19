# Windows 本机打包：WinUI 壳（dotnet publish 框架依赖）+ 后端拼装，封装 Windows 全量包。
#
# 产物只出 Windows：../X-iTrader-Client-{version}-Windows.zip（与 mac 的 .app 同位置，
# 本地更新源目录就是安装包所在目录，Windows 侧本地源认 zip）。
# 包内布局：根级 X-iTrader.exe（引导器）+ X-iTrader-Shell.exe（WinUI 壳）+ X-iTrader-Shell.dll
# + 依赖 DLL + shell-runtime-plan.json（引导器读取的清单）+ Backend-Python\（code\ 源码 + 清单）
# + Assets\ + LICENSE.txt。
# 壳是全框架依赖：包内不带 .NET / Windows App SDK 运行时。用户日常只双击根级
# X-iTrader.exe：引导器检测运行环境（已有则复用、缺则提权安装），就绪后静默拉起
# X-iTrader-Shell.exe。与 CI 的 Windows 构建步骤保持同一布局（见 .github/workflows/build.yml）。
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

# dotnet 可能不在当前 shell 的 PATH，先按系统标准安装位置兜底找一次
if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
    foreach ($candidate in @(
            (Join-Path $env:ProgramFiles "dotnet\dotnet.exe"),
            (Join-Path ${env:ProgramFiles(x86)} "dotnet\dotnet.exe"),
            (Join-Path $env:LOCALAPPDATA "Programs\dotnet\dotnet.exe"))) {
        if ($candidate -and (Test-Path $candidate)) {
            $env:Path = "$(Split-Path -Parent $candidate);$env:Path"
            break
        }
    }
}
if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
    Write-Error "未找到 dotnet，请先安装 .NET 8 SDK"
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

Write-Host "==> 发布 WinUI 壳（dotnet publish，框架依赖）"
# 框架依赖：.NET / Windows App SDK 运行时不进包，由根级引导器 X-iTrader.exe 每次启动检测安装。
# -r win-x64 与 -p:Platform=x64 不能省：csproj 钉了 RuntimeIdentifier/Platforms，
# 缺 -r 会报 NETSDK1031；不要覆盖 SelfContained（csproj 已是 false）。
$shellOut = "build/shell"
if (Test-Path $shellOut) { Remove-Item -Recurse -Force $shellOut }
dotnet publish windows-winui/X-iTrader.Shell.csproj `
    -c Release -r win-x64 -p:Platform=x64 -p:Version=$version --self-contained false -o $shellOut
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
if (-not (Test-Path "$shellOut/X-iTrader-Shell.exe")) { Write-Error "未找到壳产物 $shellOut/X-iTrader-Shell.exe"; exit 1 }
$mb = [math]::Round((Get-Item "$shellOut/X-iTrader-Shell.exe").Length / 1MB, 1)
Write-Host "X-iTrader-Shell.exe（WinUI 框架依赖壳）: $mb MB"

Write-Host "==> 编译 C++ 引导器 X-iTrader.exe（MSVC，静态 CRT）"
# 用 vswhere 找 VS2022 的 vcvars64.bat，经临时 bat 一次性设好 MSVC 环境再调 cl；
# vcvars 设置的环境只在那个 cmd 进程内有效，不能在 PowerShell 里直接 call。
$vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
$vsDir = ""
if (Test-Path $vswhere) {
    # 取第一条非空输出并强制转成单行字符串：vswhere 输出是字符串数组，
    # 若保留成数组，后续 'call "' + $vcvars + '"' 在 PowerShell 里会做数组拼接
    # （A + 数组 = 数组），把 bat 的 call 行拆成多行（cmd 报 '"' / 'C:\Program' is not recognized）。
    $first = @(& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
        -property installationPath 2>$null) |
        ForEach-Object { "$_".Trim() } | Where-Object { $_ -ne "" } | Select-Object -First 1
    if ($first) { $vsDir = [string]$first }
}
$vcvars = if ($vsDir) { [string](Join-Path $vsDir "VC\Auxiliary\Build\vcvars64.bat") } else { "" }
# 再兜一层：保证 vcvars 是单行字符串（不含 CR/LF）
$vcvars = ("$vcvars" -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" } | Select-Object -First 1)
# 强制转成 .NET string：若上面结果为数组（PowerShell 常见陷阱），后面的字符串拼接会
# 把它拆成多行写进 bat（见下方 $callVcvarsLine 的说明）
$vcvars = [string]"$vcvars"
if (-not $vcvars -or $vcvars -match "[\r\n]" -or -not (Test-Path $vcvars)) {
    Write-Error "未找到 MSVC vcvars64.bat（需 VS2022 + C++ 桌面开发工作负载）"; exit 1
}
$setupOut = "build/setup"
New-Item -ItemType Directory -Force -Path $setupOut | Out-Null
$setupExe = Join-Path $PWD "$setupOut\X-iTrader.exe"
$src = Join-Path $PWD "windows-winui\setup\Setup.cpp"
# 图标资源：引导器是日常双击入口，须内嵌 app.ico（rc.exe 把 ICO 编进 exe）
$rc = Join-Path $PWD "windows-winui\setup\setup.rc"
$buildBat = Join-Path $PWD "$setupOut\build.bat"
# C++/WinRT 头在 Windows SDK 的 cppwinrt 子目录下（vcvars 默认 INCLUDE 不含它），
# 必须显式加 /I。%WindowsSdkDir%/WindowsSDKVersion 由 vcvars 设置，必须写成独立
# 一行（与 call vcvars 分开），cmd 才会在 call 之后才展开它们。
# 注意：一律用字符串插值（"..."），不要用 '...' + $var 拼接——PowerShell 里
# 「字符串 + 数组」得到的是数组，会把一整行拆成多行写进 bat（曾把 call 行拆成
# call " / 路径 / " 三行，cmd 报 '"' / 'C:\Program' is not recognized）。
$callVcvarsLine = "call `"$vcvars`""
# 先单独用 rc.exe 编资源（图标），再把 .res 交给 cl 一起链接。不走 cl 直吃 .rc：
# cl 编 .rc 时产物落点不可控，单独 rc /fo 更明确。 /I 指向 Assets，setup.rc 里只写 app.ico。
$assetsDir = Join-Path $PWD "windows-winui\Assets"
$resFile = Join-Path $setupOut "setup.res"
$rcLine = "rc /nologo /I `"$assetsDir`" /fo `"$resFile`" `"$rc`""
# /await：C++/WinRT 的协程支持需要（配合源码里 _SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS
# 避免新 STL 的 STL1011 弃用错误）。/Fo：obj 输出到 build/setup，别落仓库根。
# /SUBSYSTEM:WINDOWS 必须放在 /link 之后（cl 不认时只报 D9002 并忽略）；
# 源码定义了 wWinMain，即使不写也会默认 WINDOWS 子系统，这里显式放 /link 后更清楚。
$clLine = "cl /nologo /utf-8 /EHsc /std:c++17 /O2 /MT /bigobj /await /DUNICODE /D_UNICODE " +
          "/I `"%WindowsSdkDir%Include\%WindowsSDKVersion%cppwinrt`" " +
          "/Fo:`"$setupOut\\`" /Fe:`"$setupExe`" `"$src`" `"$resFile`" " +
          "shell32.lib advapi32.lib winhttp.lib bcrypt.lib user32.lib ole32.lib windowsapp.lib " +
          "/link /SUBSYSTEM:WINDOWS"
$batLines = @(
    '@echo off',
    $callVcvarsLine,
    'if errorlevel 1 (echo [bat] vcvars failed & exit /b 1)',
    'echo [bat] WindowsSdkDir=%WindowsSdkDir%',
    'echo [bat] WindowsSDKVersion=%WindowsSDKVersion%',
    $rcLine,
    'if errorlevel 1 (echo [bat] rc failed & exit /b 1)',
    $clLine,
    'exit /b %errorlevel%'
)
# 断言每行都是单个字符串（不是被拆开的数组），否则直接把问题暴露在构建日志里
foreach ($ln in $batLines) {
    if ($ln -is [array]) {
        Write-Error "build.bat 行被拼接成数组（PowerShell 字符串+数组陷阱）：$($ln -join ' | ')"; exit 1
    }
}
$batText = ($batLines -join "`r`n") + "`r`n"
[System.IO.File]::WriteAllText($buildBat, $batText, [System.Text.Encoding]::ASCII)
Write-Host "--- build.bat ---"
Write-Host $batText
Write-Host "--- end build.bat ---"
# 用 ProcessStartInfo.Arguments 传参（不能用 ArgumentList：那属性只在 .NET Core+
# 存在，Windows PowerShell 5.1 会报 PropertyNotFound；本机 build-windows.cmd 走的
# 正是 5.1）。cmd /c "路径" 时 bat 路径加引号即可，cmd 自己会去掉外层引号。
$psi = [System.Diagnostics.ProcessStartInfo]::new()
$psi.FileName = "cmd.exe"
$psi.UseShellExecute = $false
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.Arguments = '/c "' + $buildBat + '"'
$proc = [System.Diagnostics.Process]::Start($psi)
# 异步读 stdout/stderr 再 WaitForExit，避免管道缓冲区写满时输出阻塞造成死锁
$outTask = $proc.StandardOutput.ReadToEndAsync()
$errTask = $proc.StandardError.ReadToEndAsync()
$proc.WaitForExit()
$stdout = $outTask.GetAwaiter().GetResult()
$stderr = $errTask.GetAwaiter().GetResult()
if ($stdout) { Write-Host $stdout }
if ($stderr) { Write-Host $stderr }
$setupExit = $proc.ExitCode
Remove-Item -Force $buildBat -ErrorAction SilentlyContinue
if ($setupExit -ne 0 -or -not (Test-Path $setupExe)) {
    Write-Error "X-iTrader.exe（引导器）编译失败 (exit=$setupExit)"; exit 1
}
Write-Host "X-iTrader.exe（引导器）编译完成: $([math]::Round((Get-Item $setupExe).Length / 1KB, 1)) KB"

Write-Host "==> 组装 Windows 程序目录（build/pkg）"
$stage = "build/pkg"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
# 壳的整个 publish 输出（exe + dll + 依赖 + Assets 图标等）
Copy-Item "$shellOut/*" $stage -Recurse -Force
Copy-Item "build/backend" "$stage/Backend-Python" -Recurse -Force
# 根级引导器 X-iTrader.exe：用户日常双击的入口，每次启动先检测运行环境
# （.NET/WASDK 已有则复用、缺则提权安装），就绪后静默拉起 X-iTrader-Shell.exe。
# 清单只拷 JSON（C++ 引导器读取）。
Copy-Item $setupExe "$stage/X-iTrader.exe" -Force
# 过渡兼容副本：≤0.7.84 的旧壳自更新时，从安装根复制 Setup.exe 到 %TEMP% 执行
# --apply（旧 UpdateService 硬编码该名）。新包不再有旧版安装器，把引导器另存一份
# 为 Setup.exe 即可让旧壳照常升级——引导器本就带 --apply 分支，替换后旧壳拉起的
# X-iTrader.exe 就是新版引导器。等线上旧版本都升完再删这一项。
Copy-Item $setupExe "$stage/Setup.exe" -Force
Copy-Item "windows-winui/bootstrap/shell-runtime-plan.json" "$stage/shell-runtime-plan.json" -Force
Copy-Item "windows-winui/scripts/README.txt" "$stage/README.txt" -Force
# AGPL-3.0 第 4 节：分发目标码时须附带许可证副本
Copy-Item "LICENSE" "$stage/LICENSE.txt" -Force

# 自检：引导器、壳、运行时清单、后端源码与清单、图标资源齐备才算可发布
foreach ($p in @(
        "X-iTrader.exe",
        "X-iTrader-Shell.exe",
        "X-iTrader-Shell.dll",
        "shell-runtime-plan.json",
        "Backend-Python/code/src/entry.py",
        "Backend-Python/runtime-plan.json",
        "Backend-Python/requirements.txt",
        "Backend-Python/requirements.lock")) {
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
