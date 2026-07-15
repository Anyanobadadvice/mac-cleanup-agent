#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)" || exit 4
VERSION="$(awk 'NF{print; exit}' "$ROOT/VERSION")" || exit 2
case "$VERSION" in ''|*[!0-9A-Za-z.-]*) exit 2;; esac
OUT_DIR="${1:-$ROOT/dist}"
mkdir -p "$OUT_DIR" || exit 4
stage="$(mktemp -d "${TMPDIR:-/tmp}/nba-release.XXXXXX")" || exit 4
trap 'rm -rf "$stage"' EXIT
bundle="$stage/mac-cleanup-agent"
mkdir -p "$bundle"
for item in START_HERE.md README.md CHANGELOG.md VERSION AGENTS.md CLAUDE.md GEMINI.md agent config memory scripts platform launchd install.sh uninstall.sh; do
  [ -e "$ROOT/$item" ] || exit 2
  cp -R "$ROOT/$item" "$bundle/" || exit 4
done
find "$bundle" \( -name .DS_Store -o -name __MACOSX -o -name '*.bak' \) -exec rm -rf {} +
chmod +x "$bundle"/install.sh "$bundle"/uninstall.sh "$bundle"/scripts/*.sh
archive="$OUT_DIR/nba-mac-cleanup-agent-$VERSION.zip"
rm -f "$archive" "$archive.sha256"
(cd "$stage" && zip -X -q -r "$archive" mac-cleanup-agent -x '*/.DS_Store' '*/__MACOSX/*' '*/tests/*' '*/.superpowers/*') || exit 4
(cd "$OUT_DIR" && shasum -a 256 "$(basename "$archive")" > "$(basename "$archive").sha256") || exit 4
printf '%s\n' "$archive"
