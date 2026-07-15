#!/bin/bash
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$ROOT/tests/test-helper.sh"
PRODUCTION_SCRIPT="$ROOT/scripts/clean-selected.sh"
TEST_SCRIPT="$ROOT/scripts/.clean-selected-test.$$"
cleanup_test() {
  rm -f "$TEST_SCRIPT"
  teardown_test_home
}
trap cleanup_test EXIT
setup_test_home
/usr/bin/sed 's/^TEST_BUILD=false$/TEST_BUILD=true/' "$PRODUCTION_SCRIPT" > "$TEST_SCRIPT"
chmod +x "$TEST_SCRIPT"
CLEAN_SCRIPT="$TEST_SCRIPT"
export NBA_TEST_MODE=1
export NBA_TEST_ROOT="$TEST_ROOT"

mkdir -p "$HOME/Downloads" "$HOME/Documents" \
  "$HOME/Library/Caches/Example App" \
  "$HOME/Library/Application Support/MobileSync/Backup/old-device" \
  "$NBA_CLEANUP_ROOT/config" "$NBA_CLEANUP_ROOT/memory" "$NBA_CLEANUP_ROOT/reports"
cp "$ROOT/config/cleanup-policy.conf.example" "$NBA_CLEANUP_ROOT/config/cleanup-policy.conf"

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

make_download() {
  local path="$1"
  dd if=/dev/zero of="$path" bs=1024 count=2 2>/dev/null
  touch -t 202001010101 "$path"
}

scan_review() {
  local output="$1"
  env NBA_NOW_EPOCH=1893456000 DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 \
    bash "$ROOT/scripts/scan.sh" --output "$output"
}

selected_id() { awk -F '\t' -v category="$2" '$2 == category { print $1; exit }' "$1"; }
selected_path() {
  awk -F '\t' -v id="$2" '$1 == id { print $6; exit }' "$1" | base64 -D
}
token_from() { awk -F= '/^CONFIRMATION_TOKEN=/{print $2}' "$1"; }

write_directory_review() {
  local category path output canonical size mtime digest record_id encoded
  category="$1"; path="$2"; output="$3"
  canonical="$(cd "$(dirname "$path")" && pwd -P)/$(basename "$path")"
  size=$(( $(du -skx "$canonical" | awk '{print $1}') * 1024 ))
  mtime="$(find -x "$canonical" -exec stat -f '%m' {} \; | sort -n | tail -1)"
  digest="$(printf '%s' "$canonical" | shasum -a 256 | awk '{print $1}')"
  record_id="C$(printf '%s' "$category|$digest|$mtime" | shasum -a 256 | awk '{print toupper(substr($1,1,10))}')"
  encoded="$(printf '%s' "$canonical" | base64 | tr -d '\n')"
  printf '%s\t%s\t%s\t%s\t%s\t%s\tprotected-target\thigh\n' "$record_id" "$category" "$size" "$mtime" "$digest" "$encoded" > "$output"
  chmod 600 "$output"
  printf '%s\n' "$record_id"
}

review="$NBA_CLEANUP_ROOT/memory/pending-review.tsv"
make_download "$HOME/Downloads/old installer.dmg"
printf cache > "$HOME/Library/Caches/Example App/cache.bin"
touch -t 202001010101 "$HOME/Library/Caches/Example App/cache.bin"
printf backup > "$HOME/Library/Application Support/MobileSync/Backup/old-device/data"
touch -t 202001010101 "$HOME/Library/Application Support/MobileSync/Backup/old-device/data"
scan_review "$review"

id="$(selected_id "$review" installer)"
candidate="$(selected_path "$review" "$id")"
preview_file="$TEST_ROOT/preview.txt"

arbitrary_review="$NBA_CLEANUP_ROOT/memory/arbitrary.tsv"
cp "$review" "$arbitrary_review"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$arbitrary_review" --ids "$id" --preview
printf stale >> "$arbitrary_review"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$arbitrary_review" --ids "$id" --preview

# Production cannot enable test review roots or failure seams from environment.
expect_status 3 env NBA_TEST_MODE=1 NBA_TEST_ROOT="$TEST_ROOT" NBA_REVIEW_ROOT="$NBA_CLEANUP_ROOT/memory" \
  bash "$PRODUCTION_SCRIPT" --review "$review" --ids "$id" --preview

chmod 666 "$review"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$id" --preview
chmod 600 "$review"
review_parent="$NBA_CLEANUP_ROOT/memory"
chmod 777 "$review_parent"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$id" --preview
chmod 700 "$review_parent"
expect_status 3 env NBA_TEST_FORCE_REVIEW_OWNER_MISMATCH=1 bash "$CLEAN_SCRIPT" --review "$review" --ids "$id" --preview

bash "$CLEAN_SCRIPT" --review "$review" --ids "$id" --preview > "$preview_file"
assert_file_contains "$preview_file" "ACTION=DELETE ID=$id CATEGORY=installer"
assert_file_contains "$preview_file" 'PATH_SHA256='
token="$(token_from "$preview_file")"
case "$token" in ''|*[!0-9a-f]*) fail "invalid confirmation token";; esac
assert_eq 64 "${#token}"
assert_path_exists "$candidate"

# Replacing pending-review.tsv with identical bytes changes identity and invalidates the old token.
cp "$review" "$TEST_ROOT/same-review.tsv"
mv "$TEST_ROOT/same-review.tsv" "$review"
chmod 600 "$review"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$id" --execute --confirmation-token "$token"
assert_path_exists "$candidate"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$id" --preview > "$preview_file"
token="$(token_from "$preview_file")"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$id" --execute --confirmation-token "$token"
assert_path_missing "$candidate"

# App-cache directories use the same reviewed flow, with a bounded directory deletion.
cache_id="$(selected_id "$review" app_cache)"
cache_path="$(selected_path "$review" "$cache_id")"
cache_preview="$TEST_ROOT/cache-preview.txt"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$cache_id" --preview > "$cache_preview"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$cache_id" --execute --confirmation-token "$(token_from "$cache_preview")"
assert_path_missing "$cache_path"

# Changed metadata invalidates the preview and preserves the candidate.
make_download "$HOME/Downloads/stale installer.dmg"
scan_review "$review"
stale_id="$(selected_id "$review" installer)"
stale_path="$(selected_path "$review" "$stale_id")"
stale_preview="$TEST_ROOT/stale-preview.txt"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$stale_id" --preview > "$stale_preview"
printf changed >> "$stale_path"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$stale_id" --execute --confirmation-token "$(token_from "$stale_preview")"
assert_path_exists "$stale_path"

# The token is bound to the exact review-file bytes, not just selected metadata.
scan_review "$review"
review_id="$(selected_id "$review" installer)"
review_path="$(selected_path "$review" "$review_id")"
review_preview="$TEST_ROOT/review-preview.txt"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$review_id" --preview > "$review_preview"
awk -F '\t' -v OFS='\t' -v id="$review_id" '$1 == id { $7=$7 " updated" } { print }' "$review" > "$TEST_ROOT/review-updated.tsv"
mv "$TEST_ROOT/review-updated.tsv" "$review"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$review_id" --execute --confirmation-token "$(token_from "$review_preview")"
assert_path_exists "$review_path"

# A same-path symlink swap never deletes the symlink target.
make_download "$HOME/Downloads/symlink-swap.dmg"
scan_review "$review"
swap_id="$(selected_id "$review" installer)"
swap_path="$(selected_path "$review" "$swap_id")"
swap_preview="$TEST_ROOT/swap-preview.txt"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$swap_id" --preview > "$swap_preview"
swap_target="$HOME/Documents/swap-target.txt"
printf protected > "$swap_target"
rm -f "$swap_path"
ln -s "$swap_target" "$swap_path"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$swap_id" --execute --confirmation-token "$(token_from "$swap_preview")"
assert_eq protected "$(cat "$swap_target")"
[ -L "$swap_path" ] || fail "candidate symlink was removed"

# A nested symlink added to a reviewed directory invalidates the selection.
mkdir -p "$HOME/Library/Caches/Nested Swap"
printf cache > "$HOME/Library/Caches/Nested Swap/data"
touch -t 202001010101 "$HOME/Library/Caches/Nested Swap/data"
scan_review "$review"
nested_id="$(selected_id "$review" app_cache)"
nested_path="$(selected_path "$review" "$nested_id")"
nested_preview="$TEST_ROOT/nested-preview.txt"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$nested_id" --preview > "$nested_preview"
nested_target="$HOME/Documents/nested-target.txt"
printf nested-protected > "$nested_target"
ln -s "$nested_target" "$nested_path/external"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$nested_id" --execute --confirmation-token "$(token_from "$nested_preview")"
assert_path_exists "$nested_path"
assert_eq nested-protected "$(cat "$nested_target")"

# A symlinked MobileSync ancestor cannot redirect the device-backup allowlist.
mobile_redirect="$HOME/Documents/Redirected MobileSync"
mkdir -p "$mobile_redirect/Backup/protected-device"
printf mobile-protected > "$mobile_redirect/Backup/protected-device/data"
rm -rf "$HOME/Library/Application Support/MobileSync"
ln -s "$mobile_redirect" "$HOME/Library/Application Support/MobileSync"
mobile_id="$(write_directory_review device_backup "$mobile_redirect/Backup/protected-device" "$review")"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$mobile_id" --preview
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$mobile_id" --execute --confirmation-token "$(printf '%064d' 0)"
assert_eq mobile-protected "$(cat "$mobile_redirect/Backup/protected-device/data")"
rm "$HOME/Library/Application Support/MobileSync"
mkdir -p "$HOME/Library/Application Support/MobileSync/Backup"

# The literal removal boundary rejects a replaced quarantine item and restores the original.
rm -rf "$HOME/Downloads"
mkdir -p "$HOME/Downloads"
make_download "$HOME/Downloads/final-boundary.dmg"
scan_review "$review"
boundary_id="$(selected_id "$review" installer)"
boundary_path="$(selected_path "$review" "$boundary_id")"
boundary_preview="$TEST_ROOT/boundary-preview.txt"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$boundary_id" --preview > "$boundary_preview"
expect_status 3 env NBA_TEST_REPLACE_FINAL_BASENAME=final-boundary.dmg bash "$CLEAN_SCRIPT" --review "$review" --ids "$boundary_id" --execute --confirmation-token "$(token_from "$boundary_preview")"
assert_path_exists "$boundary_path"

# A partial directory removal is normalized to 4 and restores the safe remainder.
rm -rf "$HOME/Library/Caches"
mkdir -p "$HOME/Library/Caches/Partial Cache"
printf first > "$HOME/Library/Caches/Partial Cache/a"
printf second > "$HOME/Library/Caches/Partial Cache/b"
touch -t 202001010101 "$HOME/Library/Caches/Partial Cache/a" "$HOME/Library/Caches/Partial Cache/b"
scan_review "$review"
partial_id="$(selected_id "$review" app_cache)"
partial_path="$(selected_path "$review" "$partial_id")"
partial_preview="$TEST_ROOT/partial-preview.txt"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$partial_id" --preview > "$partial_preview"
expect_status 4 env NBA_TEST_FAIL_REMOVE_PARTIAL_BASENAME='Partial Cache' bash "$CLEAN_SCRIPT" --review "$review" --ids "$partial_id" --execute --confirmation-token "$(token_from "$partial_preview")"
assert_path_exists "$partial_path"
assert_path_exists "$partial_path/b"

# Failure on a later selected item reports partial operational status 4.
rm -rf "$HOME/Downloads"
mkdir -p "$HOME/Downloads"
make_download "$HOME/Downloads/first.dmg"
make_download "$HOME/Downloads/second.dmg"
scan_review "$review"
first_id="$(awk -F '\t' '$2 == "installer" { print $1; exit }' "$review")"
second_id="$(awk -F '\t' '$2 == "installer" { count++; if (count == 2) { print $1; exit } }' "$review")"
first_path="$(selected_path "$review" "$first_id")"
second_path="$(selected_path "$review" "$second_id")"
multi_preview="$TEST_ROOT/multi-preview.txt"
bash "$CLEAN_SCRIPT" --review "$review" --ids "$first_id,$second_id" --preview > "$multi_preview"
expect_status 4 env NBA_TEST_FAIL_REMOVE_BASENAME="$(basename "$second_path")" bash "$CLEAN_SCRIPT" --review "$review" --ids "$first_id,$second_id" --execute --confirmation-token "$(token_from "$multi_preview")"
assert_path_missing "$first_path"
assert_path_exists "$second_path"

# Unknown, empty, duplicate, and oversized ID selections are usage errors.
expect_status 2 bash "$CLEAN_SCRIPT" --review "$review" --ids C0000000000 --preview
expect_status 2 bash "$CLEAN_SCRIPT" --review "$review" --ids '' --preview
expect_status 2 bash "$CLEAN_SCRIPT" --review "$review" --ids "$swap_id,$swap_id" --preview
many_ids="$swap_id"
i=1
while [ "$i" -le 20 ]; do many_ids="$many_ids,C$(printf '%010X' "$i")"; i=$((i + 1)); done
expect_status 2 bash "$CLEAN_SCRIPT" --review "$review" --ids "$many_ids" --preview

# Review files outside approved review roots are rejected.
outside_review="$HOME/Documents/outside.tsv"
cp "$review" "$outside_review"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$outside_review" --ids "$swap_id" --preview

# Forged paths and categories fail closed even when the record is inside memory.
forged="$review"
forged_path="$HOME/Documents/protected.txt"
printf protected > "$forged_path"
forged_mtime="$(stat -f '%m' "$forged_path")"
forged_size="$(stat -f '%z' "$forged_path")"
forged_digest="$(printf '%s' "$forged_path" | shasum -a 256 | awk '{print $1}')"
forged_id="C$(printf '%s' "installer|$forged_digest|$forged_mtime" | shasum -a 256 | awk '{print toupper(substr($1,1,10))}')"
forged_encoded="$(printf '%s' "$forged_path" | base64 | tr -d '\n')"
printf '%s\tinstaller\t%s\t%s\t%s\t%s\tconsequence\thigh\n' "$forged_id" "$forged_size" "$forged_mtime" "$forged_digest" "$forged_encoded" > "$forged"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$forged" --ids "$forged_id" --preview
assert_eq protected "$(cat "$forged_path")"

dotdot="$review"
dotdot_path="$HOME/Downloads/../Documents/protected.txt"
dotdot_digest="$(printf '%s' "$dotdot_path" | shasum -a 256 | awk '{print $1}')"
dotdot_id="C$(printf '%s' "installer|$dotdot_digest|$forged_mtime" | shasum -a 256 | awk '{print toupper(substr($1,1,10))}')"
dotdot_encoded="$(printf '%s' "$dotdot_path" | base64 | tr -d '\n')"
printf '%s\tinstaller\t%s\t%s\t%s\t%s\tconsequence\thigh\n' "$dotdot_id" "$forged_size" "$forged_mtime" "$dotdot_digest" "$dotdot_encoded" > "$dotdot"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$dotdot" --ids "$dotdot_id" --preview
assert_eq protected "$(cat "$forged_path")"

malformed="$review"
printf 'not\ta\tvalid\trecord\n' > "$malformed"
expect_status 2 bash "$CLEAN_SCRIPT" --review "$malformed" --ids "$swap_id" --preview

malformed_unselected="$review"
make_download "$HOME/Downloads/malformed-review-current.dmg"
scan_review "$review"
malformed_selected_id="$(selected_id "$review" installer)"
bad_digest="$(printf bad-path | shasum -a 256 | awk '{print $1}')"
bad_id="C$(printf '%s' "installer|$bad_digest|1" | shasum -a 256 | awk '{print toupper(substr($1,1,10))}')"
printf '%s\tinstaller\t1\t1\t%s\t%%%s\tconsequence\thigh\n' "$bad_id" "$bad_digest" invalid >> "$malformed_unselected"
expect_status 2 bash "$CLEAN_SCRIPT" --review "$malformed_unselected" --ids "$malformed_selected_id" --preview

# Test-only review roots are explicit and still cannot authorize protected paths.
review_root="$TEST_ROOT/reviews"
mkdir -p "$review_root"
make_download "$HOME/Downloads/test-root-current.dmg"
scan_review "$review"
test_root_id="$(selected_id "$review" installer)"
cp "$review" "$review_root/review.tsv"
NBA_TEST_MODE=1 NBA_REVIEW_ROOT="$review_root" bash "$CLEAN_SCRIPT" --review "$review_root/review.tsv" --ids "$test_root_id" --preview >/dev/null

# Symlinked Library and Application Support ancestors cannot authorize redirected roots.
application_support_redirect="$HOME/Documents/Redirected Application Support"
mv "$HOME/Library/Application Support" "$application_support_redirect"
ln -s "$application_support_redirect" "$HOME/Library/Application Support"
mkdir -p "$application_support_redirect/MobileSync/Backup/protected-app-support"
printf app-support-protected > "$application_support_redirect/MobileSync/Backup/protected-app-support/data"
app_support_id="$(write_directory_review device_backup "$application_support_redirect/MobileSync/Backup/protected-app-support" "$review")"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$app_support_id" --preview
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$app_support_id" --execute --confirmation-token "$(printf '%064d' 0)"
assert_eq app-support-protected "$(cat "$application_support_redirect/MobileSync/Backup/protected-app-support/data")"
rm "$HOME/Library/Application Support"
mv "$application_support_redirect" "$HOME/Library/Application Support"

library_redirect="$HOME/Documents/Redirected Library"
mv "$HOME/Library" "$library_redirect"
ln -s "$library_redirect" "$HOME/Library"
mkdir -p "$library_redirect/Caches/protected-library"
printf library-protected > "$library_redirect/Caches/protected-library/data"
library_id="$(write_directory_review app_cache "$library_redirect/Caches/protected-library" "$review")"
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$library_id" --preview
expect_status 3 bash "$CLEAN_SCRIPT" --review "$review" --ids "$library_id" --execute --confirmation-token "$(printf '%064d' 0)"
assert_eq library-protected "$(cat "$library_redirect/Caches/protected-library/data")"

printf 'PASS: test-selected-clean\n'
