<#
.SYNOPSIS
    分析游戏期性能采样，判断瓶颈在哪

.DESCRIPTION
    读 perf\perf-*.csv（默认取最新的），只统计游戏真的在跑的那段，
    输出温度 / 频率 / 功耗曲线摘要，并给出结论：
      · CPU 有没有撞温度墙降频
      · 瓶颈是 CPU 还是 GPU
      · 功耗墙有没有触发

.EXAMPLE
    .\Report-Perf.ps1
    .\Report-Perf.ps1 -CsvPath "perf\perf-20261129-210000.csv"
#>
param(
    [string]$CsvPath
)

$ErrorActionPreference = 'SilentlyContinue'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

# 可选：config.json 里 perfSampling.vramMinMB > 0 时，只统计显存高于该值的采样点
# （RDR2 这类游戏主菜单也占 2-3GB 显存、GPU 几乎不干活，设 3000 可把主菜单排除）
$vramMin = 0
$cfgPath = Join-Path $Root 'config.json'
if (Test-Path $cfgPath) {
    try {
        $cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($cfg.perfSampling -and $cfg.perfSampling.vramMinMB) { $vramMin = [double]$cfg.perfSampling.vramMinMB }
    } catch {}
}

if (-not $CsvPath) {
    $p = Join-Path $Root 'perf.last.txt'
    if (Test-Path $p) { $CsvPath = (Get-Content $p -Raw).Trim() }
    if (-not $CsvPath -or -not (Test-Path $CsvPath)) {
        $latest = Get-ChildItem (Join-Path $Root 'perf') -Filter 'perf-*.csv' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($latest) { $CsvPath = $latest.FullName }
    }
}

if (-not $CsvPath -or -not (Test-Path $CsvPath)) {
    Write-Host ''
    Write-Host '  没找到采样数据。先跑一次「开游戏模式.bat」玩一局，再回来分析。' -ForegroundColor Yellow
    Write-Host ''
    exit 1
}

$rows = Import-Csv $CsvPath
if (-not $rows -or $rows.Count -eq 0) {
    Write-Host '  采样文件是空的。' -ForegroundColor Yellow
    exit 1
}

function To-Num($v) {
    $d = 0.0
    if ([double]::TryParse([string]$v, [ref]$d)) { return $d }
    return $null
}

# 只取游戏在跑的那段；如果配了 vramMinMB，再按显存过滤掉主菜单/加载画面
$game = $rows | Where-Object {
    if ($_.GameRunning -ne '1') { return $false }
    if ($vramMin -gt 0) {
        $v = 0.0
        if ([double]::TryParse([string]$_.VRAMUsed, [ref]$v)) { return ($v -gt $vramMin) }
    }
    return $true   # 没配显存门槛或采样里没有显存数据时，只按进程判断
}
$isGameScope = ($game -and $game.Count -ge 1)
$scope = if ($isGameScope) { $game } else { $rows }

$cpuM = @(); $cpuL = @(); $cpuT = @(); $gT = @(); $gL = @(); $gP = @(); $gC = @()
foreach ($r in $scope) {
    $v = To-Num $r.CPUMHz;  if ($null -ne $v) { $cpuM += $v }
    $v = To-Num $r.CPULoad; if ($null -ne $v) { $cpuL += $v }
    $v = To-Num $r.CPUTemp; if ($null -ne $v) { $cpuT += $v }
    $v = To-Num $r.GPUTemp; if ($null -ne $v) { $gT += $v }
    $v = To-Num $r.GPULoad; if ($null -ne $v) { $gL += $v }
    $v = To-Num $r.GPUPower;if ($null -ne $v) { $gP += $v }
    $v = To-Num $r.GPUClock;if ($null -ne $v) { $gC += $v }
}

function Stat($arr) {
    if (-not $arr -or $arr.Count -eq 0) { return $null }
    $m = ($arr | Measure-Object -Average -Maximum -Minimum)
    return [pscustomobject]@{ Avg = [math]::Round($m.Average,1); Max = [math]::Round($m.Maximum,1); Min = [math]::Round($m.Minimum,1); N = $arr.Count }
}

$sCpuM = Stat $cpuM; $sCpuL = Stat $cpuL; $sCpuT = Stat $cpuT
$sGT = Stat $gT; $sGL = Stat $gL; $sGP = Stat $gP; $sGC = Stat $gC

# 前后半段比 CPU 频率，判断降频
$throttlePct = $null
if ($cpuM.Count -ge 20) {
    $half = [int]($cpuM.Count / 2)
    $firstAvg = ($cpuM[0..($half-1)] | Measure-Object -Average).Average
    $lastAvg  = ($cpuM[$half..($cpuM.Count-1)] | Measure-Object -Average).Average
    if ($firstAvg -gt 0) { $throttlePct = [math]::Round((1 - $lastAvg / $firstAvg) * 100, 1) }
}

$dur = $null
if ($scope.Count -ge 2) {
    $t1 = [datetime]::Parse($scope[0].Time)
    $t2 = [datetime]::Parse($scope[-1].Time)
    if ($t2 -lt $t1) { $t2 = $t2.AddDays(1) }
    $dur = [math]::Round(($t2 - $t1).TotalMinutes, 1)
}

$scopeName = if ($vramMin -gt 0) { '游戏运行期间（已按显存筛选）' } else { '游戏运行期间' }
Write-Host ''
Write-Host '  ================= 性能采样报告 =================' -ForegroundColor Cyan
Write-Host ("  文件   : {0}" -f (Split-Path $CsvPath -Leaf)) -ForegroundColor DarkGray
Write-Host ("  范围   : {0}（{1} 个采样点{2}）" -f $(if ($isGameScope) { $scopeName } else { '全时段（没抓到游戏进程标记）' }), $scope.Count, $(if ($dur) { "，约 $dur 分钟" } else { '' })) -ForegroundColor Gray
Write-Host ''

$rowsOut = @(
    @('CPU 频率',   $(if ($sCpuM) { "$($sCpuM.Avg) MHz" } else { '-' }), $(if ($sCpuM) { "$($sCpuM.Max) MHz" } else { '-' }), $(if ($sCpuM) { "$($sCpuM.Min) MHz" } else { '-' })),
    @('CPU 温度',   $(if ($sCpuT) { "$($sCpuT.Avg) C" } else { '-' }),   $(if ($sCpuT) { "$($sCpuT.Max) C" } else { '-' }),   $(if ($sCpuT) { "$($sCpuT.Min) C" } else { '-' })),
    @('CPU 负载',   $(if ($sCpuL) { "$($sCpuL.Avg)%" } else { '-' }),    $(if ($sCpuL) { "$($sCpuL.Max)%" } else { '-' }),    $(if ($sCpuL) { "$($sCpuL.Min)%" } else { '-' })),
    @('GPU 温度',   $(if ($sGT) { "$($sGT.Avg) C" } else { '-' }),       $(if ($sGT) { "$($sGT.Max) C" } else { '-' }),       $(if ($sGT) { "$($sGT.Min) C" } else { '-' })),
    @('GPU 利用率', $(if ($sGL) { "$($sGL.Avg)%" } else { '-' }),        $(if ($sGL) { "$($sGL.Max)%" } else { '-' }),        $(if ($sGL) { "$($sGL.Min)%" } else { '-' })),
    @('GPU 功耗',   $(if ($sGP) { "$($sGP.Avg) W" } else { '-' }),       $(if ($sGP) { "$($sGP.Max) W" } else { '-' }),       $(if ($sGP) { "$($sGP.Min) W" } else { '-' })),
    @('GPU 时钟',   $(if ($sGC) { "$($sGC.Avg) MHz" } else { '-' }),     $(if ($sGC) { "$($sGC.Max) MHz" } else { '-' }),     $(if ($sGC) { "$($sGC.Min) MHz" } else { '-' }))
)
Write-Host ("  {0,-12} {1,-14} {2,-14} {3,-14}" -f '指标', '平均', '最高', '最低') -ForegroundColor White
Write-Host ('  ' + ('-' * 56)) -ForegroundColor DarkGray
foreach ($r in $rowsOut) {
    Write-Host ("  {0,-12} {1,-14} {2,-14} {3,-14}" -f $r[0], $r[1], $r[2], $r[3])
}
Write-Host ''

# ---------------- 结论 ----------------
Write-Host '  --- 结论 ---' -ForegroundColor Cyan

if ($throttlePct -ne $null) {
    if ($throttlePct -ge 12) {
        Write-Host ("  [!] CPU 后期比前期平均降了 {0}% 频率 → 撞温度墙降频了" -f $throttlePct) -ForegroundColor Red
        Write-Host '      这是散热吃紧的轻薄本常见表现。改进：垫高后部、清灰，或把 power.boostMode 改成 1 限制睿频。' -ForegroundColor DarkYellow
    } elseif ($throttlePct -ge 6) {
        Write-Host ("  [~] CPU 后期降了 {0}%，轻度降频，属于可接受范围" -f $throttlePct) -ForegroundColor Yellow
    } else {
        Write-Host ("  [OK] CPU 频率全程稳定（前后差 {0}%），没撞温度墙" -f $throttlePct) -ForegroundColor Green
    }
} else {
    Write-Host '  [?] 采样点太少，判断不了降频趋势' -ForegroundColor DarkGray
}

if ($sGL) {
    if ($sGL.Avg -lt 20) {
        Write-Host ("  [!] GPU 平均负载只有 {0}%，这段基本没在跑游戏 —— 瓶颈/功耗的结论不成立" -f $sGL.Avg) -ForegroundColor Yellow
        Write-Host '      想看真数据：点「开游戏模式.bat」→ 玩一局 → 点「关游戏模式.bat」。' -ForegroundColor DarkGray
    } elseif ($sGL.Avg -ge 95) {
        Write-Host ("  [OK] GPU 平均利用率 {0}%，显卡吃满 —— 这是好事，说明瓶颈在显卡，帧数已经到顶" -f $sGL.Avg) -ForegroundColor Green
    } elseif ($sGL.Avg -ge 80) {
        Write-Host ("  [OK] GPU 平均利用率 {0}%，基本吃满，负载分配比较均衡" -f $sGL.Avg) -ForegroundColor Green
    } elseif ($sGL.Avg -ge 60) {
        Write-Host ("  [~] GPU 平均利用率只有 {0}%，有相当时间在等 CPU —— CPU 侧偏弱或降频" -f $sGL.Avg) -ForegroundColor Yellow
    } else {
        Write-Host ("  [!] GPU 平均利用率仅 {0}%，明显在等 CPU —— 瓶颈在 CPU（或 CPU 被降频/功耗墙）" -f $sGL.Avg) -ForegroundColor Red
    }
}

$idleCpu = ($sCpuL -and $sCpuL.Avg -lt 30)
if ($sCpuT -and $sCpuT.Max -ge 95) {
    if ($idleCpu) {
        Write-Host ("  [~] 低负载下 CPU 就到 {0} C —— 散热吃紧的机器睿频全开待机就烫，上游戏只会更高" -f $sCpuT.Max) -ForegroundColor Yellow
    } else {
        Write-Host ("  [!] CPU 最高冲到 {0} C，已经贴温度墙了" -f $sCpuT.Max) -ForegroundColor Red
    }
} elseif ($sCpuT -and $sCpuT.Max -ge 88) {
    Write-Host ("  [~] CPU 最高 {0} C，偏热但不致命" -f $sCpuT.Max) -ForegroundColor Yellow
}

if ($sGT -and $sGT.Max -ge 86) {
    Write-Host ("  [~] GPU 最高 {0} C，到这个温度开始有降频风险" -f $sGT.Max) -ForegroundColor Yellow
}

if ($sGP -and $sGP.Avg -gt 0 -and $sGL -and $sGL.Avg -ge 60) {
    if ($sGP.Avg -lt 55) {
        Write-Host ("  [!] GPU 平均只吃到 {0} W → 大概率撞功耗墙或没插电（满载功耗因显卡而异）" -f $sGP.Avg) -ForegroundColor Red
    } elseif ($sGP.Avg -ge 70) {
        Write-Host ("  [OK] GPU 平均功耗 {0} W，功耗放开了" -f $sGP.Avg) -ForegroundColor Green
    }
}

Write-Host ''
Write-Host '  原始数据：' -NoNewline -ForegroundColor DarkGray
Write-Host $CsvPath -ForegroundColor DarkGray
Write-Host '  ===============================================' -ForegroundColor Cyan
Write-Host ''
