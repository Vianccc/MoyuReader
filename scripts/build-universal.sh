#!/bin/bash
# 构建 universal（arm64 + x86_64）「摸鱼阅读.app」
set -e
HERE="$(cd "$(dirname "$0")/.." && pwd)"
APP="$HERE/摸鱼阅读.app"
BIN="MoyuReader"
SDK="$(xcrun --show-sdk-path)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for ARCH in arm64 x86_64; do
  xcrun clang \
    -fobjc-arc -O2 -Wall \
    -arch "$ARCH" \
    -mmacosx-version-min=13.0 \
    -isysroot "$SDK" \
    "$HERE/Sources/MoyuReader.m" \
    -o "$TMP/$BIN-$ARCH" \
    -framework Cocoa -framework WebKit -framework Carbon
done

lipo -create "$TMP/$BIN-arm64" "$TMP/$BIN-x86_64" -output "$APP/Contents/MacOS/$BIN"
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
cp "$HERE/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
codesign --force --sign - "$APP" 2>/dev/null || true
echo "构建完成（universal）：$APP"
lipo -info "$APP/Contents/MacOS/$BIN"