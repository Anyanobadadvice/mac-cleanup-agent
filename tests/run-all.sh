#!/bin/bash
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
status=0
for test_file in "$ROOT"/tests/test-*.sh; do
  [ "$(basename "$test_file")" = "test-helper.sh" ] && continue
  bash "$test_file" || status=4
done
exit "$status"
