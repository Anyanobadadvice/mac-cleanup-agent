#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/nba-release-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
out="$tmp/dist"
bash "$ROOT/scripts/build-mac-cleanup-agent-release.sh" "$out" >/dev/null || { echo 'FAIL: release build'; exit 1; }
version="$(awk 'NF{print; exit}' "$ROOT/VERSION")"
archive="$out/nba-mac-cleanup-agent-$version.zip"
[ -s "$archive" ] && [ -s "$archive.sha256" ] || { echo 'FAIL: archive or checksum missing'; exit 1; }
unzip -t "$archive" >/dev/null || { echo 'FAIL: archive integrity'; exit 1; }
list="$tmp/list"; unzip -Z1 "$archive" > "$list" || exit 1
grep -q '^mac-cleanup-agent/START_HERE.md$' "$list" || { echo 'FAIL: archive root'; exit 1; }
for bad in '__MACOSX' '.DS_Store' 'tests/' '.superpowers/' 'TODO' 'PLACEHOLDER'; do
  if grep -Fqi "$bad" "$list"; then echo "FAIL: release contains $bad"; exit 1; fi
done
mkdir -p "$tmp/moved" && cp "$archive" "$archive.sha256" "$tmp/moved/" || exit 1
(cd "$tmp/moved" && shasum -a 256 -c "$(basename "$archive").sha256") >/dev/null || { echo 'FAIL: moved checksum'; exit 1; }
echo 'PASS: test-release'
