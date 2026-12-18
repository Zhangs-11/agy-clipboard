#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

tmp_bin="$(mktemp "${TMPDIR:-/tmp}/agy-clipboard-tests.XXXXXX")"
trap 'rm -f "$tmp_bin"' EXIT

xcrun swiftc -swift-version 5 ClipboardLogic.swift tests/ClipboardLogicTests.swift -o "$tmp_bin"
"$tmp_bin"
