#!/usr/bin/env bash
# Decode an authorized private Xcode Cloud or local test result via one exporter.
set -euo pipefail
if [[ $# != 5 ]]; then
    echo "Usage: $0 RESULT.xcresult NEW_OUTPUT_DIRECTORY SOURCE_SHA IOS_RUNTIME XCODE_VERSION" >&2
    exit 64
fi
[[ "$(uname -s)" == Darwin ]] || { echo 'XCResult export requires macOS and Xcode.' >&2; exit 69; }
[[ -d "$1" && "$1" == *.xcresult ]] || { echo 'Expected an extracted Xcode test result bundle.' >&2; exit 66; }
[[ "$3" =~ ^[0-9a-fA-F]{40}$ ]] || { echo 'Use the exact 40-character source commit from the build.' >&2; exit 65; }
scripts="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/iwatch-export.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
xcrun xcresulttool export attachments --path "$1" --output-path "$work/attachments"
python3 -B "$scripts/export-captures.py" "$work/attachments" "$2" \
    --device 'iPhone 17' --runtime "$4" --xcode-version "$5" \
    --base-sha "$3" --working-tree-status "${IWATCH_CAPTURE_SOURCE_STATUS:-clean}"
