#!/bin/bash
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$ROOT/tests/test-helper.sh"
PRODUCTION_SCRIPT="$ROOT/scripts/clean-approved.sh"
TEST_SCRIPT="$ROOT/scripts/.clean-approved-test.$$"
cleanup_test() {
  rm -f "$TEST_SCRIPT"
  teardown_test_home
}
trap cleanup_test EXIT
setup_test_home
/usr/bin/sed 's/^TEST_BUILD=false$/TEST_BUILD=true/' "$PRODUCTION_SCRIPT" > "$TEST_SCRIPT"
chmod +x "$TEST_SCRIPT"
CLEAN_SCRIPT="$TEST_SCRIPT"

if grep -F '/usr/bin/perl' "$PRODUCTION_SCRIPT" "$ROOT/scripts/weekly-run.sh" >/dev/null 2>&1; then
  fail 'history descriptor validation must not depend on /usr/bin/perl'
  exit 1
fi

expect_status() {
  local expected actual
  expected="$1"
  shift
  set +e
  "$@"
  actual="$?"
  set -e
  assert_eq "$expected" "$actual"
}

assert_file_not_contains() {
  if grep -F "$2" "$1" >/dev/null 2>&1; then
    fail "$1 unexpectedly contains: $2"
  fi
}

assert_four_fields() {
  awk -F '\t' 'NF != 4 { exit 1 }' "$1" || fail "$1 contains a non-four-field record"
}

reset_fixture() {
  rm -rf "$HOME"
  export NBA_CLEANUP_ROOT="$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent"
  export NBA_TEST_MODE=1
  export NBA_TEST_ROOT="$TEST_ROOT"
  mkdir -p "$HOME/.Trash" "$NBA_CLEANUP_ROOT/config" "$NBA_CLEANUP_ROOT/memory" "$NBA_CLEANUP_ROOT/reports"
  cp "$ROOT/config/cleanup-policy.conf.example" "$NBA_CLEANUP_ROOT/config/cleanup-policy.conf"
  result="$NBA_CLEANUP_ROOT/memory/result.tsv"
}

make_old() {
  printf '%s' "${2:-old}" > "$1"
  touch -t 202001010101 "$1"
}

# Account-home validation requires the complete, narrowly gated test seam.
reset_fixture
printf protected > "$result"
expect_status 3 env -u NBA_TEST_MODE -u NBA_TEST_ROOT NBA_NOW_EPOCH=1893456000 bash "$PRODUCTION_SCRIPT" --result "$result" --dry-run
assert_eq protected "$(cat "$result")"

# Shipped production executable cannot activate test behavior via environment.
reset_fixture
printf production-protected > "$result"
expect_status 3 env NBA_TEST_MODE=1 NBA_TEST_ROOT="$TEST_ROOT" NBA_TEST_FAIL_TRAVERSAL=1 NBA_NOW_EPOCH=1893456000 bash "$PRODUCTION_SCRIPT" --result "$result" --dry-run
assert_eq production-protected "$(cat "$result")"

# An inherited history descriptor must identify the exact validated history
# file; a descriptor for another file is rejected before cleanup starts.
reset_fixture
history="$NBA_CLEANUP_ROOT/memory/cleanup-history.md"
other_history="$NBA_CLEANUP_ROOT/memory/other-history.md"
printf history-seed > "$history"
printf other-seed > "$other_history"
chmod 600 "$history" "$other_history"
make_old "$HOME/.Trash/fd-mismatch.txt"
history_identity="$(stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$history")"
exec 8>> "$other_history"
expect_status 3 env NBA_HISTORY_FD=8 NBA_HISTORY_IDENTITY="$history_identity" \
  NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
exec 8>&-
assert_path_exists "$HOME/.Trash/fd-mismatch.txt"
assert_eq history-seed "$(cat "$history")"
assert_eq other-seed "$(cat "$other_history")"

# A matching inherited descriptor is accepted and carries both journal events.
reset_fixture
history="$NBA_CLEANUP_ROOT/memory/cleanup-history.md"
printf history-seed > "$history"
chmod 600 "$history"
make_old "$HOME/.Trash/fd-valid.txt"
history_identity="$(stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$history")"
exec 8>> "$history"
NBA_HISTORY_FD=8 NBA_HISTORY_IDENTITY="$history_identity" NBA_NOW_EPOCH=1893456000 \
  bash "$CLEAN_SCRIPT" --result "$result"
exec 8>&-
assert_path_missing "$HOME/.Trash/fd-valid.txt"
assert_file_contains "$history" 'trash_intent'
assert_file_contains "$history" 'trash_outcome status=deleted'

# Malformed/out-of-range descriptors are usage-safety failures; a closed but
# syntactically valid descriptor is operationally indeterminate.
reset_fixture
history="$NBA_CLEANUP_ROOT/memory/cleanup-history.md"
printf history-seed > "$history"
chmod 600 "$history"
history_identity="$(stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$history")"
expect_status 3 env NBA_HISTORY_FD=not-a-number NBA_HISTORY_IDENTITY="$history_identity" \
  NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
expect_status 3 env NBA_HISTORY_FD=999 NBA_HISTORY_IDENTITY="$history_identity" \
  NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
expect_status 4 env NBA_HISTORY_FD=8 NBA_HISTORY_IDENTITY="$history_identity" \
  NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_eq history-seed "$(cat "$history")"

# Internal audit/control files can never be selected as result output.
reset_fixture
history="$NBA_CLEANUP_ROOT/memory/cleanup-history.md"
printf history-seed > "$history"
make_old "$HOME/.Trash/history-collision.txt"
expect_status 3 env NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$history"
assert_eq history-seed "$(cat "$history")"
assert_path_exists "$HOME/.Trash/history-collision.txt"
NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_file_contains "$history" "trash_intent"
assert_file_contains "$history" "trash_outcome status=deleted"

# Result paths are restricted to app-owned memory/reports and reject symlinks.
reset_fixture
protected="$TEST_ROOT/protected.txt"
printf protected > "$protected"
expect_status 3 bash "$CLEAN_SCRIPT" --result "$protected" --dry-run
assert_eq protected "$(cat "$protected")"
target="$TEST_ROOT/result-target.txt"
printf target-safe > "$target"
ln -s "$target" "$result"
expect_status 3 bash "$CLEAN_SCRIPT" --result "$result" --dry-run
assert_eq target-safe "$(cat "$target")"

reset_fixture
/bin/mv "$NBA_CLEANUP_ROOT/memory" "$NBA_CLEANUP_ROOT/real-memory"
ln -s "$NBA_CLEANUP_ROOT/real-memory" "$NBA_CLEANUP_ROOT/memory"
result="$NBA_CLEANUP_ROOT/memory/result.tsv"
printf root-target-safe > "$NBA_CLEANUP_ROOT/real-memory/result.tsv"
expect_status 3 bash "$CLEAN_SCRIPT" --result "$result" --dry-run
assert_eq root-target-safe "$(cat "$NBA_CLEANUP_ROOT/real-memory/result.tsv")"

reset_fixture
alternate_root="$TEST_ROOT/alternate-app-root"
mkdir -p "$alternate_root/config" "$alternate_root/memory" "$alternate_root/reports" "$alternate_root/logs"
cp "$ROOT/config/cleanup-policy.conf.example" "$alternate_root/config/cleanup-policy.conf"
printf alternate-protected > "$alternate_root/memory/result.tsv"
expect_status 3 env NBA_CLEANUP_ROOT="$alternate_root" bash "$CLEAN_SCRIPT" --result "$alternate_root/memory/result.tsv" --dry-run
assert_eq alternate-protected "$(cat "$alternate_root/memory/result.tsv")"

# Invalid time input is usage/configuration error and preserves prior output.
reset_fixture
printf prior > "$result"
expect_status 2 env NBA_NOW_EPOCH=not-a-number bash "$CLEAN_SCRIPT" --result "$result" --dry-run
assert_eq prior "$(cat "$result")"
expect_status 2 env NBA_NOW_EPOCH=999999999999999999999999 bash "$CLEAN_SCRIPT" --result "$result" --dry-run
assert_eq prior "$(cat "$result")"

# Dry-run is non-mutating; actual cleanup deletes only entries beyond retention.
reset_fixture
make_old "$HOME/.Trash/old.txt" old
printf new > "$HOME/.Trash/new.txt"
touch -t 203001010101 "$HOME/.Trash/new.txt"
mkdir -p "$HOME/.Trash/all-old" "$HOME/.Trash/recent-directory"
make_old "$HOME/.Trash/all-old/old-child.txt" old-child
touch -t 202001010101 "$HOME/.Trash/all-old"
make_old "$HOME/.Trash/recent-directory/old-child.txt" old-child
printf recent > "$HOME/.Trash/recent-directory/recent-child.txt"
touch -t 203001010101 "$HOME/.Trash/recent-directory/recent-child.txt"
touch -t 202001010101 "$HOME/.Trash/recent-directory"
ln -s "$HOME/.Trash/old.txt" "$HOME/.Trash/old-link"
before_old="$(shasum -a 256 "$HOME/.Trash/old.txt" | awk '{print $1}')"
before_dir="$(shasum -a 256 "$HOME/.Trash/all-old/old-child.txt" | awk '{print $1}')"
NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result" --dry-run
assert_eq "$before_old" "$(shasum -a 256 "$HOME/.Trash/old.txt" | awk '{print $1}')"
assert_eq "$before_dir" "$(shasum -a 256 "$HOME/.Trash/all-old/old-child.txt" | awk '{print $1}')"
assert_path_exists "$HOME/.Trash/new.txt"
assert_path_exists "$HOME/.Trash/recent-directory/recent-child.txt"
[ -L "$HOME/.Trash/old-link" ] || fail "Trash symlink was removed during dry-run"
assert_file_contains "$result" $'trash\twould_delete\t'
assert_four_fields "$result"
awk -F '\t' '$2 == "would_delete" && $3 > 0 && $4 ~ /^[0-9a-f]{64}$/ { found=1 } END { exit !found }' "$result" || fail "would_delete record lacks bytes/detail"

NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_missing "$HOME/.Trash/old.txt"
assert_path_missing "$HOME/.Trash/all-old"
assert_path_exists "$HOME/.Trash/new.txt"
assert_path_exists "$HOME/.Trash/recent-directory/recent-child.txt"
[ -L "$HOME/.Trash/old-link" ] || fail "Trash symlink was removed"
assert_file_contains "$result" $'trash\tdeleted\t'
assert_four_fields "$result"

# Exact 14-day boundary survives; one second beyond is eligible.
reset_fixture
printf boundary > "$HOME/.Trash/boundary.txt"
boundary_mtime="$(stat -f '%m' "$HOME/.Trash/boundary.txt")"
boundary_now=$((boundary_mtime + 14 * 86400))
NBA_NOW_EPOCH="$boundary_now" bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/boundary.txt"
NBA_NOW_EPOCH=$((boundary_now + 1)) bash "$CLEAN_SCRIPT" --result "$result"
assert_path_missing "$HOME/.Trash/boundary.txt"

# A nested stat failure cannot be hidden by another valid old timestamp.
reset_fixture
mkdir -p "$HOME/.Trash/partial-stat"
make_old "$HOME/.Trash/partial-stat/old-good.txt"
make_old "$HOME/.Trash/partial-stat/fail-stat.txt"
touch -t 202001010101 "$HOME/.Trash/partial-stat"
expect_status 4 env NBA_TEST_FAIL_STAT_BASENAME=fail-stat.txt NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/partial-stat/fail-stat.txt"
assert_file_contains "$result" $'trash\tfailed\t0\tstat_failed:'
assert_four_fields "$result"

# Traversal and filesystem-boundary failures reject deletion truthfully.
reset_fixture
make_old "$HOME/.Trash/traversal.txt"
expect_status 4 env NBA_TEST_FAIL_TRAVERSAL=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/traversal.txt"
assert_file_contains "$result" $'trash\tfailed\t0\ttraversal_failed:'
assert_four_fields "$result"

reset_fixture
mkdir -p "$HOME/.Trash/cross-device"
make_old "$HOME/.Trash/cross-device/cross-device-child.txt"
touch -t 202001010101 "$HOME/.Trash/cross-device"
expect_status 3 env NBA_TEST_FORCE_CROSS_DEVICE_BASENAME=cross-device-child.txt NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/cross-device/cross-device-child.txt"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\tcross_device:'
assert_four_fields "$result"

# Nested symlinks are never traversed and reject the whole candidate safely.
reset_fixture
mkdir -p "$HOME/.Trash/nested-link" "$HOME/Documents"
make_old "$HOME/.Trash/nested-link/old.txt"
printf protected > "$HOME/Documents/protected.txt"
ln -s "$HOME/Documents" "$HOME/.Trash/nested-link/external"
touch -t 202001010101 "$HOME/.Trash/nested-link"
expect_status 3 env NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/nested-link/old.txt"
assert_eq protected "$(cat "$HOME/Documents/protected.txt")"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\tnested_symlink:'
assert_four_fields "$result"

# Manifest cleanup failure is operational, audited, and prevents deletion.
reset_fixture
make_old "$HOME/.Trash/manifest-cleanup.txt"
expect_status 4 env NBA_TEST_FAIL_MANIFEST_CLEANUP=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/manifest-cleanup.txt"
assert_file_contains "$result" $'trash\tfailed\t0\tcleanup_failed:'
assert_four_fields "$result"

# Hashing failure is operational, remains four-field, and never authorizes deletion.
reset_fixture
make_old "$HOME/.Trash/hash-failure.txt"
expect_status 4 env NBA_TEST_FAIL_HASH=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/hash-failure.txt"
assert_file_contains "$result" $'trash\tfailed\t0\thash_failed'
assert_file_not_contains "$result" $'trash\tdeleted\t'
assert_file_not_contains "$result" $'trash\twould_delete\t'
assert_four_fields "$result"

# Quarantine identity mismatch restores the original and propagates status 3.
reset_fixture
make_old "$HOME/.Trash/identity.txt"
expect_status 3 env NBA_TEST_FORCE_IDENTITY_MISMATCH=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/identity.txt"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\tidentity_mismatch:'
assert_four_fields "$result"
if find "$NBA_CLEANUP_ROOT" -path '*/quarantine/item.*' -print -quit | grep . >/dev/null 2>&1; then fail "quarantine leaked after identity mismatch"; fi

# Quarantine move failure leaves the original untouched and audits exit 4.
reset_fixture
make_old "$HOME/.Trash/move-failure.txt"
expect_status 4 env NBA_TEST_FAIL_QUARANTINE_MOVE=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/move-failure.txt"
assert_file_contains "$result" $'trash\tfailed\t0\tmove_failed:'
assert_four_fields "$result"
if find "$NBA_CLEANUP_ROOT" -path '*/quarantine/item.*' -print -quit | grep . >/dev/null 2>&1; then fail "quarantine leaked after move failure"; fi

# Post-quarantine mutation and open handles safety-reject and restore.
reset_fixture
make_old "$HOME/.Trash/mutation.txt"
expect_status 3 env NBA_TEST_MUTATE_AFTER_FREEZE=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/mutation.txt"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\tmetadata_mismatch:'
assert_four_fields "$result"

reset_fixture
make_old "$HOME/.Trash/open-handle.txt"
expect_status 3 env NBA_TEST_FORCE_OPEN_HANDLE=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/open-handle.txt"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\topen_handle:'
assert_four_fields "$result"

reset_fixture
make_old "$HOME/.Trash/lsof-missing.txt"
expect_status 3 env NBA_TEST_LSOF_ABSENT=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/lsof-missing.txt"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\tlsof_unavailable:'
assert_four_fields "$result"

reset_fixture
make_old "$HOME/.Trash/lsof-indeterminate.txt"
expect_status 3 env NBA_TEST_LSOF_INDETERMINATE=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/lsof-indeterminate.txt"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\tlsof_indeterminate:'
assert_four_fields "$result"

# Mutation after directory permissions reopen is caught by the final scan.
reset_fixture
make_old "$HOME/.Trash/post-permission-mutation.txt"
expect_status 3 env NBA_TEST_MUTATE_AFTER_PERMISSIONS=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/post-permission-mutation.txt"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\tmetadata_mismatch:'
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" "trash_outcome status=aborted_restored"
assert_four_fields "$result"

# Final scan preserves safety/operational status distinctions.
reset_fixture
make_old "$HOME/.Trash/final-scan-safety.txt"
expect_status 3 env NBA_TEST_FINAL_SCAN_SAFETY=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/final-scan-safety.txt"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\tfinal_forced_safety:'
assert_four_fields "$result"

reset_fixture
make_old "$HOME/.Trash/final-scan-operational.txt"
expect_status 4 env NBA_TEST_FINAL_SCAN_OPERATIONAL=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/final-scan-operational.txt"
assert_file_contains "$result" $'trash\tfailed\t0\tfinal_forced_operational:'
assert_four_fields "$result"

# Last-boundary and quarantine-parent rejection remain safety status 3.
reset_fixture
make_old "$HOME/.Trash/final-boundary.txt"
expect_status 3 env NBA_TEST_FAIL_FINAL_BOUNDARY=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/final-boundary.txt"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\tfinal_boundary:'
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" "trash_outcome status=aborted_restored"
assert_four_fields "$result"

reset_fixture
make_old "$HOME/.Trash/quarantine-parent.txt"
expect_status 3 env NBA_TEST_REPLACE_QUARANTINE_PARENT=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/quarantine-parent.txt"
assert_file_contains "$result" $'trash\tsafety_rejected\t0\tfinal_boundary:'
assert_four_fields "$result"

# Restoration failure strands only a hidden Trash quarantine and journals recovery.
reset_fixture
make_old "$HOME/.Trash/restore-failure.txt"
expect_status 4 env NBA_TEST_FORCE_IDENTITY_MISMATCH=1 NBA_TEST_FAIL_RESTORE=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_missing "$HOME/.Trash/restore-failure.txt"
stranded="$(find "$HOME/.Trash/.nba-cleanup-quarantine" -path '*/.item.*/item' -print -quit 2>/dev/null)"
[ -n "$stranded" ] || fail "stranded item was not retained under hidden Trash quarantine"
assert_eq 700 "$(stat -f '%Lp' "$HOME/.Trash/.nba-cleanup-quarantine")"
assert_eq 700 "$(stat -f '%Lp' "$(dirname "$stranded")")"
if find "$NBA_CLEANUP_ROOT" -path '*/quarantine/*' -print -quit | grep . >/dev/null 2>&1; then fail "quarantine escaped into APP_ROOT"; fi
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" "recovery_stranded"
assert_file_contains "$result" $'trash\tfailed\t0\trestore_failed:'
assert_four_fields "$result"
NBA_NOW_EPOCH=2147483647 bash "$CLEAN_SCRIPT" --result "$result" --dry-run
assert_path_exists "$stranded"
assert_file_contains "$result" $'trash\tskipped\t0\trecovery_quarantine'
assert_four_fields "$result"

# A signal after quarantine move exits operationally and restores deterministically.
reset_fixture
make_old "$HOME/.Trash/signal.txt"
printf prior-signal-result > "$result"
expect_status 4 env NBA_TEST_SIGNAL_AFTER_MOVE=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/signal.txt"
assert_eq prior-signal-result "$(cat "$result")"
if find "$NBA_CLEANUP_ROOT" -path '*/quarantine/item.*' -print -quit | grep . >/dev/null 2>&1; then fail "quarantine leaked after signal"; fi

# Partial removal reports measured impact and restores the remaining item.
reset_fixture
mkdir -p "$HOME/.Trash/partial-rm"
make_old "$HOME/.Trash/partial-rm/first.txt" first
make_old "$HOME/.Trash/partial-rm/second.txt" second
touch -t 202001010101 "$HOME/.Trash/partial-rm"
expect_status 4 env NBA_TEST_FAIL_REMOVE_PARTIAL=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/partial-rm"
assert_file_contains "$result" $'trash\tpartial_failure\t'
awk -F '\t' '$2 == "partial_failure" && $3 > 0 && $4 ~ /^remove_failed:/ { found=1 } END { exit !found }' "$result" || fail "partial failure lacks measured impact"
assert_four_fields "$result"

# Failed post-removal measurement reports unknown impact, never zero.
reset_fixture
mkdir -p "$HOME/.Trash/partial-unknown"
make_old "$HOME/.Trash/partial-unknown/first.txt" first
make_old "$HOME/.Trash/partial-unknown/second.txt" second
touch -t 202001010101 "$HOME/.Trash/partial-unknown"
expect_status 4 env NBA_TEST_FAIL_REMOVE_PARTIAL=1 NBA_TEST_FAIL_POST_MEASUREMENT=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/partial-unknown"
assert_file_contains "$result" $'trash\tpartial_failure\tunknown\tremove_failed:'
assert_four_fields "$result"

# Successful deletion plus quarantine cleanup failure records both truths.
reset_fixture
make_old "$HOME/.Trash/cleanup-after-delete.txt"
expect_status 4 env NBA_TEST_FAIL_QUARANTINE_CLEANUP=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_missing "$HOME/.Trash/cleanup-after-delete.txt"
assert_file_contains "$result" $'trash\tdeleted\t'
assert_file_contains "$result" $'trash\tfailed\t0\tquarantine_cleanup_failed:'
assert_four_fields "$result"

# Finalization failures preserve the prior result.
reset_fixture
make_old "$HOME/.Trash/finalize.txt"
printf prior-result > "$result"
expect_status 4 env NBA_TEST_FAIL_FINALIZE=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result" --dry-run
assert_eq prior-result "$(cat "$result")"
assert_path_exists "$HOME/.Trash/finalize.txt"

# Replacing RESULT_TEMP before final publication cannot overwrite either the
# prior destination or the attacker-controlled target.
reset_fixture
printf prior-result > "$result"
make_old "$HOME/.Trash/result-temp-replacement.txt"
protected="$TEST_ROOT/protected-result-temp-target"
printf protected > "$protected"
set +e
env NBA_TEST_REPLACE_RESULT_TEMP_BEFORE_FINALIZE=1 \
  NBA_TEST_RESULT_TEMP_PROTECTED_TARGET="$protected" NBA_NOW_EPOCH=1893456000 \
  bash "$CLEAN_SCRIPT" --result "$result"
result_temp_status="$?"
set -e
case "$result_temp_status" in 3|4) :;; *) fail "expected RESULT_TEMP replacement status 3 or 4, got $result_temp_status";; esac
assert_eq prior-result "$(cat "$result")"
assert_eq protected "$(cat "$protected")"
held_result="$(find "$NBA_CLEANUP_ROOT/memory" -maxdepth 1 -type f -name '.clean-result-held.*' -print -quit)"
[ -n "$held_result" ] || fail 'missing safely retained original RESULT_TEMP'
assert_file_contains "$held_result" $'trash\tdeleted\t'

# Real mv failure branch preserves prior output and a complete result artifact.
reset_fixture
make_old "$HOME/.Trash/actual-rename.txt"
printf prior-actual-rename > "$result"
expect_status 4 env NBA_TEST_ACTUAL_RENAME_FAIL=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result" --dry-run
assert_eq prior-actual-rename "$(cat "$result")"
actual_recovery="$(find "$NBA_CLEANUP_ROOT/reports" -name 'cleanup-result-recovery.*' -type f -print -quit)"
[ -n "$actual_recovery" ] || fail "actual rename failure did not preserve recovery result"
assert_four_fields "$actual_recovery"
assert_file_contains "$actual_recovery" $'trash\twould_delete\t'

reset_fixture
make_old "$HOME/.Trash/recovery-fallback.txt"
printf prior-fallback > "$result"
expect_status 4 env NBA_TEST_ACTUAL_RENAME_FAIL=1 NBA_TEST_FAIL_RECOVERY_PUBLICATION=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result" --dry-run
assert_eq prior-fallback "$(cat "$result")"
fallback_temp="$(find "$NBA_CLEANUP_ROOT/memory" -name '.clean-result.*' -type f -print -quit)"
[ -n "$fallback_temp" ] || fail "recovery fallback temp was not retained"
assert_four_fields "$fallback_temp"
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" "result_recovery_fallback"

assert_recovery_stage_fallback() {
  local seam fallback encoded
  seam="$1"
  reset_fixture
  make_old "$HOME/.Trash/recovery-stage.txt"
  printf prior-stage > "$result"
  expect_status 4 env NBA_TEST_ACTUAL_RENAME_FAIL=1 "$seam=1" NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result" --dry-run
  assert_eq prior-stage "$(cat "$result")"
  fallback="$(find "$NBA_CLEANUP_ROOT/memory" -name '.clean-result.*' -type f -print -quit)"
  [ -n "$fallback" ] || fail "$seam did not retain the complete result temp"
  assert_four_fields "$fallback"
  fallback="$(cd "$(dirname "$fallback")" && pwd -P)/$(basename "$fallback")"
  encoded="$(printf '%s' "$fallback" | /usr/bin/base64 | /usr/bin/tr -d '\n')"
  assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" "temp_b64=$encoded"
}

assert_recovery_stage_fallback NBA_TEST_FAIL_RECOVERY_MKTEMP
assert_recovery_stage_fallback NBA_TEST_FAIL_RECOVERY_CHMOD
assert_recovery_stage_fallback NBA_TEST_FAIL_RECOVERY_MV

# Intent write/sync failure blocks deletion; outcome failure preserves recovery.
reset_fixture
make_old "$HOME/.Trash/journal-write.txt"
expect_status 4 env NBA_TEST_FAIL_JOURNAL_WRITE=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/journal-write.txt"
assert_file_contains "$result" $'trash\tfailed\t0\tjournal_intent_failed:'
assert_four_fields "$result"

reset_fixture
make_old "$HOME/.Trash/journal-sync.txt"
expect_status 4 env NBA_TEST_FAIL_JOURNAL_SYNC=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/journal-sync.txt"
assert_file_contains "$result" $'trash\tfailed\t0\tjournal_intent_failed:'
assert_four_fields "$result"

reset_fixture
make_old "$HOME/.Trash/journal-outcome.txt"
printf prior-outcome > "$result"
expect_status 4 env NBA_TEST_FAIL_JOURNAL_OUTCOME=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_missing "$HOME/.Trash/journal-outcome.txt"
assert_eq prior-outcome "$(cat "$result")"
outcome_recovery="$(find "$NBA_CLEANUP_ROOT/reports" -name 'cleanup-result-recovery.*' -type f -print -quit)"
[ -n "$outcome_recovery" ] || fail "outcome journal failure did not preserve result recovery"
assert_file_contains "$outcome_recovery" $'trash\tdeleted\t'
assert_file_contains "$outcome_recovery" $'trash\tfailed\t0\tjournal_outcome_failed:'
assert_four_fields "$outcome_recovery"

# Destructive finalization failure keeps prior output and durable history/recovery.
reset_fixture
make_old "$HOME/.Trash/destructive-finalize.txt"
printf prior-destructive-result > "$result"
expect_status 4 env NBA_TEST_FAIL_FINALIZE=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_missing "$HOME/.Trash/destructive-finalize.txt"
assert_eq prior-destructive-result "$(cat "$result")"
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" "trash_intent"
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" "trash_outcome status=deleted"
recovery_result="$(find "$NBA_CLEANUP_ROOT/reports" -name 'cleanup-result-recovery.*' -type f -print -quit)"
[ -n "$recovery_result" ] || fail "result recovery artifact missing after destructive finalization failure"
assert_file_contains "$recovery_result" $'trash\tdeleted\t'

# Result-parent identity is revalidated before atomic publication.
reset_fixture
make_old "$HOME/.Trash/parent-identity.txt"
printf prior-parent-result > "$result"
expect_status 3 env NBA_TEST_FORCE_RESULT_PARENT_MISMATCH=1 NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result" --dry-run
assert_eq prior-parent-result "$(cat "$result")"
assert_path_exists "$HOME/.Trash/parent-identity.txt"

# Disabled policy is auditable and never mutates Trash.
reset_fixture
sed -i '' 's/TRASH_AUTO_CLEAN=true/TRASH_AUTO_CLEAN=false/' "$NBA_CLEANUP_ROOT/config/cleanup-policy.conf"
make_old "$HOME/.Trash/disabled.txt"
NBA_NOW_EPOCH=1893456000 bash "$CLEAN_SCRIPT" --result "$result"
assert_path_exists "$HOME/.Trash/disabled.txt"
assert_file_contains "$result" $'trash\tskipped\t0\tdisabled_by_policy'
assert_four_fields "$result"

printf 'PASS: test-approved-clean\n'
