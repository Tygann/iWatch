#!/bin/sh
# The pilot is an opt-in for one exact internal preview revision, never a default.
set -eu

[ "${CI_XCODE_CLOUD:-}" = TRUE ] || exit 0
[ "${CI_WORKFLOW_ID:-}" = 9d1f80df-4e9f-44d0-ab8e-4c4c8f01d1c6 ] || exit 0
[ "${CI_BRANCH:-}" = arc/iwatch-fast-preview ] || exit 0
revision="${IWATCH_DUB_PILOT_COMMIT:-}"
case "$revision" in ''|*[!0-9a-f]*) exit 0 ;; esac
[ "${#revision}" -eq 40 ] && [ "${CI_COMMIT:-}" = "$revision" ] || exit 0
now="$(date -u +%s)"
[ "$now" -ge 1797206400 ] && [ "$now" -lt 1797724800 ] || exit 0

root="$(cd "$(dirname "$0")/.." && pwd)"
[ "$(git -C "$root" rev-parse HEAD)" = "$revision" ] || exit 0
plist="$root/iWatch/Info.plist"
plutil -replace iWatchEnglishDubInternalPreview -string YES "$plist"
plutil -lint "$plist" >/dev/null
echo "Enabled the bounded dub pilot in this exact internal checkout."
