#!/bin/bash
set -u
purge=false; case "${1:-}" in '') ;; --purge) purge=true;; *) exit 2;; esac; [ "$#" -le 1 ] || exit 2
HOME_ROOT="${NBA_INSTALL_HOME:-$HOME}"; APP_ROOT="$HOME_ROOT/Library/Application Support/NoBadAdvice/MacCleanupAgent"; LABEL=com.nobadadvice.mac-cleanup-agent; PLIST="${NBA_LAUNCH_AGENTS_DIR:-$HOME_ROOT/Library/LaunchAgents}/$LABEL.plist"
if [ "$purge" = true ] && { [ "${NBA_INSTALL_HOME+x}" != x ] || [ -z "${NBA_INSTALL_HOME:-}" ]; }; then exit 3; fi
parent="$(dirname "$APP_ROOT")"; launch_parent="$(dirname "$PLIST")"; [ -d "$parent" ] && [ ! -L "$parent" ] || exit 3; [ -d "$launch_parent" ] && [ ! -L "$launch_parent" ] || exit 3
if [ "${NBA_SKIP_LAUNCHCTL:-0}" != 1 ] && launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || exit 4; fi
[ ! -e "$PLIST" ] || rm -f "$PLIST" || exit 4
[ -e "$APP_ROOT" ] || exit 0
if [ "$purge" = true ]; then canonical="$(cd "$(dirname "$APP_ROOT")" 2>/dev/null && pwd -P)/$(basename "$APP_ROOT")" || exit 3; expected="$(cd "$HOME_ROOT" 2>/dev/null && pwd -P)/Library/Application Support/NoBadAdvice/MacCleanupAgent" || exit 3; [ "$canonical" = "$expected" ] || exit 3; [ "$canonical" != / ] || exit 3; rm -rf -- "$APP_ROOT" || exit 4
else archive="$(mktemp -d "$HOME_ROOT/Library/Application Support/NoBadAdvice/MacCleanupAgent.archive.XXXXXX")" || exit 4; rmdir "$archive" || exit 4; mv "$APP_ROOT" "$archive" || exit 4; fi
