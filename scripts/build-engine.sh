#!/bin/bash
# Builds libntfs-3g (static) and mkntfs without the FUSE driver into build/engine.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$("$ROOT/scripts/fetch-ntfs3g.sh")"
PREFIX="$ROOT/build/engine"
mkdir -p "$PREFIX"
cd "$SRC"
# The autotools install step breaks on spaces in paths, so configure with a
# neutral prefix and copy the build products out by hand.
# Match the deployment target of the Swift package so the linker does not complain.
export CFLAGS="-g -O2 -mmacosx-version-min=14.0"
[ -f Makefile ] && make clean > /dev/null 2>&1 || true
./configure --disable-ntfs-3g --enable-static --disable-shared --disable-ldconfig \
  --disable-mount-helper --without-hd --prefix=/usr/local > "$PREFIX/configure.log" 2>&1
make -j"$(sysctl -n hw.ncpu)" > "$PREFIX/make.log" 2>&1
mkdir -p "$PREFIX/lib" "$PREFIX/sbin" "$PREFIX/include/ntfs-3g"
cp libntfs-3g/.libs/libntfs-3g.a "$PREFIX/lib/"
cp ntfsprogs/mkntfs "$PREFIX/sbin/"
cp include/ntfs-3g/*.h config.h "$PREFIX/include/ntfs-3g/"
test -f "$PREFIX/lib/libntfs-3g.a"
test -x "$PREFIX/sbin/mkntfs"
echo "engine built in $PREFIX"
