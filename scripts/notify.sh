#!/bin/bash
set -u
[ "${NBA_TEST_NOTIFY_STATUS:-0}" = "0" ] || exit 4
title="${1:-Mac Cleanup Agent}"
message="${2:-Weekly review is ready}"
if /usr/bin/osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' -e 'end run' "$title" "$message" >/dev/null 2>&1; then
  exit 0
fi
exit 4
