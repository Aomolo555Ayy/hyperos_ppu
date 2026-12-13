#!/usr/bin/env bash
# 编译 src/ppu/IconDump.java -> bin/icons.dex
#
# 需要:
#   JDK 17+           (javac)
#   Android SDK       build-tools 里的 d8, platforms 里的 android.jar
#
# 用法:
#   ANDROID_HOME=~/Android/Sdk ./tools/build-dex.sh
#   # 或显式指定
#   ANDROID_JAR=/path/android.jar D8=/path/d8 ./tools/build-dex.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
: "${ANDROID_JAR:=$ANDROID_HOME/platforms/android-35/android.jar}"
: "${D8:=$ANDROID_HOME/build-tools/35.0.0/d8}"

if [ ! -f "$ANDROID_JAR" ]; then
  echo "android.jar not found: $ANDROID_JAR" >&2
  echo "set ANDROID_HOME or ANDROID_JAR" >&2
  exit 1
fi
if [ ! -x "$D8" ] && ! command -v d8 >/dev/null 2>&1; then
  echo "d8 not found: $D8" >&2
  exit 1
fi

BUILD="$ROOT/build"
rm -rf "$BUILD"
mkdir -p "$BUILD/classes" "$BUILD/dex"

echo "==> javac"
javac -source 8 -target 8 -encoding UTF-8 -nowarn \
  -bootclasspath "$ANDROID_JAR" \
  -d "$BUILD/classes" \
  src/ppu/IconDump.java

echo "==> d8"
"$D8" --lib "$ANDROID_JAR" --min-api 26 \
  --output "$BUILD/dex" \
  "$BUILD/classes/ppu/IconDump.class"

cp "$BUILD/dex/classes.dex" bin/icons.dex
echo "==> bin/icons.dex updated ($(wc -c < bin/icons.dex) bytes)"
