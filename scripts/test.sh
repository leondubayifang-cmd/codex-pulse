#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
developer_toolchain="$(xcode-select -p)"
test_frameworks="$developer_toolchain/Library/Developer/Frameworks"
test_plugins="$developer_toolchain/usr/lib/swift/host/plugins/testing"
if [[ -d "$test_plugins" && -d "$test_frameworks/Testing.framework" ]]; then
    swift test --disable-xctest -Xswiftc -plugin-path -Xswiftc "$test_plugins" \
        -Xswiftc -F -Xswiftc "$test_frameworks" -Xlinker -F -Xlinker "$test_frameworks" \
        -Xlinker -rpath -Xlinker "$test_frameworks" "$@"
else
    swift test "$@"
fi
