# arcfox-charge — Razr 50 Ultra 充电上限、旁路、温度保护与维护性充满模块

适用于 Motorola Razr 50 Ultra（`arcfox` / XT2451-4，Android 15，KernelSU）。

![ArcFox 充电控制 WebUI 界面截图](docs/screenshots/Stitch_20261228_webui_v0.5.0.png)

*左：状态与电流/功率；中：充电上限、旁路与温度保护；右：温度保护收尾、维护性充满与原始状态。*

## 功能

- **充电上限**：设置“暂停电量”和“恢复电量”（借鉴 ACC 的 `pause_capacity` / `resume_capacity`）。
  电量达到暂停值即停充；停充后保持到电量降到恢复值才重新充电。
- **旁路供电**：`BYPASS=1` 时无视上限，插电时始终停充、只使用外部供电。
- **旁路低电保护**：默认 `BYPASS_MIN=20`。旁路开启时电量降到阈值以下临时允许充电，充到阈值 +2% 后恢复旁路，
  避免拔电后自然放电到关机、插电也不充。
- **温度保护（默认关闭）**：在 WebUI 或 CLI 手动启用。默认电池温度达到 40°C 停充、降到 35°C 恢复；
  连续 2 次采样确认后停充，停充至少 60 秒，且连续 2 次采样降到恢复温度后才解除。温度保护优先于
  PAUSE/BYPASS 规则，只复用同一个 `force_charging_disable` 停充投票，不修改原厂热管理。
- **维护性充满（自动校准，默认开启）**：默认每 30 天（`CALIBRATE_DAYS=30`）未到 100% 时，下次插电临时忽略
  PAUSE 上限充到 100% 并保持约 20 分钟（或拔电）后恢复原上限；旁路期间不执行；不修改 `upper_limit`。
  普通充电到 100% 也会刷新计时。
- **停充后自动输入重协商**：停充状态下，输入在线且电池放电 `>=50mA`，若输入电流 `<20mA`（立即）或
  `<200mA` 且约 30 秒内累计 2 次采样满足，则执行 `force_charger_suspend` 1→0 约 2 秒（45 秒冷却）。
  同一次动作还会把 `wls_input_current_limit` 临时下调一档，约 15 秒后恢复原值（档位覆盖见“停充后低功率驻留”）。
  低功率状态每个停充周期最多尝试 1 次；重协商后约 90 秒内仍无恢复才记录“请重新放置充电器”告警。
  输入离线后重新上线（例如重新放置充电器）会重置本停充周期的重协商次数，重新上线后自动再尝试一次。
- **WebUI 配置页**：在 KernelSU Manager 的模块页中打开，可修改暂停/恢复电量、关闭上限、开关旁路、
  配置并启用/关闭温度保护与维护性充满、查看实时状态与电流/功率。
- **热更新**：更新已激活的模块且 `system/` 未变化时，安装脚本会立即同步新文件并重启守护进程；
  旧版 KernelSU 不支持官方热安装时，安装器退出后会自动清除 `update` 标记和 `modules_update` 副本，
  Manager 刷新后恢复 WebUI/动作入口。WebUI 重新打开即可使用新版；从 v0.5.6 起，已打开的页面检测到
  模块版本变化会自动刷新（从旧版本升级到 v0.5.6 时需重新打开一次）。首次安装或 `system/` 有变化仍需重启。
- **电流/电压/功率展示**：“电流与功率”卡按“电流、电压、功率”顺序显示；电池侧使用系统合并值
  `battery/current_now`（正=充电、负=放电），输入侧只显示在线源（USB/无线）；电压与功率使用相同的次要样式，
  电压为对应测点实测值，功率按电流 × 电压估算并标注未扣转换损耗。
- **刷新时间**：原始状态顶部显示设备端 `UPDATED_AT`（每 5 秒自动刷新）。
- 只写 Moto 的 `/sys/class/power_supply/battery/device/force_charging_disable`，不依赖 ACC，
  不写 `wireless_boost_en`。

## 不做什么

- **不修改** `qpnp_adaptive_charge` 的 `upper_limit` / `lower_limit`，也不修改系统设置。
- **不修改** Moto 原生热管理与 thermal-engine 配置；温度保护只是额外的用户态停充层，不会让原厂限流/停充失效。
- 正常情况下不写 `force_charging_enable`、`force_charger_suspend`、`wireless_boost_en`、`tx_mode`；
  仅在停充后输入异常时临时写 `force_charger_suspend`（2 秒恢复）和 `wls_input_current_limit`（约 15 秒恢复）。
- **不主动放电**：维护性充满完成后若仍插着电，恢复上限后会由外部供电保持在 100% 直到拔电；
  不会像 Moto 原生 `upper_limit` 那样切断外部输入来放电。
- **旁路期间不执行维护性充满**：旁路开启时保持插电始终停充、只使用外部供电。
- 不写 SELinux 规则，不依赖 ACC，不需要刷内核。

## 安装

1. 从本仓库 Releases 页面下载最新的 `arcfox-charge-v<version>.zip`（版本号见 `module.prop`），或执行
   `python3 scripts/build-module.py` 自行生成（产物在 `dist/`）。
2. KernelSU Manager → 模块 → 安装。**首次安装需要重启**（`system/` 覆盖层与 `service.sh` 在开机时生效）；
   后续更新时若 `system/` 未变化，安装脚本会热更新模块文件并自动重启守护进程，WebUI 重新打开即可
   （支持官方热安装的 KernelSU 会走官方接口；不支持时由模块自行同步、重启守护进程并清除待更新标记，
   Manager 刷新后即可恢复入口）。`system/` 有变化时仍需重启。
3. 安装后默认 `PAUSE_CAPACITY=off`、`RESUME_CAPACITY=off`、`BYPASS=0`、`TEMP_PROTECT=0`、
   `CALIBRATE_DAYS=30`，不会自动改变充电行为；关闭上限时维护性充满没有实际影响。
   打开模块页的 WebUI，填入想要的上限（例如暂停 80 / 恢复 78）并应用。

如果不重启就先用 CLI，可用完整路径启动守护进程：

```sh
su -c '/data/adb/modules/arcfox-charge/bin/arcfox-charge daemon start'
```

## WebUI

KernelSU Manager → 模块 → ArcFox 充电控制 → 打开 WebUI。

页面功能：

- 显示电量、充电状态、USB/无线在线、电池温度、当前决策及原因、停充记录。
- “电流与功率”卡：电池侧（系统合并值）和输入侧（仅在线源）的电流、估算功率及充电/放电/静置方向；
- “原始状态”顶部显示刷新时间（设备时间，每 5 秒自动刷新）；检测到模块版本变化时页面会自动重新加载。
- 两个可编辑输入框：暂停充电电量（30–100）与恢复充电电量（15–暂停值-1）。
- 预设按钮 60/70/80/85/90/100（只是快捷填入，仍可手工修改）。
- “应用上限”“关闭上限”按钮。
- “旁路供电”开关；开启后无视上限始终停充。
- 操作结果提示显示在对应卡片内（充电上限 / 旁路供电）。
- “旁路低电保护阈值”输入框和“保存阈值”按钮，默认 20%。
- “温度保护”卡：启用/关闭开关、停充温度（35–55°C）、恢复温度（30–54°C，需比停充温度低至少 2°C）和“保存温度保护”按钮；
  默认关闭、默认阈值 40°C / 35°C；启用后触发时页面和警告区会显示温度保护状态。
- “维护性充满”卡：启用/关闭开关、间隔天数（1–365，默认 30）和“保存维护性充满”按钮；
  显示每 N 天、上次到 100% 约几天前以及未到期/已到期/进行中/旁路暂不执行/无上限等状态。
  若维护性充满已到期但 `UPPER_LIMIT` 为 1–99，页面会提示可能被原厂上限截断。

- 操作进行中按钮会禁用、按压有样式变化、对应卡片内立即显示“正在应用…”。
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
su -c arcfox-charge temp on                # 启用温度保护（使用当前阈值）
su -c arcfox-charge temp off               # 关闭温度保护
su -c arcfox-charge temp on 40 35          # 启用并设置 40°C 停充 / 35°C 恢复
su -c arcfox-charge temp on 44             # 只给停充温度，恢复温度默认低 5°C（39°C）
su -c arcfox-charge calibrate on           # 启用维护性充满（沿用当前周期，默认 30 天）
su -c arcfox-charge calibrate on 45        # 每 45 天未到 100% 自动充满一次
su -c arcfox-charge calibrate off          # 关闭维护性充满（自动校准）
su -c arcfox-charge apply                  # 立即应用当前配置
su -c arcfox-charge log 50                 # 最近 50 行守护日志
su -c arcfox-charge daemon status          # 守护进程状态
su -c arcfox-charge daemon restart         # 重启守护进程
```

如果 `arcfox-charge` 不在 PATH，把命令换成 `/data/adb/modules/arcfox-charge/bin/arcfox-charge`，
或在其前面加 `sh `。WebUI 使用的就是完整路径。

KernelSU 的模块“动作”按钮（`action.sh`）会**切换旁路模式**并打印状态。

## 配置与行为

配置文件：`/data/adb/arcfox-charge/config`

```ini
PAUSE_CAPACITY=80
RESUME_CAPACITY=78
BYPASS=0
BYPASS_MIN=20
TEMP_PROTECT=0
TEMP_STOP=40
TEMP_RESUME=35
CALIBRATE_DAYS=30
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
- 旧配置中的 `LIMIT` 键仍会被读取，映射为 `PAUSE_CAPACITY` / `RESUME_CAPACITY`。
- `BYPASS_MIN`：`5`–`50`，默认 `20`。仅 `BYPASS=1` 时生效：`capacity <= BYPASS_MIN` 时临时允许充电，
  `capacity >= BYPASS_MIN + 2` 后恢复旁路；`state` 中 `BYPASS_MIN_ACTIVE=1` 表示正在低电保护放宽。
- `TEMP_PROTECT`：`0` / `1`，默认 `0`（关闭，需手动启用）。
- `TEMP_STOP`：`35`–`55`（°C），默认 `40`，连续 2 次采样达到即停充。
- `TEMP_RESUME`：`30`–`54`（°C），默认 `35`，必须比 `TEMP_STOP` 低至少 `2`°C；连续 2 次采样降到该值，
  且停充已经持续至少 60 秒，才解除温度停充。
- 温度保护的状态（锁存、连续采样计数、停充开始时间）保存在数据目录的 `temp_state`，重启时由 `service.sh` 清除并重新采样。
- 温度保护优先于电量/旁路规则：因高温停充时，即使电量低于 PAUSE 或处于旁路低电保护，也保持停充；
  降温解除后仍需满足原来的电量/旁路规则才会恢复充电。
- 若读取不到 `battery/temp`（文件缺失、非数字或超出 -50.0–200.0°C）：未触发时不会新增停充；已经因高温触发停充时保持锁定。
  `state` 中 `TEMP_PROTECT_ACTIVE=1` 表示当前因高温停充；`DECISION_REASON=temp|capacity|bypass|bypass_min|calibration|none` 表示当前决策原因。
- `CALIBRATE_DAYS`：`off` 或 `1`–`365`（默认 `30`）。距上次到 100% 超过该天数后，非旁路且设置了 PAUSE 上限时，
  维护性充满期间忽略上限（`capacity_force` 返回允许充电），到 100% 后保持约 20 分钟（`CAL_HOLD_SECONDS=1200`），
  收尾完成或拔电后记录 `LAST_FULL_TS` 并恢复上限规则。`state` 中相关字段为
  `CALIBRATE_DAYS`、`LAST_FULL_TS`、`LAST_FULL_AGE_DAYS`、`CALIBRATION_DUE`、`CALIBRATION_ACTIVE`、
  `CALIBRATION_HOLD`、`CALIBRATION_BLOCKED`；维护期间的 `DECISION_REASON=calibration`。
- 校准状态在 `/data/adb/arcfox-charge/calibration_state`（`LAST_FULL_TS`/`HOLD_SINCE`/`START_LOGGED`），
  首次运行时以当前时间为计时起点（状态显示为“上次到 100%（或开始计时）”），重启不会清零；
  普通充电到 100% 也会刷新计时（最多每小时写一次）。
- 维护性充满期间温度保护仍优先；`CALIBRATION_BLOCKED=1` 仅表示原厂 `upper_limit` 可能截断（1–99），
  模块不会修改它，需要拔插充电器或调整系统设置解除。

## 与 Moto 原生热保护的关系

- Moto thermal-engine 按皮肤温度分档：主充从 `28°C` 起降流；无线从 `32°C` 起按
  `1000/800/600/450/300/50mA` 降流（CLI 配置为 `1000/800/600/420/300/50mA`，TMO 为 `1000/800/600/400/200/100mA`）。
  驱动温区约 `45°C` 把主充降到 `814mA`、`60°C` 停充；`battery/temp` 单位为 `0.1°C`（例如 `290` = `29.0°C`）。
- 原厂热保护由驱动和 thermal-engine 独立执行，本模块不能关闭或修改。模块温度保护按 `battery/temp` 判断，
  默认 `40°C` 停充，比原厂 `45°C` 降流更早；两者测点不同，更宽松的模块阈值也不会绕过原厂保护。

## 与 Moto 自带“过充保护”的关系

本模块 **不修改** Moto 原生 `upper_limit`。系统设置里的“过充保护”/“自适应充电”仍可能设置
`upper_limit`。`status` 与 WebUI 会显示 `UPPER_LIMIT/LOWER_LIMIT` 并给出警告。

若 `upper_limit` 非 `-1` 且当前电量高于它，Moto 的原生自动模式可能暂停外部输入（`CSUS=1`）并放电到
该上限。长时间旁路且希望始终保持外部供电时，请留意这个值；必要时在系统设置里关闭“过充保护”，
或把本模块的暂停值设为其值或更低。

维护性充满到期时，若 `upper_limit` 为 1–99（例如原厂过充保护设为 80），模块无法在不写 `upper_limit` 的前提下
充到 100%，此时只会设置 `CALIBRATION_BLOCKED=1` 并在 `status`/WebUI 提示，待充满状态保留；按 Moto 的说明
拔插一次充电器通常会解除原厂限制。模块**不会**修改 `upper_limit`。

## 已知行为与说明

- **单次电流读数有噪声**：`battery/current_now` 来自主电池（不含 `flip_battery`），单次采样会抖动；WebUI 的瞬时功率和“充电/放电/静置”标签可能跳动，不代表反复停充；PAUSE/BYPASS/温度决策不使用该读数。
- **停充后低功率驻留**：无线输入有时停在约 `72mA`，由电池补差导致持续抖动。停充后自动重协商会临时下调 `wls_input_current_limit` 一档，约 15 秒后恢复：`1000→800`、`800→600`、`600→450`、`450/420→300`、`400→200`、`300→50`、`200→100`、`100→50`；最低档 `50` 或未知值跳过。恢复后输入随负载变化、电池约 `0mA`。真机验证 `1000→800` 与 `800→600`，其余档位由主机测试覆盖；单次停充可能需要 1–2 次重协商（67% 一次，69% 两次）。

## 限制

- 提供 CLI + KernelSU WebUI，没有常驻通知/Quick Settings Tile。
- 若其他工具（包括旧 ACC）也写同一个 `force_charging_disable` 节点，可能互相覆盖；请先卸载/停用 ACC。
- `force_charging_enable=1` 会覆盖本模块的停充投票；`force_charger_suspend=1` 会切断输入；`status`/WebUI 会警告。
- 手机完全关机充电、或 KernelSU/模块未加载时，模块不参与控制。
- 温度保护只按 `battery/temp` 的电池温度做“停充/允许充”两档控制，不做渐进降流，也不读取皮肤或充电芯片温度；
  默认关闭，启用后仍依赖守护进程每 5 秒轮询。
- 维护性充满只做“上锚点”（到 100%），不做满放；收尾时间固定为到达 100% 后约 20 分钟，不读取充电电流判断
  真实截止；完成后仍插着电不会主动放电回上限，电量会停在 100% 直到拔电。
- **停充后低功率恢复的限制**：依赖 Moto `wls_input_current_limit`；最低档 `50`、节点缺失或异常值跳过，退回 90 秒告警/重新放置；恢复期间或节点不可用时仍可能短暂抖动。
- 当前仅在 Razr 50 Ultra（arcfox）上验证；其他同类 Moto 机型如果具备相同的 `force_charging_disable` 等接口，可自行测试，但兼容性未经验证（建议先只读确认节点存在，再决定是否启用）。

## 卸载

KernelSU 卸载模块时会执行 `uninstall.sh`：停止守护进程、写
`force_charging_disable=0`、删除 `/data/adb/arcfox-charge`。不会修改
`upper_limit`/`lower_limit`。

## 构建与测试

```sh
python3 scripts/build-module.py   # 生成 dist/arcfox-charge-v<version>.zip（版本取自 module.prop）
sh scripts/test-module.sh         # 主机上 fake sysfs 逻辑测试 + WebUI JS 语法检查
```

## 参考

- 真机可行性报告：`docs/charging-control-feasibility.md`
- 设备控制节点源码：`mmi_charger` 的 `force_charging_disable`（voter `MMI_USER`）
- ACC 的 pause/resume 逻辑：ACC `pause_capacity` / `resume_capacity`
- arcfox 充电设备树（`mmi,mmi-temp-zones`、`mmi,thermal-mitigation`）：
  <https://github.com/MotorolaMobilityLLC/kernel-devicetree/blob/MMI-W1UXS36H.72-45-4-1/qcom/cliffs-arcfox-charger-overlay.dtsi>
