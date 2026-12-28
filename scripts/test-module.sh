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

# 语法检查
for f in \
  "$ROOT/bin/lib.sh" \
  "$ROOT/bin/arcfox-charge" \
  "$ROOT/bin/arcfox-charged" \
  "$ROOT/service.sh" \
  "$ROOT/action.sh" \
  "$ROOT/uninstall.sh" \
  "$ROOT/customize.sh" \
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
grep -q 'renegotiate_input' "$ROOT/bin/arcfox-charged" || fail "daemon 缺少输入重协商"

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
  "$SYSROOT/sys/class/power_supply/wireless" "$SYSROOT/sys/class/power_supply/charger"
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
assert_contains "$STATE" "UPDATED_AT=" "state 刷新时间"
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
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
echo 0 > "$BATT/current_now"
if renego_needed; then fail "电池未放电时不应请求重协商"; fi
echo -150000 > "$BATT/current_now"
echo 1 > "$FCS"
if renego_needed; then fail "force_charger_suspend=1 时不应触发重协商"; fi
echo 0 > "$FCS"
echo 1 > "$SYSROOT/sys/class/power_supply/usb/online"
echo 90000 > "$SYSROOT/sys/class/power_supply/usb/current_now"
echo 0 > "$SYSROOT/sys/class/power_supply/wireless/current_now"
if renego_needed; then fail "在线 USB 有电流时不应请求重协商"; fi
run_ok bypass off
if renego_needed; then fail "允许充电状态不应请求重协商"; fi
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

# 14. daemon start/status/stop
run_ok daemon start
run_ok daemon status
assert_contains "$OUT" "守护进程运行中" "daemon status"
run_ok daemon stop
run_ok daemon status
assert_contains "$OUT" "守护进程未运行" "daemon stop 后状态"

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

echo "PASS: arcfox-charge 模块逻辑测试全部通过"
