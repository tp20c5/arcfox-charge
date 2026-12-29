#!/system/bin/sh
# KernelSU 热安装/热更新完成后，用新版本重启守护进程。
# WebUI 是静态文件，无需重启进程；由页面在检测到版本变化后自行刷新。
MODDIR=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)

# 兼容旧版 KernelSU（没有官方热安装）：模块在 customize.sh 中已同步好文件，
# 这里等安装器进程退出后清除 update 标记和 modules_update 副本，避免 Manager
# 因“待更新”状态隐藏 WebUI/动作入口。清理失败或 system/ 有变化时保留标记，重启生效。
if [ "${1:-}" = "--finish" ]; then
  finish_parent=${2:-}
  finish_active=${3:-}
  finish_update=${4:-}
  [ -n "$finish_active" ] && [ -n "$finish_update" ] || exit 1
  [ "$finish_active" != "/" ] && [ "$finish_update" != "/" ] && [ "$finish_active" != "$finish_update" ] || exit 1
  i=0
  while [ -n "$finish_parent" ] && kill -0 "$finish_parent" 2>/dev/null && [ "$i" -lt 60 ]; do
    sleep 1
    i=$((i + 1))
  done
  if [ -n "$finish_parent" ] && kill -0 "$finish_parent" 2>/dev/null; then
    exit 0
  fi
  # 留一点时间给安装器/ksud 写完最终标记，再清理，避免被晚到的写入重新创建。
  sleep 1
  rm -f "$finish_active/update" 2>/dev/null
  rm -rf "$finish_update" 2>/dev/null
  rm -f "$finish_active/update" 2>/dev/null
  exit 0
fi

. "$MODDIR/bin/lib.sh"

ensure_data || { echo "热更新: 无法创建数据目录 $DATA_DIR"; exit 1; }
daemon_stop >/dev/null 2>&1
if daemon_start >/dev/null 2>&1; then
  log "hotinstall: 已重启守护进程"
  echo "热更新: 守护进程已重启"
else
  log "hotinstall: 守护进程重启失败"
  echo "热更新: 守护进程重启失败"
  exit 1
fi
