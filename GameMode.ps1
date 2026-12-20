<#
.SYNOPSIS
    Windows 游戏模式 —— 按游戏进程自动切换电源计划。

.DESCRIPTION
    开启（-On）：切到高性能电源计划并放开 CPU 睿频
                （可选：禁用虚拟显示器、登记 GPU 首选项、结束指定注入类进程）
    关闭（-Off）：把高性能计划的参数还原成开启前的快照，
                 再按 config.json 的 power.onExit 切到节能计划或还原开启前的计划
    自动（-Auto）：检测 config.json 里配置的游戏进程，启动即开，退出一段时间后自动关
    状态（-Status）：显示当前模式、电源计划、CPU 最大状态、虚拟显示器、游戏进程与采样进程

    配置在脚本同目录的 config.json（先复制 config.example.json 再修改）。

.EXAMPLE
    .\GameMode.ps1 -On
    .\GameMode.ps1 -Off
    .\GameMode.ps1 -Status
    .\GameMode.ps1 -Auto
    .\GameMode.ps1 -On -KeepVirtualDisplay      # 用远程串流打游戏时保留虚拟显示器
#>
[CmdletBinding()]
param(
    [switch]$On,
    [switch]$Off,
    [switch]$Status,
    [switch]$Auto,
    [switch]$KeepVirtualDisplay,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

$Root       = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigFile = Join-Path $Root 'config.json'
$StateFile  = Join-Path $Root 'state.json'
$LogFile    = Join-Path $Root 'gamemode.log'

# ---------- 常量（Windows 内置的电源设置 GUID） ----------
$SUB_PROC         = '54533251-82be-4824-96c1-47b60b740d00'   # 处理器电源管理
$BOOST            = 'be337238-0d82-4146-a960-4f3749d470c7'   # 处理器性能提升模式
$MAXSTATE         = 'bc5038f7-23e0-4960-96da-33abaf5935ec'   # 最大处理器状态
$DEFAULT_BALANCED = '381b4222-f694-41f0-9685-ff5bb260df2e'
$DEFAULT_HIGHPERF = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
$DEFAULT_SAVER    = 'a1841308-3541-4fab-bc81-f71556f20b4a'
$GPU_PREF_KEY     = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'

# ---------- 读取配置 ----------
function Get-Config {
    if (-not (Test-Path $ConfigFile)) {
        throw "找不到 $ConfigFile。请先把 config.example.json 复制为 config.json，再按里面的说明修改。"
    }
    try {
        return (Get-Content $ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json)
    } catch {
        throw "config.json 解析失败：$($_.Exception.Message)"
    }
}

function Get-Cfg {
    param($Obj, [string]$Path, $Default = $null)
    $cur = $Obj
    foreach ($p in ($Path -split '\.')) {
        if ($null -eq $cur) { return $Default }
        $prop = $cur.PSObject.Properties[$p]
        if ($null -eq $prop) { return $Default }
        $cur = $prop.Value
    }
    if ($null -eq $cur) { return $Default }
    return $cur
}

$Cfg = Get-Config

# 游戏列表
$GAME_PROCS = @()
$GAME_EXES  = @()
foreach ($g in @(Get-Cfg $Cfg 'games' @())) {
    if ($g.process) { $GAME_PROCS += ([string]$g.process -replace '\.exe$', '') }
    if ($g.exe)     { $GAME_EXES  += [string]$g.exe }
}
if ($GAME_PROCS.Count -eq 0) { throw 'config.json 的 games 里至少配置一个 process（进程名，如 RDR2）。' }

# 电源行为
$ONEXIT            = ([string](Get-Cfg $Cfg 'power.onExit' 'restore')).ToLower()
$UNLOCK_BOOST      = [bool](Get-Cfg $Cfg 'power.unlockBoost' $true)
$BOOST_MODE        = [int](Get-Cfg $Cfg 'power.boostMode' 2)
$MAX_STATE         = [int](Get-Cfg $Cfg 'power.maxState' 100)
$HIGH_PERF_PLAN    = [string](Get-Cfg $Cfg 'power.highPerfPlan' '')
$SAVER_PLAN        = [string](Get-Cfg $Cfg 'power.saverPlan' '')
$CUSTOM_PLAN       = [string](Get-Cfg $Cfg 'power.customPlan' '')
$AUTO_CREATE_SAVER = [bool](Get-Cfg $Cfg 'power.autoCreateSaverPlan' $true)

# 虚拟显示器 / GPU 首选项 / 预清理进程
$VDEV_ID      = [string](Get-Cfg $Cfg 'virtualDisplay.instanceId' '')
$GPU_PREF_ON  = [bool](Get-Cfg $Cfg 'gpuPreference.enable' $false)
$GPU_PREF_VAL = [string](Get-Cfg $Cfg 'gpuPreference.value' 'GpuPreference=2;')
$KILL_PROCS   = @(Get-Cfg $Cfg 'killProcesses' @())

# 自动切换
$AUTO_OFF_GRACE = [int](Get-Cfg $Cfg 'autoSwitch.exitGraceSeconds' 180)
$IDLE_HOURS     = [int](Get-Cfg $Cfg 'autoSwitch.idleTimeoutHours' 6)
$TASK_NAME      = [string](Get-Cfg $Cfg 'autoSwitch.taskName' 'GameModeAuto')

# 性能采样
$PERF_ON            = [bool](Get-Cfg $Cfg 'perfSampling.enabled' $true)
$PERF_INTERVAL      = [int](Get-Cfg $Cfg 'perfSampling.intervalSeconds' 5)
$PERF_IDLE_INTERVAL = [int](Get-Cfg $Cfg 'perfSampling.idleIntervalSeconds' 60)

# ---------- 工具函数 ----------
function Write-Msg {
    param([string]$Text, [string]$Color = 'Gray')
    if (-not $Quiet) { Write-Host $Text -ForegroundColor $Color }
}

function Write-Log {
    param([string]$Text, [string]$Level = 'INFO')
    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Text
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch {}
}

function Get-State {
    if (Test-Path $StateFile) {
        try { return Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
    }
    return [pscustomobject]@{ active = $false }
}

function Save-State {
    param($State)
    $State | ConvertTo-Json -Depth 6 | Set-Content -Path $StateFile -Encoding UTF8
}

function Test-OnAC {
    try {
        $b = Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop
        if (-not $b) { return $true }          # 没有电池 = 台式机
        return ($b.BatteryStatus -eq 2)        # 2 = 使用交流电
    } catch { return $true }
}

function Test-GameRunning {
    foreach ($n in $GAME_PROCS) {
        if (Get-Process -Name $n -ErrorAction SilentlyContinue) { return $true }
    }
    return $false
}

function Get-PlanList {
    $list = @()
    $lines = & powercfg /list 2>$null
    foreach ($l in $lines) {
        if ($l -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s+\((.+?)\)') {
            $list += [pscustomobject]@{ Guid = $matches[1]; Name = $matches[2] }
        }
    }
    return $list
}

function Get-PlanGuid {
    param([string]$NamePattern, [string]$Fallback = '')
    foreach ($p in (Get-PlanList)) {
        if ($p.Name -match $NamePattern) { return $p.Guid }
    }
    return $Fallback
}

function Get-PlanName {
    param([string]$Guid)
    if (-not $Guid) { return '' }
    foreach ($p in (Get-PlanList)) { if ($p.Guid -eq $Guid) { return $p.Name } }
    return $Guid
}

function Get-ActiveScheme {
    $l = (& powercfg /getactivescheme 2>$null) -join ''
    if ($l -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
        return $matches[1]
    }
    return $null
}

# 读某个电源计划某个设置的 AC / DC 值（支持隐藏项）
function Get-PowerValue {
    param([string]$Scheme, [string]$Setting)
    $raw = & powercfg /qh $Scheme $SUB_PROC $Setting 2>$null
    if (-not $raw) { $raw = & powercfg /query $Scheme $SUB_PROC $Setting 2>$null }
    $text = ($raw -join "`n")
    $ac = $null; $dc = $null
    if ($text -match '(?:当前交流电源设置索引|Current AC Power Setting Index)[^\n]*?0x([0-9a-fA-F]+)') {
        $ac = [Convert]::ToInt32($matches[1], 16)
    }
    if ($text -match '(?:当前直流电源设置索引|Current DC Power Setting Index)[^\n]*?0x([0-9a-fA-F]+)') {
        $dc = [Convert]::ToInt32($matches[1], 16)
    }
    return [pscustomobject]@{ AC = $ac; DC = $dc }
}

function Set-PowerValue {
    param([string]$Scheme, [string]$Setting, $AC, $DC)
    if ($null -ne $AC) { & powercfg /setacvalueindex $Scheme $SUB_PROC $Setting $AC 2>$null | Out-Null }
    if ($null -ne $DC) { & powercfg /setdcvalueindex $Scheme $SUB_PROC $Setting $DC 2>$null | Out-Null }
}

function Get-VDevStatus {
    if (-not $VDEV_ID) { return $null }
    try {
        $d = Get-PnpDevice -InstanceId $VDEV_ID -ErrorAction SilentlyContinue
        if ($d) { return ($d.Status -eq 'OK') }
    } catch {}
    return $null
}

function Resolve-HighPerfPlan {
    if ($HIGH_PERF_PLAN) { return $HIGH_PERF_PLAN }
    $g = Get-PlanGuid '高性能|High performance' ''
    if ($g) { return $g }
    return $DEFAULT_HIGHPERF
}

function Resolve-SaverPlan {
    if ($SAVER_PLAN) { return $SAVER_PLAN }
    $g = Get-PlanGuid '节能|Power saver|省电' ''
    if ($g) { return $g }
    if ($AUTO_CREATE_SAVER) {
        try {
            $out = & powercfg /duplicatescheme $DEFAULT_SAVER 2>$null
            $txt = ($out -join "`n")
            if ($txt -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
                $newGuid = $matches[1]
                Write-Log "系统里没有节能计划，已从 Windows 模板创建: $newGuid"
                return $newGuid
            }
        } catch {}
    }
    return $null
}

# 关闭游戏模式后要切到哪个计划
function Resolve-ExitScheme {
    param($State)
    $prev = if ($State -and $State.prevScheme) { $State.prevScheme } else { $DEFAULT_BALANCED }
    switch ($ONEXIT) {
        'saver' {
            $s = Resolve-SaverPlan
            if ($s) { return $s }
            Write-Log 'onExit=saver，但系统里没有可用的节能计划，回退到开启前的电源计划' 'WARN'
            return $prev
        }
        'custom' {
            if ($CUSTOM_PLAN) { return $CUSTOM_PLAN }
            Write-Log 'onExit=custom，但 power.customPlan 为空，回退到开启前的电源计划' 'WARN'
            return $prev
        }
        default { return $prev }
    }
}

# ---------- 开 ----------
function Enable-GameMode {
    param([bool]$Manual = $true)

    $st = Get-State
    if ($st.active) {
        # 先排除「重启遗留」的假 active：不清理的话这里会误拒，用户点开模式没反应
        $bootNow = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('s')
        if ($st.bootTime -and $st.bootTime -ne $bootNow) {
            Write-Msg '  检测到上次开机遗留的游戏模式记录，先清理...' 'DarkYellow'
            Disable-GameMode -SkipReport | Out-Null
            $st = Get-State
        } else {
            Write-Msg '  游戏模式已经是开启状态，无需重复操作。' 'DarkYellow'
            if ($Manual) { Write-Msg '  （用「关游戏模式.bat」或 -Off 可恢复）' 'DarkGray' }
            return $true
        }
    }

    $isAC = Test-OnAC
    if (-not $isAC) {
        Write-Msg '  [警告] 当前在用电池供电，独显功耗会被限，帧数可能明显偏低。建议插上电源再玩。' 'Yellow'
    }

    $curScheme  = Get-ActiveScheme
    $perfScheme = Resolve-HighPerfPlan

    # —— 快照：记录高性能计划里睿频的原值，关的时候原样还回去 ——
    $boostOld = $null; $maxOld = $null
    if ($UNLOCK_BOOST) {
        $boostOld = Get-PowerValue -Scheme $perfScheme -Setting $BOOST
        $maxOld   = Get-PowerValue -Scheme $perfScheme -Setting $MAXSTATE
    }

    $gpuAdded = @()
    $gpuOld   = @{}
    if ($GPU_PREF_ON) {
        foreach ($exe in $GAME_EXES) {
            if (Test-Path $exe) {
                $old = $null
                try { $old = (Get-ItemProperty -Path $GPU_PREF_KEY -Name $exe -ErrorAction SilentlyContinue).$exe } catch {}
                $gpuOld[$exe] = $old
            }
        }
    }

    $vdevWasOn = Get-VDevStatus

    # —— 0. 结束配置里列出的注入类进程 ——
    $killed = 0
    foreach ($n in $KILL_PROCS) {
        Get-Process -Name $n -ErrorAction SilentlyContinue | ForEach-Object {
            Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
            $killed++
        }
    }
    if ($killed -gt 0) {
        Write-Msg "  [预处理] 结束了 $killed 个配置的注入/叠加层进程" 'Cyan'
        Write-Log "结束 $killed 个 killProcesses 列表中的进程"
    }

    # —— 1. 电源计划 + 睿频 ——
    Write-Msg '  [1/3] 切换高性能电源计划...' 'Cyan'
    & powercfg /setactive $perfScheme 2>$null | Out-Null
    if ((Get-ActiveScheme) -ne $perfScheme) {
        throw "切换电源计划失败：目标 $perfScheme 没有生效。请检查 power.highPerfPlan，或先在「电源选项」里创建高性能计划。"
    }
    if ($UNLOCK_BOOST) {
        Set-PowerValue -Scheme $perfScheme -Setting $BOOST    -AC $BOOST_MODE -DC $BOOST_MODE
        Set-PowerValue -Scheme $perfScheme -Setting $MAXSTATE -AC $MAX_STATE -DC $MAX_STATE
        & powercfg /setactive $perfScheme 2>$null | Out-Null
        Write-Msg "        已放开 CPU 睿频（boost=$BOOST_MODE，最大处理器状态 $MAX_STATE%）" 'DarkGray'
    } else {
        Write-Msg '        按配置不修改处理器参数' 'DarkGray'
    }

    # —— 2. 虚拟显示器 ——
    if (-not $VDEV_ID) {
        Write-Msg '  [2/3] 未配置虚拟显示器，跳过' 'DarkGray'
    } elseif ($KeepVirtualDisplay) {
        Write-Msg '  [2/3] 按参数保留虚拟显示器（远程串流用）' 'DarkGray'
    } elseif ($vdevWasOn) {
        Write-Msg '  [2/3] 禁用配置的虚拟显示器...' 'Cyan'
        try {
            Disable-PnpDevice -InstanceId $VDEV_ID -Confirm:$false -ErrorAction Stop *> $null
            Write-Msg '        已禁用，避免游戏渲染到虚拟屏' 'DarkGray'
        } catch {
            Write-Msg "        禁用失败（可忽略）：$($_.Exception.Message)" 'DarkYellow'
            Write-Log "禁用虚拟显示器失败: $($_.Exception.Message)" 'WARN'
        }
    } else {
        Write-Msg '  [2/3] 虚拟显示器本来就没启用，跳过' 'DarkGray'
    }

    # —— 3. GPU 首选项 ——
    if (-not $GPU_PREF_ON) {
        Write-Msg '  [3/3] 未启用 GPU 首选项写入，跳过' 'DarkGray'
    } else {
        Write-Msg '  [3/3] 登记游戏使用高性能 GPU...' 'Cyan'
        if (-not (Test-Path $GPU_PREF_KEY)) { New-Item -Path $GPU_PREF_KEY -Force | Out-Null }
        foreach ($exe in $GAME_EXES) {
            if (Test-Path $exe) {
                Set-ItemProperty -Path $GPU_PREF_KEY -Name $exe -Value $GPU_PREF_VAL -ErrorAction SilentlyContinue
                $gpuAdded += $exe
            }
        }
        if ($gpuAdded.Count -eq 0) { Write-Msg '        没有找到配置的 exe，跳过' 'DarkYellow' }
    }

    # —— 写状态 ——
    $boostOldAC = $null; $boostOldDC = $null; $maxOldAC = $null; $maxOldDC = $null
    if ($boostOld) { $boostOldAC = $boostOld.AC; $boostOldDC = $boostOld.DC }
    if ($maxOld)   { $maxOldAC   = $maxOld.AC;   $maxOldDC   = $maxOld.DC }

    $state = [pscustomobject]@{
        active          = $true
        manual          = $Manual
        autoManaged     = (-not $Manual)
        since           = (Get-Date).ToString('s')
        lastRunning     = (Get-Date).ToString('s')
        prevScheme      = $curScheme
        perfScheme      = $perfScheme
        perfBoostOldAC  = $boostOldAC
        perfBoostOldDC  = $boostOldDC
        perfMaxOldAC    = $maxOldAC
        perfMaxOldDC    = $maxOldDC
        vdevWasOn       = $vdevWasOn
        gpuAdded        = $gpuAdded
        gpuOldValues    = $gpuOld
        onAC            = $isAC
        bootTime        = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('s')
    }
    Save-State $state
    Write-Log "开启游戏模式 (manual=$Manual, AC=$isAC, prev=$curScheme, perf=$perfScheme)"

    # —— 启动后台性能采样 ——
    if ($PERF_ON) {
        $perfLog = Join-Path $Root 'PerfLog.ps1'
        $stopFile = Join-Path $Root 'perf.stop'
        if (Test-Path $perfLog) {
            if (Test-Path $stopFile) { Remove-Item $stopFile -Force -ErrorAction SilentlyContinue }
            try {
                $argList = @(
                    '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass',
                    '-File', "`"$perfLog`"", '-Interval', $PERF_INTERVAL, '-IdleInterval', $PERF_IDLE_INTERVAL
                )
                Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -WindowStyle Hidden -ErrorAction Stop
                Write-Msg '        后台性能采样已启动（玩完自动出报告）' 'DarkGray'
            } catch {
                Write-Msg "        性能采样没起来（不影响游戏）：$($_.Exception.Message)" 'DarkYellow'
            }
        }
    }

    return $true
}

# ---------- 关 ----------
function Disable-GameMode {
    param([switch]$SkipReport)
    $st = Get-State
    if (-not $st.active) {
        Write-Msg '  当前不是游戏模式，无需恢复。' 'DarkYellow'
        return $true
    }

    # —— 1. 还原高性能计划参数，并切到退出后的目标计划 ——
    Write-Msg '  [1/3] 还原电源设置...' 'Cyan'
    if ($st.perfScheme) {
        if ($null -ne $st.perfBoostOldAC) { Set-PowerValue -Scheme $st.perfScheme -Setting $BOOST -AC $st.perfBoostOldAC -DC $st.perfBoostOldDC }
        if ($null -ne $st.perfMaxOldAC)   { Set-PowerValue -Scheme $st.perfScheme -Setting $MAXSTATE -AC $st.perfMaxOldAC -DC $st.perfMaxOldDC }
    }
    $target     = Resolve-ExitScheme $st
    $targetName = Get-PlanName $target
    & powercfg /setactive $target 2>$null | Out-Null
    switch ($ONEXIT) {
        'saver'  { Write-Msg "        已切到节能计划（$targetName）" 'DarkGray' }
        'custom' { Write-Msg "        已切到自定义电源计划（$targetName）" 'DarkGray' }
        default  { Write-Msg "        已回到开启前的电源计划（$targetName）" 'DarkGray' }
    }
    Write-Log "已切换电源计划到 $target（onExit=$ONEXIT）"

    # —— 2. 虚拟显示器 ——
    if ($st.vdevWasOn) {
        Write-Msg '  [2/3] 恢复虚拟显示器...' 'Cyan'
        try {
            Enable-PnpDevice -InstanceId $VDEV_ID -Confirm:$false -ErrorAction Stop *> $null
            Write-Msg '        已恢复' 'DarkGray'
        } catch {
            Write-Msg "        恢复失败：$($_.Exception.Message)" 'Yellow'
            Write-Log "恢复虚拟显示器失败: $($_.Exception.Message)" 'WARN'
        }
    } else {
        Write-Msg '  [2/3] 虚拟显示器原本就是关的，保持不动' 'DarkGray'
    }

    # —— 3. GPU 首选项还原 ——
    Write-Msg '  [3/3] 还原 GPU 首选项...' 'Cyan'
    $restored = 0
    if ($st.gpuAdded) {
        foreach ($exe in $st.gpuAdded) {
            $old = $null
            if ($st.gpuOldValues -and $st.gpuOldValues.PSObject.Properties.Name -contains $exe) {
                $old = $st.gpuOldValues.$exe
            }
            try {
                if ($old) {
                    Set-ItemProperty -Path $GPU_PREF_KEY -Name $exe -Value $old -ErrorAction Stop
                } else {
                    Remove-ItemProperty -Path $GPU_PREF_KEY -Name $exe -ErrorAction SilentlyContinue
                }
                $restored++
            } catch {}
        }
    }
    Write-Msg "        处理 $restored 项" 'DarkGray'

    Save-State ([pscustomobject]@{ active = $false; since = (Get-Date).ToString('s') })
    Write-Log '关闭游戏模式，已恢复电源设置'

    # —— 停采样（总是停）+ 出报告（-SkipReport 时只停不出）——
    $stopFile = Join-Path $Root 'perf.stop'
    [IO.File]::WriteAllText($stopFile, 'stop')
    $perfDir  = Join-Path $Root 'perf'
    $hasData  = (Test-Path $perfDir) -and ((Get-ChildItem $perfDir -Filter 'perf-*.csv' -ErrorAction SilentlyContinue).Count -gt 0)
    if ($hasData -and -not $SkipReport) {
        Start-Sleep -Seconds 3
        $report = Join-Path $Root 'Report-Perf.ps1'
        if (Test-Path $report) {
            try { & $report } catch { Write-Msg "        报告生成失败：$($_.Exception.Message)" 'DarkYellow' }
        }
    }

    return $true
}

# ---------- 状态 ----------
function Show-Status {
    $st = Get-State
    $running = Test-GameRunning
    $isAC = Test-OnAC
    $bootNow = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('s')
    $staleBoot = ($st.active -and $st.bootTime -and ($st.bootTime -ne $bootNow))
    $curScheme = Get-ActiveScheme
    $planName = Get-PlanName $curScheme
    $maxVal = Get-PowerValue -Scheme 'SCHEME_CURRENT' -Setting $MAXSTATE
    $vdev = Get-VDevStatus
    $exitDesc = switch ($ONEXIT) {
        'saver'  { '退出后切到节能计划（省电）' }
        'custom' { '退出后切到自定义电源计划' }
        default  { '退出后还原开启前的计划' }
    }

    Write-Host ''
    Write-Host '  ===== 游戏模式状态 =====' -ForegroundColor Cyan
    Write-Host ("  模式        : {0}" -f $(if ($st.active) { '游戏模式（已开）' } else { '日常模式' })) -ForegroundColor $(if ($st.active) { 'Green' } else { 'Gray' })
    if ($st.active -and $st.since) {
        Write-Host ("  开启时间    : {0}{1}" -f $st.since, $(if ($st.autoManaged) { '（自动接管）' } else { '（手动）' })) -ForegroundColor DarkGray
    }
    if ($staleBoot) {
        Write-Host '  [!] 这是重启前的记录，实际已不在游戏模式（下次自动任务或开/关操作会清理）' -ForegroundColor Yellow
    }
    Write-Host ("  电源计划    : {0}" -f $planName) -ForegroundColor Gray
    Write-Host ("  退出行为    : {0}" -f $exitDesc) -ForegroundColor Gray
    Write-Host ("  最大CPU状态 : {0}" -f $(if ($maxVal.AC -ne $null) { "$($maxVal.AC)% (AC) / $($maxVal.DC)% (DC)" } else { '未知' })) -ForegroundColor $(if ($maxVal.AC -eq 100) { 'Green' } elseif ($maxVal.AC -eq 99) { 'DarkYellow' } else { 'Gray' })
    if ($maxVal.AC -eq 99) { Write-Host '                → 睿频被锁，CPU 只能跑在基频附近（降温态）' -ForegroundColor DarkYellow }
    Write-Host ("  供电        : {0}" -f $(if ($isAC) { '已插电' } else { '电池供电（性能受限）' })) -ForegroundColor $(if ($isAC) { 'Green' } else { 'Yellow' })
    Write-Host ("  虚拟显示器  : {0}" -f $(switch ($vdev) { $true { '启用中' } $false { '已禁用' } default { '未配置/未找到' } })) -ForegroundColor Gray
    Write-Host ("  游戏进程    : {0}  → {1}" -f ($GAME_PROCS -join ', '), $(if ($running) { '运行中' } else { '未运行' })) -ForegroundColor $(if ($running) { 'Green' } else { 'Gray' })
    $task = Get-ScheduledTask -TaskName $TASK_NAME -ErrorAction SilentlyContinue
    Write-Host ("  自动切换    : {0}" -f $(if ($task) { $task.State } else { '未安装' })) -ForegroundColor Gray
    $sampling = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
                Where-Object { $_.CommandLine -like '*PerfLog.ps1*' }
    Write-Host ("  性能采样    : {0}" -f $(if ($sampling) { '运行中' } else { '未运行' })) -ForegroundColor $(if ($sampling) { 'Green' } else { 'Gray' })
    if ($st.active -and $st.manual -and -not $sampling) {
        Write-Host '                → 采样进程不在了，关模式时不会出报告' -ForegroundColor DarkYellow
    }
    Write-Host '  =========================' -ForegroundColor Cyan
    Write-Host ''
}

# ---------- 自动 ----------
function Invoke-Auto {
    $st = Get-State
    $running = Test-GameRunning

    # 重启遗留清理：上次开过模式没关就重启了，state 还写着 active。
    # powercfg /setactive 是持久的，电源计划会一直停在高性能；
    # 虚拟显示器则被系统重置回启用。两头不一致，这里一次性拉回退出态。
    if ($st.active) {
        $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('s')
        if ($st.bootTime -and $st.bootTime -ne $boot) {
            Write-Log "检测到重启（上次 $($st.bootTime) → 本次 $boot），清理遗留的游戏模式" 'WARN'
            Disable-GameMode -SkipReport | Out-Null
            $st = Get-State
        }
    }

    # 计划守卫：其他工具偷偷把电源计划改走就纠回来
    if ($st.active -and $st.perfScheme) {
        $cur = Get-ActiveScheme
        if ($cur -and $cur -ne $st.perfScheme) {
            $null = & powercfg /setactive $st.perfScheme 2>$null
            Write-Log "电源计划被外部改成 $cur，已纠回 $($st.perfScheme)" 'WARN'
        }
    }

    if ($running) {
        if (-not $st.active) {
            Write-Msg '检测到游戏启动，自动开启游戏模式' 'Green'
            Enable-GameMode -Manual $false | Out-Null
            $s = Get-State
            $s.autoManaged = $true
            $s.lastRunning = (Get-Date).ToString('s')
            Save-State $s
        } else {
            $s = Get-State
            $s.lastRunning = (Get-Date).ToString('s')
            if (-not $s.autoManaged) { $s.autoManaged = $true }
            Save-State $s
        }
        return
    }

    if ($st.active -and $st.autoManaged) {
        $last = $null
        if ($st.lastRunning) { $last = [datetime]::Parse($st.lastRunning) }
        elseif ($st.since)   { $last = [datetime]::Parse($st.since) }
        if (-not $last) { $last = Get-Date }
        if (((Get-Date) - $last).TotalSeconds -ge $AUTO_OFF_GRACE) {
            Write-Msg '游戏已退出，自动切换' 'Green'
            Disable-GameMode | Out-Null
        }
    }

    # 防呆：手动开了模式却一直没开游戏（autoManaged 永远是 false），
    # 超过配置的小时数就自动还原，避免整晚睿频空烧
    if ($st.active -and -not $st.autoManaged -and $st.since) {
        try {
            $sinceTime = [datetime]::Parse($st.since)
            if (((Get-Date) - $sinceTime).TotalHours -ge $IDLE_HOURS) {
                Write-Log "手动模式闲置超过 $IDLE_HOURS 小时且从未检测到游戏，自动还原" 'WARN'
                Disable-GameMode -SkipReport | Out-Null
            }
        } catch {}
    }
}

# ---------- 主入口 ----------
try {
    if ($Status) { Show-Status }
    elseif ($Auto) {
        # 自动模式由计划任务 + VBS 在无控制台环境里调用，Write-Host 在这种宿主下
        # 可能拖慢甚至挂住（拿不到控制台句柄），所以全程静默，只写日志
        $script:Quiet = $true
        Invoke-Auto
    }
    elseif ($On) {
        if (-not $Quiet) { Write-Host '' ; Write-Host '  >>> 开启游戏模式' -ForegroundColor Green }
        Enable-GameMode -Manual $true | Out-Null
        if (-not $Quiet) { Write-Host '' ; Write-Host '  完成。可以开游戏了。' -ForegroundColor Green ; Write-Host '' }
    }
    elseif ($Off) {
        if (-not $Quiet) { Write-Host '' ; Write-Host '  >>> 关闭游戏模式' -ForegroundColor Yellow }
        Disable-GameMode | Out-Null
        if (-not $Quiet) { Write-Host '' ; Write-Host '  完成。' -ForegroundColor Yellow ; Write-Host '' }
    }
    else {
        Show-Status
        if (-not $Quiet) { Write-Host '  用法: GameMode.ps1 -On | -Off | -Status | -Auto' -ForegroundColor DarkGray ; Write-Host '' }
    }
    exit 0
}
catch {
    if (-not $Quiet) {
        Write-Host ''
        Write-Host "  [错误] $($_.Exception.Message)" -ForegroundColor Red
        Write-Host ''
    }
    Write-Log "异常: $($_.Exception.Message)" 'ERROR'
    exit 1
}
