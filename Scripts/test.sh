#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
if developer_dir=$(xcode-select -p 2>/dev/null); then
    testing_plugins="$developer_dir/usr/lib/swift/host/plugins/testing"
    if [ -d "$testing_plugins" ]; then
        set -- -Xswiftc -plugin-path -Xswiftc "$testing_plugins" "$@"
    fi
fi
exec swift test --disable-xctest --enable-swift-testing "$@"
