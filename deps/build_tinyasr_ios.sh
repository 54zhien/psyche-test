#!/usr/bin/env bash
# Build the TinyASR C API without checking out upstream's language packs.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
src="$root/deps/tinyasr"
out="$root/deps/frameworks/TinyASR.xcframework"
assets="$root/deps/resources/tinyasr"
rev="$(tr -d '\r\n' < deps/tinyasr.rev)"

if [[ ! -e "$src" ]]; then
    git init "$src"
    git -C "$src" remote add origin https://github.com/dkaraush/tinyasr.git
    # stdin keeps Git Bash from treating sparse patterns as Windows paths.
    printf '%s\n' '/Cargo.toml' '/LICENSE' '/include/' '/src/' |
        git -C "$src" sparse-checkout set --no-cone --stdin
    git -C "$src" fetch --depth 1 --filter=blob:none origin "$rev"
    git -C "$src" checkout --detach FETCH_HEAD
fi
if [[ ! -d "$src/.git" || "$(git -C "$src" rev-parse HEAD)" != "$rev" ]]; then
    echo "Expected deps/tinyasr at $rev. Preserve local edits and move the checkout aside before retrying." >&2
    exit 1
fi

rustup target add aarch64-apple-ios aarch64-apple-ios-sim
cargo build --manifest-path "$src/Cargo.toml" --target-dir "$src/target" \
    --release --features c-api --target aarch64-apple-ios --target aarch64-apple-ios-sim

device="$src/target/aarch64-apple-ios/release/libtinyasr.a"
sim="$src/target/aarch64-apple-ios-sim/release/libtinyasr.a"
mkdir -p "$root/deps/frameworks" "$assets"
work="$(mktemp -d "$root/deps/frameworks/.tinyasr.XXXXXX")"
trap 'rm -rf "$work"' EXIT
framework="$work/TinyASR.xcframework"
if [[ "$(uname -s)" == Darwin ]]; then
    xcodebuild -create-xcframework \
        -library "$device" -headers "$src/include" \
        -library "$sim" -headers "$src/include" \
        -output "$framework"
else
    # Mirror Xcode's static-library layout for cross-build checks.
    mkdir -p "$framework"
    {
        echo '<?xml version="1.0" encoding="UTF-8"?>'
        echo '<plist version="1.0"><dict><key>CFBundlePackageType</key><string>XFWK</string>'
        echo '<key>XCFrameworkFormatVersion</key><string>1.0</string><key>AvailableLibraries</key><array>'
        for slice in ios-arm64 ios-arm64-simulator; do
            lib="$device"
            if [[ "$slice" == *-simulator ]]; then lib="$sim"; fi
            mkdir -p "$framework/$slice/Headers"
            cp "$src/include/"{tinyasr,tinylid}.h "$framework/$slice/Headers/"
            cp "$lib" "$framework/$slice/"
            echo "<dict><key>LibraryIdentifier</key><string>$slice</string>"
            echo '<key>LibraryPath</key><string>libtinyasr.a</string><key>HeadersPath</key><string>Headers</string>'
            echo '<key>SupportedArchitectures</key><array><string>arm64</string></array>'
            echo '<key>SupportedPlatform</key><string>ios</string>'
            if [[ "$slice" == *-simulator ]]; then
                echo '<key>SupportedPlatformVariant</key><string>simulator</string>'
            fi
            echo '</dict>'
        done
        echo '</array></dict></plist>'
    } > "$framework/Info.plist"
fi
if [[ -e "$out" ]]; then mv "$out" "$work/previous"; fi
mv "$framework" "$out"

model_rev="0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"
verify_asset() {
    local path="$1" expected="$2"
    if command -v sha256sum >/dev/null; then
        echo "$expected  $path" | sha256sum -c -
    else
        echo "$expected  $path" | shasum -a 256 -c -
    fi
}

fetch_asset() {
    local file="$1" compressed="$2" unpacked="$3"
    if [[ -s "$assets/$file" ]] && verify_asset "$assets/$file" "$unpacked"; then
        return 0
    fi
    curl -fLsS --retry 3 -o "$work/$file.gz" \
        "https://huggingface.co/TelegramMessenger/TinyASR/resolve/$model_rev/models/$file.gz"
    verify_asset "$work/$file.gz" "$compressed"
    gzip -dc "$work/$file.gz" > "$work/$file"
    verify_asset "$work/$file" "$unpacked"
    mv "$work/$file" "$assets/$file"
}
fetch_asset silero_vad.onnx \
    4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13 \
    f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31
fetch_asset tinypar.tpar \
    cc84c450dd4e4fd84932e09f1e4154cced22ce2026a2e949d26ceeca072a4d50 \
    0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9
du -sh "$out" "$assets/"{silero_vad.onnx,tinypar.tpar}
