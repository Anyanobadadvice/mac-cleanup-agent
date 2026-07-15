#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
INSTALL="$ROOT/install.sh"
UNINSTALL="$ROOT/uninstall.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/nba-install.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME"
export NBA_INSTALL_HOME="$HOME"
export NBA_LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
export NBA_SKIP_LAUNCHCTL=1
failures=0
ok() { printf 'ok - %s\n' "$1"; }
bad() { printf 'not ok - %s\n' "$1"; failures=$((failures+1)); }

for platform in codex claude gemini; do
  rm -rf "$HOME/Library"; mkdir -p "$HOME"
  if "$INSTALL" --platform "$platform" --weekday 0 --hour 0 --minute 0 --trash-days 7; then
    app="$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent"
    case "$platform" in codex) entry=AGENTS.md;; claude) entry=CLAUDE.md;; gemini) entry=GEMINI.md;; esac
    [ -f "$app/platform/$platform/$entry" ] && [ -f "$app/platform/$platform/skills/disk-cleanup/SKILL.md" ] && ok "$platform installs entrypoint and skill" || bad "$platform installs entrypoint and skill"
    /usr/bin/plutil -lint "$HOME/Library/LaunchAgents/com.nobadadvice.mac-cleanup-agent.plist" >/dev/null 2>&1 && ok "$platform plist valid" || bad "$platform plist valid"
  else bad "$platform install succeeds"; fi
done

rm -rf "$HOME/Library"; mkdir -p "$HOME"
for args in "--platform nope" "--weekday 7" "--hour 24" "--minute 60" "--trash-days 3"; do
  if "$INSTALL" $args --weekday 0 --hour 0 --minute 0 --trash-days 7 >/dev/null 2>&1; then bad "rejects $args"; else
    rc=$?
    [ "$rc" -eq 2 ] && [ ! -e "$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent" ] && ok "rejects $args" || bad "rejects $args"
  fi
done

rm -rf "$HOME/Library"; mkdir -p "$HOME"
"$INSTALL" --platform codex --weekday 1 --hour 2 --minute 3 --trash-days never >/dev/null || bad "install for uninstall"
app="$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent"
printf history > "$app/memory/cleanup-history.md"
printf report > "$app/reports/r.txt"
"$UNINSTALL" >/dev/null || bad "uninstall default"
archive="$(find "$HOME/Library/Application Support/NoBadAdvice" -maxdepth 1 -name 'MacCleanupAgent.archive.*' -print -quit)"
[ -n "$archive" ] && [ -f "$archive/memory/cleanup-history.md" ] && ok "uninstall preserves history" || bad "uninstall preserves history"

rm -rf "$HOME/Library"; mkdir -p "$HOME"
"$INSTALL" --platform codex --weekday 1 --hour 2 --minute 3 --trash-days 7 >/dev/null || bad "install for purge"
"$UNINSTALL" --purge >/dev/null || bad "purge uninstall"
[ ! -e "$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent" ] && ok "purge removes exact app root" || bad "purge removes exact app root"
exit "$failures"
