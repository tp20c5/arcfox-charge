#!/system/bin/sh
# 卸载清理：停止守护进程，清除本模块对 force_charging_disable 的停充投票。
# 本模块从未修改 qpnp_adaptive_charge 的 upper_limit/lower_limit，故不在此改动它们。
MODDIR=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
. "$MODDIR/bin/lib.sh"

daemon_stop >/dev/null 2>&1

if [ -e "$FCD" ]; then
  echo 0 > "$FCD" 2>/dev/null
fi

rm -f "$FORCE_STATE" 2>/dev/null
if [ -n "$DATA_DIR" ] && [ "$DATA_DIR" != "/" ]; then
  rm -rf "$DATA_DIR" 2>/dev/null
fi

echo "arcfox-charge 已清理: force_charging_disable 已清除，配置/日志/状态已删除。"
echo "Moto 原生 upper_limit/lower_limit 未被本模块修改。"
