#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$ROOT/scripts/lib/common.sh"
. "$ROOT/scripts/lib/policy.sh"
TEST_BUILD=false

result=""
dry_run=false
RESULT_PATH=""
RESULT_TEMP=""
TOP_MANIFEST=""
SCAN_MANIFEST=""
ACTIVE_QDIR=""
ACTIVE_QITEM=""
ACTIVE_ORIGINAL=""
MODE_MANIFEST=""
FINAL_STATUS=0
TEST_GATE=false
RESULT_PARENT_IDENTITY=""
RESULT_TEMP_IDENTITY=""
RESULT_TEMP_PARENT_IDENTITY=""
REPORTS_IDENTITY=""
FORCE_RESULT_RECOVERY=false
HISTORY_APPEND_FD=""
HISTORY_APPEND_IDENTITY=""
CHILD_HISTORY_TEST_REPLACED=false
RESULT_TEMP_TEST_REPLACED=false

cleanup_on_exit() {
  [ -z "$SCAN_MANIFEST" ] || /bin/rm -f "$SCAN_MANIFEST" >/dev/null 2>&1 || :
  [ -z "$TOP_MANIFEST" ] || /bin/rm -f "$TOP_MANIFEST" >/dev/null 2>&1 || :
  [ -z "$RESULT_TEMP" ] || /bin/rm -f "$RESULT_TEMP" >/dev/null 2>&1 || :
  if [ -n "$ACTIVE_QITEM" ] && [ -e "$ACTIVE_QITEM" ] && [ -n "$ACTIVE_ORIGINAL" ]; then
    if command -v restore_quarantine >/dev/null 2>&1; then
      restore_quarantine >/dev/null 2>&1 || journal_recovery >/dev/null 2>&1 || :
    elif [ ! -e "$ACTIVE_ORIGINAL" ]; then
      /bin/mv "$ACTIVE_QITEM" "$ACTIVE_ORIGINAL" >/dev/null 2>&1 || :
    fi
  fi
  [ -z "$ACTIVE_QDIR" ] || /bin/rmdir "$ACTIVE_QDIR" >/dev/null 2>&1 || :
}
trap cleanup_on_exit EXIT
trap 'exit 4' HUP INT TERM

raise_status() {
  case "$1" in
    4) FINAL_STATUS=4;;
    3) [ "$FINAL_STATUS" -eq 4 ] || FINAL_STATUS=3;;
  esac
}

test_seam() {
  [ "$TEST_GATE" = true ] && [ "${!1:-}" = "1" ]
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --result) [ "$#" -ge 2 ] || exit 2; result="$2"; shift 2;;
    --dry-run) dry_run=true; shift;;
    *) exit 2;;
  esac
done
[ -n "$result" ] || exit 2

validate_test_home() {
  local test_root test_name home_physical app_physical expected_app tmp_physical
  [ "${NBA_TEST_MODE:-}" = "1" ] || return 3
  [ -n "${NBA_TEST_ROOT:-}" ] && [ -d "$NBA_TEST_ROOT" ] || return 3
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
  [ "$app_physical" = "$expected_app" ] || return 3
}

validate_account_home() {
  local account_user account_home home_physical account_physical
  if [ "$TEST_BUILD" = true ]; then
    [ "${NBA_TEST_MODE:-}" = "1" ] && [ -n "${NBA_TEST_ROOT:-}" ] || return 3
    validate_test_home
    [ "$?" -eq 0 ] || return 3
    TEST_GATE=true
    return 0
  fi
  [ -z "${NBA_TEST_MODE:-}${NBA_TEST_ROOT:-}${NBA_NOW_EPOCH:-}" ] || return 3
  account_user="$(/usr/bin/id -un)" || return 3
  account_home="$(/usr/bin/dscl . -read "/Users/$account_user" NFSHomeDirectory 2>/dev/null | /usr/bin/awk -F ': ' '$1 == "NFSHomeDirectory" { print $2; exit }')"
  [ -n "$account_home" ] && [ -d "$account_home" ] || return 3
  home_physical="$(cd "$HOME" && pwd -P)" || return 3
  account_physical="$(cd "$account_home" && pwd -P)" || return 3
  [ "$home_physical" = "$account_physical" ] || return 3
}

validate_account_home || exit 3
expected_app="$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent"
[ "${NBA_CLEANUP_ROOT:-$expected_app}" = "$expected_app" ] || exit 3
[ ! -L "$expected_app" ] || exit 3
for runtime_child in config memory reports logs; do
  [ ! -L "$expected_app/$runtime_child" ] || exit 3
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
expected_app_physical="$(cd "$HOME" && pwd -P)/Library/Application Support/NoBadAdvice/MacCleanupAgent"
[ "$APP_ROOT" = "$expected_app_physical" ] || exit 3
for runtime_child in "$CONFIG_DIR" "$MEMORY_DIR" "$REPORTS_DIR" "$LOGS_DIR"; do
  [ -d "$runtime_child" ] && [ ! -L "$runtime_child" ] || exit 3
  case "$(cd "$runtime_child" && pwd -P)" in "$APP_ROOT"/*) :;; *) exit 3;; esac
done
REPORTS_IDENTITY="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$REPORTS_DIR" 2>/dev/null)" || exit 3

secure_history_mode() {
  case "$1" in ''|*[!0-7]*) return 1;; esac
  [ $((0$1 & 022)) -eq 0 ]
}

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

validate_inherited_history_fd() {
  local fd expected fields dev ino owner mode kind extra uid fd_fields
  fd="${NBA_HISTORY_FD:-}"
  expected="${NBA_HISTORY_IDENTITY:-}"
  if [ -z "$fd$expected" ]; then return 0; fi
  [ "$fd" = 8 ] && [ -n "$expected" ] || return 3
  [ -f "$HISTORY_FILE" ] && [ ! -L "$HISTORY_FILE" ] || return 3
  fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$HISTORY_FILE" 2>/dev/null)" || return 3
  IFS=$'\t' read -r dev ino owner mode kind extra <<EOF
$fields
EOF
  uid="$(/usr/bin/id -u)" || return 3
  [ -z "${extra:-}" ] && [ "$kind" = 'Regular File' ] && [ "$owner" = "$uid" ] && secure_history_mode "$mode" || return 3
  [ "$fields" = "$expected" ] || return 3
  fd_fields="$(history_fd_identity "$fd")" || return "$?"
  [ "$fd_fields" = "$fields" ] || return 3
  HISTORY_APPEND_FD="$fd"
  HISTORY_APPEND_IDENTITY="$fields"
}

validate_inherited_history_fd || exit "$?"

validate_result_path() {
  local parent base canonical memory reports parent_fields dev ino owner mode kind extra uid
  [ ! -L "$1" ] || return 3
  [ ! -e "$1" ] || [ -f "$1" ] || return 3
  parent="$(/usr/bin/dirname "$1")" || return 3
  base="$(/usr/bin/basename "$1")" || return 3
  case "$base" in ''|.|..) return 3;; esac
  [ -d "$parent" ] && [ ! -L "$parent" ] || return 3
  canonical="$(cd "$parent" && pwd -P)/$base" || return 3
  memory="$(cd "$MEMORY_DIR" && pwd -P)" || return 3
  reports="$(cd "$REPORTS_DIR" && pwd -P)" || return 3
  case "$canonical" in "$memory"/*|"$reports"/*) :;; *) return 3;; esac
  [ "$canonical" != "$HISTORY_FILE" ] && [ "$canonical" != "$PENDING_FILE" ] || return 3
  case "$base" in
    cleanup-history.md|pending-review.tsv|cleanup-result-recovery.*|result-recovery-reference.*|.clean-result.*|.trash-manifest.*|.tree-manifest.*|.modes.*|.freeze-nodes.*|.nba-cleanup-quarantine|.item.*) return 3;;
  esac
  parent_fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$parent" 2>/dev/null)" || return 3
  IFS=$'\t' read -r dev ino owner mode kind extra <<EOF
$parent_fields
EOF
  uid="$(/usr/bin/id -u)" || return 3
  [ -z "${extra:-}" ] && [ "$kind" = Directory ] && [ "$owner" = "$uid" ] && secure_history_mode "$mode" || return 3
  RESULT_PATH="$canonical"
  RESULT_PARENT_IDENTITY="$parent_fields"
}

validate_result_path "$result" || exit 3
load_policy "$POLICY_FILE" && validate_policy || exit 2
[ -z "${NBA_NOW_EPOCH:-}" ] || [ "$TEST_GATE" = true ] || exit 3
now="${NBA_NOW_EPOCH:-$(/bin/date +%s)}"
is_uint "$now" || exit 2
[ "${#now}" -lt 10 ] || { [ "${#now}" -eq 10 ] && [ "$now" -le 2147483647 ]; } || exit 2

secure_temp_file() {
  local parent template created canonical_parent
  parent="$1"
  template="$2"
  created="$(/usr/bin/mktemp "$parent/$template")" || return 4
  [ -f "$created" ] && [ ! -L "$created" ] || { /bin/rm -f "$created" >/dev/null 2>&1 || :; return 4; }
  canonical_parent="$(cd "$(/usr/bin/dirname "$created")" && pwd -P)" || { /bin/rm -f "$created" >/dev/null 2>&1 || :; return 4; }
  [ "$canonical_parent" = "$parent" ] || { /bin/rm -f "$created" >/dev/null 2>&1 || :; return 4; }
  /bin/chmod 600 "$created" || { /bin/rm -f "$created" >/dev/null 2>&1 || :; return 4; }
  printf '%s\n' "$created"
}

result_parent="$(cd "$(/usr/bin/dirname "$RESULT_PATH")" && pwd -P)" || exit 3
RESULT_TEMP="$(secure_temp_file "$result_parent" '.clean-result.XXXXXX')" || exit 4

result_parent_fields() {
  local parent="$1" fields dev ino owner mode kind extra uid canonical
  [ -d "$parent" ] && [ ! -L "$parent" ] || return 3
  canonical="$(cd "$parent" && pwd -P)" || return 3
  [ "$canonical" = "$parent" ] || return 3
  fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$parent" 2>/dev/null)" || return 3
  IFS=$'\t' read -r dev ino owner mode kind extra <<EOF
$fields
EOF
  uid="$(/usr/bin/id -u)" || return 3
  [ -z "${extra:-}" ] && [ "$kind" = Directory ] && [ "$owner" = "$uid" ] && secure_history_mode "$mode" || return 3
  RESULT_CURRENT_PARENT_IDENTITY="$fields"
}

result_temp_fields() {
  local fields dev ino owner mode kind extra uid
  [ -f "$RESULT_TEMP" ] && [ ! -L "$RESULT_TEMP" ] || return 3
  fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$RESULT_TEMP" 2>/dev/null)" || return 3
  IFS=$'\t' read -r dev ino owner mode kind extra <<EOF
$fields
EOF
  uid="$(/usr/bin/id -u)" || return 3
  [ -z "${extra:-}" ] && [ "$kind" = 'Regular File' ] && [ "$owner" = "$uid" ] && secure_history_mode "$mode" || return 3
  RESULT_CURRENT_TEMP_IDENTITY="$fields"
}

pin_result_temp() {
  result_parent_fields "$result_parent" || return "$?"
  RESULT_TEMP_PARENT_IDENTITY="$RESULT_CURRENT_PARENT_IDENTITY"
  result_temp_fields || return "$?"
  RESULT_TEMP_IDENTITY="$RESULT_CURRENT_TEMP_IDENTITY"
}

revalidate_result_temp() {
  result_parent_fields "$result_parent" || return "$?"
  [ "$RESULT_CURRENT_PARENT_IDENTITY" = "$RESULT_TEMP_PARENT_IDENTITY" ] || return 3
  result_temp_fields || return "$?"
  [ "$RESULT_CURRENT_TEMP_IDENTITY" = "$RESULT_TEMP_IDENTITY" ] || return 3
}

pin_result_temp || exit "$?"

append_record() {
  local action record_status bytes detail
  action="$1"; record_status="$2"; bytes="$3"; detail="$4"
  if [ "$bytes" = unknown ]; then [ "$record_status" = partial_failure ] || return 4; else is_uint "$bytes" || return 4; fi
  case "$action$record_status$detail" in *$'\t'*|*$'\n'*|*$'\r'*) return 4;; esac
  printf '%s\t%s\t%s\t%s\n' "$action" "$record_status" "$bytes" "$detail" >> "$RESULT_TEMP"
}

make_detail() {
  local prefix path digest
  prefix="$1"; path="$2"
  if test_seam NBA_TEST_FAIL_HASH; then
    DETAIL="$prefix:digest_unavailable"
    return 4
  fi
  digest="$(sha256_text "$path")" || { DETAIL="$prefix:digest_unavailable"; return 4; }
  case "$digest" in ''|*[!0-9a-f]*) DETAIL="$prefix:digest_unavailable"; return 4;; esac
  [ "${#digest}" -eq 64 ] || { DETAIL="$prefix:digest_unavailable"; return 4; }
  if [ -n "$prefix" ]; then DETAIL="$prefix:$digest"; else DETAIL="$digest"; fi
}

record_path() {
  local record_status bytes prefix path intended
  record_status="$1"; bytes="$2"; prefix="$3"; path="$4"; intended="$5"
  make_detail "$prefix" "$path" || raise_status 4
  append_record trash "$record_status" "$bytes" "$DETAIL" || raise_status 4
  raise_status "$intended"
}

record_digest() {
  local record_status bytes prefix digest intended detail
  record_status="$1"; bytes="$2"; prefix="$3"; digest="$4"; intended="$5"
  if [ -n "$prefix" ]; then detail="$prefix:$digest"; else detail="$digest"; fi
  append_record trash "$record_status" "$bytes" "$detail" || raise_status 4
  raise_status "$intended"
}

NODE_DEV=""; NODE_INO=""; NODE_TYPE=""; NODE_MTIME=""; NODE_SIZE=""; NODE_IDENTITY=""
node_stat() {
  local path base fields extra
  path="$1"
  base="$(/usr/bin/basename "$path")" || return 4
  if [ "$TEST_GATE" = true ] && [ "${NBA_TEST_FAIL_STAT_BASENAME:-}" = "$base" ]; then return 4; fi
  fields="$(/usr/bin/stat -f $'%d\t%i\t%HT\t%m\t%z' "$path" 2>/dev/null)" || return 4
  IFS=$'\t' read -r NODE_DEV NODE_INO NODE_TYPE NODE_MTIME NODE_SIZE extra <<EOF
$fields
EOF
  [ -z "${extra:-}" ] || return 4
  is_uint "$NODE_DEV" && is_uint "$NODE_INO" && is_uint "$NODE_MTIME" && is_uint "$NODE_SIZE" || return 4
  [ -n "$NODE_TYPE" ] || return 4
  if [ "$TEST_GATE" = true ] && [ "${NBA_TEST_FORCE_CROSS_DEVICE_BASENAME:-}" = "$base" ]; then NODE_DEV=$((NODE_DEV + 1)); fi
  NODE_IDENTITY="$NODE_DEV:$NODE_INO:$NODE_TYPE:$NODE_MTIME:$NODE_SIZE"
}

SCAN_NEWEST=0; SCAN_BYTES=0; SCAN_REASON=""; SCAN_IDENTITY=""
scan_tree() {
  local root expected_dev node seen rc next_bytes
  root="$1"; expected_dev="$2"
  SCAN_NEWEST=0; SCAN_BYTES=0; SCAN_REASON=""; SCAN_IDENTITY=""; seen=0
  SCAN_MANIFEST="$(secure_temp_file "$APP_ROOT" '.tree-manifest.XXXXXX')" || { SCAN_REASON=manifest_failed; return 4; }
  if test_seam NBA_TEST_FAIL_TRAVERSAL; then
    SCAN_REASON=traversal_failed
    /bin/rm -f "$SCAN_MANIFEST" >/dev/null 2>&1 || :
    SCAN_MANIFEST=""
    return 4
  fi
  if ! /usr/bin/find -x "$root" -print0 > "$SCAN_MANIFEST" 2>/dev/null; then
    SCAN_REASON=traversal_failed
    /bin/rm -f "$SCAN_MANIFEST" >/dev/null 2>&1 || :
    SCAN_MANIFEST=""
    return 4
  fi
  rc=0
  while IFS= read -r -d '' node; do
    seen=$((seen + 1))
    if [ -L "$node" ]; then SCAN_REASON=nested_symlink; rc=3; break; fi
    if ! node_stat "$node"; then SCAN_REASON=stat_failed; rc=4; break; fi
    if [ "$NODE_DEV" != "$expected_dev" ]; then SCAN_REASON=cross_device; rc=3; break; fi
    [ "$seen" -ne 1 ] || SCAN_IDENTITY="$NODE_IDENTITY"
    [ "$NODE_MTIME" -le "$SCAN_NEWEST" ] || SCAN_NEWEST="$NODE_MTIME"
    next_bytes=$((SCAN_BYTES + NODE_SIZE))
    [ "$next_bytes" -ge "$SCAN_BYTES" ] || { SCAN_REASON=bytes_overflow; rc=4; break; }
    SCAN_BYTES="$next_bytes"
  done < "$SCAN_MANIFEST"
  [ "$seen" -gt 0 ] || { SCAN_REASON=traversal_empty; rc=4; }
  if test_seam NBA_TEST_FAIL_MANIFEST_CLEANUP; then
    /bin/rm -f "$SCAN_MANIFEST" >/dev/null 2>&1 || :
    SCAN_REASON=cleanup_failed
    rc=4
  elif ! /bin/rm -f "$SCAN_MANIFEST"; then
    SCAN_REASON=cleanup_failed
    rc=4
  fi
  SCAN_MANIFEST=""
  return "$rc"
}

encode_text() {
  printf '%s' "$1" | /usr/bin/base64 | /usr/bin/tr -d '\n'
}

journal_event() {
  local event detail fd_fields protected_target target_canonical test_root_canonical held_target
  event="$1"; detail="$2"
  case "$event$detail" in *$'\n'*|*$'\r'*) return 4;; esac
  test_seam NBA_TEST_FAIL_JOURNAL_WRITE && return 4
  if test_seam NBA_TEST_FAIL_JOURNAL_OUTCOME && [ "$event" = trash_outcome ] && [ "${detail#status=deleted}" != "$detail" ]; then return 4; fi
  if [ -n "$HISTORY_APPEND_FD" ]; then
    if [ "$TEST_GATE" = true ] && [ "$CHILD_HISTORY_TEST_REPLACED" = false ] && [ "${NBA_TEST_REPLACE_HISTORY_BEFORE_CHILD:-0}" = 1 ]; then
      protected_target="${NBA_TEST_HISTORY_PROTECTED_TARGET:-}"
      [ -f "$protected_target" ] && [ ! -L "$protected_target" ] || return 3
      target_canonical="$(cd "$(/usr/bin/dirname "$protected_target")" && pwd -P)/$(/usr/bin/basename "$protected_target")" || return 3
      test_root_canonical="$(cd "$NBA_TEST_ROOT" && pwd -P)" || return 3
      case "$target_canonical" in "$test_root_canonical"/*) :;; *) return 3;; esac
      held_target="$MEMORY_DIR/.cleanup-history-held-child.$$"
      /bin/mv "$HISTORY_FILE" "$held_target" || return 4
      /bin/ln -s "$target_canonical" "$HISTORY_FILE" || { /bin/mv "$held_target" "$HISTORY_FILE" >/dev/null 2>&1 || :; return 4; }
      CHILD_HISTORY_TEST_REPLACED=true
    fi
    fd_fields="$(history_fd_identity "$HISTORY_APPEND_FD")" || return "$?"
    [ "$fd_fields" = "$HISTORY_APPEND_IDENTITY" ] || return 3
    printf -- '- %s | %s %s\n' "$(/bin/date '+%Y-%m-%d %H:%M:%S %z')" "$event" "$detail" >&"$HISTORY_APPEND_FD" || return 4
  else
    [ ! -L "$HISTORY_FILE" ] || return 4
    printf -- '- %s | %s %s\n' "$(/bin/date '+%Y-%m-%d %H:%M:%S %z')" "$event" "$detail" >> "$HISTORY_FILE" || return 4
  fi
  test_seam NBA_TEST_FAIL_JOURNAL_SYNC && return 4
  /bin/sync >/dev/null 2>&1 || return 4
}

journal_recovery() {
  local encoded digest
  [ -n "$ACTIVE_QITEM" ] || return 4
  encoded="$(encode_text "$ACTIVE_QITEM")" || return 4
  digest="$(sha256_text "$ACTIVE_QITEM")" || return 4
  journal_event recovery_stranded "quarantine_b64=$encoded digest=$digest"
}

restore_modes() {
  local mode node rc
  [ -n "$MODE_MANIFEST" ] && [ -f "$MODE_MANIFEST" ] || return 0
  rc=0
  while IFS= read -r -d '' mode && IFS= read -r -d '' node; do
    case "$mode" in ''|*[!0-7]*) rc=4; continue;; esac
    [ ! -e "$node" ] || /bin/chmod "$mode" "$node" || rc=4
  done < "$MODE_MANIFEST"
  return "$rc"
}

freeze_tree() {
  local root qdir nodes node mode rc
  root="$1"; qdir="$2"; rc=0
  MODE_MANIFEST="$(secure_temp_file "$qdir" '.modes.XXXXXX')" || return 4
  nodes="$(secure_temp_file "$qdir" '.freeze-nodes.XXXXXX')" || return 4
  if ! /usr/bin/find -x "$root" -print0 > "$nodes" 2>/dev/null; then /bin/rm -f "$nodes"; return 4; fi
  while IFS= read -r -d '' node; do
    [ ! -L "$node" ] || { rc=3; break; }
    mode="$(/usr/bin/stat -f '%Lp' "$node" 2>/dev/null)" || { rc=4; break; }
    case "$mode" in ''|*[!0-7]*) rc=4; break;; esac
    printf '%s\0%s\0' "$mode" "$node" >> "$MODE_MANIFEST" || { rc=4; break; }
    /bin/chmod a-w "$node" || { rc=3; break; }
  done < "$nodes"
  /bin/rm -f "$nodes" || rc=4
  if [ "$rc" -ne 0 ]; then restore_modes >/dev/null 2>&1 || :; fi
  return "$rc"
}

tree_lsof_status() {
  local item rc
  item="$1"
  LSOF_REASON=""
  test_seam NBA_TEST_FORCE_OPEN_HANDLE && { LSOF_REASON=open_handle; return 0; }
  test_seam NBA_TEST_LSOF_ABSENT && { LSOF_REASON=lsof_unavailable; return 4; }
  test_seam NBA_TEST_LSOF_INDETERMINATE && { LSOF_REASON=lsof_indeterminate; return 4; }
  [ -x /usr/sbin/lsof ] || { LSOF_REASON=lsof_unavailable; return 4; }
  if [ -d "$item" ]; then /usr/sbin/lsof -nP +D "$item" >/dev/null 2>&1; else /usr/sbin/lsof -nP "$item" >/dev/null 2>&1; fi
  rc="$?"
  [ "$rc" -eq 0 ] && { LSOF_REASON=open_handle; return 0; }
  [ "$rc" -eq 1 ] && return 1
  LSOF_REASON=lsof_indeterminate
  return 4
}

mutate_after_freeze_for_test() {
  local item target
  test_seam NBA_TEST_MUTATE_AFTER_FREEZE || return 0
  item="$1"
  if [ -d "$item" ]; then target="$(/usr/bin/find -x "$item" -type f -print -quit 2>/dev/null)"; else target="$item"; fi
  [ -n "$target" ] || return 4
  /bin/chmod u+w "$target" || return 4
  printf mutation >> "$target" || return 4
}

mutate_after_permissions_for_test() {
  local item target
  test_seam NBA_TEST_MUTATE_AFTER_PERMISSIONS || return 0
  item="$1"
  if [ -d "$item" ]; then target="$(/usr/bin/find -x "$item" -type f -print -quit 2>/dev/null)"; else target="$item"; fi
  [ -n "$target" ] || return 4
  /bin/chmod u+w "$target" || return 4
  printf post-permission-mutation >> "$target" || return 4
}

enable_quarantined_unlink() {
  local mode node
  [ -n "$MODE_MANIFEST" ] && [ -f "$MODE_MANIFEST" ] || return 4
  while IFS= read -r -d '' mode && IFS= read -r -d '' node; do
    [ ! -d "$node" ] || /bin/chmod u+w "$node" || return 4
  done < "$MODE_MANIFEST"
}

restore_quarantine() {
  local original_parent original_parent_canonical original_dev
  [ -e "$ACTIVE_QITEM" ] || { ACTIVE_QITEM=""; return 0; }
  if test_seam NBA_TEST_FAIL_RESTORE; then journal_recovery >/dev/null 2>&1 || :; return 4; fi
  restore_modes || { journal_recovery >/dev/null 2>&1 || :; return 4; }
  [ ! -e "$ACTIVE_ORIGINAL" ] || return 4
  original_parent="$(/usr/bin/dirname "$ACTIVE_ORIGINAL")" || return 4
  original_parent_canonical="$(cd "$original_parent" && pwd -P)" || return 4
  [ "$original_parent_canonical" = "$trash" ] || return 3
  node_stat "$trash" || return 4
  original_dev="$NODE_DEV"
  [ "$original_dev" = "$trash_dev" ] || return 3
  /bin/mv "$ACTIVE_QITEM" "$ACTIVE_ORIGINAL" || return 4
  [ -z "$MODE_MANIFEST" ] || /bin/rm -f "$MODE_MANIFEST" || return 4
  MODE_MANIFEST=""
  ACTIVE_QITEM=""; ACTIVE_ORIGINAL=""
}

DELETE_REASON=""; DELETE_IMPACT=0; DELETE_COMPLETED=false
abort_after_intent() {
  local qdir quarantine_root reason digest desired
  qdir="$1"; quarantine_root="$2"; reason="$3"; digest="$4"; desired="$5"
  DELETE_REASON="$reason"
  restore_quarantine || { DELETE_REASON=restore_failed; return 4; }
  journal_event trash_outcome "status=aborted_restored reason=$reason digest=$digest" || { DELETE_REASON=journal_abort_failed; return 4; }
  /bin/rmdir "$qdir" >/dev/null 2>&1 || { DELETE_REASON=quarantine_cleanup_failed; return 4; }
  /bin/rmdir "$quarantine_root" >/dev/null 2>&1 || :
  ACTIVE_QDIR=""
  return "$desired"
}

quarantine_delete() {
  local original reviewed_identity reviewed_newest reviewed_bytes source_dev source_digest quarantine_root qdir qitem after_identity rc post_bytes impact encoded qdir_dev qdir_ino
  original="$1"; reviewed_identity="$2"; reviewed_newest="$3"; reviewed_bytes="$4"; source_dev="$5"; source_digest="$6"
  DELETE_REASON=""; DELETE_IMPACT=0; DELETE_COMPLETED=false
  quarantine_root="$trash/.nba-cleanup-quarantine"
  if [ -L "$quarantine_root" ]; then DELETE_REASON=quarantine_symlink; return 3; fi
  /bin/mkdir -p "$quarantine_root" || { DELETE_REASON=quarantine_create_failed; return 4; }
  /bin/chmod 700 "$quarantine_root" || { DELETE_REASON=quarantine_mode_failed; return 4; }
  quarantine_root="$(cd "$quarantine_root" && pwd -P)" || { DELETE_REASON=quarantine_invalid; return 4; }
  case "$quarantine_root" in "$trash"/.nba-cleanup-quarantine) :;; *) DELETE_REASON=quarantine_invalid; return 3;; esac
  node_stat "$quarantine_root" || { DELETE_REASON=quarantine_stat_failed; return 4; }
  [ "$NODE_DEV" = "$source_dev" ] || { DELETE_REASON=quarantine_cross_device; return 3; }
  qdir="$(/usr/bin/mktemp -d "$quarantine_root/.item.XXXXXX")" || { DELETE_REASON=quarantine_create_failed; return 4; }
  /bin/chmod 700 "$qdir" || { /bin/rmdir "$qdir" >/dev/null 2>&1 || :; DELETE_REASON=quarantine_mode_failed; return 4; }
  [ ! -L "$qdir" ] && [ "$(cd "$(/usr/bin/dirname "$qdir")" && pwd -P)" = "$quarantine_root" ] || { /bin/rmdir "$qdir" >/dev/null 2>&1 || :; DELETE_REASON=quarantine_invalid; return 3; }
  node_stat "$qdir" || { /bin/rmdir "$qdir" >/dev/null 2>&1 || :; DELETE_REASON=quarantine_stat_failed; return 4; }
  [ "$NODE_DEV" = "$source_dev" ] || { /bin/rmdir "$qdir" >/dev/null 2>&1 || :; DELETE_REASON=quarantine_cross_device; return 3; }
  qdir_dev="$NODE_DEV"; qdir_ino="$NODE_INO"

  node_stat "$original" || { /bin/rmdir "$qdir" >/dev/null 2>&1 || :; DELETE_REASON=pre_move_stat_failed; return 4; }
  [ "$NODE_IDENTITY" = "$reviewed_identity" ] || { /bin/rmdir "$qdir" >/dev/null 2>&1 || :; DELETE_REASON=identity_mismatch; return 3; }
  qitem="$qdir/item"
  if test_seam NBA_TEST_FAIL_QUARANTINE_MOVE; then
    /bin/rmdir "$qdir" >/dev/null 2>&1 || :
    DELETE_REASON=move_failed
    return 4
  fi
  /bin/mv "$original" "$qitem" || { /bin/rmdir "$qdir" >/dev/null 2>&1 || :; DELETE_REASON=move_failed; return 4; }
  ACTIVE_QDIR="$qdir"; ACTIVE_QITEM="$qitem"; ACTIVE_ORIGINAL="$original"
  if test_seam NBA_TEST_SIGNAL_AFTER_MOVE; then
    /bin/kill -TERM "$$"
  fi

  node_stat "$qitem" || { DELETE_REASON=post_move_stat_failed; restore_quarantine || return 4; /bin/rmdir "$qdir" || return 4; ACTIVE_QDIR=""; return 4; }
  after_identity="$NODE_IDENTITY"
  test_seam NBA_TEST_FORCE_IDENTITY_MISMATCH && after_identity="forced-mismatch"
  if [ "$after_identity" != "$reviewed_identity" ]; then
    DELETE_REASON=identity_mismatch
    restore_quarantine || { DELETE_REASON=restore_failed; return 4; }
    /bin/rmdir "$qdir" || return 4
    /bin/rmdir "$quarantine_root" >/dev/null 2>&1 || :
    ACTIVE_QDIR=""
    return 3
  fi

  freeze_tree "$qitem" "$qdir"
  rc="$?"
  if [ "$rc" -ne 0 ]; then
    DELETE_REASON=freeze_failed
    restore_quarantine || { DELETE_REASON=restore_failed; return 4; }
    /bin/rmdir "$qdir" >/dev/null 2>&1 || :
    /bin/rmdir "$quarantine_root" >/dev/null 2>&1 || :
    ACTIVE_QDIR=""
    return "$rc"
  fi
  tree_lsof_status "$qitem"; rc="$?"
  case "$rc" in
    0) DELETE_REASON="$LSOF_REASON";;
    1) :;;
    *) DELETE_REASON="$LSOF_REASON";;
  esac
  if [ "$rc" -ne 1 ]; then
    restore_quarantine || { DELETE_REASON=restore_failed; return 4; }
    /bin/rmdir "$qdir" >/dev/null 2>&1 || :
    /bin/rmdir "$quarantine_root" >/dev/null 2>&1 || :
    ACTIVE_QDIR=""
    return 3
  fi
  mutate_after_freeze_for_test "$qitem" || { DELETE_REASON=mutation_test_failed; restore_quarantine || { DELETE_REASON=restore_failed; return 4; }; return 4; }

  encoded="$(encode_text "$qitem")" || { DELETE_REASON=journal_encode_failed; restore_quarantine || { DELETE_REASON=restore_failed; return 4; }; return 4; }
  if ! journal_event trash_intent "bytes=$reviewed_bytes digest=$source_digest quarantine_b64=$encoded"; then
    DELETE_REASON=journal_intent_failed
    restore_quarantine || { DELETE_REASON=restore_failed; return 4; }
    /bin/rmdir "$qdir" >/dev/null 2>&1 || :
    /bin/rmdir "$quarantine_root" >/dev/null 2>&1 || :
    ACTIVE_QDIR=""
    return 4
  fi

  scan_tree "$qitem" "$source_dev"
  rc="$?"
  if [ "$rc" -ne 0 ]; then
    abort_after_intent "$qdir" "$quarantine_root" "quarantine_$SCAN_REASON" "$source_digest" "$rc"
    return "$?"
  fi
  if [ "$SCAN_IDENTITY" != "$reviewed_identity" ] || [ "$SCAN_NEWEST" != "$reviewed_newest" ] || [ "$SCAN_BYTES" != "$reviewed_bytes" ]; then
    abort_after_intent "$qdir" "$quarantine_root" metadata_mismatch "$source_digest" 3
    return "$?"
  fi
  if [ "$now" -le "$SCAN_NEWEST" ] || [ $((now - SCAN_NEWEST)) -le "$retention_seconds" ]; then
    abort_after_intent "$qdir" "$quarantine_root" retention_changed "$source_digest" 3
    return "$?"
  fi

  enable_quarantined_unlink || { abort_after_intent "$qdir" "$quarantine_root" unlink_prepare_failed "$source_digest" 3; return "$?"; }
  mutate_after_permissions_for_test "$qitem" || { abort_after_intent "$qdir" "$quarantine_root" mutation_test_failed "$source_digest" 4; return "$?"; }
  if test_seam NBA_TEST_FINAL_SCAN_SAFETY; then
    SCAN_REASON=forced_safety
    rc=3
  elif test_seam NBA_TEST_FINAL_SCAN_OPERATIONAL; then
    SCAN_REASON=forced_operational
    rc=4
  else
    scan_tree "$qitem" "$source_dev"
    rc="$?"
  fi
  if [ "$rc" -ne 0 ]; then
    abort_after_intent "$qdir" "$quarantine_root" "final_$SCAN_REASON" "$source_digest" "$rc"
    return "$?"
  fi
  if [ "$SCAN_IDENTITY" != "$reviewed_identity" ] || [ "$SCAN_NEWEST" != "$reviewed_newest" ] || [ "$SCAN_BYTES" != "$reviewed_bytes" ]; then
    abort_after_intent "$qdir" "$quarantine_root" metadata_mismatch "$source_digest" 3
    return "$?"
  fi
  tree_lsof_status "$qitem"; rc="$?"
  case "$rc" in
    1) :;;
    0) abort_after_intent "$qdir" "$quarantine_root" "$LSOF_REASON" "$source_digest" 3; return "$?";;
    *) abort_after_intent "$qdir" "$quarantine_root" "$LSOF_REASON" "$source_digest" 3; return "$?";;
  esac
  rc=0
  remove_quarantined_item "$quarantine_root" "$qdir" "$qitem" "$qdir_dev" "$qdir_ino"
  rc="$?"
  if [ "$rc" -eq 0 ]; then
    [ ! -e "$qitem" ] || rc=4
  elif [ "$rc" -eq 3 ]; then
    abort_after_intent "$qdir" "$quarantine_root" final_boundary "$source_digest" 3
    return "$?"
  fi
  if [ "${rc:-0}" -ne 0 ]; then
    post_bytes=0
    if [ -e "$qitem" ]; then
      if test_seam NBA_TEST_FAIL_POST_MEASUREMENT; then
        DELETE_IMPACT=unknown
      elif scan_tree "$qitem" "$source_dev"; then
        post_bytes="$SCAN_BYTES"
        impact=$((reviewed_bytes - post_bytes))
        [ "$impact" -ge 0 ] || impact=0
        DELETE_IMPACT="$impact"
      else
        DELETE_IMPACT=unknown
      fi
    else
      DELETE_IMPACT="$reviewed_bytes"
    fi
    DELETE_REASON=remove_failed
    journal_event trash_outcome "status=partial_failure impact=$DELETE_IMPACT digest=$source_digest" || FORCE_RESULT_RECOVERY=true
    if [ -e "$qitem" ]; then restore_quarantine || { DELETE_REASON=restore_failed; return 4; }; else ACTIVE_QITEM=""; ACTIVE_ORIGINAL=""; fi
    [ -z "$MODE_MANIFEST" ] || /bin/rm -f "$MODE_MANIFEST" >/dev/null 2>&1 || :
    MODE_MANIFEST=""
    /bin/rmdir "$qdir" || return 4
    /bin/rmdir "$quarantine_root" >/dev/null 2>&1 || :
    ACTIVE_QDIR=""
    return 4
  fi

  DELETE_COMPLETED=true
  ACTIVE_QITEM=""; ACTIVE_ORIGINAL=""
  journal_event trash_outcome "status=deleted bytes=$reviewed_bytes digest=$source_digest" || { DELETE_REASON=journal_outcome_failed; FORCE_RESULT_RECOVERY=true; return 4; }
  [ -z "$MODE_MANIFEST" ] || /bin/rm -f "$MODE_MANIFEST" || { DELETE_REASON=quarantine_cleanup_failed; return 4; }
  MODE_MANIFEST=""
  if test_seam NBA_TEST_FAIL_QUARANTINE_CLEANUP; then DELETE_REASON=quarantine_cleanup_failed; return 4; fi
  /bin/rmdir "$qdir" || { DELETE_REASON=quarantine_cleanup_failed; return 4; }
  /bin/rmdir "$quarantine_root" >/dev/null 2>&1 || :
  ACTIVE_QDIR=""
  return 0
}

write_recovery_reference_sidecar() {
  local kind path encoded ref
  kind="$1"; path="$2"
  encoded="$(encode_text "$path")" || return 4
  ref="$(/usr/bin/mktemp "$MEMORY_DIR/result-recovery-reference.XXXXXX")" || return 4
  /bin/chmod 600 "$ref" || { /bin/rm -f "$ref"; return 4; }
  printf '%s path_b64=%s\n' "$kind" "$encoded" > "$ref" || { /bin/rm -f "$ref"; return 4; }
  /bin/sync >/dev/null 2>&1 || return 4
}

journal_or_sidecar_recovery_reference() {
  local event key path encoded
  event="$1"; key="$2"; path="$3"
  encoded="$(encode_text "$path")" || return 4
  journal_event "$event" "$key=$encoded" && return 0
  write_recovery_reference_sidecar "$event" "$path"
  return 4
}

retain_result_temp_fallback() {
  local reason stranded
  reason="$1"
  [ -n "$RESULT_TEMP" ] || return 4
  revalidate_result_temp || return "$?"
  stranded="$RESULT_TEMP"
  RESULT_TEMP=""
  journal_or_sidecar_recovery_reference result_recovery_fallback temp_b64 "$stranded"
  return 4
}

preserve_result_recovery() {
  local artifact current_reports_identity validation_status
  [ -n "$RESULT_TEMP" ] || return 4
  revalidate_result_temp || return "$?"
  result_parent_fields "$REPORTS_DIR" || return "$?"
  current_reports_identity="$RESULT_CURRENT_PARENT_IDENTITY"
  if test_seam NBA_TEST_FAIL_RECOVERY_PUBLICATION; then current_reports_identity=forced-mismatch; fi
  if [ "$current_reports_identity" != "$REPORTS_IDENTITY" ] || [ -L "$REPORTS_DIR" ]; then
    retain_result_temp_fallback reports_identity_unsafe
    return 4
  fi
  if test_seam NBA_TEST_FAIL_RECOVERY_MKTEMP; then
    retain_result_temp_fallback recovery_mktemp_failed
    return 4
  fi
  artifact="$(/usr/bin/mktemp "$REPORTS_DIR/cleanup-result-recovery.XXXXXX")" || { retain_result_temp_fallback recovery_mktemp_failed; return 4; }
  if test_seam NBA_TEST_FAIL_RECOVERY_CHMOD || ! /bin/chmod 600 "$artifact"; then
    /bin/rm -f "$artifact" >/dev/null 2>&1 || :
    retain_result_temp_fallback recovery_chmod_failed
    return 4
  fi
  revalidate_result_temp
  validation_status="$?"
  if [ "$validation_status" -ne 0 ]; then /bin/rm -f "$artifact" >/dev/null 2>&1 || :; return "$validation_status"; fi
  result_parent_fields "$REPORTS_DIR"
  validation_status="$?"
  if [ "$validation_status" -ne 0 ]; then /bin/rm -f "$artifact" >/dev/null 2>&1 || :; return "$validation_status"; fi
  [ "$RESULT_CURRENT_PARENT_IDENTITY" = "$REPORTS_IDENTITY" ] || { /bin/rm -f "$artifact" >/dev/null 2>&1 || :; return 3; }
  if test_seam NBA_TEST_FAIL_RECOVERY_MV || ! /bin/mv -f "$RESULT_TEMP" "$artifact"; then
    /bin/rm -f "$artifact" >/dev/null 2>&1 || :
    retain_result_temp_fallback recovery_mv_failed
    return 4
  fi
  RESULT_TEMP=""
  journal_or_sidecar_recovery_reference result_recovery artifact_b64 "$artifact"
}

finalize_with_recovery_status() {
  local desired
  desired="$1"
  if preserve_result_recovery; then return "$desired"; fi
  return 4
}

replace_result_temp_for_test() {
  local protected_target target_parent target_canonical test_root_canonical held
  [ "$TEST_GATE" = true ] && [ "$RESULT_TEMP_TEST_REPLACED" = false ] && [ "${NBA_TEST_REPLACE_RESULT_TEMP_BEFORE_FINALIZE:-0}" = 1 ] || return 0
  protected_target="${NBA_TEST_RESULT_TEMP_PROTECTED_TARGET:-}"
  [ -f "$protected_target" ] && [ ! -L "$protected_target" ] || return 3
  target_parent="$(/usr/bin/dirname "$protected_target")" || return 3
  [ -d "$target_parent" ] && [ ! -L "$target_parent" ] || return 3
  target_canonical="$(cd "$target_parent" && pwd -P)/$(/usr/bin/basename "$protected_target")" || return 3
  test_root_canonical="$(cd "$NBA_TEST_ROOT" && pwd -P)" || return 3
  case "$target_canonical" in "$test_root_canonical"/*) :;; *) return 3;; esac
  held="$result_parent/.clean-result-held.$$"
  /bin/mv "$RESULT_TEMP" "$held" || return 4
  /bin/ln -s "$target_canonical" "$RESULT_TEMP" || { /bin/mv "$held" "$RESULT_TEMP" >/dev/null 2>&1 || :; return 4; }
  RESULT_TEMP_TEST_REPLACED=true
}

finalize_result() {
  local parent current_identity final_target
  replace_result_temp_for_test || return "$?"
  revalidate_result_temp || return "$?"
  parent="$(cd "$(/usr/bin/dirname "$RESULT_PATH")" && pwd -P)" || { finalize_with_recovery_status 3; return "$?"; }
  result_parent_fields "$parent" || { finalize_with_recovery_status 3; return "$?"; }
  current_identity="$RESULT_CURRENT_PARENT_IDENTITY"
  test_seam NBA_TEST_FORCE_RESULT_PARENT_MISMATCH && current_identity=forced-mismatch
  if [ "$current_identity" != "$RESULT_PARENT_IDENTITY" ] || [ -L "$parent" ]; then
    finalize_with_recovery_status 3
    return "$?"
  fi
  if [ "$FORCE_RESULT_RECOVERY" = true ] || test_seam NBA_TEST_FAIL_FINALIZE; then
    finalize_with_recovery_status 4
    return "$?"
  fi
  if [ -L "$RESULT_PATH" ]; then
    finalize_with_recovery_status 3
    return "$?"
  fi
  final_target="$RESULT_PATH"
  test_seam NBA_TEST_ACTUAL_RENAME_FAIL && final_target="$RESULT_PATH/blocked"
  revalidate_result_temp || return "$?"
  if ! /bin/mv -f "$RESULT_TEMP" "$final_target" 2>/dev/null; then
    finalize_with_recovery_status 4
    return "$?"
  fi
  RESULT_TEMP=""
}

if [ "$(policy_get TRASH_AUTO_CLEAN)" != "true" ]; then
  append_record trash skipped 0 disabled_by_policy || exit 4
  finalize_result || exit "$?"
  exit 0
fi

trash="$HOME/.Trash"
if [ ! -d "$trash" ]; then
  append_record trash skipped 0 trash_not_available || exit 4
  finalize_result || exit "$?"
  exit 0
fi
[ ! -L "$trash" ] || exit 3
trash="$(cd "$trash" && pwd -P)" || exit 3
node_stat "$trash" || exit 4
trash_dev="$NODE_DEV"
retention="$(policy_get TRASH_RETENTION_DAYS)"
retention_seconds=$((retention * 86400))

TOP_MANIFEST="$(secure_temp_file "$APP_ROOT" '.trash-manifest.XXXXXX')" || exit 4
if ! /usr/bin/find -x "$trash" -mindepth 1 -maxdepth 1 -print0 > "$TOP_MANIFEST" 2>/dev/null; then
  record_path failed 0 traversal_failed "$trash" 4
else
  while IFS= read -r -d '' path; do
    if [ "$path" = "$trash/.nba-cleanup-quarantine" ]; then
      append_record trash skipped 0 recovery_quarantine || raise_status 4
      continue
    fi
    if [ -L "$path" ]; then
      record_path skipped 0 symlink "$path" 0
      continue
    fi
    if ! node_stat "$path"; then
      record_path failed 0 stat_failed "$path" 4
      continue
    fi
    source_dev="$NODE_DEV"; source_identity="$NODE_IDENTITY"
    if [ "$source_dev" != "$trash_dev" ]; then
      record_path safety_rejected 0 cross_device "$path" 3
      continue
    fi
    scan_tree "$path" "$source_dev"
    scan_rc="$?"
    if [ "$scan_rc" -ne 0 ]; then
      if [ "$scan_rc" -eq 3 ]; then record_path safety_rejected 0 "$SCAN_REASON" "$path" 3; else record_path failed 0 "$SCAN_REASON" "$path" 4; fi
      continue
    fi
    reviewed_newest="$SCAN_NEWEST"; reviewed_bytes="$SCAN_BYTES"
    [ "$now" -gt "$reviewed_newest" ] || continue
    [ $((now - reviewed_newest)) -gt "$retention_seconds" ] || continue
    if ! make_detail "" "$path"; then
      append_record trash failed 0 hash_failed || raise_status 4
      raise_status 4
      continue
    fi
    candidate_digest="$DETAIL"
    if [ "$dry_run" = true ]; then
      record_digest would_delete "$reviewed_bytes" "" "$candidate_digest" 0
      continue
    fi
    quarantine_delete "$path" "$source_identity" "$reviewed_newest" "$reviewed_bytes" "$source_dev" "$candidate_digest"
    delete_rc="$?"
    case "$delete_rc" in
      0) record_digest deleted "$reviewed_bytes" "" "$candidate_digest" 0;;
      3) record_digest safety_rejected 0 "$DELETE_REASON" "$candidate_digest" 3;;
      4)
        if [ "$DELETE_COMPLETED" = true ]; then
          record_digest deleted "$reviewed_bytes" "" "$candidate_digest" 0
          record_digest failed 0 "$DELETE_REASON" "$candidate_digest" 4
        elif [ "$DELETE_REASON" = remove_failed ] && { [ "$DELETE_IMPACT" = unknown ] || [ "$DELETE_IMPACT" -gt 0 ]; }; then
          record_digest partial_failure "$DELETE_IMPACT" remove_failed "$candidate_digest" 4
        else
          record_digest failed 0 "$DELETE_REASON" "$candidate_digest" 4
        fi
        ;;
    esac
  done < "$TOP_MANIFEST"
fi
if ! /bin/rm -f "$TOP_MANIFEST"; then record_path failed 0 cleanup_failed "$trash" 4; fi
TOP_MANIFEST=""

finalize_result
finalize_rc="$?"
[ "$finalize_rc" -eq 0 ] || exit "$finalize_rc"
exit "$FINAL_STATUS"
