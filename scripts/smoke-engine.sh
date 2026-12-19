#!/bin/bash
# Formats a scratch image with the built mkntfs and checks macOS itself can mount it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
IMG="$TMP/smoke.img"
trap 'hdiutil detach "$DEV" -force >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT
DEV=""
mkfile -n 64m "$IMG"
"$ROOT/build/engine/sbin/mkntfs" -F -Q -L TEST -c 4096 "$IMG" > "$TMP/mkntfs.log" 2>&1 || { cat "$TMP/mkntfs.log"; exit 1; }
OUT="$(hdiutil attach -readonly -imagekey diskimage-class=CRawDiskImage "$IMG")"
DEV="$(echo "$OUT" | head -1 | awk '{print $1}')"
MNT="$(echo "$OUT" | grep -o '/Volumes/.*' | head -1)"
[ "$MNT" = "/Volumes/TEST" ] || [[ "$MNT" == /Volumes/TEST* ]] || { echo "unexpected mount: $OUT"; exit 1; }
echo "OK"
