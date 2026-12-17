#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=build/AGYClipboard.app
mkdir -p "$app/Contents/MacOS"
plutil -lint Info.plist
install -m 644 Info.plist "$app/Contents/Info.plist"
xcrun swiftc -swift-version 5 -O AGYClipboard.swift -o "$app/Contents/MacOS/AGYClipboard"
codesign --force --sign - "$app"
codesign --verify --strict --verbose "$app"
echo "$app"
