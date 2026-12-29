#requires -Version 5.1
<#
.SYNOPSIS
Windows 静默自启与幂等恢复脚本模板（放在 <GEMLATCH_HOME>\scripts\ 下使用）。
自动拉起 GemLatch 网关（-EnableDelegate -EnableWebLead -MaxGlobalWorkers 4）+ ngrok 隧道 + 最小化 Ego 9222，
并在网关空闲时清理多余闲置旧标签页。
#>
[CmdletBinding()]
param(
    [string]$Workspace = $env:GEMINI_MCP_WORKSPACE,
    [int]$BootDelaySec = 0,
    [int]$MaxRetries = 6,
    [int]$RetryIntervalSec = 15,
    [int]$Port = 3006,
    [int]$CdpPort = 9222,
    [ValidateRange(1, 8)]
    [int]$MaxGlobalWorkers = 4
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$runtimeDir = Join-Path $repoRoot '.runtime'
New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null
$logFile = Join-Path $runtimeDir 'autostart.log'
$lastWsFile = Join-Path $runtimeDir 'last-workspace.txt'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-AutoLog([string]$Message) {
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    [IO.File]::AppendAllText($logFile, "[$ts] $Message`r`n", $utf8NoBom)
}

function Test-GatewayAndNgrokReady {
    try {
        $health = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/health" -TimeoutSec 2 -Proxy $null
        if ($null -eq $health -or $health.status -ne 'ok' -or -not [bool]$health.delegate) {
            return $false
        }
        $hasWebLead = ($null -ne $health.PSObject.Properties['web_lead']) -and [bool]$health.web_lead
        if (-not $hasWebLead) {
            return $false
        }
        $tunnels = Invoke-RestMethod -Uri 'http://127.0.0.1:4040/api/tunnels' -TimeoutSec 2 -Proxy $null
        if ($null -eq $tunnels -or $null -eq $tunnels.tunnels) { return $false }
        $hasHttps = @($tunnels.tunnels | Where-Object { $_.proto -eq 'https' -and [string]$_.public_url -match '^https://' }).Count -gt 0
        return $hasHttps
    } catch {
        return $false
    }
}

Write-AutoLog "Autostart invoked (BootDelaySec=$BootDelaySec, MaxRetries=$MaxRetries)."

if ($BootDelaySec -gt 0) {
    Write-AutoLog "Waiting $BootDelaySec seconds for Windows desktop & network..."
    Start-Sleep -Seconds $BootDelaySec
}

if ([string]::IsNullOrWhiteSpace($Workspace)) {
    if (Test-Path -LiteralPath $lastWsFile -PathType Leaf) {
        $saved = ([IO.File]::ReadAllText($lastWsFile)).Trim()
        if (-not [string]::IsNullOrWhiteSpace($saved) -and (Test-Path -LiteralPath $saved -PathType Container)) {
            $Workspace = $saved
        }
    }
    if ([string]::IsNullOrWhiteSpace($Workspace)) {
        $Workspace = Split-Path -Parent $repoRoot
    }
}

if (Test-GatewayAndNgrokReady) {
    Write-AutoLog "Gateway (127.0.0.1:$Port) and ngrok tunnel are already active; skipping gateway restart."
} else {
    $started = $false
    for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
        Write-AutoLog "Starting GemLatch gateway + ngrok (attempt $attempt/$MaxRetries, workspace=$Workspace)..."
        try {
            $leadKeyDir = Join-Path $env:LOCALAPPDATA 'gemlatch-keys'
            New-Item -ItemType Directory -Path $leadKeyDir -Force | Out-Null
            $leadKeyPath = Join-Path $leadKeyDir 'lead.key'
            & (Join-Path $PSScriptRoot 'start.ps1') -Workspace $Workspace -EnableDelegate -EnableWebLead -LeadKeyFile $leadKeyPath -Tunnel ngrok -MaxGlobalWorkers $MaxGlobalWorkers -RedactUrl *>&1 | ForEach-Object {
                Write-AutoLog ("  [start.ps1] " + [string]$_)
            }
            if (Test-GatewayAndNgrokReady) {
                $started = $true
                Write-AutoLog "Gateway + ngrok started and verified on attempt $attempt."
                break
            }
        } catch {
            Write-AutoLog ("Attempt $attempt failed: " + $_.Exception.Message)
        }
        if ($attempt -lt $MaxRetries) {
            Write-AutoLog "Retrying in $RetryIntervalSec seconds..."
            Start-Sleep -Seconds $RetryIntervalSec
        }
    }
    if (-not $started) {
        Write-AutoLog "ERROR: Gateway + ngrok failed after $MaxRetries attempts."
        exit 1
    }
}

$egoScript = if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'start-ego-cdp.ps1') -PathType Leaf) {
    Join-Path $PSScriptRoot 'start-ego-cdp.ps1'
} else {
    Join-Path $PSScriptRoot 'start-chrome.ps1'
}
$activeProfileFile = Join-Path $runtimeDir 'active-ego-profile.txt'
$activeAccount = '1'
if (Test-Path -LiteralPath $activeProfileFile -PathType Leaf) {
    $savedAcc = ([IO.File]::ReadAllText($activeProfileFile)).Trim()
    if ($savedAcc -in @('1', '2')) { $activeAccount = $savedAcc }
}
$egoProfile = if ($activeAccount -eq '2') {
    Join-Path $env:LOCALAPPDATA 'gemlatch-ego-profile-2'
} else {
    Join-Path $env:LOCALAPPDATA 'gemlatch-ego-profile'
}
Write-AutoLog "Ensuring debug Ego browser (Account $activeAccount, CDP $CdpPort, profile=$egoProfile) is running..."
try {
    & $egoScript -CdpPort $CdpPort -ProfileDir $egoProfile -Url 'https://gemini.google.com/app?hl=en' *>&1 | ForEach-Object {
        Write-AutoLog ("  [ego-cdp] " + [string]$_)
    }
    # 网关完全空闲时自动清理多余闲置旧 Gemini 标签页（保留最新 1 个），降低偶发 CDP 500 概率
    try {
        $h = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/health" -TimeoutSec 2 -Proxy $null
        $activeCount = if ($null -ne $h -and $null -ne $h.active_task_ids) { @($h.active_task_ids).Count } else { 0 }
        $inFlight = if ($null -ne $h -and $null -ne $h.in_flight_calls) { [int]$h.in_flight_calls } else { 0 }
        if ($null -ne $h -and $h.status -eq 'ok' -and $activeCount -eq 0 -and $inFlight -eq 0) {
            $tabs = @(Invoke-RestMethod -Uri "http://127.0.0.1:$CdpPort/json" -TimeoutSec 2 -Proxy $null | Where-Object { $_.type -eq 'page' })
            if ($tabs.Count -gt 2) {
                $closed = 0
                foreach ($tab in ($tabs | Select-Object -Skip 1)) {
                    try {
                        Invoke-RestMethod -Uri ("http://127.0.0.1:$CdpPort/json/close/" + $tab.id) -TimeoutSec 2 -Proxy $null | Out-Null
                        $closed++
                    } catch { }
                }
                if ($closed -gt 0) {
                    Write-AutoLog "Pruned $closed idle Ego CDP tab(s) while gateway idle (kept 1)."
                }
            }
        }
    } catch { }
    Write-AutoLog "Autostart completed successfully."
} catch {
    Write-AutoLog ("Ego browser startup warning: " + $_.Exception.Message)
    exit 1
}
