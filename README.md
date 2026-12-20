# windows-game-mode

**开游戏自动切高性能，退出自动切省电。** 纯 PowerShell 的 Windows 电源计划自动开关，无需安装、无后台服务、不注入游戏进程。

[![release](https://img.shields.io/github/v/release/peiniwan/windows-game-mode)](https://github.com/peiniwan/windows-game-mode/releases/latest)
[![license](https://img.shields.io/github/license/peiniwan/windows-game-mode)](LICENSE)
[![platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D6)](#环境要求)
[![powershell](https://img.shields.io/badge/PowerShell-5.1-5391FE)](#环境要求)

![查看状态窗口：日常模式下退出行为设为切节能计划](docs/status.png)

## 它会做什么

- 检测到 `games` 里配置的游戏进程 → 切高性能电源计划，把处理器睿频放开（最大处理器状态 100%）
- 游戏退出后（默认等 3 分钟）→ 把改过的参数还回去，再按配置切到 **Windows「节能」计划**（或还原开启前的计划）
- 重启不残留：`powercfg /setactive` 是持久的，上次忘了关，开机后自动清理
- 可选：禁虚拟显示器、登记 GPU 首选项、结束会注入游戏的叠加层进程
- 附带性能采样报告：关游戏时自动判断有没有撞温度墙、瓶颈在 CPU 还是 GPU

## 为什么需要

很多笔记本平时会把「最大处理器状态」设成 99% 锁住睿频来降温（CPU 停在基频附近，安静、凉快），打游戏时再手动改回 100%；或者平时用平衡，开游戏才切高性能。每次翻控制面板太烦，忘了改回去又整晚睿频空烧。

这个工具用计划任务盯住游戏进程，自动帮你切。
它来自给《荒野大镖客 2》排障时做的一个开关，后来改成了通用版。

**目录**：[快速开始](#快速开始) · [配置说明](#配置说明) · [它改了什么](#它改了什么) · [踩过的坑](#踩过的坑) · [性能采样报告](#性能采样报告) · [常见问题](#常见问题)

## 环境要求

- Windows 10 / 11，Windows PowerShell 5.1（系统自带，不需要装 PowerShell 7）
- 管理员权限（改电源计划、禁/启 PnP 虚拟显示器、注册计划任务）
- 性能采样里的 GPU 数据依赖 NVIDIA 的 `nvidia-smi`（官方驱动自带）；没有也不影响切换

## 快速开始

**1. 下载**

到 [Releases](https://github.com/peiniwan/windows-game-mode/releases/latest) 下载最新的 `windows-game-mode-v*.zip` 解压到任意目录，或者 `git clone` 本仓库。

**2. 扫描游戏**

双击 `扫描游戏.bat`：自动扫描 Steam / Epic / GOG 里已安装的游戏，把找到的 `name` / `process` / `exe` 写进 `config.json`（已有的保留，只追加新发现的，重复运行不会重复添加）。

扫出来的名单可以在 `config.json` 里增删。不想用扫描，就把 `config.example.json` 复制为 `config.json` 手写 `games`：

```json
{
  "games": [
    { "name": "Red Dead Redemption 2", "process": "RDR2", "exe": "D:\\games\\RDR2.exe" }
  ],
  "power": { "onExit": "saver" }
}
```

没写的字段会用默认值，完整字段见下面的[配置说明](#配置说明)。

**3. 用起来**

| 入口 | 作用 |
|---|---|
| `查看状态.bat` | 看当前模式、电源计划、配置是否读到 |
| `扫描游戏.bat` | 扫描 Steam / Epic / GOG 已安装游戏并写入 `config.json` |
| `开游戏模式.bat` / `关游戏模式.bat` | 手动开 / 关（开完再启动游戏，零延迟） |
| `安装自动切换.bat` | 注册每分钟自检的计划任务（弹 UAC）；之后开游戏自动切、退游戏自动跳 |
| `卸载自动切换.bat` | 删除计划任务并还原 |
| `看性能报告.bat` | 单独看最近一次采样的报告 |

> 计划任务的重复间隔最小是 1 分钟（Windows 的硬限制），所以自动模式最坏要等 60 秒才检测到游戏启动。想要零延迟就手动点 `开游戏模式.bat` 再开游戏。

## 配置说明

```json
{
  "games": [
    { "name": "Red Dead Redemption 2", "process": "RDR2", "exe": "D:\\games\\RDR2.exe" }
  ],
  "power": {
    "highPerfPlan": "",
    "unlockBoost": true,
    "boostMode": 2,
    "maxState": 100,
    "onExit": "saver",
    "saverPlan": "",
    "customPlan": "",
    "autoCreateSaverPlan": true
  },
  "virtualDisplay": { "instanceId": "" },
  "gpuPreference": { "enable": false, "value": "GpuPreference=2;" },
  "killProcesses": [],
  "autoSwitch": { "taskName": "GameModeAuto", "exitGraceSeconds": 180, "idleTimeoutHours": 6 },
  "perfSampling": { "enabled": true, "intervalSeconds": 5, "idleIntervalSeconds": 60, "baseClockMHz": 0, "vramMinMB": 0 }
}
```

| 字段 | 默认 | 说明 |
|---|---|---|
| `games[].process` | - | 进程名（不带 `.exe`）。检测到它在运行就开启游戏模式 |
| `games[].exe` | - | 可选。exe 全路径，开启 `gpuPreference` 时用它写 GPU 首选项 |
| `power.highPerfPlan` | `""` | 高性能计划 GUID。留空则按名字（高性能 / High performance）自动找 |
| `power.unlockBoost` | `true` | 开启时是否把睿频与最大处理器状态放开 |
| `power.boostMode` | `2` | 处理器性能提升模式；2 = Aggressive（允许睿频） |
| `power.maxState` | `100` | 最大处理器状态 %。日常设 99 会把 CPU 锁在基频，这里要 100 |
| `power.onExit` | `restore` | 退出游戏后的去处：`restore` 还原开启前的计划；`saver` 切到节能计划；`custom` 切到 `customPlan` |
| `power.saverPlan` | `""` | 节能计划 GUID。留空按名字（节能 / Power saver）找 |
| `power.customPlan` | `""` | `onExit` 为 `custom` 时使用的计划 GUID |
| `power.autoCreateSaverPlan` | `true` | 系统没有节能计划时，用 Windows 内置模板自动创建 |
| `virtualDisplay.instanceId` | `""` | 虚拟显示器 PnP 实例 ID（如 `ROOT\DISPLAY\0000`）。开启时禁用，关闭时恢复；留空不处理 |
| `gpuPreference.enable` | `false` | 开启时是否给 `games[].exe` 写「优先使用高性能 GPU」 |
| `gpuPreference.value` | `"GpuPreference=2;"` | 写入 `HKCU\Software\Microsoft\DirectX\UserGpuPreferences` 的值 |
| `killProcesses` | `[]` | 开启前要结束的进程名，例如会往游戏里注入 DLL 的叠加层工具 |
| `autoSwitch.taskName` | `GameModeAuto` | 计划任务名 |
| `autoSwitch.exitGraceSeconds` | `180` | 游戏退出后等多少秒再切（再加最多 60 秒的轮询） |
| `autoSwitch.idleTimeoutHours` | `6` | 手动开了模式但一直没进游戏，多少小时后自动还原 |
| `perfSampling.enabled` | `true` | 是否启动后台性能采样 |
| `perfSampling.intervalSeconds` | `5` | 游戏运行时的采样间隔 |
| `perfSampling.idleIntervalSeconds` | `60` | 游戏未运行时的采样间隔 |
| `perfSampling.baseClockMHz` | `0` | CPU 基准频率 MHz；0 自动读取 |
| `perfSampling.vramMinMB` | `0` | 报告只统计显存高于该值的采样点；0 不筛。有些游戏主菜单就占 2.8GB 显存且 GPU 空闲，设 3000 可把主菜单排除 |

`config.json`、`state.json`、`gamemode.log`、`perf/` 都在 `.gitignore` 里，不会进仓库。

## 它改了什么

**开启（-On）**

1. 结束 `killProcesses` 里列出的进程（可选）
2. `powercfg /setactive` 切到高性能计划，把「处理器性能提升模式」设为 `boostMode`、「最大处理器状态」设为 `maxState`（可选，`unlockBoost`）
3. 禁用 `virtualDisplay.instanceId`（可选）
4. 往 `UserGpuPreferences` 写 GPU 首选项（可选）
5. 把原计划、原参数值存进 `state.json`，拉起 `PerfLog.ps1` 采样

**关闭（-Off）**

1. 把高性能计划的两个参数还原成开启前的值
2. 按 `power.onExit` 切到目标计划：`restore` = 开启前的计划；`saver` = 节能计划；`custom` = 指定计划
3. 恢复虚拟显示器、还原/删除 GPU 首选项
4. 停采样，生成性能报告

## 踩过的坑

- **计划任务每分钟闪一个黑框**：Win10 下计划任务动作直接设 `powershell.exe` + Interactive，每次都会创建 conhost 窗口，`-WindowStyle Hidden` 只隐藏 PowerShell 自己的窗口，拦不住。改成 `wscript.exe` 跑 `Run-Auto.vbs`，`shell.Run cmdLine, 0, False` 全程无窗口。
- **电源计划切换是持久的**：设备重启后仍然停在高性能，而 `state.json` 还写着 `active=true`，再点「开」会被当成「已经开了」拒绝。现在 `state.json` 存了 `bootTime`，每次 `-Auto` 和 `-On` 都对比 `LastBootUpTime`，对不上就先把遗留模式清掉。
- **最大处理器状态 99% 的坑**：很多「降温」做法就是把处理器最大状态设成 99%（锁基频）。如果只切电源计划、不改这个值，游戏还是跑在锁频状态。

## 性能采样报告

游戏在跑时每 5 秒采一行 CSV（CPU 实际频率、负载、温度；GPU 温度、利用率、功耗、SM 时钟、显存；游戏进程是否在跑），没在跑切 60 秒一行。关闭游戏模式时自动输出均值 / 最高 / 最低，并给出：

- **降频**：把游戏时段切前后两半，平均频率掉 ≥12% → 判撞温度墙
- **瓶颈**：GPU 平均利用率 ≥95% 显卡吃满；≤60% 在等 CPU
- **功耗墙**：GPU 负载 ≥60% 但平均功耗偏低
- **样本作废**：GPU 平均负载 <20% 时直接说「这段没在跑游戏，结论不成立」

![性能采样报告：约 27 分钟游戏采样，292 个采样点](docs/report.png)

*示例为一次约 27 分钟的游戏采样。没有 NVIDIA 卡或采样里没有显存数据时，相关列留空，其余照常。*

## 常见问题

- **能用在我的电脑上吗？** 能。默认值不绑定具体机型：高性能 / 节能计划按名字查找；虚拟显示器、GPU 首选项、注入进程清单默认都是关的，需要才配。
- **为什么退出后要切节能而不是还原？** 按你的用法选：`onExit: "restore"` 回到开游戏前的计划，`"saver"` 切到节能，`"custom"` 用自己指定的计划。
- **杀毒软件报毒？** 脚本会调用 `powercfg`、`Get-PnpDevice`、注册计划任务，都属正常系统操作；全部源码可读，没有编译二进制。
- **游戏启动器也算游戏进程吗？** 把启动器的进程名加进 `games` 即可（比如 Rockstar 的 `PlayRDR2`）。
- **节能计划在我系统里看不到？** Windows 10/11 默认隐藏了「节能」计划，本工具会在需要时用 `powercfg /duplicatescheme` 从内置模板创建一个。
- **重启后还生效吗？** 生效。`config.json` 和计划任务都存在硬盘上；计划任务登录时自动启动、之后每分钟检查一次。开机时如果发现上次游戏模式没关，会先把遗留状态清掉。
- **扫描能识别哪些平台？扫错了怎么办？** Steam（注册表 + 全部库目录的 `appmanifest_*.acf`）、Epic（`*.item` 清单）、GOG（注册表）。主 exe 取游戏目录里最大的可执行文件，会跳过 redist、directx、support、engine、launcher、installer 这类噪音。个别游戏有多个启动 exe（比如 DX11 / DX12 各一个），扫错了直接改 `config.json` 里那条的 `process` / `exe`。

## 目录结构

```
GameMode.ps1          主程序：-On / -Off / -Status / -Auto
PerfLog.ps1           后台采样
Report-Perf.ps1       性能报告
Install-Auto.ps1      注册计划任务（无窗口，wscript + VBS）
Uninstall-Auto.ps1    卸载计划任务并还原
Run-Auto.vbs          无窗口启动 GameMode.ps1 -Auto
config.example.json   配置模板
Scan-Games.ps1        扫描本机已安装的游戏并写入 config.json
docs/                 README 截图
*.bat                 双击入口（GBK 编码，中文 Windows 用）
```

## License

MIT。见 [LICENSE](LICENSE)。
