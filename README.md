# arcfox-charge — Razr 50 Ultra 充电上限与旁路供电模块

适用于 Motorola Razr 50 Ultra（`arcfox` / XT2451-4，Android 15，KernelSU）。

![ArcFox 充电控制 WebUI 界面截图](docs/screenshots/Stitch_20261228_122809.png)

*从左到右：充电中、停充、充电上限与旁路/低电保护设置。*

## 功能

- **充电上限**：设置“暂停电量”和“恢复电量”（借鉴 ACC 的 `pause_capacity` / `resume_capacity`）。
  电量达到暂停值即停充；停充后保持到电量降到恢复值才重新充电。
- **旁路供电**：`BYPASS=1` 时无视上限，插电时始终停充、只使用外部供电。
- **旁路低电保护**：默认 `BYPASS_MIN=20`。旁路开启时电量降到阈值以下临时允许充电，充到阈值 +2% 后恢复旁路，
  避免拔电后自然放电到关机、插电也不充。
- **停充后自动输入重协商**：停充状态（PAUSE 或 BYPASS）下，若输入源在线、输入电流 <20mA 且电池放电 >=50mA，
  daemon 会临时将 `force_charger_suspend` 置 1 约 2 秒再置 0，模拟一次重插让输入路径恢复；45 秒冷却。
- **WebUI 配置页**：在 KernelSU Manager 的模块页中打开，可修改暂停/恢复电量、关闭上限、开关旁路、查看实时状态与电流/功率。
- **电流/电压/功率展示**：“电流与功率”卡按“电流、电压、功率”顺序显示；电池侧使用系统合并值
  `battery/current_now`（正=充电、负=放电），输入侧只显示在线源（USB/无线）；电压与功率使用相同的次要样式，
  电压为对应测点实测值，功率按电流 × 电压估算并标注未扣转换损耗。
- **刷新时间**：原始状态顶部显示设备端 `UPDATED_AT`（每 5 秒自动刷新），不再像固定值。
- 只写 Moto 的 `/sys/class/power_supply/battery/device/force_charging_disable`，不依赖 ACC，
  不写 `wireless_boost_en`。

## 不做什么

- **不修改** `qpnp_adaptive_charge` 的 `upper_limit` / `lower_limit`，也不修改系统设置。
- 正常情况下不写 `force_charging_enable`、`force_charger_suspend`、`wireless_boost_en`、`tx_mode`；
  仅在检测到停充后输入异常时临时用 `force_charger_suspend` 1→0 做输入重协商（2 秒后恢复 0）。
- 不写 SELinux 规则，不依赖 ACC，不需要刷内核。

## 安装

1. 从本仓库的 Releases 页面下载 `arcfox-charge-v0.3.1.zip`；也可以执行
   `python3 scripts/build-module.py` 自行生成（产物在 `dist/`）。
2. KernelSU Manager → 模块 → 安装，然后**重启**（WebUI 与 `service.sh` 需要重启后生效）。
3. 安装后默认 `PAUSE_CAPACITY=off`、`RESUME_CAPACITY=off`、`BYPASS=0`，不会自动改变充电行为。
   重启后打开模块页的 WebUI，填入想要的上限（例如暂停 80 / 恢复 78）并应用。

如果不重启就先用 CLI，可用完整路径启动守护进程：

```sh
su -c '/data/adb/modules/arcfox-charge/bin/arcfox-charge daemon start'
```

## WebUI

KernelSU Manager → 模块 → ArcFox 充电控制 → 打开 WebUI。

页面功能：

- 显示电量、充电状态、USB/无线在线、电池温度、当前决策、停充记录。
- “电流与功率”卡：电池侧（系统合并值）和输入侧（仅在线源）的电流、估算功率及充电/放电/静置方向；
- “原始状态”顶部显示刷新时间（设备时间，每 5 秒自动刷新）。
- 两个可编辑输入框：暂停充电电量（30–100）与恢复充电电量（15–暂停值-1）。
- 预设按钮 60/70/80/85/90/100（只是快捷填入，仍可手工修改）。
- “应用上限”“关闭上限”按钮。
- “旁路供电”开关；开启后无视上限始终停充。
- 操作结果提示显示在对应卡片内（充电上限 / 旁路供电），不再出现在“原始状态”卡。
- “旁路低电保护阈值”输入框和“保存阈值”按钮，默认 20%。
- 操作进行中按钮会禁用、按压有样式变化、对应卡片内立即显示“正在应用…”；页面每 5 秒刷新不再吞掉点击。
- 警告区会提示守护进程、`force_charging_enable/suspend` 以及 Moto 原生 `upper_limit` 的异常状态。

WebUI 通过 KernelSU 的 `ksu.exec` 以 root 执行固定命令，页面参数为数字，不接受任意命令输入；
不引用外部网络资源。若浏览器直接打开 HTML，`ksu` 接口不可用，请从 KernelSU Manager 进入。

## CLI

需要 root，所有命令都用 `su -c`：

```sh
su -c arcfox-charge status                 # 查看中文状态说明
su -c arcfox-charge state                  # 输出 key=value（WebUI 使用）
su -c arcfox-charge set 80                 # 暂停 80%，恢复默认 78%
su -c arcfox-charge set 80 76              # 暂停 80%，恢复 76%
su -c arcfox-charge set off                # 关闭上限（只清本模块停充投票）
su -c arcfox-charge bypass on              # 旁路：停充、保留外部供电
su -c arcfox-charge bypass off             # 按 PAUSE/RESUME 控制
su -c arcfox-charge bypass-min 20          # 旁路低电保护阈值（5-50%）
su -c arcfox-charge apply                  # 立即应用当前配置
su -c arcfox-charge log 50                 # 最近 50 行守护日志
su -c arcfox-charge daemon status          # 守护进程状态
su -c arcfox-charge daemon restart         # 重启守护进程
```

如果 `arcfox-charge` 不在 PATH（本次 KernelSU 32525 实测 `/system/bin` 覆盖层没有生效），把命令换成
`/data/adb/modules/arcfox-charge/bin/arcfox-charge`，或在其前面加 `sh `。WebUI 使用的就是完整路径。

KernelSU 的模块“动作”按钮（`action.sh`）会**切换旁路模式**并打印状态。

## 配置与行为

配置文件：`/data/adb/arcfox-charge/config`

```ini
PAUSE_CAPACITY=80
RESUME_CAPACITY=78
BYPASS=0
BYPASS_MIN=20
```

- `PAUSE_CAPACITY`：`off` 或 `30`–`100`（达到即停充）。
- `RESUME_CAPACITY`：`off` 或 `15`–`99`，**必须小于 `PAUSE_CAPACITY`**。
- 只给 `set` 一个数值时，恢复值自动取 `暂停值 - 2`。
- 判定逻辑（借鉴 ACC）：`capacity >= PAUSE_CAPACITY` 时停充；停充后一直保持到
  `capacity <= RESUME_CAPACITY` 才恢复。介于两者之间保持上次状态。
- 如果设置上限时电量已经高于暂停值：模块会立即停充并保持当前电量，**不会主动放电到上限**。
  想重新充电，需要拔电使用到恢复值以下再插电。
- 守护进程每 5 秒读取一次 `capacity`；若记录为“已停充”但电量仍上升（例如停充投票被外部清除），
  会重新写入停充投票。
- `force_charging_disable` 是只写节点；状态以模块记录和 `status`/WebUI 的 `FORCE_APPLIED`、
  `dmesg` 中 `CDIS` 为准。
- 重启后内核停充投票清零，`service.sh` 会启动守护进程并按当前配置重新应用；`PAUSE/RESUME/BYPASS`
  保存在数据目录中。
- 兼容 v0.1 的 `LIMIT` 配置键：读到 `LIMIT=80` 会按 `PAUSE_CAPACITY=80 / RESUME_CAPACITY=78` 处理。
- `BYPASS_MIN`：`5`–`50`，默认 `20`。仅 `BYPASS=1` 时生效：`capacity <= BYPASS_MIN` 时临时允许充电，
  `capacity >= BYPASS_MIN + 2` 后恢复旁路；`state` 中 `BYPASS_MIN_ACTIVE=1` 表示正在低电保护放宽。

## 与 Moto 自带“过充保护”的关系

本模块 **不修改** Moto 原生 `upper_limit`。系统设置里的“过充保护”/“自适应充电”仍可能设置
`upper_limit`。`status` 与 WebUI 会显示 `UPPER_LIMIT/LOWER_LIMIT` 并给出警告。

若 `upper_limit` 非 `-1` 且当前电量高于它，Moto 的原生自动模式可能暂停外部输入（`CSUS=1`）并放电到
该上限。长时间旁路且希望始终保持外部供电时，请留意这个值；必要时在系统设置里关闭“过充保护”，
或把本模块的暂停值设为其值或更低。

## 验证情况（2026-12-26 ~ 2026-12-27）

- **USB，电量 100%**：`force_charging_disable=1` 时两路充电驱动 `CDIS=1, CSUS=0`，
  `usb/online=1`，电池电流约 `-1 mA`；4 线程 CPU 负载下电池约 `-9 mA`，USB 输入电流从
  `75 mA` 升到 `362 mA`；写 `0` 后恢复充电（约 `+890 mA`）。
- **无线，电量 100%**：手机在无线充电板上，`wireless/online=1`。
  模块关闭（`force=0`）时状态 `Charging`，电池电流 `+122`/`+171 mA`，`CDIS=0`；
  设上限 80（`force=1`）后状态 `Not charging`，电池电流约 `-1~-4 mA`，`CDIS=1, CSUS=0`。
  4 线程 CPU 负载下停充状态电池电流约 `-422 mA`、无线电流约 `822 mA`：15W 无线输入不足以完全覆盖
  4 线程负载，电池会补充；这是输入功率限制，不是停充开关失效。短时（约 40 秒）电池温度 `15–16°C`。
- **注意**：以上都是 100% 满电附近的测试；**从较低电量充到暂停值再停充的完整过程、长时间无线旁路发热、
  低电量恢复阈值** 仍待验证。
- 模块 v0.2.0 已安装并重启验证：`service.sh` 启动守护进程，WebUI 可读取状态并切换旁路；
  v0.2.1 已热更新到真机 active 模块：`state` 的 `UPDATED_AT`/电压/输入电流字段已实测，WebUI 新卡与刷新时间
  已写入（已打开的页面需关闭重开加载）。
- 2026-12-27 在 96% 强制旁路 + 无线与 66% 强制旁路 + 无线下确认稳态；66% 充电中切换旁路复现过输入电流掉 0。
  v0.3.1 的自动输入重协商已在 66% 无线场景验证，充电中切旁路后 +6s 触发、+8s 恢复输入，最终电池静置。
  低电保护逻辑通过主机 fake sysfs 测试，真机未实际放到 20% 验证。
- 当前测试机 KernelSU 32525 的 `/system/bin` 覆盖层没有出现 `/system/bin/arcfox-charge`，CLI 请用完整路径
  （WebUI 使用完整路径，不受影响）。

## 输入路径过渡与自动重协商

2026-12-27 在 66%、无线充电板上的受控测试发现：正常充电时（`bypass off`）电池约 `+1.3~1.5 A`，
无线输入约 `780 mA / 8.94 V`；充电中切 `BYPASS=1` 后，`force=1`、`CDIS=1/CSUS=0`，但
`wireless/online=1` 而 `wireless/current_now=0`，电池持续放电（约 `-80~-430 mA`）。
`daemon.log` 期间没有反复重写 `force_charging_disable`，因此不是模块轮询，而是 Moto/QTI 充电链路
在带载切换 `CHG_DISABLE` 时的输入路径过渡。

v0.3.1 已加入自动检测：停充状态（PAUSE 或 BYPASS）、输入源在线、输入电流合计 <20mA、电池放电 >=50mA 时，
daemon 在 5 秒轮询中检测到后用 `force_charger_suspend` 1→0 模拟一次重插（2 秒后恢复），45 秒内不重复触发。
实测：切旁路后 +2s 输入掉 0、电池 -177mA，daemon 在 +6s 触发重协商，+8s 输入恢复到 72mA，
+10s 电池电流约 +6mA；之后 65%、`Not charging`、无线输入 100mA、电池 0mA，配置恢复为 PAUSE 60/58、BYPASS=1。
重协商过程中可能出现短暂 `FORCE_SUSPEND=1`，页面警告和 `state` 会如实显示；当前仍建议插电前先开启旁路，
避免最初的 2~8 秒输入缺口。

## 限制

- 目前是 CLI + KernelSU WebUI，没有常驻通知/Quick Settings Tile。
- 没有加入震动反馈：当前 KernelSU Manager 未申请 `android.permission.VIBRATE`，WebView 的
  `navigator.vibrate(5)` 会被系统忽略；用 root `cmd vibrator_manager` 虽然可用，但每次点击多一次 root shell
  （实测命令本身约 70 ms 起），会加重延迟，因此采用按钮禁用/按压和文字状态作为视觉反馈。
- 若其他工具（包括旧 ACC）也写同一个 `force_charging_disable` 节点，可能互相覆盖；请先卸载/停用 ACC。
- `force_charging_enable=1` 会覆盖本模块的停充投票；`force_charger_suspend=1` 会切断输入；`status`/WebUI 会警告。
- 手机完全关机充电、或 KernelSU/模块未加载时，模块不参与控制。
- 不适用于其它机型。

## 卸载

KernelSU 卸载模块时会执行 `uninstall.sh`：停止守护进程、写
`force_charging_disable=0`、删除 `/data/adb/arcfox-charge`。不会修改
`upper_limit`/`lower_limit`。

## 仓库结构

- 根目录：KernelSU 模块文件（`module.prop`、`service.sh`、`bin/`、`webroot/` 等），可直接被 KernelSU 安装。
- `scripts/`：构建脚本与主机 fake sysfs 测试。
- `docs/`：接口、内核源码分析、真机实测与设备改动记录，以及测试截图。

`dist/` 是构建产物目录，已被 `.gitignore` 忽略；请把 zip 作为 GitHub Release 资产上传。

## 构建与测试

```sh
python3 scripts/build-module.py   # 生成 dist/arcfox-charge-v0.3.1.zip
sh scripts/test-module.sh         # 主机上 fake sysfs 逻辑测试 + WebUI JS 语法检查
```

构建脚本只打包模块自身文件，不会把 `docs/`、`scripts/`、`.git/` 放进安装包。

## 参考与致谢

- 技术报告（充电栈、接口语义、内核源码分析、真机验证与设备改动记录）：
  [docs/charging-control-feasibility.md](docs/charging-control-feasibility.md)
- 设备控制节点源码：Moto `mmi_charger` 的 `force_charging_disable`（voter `MMI_USER`）
- ACC 的 pause/resume 逻辑：[VR-25/acc](https://github.com/VR-25/acc) 的 `pause_capacity` / `resume_capacity`
- Razr 50 Ultra 用户使用 ACC 的踩坑记录：
  [VR-25/acc issue #266](https://github.com/VR-25/acc/issues/266)
- LineageOS 在 Moto 设备上采用 `force_charging_disable` 的提交：
  [android_device_motorola_sm8550-common 67af23e](https://github.com/LineageOS/android_device_motorola_sm8550-common/commit/67af23e86bc303c0d1e9f34541a5def3035c947b)
- arcfox 内核源码发布记录：
  [MotorolaMobilityLLC/kernel-msm #646](https://github.com/MotorolaMobilityLLC/kernel-msm/issues/646)、
  [#639](https://github.com/MotorolaMobilityLLC/kernel-msm/issues/639)

## 许可证

本仓库以 GPL-3.0-only 发布，完整的许可证文本见 [LICENSE](LICENSE)。
`pause_capacity` / `resume_capacity` 的配置语义与命名参考了
[VR-25/acc](https://github.com/VR-25/acc)（GPL-3.0）；`force_charging_disable` 的接口行为参考了
Moto 内核源码与 LineageOS 的实现。
