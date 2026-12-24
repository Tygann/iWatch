#!/usr/bin/env bash
# Creates, boots and removes only a simulator created by this script. Never uses a personal device.
set -euo pipefail
if [[ "$#" != 1 ]]; then
    printf 'Usage: %s NEW_OUTPUT_DIRECTORY\n' "$0" >&2
    exit 64
fi
[[ "$(uname -s)" == Darwin ]] || { echo 'Capture requires macOS and Xcode.' >&2; exit 69; }
case "$1" in /*) output="$1";; *) output="$PWD/$1";; esac
[[ ! -e "$output" && ! -L "$output" ]] || { echo "Output already exists: $output" >&2; exit 73; }
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
work="$(mktemp -d "${TMPDIR:-/tmp}/iwatch-marketing.XXXXXXXX")"
sim=''
clean() {
    if [[ "$sim" =~ ^[0-9a-fA-F-]{36}$ ]]; then
        xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true
        xcrun simctl delete "$sim" >/dev/null 2>&1 || true
    fi
    rm -rf -- "$work"
}
trap clean EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
runtime="${IWATCH_CAPTURE_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-2}"
type="com.apple.CoreSimulator.SimDeviceType.iPhone-17"
version="$(xcodebuild -version | paste -sd ' ' -)"
sim="$(xcrun simctl create "iWatch Capture $(basename "$work")" "$type" "$runtime")"
[[ "$sim" =~ ^[0-9a-fA-F-]{36}$ ]] || { echo "Simulator creation failed." >&2; exit 70; }
xcrun simctl bootstatus "$sim" -b
xcrun simctl ui "$sim" appearance dark
xcrun simctl status_bar "$sim" override --time '9:41' --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState unplugged --batteryLevel 100
derived="$work/derived"
action=test
if [[ -n "${IWATCH_CAPTURE_DERIVED:-}" ]]; then
    [[ -d "$IWATCH_CAPTURE_DERIVED" ]] || { echo 'Shared DerivedData not found.' >&2; exit 66; }
    derived="$IWATCH_CAPTURE_DERIVED"
    action=test-without-building
fi
TEST_RUNNER_IWATCH_MARKETING_CAPTURE=1 xcodebuild "$action" \
    -project iWatch.xcodeproj -scheme iWatch-LegacyThreeScreenCapture -configuration Debug \
    -destination "platform=iOS Simulator,id=$sim" -derivedDataPath "$derived" \
    -resultBundlePath "$work/capture.xcresult" \
    -parallel-testing-enabled NO -only-testing:iWatchUITests/MarketingCaptureUITests/testCaptureThreeScreens \
    CODE_SIGNING_ALLOWED=NO
tree_status=clean
[[ -z "$(git status --porcelain --untracked-files=normal)" ]] || tree_status=local-patch
IWATCH_CAPTURE_SOURCE_STATUS="$tree_status" bash scripts/marketing/export-iwatch-result.sh \
    "$work/capture.xcresult" "$output" "$(git rev-parse HEAD)" "$runtime" "$version"
