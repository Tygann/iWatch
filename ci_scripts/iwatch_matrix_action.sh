#!/bin/bash
# Private test-only lane; scope and profile are verified on both Apple hosts.
set -euo pipefail
[[ "${CI_XCODE_CLOUD:-}" == TRUE ]] ||
    { echo 'Apple matrix requires the private Xcode Cloud test lane' >&2; exit 65; }
[[ "${CI_XCODE_SCHEME:-}" == 'iWatch-MarketingCapture' ]] ||
    { echo 'Unexpected scheme for private matrix' >&2; exit 65; }
case "${CI_WORKFLOW:-}:${IWATCH_MATRIX_PROFILE:-}" in
    'Marketing Matrix iPhone (Private):iphone') pattern='iPhone 18 Pro'; watcher= ;;
    'Marketing Matrix Duo Folded (Private):duo-outer') pattern='iPhone Duo'; watcher= ;;
    'Marketing Matrix Duo Unfolded (Private):duo-inner') pattern='iPhone Duo'; watcher=--duo-unfolded ;;
    'Marketing Matrix iPad (Private):ipad') pattern='iPad Pro 13-inch (M5)'; watcher=--five-scenes ;;
    *) echo 'Unexpected private matrix workflow/profile pair' >&2; exit 65 ;;
esac
here="$(cd "$(dirname "$0")" && pwd)"
case "${CI_XCODEBUILD_ACTION:-}" in
    build-for-testing)
        head="$(git -C "$here/.." rev-parse HEAD)"
        [[ "$head" == "${CI_COMMIT:-}" ]] ||
            { echo 'Checked out source differs from the Apple matrix commit' >&2; exit 65; }
        /usr/bin/python3 "$here/cloud_matrix_inputs.py"
        ;;
    test-without-building)
        type="${CI_TEST_DESTINATION_DEVICE_TYPE:-}"
        [[ "$type" == "$pattern" || ( "$pattern" == 'iPad Pro 13-inch (M5)' && ( "$type" == "$pattern (12GB)" || "$type" == "$pattern (16GB)" ) ) ]] ||
            { echo 'Unexpected Apple matrix destination model' >&2; exit 65; }
        [[ "${CI_TEST_DESTINATION_RUNTIME:-}" == 'iOS 27.3' ]] ||
            { echo 'Unexpected Apple matrix test runtime' >&2; exit 65; }
        id="${CI_TEST_DESTINATION_UDID:-}"
        [[ "$id" =~ ^[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}$ ]] ||
            { echo 'Missing exact Apple test destination UUID' >&2; exit 65; }
        if [[ -n "$watcher" ]]; then
            probe_log="$(mktemp -t iwatch-matrix-native)"
            /usr/bin/nohup /usr/bin/env -u MARKETING_R2_ACCESS_KEY_ID -u MARKETING_R2_SECRET_ACCESS_KEY -u IWATCH_FIXTURE_URL /usr/bin/python3 "$here/iwatch_landscape_probe.py" "$id" "$watcher" </dev/null >"$probe_log" 2>&1 &
        fi
        ;;
    *) echo 'The private matrix allows test actions only' >&2; exit 65 ;;
esac
