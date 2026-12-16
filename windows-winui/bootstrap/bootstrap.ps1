<#
.SYNOPSIS
  Windows 壳的启动引导器：检测 .NET / Windows App SDK 运行时，缺则提权安装，最后启动壳。

.DESCRIPTION
  壳本身是 .NET WinUI 程序，系统没装 .NET 时 X-iTrader.exe 根本起不来，
  所以"检测并装运行时"必须放在壳之外。本脚本用 PowerShell（系统自带，不依赖 .NET）
  承担这一步，是对齐 mac「先检查运行环境、缺则按需安装」的 Windows 对应实现。

  流程：
    1. 检测 .NET 8 Desktop Runtime 与 WASDK 2.x 框架包是否满足清单要求；
    2. 齐备 → 直接启动 X-iTrader.exe（绝大多数情况走这条，无 UAC、无等待）；
    3. 缺失 → 通过 Start-Process -Verb RunAs 拉起 install-runtimes.ps1（弹一次 UAC），
       等待安装完成并读回结果，成功后再以**非提权**身份启动壳。
       壳不会以管理员身份常驻：提权安装子进程结束即退出，启动壳的是本非提权进程。

  用户入口是包根级的「启动 X-iTrader.cmd」，它以 -WindowStyle Hidden 调起本脚本；
  看不到控制台黑窗，但缺运行时时 Windows 自己会弹 UAC（这是预期的）。

  失败提示用 Windows 原生消息框（MessageBox）弹出，不静默卡死。
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Add-Type -AssemblyName System.Windows.Forms

function Show-Message([string] $Text, [string] $Caption) {
    [System.Windows.Forms.MessageBox]::Show(
        $Text, $Caption, [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
}

function Compare-Version([string] $Actual, [string] $Minimum) {
    try {
        return ([version] $Actual) -ge ([version] $Minimum)
    } catch {
        return $false
    }
}

function Test-DotnetRuntime([string] $Minimum) {
    $dotnet = Get-Command dotnet.exe -ErrorAction SilentlyContinue
    if ($null -eq $dotnet) { return $false }
    $lines = & $dotnet.Source --list-runtimes 2>$null
    foreach ($line in $lines) {
        if ($line -match 'Microsoft\.WindowsDesktop\.App\s+(\d+\.\d+\.\d+)') {
            if (Compare-Version $Matches[1] $Minimum) { return $true }
        }
    }
    return $false
}

function Test-WasdkRuntime([string] $FrameworkPrefix, [string] $MinimumVersion) {
    # 框架包 Identity.Name 是 Microsoft.WindowsAppRuntime.2（major 在名字里），
    # MSIX 版本号是完整的 2.5.1.0。auto-initializer 用 MddBootstrapInitialize2 按
    # 编译时的 major.minor（0x00020005）精确匹配 + minVersion 下界，所以必须：
    #   (a) 名字匹配且版本 major.minor == 2.5（不是任意 2.x，2.6/2.7 都不行）
    #   (b) 版本 >= 最低要求（2.5.1.0）
    # 只认 Framework 包，不能"任一包匹配就通过"（只装 Main/Singleton 仍会崩）。
    $min = [version] $MinimumVersion
    try {
        $framework = Get-AppxPackage -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -eq $FrameworkPrefix -or $_.Name -like ($FrameworkPrefix + '-*') }
        foreach ($p in $framework) {
            $v = [version] $p.Version
            if ($v.Major -eq $min.Major -and $v.Minor -eq $min.Minor -and $v -ge $min) {
                return $true
            }
        }
        return $false
    } catch {
        # Server Core / 精简版 Windows 上 Get-AppxPackage 可能不可用，
        # 此时不能据此判定"已安装"，继续走安装流程。
        return $false
    }
}

try {
    $root = Split-Path -Parent $PSScriptRoot          # 包根级（X-iTrader.exe 所在目录）
    $planPath = Join-Path $PSScriptRoot 'shell-runtime-plan.json'
    $shellExe = Join-Path $root 'X-iTrader.exe'
    # 提权安装进程把结果写到这个临时文件，本进程读取后删除。
    # 放在临时目录而非包内，避免全量更新替换目录时被占用或误删。
    $resultPath = Join-Path $env:TEMP "xtrader-runtime-result-$PID.json"
    Remove-Item $resultPath -Force -ErrorAction SilentlyContinue

    if (-not (Test-Path $planPath)) { throw "包内缺少运行时清单：$planPath" }
    if (-not (Test-Path $shellExe)) { throw "包内缺少壳程序：$shellExe（安装包可能不完整）" }
    $plan = Get-Content -Raw -Encoding UTF8 -Path $planPath | ConvertFrom-Json

    $hasDotnet = Test-DotnetRuntime ([string] $plan.dotnet.minimumVersion)
    $hasWasdk = Test-WasdkRuntime ([string] $plan.wasdk.frameworkPackagePrefix) ([string] $plan.wasdk.minimumFrameworkVersion)

    if (-not ($hasDotnet -and $hasWasdk)) {
        $installer = Join-Path $PSScriptRoot 'install-runtimes.ps1'

        # 提权传参用 -EncodedCommand：把调用命令整体做 UTF-16LE base64，彻底绕开
        # -ArgumentList 的命令行分词（路径含空格时手动加引号会被 cmdlineToArgvW
        # 错误解析，是 PowerShell 5.1 的经典坑）。
        $call = "& '" + $installer.Replace("'", "''") + "'" +
                " -PlanPath '" + $planPath.Replace("'", "''") + "'" +
                " -ResultPath '" + $resultPath.Replace("'", "''") + "'"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($call))

        # -Verb RunAs 会弹 UAC；用户拒绝时 Start-Process 抛异常，这里转成友好提示。
        try {
            $proc = Start-Process -FilePath 'powershell.exe' -Verb RunAs -Wait -PassThru `
                -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded)
        } catch {
            Show-Message "安装运行环境需要管理员权限。请在 UAC 弹窗中点「是」，或手动安装 .NET 8 与 Windows App SDK 运行时后重试。`n`n$($_.Exception.Message)" '需要管理员权限'
            exit 1
        }

        if (-not (Test-Path $resultPath)) {
            Show-Message "运行环境安装未完成，未生成结果。请重试或检查安全软件是否拦截。" '启动失败'
            exit 1
        }
        $result = Get-Content -Raw -Encoding UTF8 -Path $resultPath | ConvertFrom-Json
        Remove-Item $resultPath -Force -ErrorAction SilentlyContinue
        if (-not $result.ok) {
            Show-Message "运行环境准备失败：`n$($result.message)" '启动失败'
            exit 1
        }
    }

    # 运行时齐备，以非提权身份启动壳。-WorkingDirectory 用包根级，
    # 与后端 updater.py 的"安装根 = X-iTrader.exe 父目录"假设一致。
    Start-Process -FilePath $shellExe -WorkingDirectory $root
} catch {
    Show-Message "启动失败：$($_.Exception.Message)" 'X-iTrader'
    exit 1
}
