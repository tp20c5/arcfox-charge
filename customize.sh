#!/system/bin/sh
# KernelSU 安装时修正权限。KernelSU 的 unzip 默认把模块文件设成 0644；
# service.sh/action.sh 由 KernelSU 用 sh 执行，但 bin/* 与 /system/bin 覆盖层
# 里的命令需要可执行位。
ui_print "- 设置 arcfox-charge 脚本权限"
# 不要对 webroot 递归 chmod/chown；KernelSU 会自动为 WebUI 目录设置权限和 SELinux 上下文。
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm "$MODPATH/module.prop" 0 0 0644
set_perm "$MODPATH/README.md" 0 0 0644
set_perm_recursive "$MODPATH/bin" 0 0 0755 0755
set_perm_recursive "$MODPATH/system/bin" 0 2000 0755 0755
