#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
has() { grep -F "$2" "$1" >/dev/null 2>&1 || fail "$1 lacks: $2"; }
for f in "$ROOT/AGENTS.md" "$ROOT/CLAUDE.md" "$ROOT/GEMINI.md" \
  "$ROOT/agent/operating-rules.md" "$ROOT/agent/safety-policy.md" "$ROOT/agent/report-format.md" \
  "$ROOT/platform/codex/SKILL.md" "$ROOT/platform/claude/SKILL.md" "$ROOT/platform/gemini/SKILL.md"; do
  [ -f "$f" ] || fail "missing contract file: $f"
done
has "$ROOT/agent/operating-rules.md" "scripts/weekly-run.sh"
has "$ROOT/agent/operating-rules.md" "scripts/clean-selected.sh --preview IDS"
has "$ROOT/agent/operating-rules.md" "dangerously-skip-permissions"
has "$ROOT/agent/safety-policy.md" "docker system prune"
has "$ROOT/agent/safety-policy.md" "Trash deletion is permanent"
has "$ROOT/agent/report-format.md" "Approve ID"
has "$ROOT/AGENTS.md" "agent/safety-policy.md"
has "$ROOT/CLAUDE.md" "platform/claude/SKILL.md"
has "$ROOT/GEMINI.md" "platform/gemini/SKILL.md"
for f in "$ROOT/platform"/*/SKILL.md; do
  has "$f" "contract"
  has "$f" "explicit"
  if grep -E '(^|[[:space:]])(sudo|docker system prune|rm[[:space:]]+-rf)([[:space:]]|$)' "$f" >/dev/null 2>&1; then
    fail "adapter contains an executable-looking destructive command: $f"
  fi
done
printf 'PASS: test-agent-contract\n'
