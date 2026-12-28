#!/system/bin/sh
# KernelSU 模块动作按钮：切换旁路模式（停充、保留外部供电）。
MODDIR=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
. "$MODDIR/bin/lib.sh"

ensure_data || { echo "无法创建数据目录: $DATA_DIR"; exit 1; }

load_config
if [ "$BYPASS" = 1 ]; then
  BYPASS=0
else
  BYPASS=1
fi
save_config || { echo "无法保存配置"; exit 1; }
apply_all

if [ "$BYPASS" = 1 ]; then
  echo "旁路模式: 已开启（插电时停充，只使用外部供电）"
else
  echo "旁路模式: 已关闭（PAUSE=$PAUSE_CAPACITY / RESUME=$RESUME_CAPACITY）"
fi
echo
status
