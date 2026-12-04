#!/bin/bash
# 构建「摸鱼阅读.app」——Objective-C + AppKit/WebKit，无第三方依赖
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
APP="$ROOT/摸鱼阅读.app"
BIN="MoyuReader"
SDK="$(xcrun --show-sdk-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

xcrun clang \
  -fobjc-arc -O2 -Wall \
  -mmacosx-version-min=13.0 \
  -isysroot "$SDK" \
  "$HERE/Sources/MoyuReader.m" \
  -o "$APP/Contents/MacOS/$BIN" \
  -framework Cocoa -framework WebKit -framework Carbon

cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
cp "$HERE/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
codesign --force --sign - "$APP" 2>/dev/null || true
echo "构建完成：$APP"
