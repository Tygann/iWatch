#!/bin/bash
set -euo pipefail
# Explicit manual matrix, only on the new isolated branch. No fallback to the old pilot.
if [[ "${CI_BRANCH:-}" == arc/iwatch-native-matrix && "${CI_WORKFLOW:-}" == 'Marketing Matrix '* ]]; then
  exec /bin/bash "$(cd "$(dirname "$0")" && pwd)/iwatch_matrix_action.sh"
fi
# Explicit manual pilot only; never act for production/default workflows.
[[ "${CI_XCODEBUILD_ACTION:-}" == test-without-building ]] || exit 0
if [[ "${CI_WORKFLOW:-}" == "iPad Capture Probe" && "${IWATCH_LANDSCAPE_PROBE:-}" == 1 ]]; then
  : # Preserve the historical synthetic workflow.
elif [[ "${CI_WORKFLOW:-}" == 'Marketing Capture (Private)' &&
        "${CI_BRANCH:-}" == arc/iwatch-native-capture-workflow &&
        "${IWATCH_PUBLIC_MOVIE_CAPTURE:-}" == 1 ]]; then
  : # The dedicated real-title scene, private Apple result only.
else
  exit 0
fi
: "${CI_TEST_DESTINATION_UDID:?Xcode Cloud did not nominate a test device}"
case "${CI_TEST_DESTINATION_DEVICE_TYPE:-}" in
  'iPad Pro 13-inch (M5)'|'iPad Pro 13-inch (M5) (12GB)'|'iPad Pro 13-inch (M5) (16GB)') ;;
  *) echo 'Unexpected iPad probe destination model.' >&2; exit 65 ;;
esac
[[ "${CI_TEST_DESTINATION_RUNTIME:-}" == 'iOS 27.3' ]] || { echo 'Unexpected iPad probe runtime.' >&2; exit 65; }
here="$(cd "$(dirname "$0")" && pwd)"
probe_log="$(mktemp -t iwatch-landscape-probe)"
/usr/bin/nohup /usr/bin/python3 "$here/iwatch_landscape_probe.py" "$CI_TEST_DESTINATION_UDID" </dev/null >"$probe_log" 2>&1 &
