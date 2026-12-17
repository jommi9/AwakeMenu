#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
project_dir="$PWD"
build_dir="$project_dir/build"
app="$build_dir/AwakeMenu.app"
mkdir -p "$build_dir"
staging_dir="$(mktemp -d "$build_dir/.staging.XXXXXX")"
trap 'rm -rf "$staging_dir"' EXIT
staged_app="$staging_dir/AwakeMenu.app"

mkdir -p "$staged_app/Contents/MacOS"
cp Info.plist "$staged_app/Contents/Info.plist"

# Universal binary: Apple silicon + Intel.
# SWIFTC overrides the compiler, e.g. a swift.org toolchain when the Command
# Line Tools compiler does not match its SDK (pair it with SDKROOT).
if [ -n "${SWIFTC:-}" ]; then swiftc=("$SWIFTC"); else swiftc=(xcrun swiftc); fi

slices=()
for arch in arm64 x86_64; do
    "${swiftc[@]}" -O -target "$arch-apple-macos13.0" \
        -module-cache-path "$build_dir/module-cache" \
        -o "$staging_dir/AwakeMenu-$arch" ./*.swift
    slices+=("$staging_dir/AwakeMenu-$arch")
done
/usr/bin/lipo -create "${slices[@]}" -output "$staged_app/Contents/MacOS/AwakeMenu"

/usr/bin/codesign --force --sign - "$staged_app"
/usr/bin/codesign --verify --strict "$staged_app"

rm -rf "$app"
mv "$staged_app" "$app"
printf '%s\n' "$app"
