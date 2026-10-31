#!/bin/bash
# Builds Myta.app and installs it in ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
OVERLAY=../bridge/overlay.yaml
APP=build/Myta.app

rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/icon.iconset
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc -O -swift-version 5 -parse-as-library Myta.swift Setup.swift -o "$APP/Contents/MacOS/Myta" \
  -target arm64-apple-macos14.0
cp Info.plist "$APP/Contents/Info.plist"
cp brand/myta-logo-dark.png brand/glasses.png brand/glasses-halo.png "$APP/Contents/Resources/"

# The icon from brand/AppIcon-1024.png (made from brand/myta-logo-sheet.jpg).
for n in 16 32 128 256 512; do
  sips -z $n $n brand/AppIcon-1024.png --out "build/icon.iconset/icon_${n}x${n}.png" >/dev/null
  sips -z $((n * 2)) $((n * 2)) brand/AppIcon-1024.png --out "build/icon.iconset/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

codesign -s - -f --deep "$APP"
mkdir -p ~/Applications
rm -rf ~/Applications/Visor.app ~/Applications/Myta.app
cp -R "$APP" ~/Applications/
echo "Installed ~/Applications/Myta.app"
