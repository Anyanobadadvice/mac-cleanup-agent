#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$ROOT/scripts/lib/common.sh"
. "$ROOT/scripts/lib/policy.sh"
. "$ROOT/scripts/lib/candidates.sh"
[ "$#" -eq 2 ] && [ "$1" = "--output" ] && [ -n "$2" ] || exit 2
output="$2"
init_paths
load_policy "$POLICY_FILE" && validate_policy || exit 2

canonical_directory() {
  [ -d "$1" ] && [ ! -L "$1" ] || return 1
  (cd "$1" && pwd -P)
}

allowed_output_root=""
validate_output() {
  local canonical_output root canonical_root
  [ ! -L "$output" ] || return 3
  [ ! -e "$output" ] || [ -f "$output" ] || return 3
  canonical_output="$(canonical_path "$output")" || return 3
  for root in "$MEMORY_DIR" "$REPORTS_DIR"; do
    canonical_root="$(canonical_directory "$root")" || continue
    case "$canonical_output" in
      "$canonical_root/"*) allowed_output_root="$canonical_root"; output="$canonical_output"; return 0;;
    esac
  done
  return 3
}

validate_output
validation_status="$?"
[ "$validation_status" -eq 0 ] || exit "$validation_status"

output_parent="$(dirname "$output")"
create_temp_file() {
  local created canonical_created
  created="$(mktemp "$output_parent/.nba-cleanup-scan.XXXXXX")" || return 4
  [ -f "$created" ] && [ ! -L "$created" ] || return 3
  canonical_created="$(canonical_path "$created")" || { rm -f -- "$created" || return 4; return 3; }
  case "$canonical_created" in
    "$allowed_output_root/"*) :;;
    *) rm -f -- "$created" || return 4; return 3;;
  esac
  case "$canonical_created" in
    "$output_parent/.nba-cleanup-scan."??????) printf '%s\n' "$canonical_created";;
    *) rm -f -- "$created" || return 4; return 3;;
  esac
}

temp_is_safe() {
  local canonical_temp
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  canonical_temp="$(canonical_path "$1")" || return 1
  [ "$canonical_temp" = "$1" ] || return 1
  case "$canonical_temp" in "$allowed_output_root/"*) return 0;; *) return 1;; esac
}

tmp=""
limited=""
entries=""
nested_entries=""
cleanup_temps() {
  [ -z "$tmp" ] || rm -f -- "$tmp"
  [ -z "$limited" ] || rm -f -- "$limited"
  [ -z "$entries" ] || rm -f -- "$entries"
  [ -z "$nested_entries" ] || rm -f -- "$nested_entries"
}
trap cleanup_temps EXIT
trap 'exit 4' HUP INT TERM

tmp="$(create_temp_file)"
temp_status="$?"
[ "$temp_status" -eq 0 ] || exit "$temp_status"
limited="$(create_temp_file)"
temp_status="$?"
[ "$temp_status" -eq 0 ] || exit "$temp_status"

now="${NBA_NOW_EPOCH:-$(date +%s)}"
min_bytes="${DOWNLOADS_MIN_BYTES_OVERRIDE:-$(policy_get DOWNLOADS_MIN_BYTES)}"
max="$(policy_get MAX_CANDIDATES)"

allocate_entries_temp() {
  local entry_status
  entries="$(create_temp_file)"
  entry_status="$?"
  [ "$entry_status" -eq 0 ] || return "$entry_status"
}

release_entries_temp() {
  rm -f -- "$entries" || return 4
  entries=""
}

allocate_nested_temp() {
  local nested_status
  nested_entries="$(create_temp_file)"
  nested_status="$?"
  [ "$nested_status" -eq 0 ] || return "$nested_status"
}

release_nested_temp() {
  rm -f -- "$nested_entries" || return 4
  nested_entries=""
}

scan_downloads() {
  local path size mtime age_days category consequence confidence scan_failed
  [ -e "$HOME/Downloads" ] || return 0
  [ -d "$HOME/Downloads" ] && [ ! -L "$HOME/Downloads" ] || return 4
  allocate_entries_temp || return "$?"
  [ "${NBA_SCAN_TEST_FAIL_DOWNLOADS_FIND:-0}" != "1" ] || return 4
  find -x "$HOME/Downloads" -mindepth 1 -maxdepth 1 -type f -print0 > "$entries" 2>/dev/null || return 4
  scan_failed=0
  while IFS= read -r -d '' path; do
    if [ "${NBA_SCAN_TEST_FAIL_STAT:-0}" = "1" ]; then scan_failed=1; break; fi
    size="$(stat -f '%z' "$path" 2>/dev/null)" || { scan_failed=1; break; }
    mtime="$(stat -f '%m' "$path" 2>/dev/null)" || { scan_failed=1; break; }
    age_days=$(( (now - mtime) / 86400 ))
    category=""
    consequence="File will be permanently removed from Downloads"
    confidence="medium"
    case "${path##*.}" in dmg|pkg) [ "$age_days" -ge "$(policy_get INSTALLER_MIN_AGE_DAYS)" ] && category="installer" && confidence="high";; esac
    [ -n "$category" ] || { [ "$size" -ge "$min_bytes" ] && [ "$age_days" -ge "$(policy_get DOWNLOADS_MIN_AGE_DAYS)" ] && category="large_download"; }
    [ -n "$category" ] || continue
    [ -f "$path" ] && [ ! -L "$path" ] || { scan_failed=1; break; }
    write_candidate "$category" "$path" "$size" "$mtime" "$consequence" "$confidence"
  done < "$entries"
  release_entries_temp || return 4
  [ "$scan_failed" -eq 0 ] || return 4
}

directory_is_safe() {
  local marker marker_status
  [ ! -L "$1" ] || return 1
  [ -d "$1" ] || return 4
  [ "${NBA_SCAN_TEST_FAIL_NESTED_FIND:-0}" != "1" ] || return 4
  marker="$(find -x "$1" -mindepth 1 \( \
    -type l -o -name '.git' -o -name '.env' -o -name '.ssh' -o -name '.aws' -o -name '.gnupg' -o \
    -name '.profile' -o -name '.bash_profile' -o -name '.zprofile' -o \
    -iname '*credential*' -o -iname '*.keychain' -o -iname '*.keychain-db' -o -iname '*.pem' -o -iname '*.key' -o \
    -iname '*.p12' -o -iname '*.pfx' -o -iname '*.mobileprovision' -o -iname '*.provisionprofile' -o \
    -name 'id_rsa' -o -name 'id_ed25519' \
  \) -print -quit 2>/dev/null)"
  marker_status="$?"
  [ "$marker_status" -eq 0 ] || return 4
  [ -z "$marker" ]
}

directory_mtime_value=""
calculate_directory_mtime() {
  local path="$1" nested_path item_mtime latest scan_failed
  allocate_nested_temp || return "$?"
  find -x "$path" -print0 > "$nested_entries" 2>/dev/null || return 4
  latest=""
  scan_failed=0
  while IFS= read -r -d '' nested_path; do
    item_mtime="$(stat -f '%m' "$nested_path" 2>/dev/null)" || { scan_failed=1; break; }
    case "$item_mtime" in ''|*[!0-9]*) scan_failed=1; break;; esac
    [ -n "$latest" ] && [ "$item_mtime" -le "$latest" ] || latest="$item_mtime"
  done < "$nested_entries"
  release_nested_temp || return 4
  [ "$scan_failed" -eq 0 ] && [ -n "$latest" ] || return 4
  directory_mtime_value="$latest"
}

scan_directories() {
  local root category min_size min_age consequence confidence path safety_status du_result blocks size mtime age_days scan_failed
  root="$1"; category="$2"; min_size="$3"; min_age="$4"; consequence="$5"; confidence="$6"
  [ -e "$root" ] || return 0
  [ -d "$root" ] && [ ! -L "$root" ] || return 4
  allocate_entries_temp || return "$?"
  [ "${NBA_SCAN_TEST_FAIL_DIRECTORY_FIND:-0}" != "1" ] || return 4
  find -x "$root" -mindepth 1 -maxdepth 1 -type d -print0 > "$entries" 2>/dev/null || return 4
  scan_failed=0
  while IFS= read -r -d '' path; do
    directory_is_safe "$path"
    safety_status="$?"
    case "$safety_status" in 0) :;; 1) continue;; *) scan_failed=1; break;; esac
    if [ "${NBA_SCAN_TEST_FAIL_DU:-0}" = "1" ]; then scan_failed=1; break; fi
    du_result="$(du -skx "$path" 2>/dev/null)" || { scan_failed=1; break; }
    blocks="${du_result%%[[:space:]]*}"
    case "$blocks" in ''|*[!0-9]*) scan_failed=1; break;; esac
    size=$((blocks * 1024))
    calculate_directory_mtime "$path" || { scan_failed=1; break; }
    mtime="$directory_mtime_value"
    case "$size:$mtime" in *[!0-9:]*) scan_failed=1; break;; esac
    age_days=$(( (now - mtime) / 86400 ))
    [ "$size" -ge "$min_size" ] && [ "$age_days" -ge "$min_age" ] || continue
    [ -d "$path" ] && [ ! -L "$path" ] || { scan_failed=1; break; }
    write_candidate "$category" "$path" "$size" "$mtime" "$consequence" "$confidence"
  done < "$entries"
  release_entries_temp || return 4
  [ "$scan_failed" -eq 0 ] || return 4
}

cache_min="${CACHE_MIN_BYTES_OVERRIDE:-$(policy_get CACHE_MIN_BYTES)}"
if ! {
  scan_downloads &&
  scan_directories "$HOME/Library/Caches" app_cache "$cache_min" 1 "App will recreate this cache; its next launch may be slower" medium &&
  scan_directories "$HOME/Library/Application Support/MobileSync/Backup" device_backup 1 "$(policy_get DEVICE_BACKUP_MIN_AGE_DAYS)" "This local device backup will no longer be available for restore" high
} > "$tmp"; then
  exit 4
fi

temp_is_safe "$tmp" && temp_is_safe "$limited" || exit 3
head -n "$max" "$tmp" > "$limited" || exit 4
[ "${NBA_SCAN_TEST_FINALIZE_FAIL:-0}" = "1" ] && exit 4
temp_is_safe "$limited" || exit 3
mv -f -- "$limited" "$output" || exit 4
limited=""
exit 0
