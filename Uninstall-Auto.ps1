# 移除「游戏模式自动切换」计划任务，并把系统恢复成关闭后的状态

$ErrorActionPreference = 'Continue'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$ps1  = Join-Path $Root 'GameMode.ps1'

$taskName = 'GameModeAuto'
$cfgPath = Join-Path $Root 'config.json'
if (Test-Path $cfgPath) {
    try {
        $cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($cfg.autoSwitch -and $cfg.autoSwitch.taskName) { $taskName = [string]$cfg.autoSwitch.taskName }
    } catch {}
}

Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
Write-Host ''
Write-Host '  [OK] 自动切换任务已删除' -ForegroundColor Green

if (Test-Path $ps1) {
    & $ps1 -Off -Quiet
    Write-Host '       系统已恢复' -ForegroundColor Gray
}
Write-Host ''
