#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

version="${VERSION_OVERRIDE:-$(tr -d '[:space:]' < VERSION)}"
build="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
rm -rf "dist/Chrome History Vault.app"
app="dist/Chrome History Vault.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
mkdir -p "$PWD/.build/clang-cache"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"

binaries=()
for architecture in arm64 x86_64; do
    triple="$architecture-apple-macosx13.0"
    swift build -c release --triple "$triple" "$@"
    binary_dir="$(swift build -c release --triple "$triple" "$@" --show-bin-path)"
    binaries+=("$binary_dir/HistoryVault")
done

lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/HistoryVault"
chmod +x "$app/Contents/MacOS/HistoryVault"
sed -e "s/@VERSION@/$version/g" -e "s/@BUILD@/$build/g" scripts/Info.plist > "$app/Contents/Info.plist"
xcrun swift scripts/make-icon.swift "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
lipo "$app/Contents/MacOS/HistoryVault" -verify_arch arm64 x86_64
archive="dist/ChromeHistoryVault-$version-macOS-universal.zip"
temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
ditto -c -k --sequesterRsrc --keepParent "$app" "$temporary/release.zip"
mv "$temporary/release.zip" "$archive"
(cd dist && shasum -a 256 "$(basename "$archive")" > "$(basename "$archive").sha256")
