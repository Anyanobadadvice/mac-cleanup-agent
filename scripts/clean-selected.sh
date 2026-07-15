#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$ROOT/scripts/lib/common.sh"
. "$ROOT/scripts/lib/candidates.sh"
TEST_BUILD=false
TEST_GATE=false

selected_test_seam() {
  [ "$TEST_GATE" = true ] && [ "${!1:-}" = 1 ]
}

review=""
ids=""
mode=""
confirmation_token=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --review) [ "$#" -ge 2 ] || exit 2; review="$2"; shift 2;;
    --ids) [ "$#" -ge 2 ] || exit 2; ids="$2"; shift 2;;
    --preview) [ -z "$mode" ] || exit 2; mode=preview; shift;;
    --execute) [ -z "$mode" ] || exit 2; mode=execute; shift;;
    --confirmation-token) [ "$#" -ge 2 ] || exit 2; confirmation_token="$2"; shift 2;;
    *) exit 2;;
  esac
done
[ -n "$review" ] && [ -n "$ids" ] || exit 2
case "$mode" in
  preview) [ -z "$confirmation_token" ] || exit 2;;
  execute) case "$confirmation_token" in ''|*[!0-9a-f]*) exit 2;; esac; [ "${#confirmation_token}" -eq 64 ] || exit 2;;
  *) exit 2;;
esac

validate_test_home() {
  local test_root test_name home_physical app_physical expected_app tmp_physical
  [ "${NBA_TEST_MODE:-}" = 1 ] || return 3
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
    validate_test_home || return 3
    TEST_GATE=true
    return 0
  fi
  [ -z "${NBA_TEST_MODE:-}${NBA_TEST_ROOT:-}${NBA_REVIEW_ROOT:-}" ] || return 3
  account_user="$(/usr/bin/id -un)" || return 3
  account_home="$(/usr/bin/dscl . -read "/Users/$account_user" NFSHomeDirectory 2>/dev/null | /usr/bin/awk -F ': ' '$1 == "NFSHomeDirectory" { print $2; exit }')"
  [ -n "$account_home" ] && [ -d "$account_home" ] || return 3
  home_physical="$(cd "$HOME" && pwd -P)" || return 3
  account_physical="$(cd "$account_home" && pwd -P)" || return 3
  [ "$home_physical" = "$account_physical" ] || return 3
}

validate_account_home || exit 3
SELECTED_TEST_GATE="$TEST_GATE"
expected_app="$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent"
[ "${NBA_CLEANUP_ROOT:-$expected_app}" = "$expected_app" ] || exit 3
[ ! -L "$expected_app" ] || exit 3
for runtime_child in config memory reports logs; do
  [ ! -L "$expected_app/$runtime_child" ] || exit 3
done
init_paths
APP_ROOT="$(cd "$APP_ROOT" && pwd -P)" || exit 3
MEMORY_DIR="$APP_ROOT/memory"
PENDING_FILE="$MEMORY_DIR/pending-review.tsv"
[ -d "$MEMORY_DIR" ] && [ ! -L "$MEMORY_DIR" ] || exit 3

review_path=""
review_identity=""
review_sha=""
secure_mode() {
  case "$1" in ''|*[!0-7]*) return 1;; esac
  [ $((0$1 & 022)) -eq 0 ]
}

validate_review_path() {
  local path parent base canonical pending test_root tmp_root uid parent_fields parent_dev parent_ino parent_uid parent_mode parent_type extra file_fields file_dev file_ino file_uid file_mode file_type file_mtime file_size
  path="$1"
  [ -f "$path" ] && [ ! -L "$path" ] || return 3
  parent="$(/usr/bin/dirname "$path")" || return 3
  base="$(/usr/bin/basename "$path")" || return 3
  [ -d "$parent" ] && [ ! -L "$parent" ] || return 3
  canonical="$(cd "$parent" && pwd -P)/$base" || return 3
  [ "$canonical" = "$(canonical_path "$path")" ] || return 3
  pending="$(canonical_path "$PENDING_FILE")" || return 3
  if [ "$canonical" != "$pending" ]; then
    [ "$TEST_GATE" = true ] && [ -n "${NBA_REVIEW_ROOT:-}" ] || return 3
    [ -d "$NBA_REVIEW_ROOT" ] && [ ! -L "$NBA_REVIEW_ROOT" ] || return 3
    test_root="$(cd "$NBA_REVIEW_ROOT" && pwd -P)" || return 3
    tmp_root="$(cd "${TMPDIR:-/tmp}" && pwd -P)" || return 3
    case "$test_root" in "$tmp_root"/*) :;; *) return 3;; esac
    case "$canonical" in "$test_root/"*) :;; *) return 3;; esac
  fi
  uid="$(/usr/bin/id -u)" || return 3
  parent_fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT' "$parent" 2>/dev/null)" || return 3
  IFS=$'\t' read -r parent_dev parent_ino parent_uid parent_mode parent_type extra <<EOF
$parent_fields
EOF
  [ -z "${extra:-}" ] && [ "$parent_type" = Directory ] && [ "$parent_uid" = "$uid" ] && secure_mode "$parent_mode" || return 3
  file_fields="$(/usr/bin/stat -f $'%d\t%i\t%u\t%Lp\t%HT\t%m\t%z' "$canonical" 2>/dev/null)" || return 3
  IFS=$'\t' read -r file_dev file_ino file_uid file_mode file_type file_mtime file_size extra <<EOF
$file_fields
EOF
  selected_test_seam NBA_TEST_FORCE_REVIEW_OWNER_MISMATCH && file_uid=$((uid + 1))
  [ -z "${extra:-}" ] && [ "$file_type" = 'Regular File' ] && [ "$file_uid" = "$uid" ] && secure_mode "$file_mode" || return 3
  case "$file_dev:$file_ino:$file_mtime:$file_size" in *[!0-9:]*) return 3;; esac
  review_path="$canonical"
  review_identity="$file_dev:$file_ino:$file_uid:$file_mode:$file_type:$file_mtime:$file_size:$parent_dev:$parent_ino:$parent_uid:$parent_mode:$parent_type"
  review_sha="$(/usr/bin/shasum -a 256 "$review_path" 2>/dev/null | /usr/bin/awk '{print $1}')" || return 4
  case "$review_sha" in *[!0-9a-f]*|'') return 4;; esac
  [ "${#review_sha}" -eq 64 ] || return 4
}
validate_review_path "$review" || exit "$?"

selected_ids="|"
selected_count=0
remaining="$ids"
while :; do
  case "$remaining" in
    *,*) id="${remaining%%,*}"; remaining="${remaining#*,}";;
    *) id="$remaining"; remaining="";;
  esac
  case "$id" in C??????????) :;; *) exit 2;; esac
  case "$id" in *[!A-F0-9]*) exit 2;; esac
  case "$selected_ids" in *"|$id|"*) exit 2;; esac
  selected_ids="$selected_ids$id|"
  selected_count=$((selected_count + 1))
  [ "$selected_count" -le 20 ] || exit 2
  [ -n "$remaining" ] || break
done

selected_file="$(/usr/bin/mktemp "$MEMORY_DIR/.selected-review.XXXXXX")" || exit 4
manifest_file="$(/usr/bin/mktemp "$MEMORY_DIR/.selected-manifest.XXXXXX")" || { /bin/rm -f "$selected_file"; exit 4; }
cleanup_temps() { /bin/rm -f "$selected_file" "$manifest_file" >/dev/null 2>&1 || :; }
trap cleanup_temps EXIT
trap 'exit 4' HUP INT TERM
/bin/chmod 600 "$selected_file" "$manifest_file" || exit 4

seen_review_ids="|"
found_count=0
parse_status=0
while IFS=$'\t' read -r record_id category size mtime digest encoded consequence confidence extra; do
  [ -z "${extra:-}" ] && [ -n "$record_id" ] && [ -n "$category" ] && [ -n "$size" ] && \
    [ -n "$mtime" ] && [ -n "$digest" ] && [ -n "$encoded" ] && [ -n "$consequence" ] && [ -n "$confidence" ] || { parse_status=2; break; }
  case "$record_id" in C??????????) :;; *) parse_status=2; break;; esac
  case "$record_id" in *[!A-F0-9]*) parse_status=2; break;; esac
  case "$seen_review_ids" in *"|$record_id|"*) parse_status=2; break;; esac
  seen_review_ids="$seen_review_ids$record_id|"
  case "$category" in installer|large_download|app_cache|device_backup) :;; *) parse_status=2; break;; esac
  case "$size:$mtime" in *[!0-9:]*) parse_status=2; break;; esac
  case "$digest" in *[!0-9a-f]*|'') parse_status=2; break;; esac
  [ "${#digest}" -eq 64 ] || { parse_status=2; break; }
  [ "$(candidate_id "$category" "$digest" "$mtime")" = "$record_id" ] || { parse_status=2; break; }
  path="$(decode_path "$encoded" 2>/dev/null)" || { parse_status=2; break; }
  [ -n "$path" ] && [ "$(encode_path "$path")" = "$encoded" ] || { parse_status=2; break; }
  case "$selected_ids" in
    *"|$record_id|"*)
      canonical="$(canonical_path "$path")" || { parse_status=3; break; }
      [ "$canonical" = "$path" ] && [ ! -L "$path" ] || { parse_status=3; break; }
      allowed_canonical_candidate_path "$category" "$canonical" || { parse_status=3; break; }
      [ "$(sha256_text "$canonical")" = "$digest" ] || { parse_status=3; break; }
      case "$category" in installer|large_download) [ -f "$canonical" ] || { parse_status=3; break; };; *) [ -d "$canonical" ] || { parse_status=3; break; };; esac
      candidate_metadata "$canonical"; metadata_status="$?"
      [ "$metadata_status" -eq 0 ] || { parse_status="$metadata_status"; break; }
      [ "$CANDIDATE_SIZE" = "$size" ] && [ "$CANDIDATE_MTIME" = "$mtime" ] || { parse_status=3; break; }
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$record_id" "$category" "$size" "$mtime" "$digest" "$encoded" "$consequence" "$confidence" >> "$selected_file" || { parse_status=4; break; }
      printf '%s|%s|%s|%s|%s\n' "$record_id" "$category" "$digest" "$size" "$mtime" >> "$manifest_file" || { parse_status=4; break; }
      found_count=$((found_count + 1))
      ;;
  esac
done < "$review_path"
[ "$parse_status" -eq 0 ] || exit "$parse_status"
[ "$found_count" -eq "$selected_count" ] || exit 2
validated_identity="$review_identity"
validated_sha="$review_sha"
validate_review_path "$review_path" || exit "$?"
[ "$review_identity" = "$validated_identity" ] && [ "$review_sha" = "$validated_sha" ] || exit 3

sorted_manifest="$(LC_ALL=C /usr/bin/sort "$manifest_file")" || exit 4
review_identity_sha="$(sha256_text "$review_identity")" || exit 4
token="$(sha256_text "${sorted_manifest}${review_sha}${review_identity}")" || exit 4
if [ "$mode" = preview ]; then
  LC_ALL=C /usr/bin/sort "$selected_file" | while IFS=$'\t' read -r record_id category size mtime digest encoded consequence confidence; do
    printf 'ACTION=DELETE ID=%s CATEGORY=%s PATH_B64=%s PATH_SHA256=%s SIZE_BYTES=%s MTIME_EPOCH=%s CONSEQUENCE_B64=%s\n' \
      "$record_id" "$category" "$encoded" "$digest" "$size" "$mtime" "$(encode_path "$consequence")"
  done
  printf 'REVIEW_SHA256=%s\nREVIEW_IDENTITY_SHA256=%s\nCONFIRMATION_TOKEN=%s\n' "$review_sha" "$review_identity_sha" "$token"
  exit 0
fi
[ "$confirmation_token" = "$token" ] || exit 3

removed=0
while IFS=$'\t' read -r record_id category size mtime digest encoded consequence confidence; do
  path="$(decode_path "$encoded" 2>/dev/null)" || { [ "$removed" -eq 0 ] && exit 3 || exit 4; }
  safe_remove_file "$category" "$path" "$digest" "$size" "$mtime"
  remove_status="$?"
  if [ "$remove_status" -ne 0 ]; then
    [ "$removed" -eq 0 ] && exit "$remove_status"
    exit 4
  fi
  removed=$((removed + 1))
done < "$selected_file"
exit 0
