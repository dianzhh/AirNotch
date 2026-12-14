#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
INSTALL_APP="${1:-/Applications/AirNotch.app}"
APP_VERSION="${AIRNOTCH_VERSION:-1.0.0}"

echo "==> [1/5] Compiling MediaBridge.dylib (arm64)..."
mkdir -p "$BUILD_DIR"
clang -dynamiclib -O2 -fobjc-arc -arch arm64 \
  -framework Foundation -framework AppKit \
  "$ROOT_DIR/MediaBridge/MediaBridge.m" \
  -o "$BUILD_DIR/MediaBridge.dylib"

echo "==> [2/5] Building AirNotch Swift Release binary..."
cd "$ROOT_DIR"
swift build -c release --arch arm64
SWIFT_BIN="$ROOT_DIR/.build/arm64-apple-macosx/release/AirNotch"

echo "==> [3/5] Generating Retina AppIcon.icns..."
rm -rf "$BUILD_DIR/AppIcon.iconset" "$BUILD_DIR/AppIcon.icns"
swift "$ROOT_DIR/Scripts/generate_icon.swift" "$BUILD_DIR/AppIcon.iconset"
iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$BUILD_DIR/AppIcon.icns"

echo "==> [4/5] Assembling $INSTALL_APP..."
if [[ "$INSTALL_APP" == "/Applications/AirNotch.app" ]]; then
  pkill -x "AirNotch" 2>/dev/null || true
fi
rm -rf "$INSTALL_APP"
mkdir -p "$INSTALL_APP/Contents/MacOS" "$INSTALL_APP/Contents/Resources"

cp "$SWIFT_BIN" "$INSTALL_APP/Contents/MacOS/AirNotch"
chmod +x "$INSTALL_APP/Contents/MacOS/AirNotch"

cp "$BUILD_DIR/AppIcon.icns" "$INSTALL_APP/Contents/Resources/AppIcon.icns"
cp "$BUILD_DIR/MediaBridge.dylib" "$INSTALL_APP/Contents/Resources/MediaBridge.dylib"
cp "$ROOT_DIR/MediaBridge/mediabridge.pl" "$INSTALL_APP/Contents/Resources/mediabridge.pl"
chmod +x "$INSTALL_APP/Contents/Resources/mediabridge.pl"

cat > "$INSTALL_APP/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>AirNotch</string>
    <key>CFBundleExecutable</key>
    <string>AirNotch</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.dianzh.AirNotch</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AirNotch</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>用于点击封面时快速激活对应播放器窗口。</string>
</dict>
</plist>
PLIST

echo "==> [5/5] Ad-hoc signing $INSTALL_APP..."
codesign --force --sign - "$INSTALL_APP/Contents/Resources/MediaBridge.dylib"
codesign --force --deep --sign - "$INSTALL_APP"
xattr -cr "$INSTALL_APP" 2>/dev/null || true

echo "==> Done! Installed at: $INSTALL_APP"
du -sh "$INSTALL_APP"
