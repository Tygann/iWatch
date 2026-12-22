#!/bin/bash
set -euo pipefail
# General matrix export is opt-in. The exact iPad proof can use its run-bound private lease instead of an Apple workflow setting.
if [[ "${IWATCH_STUDIO_POST_TEST:-}" != 1 && "${IWATCH_STUDIO_POST_TEST:-}" != ipad-proof ]]; then
  [[ -z "${IWATCH_STUDIO_POST_TEST:-}" && "${IWATCH_MATRIX_PROFILE:-}" == ipad && "${CI_WORKFLOW:-}" == "Marketing Matrix iPad (Private)" ]] || exit 0
fi
[[ "${CI_XCODE_CLOUD:-}" == TRUE && "${CI_BRANCH:-}" == arc/iwatch-native-matrix &&
   "${CI_XCODEBUILD_ACTION:-}" == test-without-building && "${CI_XCODEBUILD_EXIT_CODE:-}" == 0 ]] || exit 0
exec /usr/bin/python3 "$(cd "$(dirname "$0")" && pwd)/iwatch_studio_post_test.py"
