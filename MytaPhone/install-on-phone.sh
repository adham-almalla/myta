#!/bin/zsh
# Build Myta and install it straight onto the paired iPhone (USB or same Wi-Fi, phone unlocked): ~2 min, no TestFlight.
set -e
cd "${0:A:h}"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodegen generate >/dev/null
nice -n 15 xcodebuild -project MytaPhone.xcodeproj -scheme Myta -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath build/devdd -jobs 5 build -allowProvisioningUpdates | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
app=build/devdd/Build/Products/Release-iphoneos/Myta.app
xcrun devicectl device install app --device "${MYTA_DEVICE:?set MYTA_DEVICE to your iPhone id (xcrun devicectl list devices)}" "$app"
