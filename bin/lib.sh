#!/system/bin/sh
# arcfox-charge 公共函数库。
# 调用方必须先设置 MODDIR（模块根目录）。
# 其余路径可通过环境变量覆盖，便于在主机上做 fake sysfs 测试。

: "${MODDIR:?MODDIR 未设置}"
: "${DATA_DIR:=${ARCFOX_CHARGE_DATA_DIR:-/data/adb/arcfox-charge}}"
: "${SYS_ROOT:=${ARCFOX_CHARGE_SYS_ROOT:-}}"
: "${TEST_MODE:=${ARCFOX_CHARGE_TEST:-0}}"

CONF="$DATA_DIR/config"
LOG="$DATA_DIR/daemon.log"
PIDFILE="$DATA_DIR/daemon.pid"
FORCE_STATE="$DATA_DIR/force_applied"

UPPER="$SYS_ROOT/sys/module/qpnp_adaptive_charge/parameters/upper_limit"
LOWER="$SYS_ROOT/sys/module/qpnp_adaptive_charge/parameters/lower_limit"
BLOCKING="$SYS_ROOT/sys/module/qpnp_adaptive_charge/parameters/blocking"

BATT="$SYS_ROOT/sys/class/power_supply/battery"
FCD="$BATT/device/force_charging_disable"
FCE="$BATT/device/force_charging_enable"
FCS="$BATT/device/force_charger_suspend"
USB="$SYS_ROOT/sys/class/power_supply/usb"
WLS="$SYS_ROOT/sys/class/power_supply/wireless"
CHG="$SYS_ROOT/sys/class/power_supply/charger"

MIN_PAUSE=30
MAX_PAUSE=100
MIN_RESUME=15
MAX_RESUME=99
DEFAULT_MARGIN=2
MIN_BYPASS_MIN=5
MAX_BYPASS_MIN=50
BYPASS_MIN_HYST=2
RENEGO_INPUT_MAX_UA=20000
RENEGO_BATT_DISCHARGE_UA=50000
RENEGO_COOLDOWN=45
RENEGO_DELAY=2

log() {
  mkdir -p "$DATA_DIR" 2>/dev/null
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$*" >> "$LOG" 2>/dev/null
}

ensure_data() {
  mkdir -p "$DATA_DIR" 2>/dev/null || return 1
  chmod 700 "$DATA_DIR" 2>/dev/null
  if [ ! -f "$CONF" ]; then
    {
      echo "# arcfox-charge 配置"
      echo "# PAUSE_CAPACITY=off 或 ${MIN_PAUSE}-${MAX_PAUSE}（达到即停充）"
      echo "PAUSE_CAPACITY=off"
      echo "# RESUME_CAPACITY=off 或 ${MIN_RESUME}-${MAX_RESUME}（降到该值恢复，必须小于 PAUSE_CAPACITY）"
      echo "RESUME_CAPACITY=off"
      echo "# BYPASS=1 强制停充（保留外部供电）；0 按 PAUSE/RESUME 控制"
      echo "BYPASS=0"
      echo "# BYPASS_MIN: 旁路开启时电量降到该值以下临时允许充电（${MIN_BYPASS_MIN}-${MAX_BYPASS_MIN}%）"
      echo "BYPASS_MIN=20"
    } > "$CONF" 2>/dev/null || return 1
    chmod 600 "$CONF" 2>/dev/null
  fi
  return 0
}

get_cfg() {
  local key
  key=$1
  [ -f "$CONF" ] || return 0
  grep -E "^${key}=" "$CONF" 2>/dev/null | tail -n 1 | cut -d= -f2- \
    | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' 2>/dev/null
}

# 输出规范化后的暂停上限：off 或 MIN_PAUSE..MAX_PAUSE；无效返回 1。
normalize_pause() {
  local value n
  value=$1
  case "$value" in
    off|OFF|-1) echo off; return 0 ;;
  esac
  n=$(printf '%s' "$value" | sed 's/^0*//')
  [ -n "$n" ] || n=0
  case "$n" in
    *[!0-9]*) return 1 ;;
  esac
  [ "$n" -ge "$MIN_PAUSE" ] 2>/dev/null && [ "$n" -le "$MAX_PAUSE" ] 2>/dev/null \
    || return 1
  echo "$n"
}

# 输出规范化后的恢复阈值：off 或 MIN_RESUME..MAX_RESUME；无效返回 1。
normalize_resume() {
  local value n
  value=$1
  case "$value" in
    off|OFF|-1) echo off; return 0 ;;
  esac
  n=$(printf '%s' "$value" | sed 's/^0*//')
  [ -n "$n" ] || n=0
  case "$n" in
    *[!0-9]*) return 1 ;;
  esac
  [ "$n" -ge "$MIN_RESUME" ] 2>/dev/null && [ "$n" -le "$MAX_RESUME" ] 2>/dev/null \
    || return 1
  echo "$n"
}

default_resume_for_pause() {
  local p r
  p=$1
  r=$((p - DEFAULT_MARGIN))
  [ "$r" -ge "$MIN_RESUME" ] || r=$MIN_RESUME
  [ "$r" -lt "$p" ] || r=$((p - 1))
  echo "$r"
}

# 输出规范化后的旁路低电保护阈值：MIN_BYPASS_MIN..MAX_BYPASS_MIN；无效返回 1。
normalize_bypass_min() {
  local value n
  value=$1
  n=$(printf '%s' "$value" | sed 's/^0*//')
  [ -n "$n" ] || n=0
  case "$n" in
    *[!0-9]*) return 1 ;;
  esac
  [ "$n" -ge "$MIN_BYPASS_MIN" ] 2>/dev/null && [ "$n" -le "$MAX_BYPASS_MIN" ] 2>/dev/null \
    || return 1
  echo "$n"
}

load_config() {
  local p r b
  # 兼容 v0.1 的 LIMIT 键；新配置使用 PAUSE_CAPACITY/RESUME_CAPACITY。
  p=$(get_cfg PAUSE_CAPACITY)
  [ -n "$p" ] || p=$(get_cfg LIMIT)
  [ -n "$p" ] || p=off
  PAUSE_CAPACITY=$(normalize_pause "$p") || PAUSE_CAPACITY=off

  if [ "$PAUSE_CAPACITY" = off ]; then
    RESUME_CAPACITY=off
  else
    r=$(get_cfg RESUME_CAPACITY)
    r=$(normalize_resume "$r") || r=off
    if [ "$r" = off ] || [ "$r" -ge "$PAUSE_CAPACITY" ]; then
      r=$(default_resume_for_pause "$PAUSE_CAPACITY")
    fi
    RESUME_CAPACITY=$r
  fi

  BYPASS=$(get_cfg BYPASS)
  [ "$BYPASS" = 1 ] || BYPASS=0

  b=$(get_cfg BYPASS_MIN)
  if [ -n "$b" ]; then
    b=$(normalize_bypass_min "$b") || b=20
  else
    b=20
  fi
  BYPASS_MIN=$b
}

save_config() {
  ensure_data || return 1
  {
    echo "# arcfox-charge 配置"
    echo "# PAUSE_CAPACITY=off 或 ${MIN_PAUSE}-${MAX_PAUSE}（达到即停充）"
    echo "PAUSE_CAPACITY=$PAUSE_CAPACITY"
    echo "# RESUME_CAPACITY=off 或 ${MIN_RESUME}-${MAX_RESUME}（降到该值恢复，必须小于 PAUSE_CAPACITY）"
    echo "RESUME_CAPACITY=$RESUME_CAPACITY"
    echo "# BYPASS=1 强制停充（保留外部供电）；0 按 PAUSE/RESUME 控制"
    echo "BYPASS=$BYPASS"
    echo "# BYPASS_MIN: 旁路开启时电量降到该值以下临时允许充电（${MIN_BYPASS_MIN}-${MAX_BYPASS_MIN}%）"
    echo "BYPASS_MIN=$BYPASS_MIN"
  } > "$CONF.tmp" 2>/dev/null || return 1
  chmod 600 "$CONF.tmp" 2>/dev/null
  mv "$CONF.tmp" "$CONF" 2>/dev/null || return 1
  return 0
}

capacity() {
  local c
  c=$(cat "$BATT/capacity" 2>/dev/null)
  case "$c" in
    ''|*[!0-9]*) return 1 ;;
  esac
  [ "$c" -ge 0 ] 2>/dev/null && [ "$c" -le 100 ] 2>/dev/null || return 1
  echo "$c"
}

# 输出期望的 force_charging_disable 值（0/1）；当前无法判断时返回 1。
# 逻辑借鉴 ACC 的 pause_capacity / resume_capacity：
#   capacity >= PAUSE 时停充；停充后保持到 capacity <= RESUME 才恢复。
desired_force() {
  local cap last
  if [ "$BYPASS" = 1 ]; then
    # 低电保护：先允许充电到 BYPASS_MIN + 2%，再恢复旁路；用 force 状态做回差。
    cap=$(capacity) || { echo 1; return 0; }
    last=$(cat "$FORCE_STATE" 2>/dev/null)
    case "$last" in 0|1) ;; *) last=0 ;; esac
    if [ "$cap" -le "$BYPASS_MIN" ]; then
      echo 0
      return 0
    fi
    if [ "$last" = 0 ] && [ "$cap" -lt $((BYPASS_MIN + BYPASS_MIN_HYST)) ]; then
      echo 0
      return 0
    fi
    echo 1
    return 0
  fi
  if [ "$PAUSE_CAPACITY" = off ]; then
    echo 0
    return 0
  fi
  cap=$(capacity) || return 1
  last=$(cat "$FORCE_STATE" 2>/dev/null)
  case "$last" in 0|1) ;; *) last=0 ;; esac
  if [ "$cap" -ge "$PAUSE_CAPACITY" ]; then
    echo 1
  elif [ "$last" = 1 ] && [ "$cap" -gt "$RESUME_CAPACITY" ]; then
    echo 1
  else
    echo 0
  fi
  return 0
}

apply_force() {
  local want last
  [ -e "$FCD" ] || return 2
  want=$(desired_force) || return 3
  last=$(cat "$FORCE_STATE" 2>/dev/null)
  case "$last" in 0|1) ;; *) last=unset ;; esac
  if [ "$want" != "$last" ]; then
    if echo "$want" > "$FCD" 2>/dev/null; then
      echo "$want" > "$FORCE_STATE" 2>/dev/null
      log "force_charging_disable=$want（之前=$last）"
      return 0
    fi
    log "写入 force_charging_disable=$want 失败"
    return 1
  fi
  return 0
}

# 输出所有在线输入源（USB/无线）的输入电流之和（uA）。
# 离线源即使 current_now 有残留值也不计入。
input_current_sum() {
  local online cur total=0
  online=$(cat "$USB/online" 2>/dev/null)
  if [ "$online" = 1 ]; then
    cur=$(cat "$USB/current_now" 2>/dev/null)
    case "$cur" in ''|*[!0-9]*) ;; *) total=$((total + cur)) ;; esac
  fi
  online=$(cat "$WLS/online" 2>/dev/null)
  if [ "$online" = 1 ]; then
    cur=$(cat "$WLS/current_now" 2>/dev/null)
    case "$cur" in ''|*[!0-9]*) ;; *) total=$((total + cur)) ;; esac
  fi
  echo "$total"
}

input_online_any() {
  [ "$(cat "$USB/online" 2>/dev/null)" = 1 ] && return 0
  [ "$(cat "$WLS/online" 2>/dev/null)" = 1 ] && return 0
  return 1
}

# 停充期间是否出现“输入在线但输入电流几乎为 0，且电池在放电”。
# 这是 Moto/QTI 在带载切换 CHG_DISABLE 后输入路径没有接上的表现。
input_renegotiation_needed() {
  local fcs force total batt
  [ -e "$FCS" ] || return 1
  fcs=$(cat "$FCS" 2>/dev/null)
  [ "$fcs" = 0 ] || return 1
  force=$(cat "$FORCE_STATE" 2>/dev/null)
  [ "$force" = 1 ] || return 1
  input_online_any || return 1
  total=$(input_current_sum 2>/dev/null)
  case "$total" in ''|*[!0-9]*) return 1 ;; esac
  [ "$total" -lt "$RENEGO_INPUT_MAX_UA" ] 2>/dev/null || return 1
  batt=$(cat "$BATT/current_now" 2>/dev/null)
  case "$batt" in ''|*[!0-9-]*) return 1 ;; esac
  [ "$batt" -le "-$RENEGO_BATT_DISCHARGE_UA" ] 2>/dev/null || return 1
  return 0
}

# 用 force_charger_suspend 1→0 模拟一次重插，让充电输入重新协商。
# 原值必须为 0；2 秒后由独立子 shell 恢复 0，避免守护进程退出时长期挂起输入。
renegotiate_input() {
  local fcs
  [ -e "$FCS" ] || return 1
  fcs=$(cat "$FCS" 2>/dev/null)
  [ "$fcs" = 0 ] || return 1
  echo 1 > "$FCS" 2>/dev/null || return 1
  log "输入重协商: force_charger_suspend=1"
  ( sleep "$RENEGO_DELAY"; echo 0 > "$FCS" 2>/dev/null; log "输入重协商完成: force_charger_suspend=0" ) &
  return 0
}

apply_all() {
  load_config
  apply_force
}

daemon_pid() {
  local pid
  [ -f "$PIDFILE" ] || return 1
  pid=$(cat "$PIDFILE" 2>/dev/null)
  case "$pid" in
    ''|*[!0-9]*) return 1 ;;
  esac
  kill -0 "$pid" 2>/dev/null || return 1
  if [ -r "/proc/$pid/cmdline" ]; then
    grep -aq 'arcfox-charged' "/proc/$pid/cmdline" 2>/dev/null || return 1
  fi
  echo "$pid"
  return 0
}

daemon_running() {
  daemon_pid >/dev/null 2>&1
}

daemon_start() {
  if daemon_running; then
    echo "守护进程已在运行 (pid $(daemon_pid))"
    return 0
  fi
  ensure_data || return 1
  nohup sh "$MODDIR/bin/arcfox-charged" >/dev/null 2>&1 < /dev/null &
  echo "$!" > "$PIDFILE" 2>/dev/null
  sleep 1
  if daemon_running; then
    echo "守护进程已启动 (pid $(daemon_pid))"
    return 0
  fi
  rm -f "$PIDFILE" 2>/dev/null
  echo "守护进程启动失败"
  return 1
}

daemon_stop() {
  local pid i
  pid=$(daemon_pid 2>/dev/null)
  if [ -z "$pid" ]; then
    rm -f "$PIDFILE" 2>/dev/null
    echo "守护进程未运行"
    return 0
  fi
  kill "$pid" 2>/dev/null
  i=0
  while [ "$i" -lt 5 ]; do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
    i=$((i + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null
  fi
  rm -f "$PIDFILE" 2>/dev/null
  echo "守护进程已停止"
  return 0
}

daemon_status() {
  if daemon_running; then
    echo "守护进程运行中 (pid $(daemon_pid))"
  else
    echo "守护进程未运行"
  fi
}

read_file_or_unknown() {
  local f
  f=$1
  if [ -r "$f" ]; then
    cat "$f" 2>/dev/null || echo "?"
  else
    echo "?"
  fi
}

status() {
  local cap st cur usb wls chg upper lower blocking fce fcs force_state want
  load_config
  cap=$(capacity 2>/dev/null || echo "?")
  st=$(read_file_or_unknown "$BATT/status")
  cur=$(read_file_or_unknown "$BATT/current_now")
  usb=$(read_file_or_unknown "$USB/online")
  wls=$(read_file_or_unknown "$WLS/online")
  chg=$(read_file_or_unknown "$CHG/online")
  upper=$(read_file_or_unknown "$UPPER")
  lower=$(read_file_or_unknown "$LOWER")
  blocking=$(read_file_or_unknown "$BLOCKING")
  fce=$(read_file_or_unknown "$FCE")
  fcs=$(read_file_or_unknown "$FCS")
  force_state=$(cat "$FORCE_STATE" 2>/dev/null)
  [ -n "$force_state" ] || force_state="未记录/本 boot 尚未写入"

  echo "配置: PAUSE_CAPACITY=$PAUSE_CAPACITY RESUME_CAPACITY=$RESUME_CAPACITY BYPASS=$BYPASS BYPASS_MIN=$BYPASS_MIN"
  echo "电池: capacity=${cap}% status=$st current=${cur}uA"
  echo "供电: usb_online=$usb wireless_online=$wls charger_online=$chg"
  echo "Moto 原生上限: upper_limit=$upper lower_limit=$lower blocking=$blocking"
  echo "旁路开关: force_charging_disable（只写节点），本模块应用记录=$force_state"
  echo "其它开关: force_charging_enable=$fce force_charger_suspend=$fcs"

  if want=$(desired_force 2>/dev/null); then
    if [ "$want" = 1 ]; then
      echo "当前决策: 停充（保留外部供电）"
    elif [ "$BYPASS" = 1 ]; then
      echo "当前决策: 旁路低电保护，允许充电"
    else
      echo "当前决策: 允许充电"
    fi
  else
    echo "当前决策: 电量暂不可读，暂不改变停充状态"
  fi
  if [ "$BYPASS" = 1 ] && [ "${want:-}" = 0 ]; then
    echo "旁路低电保护: 已触发（电量 <= ${BYPASS_MIN}%，允许充电至 $((BYPASS_MIN + BYPASS_MIN_HYST))%）"
  fi

  case "$upper" in
    ''|-1|'?') ;;
    *)
      echo "注意: Moto 原生 upper_limit=$upper 非 -1；本模块不修改它。若当前电量高于 $upper 且 lower_limit=-1，Moto 可能暂停外部输入并放电到 $upper。"
      ;;
  esac
  case "$lower" in
    ''|-1|'?') ;;
    *) echo "注意: Moto 原生 lower_limit=$lower 非 -1（手动模式只挂起输入，不旁路）。" ;;
  esac
  [ "$fce" = 1 ] && echo "警告: force_charging_enable=1 会覆盖模块的停充投票。"
  [ "$fcs" = 1 ] && echo "警告: force_charger_suspend=1 会切断充电输入。"

  if [ "$TEST_MODE" != 1 ] && command -v dumpsys >/dev/null 2>&1; then
    echo "dumpsys:"
    dumpsys battery 2>/dev/null | grep -E 'AC powered:|USB powered:|Wireless powered:|status:|level:|AdaptiveCharging:' || true
    echo "dmesg:"
    dmesg 2>/dev/null | grep -E 'mmi_configure_charger' | tail -n 2 || true
  fi
  return 0
}

# 给 WebUI 使用的稳定 key=value 输出，避免解析中文说明。
print_state() {
  local cap force_state running decision want updated_at bypass_min_active
  load_config
  cap=$(capacity 2>/dev/null)
  [ -n "$cap" ] || cap=unknown
  force_state=$(cat "$FORCE_STATE" 2>/dev/null)
  if [ -n "$force_state" ]; then
    :
  else
    force_state=unknown
  fi
  if daemon_running; then running=1; else running=0; fi
  if want=$(desired_force 2>/dev/null); then
    if [ "$want" = 1 ]; then decision=stop; else decision=allow; fi
  else
    decision=unknown
  fi
  bypass_min_active=0
  if [ "$BYPASS" = 1 ] && [ "${want:-}" = 0 ]; then
    bypass_min_active=1
  fi

  updated_at=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)

  echo "UPDATED_AT=$updated_at"
  echo "PAUSE_CAPACITY=$PAUSE_CAPACITY"
  echo "RESUME_CAPACITY=$RESUME_CAPACITY"
  echo "BYPASS=$BYPASS"
  echo "BYPASS_MIN=$BYPASS_MIN"
  echo "BYPASS_MIN_ACTIVE=$bypass_min_active"
  echo "BATTERY_CAPACITY=$cap"
  echo "BATTERY_STATUS=$(read_file_or_unknown "$BATT/status")"
  echo "BATTERY_CURRENT=$(read_file_or_unknown "$BATT/current_now")"
  echo "BATTERY_VOLTAGE=$(read_file_or_unknown "$BATT/voltage_now")"
  echo "BATTERY_TEMP=$(read_file_or_unknown "$BATT/temp")"
  echo "USB_ONLINE=$(read_file_or_unknown "$USB/online")"
  echo "USB_CURRENT=$(read_file_or_unknown "$USB/current_now")"
  echo "USB_VOLTAGE=$(read_file_or_unknown "$USB/voltage_now")"
  echo "WIRELESS_ONLINE=$(read_file_or_unknown "$WLS/online")"
  echo "WIRELESS_CURRENT=$(read_file_or_unknown "$WLS/current_now")"
  echo "WIRELESS_VOLTAGE=$(read_file_or_unknown "$WLS/voltage_now")"
  echo "UPPER_LIMIT=$(read_file_or_unknown "$UPPER")"
  echo "LOWER_LIMIT=$(read_file_or_unknown "$LOWER")"
  echo "BLOCKING=$(read_file_or_unknown "$BLOCKING")"
  echo "FORCE_APPLIED=$force_state"
  echo "FORCE_ENABLE=$(read_file_or_unknown "$FCE")"
  echo "FORCE_SUSPEND=$(read_file_or_unknown "$FCS")"
  echo "DAEMON_RUNNING=$running"
  echo "DECISION=$decision"
  return 0
}

print_usage() {
  cat <<EOF
用法: arcfox-charge <命令> [参数]

  status                 显示当前配置、电量、供电与内核状态
  state                  输出 key=value 状态（供 WebUI/脚本读取）
  set <off|暂停电量 [恢复电量]>
                         设置充电上限。暂停电量 ${MIN_PAUSE}-${MAX_PAUSE}；
                         恢复电量 ${MIN_RESUME}-${MAX_RESUME} 且必须小于暂停电量；
                         只给一个数值时恢复电量默认为暂停电量-${DEFAULT_MARGIN}。
  off                    关闭充电上限（保留旁路开关）
  bypass on|off          立即开启/关闭旁路（停充、保留外部供电）
  bypass-min <5-50>      设置旁路低电保护阈值（默认 20%）
  apply                  立即应用当前配置
  daemon status|start|stop|restart
                         查看或管理后台守护进程
  log [行数]             查看最近的守护日志（默认 30 行）
  help                   显示本帮助

说明:
  - 本模块只操作 Moto 的 force_charging_disable 停充开关，不修改
    qpnp_adaptive_charge 的 upper_limit/lower_limit。
  - 充电逻辑借鉴 ACC 的 pause/resume：capacity >= PAUSE 时停充，
    停充后保持到 capacity <= RESUME 才恢复。
  - BYPASS=1 时无视 PAUSE/RESUME，始终停充，直到关闭旁路；
    但电量 <= BYPASS_MIN 时临时允许充电，充到 BYPASS_MIN+2 后恢复旁路。
  - 需要 root 执行；请用 su -c 调用本命令。
EOF
}
