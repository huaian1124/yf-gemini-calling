#requires -Version 5.1
<#
.SYNOPSIS
零本地模型轮次消耗的 GemLatch Swarm 批次长等待脚本。
提交 batch_submit 后通过异步 run_command 运行本脚本，在本地每 PollIntervalSec 秒查询一次
gemlatch task batch-status --summary，直到批次终态或需人工介入时一次性输出紧凑 JSON 并退出。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BatchId,

    [string]$GemlatchExe = '',

    [int]$Port = 3006,

    [int]$CdpPort = 9222,

    [ValidateRange(2, 30)]
    [int]$PollIntervalSec = 5,

    [ValidateRange(30, 3600)]
    [int]$MaxWaitSec = 900,

    [switch]$NoPruneTabs
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

if ([string]::IsNullOrWhiteSpace($GemlatchExe)) {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $GemlatchExe = if (-not [string]::IsNullOrWhiteSpace($env:GEMLATCH_BIN)) {
        $env:GEMLATCH_BIN
    } else {
        Join-Path $repoRoot 'gemlatch.exe'
    }
}
if (-not (Test-Path -LiteralPath $GemlatchExe -PathType Leaf)) {
    throw "gemlatch.exe not found at: $GemlatchExe (pass -GemlatchExe or set GEMLATCH_BIN)"
}

function Prune-IdleEgoTabs {
    if ($NoPruneTabs) { return }
    try {
        $h = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/health" -TimeoutSec 2 -Proxy $null
        $activeCount = if ($null -ne $h -and $null -ne $h.active_task_ids) { @($h.active_task_ids).Count } else { 0 }
        $inFlight = if ($null -ne $h -and $null -ne $h.in_flight_calls) { [int]$h.in_flight_calls } else { 0 }
        if ($null -ne $h -and $h.status -eq 'ok' -and $activeCount -eq 0 -and $inFlight -eq 0) {
            $tabs = @(Invoke-RestMethod -Uri "http://127.0.0.1:$CdpPort/json" -TimeoutSec 2 -Proxy $null | Where-Object { $_.type -eq 'page' })
            if ($tabs.Count -gt 2) {
                foreach ($tab in ($tabs | Select-Object -Skip 1)) {
                    try {
                        Invoke-RestMethod -Uri ("http://127.0.0.1:$CdpPort/json/close/" + $tab.id) -TimeoutSec 2 -Proxy $null | Out-Null
                    } catch { }
                }
            }
        }
    } catch { }
}

$deadline = (Get-Date).AddSeconds($MaxWaitSec)
$consecutiveErrors = 0
$lastJson = $null

while ($true) {
    $raw = $null
    $queryOk = $false
    try {
        $outputLines = & $GemlatchExe task batch-status $BatchId --port $Port --summary 2>&1
        $exitCode = $LASTEXITCODE
        $rawText = ($outputLines | ForEach-Object { [string]$_ }) -join "`n"
        if ($exitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($rawText)) {
            $parsed = $rawText | ConvertFrom-Json
            if ($null -ne $parsed) {
                $raw = $parsed
                $lastJson = $parsed
                $queryOk = $true
                $consecutiveErrors = 0
            }
        }
    } catch { }

    if (-not $queryOk) {
        $consecutiveErrors++
        if ($consecutiveErrors -ge 3) {
            $errPayload = [ordered]@{
                ok        = $false
                batch_id  = $BatchId
                status    = 'gateway_unreachable'
                exit_code = 10
                message   = "Cannot query batch '$BatchId' on 127.0.0.1:$Port after 3 attempts."
            }
            Write-Output ($errPayload | ConvertTo-Json -Compress -Depth 6)
            exit 10
        }
    } else {
        $status = [string]$raw.status
        $pausedReason = if ($null -ne $raw.PSObject.Properties['paused_reason'] -and -not [string]::IsNullOrWhiteSpace([string]$raw.paused_reason)) { [string]$raw.paused_reason } else { '' }
        $needsHumanCount = 0
        if ($null -ne $raw.PSObject.Properties['by_status'] -and $null -ne $raw.by_status -and $null -ne $raw.by_status.PSObject.Properties['needs_human']) {
            $needsHumanCount = [int]$raw.by_status.needs_human
        }

        if ($pausedReason -ne '' -or $status -eq 'paused' -or $status -eq 'needs_human' -or $needsHumanCount -gt 0) {
            Write-Output ($raw | ConvertTo-Json -Compress -Depth 8)
            exit 4
        }
        if ($status -eq 'completed') {
            Prune-IdleEgoTabs
            Write-Output ($raw | ConvertTo-Json -Compress -Depth 8)
            exit 0
        }
        if ($status -eq 'cancelled') {
            Prune-IdleEgoTabs
            Write-Output ($raw | ConvertTo-Json -Compress -Depth 8)
            exit 6
        }
        if ($status -eq 'failed') {
            Prune-IdleEgoTabs
            Write-Output ($raw | ConvertTo-Json -Compress -Depth 8)
            exit 2
        }
        if ($status -eq 'timed_out') {
            Prune-IdleEgoTabs
            Write-Output ($raw | ConvertTo-Json -Compress -Depth 8)
            exit 5
        }
    }

    if ((Get-Date) -ge $deadline) {
        if ($null -ne $lastJson) {
            Write-Output ($lastJson | ConvertTo-Json -Compress -Depth 8)
        } else {
            Write-Output (@{ ok = $false; batch_id = $BatchId; status = 'timed_out'; exit_code = 5 } | ConvertTo-Json -Compress)
        }
        exit 5
    }

    Start-Sleep -Seconds $PollIntervalSec
}
