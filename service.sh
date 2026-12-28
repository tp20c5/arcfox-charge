#!/system/bin/sh
# KernelSU 开机服务：清空本 boot 的停充记录并启动守护进程。
MODDIR=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
. "$MODDIR/bin/lib.sh"

ensure_data || exit 1

# 重启后内核中的 force_charging_disable 投票已复位，清空本模块自己的应用记录，
# 让守护进程根据当前电量和配置重新写入正确值。
rm -f "$FORCE_STATE" 2>/dev/null
# 温度锁存是本次运行时的状态，重启后由守护进程重新采样判断。
rm -f "$TEMP_STATE" 2>/dev/null
# 校准状态（上次到达 100% 的时间、收尾计时）跨重启保留，不在这里清理。

# 日志超过 256 KiB 时轮转一次
if [ -f "$LOG" ]; then
  sz=$(wc -c < "$LOG" 2>/dev/null)
  case "$sz" in
    ''|*[!0-9]*) ;;
    *) [ "$sz" -gt 262144 ] && mv "$LOG" "$LOG.old" 2>/dev/null ;;
  esac
fi

daemon_stop >/dev/null 2>&1
if daemon_start >/dev/null 2>&1; then
  log "service.sh: 已启动守护进程"
else
  log "service.sh: 守护进程启动失败"
fi
