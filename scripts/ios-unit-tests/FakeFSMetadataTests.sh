#!/usr/bin/env bash
# Run the real host metadata writer against a temporary fakefs database.
# Add --bench to measure registration and shell snapshots after the checks.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d -t FakeFSMetadata.XXXXXXXX)"
trap 'rm -f "$tmp/check" "$tmp/module.modulemap"; rmdir "$tmp"' EXIT
flags=(-lsqlite3)
if [[ "$(uname -s)" == Linux ]]; then
    header=/usr/include/sqlite3.h
    if [[ ! -f "$header" ]]; then
        header="$HOME/.config/xtool/components/xcode/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/usr/include/sqlite3.h"
    fi
    printf 'module SQLite3 [system] { header "%s" export * }\n' "$header" > "$tmp/module.modulemap"
    flags=(-I "$tmp" -Xlinker -l:libsqlite3.so.0)
fi
swiftc -O -swift-version 5 "${flags[@]}" src/ios/iSH/ISHHostFileTree.swift src/ios/iSH/FakeFSMetadata.swift \
    scripts/ios-unit-tests/FakeFSMetadataRegression.swift -o "$tmp/check"
"$tmp/check" "$@"
