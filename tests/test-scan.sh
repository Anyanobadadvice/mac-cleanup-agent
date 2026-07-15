#!/bin/bash
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
. "$ROOT/tests/test-helper.sh"
trap teardown_test_home EXIT
setup_test_home
mkdir -p "$HOME/Downloads" "$HOME/Documents" "$HOME/Library/Caches/Example App" "$HOME/Library/Caches/Unsafe Git/.git" "$HOME/Library/Caches/Unsafe Env" "$HOME/Library/Caches/Unsafe Link" "$HOME/Library/Application Support/MobileSync/Backup/old-device" "$NBA_CLEANUP_ROOT/config" "$NBA_CLEANUP_ROOT/memory" "$NBA_CLEANUP_ROOT/reports"
cp "$ROOT/config/cleanup-policy.conf.example" "$NBA_CLEANUP_ROOT/config/cleanup-policy.conf"
dd if=/dev/zero of="$HOME/Downloads/old installer.dmg" bs=1024 count=2 2>/dev/null
touch -t 202001010101 "$HOME/Downloads/old installer.dmg"
dd if=/dev/zero of="$HOME/Downloads/old video.mov" bs=1024 count=2 2>/dev/null
touch -t 202001010101 "$HOME/Downloads/old video.mov"
printf 'secret' > "$HOME/Downloads/.hidden.zip"
printf 'unicode' > "$HOME/Downloads/счёт.zip"
ln -s "$HOME/Documents" "$HOME/Downloads/not-a-candidate"
dd if=/dev/zero of="$HOME/Library/Caches/Example App/cache.bin" bs=1024 count=2 2>/dev/null
printf config > "$HOME/Library/Caches/Unsafe Git/.git/config"
printf token > "$HOME/Library/Caches/Unsafe Env/.env"
ln -s "$HOME/Documents" "$HOME/Library/Caches/Unsafe Link/external"
printf backup > "$HOME/Library/Application Support/MobileSync/Backup/old-device/data"
touch -t 202001010101 "$HOME/Library/Application Support/MobileSync/Backup/old-device/data"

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

scan_env="NBA_NOW_EPOCH=1893456000"
output_root="$NBA_CLEANUP_ROOT/memory"
protected="$HOME/Documents/protected.txt"
printf 'do-not-touch' > "$protected"
expect_status 3 env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 NBA_SCAN_OUTPUT_ROOT="$HOME/Documents" bash "$ROOT/scripts/scan.sh" --output "$protected"
assert_eq 'do-not-touch' "$(cat "$protected")"
protected_config="$NBA_CLEANUP_ROOT/config/protected.txt"
printf 'config-safe' > "$protected_config"
expect_status 3 env "$scan_env" bash "$ROOT/scripts/scan.sh" --output "$protected_config"
assert_eq 'config-safe' "$(cat "$protected_config")"
expect_status 2 env "$scan_env" bash "$ROOT/scripts/scan.sh" --output "$output_root/extra.tsv" extra

symlink_target="$TEST_ROOT/symlink-target.txt"
output_symlink="$output_root/output-symlink.tsv"
printf 'symlink-target-safe' > "$symlink_target"
ln -s "$symlink_target" "$output_symlink"
expect_status 3 env "$scan_env" bash "$ROOT/scripts/scan.sh" --output "$output_symlink"
assert_eq 'symlink-target-safe' "$(cat "$symlink_target")"

fake_bin="$TEST_ROOT/fake-bin"
mkdir -p "$fake_bin"
printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$NBA_FAKE_MKTEMP_RESULT"' > "$fake_bin/mktemp"
chmod +x "$fake_bin/mktemp"
temp_target="$TEST_ROOT/temp-target.txt"
temp_symlink="$output_root/.scan-temp-attack"
printf 'temp-target-safe' > "$temp_target"
ln -s "$temp_target" "$temp_symlink"
expect_status 3 env "$scan_env" NBA_FAKE_MKTEMP_RESULT="$temp_symlink" PATH="$fake_bin:$PATH" bash "$ROOT/scripts/scan.sh" --output "$output_root/temp-attack.tsv"
assert_eq 'temp-target-safe' "$(cat "$temp_target")"
invalid_temp="$output_root/invalid-created-temp"
printf 'created-by-fake-mktemp' > "$invalid_temp"
expect_status 3 env "$scan_env" NBA_FAKE_MKTEMP_RESULT="$invalid_temp" PATH="$fake_bin:$PATH" bash "$ROOT/scripts/scan.sh" --output "$output_root/invalid-temp.tsv"
assert_path_missing "$invalid_temp"

out="$output_root/candidates.tsv"
if ! env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 bash "$ROOT/scripts/scan.sh" --output "$out"; then
  fail "scanner command failed"
  exit 1
fi
assert_file_contains "$out" "installer"
assert_file_contains "$out" "large_download"
assert_file_contains "$out" "app_cache"
assert_file_contains "$out" "device_backup"
production_out="$NBA_CLEANUP_ROOT/memory/production.tsv"
env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 bash "$ROOT/scripts/scan.sh" --output "$production_out"
assert_file_contains "$production_out" "installer"
if grep -F '.hidden.zip' "$out" >/dev/null 2>&1; then fail "raw path leaked"; fi
if grep -F 'счёт.zip' "$out" >/dev/null 2>&1; then fail "raw Unicode path leaked"; fi
if grep -F 'not-a-candidate' "$out" >/dev/null 2>&1; then fail "symlink accepted"; fi
awk -F '\t' 'NF != 8 { exit 1 }' "$out" || fail "candidate record must have eight TSV fields"
installer_encoded="$(awk -F '\t' '$2 == "installer" { print $6; exit }' "$out")"
decoded_installer="$(printf '%s' "$installer_encoded" | base64 -D)"
case "$decoded_installer" in *"old installer.dmg") :;; *) fail "encoded installer path did not round-trip";; esac
decoded_paths="$TEST_ROOT/decoded-paths.txt"
while IFS=$'\t' read -r id category size mtime digest encoded consequence confidence; do
  printf '%s\n' "$(printf '%s' "$encoded" | base64 -D)"
done < "$out" > "$decoded_paths"
if grep -F 'Unsafe Git' "$decoded_paths" >/dev/null 2>&1; then fail "cache with .git marker accepted"; fi
if grep -F 'Unsafe Env' "$decoded_paths" >/dev/null 2>&1; then fail "cache with .env marker accepted"; fi
if grep -F 'Unsafe Link' "$decoded_paths" >/dev/null 2>&1; then fail "cache with nested symlink accepted"; fi

failure_output="$output_root/failure.tsv"
printf 'preserve-on-scan-failure' > "$failure_output"
expect_status 4 env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 NBA_SCAN_TEST_FAIL_DOWNLOADS_FIND=1 bash "$ROOT/scripts/scan.sh" --output "$failure_output"
assert_eq 'preserve-on-scan-failure' "$(cat "$failure_output")"
expect_status 4 env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 NBA_SCAN_TEST_FAIL_DIRECTORY_FIND=1 bash "$ROOT/scripts/scan.sh" --output "$failure_output"
assert_eq 'preserve-on-scan-failure' "$(cat "$failure_output")"
expect_status 4 env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 NBA_SCAN_TEST_FAIL_STAT=1 bash "$ROOT/scripts/scan.sh" --output "$failure_output"
assert_eq 'preserve-on-scan-failure' "$(cat "$failure_output")"
expect_status 4 env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 NBA_SCAN_TEST_FAIL_DU=1 bash "$ROOT/scripts/scan.sh" --output "$failure_output"
assert_eq 'preserve-on-scan-failure' "$(cat "$failure_output")"
expect_status 4 env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 NBA_SCAN_TEST_FAIL_NESTED_FIND=1 bash "$ROOT/scripts/scan.sh" --output "$failure_output"
assert_eq 'preserve-on-scan-failure' "$(cat "$failure_output")"
lines="$(wc -l < "$out" | tr -d ' ')"
[ "$lines" -ge 4 ] || fail "expected installer, download, cache, and backup candidates"
rm -rf "$HOME/Library/Application Support/MobileSync"
downloads_only="$output_root/downloads-only.tsv"
env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 bash "$ROOT/scripts/scan.sh" --output "$downloads_only"
assert_file_contains "$downloads_only" "installer"

awk 'BEGIN { FS=OFS="=" } $1 == "MAX_CANDIDATES" { $2=2 } { print }' "$NBA_CLEANUP_ROOT/config/cleanup-policy.conf" > "$TEST_ROOT/limited-policy.conf"
mv "$TEST_ROOT/limited-policy.conf" "$NBA_CLEANUP_ROOT/config/cleanup-policy.conf"
limited="$output_root/limited.tsv"
env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 bash "$ROOT/scripts/scan.sh" --output "$limited"
assert_eq 2 "$(wc -l < "$limited" | tr -d ' ')"

final_output="$output_root/finalization.tsv"
printf 'preserve-existing-output' > "$final_output"
expect_status 4 env "$scan_env" DOWNLOADS_MIN_BYTES_OVERRIDE=1 CACHE_MIN_BYTES_OVERRIDE=1 NBA_SCAN_TEST_FINALIZE_FAIL=1 bash "$ROOT/scripts/scan.sh" --output "$final_output"
assert_eq 'preserve-existing-output' "$(cat "$final_output")"
if find "$output_root" -name '.nba-cleanup-scan.*' -print -quit | grep . >/dev/null 2>&1; then fail "temporary file leaked after finalization failure"; fi
printf 'PASS: test-scan\n'
