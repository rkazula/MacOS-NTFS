#!/bin/bash
# Runs the test suite. The explicit plugin path works around Command Line Tools
# intermittently failing to locate the Swift Testing macro plugin.
set -euo pipefail
cd "$(dirname "$0")/.."
# Tests work on scratch disk images (some of them gigabytes). Remove them before and
# after every run so they cannot fill the disk.
detach_leftovers() {
  # Images a killed test run left attached.
  hdiutil info 2>/dev/null | awk '/^image-path/ {mine = ($0 ~ /\/ntfsm-/)} /^\/dev\/disk[0-9]+[ \t]/ {if (mine) print $1; mine = 0}' |
    while read -r dev; do hdiutil detach "$dev" -force >/dev/null 2>&1 || true; done
}
cleanup() { detach_leftovers; rm -rf "${TMPDIR:-/tmp/}"ntfsm-* /tmp/nm-*.sock 2>/dev/null || true; }
cleanup
trap cleanup EXIT
swift test -Xswiftc -plugin-path \
  -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing "$@"
