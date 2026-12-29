#!/usr/bin/env bash
# Standalone WSL/Linux tests. No real app container, Keychain or network.
set -euo pipefail
cd "$(dirname "$0")/../.."
tests=scripts/ios-unit-tests
providers=src/ios/Providers
tmp="$(mktemp -d -t ProviderDBOAuthRefresh.XXXXXXXX)"
trap 'rm -f "$tmp/ProviderDB" "$tmp/OAuthRefresh" "$tmp/module.modulemap"; rmdir "$tmp"' EXIT

swiftc -swift-version 6 "$providers/OAuthRefreshSingleFlight.swift" \
    "$tests/OAuthRefreshRegression.swift" -o "$tmp/OAuthRefresh"
timeout 20s "$tmp/OAuthRefresh"

# WSL may have the SQLite runtime without the development headers. In that
# case use the public C declarations shipped with the local xtool SDK.
header=/usr/include/sqlite3.h
if [[ ! -f "$header" ]]; then
    header="$HOME/.config/xtool/components/xcode/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/usr/include/sqlite3.h"
fi
printf 'module SQLite3 [system] { header "%s" export * }\n' "$header" > "$tmp/module.modulemap"
swiftc -swift-version 5 -I "$tmp" -Xlinker -l:libsqlite3.so.0 \
    "$providers/ProviderConfigDB.swift" "$providers/OAuthRefreshSingleFlight.swift" \
    "$tests/ProviderDBRegression.swift" -o "$tmp/ProviderDB"
"$tmp/ProviderDB"
