#!/usr/bin/env bash
# Explicit local-only, Debug, test-only capture. Never attaches to a generic booted simulator.
set -euo pipefail
if [[ $# != 4 ]]; then
    echo 'Usage: run-private-matrix-profile.sh PROFILE UUID APPROVED_PRIVATE_LOCK NEW_PRIVATE_RUN_DIR' >&2
    exit 64
fi
profile=$1
udid=$2
lock=$3
output=$4
case "$profile" in
    iphone) scheme=iWatch-FullPhoneCapture; watcher=; model=com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro ;;
    duo-outer) scheme=iWatch-FullDuoFoldedCapture; watcher=; model=com.apple.CoreSimulator.SimDeviceType.iPhone-Duo ;;
    duo-inner) scheme=iWatch-FullDuoUnfoldedCapture; watcher=--duo-unfolded; model=com.apple.CoreSimulator.SimDeviceType.iPhone-Duo ;;
    ipad) scheme=iWatch-FullIPadCapture; watcher=--five-scenes; model=com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB ;;
    *) echo 'Unknown capture profile' >&2; exit 64 ;;
esac
[[ "$udid" =~ ^[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}$ ]] ||
    { echo 'Use the exact UUID of a dedicated simulator' >&2; exit 64; }
[[ "$(uname -s)" == Darwin ]] || { echo 'Xcode 27.3 is required' >&2; exit 69; }
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fix="$repo/iWatch/MarketingCaptureMatrixArt"
sha="$(git -C "$repo" rev-parse HEAD)"
[[ -z "$(git -C "$repo" status --porcelain --untracked-files=all)" ]] ||
    { echo 'Use the clean capture commit' >&2; exit 65; }
[[ -z "$(git -C "$repo" ls-files -- "$fix")" ]] || { echo 'Private fixture unexpectedly tracked' >&2; exit 65; }
python3 -B - "$here" "$fix" "$lock" "$output" "$repo" <<'PY'
import json, sys
from pathlib import Path

sys.path.insert(0, sys.argv[1])
from private_matrix_inputs import inventory
if inventory(Path(sys.argv[2])) != json.loads(Path(sys.argv[3]).read_text()):
    raise SystemExit("Private fixture does not match the exact approved lock")
out, repo = Path(sys.argv[4]).resolve(), Path(sys.argv[5]).resolve()
if repo == out or repo in out.parents or not out.parent.is_dir() or out.exists():
    raise SystemExit("Use a new private output directory outside the repository")
PY
state="$(xcrun simctl list devices --json | python3 -c '
import json, sys
expected, common, profile = sys.argv[1:]
rows = [r for r in json.load(sys.stdin)["devices"]["com.apple.CoreSimulator.SimRuntime.iOS-27-3"]
        if r.get("udid", "").lower() == expected.lower() and r.get("isAvailable")]
models = {common}
if profile == "ipad":
    models.add("com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-16GB")
if len(rows) != 1 or rows[0].get("deviceTypeIdentifier") not in models or not rows[0].get("name","").startswith("ARC iWatch Matrix"):
    raise SystemExit("Expected a dedicated ARC iWatch Matrix simulator for the exact model and iOS 27.3")
print(rows[0]["state"])
' "$udid" "$model" "$profile")"
case "$state" in
    Shutdown) xcrun simctl boot "$udid" ;;
    Booted) ;;
    *) echo "Unexpected simulator state: $state" >&2; exit 65 ;;
esac
umask 077
mkdir "$output"
output="$(cd "$output" && pwd)"
xcrun simctl bootstatus "$udid" -b > "$output/boot.log" 2>&1
if grep -q 'Data Migration Failed' "$output/boot.log"; then
    echo "The dedicated simulator failed data migration (see boot.log)" >&2
    exit 65
fi
xcrun simctl status_bar "$udid" override --time '9:41' --dataNetwork wifi --wifiMode active --wifiBars 3 --batteryState discharging --batteryLevel 100
args=(-project "$repo/iWatch.xcodeproj" -scheme "$scheme"
    -configuration Debug -destination "platform=iOS Simulator,id=$udid"
    -derivedDataPath "$output/DerivedData" -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO)
xcodebuild "${args[@]}" build-for-testing > "$output/build.log" 2>&1
pid=
trap 'if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi' EXIT
if [[ -n "$watcher" ]]; then
    python3 -Bu "$repo/ci_scripts/iwatch_landscape_probe.py" "$udid" "$watcher" > "$output/native.log" 2>&1 &
    pid=$!
fi
xcodebuild "${args[@]}" -disableAutomaticPackageResolution -resultBundlePath "$output/Result.xcresult" test-without-building > "$output/test.log" 2>&1
if [[ -n "$pid" ]]; then wait "$pid"; pid=; fi
printf '%s\n' '{"kind":"mac-native"}' > "$output/origin.json"
python3 -B "$here/full_ipad_result.py" "$output/Result.xcresult" "$output/captures" --profile "$profile" --base-sha "$sha" --origin "$output/origin.json"
