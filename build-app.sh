#!/bin/bash
# Builds "build/Keep Awake.app" (ad-hoc signed) from the SwiftPM package.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="build/Keep Awake.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$(swift build -c release --show-bin-path)/KeepAwake" "$APP/Contents/MacOS/KeepAwake"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Keep Awake</string>
  <key>CFBundleDisplayName</key><string>Keep Awake</string>
  <key>CFBundleIdentifier</key><string>com.local.keepawake</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>KeepAwake</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>0.1.0</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign -s - --force "$APP"
echo "Built: $PWD/$APP"
