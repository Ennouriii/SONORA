#!/bin/bash
# Builds the universal Release app and packages build/SONORA-<version>.dmg.
# Optional: SIGN_ID="Developer ID Application: …" to sign with your own certificate (default: ad-hoc).
set -euo pipefail
cd "$(dirname "$0")/.."
SIGN_ID="${SIGN_ID:--}"
xcodebuild build -project SONORA.xcodeproj -scheme SONORA -configuration Release -destination 'generic/platform=macOS' -derivedDataPath build/release ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO | grep -E "error:|warning:|\*\*" || true
APP=build/release/Build/Products/Release/SONORA.app; [[ -d "$APP" ]] || { echo "build failed"; exit 1; }
STAGE=build/stage; rm -rf "$STAGE"; mkdir -p "$STAGE"; ditto "$APP" "$STAGE/SONORA.app"; ln -s /Applications "$STAGE/Applications"
OPTIONS=(--force --sign "$SIGN_ID" --entitlements Config/SONORA.entitlements); [[ "$SIGN_ID" == "-" ]] || OPTIONS+=(--options runtime --timestamp)
codesign "${OPTIONS[@]}" "$STAGE/SONORA.app"; codesign --verify --strict --verbose=2 "$STAGE/SONORA.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$STAGE/SONORA.app/Contents/Info.plist"); DMG="build/SONORA-$VERSION.dmg"; rm -f "$DMG"
for i in 1 2 3 4; do hdiutil create -volname SONORA -srcfolder "$STAGE" -format UDZO -fs HFS+ "$DMG" && break; [[ $i == 4 ]] && exit 1; sleep 3; done
hdiutil verify "$DMG"
MOUNT=$(mktemp -d); hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MOUNT" >/dev/null
lipo -archs "$MOUNT/SONORA.app/Contents/MacOS/SONORA"; codesign --verify --strict "$MOUNT/SONORA.app" && echo "signature valid"; hdiutil detach "$MOUNT" >/dev/null
shasum -a 256 "$DMG"; ls -la "$DMG"
