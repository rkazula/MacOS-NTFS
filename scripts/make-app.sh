#!/bin/bash
# Builds everything and assembles "build/NTFS Manager.app" (ad-hoc signed).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
[ -f build/engine/lib/libntfs-3g.a ] || scripts/build-engine.sh
swift build -c release --product NTFSManager
swift build -c release --product ntfshelperd
BIN="$(swift build -c release --show-bin-path)"
APP="$ROOT/build/NTFS Manager.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/NTFSManager" "$APP/Contents/MacOS/NTFSManager"
cp "$BIN/ntfshelperd" "$APP/Contents/Resources/ntfshelperd"
cp build/engine/sbin/mkntfs "$APP/Contents/Resources/mkntfs"
cp LICENSE "$APP/Contents/Resources/LICENSE"
[ -f Resources/AppIcon.icns ] || scripts/make-icns.sh
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The app compares this id with the installed helper's to detect an outdated helper.
BUILD_ID="$(cat "$APP/Contents/Resources/ntfshelperd" "$APP/Contents/Resources/mkntfs" | shasum -a 256 | cut -c1-16)"
sed "s/__BUILD_ID__/$BUILD_ID/" Resources/Info.plist > "$APP/Contents/Info.plist"
codesign --force --sign - "$APP/Contents/Resources/ntfshelperd" "$APP/Contents/Resources/mkntfs"
codesign --force --sign - "$APP"
echo "built $APP (helper build id $BUILD_ID)"
