#!/bin/bash
# Runs the app against a scratch NTFS disk image: no password, no real device.
# Usage: scripts/dev-demo.sh [--snapshot <dir>]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
APP="$ROOT/build/NTFS Manager.app"
[ -d "$APP" ] || scripts/make-app.sh
swift build -c release --product ntfsm-devhelper >/dev/null
BIN="$(swift build -c release --show-bin-path)"
WORK="$(mktemp -d)"
IMG="$WORK/demo.img"
SOCK="/tmp/ntfsm-dev-$$.sock"
mkfile -n 256m "$IMG"
build/engine/sbin/mkntfs -F -Q -c 4096 -L DEMO "$IMG" >/dev/null
# A few sample files so the list is not empty (ntfscp comes from the same ntfs-3g build).
NTFSCP="$(ls -d vendor/ntfs-3g-*/ntfsprogs/ntfscp 2>/dev/null | head -1)"
if [ -x "$NTFSCP" ]; then
  echo "przykład" > "$WORK/raport.txt"
  mkfile -n 3m "$WORK/film.mkv"
  "$NTFSCP" -f "$IMG" "$WORK/raport.txt" "raport.txt" >/dev/null 2>&1 || true
  "$NTFSCP" -f "$IMG" "$WORK/film.mkv" "film.mkv" >/dev/null 2>&1 || true
  "$NTFSCP" -f "$IMG" "$WORK/raport.txt" "zażółć gęślą jaźń.txt" >/dev/null 2>&1 || true
fi
BUILD_ID="$(/usr/libexec/PlistBuddy -c 'Print :NTFSMBuildId' "$APP/Contents/Info.plist")"
"$BIN/ntfsm-devhelper" --socket "$SOCK" --build-id "$BUILD_ID" --mkntfs "$ROOT/build/engine/sbin/mkntfs" --image "demo=$IMG" &
HELPER=$!
trap 'kill $HELPER 2>/dev/null; rm -rf "$WORK" "$SOCK"' EXIT
sleep 0.5
NTFSM_SOCKET="$SOCK" NTFSM_DEMO_DEVICE=demo "$APP/Contents/MacOS/NTFSManager" "$@"
