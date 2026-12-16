#Requires -RunAsAdministrator
<#
.SYNOPSIS
  以管理员权限静默安装 .NET Desktop Runtime 与 Windows App SDK 运行时。

.DESCRIPTION
  由 bootstrap.ps1 在检测到运行时缺失后通过 Start-Process -Verb RunAs 拉起，
  因此本脚本自身以管理员身份运行，全程静默（无控制台窗口、无确认弹窗）。

  安装件下载到临时目录并校验后才执行：
    - .NET：读官方 releases metadata 动态发现 channel（8.0）最新稳定补丁版，
      取其中的 installer URL + SHA512 校验；发现失败则回退清单里固定版本。
    - WASDK：微软未提供可编程获取的可信 installer 哈希，固定用清单里已核实
      sha256 的 2.5.1；真机不兼容时改清单 URL+sha256 即可上下退。

  校验值全部来自清单或官方 metadata，防止下载被篡改或指向错误版本。
  安装结果写入临时目录的 result.json，供非提权的 bootstrap.ps1 读取：
    ok=true   两个运行时都已就绪（或本来就已装好）
    ok=false  安装失败，message 里是可展示给用户的失败原因

  注意：本脚本必须保持"运行时已就绪则直接返回成功"的幂等性——UAC 提权后
  再次检测有可能发现另一个进程已经装好了，此时不应重复安装。
#>

param(
    [Parameter(Mandatory = $true)]
    [string] $PlanPath,

    [Parameter(Mandatory = $true)]
    [string] $ResultPath
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'  # Invoke-WebRequest 在 PS5.1 下会刷进度条且慢

<#
  只在结束时写一次结果。先写 .tmp 再 Move-Item 原子替换，避免 bootstrap 读到
  写了一半的 JSON（WriteAllText 是先截断再写，非原子）。进度不走这个文件——
  提权安装是静默的，bootstrap 侧只等 UAC 与安装结束，无需逐帧进度。
#>
function Write-Result([bool] $Ok, [string] $Message) {
    $payload = @{ ok = $Ok; message = $Message } | ConvertTo-Json -Compress
    $tmp = $ResultPath + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $payload, [System.Text.Encoding]::UTF8)
    Move-Item -LiteralPath $tmp -Destination $ResultPath -Force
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
    # MSIX 版本号是完整 2.5.1.0。auto-initializer 用 MddBootstrapInitialize2 按
    # 编译 major.minor（0x00020005）精确匹配 + minVersion 下界，所以必须：
    #   (a) 版本 major.minor == 2.5（不是任意 2.x，2.6/2.7 都不行）
    #   (b) 版本 >= 最低要求（2.5.1.0）
    # 只认 Framework 包，不能"任一包匹配就通过"。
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
        return $false
    }
}

<#
  动态发现 .NET channel 最新稳定版的 Desktop Runtime x64 installer。
  返回 @{ url; hash; hashAlgorithm; version }，失败返回 $null（由调用方回退固定版）。
  releases-index.json → 找 channel-version == 目标 channel 的 releases.json URL
  → releases[0].windowsdesktop.files 里找 name == windowsdesktop-runtime-win-x64.exe。
  metadata 的 hash 字段是 SHA512（官方 release-metadata 约定）。
#>
function Discover-DotnetInstaller([object] $Discover, [string] $Channel) {
    if (-not $Discover -or -not $Discover.enabled) { return $null }
    try {
        $index = Invoke-RestMethod -Uri ([string] $Discover.releasesIndexUrl) -UseBasicParsing
        $channelEntry = $index.'releases-index' | Where-Object { $_.'channel-version' -eq $Channel } | Select-Object -First 1
        if ($null -eq $channelEntry) { return $null }
        $details = Invoke-RestMethod -Uri ([string] $channelEntry.'releases.json') -UseBasicParsing
        $release = $details.releases | Select-Object -First 1
        $file = $release.windowsdesktop.files |
            Where-Object { $_.name -eq 'windowsdesktop-runtime-win-x64.exe' } | Select-Object -First 1
        if ($null -eq $file -or -not $file.url -or -not $file.hash) { return $null }
        return @{
            url           = [string] $file.url
            hash          = [string] $file.hash
            hashAlgorithm = if ($Discover.hashAlgorithm) { [string] $Discover.hashAlgorithm } else { 'SHA512' }
            version       = [string] $release.'release-version'
        }
    } catch {
        return $null
    }
}

function Download-And-Verify([string] $Url, [string] $Hash, [string] $Algorithm, [string] $Destination, [int64] $ExpectedBytes) {
    # 下载到临时文件，校验哈希（与清单/metadata 一致）和大小后才交给 installer。
    Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing

    $actual = (Get-FileHash -Algorithm $Algorithm -Path $Destination).Hash.ToLowerInvariant()
    $expected = ([string] $Hash).ToLowerInvariant()
    if ($actual -ne $expected) {
        throw "安装件校验失败（$Algorithm 不匹配），请检查网络后重试。"
    }
    if ($ExpectedBytes -gt 0 -and (Get-Item $Destination).Length -ne $ExpectedBytes) {
        throw "安装件大小与清单不符，请检查网络后重试。"
    }
}

try {
    if (-not (Test-Path $PlanPath)) { throw "包内缺少运行时清单：$PlanPath" }
    $plan = Get-Content -Raw -Encoding UTF8 -Path $PlanPath | ConvertFrom-Json

    $needDotnet = -not (Test-DotnetRuntime ([string] $plan.dotnet.minimumVersion))
    $needWasdk  = -not (Test-WasdkRuntime ([string] $plan.wasdk.frameworkPackagePrefix) ([string] $plan.wasdk.minimumFrameworkVersion))

    if ($needDotnet -or $needWasdk) {
        $work = Join-Path $env:TEMP ("xtrader-runtime-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $work | Out-Null
        try {
            if ($needDotnet) {
                $dotnetExe = Join-Path $work 'windowsdesktop-runtime.exe'
                $discovered = Discover-DotnetInstaller $plan.dotnet.discover ([string] $plan.dotnet.channel)
                $args = '/install /quiet /norestart'

                if ($null -ne $discovered) {
                    # 动态发现的最新版：用 metadata 的 SHA512 校验，不强制大小（新版本大小未知）
                    Download-And-Verify $discovered.url $discovered.hash ([string] $discovered.hashAlgorithm) $dotnetExe 0
                } else {
                    # 发现失败回退清单固定版：SHA256 + 大小双重校验
                    $fb = $plan.dotnet.fallbackInstaller
                    Download-And-Verify ([string] $fb.url) ([string] $fb.sha256) 'SHA256' $dotnetExe ([int64] $fb.bytes)
                    $args = [string] $fb.arguments
                }

                $p = Start-Process -FilePath $dotnetExe -ArgumentList $args -Wait -PassThru -NoNewWindow
                # .NET installer: 0 = 成功, 3010 = 成功但需要重启
                if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) {
                    throw ".NET 运行环境安装失败（退出码 $($p.ExitCode)），请手动安装 .NET 8 Desktop Runtime 后重试。"
                }
            }

            if ($needWasdk) {
                $wasdkExe = Join-Path $work 'WindowsAppRuntimeInstall.exe'
                $wi = $plan.wasdk.installer
                Download-And-Verify ([string] $wi.url) ([string] $wi.sha256) 'SHA256' $wasdkExe ([int64] $wi.bytes)
                $p = Start-Process -FilePath $wasdkExe -ArgumentList ([string] $wi.arguments) -Wait -PassThru -NoNewWindow
                # WASDK installer: 0 = 成功，非 0 多为权限或企业策略问题
                if ($p.ExitCode -ne 0) {
                    $hex = '0x{0:X8}' -f $p.ExitCode
                    throw "界面运行环境安装失败（退出码 $hex）。若提示权限不足或被企业策略禁止，请联系管理员。"
                }
            }
        } finally {
            try { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        }
    }

    # 安装后复检，确认真的就绪再返回成功；复检不过不给"假成功"。
    if (-not (Test-DotnetRuntime ([string] $plan.dotnet.minimumVersion))) {
        throw ".NET 运行环境安装后仍未检测到，请重启电脑后重试。"
    }
    if (-not (Test-WasdkRuntime ([string] $plan.wasdk.frameworkPackagePrefix) ([string] $plan.wasdk.minimumFrameworkVersion))) {
        throw "界面运行环境安装后仍未检测到，请重启电脑后重试。"
    }

    Write-Result $true "运行环境已就绪"
} catch {
    $msg = $_.Exception.Message
    Write-Result $false $msg
    exit 1
}
