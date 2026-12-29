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
TEMP_STATE="$DATA_DIR/temp_state"
CAL_STATE="$DATA_DIR/calibration_state"

UPPER="$SYS_ROOT/sys/module/qpnp_adaptive_charge/parameters/upper_limit"
LOWER="$SYS_ROOT/sys/module/qpnp_adaptive_charge/parameters/lower_limit"
BLOCKING="$SYS_ROOT/sys/module/qpnp_adaptive_charge/parameters/blocking"

BATT="$SYS_ROOT/sys/class/power_supply/battery"
FCD="$BATT/device/force_charging_disable"
FCE="$BATT/device/force_charging_enable"
FCS="$BATT/device/force_charger_suspend"
USB="$SYS_ROOT/sys/class/power_supply/usb"
WLS="$SYS_ROOT/sys/class/power_supply/wireless"
WLS_LIMIT="$WLS/device/wls_input_current_limit"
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
RENEGO_LOW_INPUT_UA=200000
RENEGO_LOW_CONFIRM=2
RENEGO_LOW_WINDOW=6
RENEGO_LOW_ATTEMPTS=1
RENEGO_BATT_DISCHARGE_UA=50000
RENEGO_COOLDOWN=45
RENEGO_SETTLE_SECONDS=90
RENEGO_DELAY=2
WLIM_1000=1000
WLIM_800=800
WLIM_600=600
WLIM_450=450
WLIM_420=420
WLIM_400=400
WLIM_300=300
WLIM_200=200
WLIM_100=100
WLIM_50=50
WLIM_HOLD_SECONDS=15
MIN_TEMP_STOP=35
MAX_TEMP_STOP=55
MIN_TEMP_RESUME=30
MAX_TEMP_RESUME=54
DEFAULT_TEMP_STOP=40
DEFAULT_TEMP_RESUME=35
TEMP_MIN_GAP=2
TEMP_CONFIRM_SAMPLES=2
TEMP_MIN_STOP=60
MIN_CALIBRATE_DAYS=1
MAX_CALIBRATE_DAYS=365
DEFAULT_CALIBRATE_DAYS=30
CAL_HOLD_SECONDS=1200
CAL_FULL_REFRESH=3600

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
      echo "# TEMP_PROTECT=1 启用电池高温停充保护；0 关闭（默认关闭）"
      echo "TEMP_PROTECT=0"
      echo "# TEMP_STOP: 电池温度达到该值（°C）后停充（${MIN_TEMP_STOP}-${MAX_TEMP_STOP}）"
      echo "TEMP_STOP=40"
      echo "# TEMP_RESUME: 降到该值（°C）后恢复（${MIN_TEMP_RESUME}-${MAX_TEMP_RESUME}，需比 TEMP_STOP 低至少 ${TEMP_MIN_GAP}）"
      echo "TEMP_RESUME=35"
      echo "# CALIBRATE_DAYS: off 或 ${MIN_CALIBRATE_DAYS}-${MAX_CALIBRATE_DAYS}（多少天未到 100% 后自动维护性充满一次；默认 ${DEFAULT_CALIBRATE_DAYS}）"
      echo "CALIBRATE_DAYS=${DEFAULT_CALIBRATE_DAYS}"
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

# 输出模块版本号（module.prop 的 version 字段），供 WebUI 检测版本变化；缺失返回 1。
module_version() {
  local value
  [ -f "$MODDIR/module.prop" ] || return 1
  value=$(grep -E '^version=' "$MODDIR/module.prop" 2>/dev/null | tail -n 1 | cut -d= -f2-)
  [ -n "$value" ] || return 1
  printf '%s\n' "$value"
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

# 输出规范化后的温度停充阈值：MIN_TEMP_STOP..MAX_TEMP_STOP；无效返回 1。
normalize_temp_stop() {
  local value n
  value=$1
  n=$(printf '%s' "$value" | sed 's/^0*//')
  [ -n "$n" ] || n=0
  case "$n" in
    *[!0-9]*) return 1 ;;
  esac
  [ "$n" -ge "$MIN_TEMP_STOP" ] 2>/dev/null && [ "$n" -le "$MAX_TEMP_STOP" ] 2>/dev/null \
    || return 1
  echo "$n"
}

# 输出规范化后的温度恢复阈值：MIN_TEMP_RESUME..MAX_TEMP_RESUME；无效返回 1。
normalize_temp_resume() {
  local value n
  value=$1
  n=$(printf '%s' "$value" | sed 's/^0*//')
  [ -n "$n" ] || n=0
  case "$n" in
    *[!0-9]*) return 1 ;;
  esac
  [ "$n" -ge "$MIN_TEMP_RESUME" ] 2>/dev/null && [ "$n" -le "$MAX_TEMP_RESUME" ] 2>/dev/null \
    || return 1
  echo "$n"
}

# 温度停充阈值对应的默认恢复阈值（低 5°C，且不低于 MIN_TEMP_RESUME、至少保持 TEMP_MIN_GAP 的差值）。
default_resume_for_temp_stop() {
  local stop r
  stop=$1
  r=$((stop - 5))
  [ "$r" -ge "$MIN_TEMP_RESUME" ] || r=$MIN_TEMP_RESUME
  [ $((stop - r)) -ge "$TEMP_MIN_GAP" ] || r=$((stop - TEMP_MIN_GAP))
  echo "$r"
}

# 输出规范化后的维护性充满周期：off 或 MIN_CALIBRATE_DAYS..MAX_CALIBRATE_DAYS；无效返回 1。
normalize_calibrate_days() {
  local value n
  value=$1
  case "$value" in
    off|OFF|-1|0) echo off; return 0 ;;
  esac
  n=$(printf '%s' "$value" | sed 's/^0*//')
  [ -n "$n" ] || n=0
  case "$n" in
    *[!0-9]*) return 1 ;;
  esac
  [ "$n" -ge "$MIN_CALIBRATE_DAYS" ] 2>/dev/null && [ "$n" -le "$MAX_CALIBRATE_DAYS" ] 2>/dev/null \
    || return 1
  echo "$n"
}

load_config() {
  local p r b s t c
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

  TEMP_PROTECT=$(get_cfg TEMP_PROTECT)
  [ "$TEMP_PROTECT" = 1 ] || TEMP_PROTECT=0

  s=$(get_cfg TEMP_STOP)
  if [ -n "$s" ]; then
    s=$(normalize_temp_stop "$s") || s=$DEFAULT_TEMP_STOP
  else
    s=$DEFAULT_TEMP_STOP
  fi

  t=$(get_cfg TEMP_RESUME)
  if [ -n "$t" ]; then
    t=$(normalize_temp_resume "$t") || t=$DEFAULT_TEMP_RESUME
  else
    t=$DEFAULT_TEMP_RESUME
  fi
  if [ "$t" -ge "$s" ] || [ $((s - t)) -lt "$TEMP_MIN_GAP" ]; then
    t=$(default_resume_for_temp_stop "$s")
  fi
  TEMP_STOP=$s
  TEMP_RESUME=$t

  c=$(get_cfg CALIBRATE_DAYS)
  if [ -n "$c" ]; then
    c=$(normalize_calibrate_days "$c") || c=$DEFAULT_CALIBRATE_DAYS
  else
    c=$DEFAULT_CALIBRATE_DAYS
  fi
  CALIBRATE_DAYS=$c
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
    echo "# TEMP_PROTECT=1 启用电池高温停充保护；0 关闭"
    echo "TEMP_PROTECT=$TEMP_PROTECT"
    echo "# TEMP_STOP: 电池温度达到该值（°C）后停充（${MIN_TEMP_STOP}-${MAX_TEMP_STOP}）"
    echo "TEMP_STOP=$TEMP_STOP"
    echo "# TEMP_RESUME: 降到该值（°C）后恢复（${MIN_TEMP_RESUME}-${MAX_TEMP_RESUME}，需比 TEMP_STOP 低至少 ${TEMP_MIN_GAP}）"
    echo "TEMP_RESUME=$TEMP_RESUME"
    echo "# CALIBRATE_DAYS: off 或 ${MIN_CALIBRATE_DAYS}-${MAX_CALIBRATE_DAYS}（多少天未到 100% 后自动维护性充满一次；默认 ${DEFAULT_CALIBRATE_DAYS}）"
    echo "CALIBRATE_DAYS=$CALIBRATE_DAYS"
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

# 读取电池温度（0.1°C 整数）。不可读或超出合理范围时返回 1。
battery_temp_tenths() {
  local v digits
  v=$(cat "$BATT/temp" 2>/dev/null) || return 1
  case "$v" in
    '') return 1 ;;
    -*) digits=${v#-}; [ -n "$digits" ] || return 1 ;;
    *) digits=$v ;;
  esac
  case "$digits" in
    *[!0-9]*) return 1 ;;
  esac
  [ "$v" -ge -500 ] 2>/dev/null && [ "$v" -le 2000 ] 2>/dev/null || return 1
  echo "$v"
}

# 把 0.1°C 整数格式化成可读温度，例如 405 -> 40.5。
fmt_temp_tenths() {
  local t sign
  t=$1
  sign=""
  if [ "$t" -lt 0 ]; then
    sign="-"
    t=$((-t))
  fi
  printf '%s%d.%d' "$sign" $((t / 10)) $((t % 10))
}

temp_state_get() {
  local key line
  key=$1
  [ -f "$TEMP_STATE" ] || return 0
  line=$(grep -E "^${key}=" "$TEMP_STATE" 2>/dev/null | tail -n 1)
  [ -n "$line" ] || return 0
  printf '%s\n' "${line#*=}"
}

# 温度保护当前是否处于“因高温停充”的锁定状态。
temp_protect_active() {
  [ "${TEMP_PROTECT:-0}" = 1 ] || return 1
  [ "$(temp_state_get LATCH)" = 1 ]
}

# 仅状态变化时写盘，避免守护进程每 5 秒都写一次。
temp_state_write() {
  local latch high low since tmp content
  latch=$1
  high=$2
  low=$3
  since=$4
  content=$(printf 'LATCH=%s\nHIGH_COUNT=%s\nLOW_COUNT=%s\nSTOP_SINCE=%s' \
    "$latch" "$high" "$low" "$since")
  if [ -f "$TEMP_STATE" ] && [ "$(cat "$TEMP_STATE" 2>/dev/null)" = "$content" ]; then
    return 0
  fi
  mkdir -p "$DATA_DIR" 2>/dev/null || return 1
  tmp="$TEMP_STATE.tmp.$$"
  printf '%s\n' "$content" > "$tmp" 2>/dev/null || return 1
  chmod 600 "$tmp" 2>/dev/null
  mv "$tmp" "$TEMP_STATE" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
  return 0
}

# 温度策略状态机：每 5 秒调用一次。
# 连续 TEMP_CONFIRM_SAMPLES 次 >= TEMP_STOP 才停充；锁定后至少停 TEMP_MIN_STOP 秒，
# 且连续 TEMP_CONFIRM_SAMPLES 次 <= TEMP_RESUME 才解除。禁用时清除锁定。
temp_policy_step() {
  local latch high low since temp now stop_t resume_t
  latch=$(temp_state_get LATCH)
  case "$latch" in 0|1) ;; *) latch=0 ;; esac
  high=$(temp_state_get HIGH_COUNT)
  case "$high" in ''|*[!0-9]*) high=0 ;; esac
  low=$(temp_state_get LOW_COUNT)
  case "$low" in ''|*[!0-9]*) low=0 ;; esac
  since=$(temp_state_get STOP_SINCE)
  case "$since" in ''|*[!0-9]*) since=0 ;; esac

  if [ "${TEMP_PROTECT:-0}" != 1 ]; then
    if [ "$latch" = 1 ]; then
      log "温度保护未启用，解除温度停充"
    fi
    temp_state_write 0 0 0 0
    return 0
  fi

  stop_t=$((TEMP_STOP * 10))
  resume_t=$((TEMP_RESUME * 10))
  now=$(date +%s 2>/dev/null || echo 0)
  case "$now" in ''|*[!0-9]*) now=0 ;; esac

  if ! temp=$(battery_temp_tenths); then
    # 读不到温度时不新增停充；已经锁定的停充继续保持，避免传感器异常时反而放行充电。
    temp_state_write "$latch" 0 0 "$since"
    return 0
  fi

  if [ "$latch" = 1 ]; then
    high=0
    if [ "$now" -lt "$since" ]; then
      # 系统时间被回拨时重新计算最短停充时间，避免一直无法解除。
      since=$now
    fi
    if [ $((now - since)) -lt "$TEMP_MIN_STOP" ]; then
      low=0
    elif [ "$temp" -le "$resume_t" ]; then
      low=$((low + 1))
      if [ "$low" -ge "$TEMP_CONFIRM_SAMPLES" ]; then
        latch=0
        low=0
        since=0
        log "温度保护解除：电池 $(fmt_temp_tenths "$temp")°C <= ${TEMP_RESUME}°C，恢复按电量/旁路策略决策"
      fi
    else
      low=0
    fi
  else
    low=0
    if [ "$temp" -ge "$stop_t" ]; then
      high=$((high + 1))
      if [ "$high" -ge "$TEMP_CONFIRM_SAMPLES" ]; then
        latch=1
        high=0
        since=$now
        log "温度保护触发：电池 $(fmt_temp_tenths "$temp")°C >= ${TEMP_STOP}°C，停充（保留外部供电）"
      fi
    else
      high=0
    fi
  fi
  temp_state_write "$latch" "$high" "$low" "$since"
  return 0
}

# 当前时间戳（秒）。TEST_MODE 下可用 ARCFOX_CHARGE_NOW 注入固定时间，便于测试。
now_epoch() {
  local now=""
  if [ "$TEST_MODE" = 1 ] && [ -n "${ARCFOX_CHARGE_NOW:-}" ]; then
    now=$ARCFOX_CHARGE_NOW
  else
    now=$(date +%s 2>/dev/null || echo 0)
  fi
  case "$now" in
    ''|*[!0-9]*) now=$(date +%s 2>/dev/null || echo 0) ;;
  esac
  case "$now" in
    ''|*[!0-9]*) now=0 ;;
  esac
  echo "$now"
}

cal_state_get() {
  local key line
  key=$1
  [ -f "$CAL_STATE" ] || return 0
  line=$(grep -E "^${key}=" "$CAL_STATE" 2>/dev/null | tail -n 1)
  [ -n "$line" ] || return 0
  printf '%s\n' "${line#*=}"
}

cal_state_write() {
  local last hold logged content tmp
  last=$1
  hold=$2
  logged=$3
  content=$(printf 'LAST_FULL_TS=%s\nHOLD_SINCE=%s\nSTART_LOGGED=%s' "$last" "$hold" "$logged")
  if [ -f "$CAL_STATE" ] && [ "$(cat "$CAL_STATE" 2>/dev/null)" = "$content" ]; then
    return 0
  fi
  mkdir -p "$DATA_DIR" 2>/dev/null || return 1
  tmp="$CAL_STATE.tmp.$$"
  printf '%s\n' "$content" > "$tmp" 2>/dev/null || return 1
  chmod 600 "$tmp" 2>/dev/null
  mv "$tmp" "$CAL_STATE" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
  return 0
}

# 距上次到达 100% 是否已达到维护性充满周期。
# 需要先调用 load_config，并已有校准状态文件中的 LAST_FULL_TS。
calibration_due() {
  local days last now age
  days=${CALIBRATE_DAYS:-$DEFAULT_CALIBRATE_DAYS}
  case "$days" in
    ''|*[!0-9]*) return 1 ;;
  esac
  last=$(cal_state_get LAST_FULL_TS)
  case "$last" in
    ''|*[!0-9]*) return 1 ;;
  esac
  now=$(now_epoch)
  [ "$now" -gt 0 ] 2>/dev/null || return 1
  age=$((now - last))
  [ "$age" -ge $((days * 86400)) ] 2>/dev/null
}

# 当前是否应执行维护性充满：
# 已到期、未开启旁路（旁路期间保持“始终停充”的语义）、且设置了充电上限
# （没有上限时系统本来就会充到 100%）。
calibration_active() {
  [ "${BYPASS:-0}" = 1 ] && return 1
  [ "${PAUSE_CAPACITY:-off}" = off ] && return 1
  calibration_due
}

# 原厂 upper_limit 是否可能把维护性充满截在 100% 以下（只用于提示，不写该节点）。
calibration_blocked_by_upper() {
  local upper
  calibration_active || return 1
  upper=$(cat "$UPPER" 2>/dev/null)
  case "$upper" in
    ''|*[!0-9]*) return 1 ;;
  esac
  [ "$upper" -ge 1 ] 2>/dev/null && [ "$upper" -le 99 ] 2>/dev/null
}

# 距上次充满的整天数（向下取整）；未记录/时间不可用时返回 1。
calibration_age_days() {
  local last now age
  last=$(cal_state_get LAST_FULL_TS)
  case "$last" in
    ''|*[!0-9]*) return 1 ;;
  esac
  now=$(now_epoch)
  [ "$now" -gt 0 ] 2>/dev/null || return 1
  age=$((now - last))
  [ "$age" -ge 0 ] || age=0
  echo $((age / 86400))
}

# 维护性充满状态机：每次 apply_force 时调用一次。
# - LAST_FULL_TS 记录最近一次确认到 100% 的时间；每 CALIBRATE_DAYS 天未到 100% 时，
#   下一次插电忽略 PAUSE 上限，让系统充到 100%。
# - 到 100% 后保持 CAL_HOLD_SECONDS 秒收尾（或拔电）再记录完成，避免在 100% 但
#   充电电流仍较大时被模块提前停充。
# - 旁路开启（或未设置上限）时不执行，保持旁路语义。
# - 温度保护仍由 desired_force 优先处理；原厂 upper_limit 只提示不改写。
calibration_step() {
  local now last hold logged changed cap days due active completed age
  now=$(now_epoch)
  [ "$now" -gt 0 ] 2>/dev/null || return 0

  last=$(cal_state_get LAST_FULL_TS)
  hold=$(cal_state_get HOLD_SINCE)
  logged=$(cal_state_get START_LOGGED)
  changed=0
  case "$last" in
    ''|*[!0-9]*) last=$now; changed=1 ;;
  esac
  if [ "$last" -gt "$now" ] 2>/dev/null; then
    last=$now
    changed=1
  fi
  case "$hold" in
    ''|*[!0-9]*) hold=0 ;;
  esac
  case "$logged" in
    0|1) ;;
    *) logged=0 ;;
  esac

  cap=$(capacity 2>/dev/null || true)
  days=${CALIBRATE_DAYS:-$DEFAULT_CALIBRATE_DAYS}
  due=0
  case "$days" in
    ''|off|*[!0-9]*) ;;
    *)
      [ $((now - last)) -ge $((days * 86400)) ] 2>/dev/null && due=1
      ;;
  esac
  active=0
  if [ "$due" = 1 ] && [ "${BYPASS:-0}" != 1 ] && [ "${PAUSE_CAPACITY:-off}" != off ]; then
    active=1
  fi
  completed=0

  if [ "$active" = 1 ]; then
    if [ -n "$cap" ] && [ "$cap" = 100 ]; then
      if [ "$hold" = 0 ]; then
        hold=$now
        changed=1
        log "维护性充满: 已达到 100%，保持 $((CAL_HOLD_SECONDS / 60)) 分钟收尾"
      fi
    fi
    if [ "$hold" -gt 0 ] 2>/dev/null; then
      if ! input_online_any || [ $((now - hold)) -ge "$CAL_HOLD_SECONDS" ]; then
        last=$now
        hold=0
        logged=0
        changed=1
        completed=1
        log "维护性充满完成: 已记录充满时间，恢复按电量/旁路规则控制"
      fi
    fi
    if [ "$completed" = 0 ] && [ "$logged" = 0 ] && input_online_any; then
      age=$(( (now - last) / 86400 ))
      logged=1
      changed=1
      log "维护性充满: 已 ${age} 天未到 100%，本次插电忽略上限直到充满（旁路期间不执行）"
    fi
  else
    # 非维护模式：到过 100% 就更新计时（最多每小时写一次，避免长期插电反复写盘）。
    if [ -n "$cap" ] && [ "$cap" = 100 ] && [ $((now - last)) -ge "$CAL_FULL_REFRESH" ]; then
      last=$now
      changed=1
    fi
    if [ "$hold" != 0 ] || [ "$logged" != 0 ]; then
      hold=0
      logged=0
      changed=1
    fi
  fi

  [ "$changed" = 1 ] && cal_state_write "$last" "$hold" "$logged"
  return 0
}

print_calibration_status() {
  local days last now age last_text remaining due_text hold online
  days=${CALIBRATE_DAYS:-$DEFAULT_CALIBRATE_DAYS}
  if [ "$days" = off ]; then
    echo "维护性充满: 已关闭"
    return 0
  fi
  last=$(cal_state_get LAST_FULL_TS)
  now=$(now_epoch)
  last_text="未记录"
  remaining=""
  if [ "$now" -gt 0 ] 2>/dev/null; then
    case "$last" in
      ''|*[!0-9]*) ;;
      *)
        age=$((now - last))
        [ "$age" -ge 0 ] || age=0
        last_text="约 $((age / 86400)) 天前"
        remaining=$((days * 86400 - age))
        ;;
    esac
  fi
  if calibration_due; then
    if calibration_active; then
      hold=$(cal_state_get HOLD_SINCE)
      online=0
      if input_online_any; then online=1; fi
      case "$hold" in
        ''|0|*[!0-9]*) hold=0 ;;
        *) hold=1 ;;
      esac
      if [ "$hold" = 1 ]; then
        due_text="进行中（已到 100%，保持收尾）"
      elif [ "$online" = 1 ]; then
        due_text="进行中（忽略上限，充到 100% 后保持收尾）"
      else
        due_text="已到期（下次插电自动充满，忽略上限）"
      fi
    elif [ "$BYPASS" = 1 ]; then
      due_text="已到期（旁路开启中，暂不执行）"
    else
      due_text="已到期（当前无充电上限，会自然充满）"
    fi
  else
    if [ -n "$remaining" ] && [ "$remaining" -gt 0 ] 2>/dev/null; then
      remaining=$(( (remaining + 86399) / 86400 ))
      due_text="未到期（约 ${remaining} 天后）"
    else
      due_text="未到期"
    fi
  fi
  echo "维护性充满: 每 ${days} 天；上次到 100%（或开始计时）: ${last_text}；${due_text}"
  return 0
}

# 仅按电量/旁路规则输出期望的 force_charging_disable 值（0/1）；无法判断时返回 1。
# 逻辑借鉴 ACC 的 pause_capacity / resume_capacity：
#   capacity >= PAUSE 时停充；停充后保持到 capacity <= RESUME 才恢复。
capacity_force() {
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
  if calibration_active; then
    echo 0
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

# 最终期望的 force_charging_disable：温度保护优先，其次电量/旁路规则。
desired_force() {
  if temp_protect_active; then
    echo 1
    return 0
  fi
  capacity_force
}

apply_force() {
  local want last
  temp_policy_step
  calibration_step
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

# 停充期间：输入在线、输入电流合计低于 limit_ua、且电池明显放电。
# 输入路径可能在带载切换 CHG_DISABLE 后完全断开（<20mA），也可能停在低功率
# 不响应负载（例如无线输入约 70mA、由电池补差）。两种情况都需要重协商。
input_low_and_discharging() {
  local limit_ua fcs force total batt
  limit_ua=$1
  [ -e "$FCS" ] || return 1
  fcs=$(cat "$FCS" 2>/dev/null)
  [ "$fcs" = 0 ] || return 1
  force=$(cat "$FORCE_STATE" 2>/dev/null)
  [ "$force" = 1 ] || return 1
  input_online_any || return 1
  total=$(input_current_sum 2>/dev/null)
  case "$total" in ''|*[!0-9]*) return 1 ;; esac
  [ "$total" -lt "$limit_ua" ] 2>/dev/null || return 1
  batt=$(cat "$BATT/current_now" 2>/dev/null)
  case "$batt" in ''|*[!0-9-]*) return 1 ;; esac
  [ "$batt" -le "-$RENEGO_BATT_DISCHARGE_UA" ] 2>/dev/null || return 1
  return 0
}

# 停充期间是否出现“输入在线但输入电流几乎为 0，且电池在放电”。
# 这是 Moto/QTI 在带载切换 CHG_DISABLE 后输入路径没有接上的表现。
input_renegotiation_needed() {
  input_low_and_discharging "$RENEGO_INPUT_MAX_UA"
}

# 输入没有完全断开，但停在低功率（例如约 70mA）且电池在放电；daemon 在窗口内
# 累计确认 RENEGO_LOW_CONFIRM 次后也会触发重协商，避免只靠手动拿起重放来恢复。
input_low_power_discharge() {
  input_low_and_discharging "$RENEGO_LOW_INPUT_UA"
}

# 用 force_charger_suspend 1→0 模拟一次重插，让充电输入重新协商。
# 原值必须为 0；2 秒后由独立子 shell 恢复 0，避免守护进程退出时长期挂起输入。
# 恢复后同一子 shell 再短暂把 wls_input_current_limit 下调一档
# （1000→800、800→600、600→450、450/420→300、400→200、
#   300→50、200→100、100→50；最低档 50 跳过）：
# 停充低功率驻留时降低该限流可触发无线链路重新协商，约 15 秒后恢复原值。
renegotiate_input() {
  local fcs wlim_hold
  [ -e "$FCS" ] || return 1
  fcs=$(cat "$FCS" 2>/dev/null)
  [ "$fcs" = 0 ] || return 1
  echo 1 > "$FCS" 2>/dev/null || return 1
  log "输入重协商: force_charger_suspend=1"
  wlim_hold=$WLIM_HOLD_SECONDS
  if [ "$TEST_MODE" = 1 ] && [ -n "${ARCFOX_CHARGE_WLIM_HOLD_SECONDS:-}" ]; then
    case "$ARCFOX_CHARGE_WLIM_HOLD_SECONDS" in
      ''|*[!0-9]*) ;;
      *) wlim_hold=$ARCFOX_CHARGE_WLIM_HOLD_SECONDS ;;
    esac
  fi
  (
    sleep "$RENEGO_DELAY"
    echo 0 > "$FCS" 2>/dev/null
    log "输入重协商完成: force_charger_suspend=0"
    if [ -e "$WLS_LIMIT" ] && [ -r "$WLS_LIMIT" ]; then
      wlim_orig=$(cat "$WLS_LIMIT" 2>/dev/null)
      case "$wlim_orig" in
        "$WLIM_1000") wlim_target=$WLIM_800 ;;
        "$WLIM_800") wlim_target=$WLIM_600 ;;
        "$WLIM_600") wlim_target=$WLIM_450 ;;
        "$WLIM_450"|"$WLIM_420") wlim_target=$WLIM_300 ;;
        "$WLIM_400") wlim_target=$WLIM_200 ;;
        "$WLIM_300") wlim_target=$WLIM_50 ;;
        "$WLIM_200") wlim_target=$WLIM_100 ;;
        "$WLIM_100") wlim_target=$WLIM_50 ;;
        *) wlim_target= ;;
      esac
      if [ -n "$wlim_target" ] && echo "$wlim_target" > "$WLS_LIMIT" 2>/dev/null; then
        log "无线输入限流: $wlim_orig -> $wlim_target（约 ${wlim_hold} 秒后恢复）"
        sleep "$wlim_hold"
        echo "$wlim_orig" > "$WLS_LIMIT" 2>/dev/null
        log "无线输入限流恢复: $wlim_orig"
      fi
    fi
  ) &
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
  local temp_raw temp_text temp_state_text temp_active capwant cal_active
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
  temp_active=0
  if temp_protect_active; then temp_active=1; fi
  cal_active=0
  if calibration_active; then cal_active=1; fi
  temp_raw=$(battery_temp_tenths 2>/dev/null || true)
  if [ -n "$temp_raw" ]; then
    temp_text="$(fmt_temp_tenths "$temp_raw")°C"
  else
    temp_text="不可读"
  fi
  if [ "$TEMP_PROTECT" = 1 ]; then
    if [ "$temp_active" = 1 ]; then
      temp_state_text="已触发（临时停充）"
    else
      temp_state_text="已启用，未触发"
    fi
  else
    temp_state_text="未启用"
  fi

  echo "配置: PAUSE_CAPACITY=$PAUSE_CAPACITY RESUME_CAPACITY=$RESUME_CAPACITY BYPASS=$BYPASS BYPASS_MIN=$BYPASS_MIN TEMP_PROTECT=$TEMP_PROTECT TEMP_STOP=$TEMP_STOP TEMP_RESUME=$TEMP_RESUME CALIBRATE_DAYS=$CALIBRATE_DAYS"
  echo "电池: capacity=${cap}% status=$st current=${cur}uA"
  echo "电池温度: ${temp_text}（温度保护${temp_state_text}，停充 ${TEMP_STOP}°C / 恢复 ${TEMP_RESUME}°C）"
  print_calibration_status
  echo "供电: usb_online=$usb wireless_online=$wls charger_online=$chg"
  echo "Moto 原生上限: upper_limit=$upper lower_limit=$lower blocking=$blocking"
  echo "旁路开关: force_charging_disable（只写节点），本模块应用记录=$force_state"
  echo "其它开关: force_charging_enable=$fce force_charger_suspend=$fcs"

  if want=$(desired_force 2>/dev/null); then
    if [ "$want" = 1 ]; then
      if [ "$temp_active" = 1 ]; then
        echo "当前决策: 停充（温度保护，保留外部供电）"
      else
        echo "当前决策: 停充（保留外部供电）"
      fi
    elif [ "$BYPASS" = 1 ]; then
      echo "当前决策: 旁路低电保护，允许充电"
    elif [ "$cal_active" = 1 ]; then
      echo "当前决策: 允许充电（维护性充满，忽略上限）"
    else
      echo "当前决策: 允许充电"
    fi
  else
    echo "当前决策: 电量暂不可读，暂不改变停充状态"
  fi
  capwant=$(capacity_force 2>/dev/null || true)
  if [ "$BYPASS" = 1 ] && [ "$capwant" = 0 ]; then
    if [ "$temp_active" = 1 ]; then
      echo "旁路低电保护: 已触发，但当前被温度保护拦截（仍停充）"
    else
      echo "旁路低电保护: 已触发（电量 <= ${BYPASS_MIN}%，允许充电至 $((BYPASS_MIN + BYPASS_MIN_HYST))%）"
    fi
  fi
  if [ "$TEMP_PROTECT" = 1 ] && [ -z "$temp_raw" ]; then
    echo "警告: 电池温度不可读，温度保护不会触发新的停充（已触发的停充保持）。"
  fi

  case "$upper" in
    ''|-1|'?') ;;
    *)
      if calibration_blocked_by_upper; then
        echo "注意: 维护性充满已到期，但 Moto 原厂 upper_limit=$upper 可能把充电截在 $upper%；本模块不修改 upper_limit，充满可能无法完成（可拔插充电器解除原厂限制）。"
      fi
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
  local cap force_state running decision want updated_at bypass_min_active capwant reason temp_active
  local cal_due cal_active cal_hold cal_blocked last_full last_age hold_raw mod_version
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
  temp_active=0
  if temp_protect_active; then temp_active=1; fi
  cal_due=0
  if calibration_due; then cal_due=1; fi
  cal_active=0
  if calibration_active; then cal_active=1; fi
  cal_blocked=0
  if calibration_blocked_by_upper; then cal_blocked=1; fi
  hold_raw=$(cal_state_get HOLD_SINCE)
  cal_hold=0
  case "$hold_raw" in
    ''|0|*[!0-9]*) ;;
    *) cal_hold=1 ;;
  esac
  last_full=$(cal_state_get LAST_FULL_TS)
  case "$last_full" in
    ''|*[!0-9]*) last_full=unknown; last_age=unknown ;;
    *) last_age=$(calibration_age_days 2>/dev/null || echo unknown) ;;
  esac
  if want=$(desired_force 2>/dev/null); then
    if [ "$want" = 1 ]; then decision=stop; else decision=allow; fi
  else
    decision=unknown
  fi
  capwant=$(capacity_force 2>/dev/null || true)
  bypass_min_active=0
  if [ "$BYPASS" = 1 ] && [ "$capwant" = 0 ]; then
    bypass_min_active=1
  fi
  reason=unknown
  if [ "$temp_active" = 1 ]; then
    reason=temp
    decision=stop
  elif [ "$cal_active" = 1 ]; then
    reason=calibration
    decision=allow
  elif [ "$capwant" = 1 ] || [ "$capwant" = 0 ]; then
    if [ "$capwant" = 1 ]; then
      decision=stop
      if [ "$BYPASS" = 1 ]; then reason=bypass; else reason=capacity; fi
    elif [ "$BYPASS" = 1 ]; then
      reason=bypass_min
    else
      reason=none
    fi
  fi

  updated_at=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
  mod_version=$(module_version 2>/dev/null || true)
  [ -n "$mod_version" ] || mod_version=unknown

  echo "UPDATED_AT=$updated_at"
  echo "MODULE_VERSION=$mod_version"
  echo "PAUSE_CAPACITY=$PAUSE_CAPACITY"
  echo "RESUME_CAPACITY=$RESUME_CAPACITY"
  echo "BYPASS=$BYPASS"
  echo "BYPASS_MIN=$BYPASS_MIN"
  echo "BYPASS_MIN_ACTIVE=$bypass_min_active"
  echo "TEMP_PROTECT=$TEMP_PROTECT"
  echo "TEMP_STOP=$TEMP_STOP"
  echo "TEMP_RESUME=$TEMP_RESUME"
  echo "TEMP_PROTECT_ACTIVE=$temp_active"
  echo "CALIBRATE_DAYS=$CALIBRATE_DAYS"
  echo "LAST_FULL_TS=$last_full"
  echo "LAST_FULL_AGE_DAYS=$last_age"
  echo "CALIBRATION_DUE=$cal_due"
  echo "CALIBRATION_ACTIVE=$cal_active"
  echo "CALIBRATION_HOLD=$cal_hold"
  echo "CALIBRATION_BLOCKED=$cal_blocked"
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
  echo "DECISION_REASON=$reason"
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
  temp on|off [停充温度 [恢复温度]]
                         启用/关闭电池高温停充保护（默认关闭）；可选同时设置阈值，
                         停充温度 ${MIN_TEMP_STOP}-${MAX_TEMP_STOP}，恢复温度 ${MIN_TEMP_RESUME}-${MAX_TEMP_RESUME}，
                         恢复温度必须比停充温度低至少 ${TEMP_MIN_GAP}°C；只给停充温度时恢复默认低 5°C。
  calibrate on|off [天数]
                         启用/关闭维护性充满（默认开启，每 ${DEFAULT_CALIBRATE_DAYS} 天）。
                         某次到 100% 后超过指定天数（${MIN_CALIBRATE_DAYS}-${MAX_CALIBRATE_DAYS}）未再充满，
                         下次插电时忽略 PAUSE 上限充到 100% 并保持收尾；旁路期间不执行。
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
  - TEMP_PROTECT=1 时，电池温度连续 2 次采样 >= TEMP_STOP°C 后停充；
    停充至少 ${TEMP_MIN_STOP} 秒，且温度连续 2 次采样 <= TEMP_RESUME°C 后才解除。
    温度保护优先于电量/旁路规则；温度读取失败不会新增停充。
  - 维护性充满只读电量、写 force_charging_disable，用于定期让电量计到 100%；
    旁路期间不执行；不修改原厂 upper_limit，若被原厂上限拦截只会提示。
  - 需要 root 执行；请用 su -c 调用本命令。
EOF
}
