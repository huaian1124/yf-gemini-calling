#requires -Version 5.1
<#
.SYNOPSIS
以 CDP 模式仅启动 Ego 浏览器（不回退 Chrome/Edge），禁用自动翻译与后台休眠，并在启动后自动 SW_MINIMIZE 收起避免打扰前台工作。
#>
[CmdletBinding()]
param(
    [int]$CdpPort = 9222,
    [string]$ProfileDir = (Join-Path $env:LOCALAPPDATA 'gemlatch-ego-profile'),
    [string]$Url = 'https://gemini.google.com/app?hl=en',
    [string]$ChromePath = '',
    [switch]$Foreground
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$cdpUrl = "http://127.0.0.1:$CdpPort/json/version"

try {
    $existing = Invoke-RestMethod -Uri $cdpUrl -TimeoutSec 1 -Proxy $null
    if ($null -ne $existing) {
        Write-Host "CDP Ego browser is already running on 127.0.0.1:$CdpPort." -ForegroundColor Green
        exit 0
    }
} catch { }

$resolvedChrome = $null
$browserLabel = 'Ego browser'
if (-not [string]::IsNullOrWhiteSpace($ChromePath)) {
    if (-not (Test-Path -LiteralPath $ChromePath -PathType Leaf)) {
        throw "Specified -ChromePath does not exist: $ChromePath"
    }
    $resolvedChrome = (Resolve-Path -LiteralPath $ChromePath -ErrorAction Stop).ProviderPath
} else {
    $candidates = @(
        (Join-Path $env:ProgramFiles 'Citro Labs\ego lite\Application\ego.exe'),
        (Join-Path $env:LOCALAPPDATA 'Citro Labs\ego lite\Application\ego.exe')
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $resolvedChrome = $candidate
            break
        }
    }
}

if ([string]::IsNullOrWhiteSpace($resolvedChrome)) {
    throw ("Ego browser (ego.exe) was not found in standard paths.`n" +
        'Chrome and Edge fallbacks are disabled by policy. Pass -ChromePath "<full-path-to-ego.exe>" and retry.')
}

if (-not (Test-Path -LiteralPath $ProfileDir -PathType Container)) {
    New-Item -ItemType Directory -Path $ProfileDir -Force | Out-Null
}

$chromeArgs = @(
    "--remote-debugging-port=$CdpPort",
    ('--user-data-dir="{0}"' -f $ProfileDir),
    '--disable-features=Translate',
    '--disable-backgrounding-occluded-windows',
    '--disable-renderer-backgrounding',
    '--disable-background-timer-throttling',
    '--window-size=1440,900',
    '--lang=en-US',
    ('"{0}"' -f $Url)
)

$prevFgHwnd = [IntPtr]::Zero
if (-not $Foreground) {
    try {
        if (-not ('GemLatchWin32' -as [type])) {
            Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class GemLatchWin32 {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
}
"@
        }
        $prevFgHwnd = [GemLatchWin32]::GetForegroundWindow()
    } catch { }
}

Write-Host "Starting $browserLabel with CDP on 127.0.0.1:$CdpPort..." -ForegroundColor Cyan
Start-Process -FilePath $resolvedChrome -WindowStyle Minimized -ArgumentList $chromeArgs | Out-Null

$timer = [Diagnostics.Stopwatch]::StartNew()
$ready = $false
$minimized = [bool]$Foreground
while ($timer.Elapsed.TotalSeconds -lt 8) {
    if (-not $minimized) {
        try {
            $cdpProcs = @(Get-CimInstance Win32_Process -Filter "Name = 'ego.exe'" -ErrorAction SilentlyContinue |
                Where-Object { $_.CommandLine -match ("--remote-debugging-port=$CdpPort(?:\s|$)") } |
                Select-Object -ExpandProperty ProcessId)
            foreach ($pidVal in $cdpProcs) {
                $procObj = Get-Process -Id $pidVal -ErrorAction SilentlyContinue
                if ($null -ne $procObj -and $procObj.MainWindowHandle -ne [IntPtr]::Zero) {
                    [GemLatchWin32]::ShowWindow($procObj.MainWindowHandle, 6) | Out-Null
                    if ($prevFgHwnd -ne [IntPtr]::Zero -and $prevFgHwnd -ne $procObj.MainWindowHandle) {
                        [GemLatchWin32]::SetForegroundWindow($prevFgHwnd) | Out-Null
                    }
                    $minimized = $true
                    break
                }
            }
        } catch { }
    }
    if (-not $ready) {
        try {
            $version = Invoke-RestMethod -Uri $cdpUrl -TimeoutSec 1 -Proxy $null
            if ($null -ne $version) {
                $ready = $true
            }
        } catch { }
    }
    if ($ready -and $minimized) { break }
    Start-Sleep -Milliseconds 150
}

if (-not $ready) {
    throw "$browserLabel CDP did not become ready on 127.0.0.1:$CdpPort within 8 seconds."
}

Write-Host "CDP $browserLabel ready on 127.0.0.1:$CdpPort (profile: $ProfileDir)." -ForegroundColor Green
