#!/bin/bash
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$ROOT/tests/test-helper.sh"
WEEKLY_PRODUCTION="$ROOT/scripts/weekly-run.sh"
NOTIFY_SCRIPT="$ROOT/scripts/notify.sh"
WEEKLY_TEST="$ROOT/scripts/.weekly-run-test.$$"
CLEAN_TEST="$ROOT/scripts/.clean-approved-weekly-test.$$"

cleanup_test() {
  rm -f "$WEEKLY_TEST" "$CLEAN_TEST"
  teardown_test_home
}
trap cleanup_test EXIT
setup_test_home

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

build_test_scripts() {
  /usr/bin/sed 's/^TEST_BUILD=false$/TEST_BUILD=true/' "$WEEKLY_PRODUCTION" > "$WEEKLY_TEST"
  /usr/bin/sed 's/^TEST_BUILD=false$/TEST_BUILD=true/' "$ROOT/scripts/clean-approved.sh" > "$CLEAN_TEST"
  chmod +x "$WEEKLY_TEST" "$CLEAN_TEST"
}

reset_fixture() {
  rm -rf "$HOME"
  export NBA_CLEANUP_ROOT="$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent"
  export NBA_TEST_MODE=1
  export NBA_TEST_ROOT="$TEST_ROOT"
  export NBA_TEST_CLEAN_APPROVED_SCRIPT="$CLEAN_TEST"
  mkdir -p "$HOME/.Trash" "$HOME/Downloads" \
    "$NBA_CLEANUP_ROOT/config" "$NBA_CLEANUP_ROOT/memory" \
    "$NBA_CLEANUP_ROOT/reports" "$NBA_CLEANUP_ROOT/logs"
  cp "$ROOT/config/cleanup-policy.conf.example" "$NBA_CLEANUP_ROOT/config/cleanup-policy.conf"
  printf '# Cleanup history\n' > "$NBA_CLEANUP_ROOT/memory/cleanup-history.md"
}

report_count() {
  find "$NBA_CLEANUP_ROOT/reports" -maxdepth 1 -type f -name '[0-9]*-weekly-report.md' | wc -l | tr -d ' '
}

newest_report() {
  find "$NBA_CLEANUP_ROOT/reports" -maxdepth 1 -type f -name '[0-9]*-weekly-report.md' | sort | tail -1
}

# RED starts here: both entrypoints are intentionally absent before Task 5.
[ -f "$WEEKLY_PRODUCTION" ] || fail "weekly-run.sh is missing"
[ -f "$NOTIFY_SCRIPT" ] || fail "notify.sh is missing"
build_test_scripts

# An existing atomic lock is a safe skip and is recorded without touching outputs.
reset_fixture
mkdir "$NBA_CLEANUP_ROOT/run.lock"
printf prior > "$NBA_CLEANUP_ROOT/memory/pending-review.tsv"
NBA_NOW_EPOCH=1893456000 bash "$WEEKLY_TEST" --no-notify
assert_eq 0 "$(report_count)"
assert_eq prior "$(cat "$NBA_CLEANUP_ROOT/memory/pending-review.tsv")"
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" 'weekly_run status=skipped reason=lock_held'

# A successful run publishes raw candidates atomically and a friendly report.
reset_fixture
printf installer > "$HOME/Downloads/old installer.dmg"
touch -t 202001010101 "$HOME/Downloads/old installer.dmg"
NBA_NOW_EPOCH=1893456000 DOWNLOADS_MIN_BYTES_OVERRIDE=1 bash "$WEEKLY_TEST" --no-notify
assert_eq 1 "$(report_count)"
report="$(newest_report)"
pending="$NBA_CLEANUP_ROOT/memory/pending-review.tsv"
assert_path_exists "$pending"
assert_file_contains "$report" '# Mac Cleanup Agent — 2030-01-01 04:00'
assert_file_contains "$report" '## Cleaned automatically'
assert_file_contains "$report" 'Trash: no eligible items'
assert_file_contains "$report" '## Needs your decision'
assert_file_contains "$report" 'old installer.dmg'
assert_file_contains "$report" '## Not touched'
assert_file_not_contains "$report" "$(awk -F '\t' 'NR == 1 { print $5 }' "$pending")"
assert_file_not_contains "$report" "$(awk -F '\t' 'NR == 1 { print $6 }' "$pending")"
awk -F '\t' 'NF != 8 { exit 1 }' "$pending" || fail 'pending review is not raw eight-field TSV'
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" 'weekly_run status=success'

# Deleted records alone contribute to reclaimed bytes; other statuses remain truthful.
reset_fixture
printf old > "$HOME/.Trash/old.txt"
touch -t 202001010101 "$HOME/.Trash/old.txt"
NBA_NOW_EPOCH=1893456000 bash "$WEEKLY_TEST" --no-notify
report="$(newest_report)"
assert_file_contains "$report" 'Trash: deleted'
assert_file_contains "$report" 'Reclaimed bytes: 3'

# A scanner failure publishes a failure report, preserves prior review, and returns 4.
reset_fixture
printf prior-review > "$NBA_CLEANUP_ROOT/memory/pending-review.tsv"
expect_status 4 env NBA_TEST_SCAN_STATUS=4 NBA_NOW_EPOCH=1893456000 bash "$WEEKLY_TEST" --no-notify
report="$(newest_report)"
assert_file_contains "$report" 'Candidate scan failed (status 4); the previous pending review was preserved.'
assert_eq prior-review "$(cat "$NBA_CLEANUP_ROOT/memory/pending-review.tsv")"
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" 'weekly_run status=partial_failure scan_status=4'
assert_path_missing "$NBA_CLEANUP_ROOT/run.lock"

# Notification failures map to 4 and happen after report/review publication.
reset_fixture
expect_status 4 env NBA_TEST_NOTIFY_STATUS=1 NBA_NOW_EPOCH=1893456000 bash "$WEEKLY_TEST"
assert_eq 1 "$(report_count)"
assert_path_exists "$NBA_CLEANUP_ROOT/memory/pending-review.tsv"
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" 'weekly_run status=partial_failure notification_status=4'
expect_status 4 env NBA_TEST_NOTIFY_STATUS=1 bash "$NOTIFY_SCRIPT" title message

# Replacing the pinned history file before append fails without following the
# attacker-controlled symlink; report and review publication remain intact.
reset_fixture
protected_target="$TEST_ROOT/protected-history-target"
printf protected > "$protected_target"
set +e
env NBA_TEST_REPLACE_HISTORY_BEFORE_APPEND=1 \
  NBA_TEST_HISTORY_PROTECTED_TARGET="$protected_target" NBA_NOW_EPOCH=1893456000 \
  bash "$WEEKLY_TEST" --no-notify
history_replacement_status="$?"
set -e
case "$history_replacement_status" in 3|4) :;; *) fail "expected history replacement status 3 or 4, got $history_replacement_status";; esac
assert_eq protected "$(cat "$protected_target")"
[ -L "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" ] || fail 'history replacement seam did not install a symlink'
assert_eq 1 "$(report_count)"
assert_path_exists "$NBA_CLEANUP_ROOT/memory/pending-review.tsv"
report="$(newest_report)"
assert_file_contains "$report" '## Cleaned automatically'
assert_file_contains "$report" '## Needs your decision'
assert_file_contains "$report" '## Not touched'

# An absent history is created with owner-only permissions and pinned before work.
reset_fixture
rm "$NBA_CLEANUP_ROOT/memory/cleanup-history.md"
NBA_NOW_EPOCH=1893456000 bash "$WEEKLY_TEST" --no-notify
assert_eq 600 "$(stat -f '%Lp' "$NBA_CLEANUP_ROOT/memory/cleanup-history.md")"
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" 'weekly_run status=success'

# Unsafe history permissions are rejected before reports or reviews are changed.
reset_fixture
chmod 666 "$NBA_CLEANUP_ROOT/memory/cleanup-history.md"
expect_status 3 env NBA_NOW_EPOCH=1893456000 bash "$WEEKLY_TEST" --no-notify
assert_eq 0 "$(report_count)"
assert_path_missing "$NBA_CLEANUP_ROOT/memory/pending-review.tsv"

# The clean-approved child must keep journaling through the pinned descriptor
# even if the pathname is replaced before child cleanup begins.
reset_fixture
printf old > "$HOME/.Trash/child-history.txt"
touch -t 202001010101 "$HOME/.Trash/child-history.txt"
protected_target="$TEST_ROOT/protected-child-history-target"
printf protected > "$protected_target"
set +e
env NBA_TEST_REPLACE_HISTORY_BEFORE_CHILD=1 \
  NBA_TEST_HISTORY_PROTECTED_TARGET="$protected_target" NBA_NOW_EPOCH=1893456000 \
  bash "$WEEKLY_TEST" --no-notify
child_history_status="$?"
set -e
case "$child_history_status" in 3|4) :;; *) fail "expected child history replacement status 3 or 4, got $child_history_status";; esac
assert_eq protected "$(cat "$protected_target")"
held_child_history="$(find "$NBA_CLEANUP_ROOT/memory" -maxdepth 1 -type f -name '.cleanup-history-held-child.*' -print -quit)"
[ -n "$held_child_history" ] || fail 'missing held child history file'
assert_file_contains "$held_child_history" 'trash_intent'
assert_file_contains "$held_child_history" 'trash_outcome status=deleted'
assert_path_missing "$HOME/.Trash/child-history.txt"
assert_eq 1 "$(report_count)"
assert_path_exists "$NBA_CLEANUP_ROOT/memory/pending-review.tsv"

# Losing a secure first-run history creation race is normalized, then the
# existing weekly lock produces the intended recorded skip.
reset_fixture
rm "$NBA_CLEANUP_ROOT/memory/cleanup-history.md"
mkdir "$NBA_CLEANUP_ROOT/run.lock"
NBA_TEST_HISTORY_CREATE_RACE=1 NBA_NOW_EPOCH=1893456000 bash "$WEEKLY_TEST" --no-notify
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" '# race winner'
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" 'weekly_run status=skipped reason=lock_held'
assert_eq 600 "$(stat -f '%Lp' "$NBA_CLEANUP_ROOT/memory/cleanup-history.md")"

# Replaced report and pending temporary files fail safely and preserve previous
# final outputs without following the replacement symlink.
reset_fixture
prior_report="$NBA_CLEANUP_ROOT/reports/20300101-040000-weekly-report.md"
printf prior-report > "$prior_report"
printf prior-review > "$NBA_CLEANUP_ROOT/memory/pending-review.tsv"
protected_target="$TEST_ROOT/protected-report-temp-target"
printf protected > "$protected_target"
set +e
env NBA_TEST_REPLACE_REPORT_TEMP=1 NBA_TEST_TEMP_PROTECTED_TARGET="$protected_target" \
  NBA_NOW_EPOCH=1893456000 bash "$WEEKLY_TEST" --no-notify
report_temp_status="$?"
set -e
case "$report_temp_status" in 3|4) :;; *) fail "expected report temp replacement status 3 or 4, got $report_temp_status";; esac
assert_eq protected "$(cat "$protected_target")"
assert_eq prior-report "$(cat "$prior_report")"
assert_eq prior-review "$(cat "$NBA_CLEANUP_ROOT/memory/pending-review.tsv")"

reset_fixture
prior_report="$NBA_CLEANUP_ROOT/reports/20300101-040000-weekly-report.md"
printf prior-report > "$prior_report"
printf prior-review > "$NBA_CLEANUP_ROOT/memory/pending-review.tsv"
protected_target="$TEST_ROOT/protected-pending-temp-target"
printf protected > "$protected_target"
set +e
env NBA_TEST_REPLACE_PENDING_TEMP=1 NBA_TEST_TEMP_PROTECTED_TARGET="$protected_target" \
  NBA_NOW_EPOCH=1893456000 bash "$WEEKLY_TEST" --no-notify
pending_temp_status="$?"
set -e
case "$pending_temp_status" in 3|4) :;; *) fail "expected pending temp replacement status 3 or 4, got $pending_temp_status";; esac
assert_eq protected "$(cat "$protected_target")"
assert_eq prior-report "$(cat "$prior_report")"
assert_eq prior-review "$(cat "$NBA_CLEANUP_ROOT/memory/pending-review.tsv")"

# Markdown-active filename characters are escaped and cannot create structure.
reset_fixture
hostile_name='evil\`*_[x](y)#>|.dmg'
printf installer > "$HOME/Downloads/$hostile_name"
touch -t 202001010101 "$HOME/Downloads/$hostile_name"
NBA_NOW_EPOCH=1893456000 DOWNLOADS_MIN_BYTES_OVERRIDE=1 bash "$WEEKLY_TEST" --no-notify
report="$(newest_report)"
assert_file_contains "$report" 'evil\\\`\*\_\[x\]\(y\)\#\>\|.dmg'

# A replaced run.lock is never removed by the EXIT trap; the completed report
# and review remain published while lock cleanup is recorded as a safe failure.
reset_fixture
protected_lock_target="$TEST_ROOT/protected-lock-target"
mkdir "$protected_lock_target"
set +e
env NBA_TEST_REPLACE_LOCK_BEFORE_CLEANUP=1 \
  NBA_TEST_LOCK_PROTECTED_TARGET="$protected_lock_target" NBA_NOW_EPOCH=1893456000 \
  bash "$WEEKLY_TEST" --no-notify
lock_replacement_status="$?"
set -e
case "$lock_replacement_status" in 3|4) :;; *) fail "expected lock replacement status 3 or 4, got $lock_replacement_status";; esac
[ -L "$NBA_CLEANUP_ROOT/run.lock" ] || fail 'replacement lock symlink was removed'
assert_path_exists "$protected_lock_target"
assert_eq 1 "$(report_count)"
assert_path_exists "$NBA_CLEANUP_ROOT/memory/pending-review.tsv"
assert_file_contains "$NBA_CLEANUP_ROOT/memory/cleanup-history.md" 'weekly_run status=partial_failure lock_status=3'

# Rotation retains only the MAX_REPORTS newest matching reports and ignores neighbours.
reset_fixture
sed -i '' 's/MAX_REPORTS=12/MAX_REPORTS=3/' "$NBA_CLEANUP_ROOT/config/cleanup-policy.conf"
printf keep > "$NBA_CLEANUP_ROOT/reports/manual-notes.md"
for epoch in 1893456000 1893542400 1893628800 1893715200 1893801600; do
  NBA_NOW_EPOCH="$epoch" bash "$WEEKLY_TEST" --no-notify
done
assert_eq 3 "$(report_count)"
assert_path_exists "$NBA_CLEANUP_ROOT/reports/manual-notes.md"
assert_path_missing "$NBA_CLEANUP_ROOT/reports/20300101-040000-weekly-report.md"
assert_path_exists "$NBA_CLEANUP_ROOT/reports/20300105-040000-weekly-report.md"

printf 'PASS: weekly orchestration\n'
