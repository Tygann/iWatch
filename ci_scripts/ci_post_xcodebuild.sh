#!/bin/bash
set -euo pipefail
# No effect on any existing workflow unless explicitly enabled for a private matrix.
[[ "${IWATCH_STUDIO_POST_TEST:-}" == 1 || "${IWATCH_STUDIO_POST_TEST:-}" == ipad-proof ]] || exit 0
[[ "${CI_XCODE_CLOUD:-}" == TRUE && "${CI_BRANCH:-}" == arc/iwatch-native-matrix &&
   "${CI_XCODEBUILD_ACTION:-}" == test-without-building && "${CI_XCODEBUILD_EXIT_CODE:-}" == 0 ]] || exit 0
exec /usr/bin/python3 "$(cd "$(dirname "$0")" && pwd)/iwatch_studio_post_test.py"
