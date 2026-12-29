#requires -Version 5.1
<#
.SYNOPSIS
双号独立 Profile 一键秒切脚本（仅切换 9222 调试 Ego 窗口，不影响日常 Ego 与运行中的网关/ngrok）。
账号 1 -> %LOCALAPPDATA%\gemlatch-ego-profile
账号 2 -> %LOCALAPPDATA%\gemlatch-ego-profile-2
切换后自动持久化到 .runtime\active-ego-profile.txt，下次开机自启自动沿用当前账号。
#>
[CmdletBinding()]
param(
    [ValidateSet('1', '2', 'toggle')]
    [string]$Account = 'toggle',

    [int]$Port = 3006,

    [int]$CdpPort = 9222,

    [switch]$Foreground,

    [switch]$Force,

    [switch]$NotifyOnBlock
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$runtimeDir = Join-Path $repoRoot '.runtime'
New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null
$activeProfileFile = Join-Path $runtimeDir 'active-ego-profile.txt'
$logFile = Join-Path $runtimeDir 'autostart.log'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-SwitchLog([string]$Message) {
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    [IO.File]::AppendAllText($logFile, "[$ts] [switch-ego] $Message`r`n", $utf8NoBom)
}

function Show-BlockNotice([string]$Text) {
    if (-not $NotifyOnBlock) { return }
    try {
        $ws = New-Object -ComObject WScript.Shell
        [void]$ws.Popup($Text, 8, 'GemLatch 切换账号已取消', 48)
    } catch { }
}

# 1. 解析目标账号（1 或 2）
$currentSaved = '1'
if (Test-Path -LiteralPath $activeProfileFile -PathType Leaf) {
    $val = ([IO.File]::ReadAllText($activeProfileFile)).Trim()
    if ($val -in @('1', '2')) { $currentSaved = $val }
}
$targetAccount = if ($Account -eq 'toggle') {
    if ($currentSaved -eq '1') { '2' } else { '1' }
} else {
    $Account
}

$profile1 = Join-Path $env:LOCALAPPDATA 'gemlatch-ego-profile'
$profile2 = Join-Path $env:LOCALAPPDATA 'gemlatch-ego-profile-2'
$targetProfile = if ($targetAccount -eq '2') { $profile2 } else { $profile1 }
$isFirstRun = -not (Test-Path -LiteralPath (Join-Path $targetProfile 'Local State') -PathType Leaf)

# 2. 检查当前 9222 调试 Ego 是否已运行在目标账号 Profile 上
$debugEgoProcs = @(Get-CimInstance Win32_Process -Filter "Name = 'ego.exe'" -ErrorAction SilentlyContinue |
    Where-Object {
        $_.CommandLine -match ("--remote-debugging-port=$CdpPort(?:\s|$)") -or
        $_.CommandLine -match 'gemlatch-ego-profile(?:-2)?(?:"|\s|$)'
    })
$mainDebugProc = $debugEgoProcs | Where-Object { $_.CommandLine -match ("--remote-debugging-port=$CdpPort(?:\s|$)") } | Select-Object -First 1

$cdpOnline = $false
try {
    $v = Invoke-RestMethod -Uri "http://127.0.0.1:$CdpPort/json/version" -TimeoutSec 1 -Proxy $null
    if ($null -ne $v) { $cdpOnline = $true }
} catch { }

$alreadyOnTarget = $false
if ($cdpOnline -and $null -ne $mainDebugProc) {
    if ($targetAccount -eq '2') {
        $alreadyOnTarget = ($mainDebugProc.CommandLine -match 'gemlatch-ego-profile-2(?:"|\s|$)')
    } else {
        $alreadyOnTarget = ($mainDebugProc.CommandLine -match 'gemlatch-ego-profile(?:"|\s|$)') -and ($mainDebugProc.CommandLine -notmatch 'gemlatch-ego-profile-2(?:"|\s|$)')
    }
}

if ($alreadyOnTarget -and -not $Force) {
    [IO.File]::WriteAllText($activeProfileFile, "$targetAccount`r`n", $utf8NoBom)
    Write-SwitchLog "Already running on Account $targetAccount ($targetProfile); skipped restart."
    Write-Output (@{
        ok         = $true
        account    = $targetAccount
        profile    = $targetProfile
        restarted  = $false
        first_run  = $false
        cdp_port   = $CdpPort
    } | ConvertTo-Json -Compress)
    exit 0
}

# 3. 安全守卫：存在运行中任务时默认拒绝切号，避免打断在跑网页端任务
if (-not $Force) {
    try {
        $h = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/health" -TimeoutSec 2 -Proxy $null
        $activeCnt = if ($null -ne $h -and $null -ne $h.active_task_ids) { @($h.active_task_ids).Count } else { 0 }
        $inFlight = if ($null -ne $h -and $null -ne $h.in_flight_calls) { [int]$h.in_flight_calls } else { 0 }
        if ($activeCnt -gt 0 -or $inFlight -gt 0) {
            $msg = "检测到网关当前有 $activeCnt 个活跃任务 / $inFlight 个进行中调用，已中止切换账号以防打断任务。请等待任务结束后重试。"
            Write-SwitchLog "Blocked switch to Account $targetAccount (active=$activeCnt, in_flight=$inFlight)."
            Show-BlockNotice $msg
            Write-Output (@{ ok = $false; error = 'tasks_active'; active_tasks = $activeCnt; in_flight = $inFlight; message = $msg } | ConvertTo-Json -Compress)
            exit 11
        }
    } catch { }
}

[IO.File]::WriteAllText($activeProfileFile, "$targetAccount`r`n", $utf8NoBom)

# 4. 仅停止 9222 调试 Ego 进程树（严禁触碰日常 Ego 浏览器）
if ($debugEgoProcs.Count -gt 0) {
    Write-SwitchLog "Stopping debug Ego ($($debugEgoProcs.Count) process(es)) before switching to Account $targetAccount..."
    foreach ($proc in $debugEgoProcs) {
        try { Stop-Process -Id ([int]$proc.ProcessId) -Force -ErrorAction SilentlyContinue } catch { }
    }
    $waitSw = [Diagnostics.Stopwatch]::StartNew()
    while ($waitSw.Elapsed.TotalSeconds -lt 6) {
        $stillUp = $false
        try {
            $null = Invoke-RestMethod -Uri "http://127.0.0.1:$CdpPort/json/version" -TimeoutSec 1 -Proxy $null
            $stillUp = $true
        } catch { }
        if (-not $stillUp) { break }
        Start-Sleep -Milliseconds 200
    }
}

# 5. 启动目标账号 Profile 的调试 Ego（首次自动前台弹出便于登录；已登录账号自动最小化不打扰）
$startScript = if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'start-ego-cdp.ps1') -PathType Leaf) {
    Join-Path $PSScriptRoot 'start-ego-cdp.ps1'
} else {
    Join-Path $PSScriptRoot 'start-chrome.ps1'
}
$launchArgs = @{
    CdpPort    = $CdpPort
    ProfileDir = $targetProfile
    Url        = 'https://gemini.google.com/app?hl=en'
}
if ($Foreground -or $isFirstRun) {
    $launchArgs['Foreground'] = $true
}

Write-SwitchLog "Starting Account $targetAccount ($targetProfile, firstRun=$isFirstRun, foreground=$([bool]($Foreground -or $isFirstRun)))..."
& $startScript @launchArgs *>&1 | ForEach-Object {
    Write-SwitchLog ("  [ego-cdp] " + [string]$_)
}

Write-SwitchLog "Switched to Account $targetAccount successfully."
Write-Output (@{
    ok         = $true
    account    = $targetAccount
    profile    = $targetProfile
    restarted  = $true
    first_run  = $isFirstRun
    foreground = [bool]($Foreground -or $isFirstRun)
    cdp_port   = $CdpPort
} | ConvertTo-Json -Compress)
