#!/system/bin/sh
# HyperOS PowerPolicy Unlock — core engine
#
# 问题: HyperOS 4 部分系统应用「应用信息 → 省电策略」整页空白，
#       选项无法点击。
# 根因: com.miui.securitycenter 的
#       com.miui.powercenter.legacypowerrank.PowerDetailActivity
#       在 PowerDetailFragment$b.doInBackground() 中读取 PowerKeeper
#       misc 表的 user_de_configured_apps 名单；
#       若当前包名命中该名单，doInBackground 返回 null，
#       onPostExecute() 于是执行
#         single_choice_preference_group.setVisible(false)
#         config_description.setVisible(false)
#       表现为省电策略整块消失（白屏）。
#
# 做法: 通过 PowerKeeper 官方 ContentProvider
#       (content://com.miui.powerkeeper.configure/SimpleSettings/misc,
#        method=PUT_misc) 维护该名单，把选中的应用从中移除。
#       走 provider 而不是直接改 DB，是因为 PowerKeeper 启动时会重算
#       该名单并覆盖 DB；而 provider 写入会走 ContentObserver 立即生效。
#
# 命令:
#   status                 JSON 状态
#   list                   JSON 应用列表（locked/policy）
#   unlock <pkg>...        从白名单中移除（解开省电策略）
#   lock <pkg>...          加回名单（恢复原状）
#   set <pkg> <mode>       设置省电策略 noRestrict|miuiAuto|noBg|restrictBg
#   apply                  按 config/unlock.list 批量解开
#   restore                恢复首次备份的原始名单
#   backup                 立即备份当前名单

MODDIR="${PPU_MODDIR:-${0%/*}}"
MODDIR="${MODDIR%/bin}"
[ -d "$MODDIR/bin" ] || MODDIR="/data/adb/modules/hyperos_ppu"

DB="/data/data/com.miui.powerkeeper/databases/user_configure.db"
KEY="user_de_configured_apps"
URI="content://com.miui.powerkeeper.configure/SimpleSettings/misc"
SQLITE="$MODDIR/bin/sqlite3"
CFG="$MODDIR/config"
TMP="/data/local/tmp/ppu"
POLICY_FILE="$CFG/policy.list"

mkdir -p "$CFG" "$TMP" 2>/dev/null

log() { echo "$*"; }

sql() { "$SQLITE" -cmd ".timeout 5000" "$DB" "$@" 2>/dev/null; }

db_ready() {
  [ -f "$DB" ] || { log "ERR: powerkeeper db not found"; return 1; }
  [ -x "$SQLITE" ] || { log "ERR: sqlite3 missing"; return 1; }
  return 0
}

# ---- 名单读写 ----
# 读：直接查 SQLite（provider 写入会同步到库，值一致；比 content call 快 ~35 倍）
# 写：必须走 provider，因为 PowerKeeper 会重算并覆盖 DB
get_list() {
  sql "SELECT value FROM misc WHERE name='$KEY';" | tr -d '\r\n'
}

# $1 = 新名单（冒号分隔）
set_list() {
  # content 的 binding 解析不允许裸冒号，需要转义
  local esc
  esc=$(printf '%s' "$1" | sed 's/:/\\:/g')
  local out
  out=$(content call --uri "$URI" --method PUT_misc --arg "$KEY" --extra "value:s:$esc" 2>&1)
  case "$out" in
    *"Binding not well formed"*|*usage:*) log "ERR: provider write failed"; return 1 ;;
  esac
  return 0
}

backup_once() {
  [ -s "$CFG/list.orig" ] && return 0
  get_list > "$CFG/list.orig"
  log "backup -> $CFG/list.orig ($(wc -c < "$CFG/list.orig" 2>/dev/null | tr -d ' ') bytes)"
}

list_to_file() { printf '%s' "$1" | tr ':' '\n' | sed '/^$/d'; }

join_file() { awk 'BEGIN{ORS=""} {if(NR>1) printf ":"; printf "%s",$0}' "$1"; }

policy_of() { sql "SELECT bgControl FROM userTable WHERE pkgName='$1' LIMIT 1;" | tr -d '\r' | head -n 1; }

# 第二道闸门：PowerKeeper 的 getPowerSaveAppConfigure() 在 userTable 找不到
# 该包记录时直接返回 -1，Settings 端同样会隐藏整个省电策略区块。
# 名单里被移除的包若本来没有 userTable 记录（典型是 uid=1000 的系统应用），
# 需要补一条默认记录，页面才会真正显示出来。
seed_policy() {
  local p="$1" exists ts
  exists=$(sql "SELECT COUNT(1) FROM userTable WHERE pkgName='$p';" | tr -d '\r' | head -n 1)
  if [ "$exists" = "0" ] || [ -z "$exists" ]; then
    ts=$(date +%s 2>/dev/null || echo 0)000
    sql "INSERT INTO userTable(userId,pkgName,lastConfigured,bgControl) VALUES(0,'$p',$ts,'miuiAuto');"
    log "seed: $p -> miuiAuto"
  fi
}

# ---- 命令 ----
# 只返回「白屏名单内」与「已解锁」两类应用，一次 awk 拼 JSON，避免逐行 fork
cmd_list() {
  db_ready || return 1
  local cur locked_n orig_n rom inc
  cur=$(get_list)
  printf '%s' "$cur" | tr ':' '\n' | sed '/^$/d' | sort -u > "$TMP/locked.txt"
  locked_n=$(awk 'END{print NR}' "$TMP/locked.txt")
  orig_n=$locked_n
  : > "$TMP/unlocked.txt"
  if [ -s "$CFG/list.orig" ]; then
    tr ':' '\n' < "$CFG/list.orig" | sed '/^$/d' | sort -u > "$TMP/orig.txt"
    orig_n=$(awk 'END{print NR}' "$TMP/orig.txt")
    awk 'NR==FNR{l[$1]=1;next} !($1 in l){print}' "$TMP/locked.txt" "$TMP/orig.txt" > "$TMP/unlocked.txt"
  fi
  sql "SELECT pkgName||'|'||bgControl FROM userTable;" | tr -d '\r' > "$TMP/policy.txt"
  inc=$(getprop ro.mi.os.version.incremental)
  rom=$(printf '%s' "$inc" | cut -d. -f1-2)
  printf '{"ok":true,"rom":"%s","inc":"%s","locked":%s,"orig":%s,"backup":%s,"apps":[' \
    "$rom" "$inc" "$locked_n" "$orig_n" "$([ -s "$CFG/list.orig" ] && echo 1 || echo 0)"
  awk -F'|' '
    FILENAME==ARGV[1] { if ($1!="") pol[$1]=$2; next }
    {
      pkg=$0
      if (pkg=="") next
      v = (pkg in pol) ? pol[pkg] : ""
      if (n++) printf ","
      printf "{\"pkg\":\"%s\",\"policy\":\"%s\"}", pkg, v
    }
  ' "$TMP/policy.txt" "$TMP/locked.txt"
  printf '],"unlocked":['
  awk -F'|' '
    FILENAME==ARGV[1] { if ($1!="") pol[$1]=$2; next }
    {
      pkg=$0
      if (pkg=="") next
      v = (pkg in pol) ? pol[pkg] : ""
      if (n++) printf ","
      printf "{\"pkg\":\"%s\",\"policy\":\"%s\"}", pkg, v
    }
  ' "$TMP/policy.txt" "$TMP/unlocked.txt"
  printf ']}\n'
}

# 生成应用图标与应用名缓存（webroot/icons/*.png + meta.json）
cmd_icons() {
  local dir="$MODDIR/webroot/icons"
  local dex="$MODDIR/bin/icons.dex"
  [ -s "$dex" ] || { log "ERR: icons.dex missing"; return 1; }
  db_ready || return 1
  mkdir -p "$dir"
  sh "$MODDIR/bin/ppu.sh" list 2>/dev/null \
    | tr ',' '\n' | sed -n 's/.*"pkg":"\([^"]*\)".*/\1/p' | sed '/^$/d' | sort -u > "$TMP/pkgs.txt"
  local n
  n=$(awk 'END{print NR}' "$TMP/pkgs.txt")
  [ "$n" -gt 0 ] || { log "ERR: empty package list"; return 1; }
  CLASSPATH="$dex" app_process /system/bin ppu.IconDump "$dir" 72 "$TMP/pkgs.txt" "$dir/meta.json" 2>&1
  log "icons built: $(ls "$dir"/*.png 2>/dev/null | wc -l)/$n"
}

cmd_status() {
  db_ready || return 1
  local cur nall
  cur=$(get_list)
  nall=$(printf '%s' "$cur" | tr ':' '\n' | sed '/^$/d' | sort -u | awk 'END{print NR}')
  printf '{"ok":true,"rom":"%s","incremental":"%s","listCount":%s,"hasBackup":%s}\n' \
    "$(getprop ro.mi.os.version.name)" "$(getprop ro.mi.os.version.incremental)" \
    "$nall" "$([ -s "$CFG/list.orig" ] && echo true || echo false)"
}

cmd_unlock() {
  db_ready || return 1
  [ $# -eq 0 ] && { log "ERR: no package"; return 1; }
  backup_once
  local cur
  cur=$(get_list)
  list_to_file "$cur" > "$TMP/l.txt"
  local changed=0 p
  for p in "$@"; do
    if grep -qxF "$p" "$TMP/l.txt" 2>/dev/null; then
      grep -vxF "$p" "$TMP/l.txt" > "$TMP/l2.txt" && mv "$TMP/l2.txt" "$TMP/l.txt"
      changed=1
      log "unlock: $p"
    else
      log "skip (not locked): $p"
    fi
  done
  if [ $changed -eq 1 ]; then
    join_file "$TMP/l.txt" > "$TMP/new.txt"
    set_list "$(cat "$TMP/new.txt")" || return 1
    for p in "$@"; do seed_policy "$p"; done
    log "applied, list now $(grep -c . "$TMP/l.txt" | tr -d ' ') entries"
  fi
}

cmd_lock() {
  db_ready || return 1
  [ $# -eq 0 ] && { log "ERR: no package"; return 1; }
  local cur
  cur=$(get_list)
  list_to_file "$cur" > "$TMP/l.txt"
  local added=0 p
  for p in "$@"; do
    if grep -qxF "$p" "$TMP/l.txt" 2>/dev/null; then
      log "skip (already locked): $p"
    else
      echo "$p" >> "$TMP/l.txt"
      added=1
      log "lock: $p"
    fi
  done
  if [ $added -eq 1 ]; then
    join_file "$TMP/l.txt" > "$TMP/new.txt"
    set_list "$(cat "$TMP/new.txt")" || return 1
    log "applied, list now $(wc -l < "$TMP/l.txt" | tr -d ' ') entries"
  fi
}

cmd_set() {
  db_ready || return 1
  [ $# -lt 2 ] && { log "ERR: usage: set <pkg> <mode>"; return 1; }
  record_policy "$1" "$2" || return 1
  do_set "$1" "$2"
}

do_set() {
  db_ready || return 1
  [ $# -lt 2 ] && { log "ERR: usage: set <pkg> <mode>"; return 1; }
  local pkg="$1" mode="$2" ts exists
  case "$mode" in
    noRestrict|miuiAuto|noBg|restrictBg) ;;
    *) log "ERR: bad mode $mode"; return 1 ;;
  esac
  ts=$(date +%s 2>/dev/null || echo 0)000
  # noRestrict 需要同时豁免 Doze，否则 PowerKeeper 会把它降级回 miuiAuto
  if [ "$mode" = "noRestrict" ]; then
    cmd deviceidle whitelist +"$pkg" >/dev/null 2>&1
  fi
  exists=$(sql "SELECT COUNT(1) FROM userTable WHERE pkgName='$pkg';" | tr -d '\r' | head -n 1)
  if [ "$exists" = "0" ] || [ -z "$exists" ]; then
    sql "INSERT INTO userTable(userId,pkgName,lastConfigured,bgControl) VALUES(0,'$pkg',$ts,'$mode');"
  else
    sql "UPDATE userTable SET bgControl='$mode', lastConfigured=$ts WHERE pkgName='$pkg';"
  fi
  log "set $pkg -> $mode"
}

# 用户设置过的策略持久化（PowerKeeper 重启会删掉非控制应用的 userTable 记录）
record_policy() {
  local p="$1" m="$2"
  case "$m" in
    noRestrict|miuiAuto|noBg|restrictBg) ;;
    *) return 1 ;;
  esac
  touch "$POLICY_FILE" 2>/dev/null
  grep -v "^$p|" "$POLICY_FILE" > "$POLICY_FILE.tmp" 2>/dev/null
  echo "$p|$m" >> "$POLICY_FILE.tmp"
  mv "$POLICY_FILE.tmp" "$POLICY_FILE"
}

restore_policies() {
  [ -s "$POLICY_FILE" ] || return 0
  local p m
  while IFS='|' read -r p m; do
    [ -z "$p" ] && continue
    [ -z "$m" ] && continue
    do_set "$p" "$m" >/dev/null 2>&1
  done < "$POLICY_FILE"
}

cmd_apply() {
  db_ready || return 1
  [ -s "$CFG/unlock.list" ] || { log "no unlock.list"; return 0; }
  local pkgs
  pkgs=$(sed 's/#.*//' "$CFG/unlock.list" | sed '/^$/d' | tr -d '\r')
  [ -z "$pkgs" ] && { log "nothing to apply"; return 0; }
  cmd_unlock $pkgs
}

# 按 unlock.list 重建名单：new = 原始名单 - unlock.list
# 幂等，且能修复 PowerKeeper 重启后重算出来的名单
cmd_sync() {
  db_ready || return 1
  [ -s "$CFG/list.orig" ] || backup_once
  [ -s "$CFG/list.orig" ] || { log "ERR: no baseline"; return 1; }
  local sel="$TMP/unlock.txt"
  if [ -s "$CFG/unlock.list" ]; then
    sed 's/#.*//' "$CFG/unlock.list" | sed '/^$/d' | tr -d '\r' | sort -u > "$sel"
  else
    : > "$sel"
  fi
  list_to_file "$(cat "$CFG/list.orig")" > "$TMP/base.txt"
  grep -vxF -f "$sel" "$TMP/base.txt" > "$TMP/final.txt" 2>/dev/null || cp "$TMP/base.txt" "$TMP/final.txt"
  join_file "$TMP/final.txt" > "$TMP/new.txt"
  local before after
  before=$(grep -c . "$TMP/base.txt" 2>/dev/null || echo 0)
  after=$(grep -c . "$TMP/final.txt" 2>/dev/null || echo 0)
  if set_list "$(cat "$TMP/new.txt")"; then
    while read -r pkg; do
      [ -n "$pkg" ] && seed_policy "$pkg"
    done < "$sel"
    restore_policies
    log "sync ok: $before -> $after entries (unlocked $(($before - $after)))"
    return 0
  fi
  log "ERR: sync failed"
  return 1
}

cmd_restore() {
  db_ready || return 1
  [ -s "$CFG/list.orig" ] || { log "ERR: no backup"; return 1; }
  set_list "$(cat "$CFG/list.orig")" || return 1
  log "restored original list"
}

cmd_backup() {
  db_ready || return 1
  get_list > "$CFG/list.orig"
  log "backup -> $CFG/list.orig"
}

case "$1" in
  status)  cmd_status ;;
  icons)   cmd_icons ;;
  list)    cmd_list ;;
  unlock)  shift; cmd_unlock "$@" ;;
  lock)    shift; cmd_lock "$@" ;;
  set)     shift; cmd_set "$@" ;;
  apply)   cmd_apply ;;
  sync)    cmd_sync ;;
  restore) cmd_restore ;;
  backup)  cmd_backup ;;
  *)
    echo "usage: ppu.sh {status|list|icons|unlock PKG...|lock PKG...|set PKG MODE|apply|sync|restore|backup}"
    exit 1
    ;;
esac
