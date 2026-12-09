#!/bin/bash
# 编译并打包成 .app。加参数 install 会装到 ~/Applications 并启动。
set -euo pipefail
cd "$(dirname "$0")"

NAME="ClaudeSessionMonitor"
APP="build/${NAME}.app"

swift build -c release
BIN=".build/release/${NAME}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/${NAME}"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# 图标
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
"$BIN" --make-icon "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# 本机自签名（让系统通知、开机启动可用）
codesign --force --deep --sign - "$APP"
echo "已打包：$APP"

if [ "${1:-}" = "install" ]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
  pkill -x "$NAME" 2>/dev/null || true
  sleep 0.5
  rm -rf "$DEST/${NAME}.app"
  cp -R "$APP" "$DEST/"
  open "$DEST/${NAME}.app"
  echo "已安装并启动：$DEST/${NAME}.app"
fi
