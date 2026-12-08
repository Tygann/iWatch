#!/usr/bin/env bash
set -euo pipefail

test "$PREFLIGHT_RESULT" = success
case "$SIMULATOR_REQUIRED:$SIMULATOR_RESULT" in
  true:success|false:skipped) exit 0 ;;
  true:skipped)
    if [[ "$EVENT_NAME" == push && "$REF_NAME" == refs/heads/main &&
          "$REF_PROTECTED" == true && "$RUN_ATTEMPT" == 1 &&
          "$REUSE_RESULT" == success && "$REUSE_PROVEN" == true ]]; then
      echo "Accepted simulator results from the verified pull request."
      exit 0
    fi
    ;;
esac
echo "Expected verification did not complete successfully." >&2
exit 1
