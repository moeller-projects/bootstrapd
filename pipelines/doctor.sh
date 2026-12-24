#!/usr/bin/env bash
# pipelines/doctor.sh — run `bootstrap doctor` as a smoke test.
set -Eeuo pipefail

# shellcheck source=./_lib.sh
. "$(dirname "$0")/_lib.sh"

cd "$REPO_ROOT"

# Checks fail on a machine that bootstrapd has not set up, and doctor then
# exits 1. This only verifies that it runs to the end and writes valid JSON.
((EUID == 0)) || die "run as root: sudo ./pipelines/doctor.sh"
tmp="$(mktemp -d)"
trap 'rm -rf -- "${tmp:?}"' EXIT
sed '/^SSH_PUBLIC_KEYS="$/,/^"$/d' examples/bootstrap.conf.example >"$tmp/bootstrap.conf"

step "bootstrap doctor --json"
rc=0
./bootstrap.sh doctor --json --config "$tmp/bootstrap.conf" 2>&1 | tee "$tmp/report" || rc=$?
((rc <= 1)) || die "doctor crashed (exit $rc)"
! grep -q 'failed at line' "$tmp/report" || die "doctor reports failed checks as a crash"
grep -qE '^[0-9]+ checks: ' "$tmp/report" || die "doctor stopped before its summary"

total="$(sed -nE 's/^([0-9]+) checks: .*/\1/p' "$tmp/report")"
python3 - "$REPO_ROOT/state/doctor.json" "$total" <<'PY2'
import json, sys
report = json.load(open(sys.argv[1]))
assert len(report["checks"]) == int(sys.argv[2]) == sum(report["summary"].values())
PY2
ok "doctor.json is complete ($total checks)"
