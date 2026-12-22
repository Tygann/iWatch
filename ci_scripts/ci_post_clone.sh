#!/bin/bash
set -euo pipefail
[[ "${CI_WORKFLOW:-}" == 'Marketing Capture (Private)' ]] || exit 0
[[ "${CI_BRANCH:-}" == arc/iwatch-native-capture-workflow ]] || exit 0
[[ "${IWATCH_PUBLIC_MOVIE_CAPTURE:-}" == 1 ]] || exit 0
here="$(cd "$(dirname "$0")" && pwd)"
/usr/bin/python3 "$here/public_movie_inputs.py"
