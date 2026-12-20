<#
.SYNOPSIS
    扫描本机已安装的游戏（Steam / Epic / GOG），把结果写进 config.json 的 games 列表。

.DESCRIPTION
    扫描来源：
      - Steam：注册表 SteamPath + steamapps\libraryfolders.vdf + appmanifest_*.acf
      - Epic Games：%ProgramData%\Epic\EpicGamesLauncher\Data\Manifests\*.item
      - GOG：注册表 HKLM\SOFTWARE\WOW6432Node\GOG.com\Games

    每个游戏写入 name / process / exe 三项。主 exe 取游戏目录里最大的可执行文件，
    自动跳过 redist、directx、support、engine、launcher、uninstaller 等噪音。
    已存在于 config.json 的游戏保留，只追加新发现的（按 exe 路径 / 进程名去重）。

.PARAMETER DryRun
    只列出找到的游戏，不写 config.json。

.PARAMETER Replace
    用扫描结果替换 config.json 里现有的 games 列表（默认是合并追加）。

.EXAMPLE
    .\Scan-Games.ps1
    .\Scan-Games.ps1 -DryRun
    .\Scan-Games.ps1 -Replace
#>
param(
    [switch]$DryRun,
    [switch]$Replace
)

$ErrorActionPreference = 'Stop'
$Root        = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigFile  = Join-Path $Root 'config.json'
$ExampleFile = Join-Path $Root 'config.example.json'

# 看起来像游戏安装/卸载/运行库/工具的可执行文件，不算主程序
$NOISE_NAME = '(?i)^(unins|uninstall|vcredist|vc_redist|dxsetup|dxwebsetup|setup|install|oalinst|dotnet|redist|crash|errorreporter|easyanticheat|eac|battleye|belauncher|launcher|updater|patcher|7za|vconsole2|epicwebhelper|steamwebhelper|steamerrorreporter|start_protected_game|beservice|ue4prereqsetup|ueprereqsetup)'
# 这些目录下的一般不是游戏主程序
$NOISE_PATH = '(?i)\\(_commonredist|redist|redistributables?|directx|support|easyanticheat|battleye|engine|legacy|crashreport|crashreporter|installers?|tools)\\'

# ---------- 在游戏目录里找主 exe ----------
function Find-GameExe {
    param([string]$Dir)
    if (-not $Dir -or -not (Test-Path -LiteralPath $Dir)) { return $null }
    try {
        $exes = Get-ChildItem -LiteralPath $Dir -Recurse -Filter '*.exe' -Depth 6 -ErrorAction SilentlyContinue |
            Where-Object {
                $n = [IO.Path]::GetFileNameWithoutExtension($_.Name)
                ($n -notmatch $NOISE_NAME) -and ($_.FullName -notmatch $NOISE_PATH)
            }
        $best = $exes | Sort-Object Length -Descending | Select-Object -First 1
        if ($best) { return $best.FullName }
    } catch {}
    return $null
}

function New-GameEntry {
    param([string]$Name, [string]$Exe)
    return [pscustomobject]@{
        name    = $Name
        process = [IO.Path]::GetFileNameWithoutExtension($Exe)
        exe     = $Exe
    }
}

# ---------- Steam ----------
function Get-SteamLibraries {
    $libs = New-Object System.Collections.Generic.List[string]
    $steamPath = $null
    foreach ($k in @('HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
        try {
            $p = Get-ItemProperty -Path $k -ErrorAction Stop
            if ($p.SteamPath)   { $steamPath = [string]$p.SteamPath;   break }
            if ($p.InstallPath) { $steamPath = [string]$p.InstallPath; break }
        } catch {}
    }
    if (-not $steamPath) { return $libs }
    $steamPath = $steamPath -replace '/', '\'
    if (Test-Path -LiteralPath $steamPath) { $libs.Add($steamPath) }

    $vdf = Join-Path $steamPath 'steamapps\libraryfolders.vdf'
    if (Test-Path -LiteralPath $vdf) {
        try {
            $txt = Get-Content -LiteralPath $vdf -Raw -Encoding UTF8
            foreach ($m in [regex]::Matches($txt, '"path"\s+"([^"]+)"')) {
                $p = $m.Groups[1].Value -replace '\\\\', '\' -replace '/', '\'
                if ($p -and (Test-Path -LiteralPath $p) -and -not ($libs -contains $p)) { $libs.Add($p) }
            }
        } catch {}
    }
    return $libs
}

function Get-SteamGames {
    $out = @()
    foreach ($lib in (Get-SteamLibraries)) {
        $sa = Join-Path $lib 'steamapps'
        if (-not (Test-Path -LiteralPath $sa)) { continue }
        $acfs = Get-ChildItem -LiteralPath $sa -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue
        foreach ($a in $acfs) {
            try {
                $txt = Get-Content -LiteralPath $a.FullName -Raw -Encoding UTF8 -ErrorAction Stop
            } catch { continue }
            if (-not $txt) { continue }
            $name = [regex]::Match($txt, '"name"\s+"([^"]+)"').Groups[1].Value
            $dir  = [regex]::Match($txt, '"installdir"\s+"([^"]+)"').Groups[1].Value
            if (-not $name -or -not $dir) { continue }
            # 运行库/工具类条目不算游戏
            if ($name -match '(?i)redistributable|steam linux runtime|proton|steamvr|wallpaper engine|soundtrack') { continue }
            $gdir = Join-Path $sa ('common\' + $dir)
            if (-not (Test-Path -LiteralPath $gdir)) { continue }
            $exe = Find-GameExe $gdir
            if (-not $exe) { continue }
            $out += (New-GameEntry -Name $name -Exe $exe)
        }
    }
    return $out
}

# ---------- Epic Games ----------
function Get-EpicGames {
    $out = @()
    $dir = Join-Path $env:ProgramData 'Epic\EpicGamesLauncher\Data\Manifests'
    if (-not (Test-Path -LiteralPath $dir)) { return $out }
    foreach ($f in (Get-ChildItem -LiteralPath $dir -Filter '*.item' -ErrorAction SilentlyContinue)) {
        try {
            $j = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
            $name = [string]$j.DisplayName
            $loc  = [string]$j.InstallLocation
            if (-not $name -or -not $loc -or -not (Test-Path -LiteralPath $loc)) { continue }
            $exe = $null
            if ($j.LaunchExecutable) {
                $cand = Join-Path $loc ([string]$j.LaunchExecutable -replace '/', '\')
                if (Test-Path -LiteralPath $cand) { $exe = $cand }
            }
            if (-not $exe) { $exe = Find-GameExe $loc }
            if (-not $exe) { continue }
            $out += (New-GameEntry -Name $name -Exe $exe)
        } catch {}
    }
    return $out
}

# ---------- GOG ----------
function Get-GogGames {
    $out = @()
    foreach ($key in @('HKLM:\SOFTWARE\WOW6432Node\GOG.com\Games', 'HKLM:\SOFTWARE\GOG.com\Games')) {
        if (-not (Test-Path $key)) { continue }
        foreach ($sub in (Get-ChildItem -Path $key -ErrorAction SilentlyContinue)) {
            try {
                $p = Get-ItemProperty -Path $sub.PSPath -ErrorAction Stop
                $name = [string]$p.gameName
                $dir  = [string]$p.path
                if (-not $name -or -not $dir -or -not (Test-Path -LiteralPath $dir)) { continue }
                $exe = $null
                if ($p.exe) {
                    $cand = Join-Path $dir ([string]$p.exe)
                    if (Test-Path -LiteralPath $cand) { $exe = $cand }
                }
                if (-not $exe) { $exe = Find-GameExe $dir }
                if (-not $exe) { continue }
                $out += (New-GameEntry -Name $name -Exe $exe)
            } catch {}
        }
    }
    return $out
}

# ---------- 汇总去重 ----------
$found = @()
$found += Get-SteamGames
$found += Get-EpicGames
$found += Get-GogGames

$seen = @{}
$uniq = @()
foreach ($g in $found) {
    $key = ([string]$g.exe).ToLower()
    if (-not $seen.ContainsKey($key)) {
        $seen[$key] = $true
        $uniq += $g
    }
}

Write-Host ''
Write-Host '  ===== 扫描本机游戏 =====' -ForegroundColor Cyan
if ($uniq.Count -eq 0) {
    Write-Host '  没扫描到游戏（支持 Steam / Epic / GOG）。' -ForegroundColor Yellow
    Write-Host '  可以在 config.json 的 games 里手动添加：{"name":"...","process":"xxx","exe":"D:\\...\\xxx.exe"}' -ForegroundColor DarkGray
    Write-Host ''
    exit 0
}

$i = 0
foreach ($g in $uniq) {
    $i++
    Write-Host ("  [{0}] {1}" -f $i, $g.name) -ForegroundColor Green
    Write-Host ("      进程: {0}     {1}" -f $g.process, $g.exe) -ForegroundColor DarkGray
}
Write-Host ''

if ($DryRun) {
    Write-Host '  （-DryRun：没有写 config.json）' -ForegroundColor DarkGray
    Write-Host ''
    exit 0
}

# ---------- 合并写入 config.json ----------
$cfg = $null
if (Test-Path -LiteralPath $ConfigFile) {
    try {
        $cfg = Get-Content -LiteralPath $ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        Write-Host "  [错误] config.json 解析失败：$($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}
if (-not $cfg) {
    if (Test-Path -LiteralPath $ExampleFile) {
        $cfg = Get-Content -LiteralPath $ExampleFile -Raw -Encoding UTF8 | ConvertFrom-Json
    } else {
        $cfg = [pscustomobject]@{}
    }
}

$existing = @()
if (-not $Replace -and $cfg.PSObject.Properties['games'] -and $cfg.games) {
    $existing = @($cfg.games)
}

$haveExe = @{}
$haveProc = @{}
foreach ($e in $existing) {
    if ($e.exe)     { $haveExe[([string]$e.exe).ToLower()] = $true }
    if ($e.process) { $haveProc[([string]$e.process -replace '\.exe$', '').ToLower()] = $true }
}

$added = 0
foreach ($g in $uniq) {
    if ($haveExe.ContainsKey(([string]$g.exe).ToLower())) { continue }
    if ($haveProc.ContainsKey(([string]$g.process).ToLower())) { continue }
    $existing += $g
    $added++
}

$cfg | Add-Member -NotePropertyName games -NotePropertyValue @($existing) -Force
try {
    $cfg | ConvertTo-Json -Depth 8 | Set-Content -Path $ConfigFile -Encoding UTF8
} catch {
    Write-Host "  [错误] 写入 config.json 失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

Write-Host ("  已写入 config.json：新增 {0} 个，现在共 {1} 个游戏。" -f $added, @($existing).Count) -ForegroundColor Green
Write-Host '  重启后依然有效（配置存在硬盘上）；自动切换要装过「安装自动切换.bat」才会每分钟自检。' -ForegroundColor DarkGray
Write-Host ''
