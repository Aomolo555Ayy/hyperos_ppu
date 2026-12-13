#!/system/bin/sh
# Magisk / KernelSU / APatch 通用安装脚本

SKIPUNZIP=0

ui_print "- HyperOS 省电策略解锁 v1.0.0"

if [ "$BOOTMODE" != "true" ] && [ "$KSU" != "true" ] && [ "$APATCH" != "true" ]; then
  ui_print "! 请在 Magisk / KernelSU / APatch 管理器中安装"
  abort "! 非模块安装环境"
fi

set_perm_recursive "$MODPATH/bin" 0 0 0755 0755
mkdir -p "$MODPATH/config"
set_perm_recursive "$MODPATH/config" 0 0 0755 0700

OLD="/data/adb/modules/hyperos_ppu/config"

if [ -s "$OLD/list.orig" ]; then
  # 升级：沿用已有的原始名单基线与用户选择，避免把“已解锁状态”误存为基线
  cp -f "$OLD/list.orig" "$MODPATH/config/list.orig"
  [ -s "$OLD/unlock.list" ] && cp -f "$OLD/unlock.list" "$MODPATH/config/unlock.list"
  [ -s "$OLD/policy.list" ] && cp -f "$OLD/policy.list" "$MODPATH/config/policy.list"
  ui_print "- 已保留原有配置与基线 ($(wc -c < "$MODPATH/config/list.orig" | tr -d ' ') bytes)"
else
  # 首次安装：备份当前白屏名单作为基线
  PPU_MODDIR="$MODPATH" sh "$MODPATH/bin/ppu.sh" backup >/dev/null 2>&1
  if [ -s "$MODPATH/config/list.orig" ]; then
    ui_print "- 已备份原始名单 ($(wc -c < "$MODPATH/config/list.orig" | tr -d ' ') bytes)"
  else
    ui_print "! 名单备份失败（设备可能不是 HyperOS / PowerKeeper 未就绪）"
  fi
fi

[ -s "$MODPATH/config/unlock.list" ] || : > "$MODPATH/config/unlock.list"
chmod 600 "$MODPATH/config"/* 2>/dev/null

ui_print "- 安装完成，重启后在模块页打开 WebUI"
