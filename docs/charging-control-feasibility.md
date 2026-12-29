# Razr 50 Ultra (arcfox) 充电上限与旁路供电可行性分析

- 日期：2026-12-26
- 设备：Motorola Razr 50 Ultra，`ro.product.device=arcfox`，型号 XT2451-4
- 系统：Android 15，构建 `V2UX35.47-68-22`，内核 `6.1.128-android14-11`（2025-07-08），KernelSU（adb root 可用）
- 供电结构：双电池（`main_battery` + `flip_battery`），`battery`/`mmi_battery` 为合并后的逻辑电池
- 结论：**可行。设备本身就有可用的“停充但保留外部供电”和“原生充电上限”接口；已在真机上验证，并已全部恢复原值。**

## 1. 结论摘要

1. **直通供电（停充、只走外部电源）可用**：向
   `/sys/class/power_supply/battery/device/force_charging_disable` 写 `1` 后，两块电池对应的充电驱动同时进入
   `CDIS=1, CSUS=0`（停充、不切断输入）；`usb/online` 保持 `1`，电池电流降到约 `-1 mA`。在 4 线程 CPU 负载下，
   USB 输入电流从 `75 mA` 升到 `362 mA`，电池电流只有 `-9 mA`，说明系统负载由 USB 供电、电池不参与充电。写 `0` 后恢复充电。
2. **原生充电上限可用**：`/sys/module/qpnp_adaptive_charge/parameters/upper_limit` 是 Moto 系统“自适应充电”使用的内核接口
   （`lower_limit=-1` 时是自动模式）。在电量为 100% 时写 `upper_limit=100`，内核立即进入 `blocking=1`、
   `CDIS=1, CSUS=0`，并保持外部输入；健康 HAL 的 `mChargingDisabled` 变为 `true`。17 秒内没有被 MotoActions 覆盖；
   写回 `-1` 后恢复充电。
3. **ACC 的根因不是“双电池电流只有一半”这么简单**：
   - 用户 issue 中实际使用的开关 `wireless_boost_en 0 1` 不是充电禁止开关。它对应的 `WLS_BOOST_EN` 是无线充电器固件的
     升压/boost 属性，ACC 在“暂停充电”时反而把它写成 `1`。这与 issue 里“暂停后机身严重发热、又自动恢复充电”的现象吻合。
   - ACC 当前 master 的默认开关列表 `install/ctrl-files.sh` 里**没有** `force_charging_disable`，也没有 Moto 的
     `qpnp_adaptive_charge` 参数。也就是说，真正可用的开关没有被 ACC 自动发现。
   - 双电池合并后的 `battery/status`、`battery/current_now` 确实存在异常（见 §3），会给 ACC 的轮询判断增加噪声，
     但这不是唯一问题。
4. **推荐方案**：不要继续用 `wireless_boost_en`。做一个小 KernelSU 模块，用已验证的 `force_charging_disable`
   实现“立即旁路”，并用“电池 `capacity` + `force_charging_disable` 轮询”实现充电上限（不依赖 ACC 的
   `status`/`current_now` 判断，也不修改 `qpnp_adaptive_charge` 的 `upper_limit`）。阈值借鉴 ACC 的
   `pause_capacity` / `resume_capacity`（暂停/恢复电量），并提供 WebUI 配置页，便于随时修改而不是写死 80%。
   这样可避免 Moto 原生自动模式在电量高于上限时切断输入、放电到上限的副作用，也不会与 MotoActions 争夺
   `upper_limit`。ACC 可以改开关后应急使用，但只写节点和双电池状态的问题仍需处理。模块实现细节见 §5.1。

## 2. 设备上的充电栈

真机加载的模块与节点：

```text
/sys/class/power_supply/
├── battery       <- qcom,battery_charger（qti_battery_charger.ko，合并电池）
├── usb           <- 同上
├── wireless      <- 同上（CPS4041 无线充电）
├── main_battery  <- mmi,qti-glink-charger（qti_glink_charger.ko）
├── mmi_battery   <- mmi,charger（mmi_charger.ko，策略/投票中心）
├── charger       <- sc760x_balance（sc760x_charger_mmi.ko，副电池/平衡）
└── flip_battery  <- cw2217b（电量计）

已加载：mmi_charger、qti_glink_charger、qpnp_adaptive_charge、sc760x_charger_mmi、
        qti_battery_charger、qti_battery_debug、health_monitor、charger-ulog-glink
```

`mmi_charger` 是统一策略驱动，`dmesg` 中会周期性打印每个充电驱动的约束：

```text
mmi_charger: mmi_configure_charger: [C:sc7603]: FV=4530, FCC=1018, CDIS=0, CSUS=0, ...
mmi_charger: mmi_configure_charger: [C:qti_glink_charger]: FV=4540, FCC=5000, CDIS=0, CSUS=0, ...
```

其中 `CDIS` 表示 `charging_disable`（停充），`CSUS` 表示 `charger_suspend`（挂起/切断充电输入）。
**“只走外部供电”要的是 `CDIS=1, CSUS=0`；`CSUS=1` 会把输入切掉，系统改为电池供电。**

### 2.1 关键接口

| 接口 | 权限/读法 | 作用 | 真机验证 |
|---|---|---|---|
| `/sys/class/power_supply/battery/device/force_charging_disable` | `0200`，只能写，读会 EACCES | 写 `1` 给 `MMI_USER` 投“停充”票，写 `0` 清除；内部调用 `mmi_vote_charging_disable()` | ✅ 已验证：`CDIS=1,CSUS=0`，USB 仍在线，电池电流≈0，负载时也≈0 |
| `/sys/module/qpnp_adaptive_charge/parameters/upper_limit` | `0644 system:system`；root 可写 | Moto 原生上限：自动模式用 `-1` 关闭，`1..100` 设置上限 | ✅ 已验证：等于当前电量时停充、保留输入 |
| `/sys/module/qpnp_adaptive_charge/parameters/lower_limit` | 同上 | 设为 `-1` 为自动模式；设为其它值进入手动模式（只会 suspend 输入，**不会旁路**） | 保持 `-1` 未动 |
| `/sys/module/qpnp_adaptive_charge/parameters/blocking` | `0444` 只读 | 自适应模块是否正在停充且外部电源在线 | ✅ 停充时 `1`，恢复后 `0` |
| `/sys/class/power_supply/battery/device/force_charger_suspend` | `0644` | 写 `1` 会 suspend 输入（`CSUS=1`），设备改由电池供电 | 未写入；不是所需效果 |
| `/sys/class/power_supply/battery/device/force_charging_enable` | `0664` | 写 `1` 会覆盖所有停充投票，强制允许充电 | 保持 `0` |
| `/sys/class/power_supply/battery/device/force_demo_mode` | `0644` | 演示模式；写 35..80 会走 `demo_chrg_suspend`（挂起输入） | 未写入；保持 `0` |
| `/sys/class/qcom-battery/charge_control_en` + `battery/charge_control_end_threshold` | root 可写 | Qualcomm ADSP 的充电控制（阈值 55..100） | 未测试；见 §6 |
| `/sys/class/qcom-battery/wireless_boost_en` | root 可写 | `WLS_BOOST_EN`，发给无线充电器固件；**不是充电禁止开关** | 保持 `0`；不推荐使用 |
| `/sys/class/power_supply/battery/device/tx_mode` | root 可写 | arcfox 的反向无线充电开关（power share）；arcfox 移植记录里说明 stock 的 HAL 就是写这个节点 | 未写入；保持 `0` |

接口语义的主源码：

- `mmi_charger.c`：`force_charging_disable_store()` 调 `mmi_vote_charging_disable("MMI_USER", ...)`
  （`drivers/power/mmi_charger/mmi_charger.c#L945-L973`）；`mmi_configure_charger()` 中，`config->charging_disable`
  会下发给每个注册的充电驱动（`#L1884-L1915`）。该属性在 `chip->batt_psy->dev.parent` 上创建，所以路径是
  `battery/device/force_charging_disable`。
- `qpnp_adaptive_charge.c`：`update()` 的自动模式逻辑（`#L146-L196`）：
  - `capacity > upper_limit`：`suspend_charging(true)` + `stop_charging(true)` → `CSUS=1, CDIS=1`（输入被切，电池放电）；
  - `capacity == upper_limit`：`suspend_charging(false)` + `stop_charging(true)` → `CSUS=0, CDIS=1`（**外部供电 + 不充电**）；
  - `capacity < upper_limit - 1`：两者都恢复。
  - `suspend_charging()` 使用 `mmi_vote_charger_suspend()`，`stop_charging()` 使用 `mmi_vote_charging_disable()`
    （`#L95-L144`）。
  - `set_upper_limit()` / `set_lower_limit()` 与 `module_param_cb` 定义见 `#L208-L257`、`#L325-L342`。
- `qti_glink_charger_core.c`：`config->charging_disable` 写 `OEM_PROP_CHG_DISABLE`，`config->charger_suspend`
  写 `OEM_PROP_CHG_SUSPEND`（`#L1030-L1046`）。
- Moto 健康服务二进制 `/vendor/bin/hw/motorola.hardware.health-service` 的字符串中直接包含
  `/sys/module/qpnp_adaptive_charge/parameters/upper_limit`、`lower_limit`、`blocking`，以及
  “Failed to set upper limit to (%d)”“Upper limit (%d) must be between %d and %d” 等错误信息；说明这不是隐藏后门，
  而是 Moto 系统自带的阈值/充电保护接口。`dumpsys battery` 里的
  `AdaptiveCharging: config package:com.motorola.actions, mUpperLimit:-1, mLowerLimit:-1, mChargingDisabled:false`
  就是该接口的上层视图。

## 3. 真机实测

测试时手机插着 USB 充电器，电量 100%，`force_charging_disable` 的基线状态由 `dmesg` 的 `CDIS=0` 确认
（该文件只写不可读）。测试脚本在设备上以 root 运行，包含超时看门狗，并在结束时恢复。

| 步骤 | `battery` 电量/状态/电流 | `usb/online`、USB 电流 | `mmi_charger` 配置 | 结论 |
|---|---|---|---|---|
| 基线（插电） | 100% / Charging / `+879 mA` | online=1，`512 mA` | `CDIS=0, CSUS=0` | 正常充电 |
| 写 `force_charging_disable=1` | 100% / Not charging / `-1 mA` | online=1，`75 mA` | 两驱动均 `CDIS=1, CSUS=0`；`charger_online=0` | 停充，保留外部输入 |
| 上述状态 + 4 线程 CPU 负载 10s | 100% / Not charging / `-9 mA` | online=1，`362 mA` | `CDIS=1, CSUS=0` | **系统负载由 USB 提供，电池几乎不放电** |
| 写 `force_charging_disable=0` | 100% / Charging / `+890 mA` | online=1，`537 mA` | `CDIS=0, CSUS=0` | 充电恢复 |
| 写 `upper_limit=100`（`lower_limit=-1`，自动模式） | 100% / Not charging / `-4 mA` | online=1，`56 mA` | `CDIS=1, CSUS=0`；`blocking=1` | 原生上限在“等于上限”时停充并保留输入 |
| 等待 17s 后再看 | 100% / Not charging / `-4 mA` | online=1，`122 mA` | 仍 `upper=100, lower=-1, blocking=1` | MotoActions/健康 HAL 没有在 17s 内覆盖 upper_limit |
| 写 `upper_limit=-1` | 100% / Charging / `+879 mA` | online=1，`522 mA` | `CDIS=0, CSUS=0`；`blocking=0` | 上限关闭，充电恢复 |
| 最终核验 | 100% / Charging / `+743 mA`（稍后） | online=1，`537 mA` | `upper=-1, lower=-1, blocking=0` | 已恢复 |

补充现象：

- 停充后 `charger/online`（sc7603，南芯充电芯片）会变成 `0`，但 `usb/online` 仍为 `1`，USB 输入电流仍在升高。
  验证时应当看 `usb/online`、`battery/current_now`、`dmesg` 中的 `CDIS/CSUS`，不能只看 `charger/online`。
- `dmesg` 中当 `CDIS=1` 时，`C:sc7603` 和 `C:qti_glink_charger` **两个**驱动都是 `CDIS=1, CSUS=0`，
  说明两块电池的充电路径都被停掉，同时输入没有被 suspend。
- 在 100% 电量、插电状态下，`battery/status` 会在 `Charging` 与 `Not charging` 间变化，`battery/current_now`
  与 `main_battery/current_now`、`flip_battery/current_now` 的数值也不满足简单相加（例如基线时
  `battery=879 mA`，`main=632 mA`、`flip=-249 mA`）。这是双电池合并逻辑的现状，不是测试导致的。

测试日志（设备内 `/data/local/tmp/moto_write_test.log`，主机副本 `/tmp/moto_write_test.log`）关键片段：

```text
===== BASELINE (charger connected) (21:04:02)
battery: cap=100 status=Charging cur=879000 ...
usb: online=1 cur=512000 icl=2220000
charger_online=1 adaptive: upper=-1 lower=-1 blocking=0
...
===== A1: fcd=1 (21:04:07)
battery: cap=100 status=Not charging cur=-1000 ...
usb: online=1 cur=75000 icl=2220000
... [C:sc7603]: ... CDIS=1, CSUS=0 ...
... [C:qti_glink_charger]: ... CDIS=1, CSUS=0 ...
===== A2: fcd=1 + CPU load (21:04:18)
battery: cap=100 status=Not charging cur=-9000 ...
usb: online=1 cur=362000 icl=2220000
...
===== B2: upper_limit=100 after 17s (framework override check) (21:04:46)
adaptive: upper=100 lower=-1 blocking=1
...
===== FINAL state (21:04:55)
battery: cap=100 status=Charging cur=978000 ...
adaptive: upper=-1 lower=-1 blocking=0
```

### 3.1 无线充电测试（2026-12-26，电量 100%）

手机放在无线充电板上（`wireless/online=1`、`usb/online=0`）。使用当时已安装但尚未重启的
`modules_update` 版本 CLI/守护进程，执行 `set off`（允许充电）与 `set 80`（停充）的 A/B：

| 状态 | 电池 | 无线 | `mmi_charger` 配置 |
|---|---|---|---|
| 上限 80（停充） | 100% / Not charging / 约 `-1~-4 mA` | online=1，`141~162 mA` | `CDIS=1, CSUS=0`（两路驱动） |
| `set off`（允许充电） | 100% / Charging / `+122 mA`（8s）、`+171 mA`（14s） | online=1 | `CDIS=0, CSUS=0` |
| 再设上限 80 | 100% / Not charging / 约 `-1 mA` | online=1，`134 mA` | `CDIS=1, CSUS=0` |
| 上限 80 + 4 线程 CPU 负载 8s | 100% / Not charging / `-422 mA` | online=1，`822 mA` | `CDIS=1, CSUS=0` |
| 负载结束后 30s | 100% / Not charging / `-1 mA`，temp `15~16°C` | online=1，`153 mA` | `CDIS=1, CSUS=0` |

结论与限制：

- 即使电量是 100%，停充/允许充电两种状态仍有可测量的电流差异（`+122~+171 mA` vs 约 `-1~-4 mA`），
  且 `CDIS` 从 0 切到 1；说明无线输入在线时停充开关确实改变了充电行为。
- 但满电时电流本来就很小，**不能替代低电量测试**；从 50%–70% 充到上限、再降到恢复值的过程仍需验证。
- 4 线程负载下电池电流约 `-422 mA`，无线输入约 `822 mA`：15W 无线板无法完全覆盖 4 线程 CPU 负载时，
  电池会补充功率；这是输入功率限制，不是停充开关失效。USB 45W 测试时同样负载下电池仅约 `-9 mA`。
- 短时（约 40s）电池温度 `15~16°C`；长时间无线旁路发热未测。
- 测试期间 `usb/current_now` 在 `usb/online=0` 时仍出现非零读数（如 819 mA），该字段在未接 USB 时具有误导性；
  无线场景应以 `wireless/online`、`battery/current_now`、`CDIS/CSUS` 为准。

### 3.2 停充状态下电池电流读数的抖动（2026-12-28）

> **2026-12-29 更新**：本节是 2026-12-28 的历史观察。v0.5.4 已通过短暂切换 `wls_input_current_limit` 自动解除 72mA 驻留（见 §7.7）；持续的“停充后电池电流抖动”已解决，单次电流采样噪声仍在。

- 条件：60% 停充（`force=1`）、无线充电板、`CDIS=1/CSUS=0`、`battery/status=Not charging`、`TEMP_PROTECT=1`。
- 观测：`wireless/current_now` 稳定约 `69–72mA @ ~8.99V`（约 0.65W）；`battery/current_now`
  （等于 `main_battery/current_now`，`flip_battery` 仅 0–2mA）在约 `-1.03A ~ +0.09A` 间秒级跳变；
  30 秒内 `charge_counter` 不变，约 60 次采样平均约 `-0.1A`，容量 59% 稳定（偶有 60→59）。
- 对照：临时 `set 60 59` 让电池从 59% 充到 60% 的 30 秒采样里，电池约 `1.2–1.55A × ~4.1V ≈ 5–6.4W`，
  无线输入约 `781–784mA × ~8.95V ≈ 7.0W`，输入大于电池，符合转换损耗；到 60% 后 `force=1` 停充。
- 结论：停充后无线输入停在低功率（约 72mA），不足以覆盖屏幕/系统瞬时负载，电池作为缓冲池在充放电之间补差，
  叠加主电池电流采样噪声，WebUI 用单次 `current_now × voltage_now` 算出的电池侧充/放电功率就会出现远大于
  输入侧、方向跳变的瞬时值，不是模块在反复停充。自动重协商只在停充切换时触发一次（23:01:17 `force=1`，
  23:01:25 `force_charger_suspend` 1→0，随后无线输入恢复约 72mA），45 秒冷却内不重复。模块控制决策不使用
  `battery/current_now`。
- 临时测试 `set 60 59` 后已恢复 `60/58`，最终 59%、`FORCE_APPLIED=1`、`DECISION_REASON=capacity`；
  临时测试文件已删除。
- 后续（2026-12-28 23:52）：用户把手机拿起再放回同一无线位置后，日志在 23:52:27 出现一次输入重协商；
  无线输入由固定在约 69–72mA 恢复为随负载变化的 75–319mA，电池电流回到约 0mA（静置）。说明该状态是
  停充后输入路径停在低功率驻留、可通过重协商恢复，而不是电池本身持续充放电。
- v0.5.1 修复此漏检：保留 `<20mA` 立即触发；新增输入在线、输入电流 <200mA 且在 6 次 5 秒采样窗口内累计
  2 次电池放电 >=50mA 的确认触发（`RENEGO_LOW_INPUT_UA=200000`、`RENEGO_LOW_CONFIRM=2`、`RENEGO_LOW_WINDOW=6`，45 秒冷却）。
  主机测试覆盖低功率判定条件、daemon 窗口确认后触发以及冷却期内只触发一次。
- **真机验证与限制（2026-12-29）**：热更新 active v0.5.1 后临时 `set 61 60` 从 59% 充到 61% 再停充；新检测在 00:18:39
  命中低输入且电池放电并触发重协商，但无线输入仍固定在约 72mA、电池继续补差，之后重复触发 2 次重协商也未恢复。
  短暂允许充电（force 0→1）和 `force_charger_suspend` + CDIS 切换等软件序列同样无效；只有物理拿起重新放置能恢复
  （23:52 的恢复也是物理重放）。因此低功率状态无法通过现有安全节点自动恢复：v0.5.1 改为每个停充周期最多自动尝试 1 次，
  随后记录一次“需要重新放置充电器”的告警（`RENEGO_LOW_ATTEMPTS=1`），避免每 45 秒重复打断输入。
  测试后配置恢复为 `PAUSE=60/58`、`BYPASS=0`、`TEMP_PROTECT=1`；电量 61%、无线输入仍为约 72mA，等待用户拿起重放恢复。
- **后续更新（2026-12-29，§7.7）**：后续对照发现单纯物理重放也不稳定；真正能解除 72mA 驻留的软件动作是短暂切换
  Moto 的 `wls_input_current_limit`（600↔800，约 15 秒后恢复）。v0.5.4 已把它并入现有 `force_charger_suspend`
  重协商动作，纯停充即可自动恢复，无需拿起手机。

## 4. 为什么 ACC 在 Razr 50 Ultra 上不稳定

### 4.1 使用了错误的开关

ACC issue [#266](https://github.com/VR-25/acc/issues/266)（就是本机用户提交的）中写到：

> `charging_ switch="/sys/class/qcom-battery/wireless_boost_en 0 1 --" //Because the default charging switch doesn't work.`

ACC 的开关格式是 `<路径> <充电开启时写入值> <充电关闭时写入值> [--]`。这里“暂停充电”会向
`/sys/class/qcom-battery/wireless_boost_en` 写入 `1`。但从源码看：

- `wireless_boost_en_store()` 只是把 `WLS_BOOST_EN` 发给无线充电器固件
  （`drivers/power/supply/qti_battery_charger.c#L2150-L2184`）；
- 它是无线充电器的 boost/升压属性，不是通用停充属性；
- arcfox 的反向无线充电（power share）走的是 `/sys/class/power_supply/wireless/device/tx_mode`
  （见 [arcfox-port 的 common.mk 注释](https://github.com/drabikp/android_device_motorola_sm8635-common/blob/master/common.mk)）。

因此把 `wireless_boost_en=1` 当作“停充”会让无线充电器进入 boost 状态（而不是单纯停止向电池充电）。
issue 里的三种不稳定现象（不会停、停充时有极小电流但机身严重发热、暂停一段时间后又自动恢复全功率充电），
与用错这个无线 boost 节点是吻合的。issue 最后一条也提到：即使卸载 ACC，这台机器用 15W 无线充电时仍偶尔严重发热，
说明无线充电本身还有独立的发热/限功率问题；但 ACC 期间的高温，不能排除是 `wireless_boost_en` 强制升压叠加的结果。

### 4.2 ACC 的默认开关列表没有正确的节点

ACC master 的 `install/ctrl-files.sh` 中有 `battery/input_suspend`、`qcom-battery/input_suspend`、
`battery/charging_enabled` 等候选，但**没有**：

- `battery/device/force_charging_disable`
- `qpnp_adaptive_charge` 的 `upper_limit` / `lower_limit`

所以“默认 charging switch 不工作”是必然的。正确的 `force_charging_disable` 是只写节点（`0200`），且不在 ACC
的开关数据库中。手动强制时可以使用：

```text
/sys/class/power_supply/battery/device/force_charging_disable 0 1 --
```

（`0` 是允许充电的值，`1` 是停充值；`--` 在 ACC 里表示“强制使用此开关、禁用自动回退”，
不是“只写”的意思。）

注意：ACC 的 `filter_sw()` 对读失败（`cat` 失败）的文件实际上是宽容的，但 `write()` 会对控制文件执行
`chown 0:0` + `chmod 0644` 并尝试读回；这个只写节点能否被 ACC 稳定控制、以及 chmod 的副作用，均**尚未实测**，
必要时需要给 ACC 打一个“允许只写控制文件”的小补丁，或改用其它接口。

### 4.3 双电池数据本身也会干扰 ACC

- `battery` 是主、副电池的组合逻辑电源；`battery/current_now` 与 `main_battery`/`flip_battery` 的电流不直接相加。
- 插电且电量 100% 时，`battery/status` 会在 `Charging` 与 `Not charging` 之间跳变；ACC 的轮询逻辑会把它当成状态不稳定。
- issue 中用户已经用 `batt_status_workaround` 和 `af=500000`（放大电流）做补偿，这些是绕过数据问题，不是修复控制路径。
- `charger/online` 在 `CDIS=1` 时会变成 `0`，但 `usb/online` 仍为 `1`；ACC 如果参考前者，也会得到错误的“电源在线”判断。

结论：**正确的开关 + 稳定的容量阈值控制，比继续调 ACC 的轮询/放大参数更有希望稳定。** 如果只是想让现有 ACC 恢复可用，
第一步应该把它配置里的 `wireless_boost_en` 换成 `force_charging_disable`，而不是继续调 `bsw`/`af`。

## 5. 可行方案

> 本节先记录原生 `upper_limit` 的用法与注意事项；v0.2 模块最终采用 §5.1 的
> “capacity 阈值 + `force_charging_disable`” 方案，不写 `upper_limit`。

### 方案 A（备选）：用 Moto 原生内核接口

**充电上限**

```sh
# 目标上限 80%，自动模式（lower_limit 保持 -1）
echo 80 > /sys/module/qpnp_adaptive_charge/parameters/upper_limit
```

- 当 `capacity < upper_limit - 1` 时正常充电；
- 当 `capacity == upper_limit` 时内核调用 `stop_charging()`，即 `CDIS=1, CSUS=0`，设备保持外部供电、电池不再充；
- 若 `capacity > upper_limit`（例如电量 98% 时设置 80%），自动模式会先 `CSUS=1` 切断输入，让电池放电到上限；
  到 80% 后才切换成 `CSUS=0, CDIS=1`。这是 Moto 的原始逻辑，不是 bug。
- `lower_limit` 不要设置成非 `-1`：手动模式只调用 `suspend_charging()`（输入到 0），会让设备改用电池供电，
  不是“只走外部供电”。

**立即旁路（与电量无关）**

```sh
echo 1 > /sys/class/power_supply/battery/device/force_charging_disable  # 停充，保留外部输入
echo 0 > /sys/class/power_supply/battery/device/force_charging_disable  # 恢复
```

- 写-only 节点，无法读取；用 `dmesg` 的 `CDIS=0/1` 或电池电流是否接近 0 来确认。
- 不要与 `force_charger_suspend=1` 混用；后者会切输入。
- 不要写 `force_charging_enable=1`；它会覆盖所有停充投票，强制允许充电。

**持久化**

- `qpnp_adaptive_charge` 的模块参数在内核模块加载时由 `qpnp_adap_chg_init_work()` 重置为 `-1`；
  `force_charging_disable` 是内存中的投票，重启后也清零。因此需要在开机后重新写。
- 推荐做一个 KernelSU 模块（systemless，不需要改分区）：
  - 配置文件保存 `limit=80` 和 `bypass=0/1`；
  - `service.sh` 在开机后写 `upper_limit` / `lower_limit=-1`；
  - 可通过一个小的 shell/WebUI/QS Tile 修改配置；
  - 可选：当 `com.motorola.actions`（MotoActions/AdaptiveCharging）或其它系统服务把 `upper_limit` 改回 `-1` 时，
    周期性重写（或监听充电/电池 uevent 后重写）。
- 是否需要“监听并重写”取决于长期验证：本次 17s 观察未发生覆盖；但插拔充电器、Moto 的
  3 天过充保护触发、以及以后系统更新都需要再测。

**如果希望“高于上限时也保留外部供电”**

原生自动模式在 `capacity > upper` 时会切断输入（`CSUS=1`），不是单纯停充。如果要求“即使设置时已经高于上限，
也始终只走外部供电、不放电”，有两个办法：

1. 用 userspace 脚本在高于上限时写 `force_charging_disable=1`，不启用 `upper_limit` 的 `> upper` 分支；
2. 修改内核模块 `qpnp_adaptive_charge.c` 的自动模式，把 `> upper` 分支也改成只 `stop_charging`、不 `suspend_charging`。
   这需要重编并替换 `qpnp_adaptive_charge.ko`，风险和成本高于方案 1。

### 5.1 模块 v0.2 的实际实现选择（2026-12-26 补充）

模块源码在 `arcfox-charge/`（使用说明见 `arcfox-charge/README.md`）。它**没有**使用 `upper_limit`，而是：

- 只写 `/sys/class/power_supply/battery/device/force_charging_disable`；
- 每 5 秒读一次 `/sys/class/power_supply/battery/capacity`，阈值逻辑借鉴 ACC 的
  `pause_capacity` / `resume_capacity`：
  - `PAUSE_CAPACITY=n`：`capacity >= n` 时停充；停充后保持到 `capacity <= RESUME_CAPACITY` 才恢复；
    恢复值默认 `n-2`，可在 CLI 或 WebUI 中修改；
  - `BYPASS=1`：始终停充，忽略 PAUSE/RESUME；
  - `PAUSE_CAPACITY=off`：恢复充电（清掉本模块的停充投票）。
- **WebUI**：KernelSU 模块页提供配置页，可编辑暂停/恢复电量、关闭上限、开关旁路、查看状态；
  80% 只是预设示例，不是写死值。
- 如果设置上限时电量已经高于暂停值，模块会立即停充并保持当前电量，**不会**主动放电到上限。

选择这条实现路径的原因：

1. 原生 `upper_limit` 自动模式在 `capacity > upper_limit` 时会先 `CSUS=1`（切断外部输入）再放电到上限（见 §2.1），
   对“充电上限”用途来说容易造成“插着电却在用电池”的意外行为。
2. 不写 `upper_limit`，就不必和 MotoActions/官方“过充保护”抢同一个参数；系统自带的保护仍可独立生效。
3. 只依赖 `capacity`（组合电池电量，读数稳定），不依赖导致 ACC 不稳定的 `battery/status`、`battery/current_now`
   和双电池电流相加关系。
4. 用户态只做阈值判断，真正停充仍走 Moto 已实现的 `force_charging_disable` 投票（`CDIS=1, CSUS=0`，已实测）。

**注意**：正因为模块不写 `upper_limit`，Moto 系统“过充保护”触发的原生上限仍然可能存在；`arcfox-charge status`
和 WebUI 会显示 `upper_limit` 并在非 `-1` 时给出提示。如果希望在长时间插电旁路时始终保持外部供电，需要关闭系统的
“过充保护”，或确认它的上限不会低于当前电量。

模块 v0.1.1 的 CLI/守护进程已通过 `modules_update` 路径在真机验证；v0.2.0 的 PAUSE/RESUME 与 WebUI
已在真机安装、重启并验证（见 §7.1）。

### 方案 B：修 ACC（最小改动）

1. 把充电开关改为：

   ```text
   /sys/class/power_supply/battery/device/force_charging_disable 0 1 --
   ```

2. 不要再用 `wireless_boost_en`。
3. 保留/调整 `batt_status_workaround` 与电流系数（`af=500000` 等）以适配双电池。
4. 验证 ACC 在该只写节点上的行为：ACC 会 `chmod 0644` 控制文件并尝试读回；若读回/校验导致开关失败，需要给
   ACC 打“允许只写控制文件”的补丁，或改用可读写的替代接口。
5. 如果想让 ACC 自动识别这台机器，可向上游 `ctrl-files.sh` 增加 `*/force_charging_disable`（注意 ACC 的
   `filter_sw()` 对读失败文件有宽容分支，但仍需验证）。

但 ACC 还依赖用户态轮询电池状态/电流，而本机双电池的状态/电流存在跳变；因此即使修好开关，也不如 §5.1 的模块方案
（只读 `capacity`、不依赖 `status`/`current_now`）稳。

### 方案 C：kernel 改造（可选）

若需要“无用户态轮询、且任意时刻（包括设置时已高于上限）都只走外部供电”，可改 `qpnp_adaptive_charge`：

- 将自动模式 `capacity > upper_limit` 分支从 `suspend_charging(true) + stop_charging(true)` 改为
  `suspend_charging(false) + stop_charging(true)`；
- 或新增一个 sysfs 开关/参数，让 `upper_limit` 采用“只停充不 suspend”的策略。

这涉及内核模块编译和刷入（在已有 KernelSU 的设备上需要匹配 kernel/模块签名与版本），不建议在验证阶段做。

## 6. 未验证/风险

1. **低电量到上限的完整过程**：USB 与无线测试都在 100% 附近；虽然能看到停充/允许充电的电流差异，但尚未实测
   50%–70% 充到暂停值后停充、降到恢复值后恢复的完整过程。建议在 70% 左右再验证一次。
2. **无线充电**：已在无线充电板、满电下验证停充（`wireless/online=1`、`CDIS=1,CSUS=0`）；低电量无线充电、
   连续数小时无线旁路发热、15W 板在低电量快充时的稳定性仍待测。高负载下无线输入不足时电池会补充功率（-422 mA），
   这是输入功率限制。
3. **MotoActions/原生上限长期覆盖未测**：本模块不写 `upper_limit`，因此不会主动与 MotoActions 争夺；但系统“过充保护”
   触发后仍可能改变原生上限。需要长期观察以及插拔、长时间待机场景。
4. **重启持久化与 WebUI**：v0.2.0 已安装并重启验证：`service.sh` 在开机后启动守护进程并重新应用停充投票，
   WebUI 可读取状态并切换旁路。持久化配置在 `/data/adb/arcfox-charge/config`；`force_charging_disable` 本身重启会清零。
5. `qcom-battery/charge_control_en` + `charge_control_end_threshold` 是另一条 Qualcomm ADSP 路径；
   设备当前 `charge_control_en=0`、阈值 `0`，未做写入测试。它的最小阈值是 55%（end 55..100、start 50..95），
   可能是另一备选，但不影响本模块。
6. **原厂“过充保护”**：Moto 的该功能是“连续插电 3 天后限制到 80%”，不是任意上限设置；使用本模块时留意与它叠加。
   参考：[Motorola 帮助页](https://help.motorola.com/hc/5512/16/global/en-us/T2101254315.html)。

## 7. 设备改动与恢复记录

真机操作遵守“写入前记录原值、写入后恢复并核验”的约束：

| 项目 | 原值/基线 | 测试写入 | 恢复结果 |
|---|---|---|---|
| `force_charging_disable` | 只写不可读；`dmesg` 基线 `CDIS=0` | `1`，后写 `0` | 已清除；最终 `CDIS=0, CSUS=0`，充电恢复 |
| `qpnp_adaptive_charge/upper_limit` | `-1` | `100`，后写 `-1` | `-1`，`blocking=0` |
| `qpnp_adaptive_charge/lower_limit` | `-1` | 未修改 | `-1` |
| `qpnp_adaptive_charge/blocking` | `0` | 只读 | `0` |
| `force_charger_suspend` | `0` | 未修改 | `0` |
| `force_charging_enable` | `0` | 未修改 | `0` |
| `force_demo_mode` / `factory_image_mode` / `force_max_chrg_temp` | `0` | 未修改 | `0` |
| `qcom-battery/charge_control_en` | `0` | 未修改 | `0` |
| `qcom-battery/restrict_chg` | `0` | 未修改 | `0` |
| `qcom-battery/restrict_cur` | `1000000` | 未修改 | `1000000` |
| `qcom-battery/wireless_boost_en` | `0` | 未修改 | `0` |
| `battery/device/tx_mode` | `0` | 未修改 | `0` |
| 临时测试文件（`/data/local/tmp` 下的脚本、日志、launcher、id 输出） | 无 | 写入 | 已删除，`ls` 确认无残留 |
| CPU 负载进程（4 个 `yes`） | 无 | 测试中启动 10s | 已 kill；`ps` 确认无残留 |
| 重启/刷机/安装模块/SELinux/Zygisk 设置 | — | 未操作 | — |

最终核验（脚本输出）：

```text
upper=-1 lower=-1 blocking=0
force_charger_suspend=0 force_charging_enable=0
charge_control_en=0 restrict_chg=0 restrict_cur=1000000 wireless_boost_en=0
battery: cap=100 status=Charging cur=743000
usb_online=1 charger_online=1
dmesg: [C:sc7603]: ... CDIS=0, CSUS=0 ... / [C:qti_glink_charger]: ... CDIS=0, CSUS=0 ...
```

设备最后仍连接着 USB 充电器（测试期间插上的那个），`usb/online=1`，状态 `Charging`。

### 7.1 模块 v0.2.0 安装与最终状态（2026-12-26）

- 通过 `ksud module install` 依次安装 v0.1.0 / v0.1.1 / v0.2.0；22:04 左右重启后 v0.2.0 生效：
  `update=false`、`mount=true`、`web=true`、`action=true`、`version=v0.2.0`、`versionCode=200`。
- `service.sh` 在 22:04:21 启动守护进程（pid 2996），读取配置 `PAUSE_CAPACITY=80 / RESUME_CAPACITY=78 / BYPASS=0`，
  在电量 100% 时写入停充投票；`dmesg` 检查显示 `CDIS=1, CSUS=0`（USB/无线输入保持）。当前手机仍在无线充电板上，
  `wireless/online=1`，`battery/status=Not charging`、`current_now` 约 `-1~-6 mA`、`battery/temp` 约 `18°C`。
- WebUI 已实际打开（`me.weishu.kernelsu/.ui.webui.WebUIActivity` 位于前台），截图确认页面显示：
  100% / Not charging / 无线 / 18.0°C / “停充（外部供电）”；暂停 80、恢复 78 输入框及 60–100 预设按钮、
  “应用上限”“关闭上限”按钮均可见。WebUI 打开期间，配置在 22:06:33 从 `BYPASS=0` 变为 `BYPASS=1`（应是页面上的旁路开关测试）；之后我通过 CLI
  恢复为 `BYPASS=0`。说明 `ksu.exec` 读取状态和执行配置命令的链路可用。
- `arcfox-charge` 命令通过 `/system/bin` 覆盖层不可用：模块里存在
  `/data/adb/modules/arcfox-charge/system/bin/arcfox-charge`，但 `/system/bin/arcfox-charge` 不存在
  （KernelSU 32525 环境下 `mount=true` 仍未出现该新文件）。**因此 CLI 请用完整路径**：
  `sh /data/adb/modules/arcfox-charge/bin/arcfox-charge ...`；WebUI 使用的就是这个完整路径，不受影响。
- 临时测试文件（`/data/local/tmp` 的 zip、无线测试脚本/日志等）已删除。模块安装和 `/data/adb/arcfox-charge`
  配置是用户要求的持久改动，不是临时测试；当前最终配置为 `PAUSE_CAPACITY=80`、`RESUME_CAPACITY=78`、`BYPASS=0`。
- 手机当前 100% 且仍在无线充电板上：因为 100 ≥ 80，模块保持停充（电池不充、由无线输入供电）。要测试
  “充到上限后停充 / 降到恢复值再充”，需要先拔离充电板使用到 70% 左右再插电。

> 早期 WebUI 中“Not charging”等系统状态值尚未中文化；之后 WebUI 已加入中文映射（充电中/放电中/未充电/已充满），
> 重新打开模块 WebUI 后生效。

### 7.2 v0.2.1 按方案 A 的热更新（2026-12-26 22:50）

用户确认方案 A 后（电池侧/输入侧分开显示；主页面保留系统合并值），对 active 模块做了热更新（未重启）：

- WebUI 在顶部状态卡后新增“电流与功率”卡：
  - 电池侧用 `battery/current_now`（系统合并值，正=充电、负=放电），`P = current_now × voltage_now`，带充电/放电/静置标记；
  - 输入侧只显示 `usb/online=1` 或 `wireless/online=1` 的源，各自显示电流与估算功率；离线源不显示；
  - 页面标注“功率按电流 × 电压估算，未扣转换损耗”，主页面不显示主/副电池分路。
- “原始状态”顶部增加“刷新时间：…（设备时间，每 5 秒自动刷新）”；`state` 增加
  `UPDATED_AT`、`BATTERY_VOLTAGE`、`USB_CURRENT`、`USB_VOLTAGE`、`WIRELESS_CURRENT`、`WIRELESS_VOLTAGE`。
- 真机 CLI 验证：连续两次 `state` 得到 `UPDATED_AT=2026-12-26 22:51:27` 与 `22:51:31`；
  当前 `BYPASS=1`、98% Discharging、无输入（用户测试状态，未改动）；`ksud module list` 显示 `v0.2.1`、`versionCode=201`。
- 主机 `sh scripts/test-module.sh` 通过；模块 zip 为 `dist/arcfox-charge-v0.2.1.zip`。
- 已打开的 KernelSU WebUI 页面需要关闭重开才能加载新 HTML；`service.sh`/守护进程无需重启。

### 7.3 v0.3.0：旁路低电保护、UI 反馈与旁路切换复现（2026-12-27）

- **低电保护**：新增 `BYPASS_MIN`（5–50，默认 20）。`BYPASS=1` 且 `capacity <= BYPASS_MIN` 时临时允许充电，
  充到 `BYPASS_MIN + 2` 后恢复旁路；`state` 输出 `BYPASS_MIN` / `BYPASS_MIN_ACTIVE`，WebUI 增加阈值输入框和警告。
  主机 fake sysfs 测试覆盖了 20% 触发、21% 回差保持、22% 恢复、21% 不回退、20% 再触发；真机在 67%、旁路开启时
  `BYPASS_MIN_ACTIVE=0`，未实际放电到 20% 验证。
- **UI 反馈**：修复 5 秒自动刷新占用 `busy` 导致按钮点击被丢弃；用户操作与后台刷新分开，按钮操作期间禁用，
  命令成功后立即显示消息/toast，再异步刷新状态。没有加入震动：本机 KernelSU Manager 未申请
  `android.permission.VIBRATE`，WebView 的 `navigator.vibrate(5)` 会被忽略；root `cmd vibrator_manager
  synced oneshot 5` 实测可执行，但单次 shell 调用约 70 ms 起，每次点击都调用会加重延迟，因此采用视觉反馈。
- **旁路/停充切换复现**：2026-12-27 16:00 左右在 66%、无线充电板上，`BYPASS=0` 允许充电时电池约
  `+1.3~1.5 A`、无线输入约 `781 mA / 8.94 V`；充电中切 `BYPASS=1` 后，`force_charging_disable=1`、
  `CDIS=1,CSUS=0`，但 `wireless/online=1` 而 `wireless/current_now=0`，电池持续放电（约
  `-80~-430 mA`），观察超过 120 秒未自动恢复。`daemon.log` 在该时段没有反复写 `force_charging_disable`，
  排除模块轮询；更可能是 Moto/QTI 充电链路在带载切换 `CHG_DISABLE` 时的输入路径过渡。
  用户截图 `Screenshot_20261227-152114.KernelSU.png` 也显示 `PAUSE=60/BYPASS=0/force=1` 时输入 0、电池 -182 mA，
  说明不是旁路专属问题。
  用户提供的三张截图依次对应：正常充电 66% / 电池 +1.52A / 无线输入 784mA
  （[15:19](screenshots/Screenshot_20261227-151954.KernelSU.png)）、
  停充后输入 0 / 电池 -182mA（[15:21](screenshots/Screenshot_20261227-152114.KernelSU.png)）、
  重连后稳态旁路 / 电池 -1mA / 无线输入 131mA（[15:24](screenshots/Screenshot_20261227-152414.KernelSU.png)）。
- **临时重协商**：把 `force_charger_suspend` 1→0（模拟一次重插）可让无线输入恢复到约 72 mA；之后电池电流
  仍有 +30~+116 mA 与负值波动，容量保持 66–67%、状态 `Not charging`，未确认达到完全“电池静置”。该动作未写入
  模块，仅用于定位。当前建议仍在插电前开启旁路，或切换后断开/重连充电。
- **模块状态**：v0.3.0 已热更新到 active 模块（`bin/lib.sh`、`bin/arcfox-charge`、`bin/arcfox-charged`、
  `webroot/index.html`、`module.prop`、`README.md`），daemon 已重启以加载新逻辑。当前真机配置
  `PAUSE_CAPACITY=off / RESUME_CAPACITY=off / BYPASS=1 / BYPASS_MIN=20`，`BYPASS_MIN_ACTIVE=0`，
  `FORCE_APPLIED=1`；最后一次测试时 67%、电池 `Not charging`、无线 `online=1`、输入约 72 mA。低电保护是
  本次新增的持久功能；`BYPASS=1`/`PAUSE=off` 是用户设置，测试中的 `BYPASS=0` 与 `force_charger_suspend=1`
  均已恢复。临时脚本和日志已从 `/data/local/tmp` 清理。

### 7.4 v0.3.1：停充输入路径自动重协商与提示位置修复（2026-12-27）

- **自动重协商**：daemon 在停充状态（PAUSE 或 BYPASS）下，若在线输入源（USB/无线）当前电流之和 <20mA、
  电池放电 >=50mA、`force_charger_suspend=0`，则临时写 `force_charger_suspend=1`，约 2 秒后由独立子 shell
  恢复 0；同一触发有 45 秒冷却。该动作覆盖 PAUSE 与 BYPASS 两种停充路径，不对已有 `force_charger_suspend=1`
  的外部设置生效。实现位置：`bin/lib.sh` 的 `input_renegotiation_needed` / `renegotiate_input` 和
  `bin/arcfox-charged` 的轮询逻辑。
- **真机验证（16:29，65%→65%，无线）**：允许充电时电池 `+1531mA`、无线 `784mA`、`force=0`；切 `BYPASS=1` 后
  +2s/+4s 输入 0、电池 `-177/-205mA`；daemon 在 +6s 触发重协商（日志 `输入重协商: force_charger_suspend=1`），
  +8s 输入恢复到 72mA，+10s 电池约 +6mA；之后稳定在 `Not charging`、无线输入约 100mA、电池 0mA。测试结束配置
  恢复为 `PAUSE_CAPACITY=60 / RESUME_CAPACITY=58 / BYPASS=1 / BYPASS_MIN=20`，`force_charger_suspend=0`。
  16:28:24 在旁路预开启时插入无线板的场景也自动触发并恢复。测试脚本保存备份并带 trap 恢复，临时文件已清理。
- **剩余缺口**：切换后的最初约 6 秒输入仍会掉 0，随后才自动恢复；如果 `force_charger_suspend` 原本为 1 或
  输入源已被其他工具挂起，模块不会覆盖。硬件层面根因仍是 Moto/QTI 带载切换 `CHG_DISABLE` 的输入路径过渡。
- **提示位置修复**：原先把唯一的 `#message` 放在“原始状态”卡末尾，所以“已应用/已开启”的绿字出现在那里。
  现在“充电上限”卡有 `#limitMessage`、“旁路供电”卡有 `#bypassMessage`，动作提示显示在对应按钮卡片；
  顶部 `#message` 只用于刷新/读取错误。“电流与功率”卡按“电流、电压、功率”顺序显示，电压与功率同为次要样式
  （同字号/字重/颜色），电池侧与输入侧都显示；输入电压是 USB/无线各自实测值。按钮视觉反馈继续使用禁用/按压/即时状态，不加入震动。
- **版本与测试**：v0.3.1（versionCode 301），构建 `dist/arcfox-charge-v0.3.1.zip`；`sh scripts/test-module.sh`
  通过，新增了重协商检测、提示元素和按钮反馈的测试。用户确认原厂“过充保护”开启且一天未见过热，
  本机当前 `upper_limit=-1`，该功能日常未触发；继续观察。

### 7.5 v0.4.0：可选温度保护（2026-12-28）

- **探测（只读）**：`battery/temp` 单位为 0.1°C（如 290 = 29.0°C），与 `main_battery` 温区一致；
  `thermal_zone` 中另有 `mmi_battery`、`flip_battery`、`wireless`、`charger` 等。设备未改动配置。
- **原厂充电热保护**：
  - `/vendor/etc/thermal-engine-arcfox.conf` 用皮肤温度 `FRONT_TEMP` 做充电限流：
    `primary_charge` 在 28/31/33/35/37/39/40°C 七档降流（清阈值为 26/29/31/33/35/37/39°C）；
    无线充电在 32/35/37/39/41/45°C 六档把电流降到 1000/800/600/450/300/50mA。dmesg 可见
    `primary_limit_level=3` 等正在生效；`qti_glink_charger` 设备树 `mmi,thermal-mitigation` 对应
    2A/1.5A/1A/800mA/500mA/300mA/100mA。
  - arcfox 设备树 `qcom/cliffs-arcfox-charger-overlay.dtsi` 的 `mmi,mmi-temp-zones`：35–45°C 最高约 2A；
    45–60°C 降至 814mA 且 4.2V 以上停止（`fcc_norm=0`）；`batt_temp >= 60°C` 进入 `ZONE_HOT` → `STEP_STOP`；
    退出过热回差 2°C（<=58°C）。驱动实现见 `mmi_charger.c` 的 `mmi_get_temp_zone` / `mmi_find_*`。
  - 结论：原厂保护独立于本模块。模块阈值更严格时先由模块停充；更宽松时原厂仍会在 45°C 先降流、
    60°C 停充，模块不能绕过它（原厂皮肤温度限流还可能更早）。
- **实现**：`TEMP_PROTECT` 默认 0；默认 `TEMP_STOP=40`、`TEMP_RESUME=35`（35–55 / 30–54，差值至少 2°C）。
  连续 2 次 5 秒采样 >= 停充阈值才锁存停充；停充至少 60 秒且连续 2 次采样 <= 恢复阈值才解除；温度读取失败时
  不新增停充、已锁存则保持。温度锁存优先于电量/旁路规则，仍只写 `force_charging_disable`；状态存
  `/data/adb/arcfox-charge/temp_state`，`service.sh` 开机清除后重新采样。`state` 新增 `TEMP_PROTECT`、
  `TEMP_STOP`、`TEMP_RESUME`、`TEMP_PROTECT_ACTIVE`、`DECISION_REASON`；WebUI 新增温度保护卡；CLI 新增
  `temp on|off [停充温度 [恢复温度]]`。
- **验证**：主机 `sh scripts/test-module.sh` 通过（默认关闭、启用、2 次采样触发/解除、最短停充、迟滞、
  传感器缺失、旁路低电拦截、参数校验）。真机通过 `ksud module install` 安装后热更新 active 并重启 daemon
  （v0.4.0，versionCode 400）：`state` 字段和 WebUI 温度保护卡正常显示，`temp on/off 40 35` 切换成功；最终配置
  `PAUSE=60/58`、`BYPASS=0`、`TEMP_PROTECT=0/40/35`，`FORCE_APPLIED=1` 保持。**未实际加热到 40°C
  验证真实停充/恢复**。探针临时文件（`/data/local/tmp` 下模块副本、安装 zip、README、UI dump）已清理。

### 7.6 v0.5.0：维护性充满（自动校准，2026-12-28）

- **需求**：长期 `PAUSE=60/58` 浅循环时电量计可能缓慢漂移；为保持“刷入即忘”，把定期到 100% 做成模块自动行为，
  不要求用户记时间。
- **默认策略**：`CALIBRATE_DAYS=30`（`off` 或 1–365），状态文件 `/data/adb/arcfox-charge/calibration_state`
  （`LAST_FULL_TS`/`HOLD_SINCE`/`START_LOGGED`）。首次运行以当前时间为基准；普通充电到 100% 也刷新计时
  （最多每小时写一次）；距上次到 100% 超过周期且非旁路、设置了 PAUSE 上限时，维护性充满期间 `capacity_force`
  返回允许充电，到 100% 后保持 1200 秒（或拔电）再记录完成并恢复上限；温度保护仍优先。
- **边界（按用户确认）**：旁路（`BYPASS=1`）期间不执行，到期状态保留到关闭旁路后；完成后若仍插电，恢复上限后
  由外部供电停在 100% 直到拔电，不主动放电；不写 `upper_limit`，原厂 `upper_limit` 为 1–99 时只设置
  `CALIBRATION_BLOCKED=1` 并在 `status`/WebUI 提示。
- **接口**：`calibrate on|off [天数]`；`state` 新增 `CALIBRATE_DAYS`、`LAST_FULL_TS`、`LAST_FULL_AGE_DAYS`、
  `CALIBRATION_DUE`、`CALIBRATION_ACTIVE`、`CALIBRATION_HOLD`、`CALIBRATION_BLOCKED`，维护期间
  `DECISION_REASON=calibration`；WebUI 新增“维护性充满”卡；README/AGENTS 已更新。
- **验证**：主机 fake sysfs 测试全部通过（测试用 `ARCFOX_CHARGE_NOW` 注入时间，覆盖到期、收尾、拔电完成、旁路跳过、
  无上限、原厂上限提示、CLI 校验等）。用户已安装到真机：active v0.5.0、daemon 运行、WebUI 新卡与 `state` 新字段正常；
  2026-12-28 加速验证把 `calibration_state` 的 `LAST_FULL_TS` 临时改为 31 天前并 `apply`，确认
  `CALIBRATION_DUE/ACTIVE=1`、`FORCE_APPLIED=0`、`DECISION_REASON=calibration`，59% 时无线充电继续越过 60%；
  随后恢复原 `calibration_state` 与停充状态，最终 60%、`FORCE_APPLIED=1`、`DECISION_REASON=capacity`，
  配置保持 `PAUSE=60/58`、`BYPASS=0`、`TEMP_PROTECT=1`。未等待真实 30 天、也未走完到 100% 的 20 分钟收尾，
  这两段仍由主机测试覆盖。安装包 `dist/arcfox-charge-v0.5.0.zip`。

### 7.7 v0.5.2–v0.5.4：停充后无线 72mA 低功率驻留的定位与修复（2026-12-29）

- **现象**：无线充电停充后（PAUSE 或 BYPASS），输入有时固定在约 `72mA`，电池电流在正负间抖动、由电池补差，WebUI 显示“静置”只是某一瞬间 `battery/current_now` 接近 0；这种低功率驻留可持续数分钟到数小时，期间外部供电不能真正覆盖系统负载。
- **对照实验**（5V 无线底座）：屏幕亮/灭保持、解锁 108 秒、10 秒长 `force_charger_suspend`（原逻辑为 2 秒）均不能触发恢复；物理拿起再放回也不一定恢复（11:58 放回后仍固定 72mA，随后手动补一次 `force_charger_suspend` 才恢复）。因此屏幕状态、屏幕动作、解锁和单纯重放都不是稳定条件。
- **重新放置后的自动重试**：v0.5.2 在输入 `offline→online`（停充期间）重置本停充周期的低功率重协商次数，并复用现有 `force_charger_suspend` 动作。真机 12:19:34、12:23:34 两次重新上线后，模块自动重协商；输入分别在约 55–59 秒后恢复（12:20:43、12:24:38）。重协商后约 15 秒模块曾提前写“未恢复”，v0.5.3 将告警延迟到最近一次重协商后约 90 秒（12:35:48 第二次重协商完成，12:37:16 才告警）。
- **解除 72mA 的关键动作**：写入 Moto `qti_glink_charger` 的 `wls_input_current_limit`（`OEM_PROP_WLS_CURR_MAX`，仅取 600/800）会触发无线链路重新协商。12:47:51 将 800 临时写成 600（15 秒后恢复 800），12:47:54 输入即恢复为随负载变化；12:58:42 在熄屏锁定状态下重复同样操作，12:58:44 起恢复；两次恢复后在 800 下持续稳定。
- **v0.5.4 最小实现**：把该切换并入现有 `renegotiate_input()`：在 `force_charger_suspend` 2 秒恢复 0 后，读取 `wls_input_current_limit`（仅 600/800），写入另一个值，15 秒后由独立子进程恢复原值；不新增第二阶段、计数器或额外等待。节点缺失或值不是 600/800 时跳过。主机 fake sysfs 测试覆盖 800→600→800、600→800→600、异常值/节点缺失跳过，`sh scripts/test-module.sh` 通过。
- **v0.5.4 真机验证（13:16）**：67% 停充后首次 `force_charger_suspend` 重协商于 13:16:16 触发，13:16:18 自动把 `wlim` 800→600、13:16:33 恢复 800；输入恢复为随负载变化（53–150mA），电池约 −2~−5mA，未触发第二次低功率重协商，也没有“未恢复”告警。说明最小实现有效。
- **抖动是否解决**：持续 72mA 低功率驻留造成的“停充后电池电流抖动”已由 v0.5.4 自动恢复解决；恢复后无线输入随负载变化、电池回到约 0。单次 `battery/current_now` 采样噪声仍可能让 WebUI 的瞬时充电/放电/静置标签跳动，这是显示/采样噪声，不是低功率驻留复发。用户随后手动设 69/66 验证（13:40:50 停充）：13:40:59 首次重协商把 `wlim` 800→600（13:41:16 恢复 800），13:41:49 第二次低功率重协商再次 800→600（13:42:07 恢复 800）；之后输入约 147mA、电池 0，无“未恢复”告警。单次停充可能需要 1–2 次重协商。
- **已知限制**：真机只验证了 800→600 方向；600→800 方向由主机测试覆盖，尚未真机复现；`wls_input_current_limit` 是 Moto 机型节点，其他机型缺失时自动跳过；输入重新放置后仍可能需要约 1 分钟才恢复，90 秒告警窗口保留作兜底。
- **最终现场（自动验证结束时）**：`PAUSE=61/59`、`BYPASS=0`、`TEMP_PROTECT=1/40/35`、`CALIBRATE_DAYS=30`，电量 67%、`FORCE_APPLIED=1`、`FORCE_SUSPEND=0`、`wlim=800`，active v0.5.4、daemon 运行；`stay_on_while_plugged_in=0`、`screen_off_timeout=30000`；临时跟踪脚本/日志/备份已删除；安装包 `dist/arcfox-charge-v0.5.4.zip`。用户随后手动设 `69/66` 验证：13:40:50 停充，13:40:59 与 13:41:49 两次自动重协商（均 `wlim` 800→600 后恢复 800），之后输入约 147mA、电池 0、无告警；当前设备配置 `69/66`、电量 69%。

### 7.8 v0.5.7：72mA 低功率驻留的全档位修复（2026-12-29）

- **根因**：旧逻辑只识别 `wls_input_current_limit` 的 600/800。真机停充时 `wlim=1000`、皮肤约 `26.5°C`；原厂无线限流在低于 `32°C` 时就是 `1000mA`。日志 20:46:08、20:46:59 两次重协商均无“无线输入限流”记录，20:48:31 记录未恢复，而本停充周期的尝试次数已用完，72mA 因此持续。
- **真机验证**：21:10:42 `wlim=1000`、输入 `72mA`、电池约 `-35mA`；21:10:43 临时写 `800`，1 秒后输入升至 `519mA`，随后在 `44–519mA` 随负载变化，电池约 `0mA`。21:11:01 恢复 `1000` 并独立核验；随后 30 秒输入保持 `41–172mA`、电池约 `±3mA`。
- **全档位覆盖**：审计全部 7 份 `thermal-engine-arcfox*.conf` 的 `[MON-wireless-charge]`：常规/相机/游戏/GB/性能为 `1000/800/600/450/300/50`，CLI 含 `420`，TMO 为 `1000/800/600/400/200/100`。`renegotiate_input()` 最终按 `1000→800`、`800→600`、`600→450`、`450/420→300`、`400→200`、`300→50`、`200→100`、`100→50` 下调一档，约 15 秒后恢复原值；最低档 `50` 无更低档可切，与未知值一并跳过，不向上切换以免覆盖高温热保护。初版遗漏的 TMO `400/200/100` 已在同一 v0.5.7 补齐。主机 fake sysfs 测试覆盖全部档位、最低档 50、未知值 700 和节点缺失；真机验证 `1000→800`、`800→600`，其余档位由主机测试覆盖。
- **自动路径与交付状态**：21:25:44 用户将配置改为 `70/68` 后电量到 70% 停充；21:25:53 daemon 自动触发重协商并记录 `1000→800`，21:26:11 恢复 `1000`，未出现“未恢复”告警。补齐 TMO 档位后已重建同版本 `dist/arcfox-charge-v0.5.7.zip` 并再次热安装，21:37 核验 active v0.5.7、单 daemon、`wlim=1000`、配置仍为 `70/68`。`sh scripts/test-module.sh` 通过；临时 `wlim` 修改已恢复，`/data/local/tmp` 临时包已删除。

## 8. 参考来源

- ACC issue #266（用户提交的 Razr 50 Ultra 报告）：
  https://github.com/VR-25/acc/issues/266
- ACC 当前 master 的充电开关列表（不含 `force_charging_disable`）：
  https://github.com/VR-25/acc/blob/master/install/ctrl-files.sh
- Moto 健康服务与 `qpnp_adaptive_charge` 的使用（二进制字符串）：真机 `/vendor/bin/hw/motorola.hardware.health-service`
- Moto `mmi_charger` 策略驱动（`force_charging_disable` 投票）：
  https://github.com/drabikp/motorola-kernel-modules/blob/arcfox-kernel-mk-port/drivers/power/mmi_charger/mmi_charger.c
- Moto `qpnp_adaptive_charge`（原生充电上限与自动/手动模式）：
  https://github.com/drabikp/motorola-kernel-modules/blob/arcfox-kernel-mk-port/drivers/power/qpnp_adaptive_charge/qpnp_adaptive_charge.c
- Moto `qti_glink_charger`（`OEM_PROP_CHG_DISABLE` / `OEM_PROP_CHG_SUSPEND` 下发）：
  https://github.com/drabikp/motorola-kernel-modules/blob/arcfox-kernel-mk-port/drivers/power/qti_glink_charger/qti_glink_charger_core.c
- Moto `sc760x_charger_mmi`（副电池/平衡充电与 `charger_suspend` / `chg_en`）：
  https://github.com/drabikp/motorola-kernel-modules/blob/arcfox-kernel-mk-port/drivers/power/sc760x_charger_mmi/sc760x_charger_mmi.c
- Moto `qti_battery_charger`（`qcom-battery` 类、`wireless_boost_en` = `WLS_BOOST_EN`）：
  https://github.com/drabikp/android_kernel_motorola_sm8635/blob/arcfox-ack-merge/drivers/power/supply/qti_battery_charger.c
- arcfox 充电设备树（`sc760x` 双电池配置、`mmi,upper-limit-capacity`、`qti_glink_charger`、`battery_charger`）：
  https://github.com/MotorolaMobilityLLC/kernel-devicetree/blob/MMI-W1UXS36H.72-45-4-1/qcom/cliffs-arcfox-charger-overlay.dtsi
- LineageOS 在 Moto sm8550 上改用 `force_charging_disable` 的提交（与真机 conductor 一致）：
  https://github.com/LineageOS/android_device_motorola_sm8550-common/commit/67af23e86bc303c0d1e9f34541a5def3035c947b
- XDA 上对 Moto 机型 `force_charging_disable` 的实测（Edge 30 Ultra）：
  https://xdaforums.com/t/make-your-phone-use-ac-power-instead-of-battery-to-prolong-its-life.4566013/
- arcfox 移植项目（反向无线充电 `tx_mode` 说明）：
  https://github.com/drabikp/arcfox-port
- 模块使用说明：`../arcfox-charge/README.md`
- Moto 官方“过充保护”说明：
  https://help.motorola.com/hc/5512/16/global/en-us/T2101254315.html

> 说明：真机是 Android 15 构建 `V2UX35.47-68-22`；公开的 `drabikp` 源码树是 Moto sm8635 的后续 train（含 Android 16），
> 用于解释接口语义。所有关键结论均以真机 `sysfs`/`dmesg`/`dumpsys` 实测和写入恢复验证为准。
