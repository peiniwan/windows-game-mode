# 注册「游戏模式自动切换」计划任务
# 每分钟检查一次配置里的游戏进程：启动就开、退出后自动切换

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$ps1  = Join-Path $Root 'GameMode.ps1'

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

$taskName = 'GameModeAuto'
$graceSeconds = 180
$cfgPath = Join-Path $Root 'config.json'
if (Test-Path $cfgPath) {
    try {
        $cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $n = Get-Cfg $cfg 'autoSwitch.taskName' ''
        if ($n) { $taskName = [string]$n }
        $g = Get-Cfg $cfg 'autoSwitch.exitGraceSeconds' 0
        if ($g) { $graceSeconds = [int]$g }
    } catch {}
}

if (-not (Test-Path $ps1)) { throw "找不到 GameMode.ps1: $ps1" }

# 如果 config.json 不存在或 games 为空，先自动扫一遍本机游戏
$cfgPath = Join-Path $Root 'config.json'
$needScan = $true
if (Test-Path $cfgPath) {
    try {
        $tmpCfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if (@($tmpCfg.games | Where-Object { $_ -and $_.process }).Count -gt 0) { $needScan = $false }
    } catch {}
}
if ($needScan) {
    $scanner = Join-Path $Root 'Scan-Games.ps1'
    if (Test-Path $scanner) {
        Write-Host ''
        Write-Host '  还没有配置游戏，先扫描本机已安装的游戏...' -ForegroundColor Cyan
        & $scanner
        try { $tmpCfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $tmpCfg = $null }
        if (-not $tmpCfg -or @($tmpCfg.games | Where-Object { $_ -and $_.process }).Count -eq 0) {
            Write-Host ''
            Write-Host '  [错误] 没有扫描到游戏，config.json 里也没有配置 games。' -ForegroundColor Red
            Write-Host '         请手动编辑 config.json 的 games，再运行本脚本。' -ForegroundColor Yellow
            Write-Host ''
            exit 1
        }
    }
}

# 用 wscript.exe 跑 VBS 中转，样式 0 隐藏窗口。
# 直接让任务执行 powershell.exe 的话，Win10 下 Interactive 类型每次都会闪一个 conhost 黑框，
# -WindowStyle Hidden 压不住（那个参数只隐藏 PowerShell 自己的窗口，压不住 conhost 的创建）。
$vbs = Join-Path $Root 'Run-Auto.vbs'
if (-not (Test-Path $vbs)) { throw "找不到 Run-Auto.vbs: $vbs" }

Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue

$action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument ('"{0}"' -f $vbs)

$trigLogon = New-ScheduledTaskTrigger -AtLogOn
$trigLoop  = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
    -RepetitionInterval (New-TimeSpan -Minutes 1) `
    -RepetitionDuration (New-TimeSpan -Days 3650)

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5) `
    -MultipleInstances IgnoreNew

$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" `
    -LogonType Interactive -RunLevel Highest

Register-ScheduledTask -TaskName $taskName -Action $action `
    -Trigger @($trigLogon, $trigLoop) -Settings $settings -Principal $principal `
    -Description '按游戏进程自动切换电源计划（高性能 / 省电）' -Force | Out-Null

Write-Host ''
Write-Host '  [OK] 自动切换已安装' -ForegroundColor Green
Write-Host "       任务名: $taskName（每分钟自检一次）" -ForegroundColor Gray
Write-Host "       检测到游戏进程会自动切性能模式，退出 $graceSeconds 秒后自动切换。" -ForegroundColor Gray
Write-Host '       不想要了就跑「卸载自动切换.bat」。' -ForegroundColor DarkGray
Write-Host ''
