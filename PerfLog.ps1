<#
.SYNOPSIS
    游戏期性能采样（后台运行，由 GameMode.ps1 -On 拉起）

.DESCRIPTION
    每 N 秒采一行写进 perf\perf-YYYYMMDD-HHmmss.csv：
      CPU 实际频率、CPU 负载、CPU 温度（ACPI）、
      GPU 温度 / 利用率 / 功耗 / SM 时钟 / 显存占用
    检测到 perf.stop 文件就退出。
    游戏进程在跑时用 -Interval 秒，否则用 -IdleInterval 秒。

    游戏进程列表、基准频率、采样间隔都取自同目录 config.json。
#>
param(
    [int]$Interval = 0,
    [int]$IdleInterval = 0,
    [string]$StopFile,
    [string]$OutDir
)

$ErrorActionPreference = 'SilentlyContinue'

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $StopFile) { $StopFile = Join-Path $Root 'perf.stop' }
if (-not $OutDir)   { $OutDir   = Join-Path $Root 'perf' }
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }

# —— 读 config：游戏进程、基准频率、采样间隔 ——
$gameProcs = @()
$baseClock = 0
$cfgInterval = 5
$cfgIdleInterval = 60
$cfgPath = Join-Path $Root 'config.json'
if (Test-Path $cfgPath) {
    try {
        $cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($g in @($cfg.games)) {
            if ($g.process) { $gameProcs += ([string]$g.process -replace '\.exe$', '') }
        }
        if ($cfg.perfSampling) {
            if ($cfg.perfSampling.baseClockMHz)       { $baseClock = [int]$cfg.perfSampling.baseClockMHz }
            if ($cfg.perfSampling.intervalSeconds)    { $cfgInterval = [int]$cfg.perfSampling.intervalSeconds }
            if ($cfg.perfSampling.idleIntervalSeconds){ $cfgIdleInterval = [int]$cfg.perfSampling.idleIntervalSeconds }
        }
    } catch {}
}
if ($Interval -le 0)     { $Interval = $cfgInterval }
if ($IdleInterval -le 0) { $IdleInterval = $cfgIdleInterval }

# 基准频率：config 里填了就用；没填就取 CPU 的当前/标称频率
if ($baseClock -le 0) {
    try { $baseClock = [int](Get-CimInstance Win32_Processor | Select-Object -First 1).CurrentClockSpeed } catch {}
}
if ($baseClock -le 0) { $baseClock = 1000 }

if (Test-Path $StopFile) { Remove-Item $StopFile -Force }

$csv = Join-Path $OutDir ('perf-{0}.csv' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

[IO.File]::WriteAllText($csv, "Time,CPUMHz,CPULoad,CPUTemp,GPUTemp,GPULoad,GPUPower,GPUClock,VRAMUsed,GameRunning`r`n", (New-Object Text.UTF8Encoding($false)))

$sm = @("C:\Windows\System32\nvidia-smi.exe", "C:\Program Files\NVIDIA Corporation\NVSMI\nvidia-smi.exe") |
      Where-Object { Test-Path $_ } | Select-Object -First 1

while (-not (Test-Path $StopFile)) {
    $now  = Get-Date
    $cpuM = ''
    $cpuL = ''
    $cpuT = ''
    $gT = ''; $gL = ''; $gP = ''; $gC = ''; $gV = ''

    # ---- CPU ----
    $pf = Get-CimInstance Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'"
    if ($pf) {
        if ($pf.PercentProcessorPerformance -ne $null) {
            $cpuM = [math]::Round($baseClock * $pf.PercentProcessorPerformance / 100)
        }
        $cpuL = $pf.PercentProcessorTime
    }

    # ---- CPU 温度（ACPI）----
    $tz = Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature
    if ($tz) {
        $first = $tz | Select-Object -First 1
        if ($first.CurrentTemperature -gt 0) {
            $cpuT = [math]::Round(($first.CurrentTemperature / 10) - 273.15, 1)
        }
    }

    # ---- GPU ----
    if ($sm) {
        $o = & $sm --query-gpu=temperature.gpu,utilization.gpu,power.draw,clocks.sm,memory.used --format=csv,noheader,nounits 2>$null
        if ($o) {
            $f = ($o -split ',') | ForEach-Object { $_.Trim() }
            if ($f.Count -ge 5) {
                $gT = $f[0]; $gL = $f[1]; $gP = $f[2]; $gC = $f[3]; $gV = $f[4]
            }
        }
    }

    $game = 0
    if ($gameProcs.Count -gt 0) {
        $gp = Get-Process -Name $gameProcs -ErrorAction SilentlyContinue
        if ($gp) { $game = 1 }
    }

    $line = '{0},{1},{2},{3},{4},{5},{6},{7},{8},{9}' -f `
        $now.ToString('HH:mm:ss'), $cpuM, $cpuL, $cpuT, $gT, $gL, $gP, $gC, $gV, $game
    [IO.File]::AppendAllText($csv, $line + "`r`n", (New-Object Text.UTF8Encoding($false)))

    # 自适应间隔：游戏在跑用 Interval 秒一行，空转用 IdleInterval 秒一行
    # 拆成 1 秒一检查，保证 perf.stop 能秒响应，不用干等一整轮
    $wait = if ($game -eq 1) { $Interval } else { $IdleInterval }
    for ($i = 0; $i -lt $wait; $i++) {
        Start-Sleep -Seconds 1
        if (Test-Path $StopFile) { break }
    }
}

# 收尾：写一个指向最新文件的标记，方便报告脚本找
[IO.File]::WriteAllText((Join-Path $Root 'perf.last.txt'), $csv, (New-Object Text.UTF8Encoding($false)))
