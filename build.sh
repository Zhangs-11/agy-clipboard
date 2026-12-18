#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

app="build/AGYClipboard.app"
min_macos="${MIN_MACOS:-13.0}"
# Default to native host architecture: ad-hoc signed universal binaries produce a
# compound `cdhash ... or cdhash ...` requirement that macOS Accessibility TCC
# can fail to trust on Apple Silicon. Override with ARCHS="arm64 x86_64" when
# signing with a Developer ID certificate.
archs="${ARCHS:-$(uname -m)}"
sources=(ClipboardLogic.swift AGYClipboard.swift)

rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
plutil -lint Info.plist
install -m 644 Info.plist "$app/Contents/Info.plist"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/agy-clipboard-build.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

slices=()
for arch in $archs; do
    slice="$tmp_dir/AGYClipboard-$arch"
    xcrun swiftc -swift-version 5 -target "${arch}-apple-macos${min_macos}" -O "${sources[@]}" -o "$slice"
    slices+=("$slice")
done

out_bin="$app/Contents/MacOS/AGYClipboard"
if [[ "${#slices[@]}" -eq 1 ]]; then
    install -m 755 "${slices[0]}" "$out_bin"
else
    lipo -create "${slices[@]}" -output "$out_bin"
    chmod 755 "$out_bin"
fi

codesign --force --sign - "$app"
codesign --verify --strict --verbose "$app"
lipo -info "$out_bin"
echo "$app"
