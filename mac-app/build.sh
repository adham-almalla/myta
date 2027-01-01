#!/bin/bash
# Builds Myta.app as one self-contained app (its engine and its own Java inside), installs it in /Applications
# and makes build/Myta.dmg to copy to another Mac.
#
# Needs, already built: ../desktop/build/install/visor-jvm (gradlew installDist), ../bridge/visor-bridge,
# ../develop/visor-develop. See the README.
#
# Signing: a "Developer ID Application" certificate if this Mac has one (no warning on other Macs), else
# "Apple Development", else ad-hoc. MYTA_SIGN="<identity>" picks one. With a Developer ID and a notary profile
# saved as "myta-notary" (xcrun notarytool store-credentials myta-notary), the .dmg is also notarized.
set -euo pipefail
cd "$(dirname "$0")"
ROOT=..
APP=build/Myta.app
ENGINE="$APP/Contents/Resources/engine"
JDK=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

for part in "$ROOT/desktop/build/install/visor-jvm/bin/visor-jvm" "$ROOT/bridge/visor-bridge" "$ROOT/develop/visor-develop"; do
  [ -x "$part" ] || { echo "missing $part: build it first (see README)"; exit 1; }
done

rm -rf "$APP" build/icon.iconset build/dmg build/Myta.dmg
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/icon.iconset

# The window.
xcrun swiftc -O -swift-version 5 -parse-as-library Myta.swift Setup.swift Style.swift \
  "$ROOT/MytaPhone/Sources/App/GlassesContours.swift" "$ROOT/MytaPhone/Sources/App/LoginBlockedView.swift" -o "$APP/Contents/MacOS/Myta" \
  -target arm64-apple-macos14.0
cp Info.plist "$APP/Contents/Info.plist"
cp brand/myta-logo-dark.png "$APP/Contents/Resources/"
# The iPhone app's type (Bricolage Grotesque, OFL), loaded through ATSApplicationFontsPath.
mkdir -p "$APP/Contents/Resources/Fonts"
cp "$ROOT"/MytaPhone/Resources/Fonts/*.ttf "$ROOT/MytaPhone/Resources/Fonts/OFL.txt" "$APP/Contents/Resources/Fonts/"

# The icon from brand/AppIcon-1024.png (made from brand/myta-logo-sheet.jpg).
for n in 16 32 128 256 512; do
  sips -z $n $n brand/AppIcon-1024.png --out "build/icon.iconset/icon_${n}x${n}.png" >/dev/null
  sips -z $((n * 2)) $((n * 2)) brand/AppIcon-1024.png --out "build/icon.iconset/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# The engine: the visor script, the Bluetooth bridge, the capture finisher, the JVM part and a small Java of its own.
mkdir -p "$ENGINE/bridge" "$ENGINE/develop"
cp "$ROOT/visor" "$ENGINE/visor"
cp "$ROOT/bridge/visor-bridge" "$ENGINE/bridge/"
cp "$ROOT/develop/visor-develop" "$ENGINE/develop/"
cp -R "$ROOT/desktop/build/install/visor-jvm" "$ENGINE/jvm"
rm -f "$ENGINE/jvm/bin/"*.bat
# Only the Java modules the engine uses (jdeps), plus elliptic curves for Meta's HTTPS during setup. Cached.
if [ ! -x build/runtime/bin/java ]; then
  rm -rf build/runtime
  "$JDK/bin/jlink" --add-modules java.base,java.instrument,java.naming,java.sql,jdk.unsupported,jdk.crypto.ec,jdk.localedata \
    --include-locales en --strip-debug --no-man-pages --no-header-files --compress zip-6 --output build/runtime
fi
cp -R build/runtime "$ENGINE/runtime"
"$ENGINE/runtime/bin/java" -version >/dev/null 2>&1 || { echo "the packed Java does not run"; exit 1; }

# Signing, inside out: every program and library in the engine, then the app.
SIGN="${MYTA_SIGN:-}"
if [ -z "$SIGN" ]; then
  ids="$(security find-identity -v -p codesigning)"
  SIGN="$(echo "$ids" | grep -o '"Developer ID Application[^"]*"' | head -1 | tr -d '"' || true)"
  [ -n "$SIGN" ] || SIGN="$(echo "$ids" | grep -o '"Apple Development[^"]*"' | head -1 | tr -d '"' || true)"
  [ -n "$SIGN" ] || SIGN="-"
fi
echo "Signing with: $SIGN"
sign() { codesign -f -s "$SIGN" --timestamp=none -o runtime "$@"; }
[[ "$SIGN" == Developer\ ID* ]] && sign() { codesign -f -s "$SIGN" --timestamp -o runtime "$@"; }
find "$ENGINE" -type f | while read -r f; do
  if file "$f" | grep -q "Mach-O"; then
    case "$f" in
      */runtime/bin/java) sign --entitlements Java.entitlements "$f" ;;
      *) sign "$f" ;;
    esac
  fi
done
sign "$APP"
codesign --verify --deep --strict "$APP"


rm -rf ~/Applications/Visor.app ~/Applications/Myta.app /Applications/Myta.app
cp -R "$APP" /Applications/
echo "Installed /Applications/Myta.app"

# The .dmg: Myta and a shortcut to Applications to drag it onto.
mkdir -p build/dmg
cp -R "$APP" build/dmg/
ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname Myta -srcfolder build/dmg -fs HFS+ -format UDZO build/Myta.dmg
rm -rf build/dmg
if [[ "$SIGN" == Developer\ ID* ]]; then
  codesign -f -s "$SIGN" --timestamp build/Myta.dmg
  if xcrun notarytool history --keychain-profile myta-notary >/dev/null 2>&1; then
    xcrun notarytool submit build/Myta.dmg --keychain-profile myta-notary --wait
    xcrun stapler staple build/Myta.dmg
  else
    echo "Not notarized: save a notary profile first (xcrun notarytool store-credentials myta-notary)"
  fi
fi
echo "Made $(pwd)/build/Myta.dmg ($(du -h build/Myta.dmg | cut -f1))"
