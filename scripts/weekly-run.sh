#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$ROOT/scripts/lib/common.sh"
. "$ROOT/scripts/lib/policy.sh"
TEST_BUILD=false
TEST_GATE=false
NO_NOTIFY=false

case "$#" in
  0) :;;
  1) [ "$1" = --no-notify ] || exit 2; NO_NOTIFY=true;;
  *) exit 2;;
esac

validate_test_home() {
  local test_root test_name home_physical expected_app tmp_physical app_physical
  [ "${NBA_TEST_MODE:-}" = 1 ] && [ -n "${NBA_TEST_ROOT:-}" ] && [ -d "$NBA_TEST_ROOT" ] || return 3
  test_root="$(cd "$NBA_TEST_ROOT" && pwd -P)" || return 3
  test_name="$(/usr/bin/basename "$test_root")" || return 3
  case "$test_name" in nba-cleanup-test.*) :;; *) return 3;; esac
  tmp_physical="$(cd "${TMPDIR:-/tmp}" && pwd -P)" || return 3
  case "$test_root" in "$tmp_physical"/*) :;; *) return 3;; esac
  home_physical="$(cd "$HOME" && pwd -P)" || return 3
  [ "$home_physical" = "$test_root/home" ] || return 3
  expected_app="$home_physical/Library/Application Support/NoBadAdvice/MacCleanupAgent"
  [ "$NBA_CLEANUP_ROOT" = "$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent" ] || return 3
  app_physical="$(cd "$NBA_CLEANUP_ROOT" && pwd -P)" || return 3
  [ "$app_physical" = "$expected_app" ]
}

validate_account_home() {
  local account_user account_home home_physical account_physical
  if [ "$TEST_BUILD" = true ]; then
    validate_test_home || return 3
    TEST_GATE=true
    return 0
  fi
  [ -z "${NBA_TEST_MODE:-}${NBA_TEST_ROOT:-}${NBA_TEST_SCAN_STATUS:-}${NBA_TEST_CLEAN_APPROVED_SCRIPT:-}${NBA_TEST_REPLACE_HISTORY_BEFORE_APPEND:-}${NBA_TEST_REPLACE_HISTORY_BEFORE_CHILD:-}${NBA_TEST_HISTORY_PROTECTED_TARGET:-}${NBA_TEST_HISTORY_CREATE_RACE:-}${NBA_TEST_REPLACE_REPORT_TEMP:-}${NBA_TEST_REPLACE_PENDING_TEMP:-}${NBA_TEST_TEMP_PROTECTED_TARGET:-}${NBA_TEST_REPLACE_LOCK_BEFORE_CLEANUP:-}${NBA_TEST_LOCK_PROTECTED_TARGET:-}${NBA_HISTORY_FD:-}${NBA_HISTORY_IDENTITY:-}${NBA_NOW_EPOCH:-}" ] || return 3
  account_user="$(/usr/bin/id -un)" || return 3
  account_home="$(/usr/bin/dscl . -read "/Users/$account_user" NFSHomeDirectory 2>/dev/null | /usr/bin/awk -F ': ' '$1 == "NFSHomeDirectory" { print $2; exit }')"
  [ -n "$account_home" ] && [ -d "$account_home" ] || return 3
  home_physical="$(cd "$HOME" && pwd -P)" || return 3
  account_physical="$(cd "$account_home" && pwd -P)" || return 3
  [ "$home_physical" = "$account_physical" ]
}

validate_account_home || exit 3
expected_app="$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent"
[ "${NBA_CLEANUP_ROOT:-$expected_app}" = "$expected_app" ] || exit 3
[ -d "$expected_app" ] && [ ! -L "$expected_app" ] || exit 3
for runtime_child in config memory reports logs; do
  [ -d "$expected_app/$runtime_child" ] && [ ! -L "$expected_app/$runtime_child" ] || exit 3
done
init_paths
APP_ROOT="$(cd "$APP_ROOT" && pwd -P)" || exit 3
CONFIG_DIR="$APP_ROOT/config"
MEMORY_DIR="$APP_ROOT/memory"
REPORTS_DIR="$APP_ROOT/reports"
LOGS_DIR="$APP_ROOT/logs"
POLICY_FILE="$CONFIG_DIR/cleanup-policy.conf"
HISTORY_FILE="$MEMORY_DIR/cleanup-history.md"
PENDING_FILE="$MEMORY_DIR/pending-review.tsv"
[ "$APP_ROOT" = "$(cd "$HOME" && pwd -P)/Library/Application Support/NoBadAdvice/MacCleanupAgent" ] || exit 3
for runtime_child in "$CONFIG_DIR" "$MEMORY_DIR" "$REPORTS_DIR" "$LOGS_DIR"; do
  [ -d "$runtime_child" ] && [ ! -L "$runtime_child" ] || exit 3
  case "$(cd "$runtime_child" && pwd -P)" in "$APP_ROOT"/*) :;; *) exit 3;; esac
done
load_policy "$POLICY_FILE" && validate_policy || exit 2

now="${NBA_NOW_EPOCH:-$(/bin/date +%s)}"
case "$now" in ''|*[!0-9]*) exit 2;; esac
[ "${#now}" -lt 10 ] || { [ "${#now}" -eq 10 ] && [ "$now" -le 2147483647 ]; } || exit 2
display_time="$(/bin/date -r "$now" '+%Y-%m-%d %H:%M')" || exit 4
file_time="$(/bin/date -r "$now" '+%Y%m%d-%H%M%S')" || exit 4

HISTORY_PARENT="$MEMORY_DIR"
HISTORY_BASENAME="cleanup-history.md"
HISTORY_PARENT_IDENTITY=""
HISTORY_FILE_IDENTITY=""
HISTORY_TEST_REPLACED=false

secure_mode() {
  case "$1" in ''|*[!0-7]*) return 1;; esac
  [ $((0$1 & 022)) -eq 0 ]
}

history_parent_fields() {
  local fields dev ino owner mode kind extra uid canonical
  [ -d "$HISTORY_PARENT" ] && [ ! -L "$HISTORY_PARENT" ] || return 3
  canonical="$(cd "$HISTORY_PARENT" && pwd -P)" || return 3
  [ "$canonical" = "$MEMORY_DIR" ] || return 3
  fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$HISTORY_PARENT" 2>/dev/null)" || return 3
  IFS=$'\t' read -r dev ino owner mode kind extra <<EOF
$fields
EOF
  uid="$(/usr/bin/id -u)" || return 3
  [ -z "${extra:-}" ] && [ "$kind" = Directory ] && [ "$owner" = "$uid" ] && secure_mode "$mode" || return 3
  HISTORY_CURRENT_PARENT_IDENTITY="$fields"
}

history_file_fields() {
  local fields dev ino owner mode kind extra uid
  [ -f "$HISTORY_FILE" ] && [ ! -L "$HISTORY_FILE" ] || return 3
  fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$HISTORY_FILE" 2>/dev/null)" || return 3
  IFS=$'\t' read -r dev ino owner mode kind extra <<EOF
$fields
EOF
  uid="$(/usr/bin/id -u)" || return 3
  [ -z "${extra:-}" ] && [ "$kind" = 'Regular File' ] && [ "$owner" = "$uid" ] && secure_mode "$mode" || return 3
  HISTORY_CURRENT_FILE_IDENTITY="$fields"
}

revalidate_history_parent() {
  history_parent_fields || return "$?"
  [ "$HISTORY_CURRENT_PARENT_IDENTITY" = "$HISTORY_PARENT_IDENTITY" ] || return 3
}

create_history_securely() {
  local create_status
  revalidate_history_parent || return "$?"
  if [ "$TEST_GATE" = true ] && [ "${NBA_TEST_HISTORY_CREATE_RACE:-0}" = 1 ]; then
    (
      cd "$HISTORY_PARENT" || exit 3
      [ "$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' . 2>/dev/null)" = "$HISTORY_PARENT_IDENTITY" ] || exit 3
      umask 077
      printf '%s\n' '# race winner' > "./$HISTORY_BASENAME"
    ) || return 4
  fi
  (
    cd "$HISTORY_PARENT" || exit 3
    [ "$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' . 2>/dev/null)" = "$HISTORY_PARENT_IDENTITY" ] || exit 3
    [ ! -e "./$HISTORY_BASENAME" ] && [ ! -L "./$HISTORY_BASENAME" ] || exit 3
    umask 077
    set -C
    : > "./$HISTORY_BASENAME"
  ) 2>/dev/null
  create_status="$?"
  if [ "$create_status" -ne 0 ]; then
    revalidate_history_parent || return "$?"
    history_file_fields || return "$?"
  fi
  return 0
}

pin_history_state() {
  history_parent_fields || return "$?"
  HISTORY_PARENT_IDENTITY="$HISTORY_CURRENT_PARENT_IDENTITY"
  if [ -L "$HISTORY_FILE" ]; then return 3; fi
  if [ ! -e "$HISTORY_FILE" ]; then
    create_history_securely || return "$?"
  fi
  revalidate_history_parent || return "$?"
  history_file_fields || return "$?"
  HISTORY_FILE_IDENTITY="$HISTORY_CURRENT_FILE_IDENTITY"
}

pin_history_state || exit "$?"

history_fd_identity() {
  local fd="$1" first second device inode kind name fields dev path_ino owner mode path_kind extra expected_device
  case "$fd" in ''|*[!0-9]*) return 3;; esac
  [ "$fd" -ge 3 ] && [ "$fd" -le 9 ] || return 3
  [ -x /usr/sbin/lsof ] || return 4
  first="$(/usr/sbin/lsof -a -p "$$" -d "$fd" -F Ditn 2>/dev/null)" || return 4
  [ "$(printf '%s\n' "$first" | /usr/bin/grep -c '^D')" -eq 1 ] || return 4
  [ "$(printf '%s\n' "$first" | /usr/bin/grep -c '^i')" -eq 1 ] || return 4
  [ "$(printf '%s\n' "$first" | /usr/bin/grep -c '^t')" -eq 1 ] || return 4
  [ "$(printf '%s\n' "$first" | /usr/bin/grep -c '^n')" -eq 1 ] || return 4
  device="$(printf '%s\n' "$first" | /usr/bin/awk '/^D/{print substr($0,2); exit}')"
  inode="$(printf '%s\n' "$first" | /usr/bin/awk '/^i/{print substr($0,2); exit}')"
  kind="$(printf '%s\n' "$first" | /usr/bin/awk '/^t/{print substr($0,2); exit}')"
  name="$(printf '%s\n' "$first" | /usr/bin/awk '/^n/{print substr($0,2); exit}')"
  case "$device:$inode:$kind" in 0x[0-9a-fA-F]*:[0-9]*:REG) :;; *) return 4;; esac
  case "$name" in "$MEMORY_DIR"/*) :;; *) return 4;; esac
  [ -f "$name" ] && [ ! -L "$name" ] || return 4
  fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$name" 2>/dev/null)" || return 4
  IFS=$'\t' read -r dev path_ino owner mode path_kind extra <<EOF
$fields
EOF
  case "$dev:$path_ino:$owner:$mode" in *[!0-9:]*) return 4;; esac
  [ -z "${extra:-}" ] && [ "$path_kind" = 'Regular File' ] || return 4
  expected_device="$(/usr/bin/printf '0x%x' "$dev")" || return 4
  [ "$device" = "$expected_device" ] && [ "$inode" = "$path_ino" ] || return 4
  second="$(/usr/sbin/lsof -a -p "$$" -d "$fd" -F Ditn 2>/dev/null)" || return 4
  [ "$second" = "$first" ] || return 4
  printf '%s\n' "$fields"
}

open_history_descriptor() {
  local original_directory fd_fields
  revalidate_history_parent || return "$?"
  history_file_fields || return "$?"
  [ "$HISTORY_CURRENT_FILE_IDENTITY" = "$HISTORY_FILE_IDENTITY" ] || return 3
  original_directory="$(pwd -P)" || return 4
  cd "$HISTORY_PARENT" || return 3
  [ "$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' . 2>/dev/null)" = "$HISTORY_PARENT_IDENTITY" ] || { cd "$original_directory" >/dev/null 2>&1 || :; return 3; }
  [ -f "./$HISTORY_BASENAME" ] && [ ! -L "./$HISTORY_BASENAME" ] || { cd "$original_directory" >/dev/null 2>&1 || :; return 3; }
  [ "$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "./$HISTORY_BASENAME" 2>/dev/null)" = "$HISTORY_FILE_IDENTITY" ] || { cd "$original_directory" >/dev/null 2>&1 || :; return 3; }
  exec 8>> "./$HISTORY_BASENAME" || { cd "$original_directory" >/dev/null 2>&1 || :; return 4; }
  cd "$original_directory" || return 4
  fd_fields="$(history_fd_identity 8)" || return "$?"
  [ "$fd_fields" = "$HISTORY_FILE_IDENTITY" ] || return 3
  HISTORY_FD_OPEN=true
}

HISTORY_FD_OPEN=false
open_history_descriptor || exit "$?"

LOCK_PATH="$APP_ROOT/run.lock"
LOCK_HELD=false
LOCK_IDENTITY=""
LOCK_PARENT_IDENTITY=""
LOCK_TEST_REPLACED=false
REPORT_TEMP=""
SCAN_TEMP=""
CLEAN_TEMP=""
ROTATION_TEMP=""
cleanup_runtime() {
  local original_status="$1" final_status lock_status append_status
  final_status="$original_status"
  [ -z "$REPORT_TEMP" ] || /bin/rm -f -- "$REPORT_TEMP" >/dev/null 2>&1 || :
  [ -z "$SCAN_TEMP" ] || /bin/rm -f -- "$SCAN_TEMP" >/dev/null 2>&1 || :
  [ -z "$CLEAN_TEMP" ] || /bin/rm -f -- "$CLEAN_TEMP" >/dev/null 2>&1 || :
  [ -z "$ROTATION_TEMP" ] || /bin/rm -f -- "$ROTATION_TEMP" >/dev/null 2>&1 || :
  lock_status=0
  if [ "$LOCK_HELD" = true ]; then
    replace_lock_for_test
    lock_status="$?"
    if [ "$lock_status" -eq 0 ]; then
      remove_pinned_lock
      lock_status="$?"
    fi
    if [ "$lock_status" -ne 0 ]; then
      case "$lock_status" in 3) :;; *) lock_status=4;; esac
      append_weekly_history "status=partial_failure lock_status=$lock_status" || append_status="$?"
      if [ "${append_status:-0}" -ne 0 ]; then lock_status=4; fi
      if [ "$lock_status" -eq 4 ] || [ "$final_status" -eq 4 ]; then final_status=4; elif [ "$final_status" -eq 0 ]; then final_status=3; fi
    fi
  fi
  if [ "$HISTORY_FD_OPEN" = true ]; then exec 8>&-; fi
  trap - EXIT
  exit "$final_status"
}
trap 'cleanup_runtime "$?"' EXIT
trap 'exit 4' HUP INT TERM

append_weekly_history() {
  local detail="$1" protected_target held_target target_canonical test_root_canonical fd_fields
  case "$detail" in *$'\n'*|*$'\r'*) return 4;; esac
  if [ "$TEST_GATE" = true ] && [ "$HISTORY_TEST_REPLACED" = false ] && [ "${NBA_TEST_REPLACE_HISTORY_BEFORE_APPEND:-0}" = 1 ]; then
    protected_target="${NBA_TEST_HISTORY_PROTECTED_TARGET:-}"
    [ -f "$protected_target" ] && [ ! -L "$protected_target" ] || return 3
    target_canonical="$(cd "$(/usr/bin/dirname "$protected_target")" && pwd -P)/$(/usr/bin/basename "$protected_target")" || return 3
    test_root_canonical="$(cd "$NBA_TEST_ROOT" && pwd -P)" || return 3
    case "$target_canonical" in "$test_root_canonical"/*) :;; *) return 3;; esac
    held_target="$MEMORY_DIR/.cleanup-history-held.$$"
    /bin/mv "$HISTORY_FILE" "$held_target" || return 4
    /bin/ln -s "$target_canonical" "$HISTORY_FILE" || { /bin/mv "$held_target" "$HISTORY_FILE" >/dev/null 2>&1 || :; return 4; }
    HISTORY_TEST_REPLACED=true
  fi
  revalidate_history_parent || return "$?"
  history_file_fields || return "$?"
  [ "$HISTORY_CURRENT_FILE_IDENTITY" = "$HISTORY_FILE_IDENTITY" ] || return 3
  fd_fields="$(history_fd_identity 8)" || return "$?"
  [ "$fd_fields" = "$HISTORY_FILE_IDENTITY" ] || return 3
  printf -- '- %s | weekly_run %s\n' "$(/bin/date -r "$now" '+%Y-%m-%d %H:%M:%S %z')" "$detail" >&8 || return 4
}

lock_parent_fields() {
  local fields dev ino owner mode kind extra uid canonical
  [ -d "$APP_ROOT" ] && [ ! -L "$APP_ROOT" ] || return 3
  canonical="$(cd "$APP_ROOT" && pwd -P)" || return 3
  [ "$canonical" = "$APP_ROOT" ] || return 3
  fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$APP_ROOT" 2>/dev/null)" || return 3
  IFS=$'\t' read -r dev ino owner mode kind extra <<EOF
$fields
EOF
  uid="$(/usr/bin/id -u)" || return 3
  [ -z "${extra:-}" ] && [ "$kind" = Directory ] && [ "$owner" = "$uid" ] && secure_mode "$mode" || return 3
  LOCK_CURRENT_PARENT_IDENTITY="$fields"
}

lock_fields() {
  local fields dev ino owner mode kind extra uid canonical
  [ -d "$LOCK_PATH" ] && [ ! -L "$LOCK_PATH" ] || return 3
  canonical="$(cd "$LOCK_PATH" && pwd -P)" || return 3
  [ "$canonical" = "$LOCK_PATH" ] || return 3
  fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$LOCK_PATH" 2>/dev/null)" || return 3
  IFS=$'\t' read -r dev ino owner mode kind extra <<EOF
$fields
EOF
  uid="$(/usr/bin/id -u)" || return 3
  [ -z "${extra:-}" ] && [ "$kind" = Directory ] && [ "$owner" = "$uid" ] && [ "$mode" = 700 ] || return 3
  LOCK_CURRENT_IDENTITY="$fields"
}

pin_lock() {
  lock_parent_fields || return "$?"
  LOCK_PARENT_IDENTITY="$LOCK_CURRENT_PARENT_IDENTITY"
  lock_fields || return "$?"
  LOCK_IDENTITY="$LOCK_CURRENT_IDENTITY"
}

revalidate_lock() {
  [ -n "$LOCK_IDENTITY" ] && [ -n "$LOCK_PARENT_IDENTITY" ] || return 4
  lock_parent_fields || return "$?"
  [ "$LOCK_CURRENT_PARENT_IDENTITY" = "$LOCK_PARENT_IDENTITY" ] || return 3
  lock_fields || return "$?"
  [ "$LOCK_CURRENT_IDENTITY" = "$LOCK_IDENTITY" ] || return 3
}

replace_lock_for_test() {
  local protected_target target_canonical test_root_canonical held
  [ "$TEST_GATE" = true ] && [ "$LOCK_TEST_REPLACED" = false ] && [ "${NBA_TEST_REPLACE_LOCK_BEFORE_CLEANUP:-0}" = 1 ] || return 0
  protected_target="${NBA_TEST_LOCK_PROTECTED_TARGET:-}"
  [ -d "$protected_target" ] && [ ! -L "$protected_target" ] || return 3
  target_canonical="$(cd "$protected_target" && pwd -P)" || return 3
  test_root_canonical="$(cd "$NBA_TEST_ROOT" && pwd -P)" || return 3
  case "$target_canonical" in "$test_root_canonical"/*) :;; *) return 3;; esac
  held="$APP_ROOT/.run-lock-held.$$"
  /bin/mv "$LOCK_PATH" "$held" || return 4
  /bin/ln -s "$target_canonical" "$LOCK_PATH" || { /bin/mv "$held" "$LOCK_PATH" >/dev/null 2>&1 || :; return 4; }
  LOCK_TEST_REPLACED=true
}

remove_pinned_lock() {
  revalidate_lock || return "$?"
  (
    cd "$APP_ROOT" || exit 3
    [ "$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' . 2>/dev/null)" = "$LOCK_PARENT_IDENTITY" ] || exit 3
    [ -d ./run.lock ] && [ ! -L ./run.lock ] || exit 3
    [ "$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' ./run.lock 2>/dev/null)" = "$LOCK_IDENTITY" ] || exit 3
    /bin/rmdir -- ./run.lock || exit 4
  )
}

if ! /bin/mkdir "$LOCK_PATH" 2>/dev/null; then
  if [ -d "$LOCK_PATH" ] && [ ! -L "$LOCK_PATH" ]; then
    append_weekly_history 'status=skipped reason=lock_held' || exit "$?"
    exit 0
  fi
  exit 3
fi
LOCK_HELD=true
/bin/chmod 700 "$LOCK_PATH" || exit 4
pin_lock || exit "$?"

secure_temp() {
  local directory template created
  directory="$1"; template="$2"
  created="$(/usr/bin/mktemp "$directory/$template")" || return 4
  [ -f "$created" ] && [ ! -L "$created" ] || { /bin/rm -f -- "$created" >/dev/null 2>&1 || :; return 4; }
  /bin/chmod 600 "$created" || { /bin/rm -f -- "$created"; return 4; }
  printf '%s\n' "$created"
}

temp_parent_fields() {
  local parent="$1" expected="$2" fields dev ino owner mode kind extra uid canonical
  [ -d "$parent" ] && [ ! -L "$parent" ] || return 3
  canonical="$(cd "$parent" && pwd -P)" || return 3
  [ "$canonical" = "$expected" ] || return 3
  fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$parent" 2>/dev/null)" || return 3
  IFS=$'\t' read -r dev ino owner mode kind extra <<EOF
$fields
EOF
  uid="$(/usr/bin/id -u)" || return 3
  [ -z "${extra:-}" ] && [ "$kind" = Directory ] && [ "$owner" = "$uid" ] && secure_mode "$mode" || return 3
  TEMP_CURRENT_PARENT_IDENTITY="$fields"
}

temp_file_fields() {
  local path="$1" fields dev ino owner mode kind extra uid
  [ -f "$path" ] && [ ! -L "$path" ] || return 3
  fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$path" 2>/dev/null)" || return 3
  IFS=$'\t' read -r dev ino owner mode kind extra <<EOF
$fields
EOF
  uid="$(/usr/bin/id -u)" || return 3
  [ -z "${extra:-}" ] && [ "$kind" = 'Regular File' ] && [ "$owner" = "$uid" ] && secure_mode "$mode" || return 3
  TEMP_CURRENT_FILE_IDENTITY="$fields"
}

pin_temp() {
  local path="$1" parent="$2"
  temp_parent_fields "$parent" "$parent" || return "$?"
  TEMP_PINNED_PARENT_IDENTITY="$TEMP_CURRENT_PARENT_IDENTITY"
  temp_file_fields "$path" || return "$?"
  TEMP_PINNED_FILE_IDENTITY="$TEMP_CURRENT_FILE_IDENTITY"
}

revalidate_temp() {
  local path="$1" parent="$2" file_identity="$3" parent_identity="$4"
  temp_parent_fields "$parent" "$parent" || return "$?"
  [ "$TEMP_CURRENT_PARENT_IDENTITY" = "$parent_identity" ] || return 3
  temp_file_fields "$path" || return "$?"
  [ "$TEMP_CURRENT_FILE_IDENTITY" = "$file_identity" ] || return 3
}

publish_temp() {
  local path="$1" parent="$2" file_identity="$3" parent_identity="$4" destination="$5" source_base destination_base
  revalidate_temp "$path" "$parent" "$file_identity" "$parent_identity" || return "$?"
  source_base="$(/usr/bin/basename "$path")" || return 4
  destination_base="$(/usr/bin/basename "$destination")" || return 4
  [ "$destination" = "$parent/$destination_base" ] || return 3
  (
    cd "$parent" || exit 3
    [ "$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' . 2>/dev/null)" = "$parent_identity" ] || exit 3
    [ -f "./$source_base" ] && [ ! -L "./$source_base" ] || exit 3
    [ "$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "./$source_base" 2>/dev/null)" = "$file_identity" ] || exit 3
    [ ! -L "./$destination_base" ] || exit 3
    /bin/mv -f -- "./$source_base" "./$destination_base" || exit 4
  )
}

replace_temp_for_test() {
  local path="$1" enabled="$2" protected_target target_canonical test_root_canonical held
  [ "$TEST_GATE" = true ] && [ "$enabled" = 1 ] || return 0
  protected_target="${NBA_TEST_TEMP_PROTECTED_TARGET:-}"
  [ -f "$protected_target" ] && [ ! -L "$protected_target" ] || return 3
  target_canonical="$(cd "$(/usr/bin/dirname "$protected_target")" && pwd -P)/$(/usr/bin/basename "$protected_target")" || return 3
  test_root_canonical="$(cd "$NBA_TEST_ROOT" && pwd -P)" || return 3
  case "$target_canonical" in "$test_root_canonical"/*) :;; *) return 3;; esac
  held="$path.held"
  /bin/mv "$path" "$held" || return 4
  /bin/ln -s "$target_canonical" "$path" || { /bin/mv "$held" "$path" >/dev/null 2>&1 || :; return 4; }
}

CLEAN_TEMP="$(secure_temp "$REPORTS_DIR" ".weekly-$file_time-clean.XXXXXX")" || exit 4
SCAN_TEMP="$(secure_temp "$MEMORY_DIR" ".weekly-$file_time-scan.XXXXXX")" || exit 4
REPORT_TEMP="$(secure_temp "$REPORTS_DIR" ".weekly-$file_time-report.XXXXXX")" || exit 4
ROTATION_TEMP="$(secure_temp "$APP_ROOT" ".weekly-$file_time-rotation.XXXXXX")" || exit 4
/bin/rm -f -- "$CLEAN_TEMP" || exit 4
/bin/rm -f -- "$SCAN_TEMP" || exit 4
pin_temp "$REPORT_TEMP" "$REPORTS_DIR" || exit "$?"
REPORT_TEMP_IDENTITY="$TEMP_PINNED_FILE_IDENTITY"
REPORT_TEMP_PARENT_IDENTITY="$TEMP_PINNED_PARENT_IDENTITY"

CLEAN_SCRIPT="$ROOT/scripts/clean-approved.sh"
if [ "$TEST_GATE" = true ] && [ -n "${NBA_TEST_CLEAN_APPROVED_SCRIPT:-}" ]; then
  case "$NBA_TEST_CLEAN_APPROVED_SCRIPT" in "$ROOT/scripts/.clean-approved-weekly-test."*) :;; *) exit 3;; esac
  [ -f "$NBA_TEST_CLEAN_APPROVED_SCRIPT" ] && [ ! -L "$NBA_TEST_CLEAN_APPROVED_SCRIPT" ] || exit 3
  CLEAN_SCRIPT="$NBA_TEST_CLEAN_APPROVED_SCRIPT"
fi
NBA_HISTORY_FD=8 NBA_HISTORY_IDENTITY="$HISTORY_FILE_IDENTITY" bash "$CLEAN_SCRIPT" --result "$CLEAN_TEMP"
clean_status="$?"
case "$clean_status" in 0|3|4) :;; *) clean_status=4;; esac
if [ -e "$CLEAN_TEMP" ] || [ -L "$CLEAN_TEMP" ]; then
  pin_temp "$CLEAN_TEMP" "$REPORTS_DIR" || exit "$?"
  CLEAN_TEMP_IDENTITY="$TEMP_PINNED_FILE_IDENTITY"
  CLEAN_TEMP_PARENT_IDENTITY="$TEMP_PINNED_PARENT_IDENTITY"
else
  CLEAN_TEMP_IDENTITY=""
  CLEAN_TEMP_PARENT_IDENTITY=""
fi

scan_status=0
if [ "$TEST_GATE" = true ] && [ -n "${NBA_TEST_SCAN_STATUS:-}" ]; then
  case "$NBA_TEST_SCAN_STATUS" in 0) :;; *) scan_status=4;; esac
else
  bash "$ROOT/scripts/scan.sh" --output "$SCAN_TEMP"
  scan_status="$?"
  case "$scan_status" in 0|3|4) :;; *) scan_status=4;; esac
fi
if [ "$scan_status" -eq 0 ]; then
  pin_temp "$SCAN_TEMP" "$MEMORY_DIR" || exit "$?"
  SCAN_TEMP_IDENTITY="$TEMP_PINNED_FILE_IDENTITY"
  SCAN_TEMP_PARENT_IDENTITY="$TEMP_PINNED_PARENT_IDENTITY"
  replace_temp_for_test "$SCAN_TEMP" "${NBA_TEST_REPLACE_PENDING_TEMP:-0}" || exit "$?"
  revalidate_temp "$SCAN_TEMP" "$MEMORY_DIR" "$SCAN_TEMP_IDENTITY" "$SCAN_TEMP_PARENT_IDENTITY" || exit "$?"
fi

reclaimed=0
clean_lines=""
untouched_lines=""
if [ -f "$CLEAN_TEMP" ]; then
  revalidate_temp "$CLEAN_TEMP" "$REPORTS_DIR" "$CLEAN_TEMP_IDENTITY" "$CLEAN_TEMP_PARENT_IDENTITY" || exit "$?"
  while IFS=$'\t' read -r action record_status bytes detail extra; do
    [ -n "$action" ] || continue
    if [ -n "${extra:-}" ]; then clean_status=4; continue; fi
    case "$record_status:$bytes" in
      deleted:*[!0-9]*) clean_status=4;;
      deleted:*) reclaimed=$((reclaimed + bytes));;
    esac
    clean_lines="${clean_lines}- Trash: ${record_status} — ${bytes} bytes"$'\n'
    case "$record_status" in deleted) :;; *) untouched_lines="${untouched_lines}- Trash item: ${record_status}"$'\n';; esac
  done < "$CLEAN_TEMP"
fi
if [ -z "$clean_lines" ]; then
  if [ "$clean_status" -eq 0 ]; then
    clean_lines='- Trash: no eligible items'$'\n'
  else
    clean_lines="- Trash: cleanup failed before result publication (status $clean_status)"$'\n'
  fi
fi

revalidate_temp "$REPORT_TEMP" "$REPORTS_DIR" "$REPORT_TEMP_IDENTITY" "$REPORT_TEMP_PARENT_IDENTITY" || exit "$?"
{
  printf '# Mac Cleanup Agent — %s\n\n' "$display_time"
  printf '## Cleaned automatically\n\n'
  printf '%s' "$clean_lines"
  printf -- '- Reclaimed bytes: %s\n\n' "$reclaimed"
  printf '## Needs your decision\n\n'
  if [ "$scan_status" -eq 0 ]; then
    revalidate_temp "$SCAN_TEMP" "$MEMORY_DIR" "$SCAN_TEMP_IDENTITY" "$SCAN_TEMP_PARENT_IDENTITY" || exit "$?"
    candidate_count=0
    while IFS=$'\t' read -r candidate_id category size mtime digest encoded consequence confidence extra; do
      [ -n "$candidate_id" ] || continue
      if [ -n "${extra:-}" ]; then scan_status=4; break; fi
      decoded="$(printf '%s' "$encoded" | /usr/bin/base64 -D 2>/dev/null)" || { scan_status=4; break; }
      friendly_path="$(printf '%s' "$decoded" | /usr/bin/tr '\r\n\t' '   ' | /usr/bin/sed -e 's/\\/\\\\/g' -e 's/`/\\`/g' -e 's/\*/\\*/g' -e 's/_/\\_/g' -e 's/\[/\\[/g' -e 's/\]/\\]/g' -e 's/(/\\(/g' -e 's/)/\\)/g' -e 's/#/\\#/g' -e 's/>/\\>/g' -e 's/|/\\|/g')"
      friendly_consequence="$(printf '%s' "$consequence" | /usr/bin/tr '\r\n\t' '   ' | /usr/bin/sed -e 's/\\/\\\\/g' -e 's/`/\\`/g' -e 's/\*/\\*/g' -e 's/_/\\_/g' -e 's/\[/\\[/g' -e 's/\]/\\]/g' -e 's/(/\\(/g' -e 's/)/\\)/g' -e 's/#/\\#/g' -e 's/>/\\>/g' -e 's/|/\\|/g')"
      printf -- '- **%s** — %s — %s bytes — %s — %s — confidence: %s\n' "$candidate_id" "$friendly_path" "$size" "$category" "$friendly_consequence" "$confidence"
      candidate_count=$((candidate_count + 1))
    done < "$SCAN_TEMP"
    [ "$candidate_count" -gt 0 ] || printf '%s\n' '- No candidates.'
  fi
  if [ "$scan_status" -ne 0 ]; then
    printf '%s\n' '- Candidate scan failed (status 4); the previous pending review was preserved.'
  fi
  printf '\n## Not touched\n\n'
  [ -z "$untouched_lines" ] || printf '%s' "$untouched_lines"
  [ "$clean_status" -eq 0 ] || printf -- '- Automatic Trash cleanup had a partial failure (status %s).\n' "$clean_status"
  [ "$scan_status" -eq 0 ] || printf '%s\n' '- Candidate paths were not changed because scanning did not complete.'
  if [ -z "$untouched_lines" ] && [ "$clean_status" -eq 0 ] && [ "$scan_status" -eq 0 ]; then
    printf '%s\n' '- No additional items.'
  fi
} > "$REPORT_TEMP" || exit 4

report_path="$REPORTS_DIR/$file_time-weekly-report.md"
[ ! -L "$report_path" ] || exit 3
replace_temp_for_test "$REPORT_TEMP" "${NBA_TEST_REPLACE_REPORT_TEMP:-0}" || exit "$?"
revalidate_temp "$REPORT_TEMP" "$REPORTS_DIR" "$REPORT_TEMP_IDENTITY" "$REPORT_TEMP_PARENT_IDENTITY" || exit "$?"
publish_temp "$REPORT_TEMP" "$REPORTS_DIR" "$REPORT_TEMP_IDENTITY" "$REPORT_TEMP_PARENT_IDENTITY" "$report_path" || exit "$?"
REPORT_TEMP=""

if [ "$scan_status" -eq 0 ]; then
  [ ! -L "$PENDING_FILE" ] || exit 3
  revalidate_temp "$SCAN_TEMP" "$MEMORY_DIR" "$SCAN_TEMP_IDENTITY" "$SCAN_TEMP_PARENT_IDENTITY" || exit "$?"
  publish_temp "$SCAN_TEMP" "$MEMORY_DIR" "$SCAN_TEMP_IDENTITY" "$SCAN_TEMP_PARENT_IDENTITY" "$PENDING_FILE" || exit "$?"
  SCAN_TEMP=""
fi

/usr/bin/find "$REPORTS_DIR" -maxdepth 1 -type f -name '[0-9]*-weekly-report.md' -print > "$ROTATION_TEMP" || exit 4
/usr/bin/sort -o "$ROTATION_TEMP" "$ROTATION_TEMP" || exit 4
report_count="$(/usr/bin/wc -l < "$ROTATION_TEMP" | /usr/bin/tr -d ' ')" || exit 4
max_reports="$(policy_get MAX_REPORTS)"
remove_count=$((report_count - max_reports))
if [ "$remove_count" -gt 0 ]; then
  removed=0
  while IFS= read -r old_report; do
    [ "$removed" -lt "$remove_count" ] || break
    case "$old_report" in "$REPORTS_DIR"/[0-9]*-weekly-report.md) /bin/rm -f -- "$old_report" || exit 4;; *) exit 3;; esac
    removed=$((removed + 1))
  done < "$ROTATION_TEMP"
fi
/bin/rm -f -- "$ROTATION_TEMP" || exit 4
ROTATION_TEMP=""

notification_status=0
if [ "$NO_NOTIFY" = false ] && [ "$(policy_get NOTIFICATIONS)" = true ]; then
  bash "$ROOT/scripts/notify.sh" 'Mac Cleanup Agent' 'Weekly review is ready'
  notification_status="$?"
  [ "$notification_status" -eq 0 ] || notification_status=4
fi

final_status=0
[ "$clean_status" -eq 0 ] || final_status=4
[ "$scan_status" -eq 0 ] || final_status=4
[ "$notification_status" -eq 0 ] || final_status=4
if [ "$final_status" -eq 0 ]; then
  append_weekly_history "status=success report=$file_time-weekly-report.md reclaimed_bytes=$reclaimed" || exit "$?"
else
  detail='status=partial_failure'
  [ "$clean_status" -eq 0 ] || detail="$detail cleanup_status=$clean_status"
  [ "$scan_status" -eq 0 ] || detail="$detail scan_status=$scan_status"
  [ "$notification_status" -eq 0 ] || detail="$detail notification_status=$notification_status"
  append_weekly_history "$detail report=$file_time-weekly-report.md" || exit "$?"
fi
exit "$final_status"
