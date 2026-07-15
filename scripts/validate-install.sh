#!/bin/bash
set -u
HOME_ROOT="${NBA_INSTALL_HOME:-$HOME}"; APP_ROOT="$HOME_ROOT/Library/Application Support/NoBadAdvice/MacCleanupAgent"; LABEL=com.nobadadvice.mac-cleanup-agent; PLIST="${NBA_LAUNCH_AGENTS_DIR:-$HOME_ROOT/Library/LaunchAgents}/$LABEL.plist"
[ "${HOME_ROOT#/}" = "$HOME_ROOT" ] && exit 3; launch_parent="$(dirname "$PLIST")"; [ -d "$launch_parent" ] && [ ! -L "$launch_parent" ] || exit 3
[ -d "$APP_ROOT" ] && [ ! -L "$APP_ROOT" ] || exit 3
for f in scripts/scan.sh scripts/clean-approved.sh scripts/clean-selected.sh scripts/weekly-run.sh scripts/notify.sh config/cleanup-policy.conf memory/cleanup-history.md memory/pending-review.md memory/preferences.md; do [ -f "$APP_ROOT/$f" ] || exit 3; done
for f in "$APP_ROOT"/scripts/*.sh; do [ -x "$f" ] || exit 3; done
platform_dir=""; for d in "$APP_ROOT"/platform/*; do [ -d "$d" ] && platform_dir="$d"; done; [ -n "$platform_dir" ] || exit 3; entry=AGENTS.md; case "$(basename "$platform_dir")" in claude) entry=CLAUDE.md;; gemini) entry=GEMINI.md;; esac; [ -f "$platform_dir/$entry" ] && [ -f "$platform_dir/skills/disk-cleanup/SKILL.md" ] || exit 3
. "$APP_ROOT/scripts/lib/policy.sh" || exit 4
load_policy "$APP_ROOT/config/cleanup-policy.conf" && validate_policy || exit 2
[ -f "$PLIST" ] || exit 3; /usr/bin/plutil -lint "$PLIST" >/dev/null 2>&1 || exit 2
/usr/bin/plutil -extract Label raw -o - "$PLIST" 2>/dev/null | grep -qx "$LABEL" || exit 2
arg0="$(/usr/bin/plutil -extract ProgramArguments.0 raw -o - "$PLIST" 2>/dev/null)" || exit 2; arg1="$(/usr/bin/plutil -extract ProgramArguments.1 raw -o - "$PLIST" 2>/dev/null)" || exit 2
[ "$arg0" = /bin/bash ] && [ "$arg1" = "$APP_ROOT/scripts/weekly-run.sh" ] || exit 2
interval="$(/usr/bin/plutil -extract StartCalendarInterval json -o - "$PLIST" 2>/dev/null)" || exit 2
grep -q '"Weekday"' <<<"$interval" || exit 2; grep -q '"Hour"' <<<"$interval" || exit 2; grep -q '"Minute"' <<<"$interval" || exit 2
for key in StandardOutPath StandardErrorPath; do p="$(/usr/bin/plutil -extract "$key" raw -o - "$PLIST" 2>/dev/null)" || exit 2; case "$p" in "$APP_ROOT"/*) ;; *) exit 3;; esac; done
[ "${NBA_SKIP_LAUNCHCTL:-0}" = 1 ] || launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || exit 4
exit 0
