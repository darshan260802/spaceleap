#!/bin/sh
# Runs the core tests. Works with Command Line Tools alone, where the test macros need an explicit path.
set -eu
cd "$(dirname "$0")/.."
PLUGINS="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
if [ -d "$PLUGINS" ]; then
    exec swift test --scratch-path .build/tests -Xswiftc -plugin-path -Xswiftc "$PLUGINS" "$@"
fi
exec swift test --scratch-path .build/tests "$@"
