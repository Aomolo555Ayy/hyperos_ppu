#!/system/bin/sh
# 卸载时恢复原始白屏名单，清掉临时文件

MODDIR="${0%/*}"
[ -d "$MODDIR/bin" ] || MODDIR="/data/adb/modules/hyperos_ppu"

[ -s "$MODDIR/config/list.orig" ] && PPU_MODDIR="$MODDIR" sh "$MODDIR/bin/ppu.sh" restore >/dev/null 2>&1
rm -rf /data/local/tmp/ppu
rm -f "$MODDIR/config/.pk_pid"
