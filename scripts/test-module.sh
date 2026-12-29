#!/bin/sh
# Host-side unit test for the arcfox-charge shell control logic, using a fake sysfs.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SH=${SH:-sh}
CLI="$ROOT/bin/arcfox-charge"
DAEMON="$ROOT/bin/arcfox-charged"
ACTION="$ROOT/action.sh"
UNINSTALL="$ROOT/uninstall.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

SYSROOT="$TMP/sysroot"
DATA="$TMP/data"
export ARCFOX_CHARGE_SYS_ROOT="$SYSROOT"
export ARCFOX_CHARGE_DATA_DIR="$DATA"
export ARCFOX_CHARGE_TEST=1

BATT="$SYSROOT/sys/class/power_supply/battery"
FCD="$BATT/device/force_charging_disable"
FCE="$BATT/device/force_charging_enable"
FCS="$BATT/device/force_charger_suspend"
WLS="$SYSROOT/sys/class/power_supply/wireless"
WLIM="$WLS/device/wls_input_current_limit"
UPPER="$SYSROOT/sys/module/qpnp_adaptive_charge/parameters/upper_limit"
LOWER="$SYSROOT/sys/module/qpnp_adaptive_charge/parameters/lower_limit"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_eq() {
  [ "$1" = "$2" ] || fail "$3: 期望 [$2]，实际 [$1]"
}

assert_contains() {
  case "$1" in
    *"$2"*) ;;
    *) fail "$3: 输出不包含 [$2]" ;;
  esac
}

run_ok() {
  if ! "$SH" "$CLI" "$@" > "$TMP/out" 2>&1; then
    cat "$TMP/out" >&2
    fail "命令应成功: $*"
  fi
  OUT=$(cat "$TMP/out")
}

run_fail() {
  if "$SH" "$CLI" "$@" > "$TMP/out" 2>&1; then
    cat "$TMP/out" >&2
    fail "命令应失败: $*"
  fi
  OUT=$(cat "$TMP/out")
}

cfg_value() {
  grep -E "^$1=" "$DATA/config" 2>/dev/null | tail -n 1 | cut -d= -f2-
}

set_cap() {
  echo "$1" > "$BATT/capacity"
}

state_value() {
  printf '%s\n' "$1" | grep -E "^$2=" | tail -n 1 | cut -d= -f2-
}

dump_state() {
  "$SH" "$CLI" state > "$TMP/state" 2>&1 || true
}

renego_needed() {
  MODDIR="$ROOT" "$SH" -c '. "$MODDIR/bin/lib.sh"; input_renegotiation_needed'
}

low_renego() {
  MODDIR="$ROOT" "$SH" -c '. "$MODDIR/bin/lib.sh"; input_low_power_discharge'
}

renegotiate() {
  MODDIR="$ROOT" ARCFOX_CHARGE_WLIM_HOLD_SECONDS=1 "$SH" -c '. "$MODDIR/bin/lib.sh"; renegotiate_input; sleep 4'
}

# 语法检查
for f in \
  "$ROOT/bin/lib.sh" \
  "$ROOT/bin/arcfox-charge" \
  "$ROOT/bin/arcfox-charged" \
  "$ROOT/service.sh" \
  "$ROOT/action.sh" \
  "$ROOT/uninstall.sh" \
  "$ROOT/customize.sh" \
  "$ROOT/hotinstall.sh" \
  "$ROOT/system/bin/arcfox-charge"
do
  "$SH" -n "$f" || fail "语法检查失败: $f"
done

grep -q '电流与功率' "$ROOT/webroot/index.html" || fail "WebUI 缺少电流与功率卡"
grep -q 'refreshTimeValue' "$ROOT/webroot/index.html" || fail "WebUI 缺少刷新时间"
grep -q 'renderPower' "$ROOT/webroot/index.html" || fail "WebUI 缺少功率渲染逻辑"
grep -q 'fmtVoltage' "$ROOT/webroot/index.html" || fail "WebUI 缺少电压显示"
grep -q 'power-v' "$ROOT/webroot/index.html" || fail "WebUI 缺少次要电压样式"
grep -q 'bypassMin' "$ROOT/webroot/index.html" || fail "WebUI 缺少低电保护输入"
grep -q 'BYPASS_MIN_ACTIVE' "$ROOT/webroot/index.html" || fail "WebUI 缺少低电保护警告"
grep -q 'actionBusy' "$ROOT/webroot/index.html" || fail "WebUI 缺少操作并发控制"
grep -q 'setActionUi' "$ROOT/webroot/index.html" || fail "WebUI 缺少按钮视觉反馈"
grep -q 'id="limitMessage"' "$ROOT/webroot/index.html" || fail "WebUI 缺少上限卡反馈区"
grep -q 'id="bypassMessage"' "$ROOT/webroot/index.html" || fail "WebUI 缺少旁路卡反馈区"
grep -q '.message:empty' "$ROOT/webroot/index.html" || fail "WebUI 空消息仍会占位"
grep -q 'input_renegotiation_needed' "$ROOT/bin/arcfox-charged" || fail "daemon 缺少输入异常检测"
grep -q 'input_low_power_discharge' "$ROOT/bin/arcfox-charged" || fail "daemon 缺少低功率放电检测"
grep -q 'RENEGO_LOW_CONFIRM' "$ROOT/bin/arcfox-charged" || fail "daemon 缺少低功率确认次数"
grep -q 'RENEGO_LOW_WINDOW' "$ROOT/bin/arcfox-charged" || fail "daemon 缺少低功率确认窗口"
grep -q 'RENEGO_LOW_ATTEMPTS' "$ROOT/bin/arcfox-charged" || fail "daemon 缺少低功率尝试上限"
grep -q 'renegotiate_input' "$ROOT/bin/arcfox-charged" || fail "daemon 缺少输入重协商"
grep -q '检测到输入重新连接' "$ROOT/bin/arcfox-charged" || fail "daemon 缺少输入重新连接重置"
grep -q 'RENEGO_SETTLE_SECONDS' "$ROOT/bin/lib.sh" || fail "lib 缺少重协商告警观察窗口"
grep -q 'WLS_LIMIT' "$ROOT/bin/lib.sh" || fail "lib 缺少无线输入限流节点"
grep -q 'WLIM_1000' "$ROOT/bin/lib.sh" || fail "lib 缺少无线限流切换常量"
grep -q '无线输入限流' "$ROOT/bin/lib.sh" || fail "lib 缺少无线限流切换日志"
grep -q 'ARCFOX_CHARGE_SETTLE_SECONDS' "$ROOT/bin/arcfox-charged" || fail "daemon 缺少告警观察窗口测试覆盖"
grep -q 'tempProtect' "$ROOT/webroot/index.html" || fail "WebUI 缺少温度保护开关"
grep -q 'tempStop' "$ROOT/webroot/index.html" || fail "WebUI 缺少停充温度输入"
grep -q 'tempResume' "$ROOT/webroot/index.html" || fail "WebUI 缺少恢复温度输入"
grep -q 'id="tempMessage"' "$ROOT/webroot/index.html" || fail "WebUI 缺少温度卡反馈区"
grep -q 'TEMP_PROTECT_ACTIVE' "$ROOT/webroot/index.html" || fail "WebUI 缺少温度保护状态"
grep -q 'DECISION_REASON' "$ROOT/webroot/index.html" || fail "WebUI 缺少决策原因"
grep -q 'temp_policy_step' "$ROOT/bin/lib.sh" || fail "lib 缺少温度策略步骤"
grep -q 'TEMP_STATE' "$ROOT/service.sh" || fail "service.sh 未清理温度锁存"
grep -q 'calibration_step' "$ROOT/bin/lib.sh" || fail "lib 缺少维护性充满步骤"
grep -q 'calibration_state' "$ROOT/bin/lib.sh" || fail "lib 缺少校准状态文件"
grep -q 'CALIBRATE_DAYS' "$ROOT/bin/arcfox-charged" || fail "daemon 配置日志缺少维护性充满"
grep -q 'calibrateOn' "$ROOT/webroot/index.html" || fail "WebUI 缺少维护性充满开关"
grep -q 'calibrateDays' "$ROOT/webroot/index.html" || fail "WebUI 缺少维护性充满间隔输入"
grep -q 'applyCalibrate' "$ROOT/webroot/index.html" || fail "WebUI 缺少维护性充满保存逻辑"
grep -q 'id="calibrateMessage"' "$ROOT/webroot/index.html" || fail "WebUI 缺少维护性充满反馈区"
grep -q 'CALIBRATION_ACTIVE' "$ROOT/webroot/index.html" || fail "WebUI 缺少维护性充满状态"
grep -q 'CALIBRATION_BLOCKED' "$ROOT/webroot/index.html" || fail "WebUI 缺少原厂上限拦截提示"
grep -qF "\$('pause').addEventListener('input', function () { dirty = true; });" "$ROOT/webroot/index.html" \
  || fail "WebUI 暂停电量输入时不应自动重置恢复电量"
grep -qF "\$('pause').addEventListener('change'" "$ROOT/webroot/index.html" \
  || fail "WebUI 暂停电量应在编辑完成后自动调整恢复电量"
grep -qF "\$('tempStop').addEventListener('input', function () { dirty = true; });" "$ROOT/webroot/index.html" \
  || fail "WebUI 停充温度输入时不应自动重置恢复温度"
grep -qF "\$('tempStop').addEventListener('change'" "$ROOT/webroot/index.html" \
  || fail "WebUI 停充温度应在编辑完成后自动调整恢复温度"
grep -q 'MODULE_VERSION' "$ROOT/bin/lib.sh" || fail "lib 缺少模块版本输出"
grep -q 'pageVersion' "$ROOT/webroot/index.html" || fail "WebUI 缺少版本变化自动刷新"
grep -q 'MODULE_HOT_INSTALL_REQUEST' "$ROOT/customize.sh" || fail "customize.sh 缺少官方热安装请求"
grep -q 'MODULE_HOT_RUN_SCRIPT' "$ROOT/customize.sh" || fail "customize.sh 缺少热安装脚本声明"
grep -q 'hotinstall.sh' "$ROOT/customize.sh" || fail "customize.sh 缺少热安装脚本入口"
grep -q 'daemon_stop' "$ROOT/hotinstall.sh" || fail "hotinstall.sh 缺少停止旧守护进程"
grep -q 'daemon_start' "$ROOT/hotinstall.sh" || fail "hotinstall.sh 缺少启动新守护进程"
grep -q -- '--finish' "$ROOT/customize.sh" || fail "customize.sh 缺少清理待更新标记调用"
grep -q -- '--finish' "$ROOT/hotinstall.sh" || fail "hotinstall.sh 缺少清理待更新标记入口"

# WebUI JavaScript 语法检查（有 node 时）
if command -v node >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
  python3 - "$ROOT/webroot/index.html" "$TMP/ui.js" <<'PY'
import re
import sys
html = open(sys.argv[1], encoding="utf-8").read()
blocks = re.findall(r"<script>(.*?)</script>", html, re.S)
if not blocks:
    raise SystemExit("no script block")
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(blocks))
PY
  node --check "$TMP/ui.js" || fail "WebUI JavaScript 语法检查失败"
fi

# fake sysfs
mkdir -p "$SYSROOT/sys/module/qpnp_adaptive_charge/parameters"
echo -1 > "$UPPER"
echo -1 > "$LOWER"
echo 0 > "$SYSROOT/sys/module/qpnp_adaptive_charge/parameters/blocking"

mkdir -p "$BATT/device" "$SYSROOT/sys/class/power_supply/usb" \
  "$SYSROOT/sys/class/power_supply/wireless" "$SYSROOT/sys/class/power_supply/charger" \
  "$SYSROOT/sys/class/power_supply/wireless/device"
echo 0 > "$FCD"
echo 0 > "$FCE"
echo 0 > "$FCS"
echo 75 > "$BATT/capacity"
echo Discharging > "$BATT/status"
echo -100000 > "$BATT/current_now"
echo 250 > "$BATT/temp"
echo 4500000 > "$BATT/voltage_now"
echo 0 > "$SYSROOT/sys/class/power_supply/usb/online"
echo 0 > "$SYSROOT/sys/class/power_supply/usb/current_now"
echo -3000 > "$SYSROOT/sys/class/power_supply/usb/voltage_now"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo 800 > "$WLIM"
echo -6000 > "$SYSROOT/sys/class/power_supply/wireless/voltage_now"
echo 1 > "$SYSROOT/sys/class/power_supply/charger/online"

# 1. 缺省：关闭上限；state 带刷新时间和电压/输入电流字段
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" PAUSE_CAPACITY)" "off" "缺省 PAUSE=off"
assert_eq "$(state_value "$STATE" RESUME_CAPACITY)" "off" "缺省 RESUME=off"
assert_eq "$(state_value "$STATE" BYPASS)" "0" "缺省 BYPASS=0"
assert_eq "$(state_value "$STATE" BYPASS_MIN)" "20" "缺省 BYPASS_MIN=20"
assert_eq "$(state_value "$STATE" BYPASS_MIN_ACTIVE)" "0" "缺省低电保护未触发"
assert_eq "$(state_value "$STATE" TEMP_PROTECT)" "0" "缺省温度保护关闭"
assert_eq "$(state_value "$STATE" TEMP_STOP)" "40" "缺省停充温度 40"
assert_eq "$(state_value "$STATE" TEMP_RESUME)" "35" "缺省恢复温度 35"
assert_eq "$(state_value "$STATE" TEMP_PROTECT_ACTIVE)" "0" "缺省温度保护未触发"
assert_eq "$(state_value "$STATE" DECISION_REASON)" "none" "缺省决策原因 none"
assert_eq "$(state_value "$STATE" CALIBRATE_DAYS)" "30" "缺省维护性充满周期 30 天"
assert_eq "$(state_value "$STATE" LAST_FULL_TS)" "unknown" "未应用前无校准状态"
assert_eq "$(state_value "$STATE" CALIBRATION_DUE)" "0" "缺省维护性充满未到期"
assert_eq "$(state_value "$STATE" CALIBRATION_ACTIVE)" "0" "缺省维护性充满未执行"
assert_eq "$(state_value "$STATE" CALIBRATION_HOLD)" "0" "缺省不在收尾"
assert_eq "$(state_value "$STATE" CALIBRATION_BLOCKED)" "0" "缺省无原厂上限拦截"
assert_contains "$STATE" "UPDATED_AT=" "state 刷新时间"
assert_contains "$STATE" "MODULE_VERSION=v" "state 模块版本"
assert_eq "$(state_value "$STATE" BATTERY_VOLTAGE)" "4500000" "state 电池电压"
assert_eq "$(state_value "$STATE" USB_CURRENT)" "0" "state USB 电流"
assert_eq "$(state_value "$STATE" USB_VOLTAGE)" "-3000" "state USB 电压"
assert_eq "$(state_value "$STATE" WIRELESS_CURRENT)" "0" "state 无线电流"
assert_eq "$(state_value "$STATE" WIRELESS_VOLTAGE)" "-6000" "state 无线电压"

# 2. set 80：默认恢复 78；当前 75 允许充电；不碰 upper_limit
run_ok set 80
assert_eq "$(cfg_value PAUSE_CAPACITY)" "80" "PAUSE 保存"
assert_eq "$(cfg_value RESUME_CAPACITY)" "78" "RESUME 默认 78"
assert_eq "$(cfg_value BYPASS)" "0" "BYPASS 保持"
assert_eq "$(cfg_value BYPASS_MIN)" "20" "BYPASS_MIN 默认保存"
assert_eq "$(cfg_value TEMP_PROTECT)" "0" "TEMP_PROTECT 默认保存为关闭"
assert_eq "$(cfg_value TEMP_STOP)" "40" "TEMP_STOP 默认保存 40"
assert_eq "$(cfg_value TEMP_RESUME)" "35" "TEMP_RESUME 默认保存 35"
assert_eq "$(cat "$FCD")" "0" "低于上限应允许充电"
assert_eq "$(cat "$UPPER")" "-1" "不应修改 upper_limit"
assert_contains "$OUT" "已设置充电上限" "设置输出"

# 3. 到达上限：停充；回差到 RESUME 才恢复
set_cap 80
run_ok apply
assert_eq "$(cat "$FCD")" "1" "到达上限应停充"
set_cap 79
run_ok apply
assert_eq "$(cat "$FCD")" "1" "79% 仍应保持停充"
set_cap 78
run_ok apply
assert_eq "$(cat "$FCD")" "0" "78% 应恢复充电"

# 4. 自定义 pause/resume（借鉴 ACC）
set_cap 75
run_ok set 75 70
assert_eq "$(cfg_value PAUSE_CAPACITY)" "75" "自定义 PAUSE"
assert_eq "$(cfg_value RESUME_CAPACITY)" "70" "自定义 RESUME"
set_cap 75
run_ok apply
assert_eq "$(cat "$FCD")" "1" "到达 75% 应停充"
set_cap 72
run_ok apply
assert_eq "$(cat "$FCD")" "1" "72% 高于恢复阈值，应保持停充"
set_cap 70
run_ok apply
assert_eq "$(cat "$FCD")" "0" "70% 应恢复充电"

# 5. 高于上限时设置新上限：立即停充并提示
set_cap 90
run_ok set 80
assert_eq "$(cat "$FCD")" "1" "高于上限应立即停充"
assert_contains "$OUT" "高于暂停电量" "高于上限提示"

# 6. 旁路 on/off
set_cap 50
run_ok bypass on
assert_eq "$(cfg_value BYPASS)" "1" "BYPASS 保存"
assert_eq "$(cat "$FCD")" "1" "旁路开启应停充"
run_ok bypass off
assert_eq "$(cfg_value BYPASS)" "0" "BYPASS 关闭"
assert_eq "$(cat "$FCD")" "0" "旁路关闭且低于上限应允许充电"

# 7. off 只清本模块投票，不碰 Moto 原生上限
run_ok set off
assert_eq "$(cfg_value PAUSE_CAPACITY)" "off" "PAUSE=off"
assert_eq "$(cfg_value RESUME_CAPACITY)" "off" "RESUME=off"
assert_eq "$(cat "$FCD")" "0" "off 后允许充电"
echo 55 > "$UPPER"
run_ok apply
assert_eq "$(cat "$UPPER")" "55" "模块不应修改 upper_limit"
assert_eq "$(cat "$LOWER")" "-1" "模块不应修改 lower_limit"

# 7b. 旁路低电保护（默认 20%，回差 2%）
set_cap 75
run_ok bypass on
assert_eq "$(cfg_value BYPASS)" "1" "低电保护测试开启旁路"
assert_eq "$(cfg_value BYPASS_MIN)" "20" "BYPASS_MIN=20"
run_ok apply
assert_eq "$(cat "$FCD")" "1" "75% 旁路应停充"
set_cap 20
run_ok apply
assert_eq "$(cat "$FCD")" "0" "20% 应触发低电保护并允许充电"
run_ok state
assert_eq "$(state_value "$OUT" BYPASS_MIN_ACTIVE)" "1" "20% BYPASS_MIN_ACTIVE=1"
assert_eq "$(state_value "$OUT" DECISION)" "allow" "20% DECISION=allow"
set_cap 21
run_ok apply
assert_eq "$(cat "$FCD")" "0" "21% 保持在低电保护回差内"
set_cap 22
run_ok apply
assert_eq "$(cat "$FCD")" "1" "22% 恢复旁路"
run_ok state
assert_eq "$(state_value "$OUT" BYPASS_MIN_ACTIVE)" "0" "22% BYPASS_MIN_ACTIVE=0"
set_cap 21
run_ok apply
assert_eq "$(cat "$FCD")" "1" "恢复旁路后 21% 不回落"
set_cap 20
run_ok apply
assert_eq "$(cat "$FCD")" "0" "20% 再次触发低电保护"
run_ok bypass-min 30
assert_eq "$(cfg_value BYPASS_MIN)" "30" "BYPASS_MIN 可改"
run_fail bypass-min 4
assert_contains "$OUT" "错误" "低电保护过小"
run_fail bypass-min 51
assert_contains "$OUT" "错误" "低电保护过大"
run_fail bypass-min abc
assert_contains "$OUT" "错误" "低电保护非数字"
run_ok bypass-min 20
run_ok bypass off
set_cap 75
run_ok apply
assert_eq "$(cat "$FCD")" "0" "清理后允许充电"

# 7c. 停充输入异常检测：输入在线但电流 0、电池放电才请求重协商
set_cap 75
run_ok bypass on
run_ok apply
echo 0 > "$FCS"
echo 0 > "$SYSROOT/sys/class/power_supply/usb/online"
echo 90000 > "$SYSROOT/sys/class/power_supply/usb/current_now"
echo 1 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo -150000 > "$BATT/current_now"
if ! renego_needed; then fail "输入在线但电流 0 且电池放电时应请求重协商"; fi
echo 72000 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
if renego_needed; then fail "输入已有电流时不应请求重协商"; fi
if ! low_renego; then fail "输入 72mA 且电池放电时应满足低功率放电检测"; fi
echo 250000 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
if low_renego; then fail "输入 250mA 时不应判为低功率放电"; fi
echo 72000 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo 0 > "$BATT/current_now"
if low_renego; then fail "电池未放电时不应判为低功率放电"; fi
if renego_needed; then fail "电池未放电时不应请求重协商"; fi
echo -150000 > "$BATT/current_now"
if renego_needed; then fail "输入 72mA 时不应命中旧即时条件"; fi
echo 1 > "$FCS"
if renego_needed; then fail "force_charger_suspend=1 时不应触发重协商"; fi
if low_renego; then fail "force_charger_suspend=1 时不应触发低功率检测"; fi
echo 0 > "$FCS"
echo 1 > "$SYSROOT/sys/class/power_supply/usb/online"
echo 90000 > "$SYSROOT/sys/class/power_supply/usb/current_now"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
if renego_needed; then fail "在线 USB 有电流时不应请求重协商"; fi
run_ok bypass off
if renego_needed; then fail "允许充电状态不应请求重协商"; fi
if low_renego; then fail "允许充电状态不应触发低功率放电检测"; fi
# 还原 fixture
echo 0 > "$SYSROOT/sys/class/power_supply/usb/online"
echo 0 > "$SYSROOT/sys/class/power_supply/usb/current_now"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo -100000 > "$BATT/current_now"
set_cap 75

# 8. 非法参数
run_fail set 5
assert_contains "$OUT" "错误" "非法暂停电量"
run_fail set 80 80
assert_contains "$OUT" "小于" "恢复电量必须小于暂停电量"
run_fail set 80 10
assert_contains "$OUT" "错误" "恢复电量过小"
run_fail set abc
assert_contains "$OUT" "错误" "非数字暂停电量"
run_fail set 80 off
assert_contains "$OUT" "错误" "启用暂停时必须给数值恢复电量"

# 9. 兼容 v0.1 的 LIMIT 键
{
  echo "LIMIT=80"
  echo "BYPASS=0"
} > "$DATA/config"
set_cap 80
rm -f "$DATA/force_applied"
run_ok apply
assert_eq "$(cat "$FCD")" "1" "legacy LIMIT 应按 80% 停充"
run_ok state
assert_eq "$(state_value "$OUT" PAUSE_CAPACITY)" "80" "legacy LIMIT 映射为 PAUSE"
assert_eq "$(state_value "$OUT" RESUME_CAPACITY)" "78" "legacy LIMIT 默认 RESUME=78"

# 10. 守护进程 --once 路径
set_cap 80
rm -f "$DATA/force_applied"
if ! "$SH" "$DAEMON" --once > "$TMP/out" 2>&1; then
  cat "$TMP/out" >&2
  fail "daemon --once 失败"
fi
assert_eq "$(cat "$FCD")" "1" "daemon --once 应停充"

# 11. 配置里 PAUSE 非法时按 off 处理（安全降级）
{
  echo "PAUSE_CAPACITY=5"
  echo "RESUME_CAPACITY=3"
  echo "BYPASS=0"
} > "$DATA/config"
set_cap 80
rm -f "$DATA/force_applied"
run_ok apply
assert_eq "$(cat "$FCD")" "0" "非法配置应降级为 off 并允许充电"

# 12. action 按钮切换旁路
run_ok set 80
set_cap 75
if ! "$SH" "$ACTION" > "$TMP/out" 2>&1; then
  cat "$TMP/out" >&2
  fail "action.sh 失败"
fi
assert_eq "$(cfg_value BYPASS)" "1" "action 应开启旁路"
assert_eq "$(cat "$FCD")" "1" "action 开启旁路后应停充"
if ! "$SH" "$ACTION" > "$TMP/out" 2>&1; then
  cat "$TMP/out" >&2
  fail "action.sh 第二次失败"
fi
assert_eq "$(cfg_value BYPASS)" "0" "action 应关闭旁路"
assert_eq "$(cat "$FCD")" "0" "action 关闭旁路后应允许充电"

# 13. status 基本输出
run_ok status
assert_contains "$OUT" "PAUSE_CAPACITY=" "status 配置行"
assert_contains "$OUT" "Moto 原生上限: upper_limit=" "status 原生上限行"
assert_contains "$OUT" "旁路开关: force_charging_disable" "status 旁路行"

# 13b. 温度保护：默认关闭、手动启用、迟滞/最短停充/防抖、传感器缺失与旁路低电优先级
echo 450 > "$BATT/temp"
run_ok apply
run_ok apply
assert_eq "$(cat "$FCD")" "0" "温度保护关闭时高温不应停充"
run_ok state
assert_eq "$(state_value "$OUT" DECISION)" "allow" "关闭时高温仍按电量策略允许充电"

run_ok temp on 40 35
assert_eq "$(cfg_value TEMP_PROTECT)" "1" "TEMP_PROTECT 保存为启用"
assert_eq "$(cfg_value TEMP_STOP)" "40" "TEMP_STOP 保存 40"
assert_eq "$(cfg_value TEMP_RESUME)" "35" "TEMP_RESUME 保存 35"
assert_eq "$(cat "$FCD")" "0" "首次高温采样不应立即停充"
run_ok apply
assert_eq "$(cat "$FCD")" "1" "连续 2 次高温后应停充"
run_ok state
assert_eq "$(state_value "$OUT" TEMP_PROTECT_ACTIVE)" "1" "高温停充应置 TEMP_PROTECT_ACTIVE=1"
assert_eq "$(state_value "$OUT" DECISION)" "stop" "高温时 DECISION=stop"
assert_eq "$(state_value "$OUT" DECISION_REASON)" "temp" "高温决策原因 temp"

set_cap 60
run_ok apply
assert_eq "$(cat "$FCD")" "1" "电量策略允许时温度保护仍应停充"

echo 380 > "$BATT/temp"
run_ok apply
assert_eq "$(cat "$FCD")" "1" "未降到恢复温度不应解除温度停充"
echo 340 > "$BATT/temp"
run_ok apply
assert_eq "$(cat "$FCD")" "1" "最短停充时间未到不应解除"
sed -i 's/^STOP_SINCE=.*/STOP_SINCE=0/' "$DATA/temp_state"
run_ok apply
assert_eq "$(cat "$FCD")" "1" "恢复温度下第 1 次采样仍保持停充"
run_ok apply
assert_eq "$(cat "$FCD")" "0" "恢复温度下连续 2 次采样后应解除"
run_ok state
assert_eq "$(state_value "$OUT" TEMP_PROTECT_ACTIVE)" "0" "解除后 TEMP_PROTECT_ACTIVE=0"
assert_eq "$(state_value "$OUT" DECISION)" "allow" "解除后按电量策略允许充电"
assert_eq "$(state_value "$OUT" DECISION_REASON)" "none" "解除后决策原因 none"

rm -f "$BATT/temp"
run_ok apply
assert_eq "$(cat "$FCD")" "0" "温度不可读时不新增停充"
echo 450 > "$BATT/temp"
run_ok apply
run_ok apply
assert_eq "$(cat "$FCD")" "1" "重新触发温度停充"
rm -f "$BATT/temp"
run_ok apply
assert_eq "$(cat "$FCD")" "1" "温度不可读时已触发的停充保持"
echo 340 > "$BATT/temp"
sed -i 's/^STOP_SINCE=.*/STOP_SINCE=0/' "$DATA/temp_state"
run_ok apply
run_ok apply
assert_eq "$(cat "$FCD")" "0" "传感器恢复后按恢复温度解除"

set_cap 20
run_ok bypass on
assert_eq "$(cat "$FCD")" "0" "旁路低电保护应允许充电"
echo 450 > "$BATT/temp"
run_ok apply
run_ok apply
assert_eq "$(cat "$FCD")" "1" "温度保护应拦截旁路低电充电"
run_ok state
assert_eq "$(state_value "$OUT" BYPASS_MIN_ACTIVE)" "1" "低电保护仍标记为已触发"
assert_eq "$(state_value "$OUT" DECISION_REASON)" "temp" "旁路低电被温度保护拦截时原因 temp"
run_ok temp off 40 35
assert_eq "$(cfg_value TEMP_PROTECT)" "0" "TEMP_PROTECT 保存为关闭"
assert_eq "$(cat "$FCD")" "0" "关闭温度保护后恢复旁路低电允许充电"
run_ok state
assert_eq "$(state_value "$OUT" TEMP_PROTECT_ACTIVE)" "0" "关闭温度保护应清除锁定"
assert_eq "$(state_value "$OUT" DECISION_REASON)" "bypass_min" "关闭后原因 bypass_min"
run_ok bypass off
set_cap 75
run_ok apply
assert_eq "$(cat "$FCD")" "0" "清理后回到正常允许充电"

run_fail temp on 60 35
assert_contains "$OUT" "错误" "停充温度过大"
run_fail temp on 40 20
assert_contains "$OUT" "错误" "恢复温度过小"
run_fail temp on 40 39
assert_contains "$OUT" "至少" "恢复温度与停充温度差值过小"
run_fail temp on 40 35 99
assert_contains "$OUT" "过多" "temp 参数过多"
run_fail temp maybe
assert_contains "$OUT" "错误" "temp 动作非法"
run_ok temp on 44
assert_eq "$(cfg_value TEMP_STOP)" "44" "只给停充温度时保存 44"
assert_eq "$(cfg_value TEMP_RESUME)" "39" "只给停充温度时恢复默认低 5"
run_ok temp off
echo 250 > "$BATT/temp"

# 13c. 停充低功率放电：连续确认后由 daemon 自动触发重协商
run_ok temp off
run_ok bypass off
run_ok set 80 78
set_cap 80
run_ok apply
assert_eq "$(cat "$FCD")" "1" "低输入测试前应处于停充"
echo 0 > "$SYSROOT/sys/class/power_supply/usb/online"
echo 1 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 72000 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo 8990000 > "$SYSROOT/sys/class/power_supply/wireless/voltage_now"
echo -150000 > "$BATT/current_now"
echo 0 > "$FCS"
rm -f "$DATA/renego_last"
if ! low_renego; then fail "daemon 测试前低功率放电条件应成立"; fi
export ARCFOX_CHARGE_POLL_SECONDS=1
export ARCFOX_CHARGE_SETTLE_SECONDS=1
export ARCFOX_CHARGE_WLIM_HOLD_SECONDS=1
if ! "$SH" "$CLI" daemon start > "$TMP/out" 2>&1; then
  cat "$TMP/out" >&2
  fail "低功率测试 daemon start 失败"
fi
sleep 7
run_ok daemon stop
unset ARCFOX_CHARGE_POLL_SECONDS
unset ARCFOX_CHARGE_SETTLE_SECONDS
unset ARCFOX_CHARGE_WLIM_HOLD_SECONDS
assert_eq "$(cat "$FCS")" "0" "重协商 2 秒后应恢复 force_charger_suspend=0"
[ -s "$DATA/renego_last" ] || fail "低输入放电应触发重协商并记录时间"
grep -qF "检测到停充输入异常（低输入且电池放电），已触发输入重协商" "$DATA/daemon.log" || fail "日志缺少低输入重协商记录"
low_count=$(grep -cF "检测到停充输入异常（低输入且电池放电），已触发输入重协商" "$DATA/daemon.log" || true)
assert_eq "$low_count" "1" "同一停充周期只应触发一次低输入重协商"
grep -qF "低输入且电池放电持续存在，自动重协商未恢复；请重新放置充电器" "$DATA/daemon.log" || fail "重协商无效后应记录一次告警"
warn_count=$(grep -cF "低输入且电池放电持续存在，自动重协商未恢复；请重新放置充电器" "$DATA/daemon.log" || true)
assert_eq "$warn_count" "1" "重协商无效告警只应记录一次"
# 还原 fixture
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo -100000 > "$BATT/current_now"
echo 0 > "$FCS"

# 13d. 停充周期已用尽重协商后，输入离线再上线应重置次数并可再次尝试
run_ok set 80 78
set_cap 80
run_ok apply
assert_eq "$(cat "$FCD")" "1" "重新连接测试前应处于停充"
echo 0 > "$SYSROOT/sys/class/power_supply/usb/online"
echo 1 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 72000 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo 8990000 > "$SYSROOT/sys/class/power_supply/wireless/voltage_now"
echo -150000 > "$BATT/current_now"
echo 0 > "$FCS"
rm -f "$DATA/renego_last" "$DATA/daemon.log"
export ARCFOX_CHARGE_POLL_SECONDS=1
export ARCFOX_CHARGE_SETTLE_SECONDS=1
export ARCFOX_CHARGE_WLIM_HOLD_SECONDS=1
if ! "$SH" "$CLI" daemon start > "$TMP/out" 2>&1; then
  cat "$TMP/out" >&2
  fail "重新连接测试 daemon start 失败"
fi
sleep 7
low_before=$(grep -cF "检测到停充输入异常（低输入且电池放电），已触发输入重协商" "$DATA/daemon.log" || true)
assert_eq "$low_before" "1" "重新连接前应已尝试一次低输入重协商"
warn_before=$(grep -cF "低输入且电池放电持续存在，自动重协商未恢复；请重新放置充电器" "$DATA/daemon.log" || true)
assert_eq "$warn_before" "1" "重新连接前应已告警一次"
# 模拟拿起离线，再放回在线；清掉冷却时间戳以便测试尽快触发
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
sleep 2
rm -f "$DATA/renego_last"
echo 1 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 72000 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo -150000 > "$BATT/current_now"
sleep 7
run_ok daemon stop
unset ARCFOX_CHARGE_POLL_SECONDS
unset ARCFOX_CHARGE_SETTLE_SECONDS
unset ARCFOX_CHARGE_WLIM_HOLD_SECONDS
grep -qF "检测到输入重新连接，已重置停充低输入重协商次数" "$DATA/daemon.log" || fail "重新连接后应记录重置日志"
low_count=$(grep -cF "检测到停充输入异常（低输入且电池放电），已触发输入重协商" "$DATA/daemon.log" || true)
assert_eq "$low_count" "2" "输入重新上线后应再次尝试一次低输入重协商"
warn_count=$(grep -cF "低输入且电池放电持续存在，自动重协商未恢复；请重新放置充电器" "$DATA/daemon.log" || true)
assert_eq "$warn_count" "2" "再次尝试无效后应再次告警"
# 还原 fixture
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo -100000 > "$BATT/current_now"
echo 0 > "$FCS"

# 13e. 重协商后告警观察窗口：窗口内仍在恢复时不提前告警
run_ok set 80 78
set_cap 80
run_ok apply
echo 0 > "$SYSROOT/sys/class/power_supply/usb/online"
echo 1 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 72000 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo 8990000 > "$SYSROOT/sys/class/power_supply/wireless/voltage_now"
echo -150000 > "$BATT/current_now"
echo 0 > "$FCS"
rm -f "$DATA/renego_last" "$DATA/daemon.log"
export ARCFOX_CHARGE_POLL_SECONDS=1
export ARCFOX_CHARGE_SETTLE_SECONDS=10
export ARCFOX_CHARGE_WLIM_HOLD_SECONDS=1
if ! "$SH" "$CLI" daemon start > "$TMP/out" 2>&1; then
  cat "$TMP/out" >&2
  fail "告警观察窗口测试 daemon start 失败"
fi
sleep 7
run_ok daemon stop
unset ARCFOX_CHARGE_POLL_SECONDS
unset ARCFOX_CHARGE_SETTLE_SECONDS
unset ARCFOX_CHARGE_WLIM_HOLD_SECONDS
low_count=$(grep -cF "检测到停充输入异常（低输入且电池放电），已触发输入重协商" "$DATA/daemon.log" || true)
assert_eq "$low_count" "1" "观察窗口测试应已触发一次低输入重协商"
warn_count=$(grep -cF "低输入且电池放电持续存在，自动重协商未恢复；请重新放置充电器" "$DATA/daemon.log" || true)
assert_eq "$warn_count" "0" "重协商后的观察窗口内不应提前告警"
# 还原 fixture
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/online"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo -100000 > "$BATT/current_now"
echo 0 > "$FCS"

# 13f. 重协商同时下调 wlim：覆盖原厂全部档位，15 秒后恢复原值；最低档 50 和未知档位跳过
for spec in "1000 800" "800 600" "600 450" "450 300" "420 300" "400 200" "300 50" "200 100" "100 50"; do
  orig=${spec%% *}
  target=${spec##* }
  echo 0 > "$FCS"
  echo "$orig" > "$WLIM"
  rm -f "$DATA/daemon.log"
  renegotiate
  assert_eq "$(cat "$FCS")" "0" "重协商后 force_charger_suspend 应恢复 0"
  assert_eq "$(cat "$WLIM")" "$orig" "wlim $orig 应恢复原值"
  grep -qF "无线输入限流: $orig -> $target" "$DATA/daemon.log" || fail "重协商应临时把 wlim $orig 切到 $target"
  grep -qF "无线输入限流恢复: $orig" "$DATA/daemon.log" || fail "重协商应恢复 wlim 原值 $orig"
done
echo 0 > "$FCS"
echo 50 > "$WLIM"
rm -f "$DATA/daemon.log"
renegotiate
assert_eq "$(cat "$WLIM")" "50" "最低档 50 不应改写 wlim"
if grep -qF "无线输入限流" "$DATA/daemon.log"; then fail "最低档 50 不应记录 wlim 切换"; fi
echo 0 > "$FCS"
echo 700 > "$WLIM"
rm -f "$DATA/daemon.log"
renegotiate
assert_eq "$(cat "$WLIM")" "700" "非原厂档位不应改写 wlim"
if grep -qF "无线输入限流" "$DATA/daemon.log"; then fail "非原厂档位不应记录 wlim 切换"; fi
rm -f "$WLIM"
echo 0 > "$FCS"
rm -f "$DATA/daemon.log"
renegotiate
if [ -e "$WLIM" ]; then fail "节点缺失时不应创建 wlim 文件"; fi
grep -qF "输入重协商完成" "$DATA/daemon.log" || fail "节点缺失时 fcs 重协商仍应完成"
echo 800 > "$WLIM"

# 14. daemon start/status/stop
run_ok daemon start
run_ok daemon status
assert_contains "$OUT" "守护进程运行中" "daemon status"
run_ok daemon stop
run_ok daemon status
assert_contains "$OUT" "守护进程未运行" "daemon stop 后状态"

# 14b. hotinstall.sh 重启守护进程
run_ok daemon start
hot_old_pid=$(cat "$DATA/daemon.pid")
if ! "$SH" "$ROOT/hotinstall.sh" > "$TMP/out" 2>&1; then
  cat "$TMP/out" >&2
  fail "hotinstall.sh 失败"
fi
OUT=$(cat "$TMP/out")
assert_contains "$OUT" "热更新: 守护进程已重启" "hotinstall 输出"
run_ok daemon status
assert_contains "$OUT" "守护进程运行中" "hotinstall 后守护进程运行"
hot_new_pid=$(cat "$DATA/daemon.pid")
[ "$hot_new_pid" != "$hot_old_pid" ] || fail "hotinstall 应重启守护进程（PID 应变化）"
run_ok daemon stop

# 14c. customize.sh 热更新回退：无官方热安装且 system/ 未变化时同步新文件并运行 hotinstall
HOT_TMP="$TMP/hot"
HOT_ACTIVE="$HOT_TMP/modules/arcfox-charge"
HOT_NEW="$HOT_TMP/update/arcfox-charge"
HOT_MARK="$HOT_TMP/restarted"
mkdir -p "$HOT_ACTIVE/bin" "$HOT_ACTIVE/webroot" "$HOT_ACTIVE/system/bin" \
  "$HOT_NEW/bin" "$HOT_NEW/webroot" "$HOT_NEW/system/bin"
echo old-cli > "$HOT_ACTIVE/bin/arcfox-charge"
echo old-web > "$HOT_ACTIVE/webroot/index.html"
echo wrapper > "$HOT_ACTIVE/system/bin/arcfox-charge"
echo new-cli > "$HOT_NEW/bin/arcfox-charge"
echo new-web > "$HOT_NEW/webroot/index.html"
echo wrapper > "$HOT_NEW/system/bin/arcfox-charge"
for HOT_ITEM in action.sh module.prop service.sh uninstall.sh; do
  echo "new-$HOT_ITEM" > "$HOT_NEW/$HOT_ITEM"
done
printf '#!/system/bin/sh\necho restarted > "%s"\n' "$HOT_MARK" > "$HOT_NEW/hotinstall.sh"
cp "$ROOT/customize.sh" "$HOT_NEW/customize.sh"
HOT_OUT=$(MODPATH="$HOT_NEW" ARCFOX_CHARGE_ACTIVE_MODULE_DIR="$HOT_ACTIVE" "$SH" -c '
  ui_print() { echo "$1"; }
  set_perm() { :; }
  set_perm_recursive() { :; }
  unset KSU_HAS_HOT_INSTALL
  . "$1/customize.sh"
' sh "$HOT_NEW" 2>&1)
assert_contains "$HOT_OUT" "热更新" "customize.sh 应走热更新回退"
assert_eq "$(cat "$HOT_ACTIVE/bin/arcfox-charge")" "new-cli" "热更新应同步 bin"
assert_eq "$(cat "$HOT_ACTIVE/webroot/index.html")" "new-web" "热更新应同步 webroot"
assert_eq "$(cat "$HOT_ACTIVE/module.prop")" "new-module.prop" "热更新应同步 module.prop"
[ -f "$HOT_MARK" ] || fail "热更新应运行 hotinstall.sh"

# 14d. customize.sh 在支持官方热安装时导出请求；system/ 变化时不请求
HOT2_OUT=$(MODPATH="$HOT_NEW" ARCFOX_CHARGE_ACTIVE_MODULE_DIR="$HOT_ACTIVE" KSU_HAS_HOT_INSTALL=true "$SH" -c '
  ui_print() { echo "$1"; }
  set_perm() { :; }
  set_perm_recursive() { :; }
  . "$1/customize.sh"
  echo "REQ=$MODULE_HOT_INSTALL_REQUEST"
  echo "RUN=$MODULE_HOT_RUN_SCRIPT"
' sh "$HOT_NEW" 2>&1)
assert_contains "$HOT2_OUT" "REQ=true" "应请求官方热安装"
assert_contains "$HOT2_OUT" "RUN=hotinstall.sh" "应声明热安装脚本"
HOT_BAD="$HOT_TMP/update-bad/arcfox-charge"
mkdir -p "$HOT_TMP/update-bad"
cp -a "$HOT_NEW" "$HOT_BAD"
echo changed > "$HOT_BAD/system/bin/arcfox-charge"
HOT3_OUT=$(MODPATH="$HOT_BAD" ARCFOX_CHARGE_ACTIVE_MODULE_DIR="$HOT_ACTIVE" KSU_HAS_HOT_INSTALL=true "$SH" -c '
  ui_print() { echo "$1"; }
  set_perm() { :; }
  set_perm_recursive() { :; }
  . "$1/customize.sh"
  echo "REQ=$MODULE_HOT_INSTALL_REQUEST"
' sh "$HOT_BAD" 2>&1)
assert_contains "$HOT3_OUT" "system/ 有变化" "system 变化时应提示重启"
if printf '%s' "$HOT3_OUT" | grep -q 'REQ=true'; then
  fail "system 变化时不应请求官方热安装"
fi

# 14e. hotinstall.sh --finish 清理待更新标记和 modules_update 副本
FINISH_TMP="$TMP/finish"
FINISH_ACTIVE="$FINISH_TMP/modules/arcfox-charge"
FINISH_UPDATE="$FINISH_TMP/modules_update/arcfox-charge"
mkdir -p "$FINISH_ACTIVE" "$FINISH_UPDATE"
: > "$FINISH_ACTIVE/update"
echo x > "$FINISH_UPDATE/module.prop"
if ! "$SH" "$ROOT/hotinstall.sh" --finish 999999 "$FINISH_ACTIVE" "$FINISH_UPDATE" > "$TMP/out" 2>&1; then
  cat "$TMP/out" >&2
  fail "hotinstall.sh --finish 失败"
fi
[ ! -e "$FINISH_ACTIVE/update" ] || fail "--finish 应清除 update 标记"
[ ! -d "$FINISH_UPDATE" ] || fail "--finish 应删除 modules_update 副本"

# 15. uninstall 清理：清停充投票、删数据目录、不碰原生上限
set_cap 80
run_ok apply
echo 0 > "$FCD"
if ! "$SH" "$UNINSTALL" > "$TMP/out" 2>&1; then
  cat "$TMP/out" >&2
  fail "uninstall.sh 失败"
fi
assert_eq "$(cat "$FCD")" "0" "uninstall 后应允许充电"
[ ! -d "$DATA" ] || fail "uninstall 应删除数据目录"
assert_eq "$(cat "$UPPER")" "55" "uninstall 不应修改 upper_limit"

# 16. 维护性充满（自动校准）
USB="$SYSROOT/sys/class/power_supply/usb"
WLS="$SYSROOT/sys/class/power_supply/wireless"
echo -1 > "$UPPER"
echo -1 > "$LOWER"
echo 0 > "$FCD"
echo 0 > "$USB/online"
echo 0 > "$WLS/online"
echo 250 > "$BATT/temp"

NOW=1800000000
export ARCFOX_CHARGE_NOW="$NOW"
set_cap 50
run_ok set 60 58
assert_eq "$(cfg_value CALIBRATE_DAYS)" "30" "维护性充满默认保存 30 天"
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" LAST_FULL_TS)" "1800000000" "首次应用记录充满计时基准"
assert_eq "$(state_value "$STATE" LAST_FULL_AGE_DAYS)" "0" "初始充满计时天数为 0"
assert_eq "$(state_value "$STATE" CALIBRATION_DUE)" "0" "初始化后未到期"
assert_eq "$(state_value "$STATE" CALIBRATION_ACTIVE)" "0" "初始化后未执行"
assert_eq "$(cat "$FCD")" "0" "50% 允许充电"

# 普通充电到 100% 会刷新“上次充满”时间，不触发维护流程
NOW=$((NOW + 5 * 86400)); export ARCFOX_CHARGE_NOW="$NOW"
set_cap 100
run_ok apply
assert_eq "$(cat "$FCD")" "1" "非维护模式到 100% 应按上限停充"
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" LAST_FULL_TS)" "$NOW" "普通到 100% 刷新上次充满时间"
assert_eq "$(state_value "$STATE" LAST_FULL_AGE_DAYS)" "0" "刷新后天数为 0"
assert_eq "$(state_value "$STATE" CALIBRATION_DUE)" "0" "刷新后未到期"
LAST_BEFORE=$(state_value "$STATE" LAST_FULL_TS)

# 超过 30 天：忽略上限允许充电，决策原因标为 calibration
NOW=$((NOW + 30 * 86400)); export ARCFOX_CHARGE_NOW="$NOW"
set_cap 70
run_ok apply
assert_eq "$(cat "$FCD")" "0" "维护性充满到期后忽略上限允许充电"
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" CALIBRATION_DUE)" "1" "超过 30 天标记到期"
assert_eq "$(state_value "$STATE" CALIBRATION_ACTIVE)" "1" "到期且非旁路时执行维护性充满"
assert_eq "$(state_value "$STATE" CALIBRATION_HOLD)" "0" "未到 100% 时未进入收尾"
assert_eq "$(state_value "$STATE" DECISION)" "allow" "维护性充满决策为允许充电"
assert_eq "$(state_value "$STATE" DECISION_REASON)" "calibration" "维护性充满决策原因 calibration"

# 到 100% 后保持收尾 20 分钟；期间不提前停充，也不更新计时
echo 1 > "$USB/online"
echo 100000 > "$USB/current_now"
set_cap 100
run_ok apply
assert_eq "$(cat "$FCD")" "0" "达到 100% 收尾期间仍允许充电"
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" CALIBRATION_HOLD)" "1" "到 100% 后进入收尾"
assert_eq "$(state_value "$STATE" CALIBRATION_ACTIVE)" "1" "收尾期间仍为维护状态"
assert_eq "$(state_value "$STATE" LAST_FULL_TS)" "$LAST_BEFORE" "收尾完成前不更新充满时间"

NOW=$((NOW + 1199)); export ARCFOX_CHARGE_NOW="$NOW"
run_ok apply
assert_eq "$(cat "$FCD")" "0" "收尾未满 20 分钟继续允许充电"
run_ok state
assert_eq "$(state_value "$OUT" CALIBRATION_HOLD)" "1" "收尾未满仍保持 HOLD=1"
assert_eq "$(state_value "$OUT" LAST_FULL_TS)" "$LAST_BEFORE" "收尾未满不更新充满时间"

NOW=$((NOW + 1)); export ARCFOX_CHARGE_NOW="$NOW"
run_ok apply
assert_eq "$(cat "$FCD")" "1" "收尾完成后恢复上限停充"
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" CALIBRATION_DUE)" "0" "完成后清除到期"
assert_eq "$(state_value "$STATE" CALIBRATION_ACTIVE)" "0" "完成后退出维护状态"
assert_eq "$(state_value "$STATE" CALIBRATION_HOLD)" "0" "完成后清除收尾状态"
assert_eq "$(state_value "$STATE" LAST_FULL_TS)" "$NOW" "完成后记录充满时间"
LAST_BEFORE=$(state_value "$STATE" LAST_FULL_TS)

# 到 100% 时拔电（输入离线）也视为完成
echo 0 > "$USB/online"
NOW=$((NOW + 30 * 86400)); export ARCFOX_CHARGE_NOW="$NOW"
set_cap 90
run_ok apply
assert_eq "$(cat "$FCD")" "0" "再次到期允许充电"
run_ok state
assert_eq "$(state_value "$OUT" CALIBRATION_ACTIVE)" "1" "再次到期执行维护性充满"
assert_eq "$(state_value "$OUT" LAST_FULL_TS)" "$LAST_BEFORE" "未充满不更新时间"
set_cap 100
run_ok apply
assert_eq "$(cat "$FCD")" "1" "拔电完成收尾后按上限停充"
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" CALIBRATION_DUE)" "0" "拔电完成清除到期"
assert_eq "$(state_value "$STATE" CALIBRATION_ACTIVE)" "0" "拔电完成退出维护"
assert_eq "$(state_value "$STATE" CALIBRATION_HOLD)" "0" "拔电完成清除收尾"
assert_eq "$(state_value "$STATE" LAST_FULL_TS)" "$NOW" "拔电完成记录充满时间"

# 旁路期间不执行，语义保持一致；关闭旁路后继续到期状态
NOW=$((NOW + 30 * 86400)); export ARCFOX_CHARGE_NOW="$NOW"
set_cap 80
run_ok bypass on
assert_eq "$(cat "$FCD")" "1" "旁路期间到期仍保持停充"
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" CALIBRATION_DUE)" "1" "旁路期间仍标记到期"
assert_eq "$(state_value "$STATE" CALIBRATION_ACTIVE)" "0" "旁路期间不执行维护性充满"
run_ok bypass off
assert_eq "$(cat "$FCD")" "0" "关闭旁路后恢复维护性充满允许充电"
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" CALIBRATION_ACTIVE)" "1" "关闭旁路后继续执行到期维护"
assert_eq "$(state_value "$STATE" DECISION_REASON)" "calibration" "关闭旁路后原因 calibration"

# 无充电上限时不需要维护性充满，但保留到期标记
run_ok set off
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" PAUSE_CAPACITY)" "off" "关闭上限"
assert_eq "$(state_value "$STATE" CALIBRATION_DUE)" "1" "无上限时仍标记到期"
assert_eq "$(state_value "$STATE" CALIBRATION_ACTIVE)" "0" "无上限时不执行维护覆盖"
assert_eq "$(cat "$FCD")" "0" "无上限时允许充电"
run_ok set 60 58
run_ok state
assert_eq "$(state_value "$OUT" CALIBRATION_ACTIVE)" "1" "重新设置上限后继续到期维护"

# 原厂 upper_limit 只提示，不修改
echo 80 > "$UPPER"
run_ok apply
assert_eq "$(cat "$UPPER")" "80" "维护性充满不应修改 upper_limit"
run_ok state
assert_eq "$(state_value "$OUT" CALIBRATION_BLOCKED)" "1" "原厂上限设置时标记拦截提示"
run_ok status
assert_contains "$OUT" "维护性充满已到期，但 Moto 原厂 upper_limit=80" "status 提示维护性充满被原厂上限拦截"
echo -1 > "$UPPER"
run_ok state
assert_eq "$(state_value "$OUT" CALIBRATION_BLOCKED)" "0" "upper_limit 恢复 -1 后清除拦截标记"

# CLI calibrate 开关与校验
run_ok calibrate off
assert_eq "$(cfg_value CALIBRATE_DAYS)" "off" "calibrate off 保存 off"
run_ok state
STATE="$OUT"
assert_eq "$(state_value "$STATE" CALIBRATE_DAYS)" "off" "state CALIBRATE_DAYS=off"
assert_eq "$(state_value "$STATE" CALIBRATION_DUE)" "0" "关闭后不标记到期"
assert_eq "$(state_value "$STATE" CALIBRATION_ACTIVE)" "0" "关闭后不执行维护"
run_ok calibrate on 45
assert_eq "$(cfg_value CALIBRATE_DAYS)" "45" "calibrate on 45 保存 45"
run_ok state
assert_eq "$(state_value "$OUT" CALIBRATE_DAYS)" "45" "state 显示 45 天周期"
assert_eq "$(state_value "$OUT" CALIBRATION_DUE)" "0" "45 天周期下 30 天未到期"
run_ok calibrate on
assert_eq "$(cfg_value CALIBRATE_DAYS)" "45" "calibrate on 无天数时沿用当前周期"
run_fail calibrate on 0
assert_contains "$OUT" "错误" "维护周期 0 非法"
run_fail calibrate on 366
assert_contains "$OUT" "错误" "维护周期超过 365 非法"
run_fail calibrate on abc
assert_contains "$OUT" "错误" "维护周期非数字非法"
run_fail calibrate off 30
assert_contains "$OUT" "错误" "关闭维护性充满时不能指定天数"
run_fail calibrate
assert_contains "$OUT" "错误" "calibrate 缺参数"
run_fail calibrate maybe
assert_contains "$OUT" "错误" "calibrate 动作非法"

# 恢复缺省周期
run_ok calibrate on 30
assert_eq "$(cfg_value CALIBRATE_DAYS)" "30" "维护性充满周期恢复 30 天"
unset ARCFOX_CHARGE_NOW

echo "PASS: arcfox-charge 模块逻辑测试全部通过"
