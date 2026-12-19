#!/bin/bash
# Downloads the pinned official ntfs-3g release tarball and verifies its checksum.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="2026.12.17"
SHA256="dc40c20fbfc559629155980c58e71e3565a127775129715e765e6ec940f5b774"
URL="https://tuxera.com/opensource/ntfs-3g_ntfsprogs-${VERSION}.tgz"
TARBALL="$ROOT/vendor/ntfs-3g_ntfsprogs-${VERSION}.tgz"
SRC="$ROOT/vendor/ntfs-3g-${VERSION}"

mkdir -p "$ROOT/vendor"
[ -f "$TARBALL" ] || curl -fsSL -o "$TARBALL" "$URL"
ACTUAL="$(shasum -a 256 "$TARBALL" | cut -d' ' -f1)"
if [ "$ACTUAL" != "$SHA256" ]; then
  echo "checksum mismatch for $TARBALL: expected $SHA256, got $ACTUAL" >&2
  exit 1
fi
if [ ! -d "$SRC" ]; then
  tar -xzf "$TARBALL" -C "$ROOT/vendor"
  for p in "$ROOT"/scripts/patches/*.patch; do
    [ -e "$p" ] && patch -d "$SRC" -p1 < "$p"
  done
fi
echo "$SRC"
