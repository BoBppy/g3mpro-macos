#!/bin/zsh
set -euo pipefail

ROOT=${0:A:h}
cd "$ROOT"

VERSION=0.5.0
BUILD=50
HIDAPI_PREFIX=${HIDAPI_PREFIX:-$(brew --prefix hidapi)}
export HIDAPI_PREFIX
export MACOSX_DEPLOYMENT_TARGET=26.0

swift build -c release --arch arm64 --product G3MProControl
APP="$ROOT/dist/G3M Pro Control.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$ROOT/.build/arm64-apple-macosx/release/G3MProControl" "$APP/Contents/MacOS/G3MProControl"
cp -L "$HIDAPI_PREFIX/lib/libhidapi.0.dylib" "$APP/Contents/Frameworks/libhidapi.0.dylib"
codesign --remove-signature "$APP/Contents/Frameworks/libhidapi.0.dylib" 2>/dev/null || true
install_name_tool -id '@rpath/libhidapi.0.dylib' "$APP/Contents/Frameworks/libhidapi.0.dylib"
install_name_tool -change "$HIDAPI_PREFIX/lib/libhidapi.0.dylib" '@rpath/libhidapi.0.dylib' "$APP/Contents/MacOS/G3MProControl"
install_name_tool -add_rpath '@executable_path/../Frameworks' "$APP/Contents/MacOS/G3MProControl"

# Deterministic local vector icon: mouse silhouette + DPI crosshair.
ICONSET="$ROOT/.build/G3MProControl.iconset"
ICON_PNG="$ROOT/.build/G3MProControl-1024.png"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
swift "$ROOT/Tools/make_icon.swift" "$ICON_PNG"
for spec in "16 icon_16x16.png" "32 icon_16x16@2x.png" "32 icon_32x32.png" "64 icon_32x32@2x.png" "128 icon_128x128.png" "256 icon_128x128@2x.png" "256 icon_256x256.png" "512 icon_256x256@2x.png" "512 icon_512x512.png" "1024 icon_512x512@2x.png"; do
  size=${spec%% *}; name=${spec#* }
  sips -z "$size" "$size" "$ICON_PNG" --out "$ICONSET/$name" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/G3MProControl.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>G3MProControl</string>
<key>CFBundleIdentifier</key><string>local.g3mpro.control</string>
<key>CFBundleName</key><string>G3M Pro Control</string>
<key>CFBundleDisplayName</key><string>G3M Pro Control</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>CFBundleIconFile</key><string>G3MProControl.icns</string>
<key>CFBundleIconName</key><string>G3MProControl</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSArchitecturePriority</key><array><string>arm64</string></array>
<key>NSBluetoothAlwaysUsageDescription</key><string>读取 HECATE G3M Pro 的蓝牙电量。</string>
<key>NSInputMonitoringUsageDescription</key><string>与 G3M Pro 2.4G 接收器通信并读取板载配置。</string>
<key>NSHumanReadableCopyright</key><string>Local G3M Pro macOS utility</string>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --force --sign - "$APP/Contents/Frameworks/libhidapi.0.dylib"
codesign --force --sign - --requirements '=designated => identifier "local.g3mpro.control"' "$APP"
codesign --verify --deep --strict "$APP"
echo "$APP"
