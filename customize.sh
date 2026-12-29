#!/system/bin/sh
# KernelSU 安装时修正权限。KernelSU 的 unzip 默认把模块文件设成 0644；
# service.sh/action.sh 由 KernelSU 用 sh 执行，但 bin/* 与 /system/bin 覆盖层
# 里的命令需要可执行位。
ui_print "- 设置 arcfox-charge 脚本权限"
# 不要对 webroot 递归 chmod/chown；KernelSU 会自动为 WebUI 目录设置权限和 SELinux 上下文。
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm "$MODPATH/hotinstall.sh" 0 0 0755
set_perm "$MODPATH/module.prop" 0 0 0644
set_perm "$MODPATH/README.md" 0 0 0644
set_perm_recursive "$MODPATH/bin" 0 0 0755 0755
set_perm_recursive "$MODPATH/system/bin" 0 2000 0755 0755

# 热安装/热更新：刷完立即生效，免重启。
# 支持官方热安装的 KernelSU 走官方接口；否则在 system/ 未变化时
# 把新文件同步到当前模块目录并重启守护进程。
hot_module_id=${MODPATH##*/}
hot_active_dir=${ARCFOX_CHARGE_ACTIVE_MODULE_DIR:-/data/adb/modules/$hot_module_id}
hot_system_same=0
if [ -f "$hot_active_dir/bin/arcfox-charge" ] && [ -d "$hot_active_dir/system" ] && [ -d "$MODPATH/system" ]; then
  hot_old_sum=$(cd "$hot_active_dir/system" 2>/dev/null && find . -type f -exec md5sum {} \; 2>/dev/null | sort)
  hot_new_sum=$(cd "$MODPATH/system" 2>/dev/null && find . -type f -exec md5sum {} \; 2>/dev/null | sort)
  [ "$hot_old_sum" = "$hot_new_sum" ] && hot_system_same=1
fi

if [ "$hot_system_same" = 1 ] && [ "${KSU_HAS_HOT_INSTALL:-}" = true ]; then
  export MODULE_HOT_INSTALL_REQUEST=true
  export MODULE_HOT_RUN_SCRIPT=hotinstall.sh
  ui_print "- 已请求 KernelSU 热安装，刷完无需重启"
elif [ "$hot_system_same" = 1 ]; then
  ui_print "- 热更新：同步新文件并重启守护进程"
  sh "$hot_active_dir/bin/arcfox-charge" daemon stop >/dev/null 2>&1 || true
  hot_sync_ok=1
  for hot_item in bin webroot action.sh hotinstall.sh module.prop service.sh uninstall.sh; do
    [ -e "$MODPATH/$hot_item" ] || continue
    cp -af "$MODPATH/$hot_item" "$hot_active_dir/" || { hot_sync_ok=0; break; }
  done
  if [ "$hot_sync_ok" = 1 ] && sh "$hot_active_dir/hotinstall.sh" >/dev/null 2>&1; then
    ui_print "- 守护进程已重启；重新打开模块页面即可加载新 WebUI"
    # 旧版 KernelSU 会在安装器结束后写入 update 标记；等安装器父进程（ksud）
    # 退出后再清掉标记和 modules_update 副本，Manager 刷新后恢复 WebUI/动作入口。
    hot_finish_parent=${PPID:-}
    case "$hot_finish_parent" in
      ''|*[!0-9]*|1) hot_finish_parent=$$ ;;
    esac
    nohup sh "$hot_active_dir/hotinstall.sh" --finish "$hot_finish_parent" "$hot_active_dir" "$MODPATH" >/dev/null 2>&1 < /dev/null &
  else
    ui_print "- 热更新未完成，重启后生效"
  fi
else
  ui_print "- 首次安装或 system/ 有变化，重启后生效"
fi
