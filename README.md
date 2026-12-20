# windows-game-mode

Windows 的"游戏模式"自动开关：**开游戏自动切高性能并放开 CPU 睿频，退出后自动切到省电（节能）计划**（或还原开启前的计划）。

纯 PowerShell 脚本，无安装包、无后台服务、不注入游戏进程。四个脚本全是文本，读得懂、改得动。

## 解决什么问题

很多人会在笔记本上把"最大处理器状态"设成 99% 来关睿频降温（CPU 锁在基频，安静、凉快），打游戏时再手动改回 100%。或者反过来，平时用平衡，打游戏才切高性能。

每次开游戏前都要翻控制面板的电源选项，退出后忘了改回去，机器就整晚睿频空烧。这个工具用计划任务盯住游戏进程：

- 检测到游戏启动 → 切到高性能计划、放开睿频（可选：禁用虚拟显示器、登记 GPU 首选项、结束指定注入类进程）
- 游戏退出（默认等 3 分钟）→ 还原高性能计划里动过的参数，然后按配置切到**节能计划**或**开启前的计划**

## 功能

- 进程触发自动切换；计划任务每分钟检查一次，最坏延迟 60 秒
- **快照式还原**：开启前先存下高性能计划里的睿频参数原值，退出时写回去，不弄丢你日常的调设置
- **开机残留清理**：`powercfg /setactive` 是持久的，重启不会自动恢复；记录开机时间 `bootTime`，下次开机发现上次没关就自动还原
- **无窗口计划任务**：用 `wscript.exe` + VBS 的隐藏方式启动，不闪黑框
- **计划守卫**：游戏模式开着时，别的软件把电源计划切走，每分钟会纠正回来
- **防呆**：手动开了模式但一局都没开，默认 6 小时后自动还原
- **性能采样报告**：游戏期间每 5 秒采一次 CPU 频率/温度/负载、GPU 温度/占用/功耗/显存，退出时自动输出均值与前后半段降频判断
- 全部行为通过 `config.json` 配置，不想要的功能留空或关掉

## 环境要求

- Windows 10 / 11，Windows PowerShell 5.1（系统自带）
- 管理员权限（改电源计划、禁/启 PnP 虚拟显示器、注册计划任务）
- 性能采样里的 GPU 数据依赖 NVIDIA 的 `nvidia-smi`（官方驱动自带）；没有也不影响切换

## 快速开始

1. 下载或 `git clone` 到任意目录。
2. 把 `config.example.json` 复制一份为 `config.json`，按下面的说明改（至少填 `games`）。
3. 双击 `查看状态.bat`，确认能读到你的配置和电源计划。
4. 手动用法：双击 `开游戏模式.bat` / `关游戏模式.bat`。
5. 自动用法：双击 `安装自动切换.bat`（会弹 UAC），注册一个每分钟自检的计划任务。之后从任何入口启动游戏都会自动切；不想要了跑 `卸载自动切换.bat`。

> 计划任务最小重复间隔是 1 分钟（Windows 的硬限制），所以最坏要等 60 秒才被检测到。想要零延迟，手动点 `开游戏模式.bat` 再启动游戏，或者自己写一个 bat：先 `GameMode.ps1 -On` 再启动游戏。

## 配置说明（config.json）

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

配置文件里没有的键会使用默认值。`state.json`、`gamemode.log`、`perf/` 和 `config.json` 不进仓库（`.gitignore`）。

## 它到底改了什么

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

## 踩过的坑（也是这工具和一般脚本的差别）

- **计划任务每分钟闪一个黑框**：Win10 下计划任务动作直接设 `powershell.exe` + Interactive，每次都会创建 conhost 窗口，`-WindowStyle Hidden` 只隐藏 PowerShell 自己的窗口，拦不住。改成 `wscript.exe` 跑 `Run-Auto.vbs`，`shell.Run cmdLine, 0, False` 全程无窗口。
- **电源计划切换是持久的**：设备重启后仍然停在高性能，而 `state.json` 还写着 `active=true`，再点"开"会被当成"已经开了"拒绝。现在 `state.json` 存了 `bootTime`，每次 `-Auto` 和 `-On` 都对比 `LastBootUpTime`，对不上就先把遗留模式清掉。
- **最大处理器状态 99% 的坑**：很多"降温"做法就是把处理器最大状态设成 99%（锁基频）。如果只切电源计划、不改这个值，游戏还是跑在锁频状态。

## 性能采样报告

`开关游戏模式` 期间后台每 5 秒一行 CSV：CPU 实际频率、负载、温度（ACPI）；GPU 温度、利用率、功耗、SM 时钟、显存；游戏进程是否在跑。
关闭时自动输出均值/最高/最低，并给出：

- **降频**：把游戏时段切前后两半，平均频率掉 ≥12% → 判撞温度墙
- **瓶颈**：GPU 平均利用率 ≥95% 显卡吃满；≤60% 在等 CPU
- **功耗墙**：GPU 负载 ≥60% 但平均功耗偏低
- **样本作废**：GPU 平均负载 <20% 时直接说"这段没在跑游戏，结论不成立"

没有 NVIDIA 卡、或者采样里没有显存数据时，相关列留空，其余照常。

## 常见问题

- **能用在我的电脑上吗？** 能。默认值不绑定具体机型：高性能/节能计划按名字查找；虚拟显示器、GPU 首选项、注入进程清单默认都是关的，需要才配。
- **为什么退出后要切节能而不是还原？** 按你的用法选：`onExit: "restore"` 回到开游戏前的计划，`"saver"` 切到节能，`"custom"` 用自己指定的计划。
- **杀毒软件报毒？** 脚本会调用 `powercfg`、`Get-PnpDevice`、注册计划任务，都属正常系统操作；全部源码可读，没有编译二进制。
- **游戏启动器也算游戏进程吗？** 把启动器的进程名加进 `games` 即可（比如 Rockstar 的 `PlayRDR2`）。

## 目录结构

```
GameMode.ps1          主程序：-On / -Off / -Status / -Auto
PerfLog.ps1           后台采样
Report-Perf.ps1       性能报告
Install-Auto.ps1      注册计划任务（无窗口，wscript + VBS）
Uninstall-Auto.ps1    卸载计划任务并还原
Run-Auto.vbs          无窗口启动 GameMode.ps1 -Auto
config.example.json   配置模板
开游戏模式.bat 等      双击入口（GBK 编码，中文 Windows 用）
```

## License

MIT。见 [LICENSE](LICENSE)。
