set -u
TEST_ROOT=""

setup_test_home() {
  TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/nba-cleanup-test.XXXXXX")"
  export HOME="$TEST_ROOT/home"
  export NBA_CLEANUP_ROOT="$HOME/Library/Application Support/NoBadAdvice/MacCleanupAgent"
  mkdir -p "$HOME" "$NBA_CLEANUP_ROOT"
}

teardown_test_home() {
  [ -n "$TEST_ROOT" ] && [ -d "$TEST_ROOT" ] && rm -rf "$TEST_ROOT"
}

fail() { printf 'FAIL: %s\n' "$*" >&2; return 1; }
assert_eq() { [ "$1" = "$2" ] || fail "expected [$1], got [$2]"; }
assert_path_exists() { [ -e "$1" ] || fail "missing path: $1"; }
assert_path_missing() { [ ! -e "$1" ] || fail "unexpected path: $1"; }
assert_file_contains() { grep -F "$2" "$1" >/dev/null 2>&1 || fail "$1 lacks: $2"; }
