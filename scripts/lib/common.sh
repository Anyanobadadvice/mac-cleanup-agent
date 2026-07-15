set -u

init_paths() {
  APP_ROOT="${NBA_CLEANUP_ROOT:-$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent}"
  CONFIG_DIR="$APP_ROOT/config"
  MEMORY_DIR="$APP_ROOT/memory"
  REPORTS_DIR="$APP_ROOT/reports"
  LOGS_DIR="$APP_ROOT/logs"
  POLICY_FILE="$CONFIG_DIR/cleanup-policy.conf"
  HISTORY_FILE="$MEMORY_DIR/cleanup-history.md"
  PENDING_FILE="$MEMORY_DIR/pending-review.tsv"
  mkdir -p "$CONFIG_DIR" "$MEMORY_DIR" "$REPORTS_DIR" "$LOGS_DIR"
}

canonical_path() {
  local parent base
  parent="$(dirname "$1")" || return 1
  base="$(basename "$1")" || return 1
  [ -d "$parent" ] || return 1
  printf '%s/%s\n' "$(cd "$parent" && pwd -P)" "$base"
}

sha256_text() { printf '%s' "$1" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}'; }

remove_quarantined_item() {
  local quarantine qdir item expected_dev expected_ino canonical first
  quarantine="$1"
  qdir="$2"
  item="$3"
  expected_dev="$4"
  expected_ino="$5"
  [ ! -L "$item" ] || return 3
  canonical="$(canonical_path "$item")" || return 3
  case "$canonical" in "$quarantine"/*) :;; *) return 3;; esac
  [ "$canonical" != "$quarantine" ] || return 3
  [ "$canonical" = "$qdir/item" ] || return 3
  if [ "${TEST_GATE:-false}" = true ] && [ "${NBA_TEST_FAIL_REMOVE_PARTIAL:-}" = "1" ]; then
    first="$(/usr/bin/find -x "$item" -type f -print -quit 2>/dev/null)" || return 1
    [ -n "$first" ] && /bin/rm -f "$first"
    return 1
  fi
  if [ "${TEST_GATE:-false}" = true ] && { [ "${NBA_TEST_FAIL_FINAL_BOUNDARY:-}" = "1" ] || [ "${NBA_TEST_REPLACE_QUARANTINE_PARENT:-}" = "1" ]; }; then return 3; fi
  (
    cd "$qdir" || exit 3
    [ "$(pwd -P)" = "$qdir" ] || exit 3
    fields="$(/usr/bin/stat -f '%d:%i:%Lp' . 2>/dev/null)" || exit 3
    [ "$fields" = "$expected_dev:$expected_ino:700" ] || exit 3
    [ ! -L ./item ] || exit 3
    /bin/rm -rf ./item
  )
}

append_history() {
  printf -- '- %s | %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" "$1" >> "$HISTORY_FILE"
}
