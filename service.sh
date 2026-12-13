#!/system/bin/sh
# 开机后按 config/unlock.list 重新应用一次，并在 PowerKeeper 重启后自动补回。
# PowerKeeper 每次启动会重算 user_de_configured_apps 名单，所以需要守护。

MODDIR="${0%/*}"
[ -d "$MODDIR/bin" ] || MODDIR="/data/adb/modules/hyperos_ppu"
PPU="$MODDIR/bin/ppu.sh"
CFG="$MODDIR/config"
PIDF="$CFG/.pk_pid"

# 等待系统启动完成（最多 3 分钟）
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 180 ]; do
  sleep 1
  i=$((i + 1))
done

# 给 PowerKeeper 一点时间完成初始化
sleep "${PPU_BOOT_WAIT:-45}"

[ -s "$CFG/unlock.list" ] && PPU_MODDIR="$MODDIR" sh "$PPU" sync >/dev/null 2>&1

# 首次启动生成图标缓存（约 2~3 秒），之后直接复用
if [ ! -s "$MODDIR/webroot/icons/meta.json" ]; then
  PPU_MODDIR="$MODDIR" sh "$PPU" icons >/dev/null 2>&1
fi

pidof com.miui.powerkeeper > "$PIDF" 2>/dev/null

while true; do
  sleep "${PPU_POLL:-60}"
  cur=$(pidof com.miui.powerkeeper 2>/dev/null | awk '{print $1}')
  old=$(cat "$PIDF" 2>/dev/null)
  if [ -n "$cur" ] && [ "$cur" != "$old" ]; then
    # PowerKeeper 重启，名单已被重算，重新应用
    echo "$cur" > "$PIDF"
    sleep 10
    [ -s "$CFG/unlock.list" ] && PPU_MODDIR="$MODDIR" sh "$PPU" sync >/dev/null 2>&1
  fi
done
