#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)" || exit 1
. "$ROOT/tests/test-helper.sh" || exit 1
. "$ROOT/scripts/lib/common.sh" || exit 1
. "$ROOT/scripts/lib/policy.sh" || exit 1
trap teardown_test_home EXIT
setup_test_home || exit 1
init_paths || exit 1

cp "$ROOT/config/cleanup-policy.conf.example" "$POLICY_FILE" || exit 1
load_policy "$POLICY_FILE" || exit 1
validate_policy || exit 1
assert_eq "14" "$(policy_get TRASH_RETENTION_DAYS)" || exit 1

printf 'TRASH_RETENTION_DAYS=0\n' > "$POLICY_FILE" || exit 1
if load_policy "$POLICY_FILE" && validate_policy; then
  fail "invalid retention was accepted"
  exit 1
fi

INJECTION_SENTINEL="$TEST_ROOT/injected"
printf 'TRASH_RETENTION_DAYS=$(touch %s)\n' "$INJECTION_SENTINEL" > "$POLICY_FILE" || exit 1
if load_policy "$POLICY_FILE"; then
  fail "executable policy value was accepted"
  exit 1
fi
assert_path_missing "$INJECTION_SENTINEL" || exit 1
printf 'PASS: test-policy\n' || exit 1
