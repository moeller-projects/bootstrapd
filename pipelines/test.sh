#!/usr/bin/env bash
# pipelines/test.sh — bats test suite.
# Usage: ./pipelines/test.sh [bats args...]
set -Eeuo pipefail

# shellcheck source=./_lib.sh
. "$(dirname "$0")/_lib.sh"

bats_bin="$(tool_path bats)"

if (($#)); then
  step "bats: $*"
  "$bats_bin" "$@"
else
  # tests/e2e needs virtual machines; see pipelines/e2e.sh.
  step "bats: $REPO_ROOT/tests"
  jobs=()
  if command -v parallel >/dev/null 2>&1; then
    jobs=(--jobs "$(nproc)")
  fi
  "$bats_bin" "${jobs[@]}" "$REPO_ROOT/tests" "$REPO_ROOT/tests/modules"
fi

ok "bats passed"
