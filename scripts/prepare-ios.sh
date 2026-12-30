#!/bin/bash
# Build the same device dependencies locally and on the macOS runner.
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
    ""|--ish-only) ;;
    *) echo "Usage: bash scripts/prepare-ios.sh [--ish-only]" >&2; exit 2 ;;
esac

if [[ "${1:-}" != --ish-only ]]; then
    for tool in brew xcodebuild xcrun meson ninja pkg-config go cargo rustc rustup; do
        if ! command -v "$tool" >/dev/null; then
            echo "Missing $tool. See BUILDING.md for the macOS build prerequisites." >&2
            exit 1
        fi
    done
fi

rev="$(cat deps/ish-arm64.rev)"
if [[ ! -e deps/ish ]]; then
    git init deps/ish
    git -C deps/ish remote add origin https://github.com/54zhien/ish-arm64.git
    git -C deps/ish fetch --depth 1 origin "$rev"
    git -C deps/ish checkout --detach FETCH_HEAD
elif [[ ! -e deps/ish/.git || "$(git -C deps/ish rev-parse HEAD)" != "$rev" ]]; then
    echo "Expected deps/ish at $rev. Move your checkout aside or update it before retrying." >&2
    exit 1
fi
git -C deps/ish submodule update --init --recursive
if [[ "${1:-}" = --ish-only ]]; then exit 0; fi

export PATH="$(brew --prefix lld)/bin:$PATH"
./deps/build_lame.sh
./deps/build_ffmpeg.sh
./deps/build_ish.sh
./deps/prepare_alpine_rootfs.sh
./deps/build_rclone_ios.sh
bash ./deps/build_tinyasr_ios.sh

config=src/ios/Configs/ProviderCustomization.xcconfig
if [[ ! -f "$config" ]]; then cp "$config.example" "$config"; fi
