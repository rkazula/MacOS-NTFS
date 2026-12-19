#!/bin/bash
# Runs the test suite. The explicit plugin path works around Command Line Tools
# intermittently failing to locate the Swift Testing macro plugin.
set -euo pipefail
cd "$(dirname "$0")/.."
exec swift test -Xswiftc -plugin-path \
  -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing "$@"
