#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")" && pwd -P)" || exit 4
LABEL=com.nobadadvice.mac-cleanup-agent; platform= weekday= hour= minute= trash_days= notifications=true replace=false
usage(){ exit 2; }
while [ "$#" -gt 0 ]; do case "$1" in --platform) [ "$#" -ge 2 ] || usage; platform=$2; shift 2;; --weekday) [ "$#" -ge 2 ] || usage; weekday=$2; shift 2;; --hour) [ "$#" -ge 2 ] || usage; hour=$2; shift 2;; --minute) [ "$#" -ge 2 ] || usage; minute=$2; shift 2;; --trash-days) [ "$#" -ge 2 ] || usage; trash_days=$2; shift 2;; --no-notifications) notifications=false; shift;; --replace) replace=true; shift;; *) usage;; esac; done
case "$platform" in codex|claude|gemini) ;; *) exit 2;; esac
case "$weekday" in ''|*[!0-9]*) exit 2;; esac; [ "$weekday" -le 6 ] || exit 2
case "$hour" in ''|*[!0-9]*) exit 2;; esac; [ "$hour" -le 23 ] || exit 2
case "$minute" in ''|*[!0-9]*) exit 2;; esac; [ "$minute" -le 59 ] || exit 2
case "$trash_days" in 7|14) retention=$trash_days; auto=true;; never) retention=14; auto=false;; *) exit 2;; esac
HOME_ROOT="${NBA_INSTALL_HOME:-$HOME}"; APP_ROOT="$HOME_ROOT/Library/Application Support/NoBadAdvice/MacCleanupAgent"; LAUNCH_DIR="${NBA_LAUNCH_AGENTS_DIR:-$HOME_ROOT/Library/LaunchAgents}"; PLIST="$LAUNCH_DIR/$LABEL.plist"
[ "${HOME_ROOT#/}" = "$HOME_ROOT" ] && exit 3
[ -L "$APP_ROOT" ] && exit 3; [ -L "$LAUNCH_DIR" ] && exit 3
[ -e "$APP_ROOT" ] && { if [ "$replace" != true ]; then if [ -t 0 ]; then printf 'Existing installation found. Replace? [y/N] ' >&2; read -r answer || exit 2; case "$answer" in y|Y|yes|YES) replace=true;; *) exit 2;; esac; else exit 2; fi; fi; }
[ ! -e "$APP_ROOT" ] && [ -e "$PLIST" ] && [ "$replace" != true ] && exit 2
parent="$(dirname "$APP_ROOT")"; umask 077; mkdir -p "$parent" "$LAUNCH_DIR" || exit 4; [ -L "$parent" ] && exit 3
stage="$(mktemp -d "$parent/.MacCleanupAgent.installing.XXXXXX")" || exit 4
mkdir -p "$stage/config" "$stage/memory" "$stage/reports" "$stage/logs" "$stage/platform/$platform/skills/disk-cleanup" "$stage/launchd" || { rm -rf "$stage"; exit 4; }
cp -R "$ROOT/scripts" "$stage/" || { rm -rf "$stage"; exit 4; }; cp "$ROOT/config/cleanup-policy.conf.example" "$stage/config/cleanup-policy.conf" || exit 4; cp "$ROOT/memory/cleanup-history.md.example" "$stage/memory/cleanup-history.md" || exit 4; cp "$ROOT/memory/pending-review.md.example" "$stage/memory/pending-review.md" || exit 4; cp "$ROOT/memory/preferences.md.example" "$stage/memory/preferences.md" || exit 4
chmod +x "$stage/scripts"/*.sh || { rm -rf "$stage"; exit 4; }
entry=AGENTS.md; [ "$platform" = claude ] && entry=CLAUDE.md; [ "$platform" = gemini ] && entry=GEMINI.md
printf '%s\n' '# NoBadAdvice Mac Cleanup Agent' 'Use the shared skill at skills/disk-cleanup/SKILL.md and keep all cleanup actions within the installed app policy.' > "$stage/platform/$platform/$entry" || exit 4
printf '%s\n' '# Disk cleanup skill' 'Run packaged scripts; never broaden paths or bypass confirmation.' > "$stage/platform/$platform/skills/disk-cleanup/SKILL.md" || exit 4
sed -i.bak -e "s/^TRASH_AUTO_CLEAN=.*/TRASH_AUTO_CLEAN=$auto/" -e "s/^TRASH_RETENTION_DAYS=.*/TRASH_RETENTION_DAYS=$retention/" -e "s/^WEEKDAY=.*/WEEKDAY=$weekday/" -e "s/^HOUR=.*/HOUR=$hour/" -e "s/^MINUTE=.*/MINUTE=$minute/" -e "s/^NOTIFICATIONS=.*/NOTIFICATIONS=$notifications/" "$stage/config/cleanup-policy.conf" || { rm -rf "$stage"; exit 4; }; rm -f "$stage/config/cleanup-policy.conf.bak" || exit 4
old_app=""; old_plist=""; old_loaded=false
rollback(){ rm -rf "$APP_ROOT" "$stage" 2>/dev/null || :; [ -n "$old_app" ] && mv "$old_app" "$APP_ROOT" 2>/dev/null || :; [ -n "$old_plist" ] && mv "$old_plist" "$PLIST" 2>/dev/null || :; if [ "$old_loaded" = true ] && [ "${NBA_SKIP_LAUNCHCTL:-0}" != 1 ]; then launchctl bootstrap "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 || :; fi; exit 4; }
if [ -e "$APP_ROOT" ]; then
  old_app="$APP_ROOT.backup.$(date +%s).$$"
  old_plist="$PLIST.backup.$$.old"
  [ -e "$PLIST" ] && mv "$PLIST" "$old_plist" || :
  if [ "${NBA_SKIP_LAUNCHCTL:-0}" != 1 ] && launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then old_loaded=true; launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || { [ -n "$old_plist" ] && mv "$old_plist" "$PLIST" 2>/dev/null || :; rm -rf "$stage"; exit 4; }; fi
  mv "$APP_ROOT" "$old_app" || { rm -rf "$stage"; exit 4; }
fi
mv "$stage" "$APP_ROOT" || rollback
xml_escape(){ printf '%s' "$1" | sed 's/&/\&amp;/g;s/</\&lt;/g;s/>/\&gt;/g;s/"/\&quot;/g;s/'"'"'/\&apos;/g'; }
weekly="$APP_ROOT/scripts/weekly-run.sh"; out="$APP_ROOT/logs/launchd.stdout.log"; err="$APP_ROOT/logs/launchd.stderr.log"
sed -e "s|__WEEKLY_RUN_PATH__|$(xml_escape "$weekly")|" -e "s|__WEEKDAY__|$weekday|" -e "s|__HOUR__|$hour|" -e "s|__MINUTE__|$minute|" -e "s|__STDOUT_PATH__|$(xml_escape "$out")|" -e "s|__STDERR_PATH__|$(xml_escape "$err")|" "$ROOT/launchd/$LABEL.plist.template" > "$PLIST" || rollback
[ "${NBA_TEST_FAIL_PLUTIL:-0}" = 1 ] && rollback
/usr/bin/plutil -lint "$PLIST" >/dev/null 2>&1 || rollback
if [ "${NBA_SKIP_LAUNCHCTL:-0}" != 1 ]; then [ "${NBA_TEST_FAIL_LAUNCHCTL:-0}" = 1 ] && rollback; launchctl bootstrap "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 || rollback; fi
[ "${NBA_TEST_FAIL_VALIDATE:-0}" = 1 ] && rollback
"$APP_ROOT/scripts/validate-install.sh" || rollback
[ -n "$old_app" ] && rm -rf "$old_app"; [ -n "$old_plist" ] && rm -f "$old_plist"
echo "Installed $LABEL ($platform)"
