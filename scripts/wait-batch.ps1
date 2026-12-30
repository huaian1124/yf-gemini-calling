#requires -Version 5.1
<#
.SYNOPSIS
零本地模型轮次消耗的 GemLatch Swarm 批次长等待脚本。
提交 batch_submit 后通过异步 run_command 运行本脚本，在本地每 PollIntervalSec 秒查询一次
gemlatch task batch-status --summary，每完成一个子任务即精准关闭其对应 Ego CDP 标签页（保留至少 1 个待命页防退出，绝不关闭 needs_human/运行中页），
直到批次终态或需人工介入时一次性输出紧凑 JSON 并退出。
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

$safeCloseStatuses = @('completed', 'review_rejected', 'failed', 'cancelled')
$closedTargets = @{}

function Close-TargetTabSafely([string]$TargetId) {
    if ($NoPruneTabs -or [string]::IsNullOrWhiteSpace($TargetId)) { return }
    if ($closedTargets.ContainsKey($TargetId)) { return }
    try {
        $pages = @(Invoke-RestMethod -Uri "http://127.0.0.1:$CdpPort/json" -TimeoutSec 2 -Proxy $null | Where-Object { $_.type -eq 'page' })
        $hit = $pages | Where-Object { $_.id -eq $TargetId } | Select-Object -First 1
        if ($null -eq $hit) {
            $closedTargets[$TargetId] = $true
            return
        }
        # 绝不把 Ego 关到 0 标签页（会导致整个 9222 调试浏览器退出）
        if ($pages.Count -le 1) {
            $keepAlive = Invoke-RestMethod -Method Put -Uri "http://127.0.0.1:$CdpPort/json/new?https://gemini.google.com/app?hl=en" -TimeoutSec 3 -Proxy $null
            if ($null -eq $keepAlive -or [string]::IsNullOrWhiteSpace([string]$keepAlive.id)) {
                return
            }
            Start-Sleep -Milliseconds 150
        }
        Invoke-RestMethod -Uri ("http://127.0.0.1:$CdpPort/json/close/" + $TargetId) -TimeoutSec 2 -Proxy $null | Out-Null
        $closedTargets[$TargetId] = $true
    } catch { }
}

function Reap-CompletedBatchTabs {
    if ($NoPruneTabs) { return }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA "gemlatch-keys\.runtime\$Port\batches\$BatchId.json"),
        (Join-Path $env:TEMP ".runtime\$Port\batches\$BatchId.json")
    )
    foreach ($cpPath in $candidates) {
        if (-not (Test-Path -LiteralPath $cpPath -PathType Leaf)) { continue }
        try {
            $cp = Get-Content -LiteralPath $cpPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -ne $cp -and $null -ne $cp.PSObject.Properties['items'] -and $null -ne $cp.items) {
                foreach ($it in @($cp.items)) {
                    $st = if ($null -ne $it.PSObject.Properties['status']) { [string]$it.status } else { '' }
                    $tid = if ($null -ne $it.PSObject.Properties['target_id']) { [string]$it.target_id } else { '' }
                    if (($st -in $safeCloseStatuses) -and -not [string]::IsNullOrWhiteSpace($tid)) {
                        Close-TargetTabSafely $tid
                    }
                }
            }
        } catch { }
        break
    }
}

function Prune-IdleEgoTabs {
    if ($NoPruneTabs) { return }
    Reap-CompletedBatchTabs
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

    # 实时逐个回收已进入安全终态的子任务标签页（不影响仍在运行或 needs_human 的页）
    Reap-CompletedBatchTabs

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
