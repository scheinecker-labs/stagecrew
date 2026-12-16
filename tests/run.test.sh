#!/usr/bin/env bash
# Usage: tests/run.test.sh
# Runs a copy of tests/run in a fixture tree with one suite at the top, one in a subdirectory and
# one under tests/integration/, each logging its path, with and without --unit.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
suites=(tests/top.test.sh tests/gates/nested.test.sh tests/integration/flow.test.sh)

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

mkdir -p "$work/tests"
cp "$root/tests/run" "$work/tests/run"
for suite in "${suites[@]}"; do
  mkdir -p "$work/${suite%/*}"
  printf 'echo %q >>"$RUN_LOG"\n' "$suite" >"$work/$suite"
done

# Usage: ran <name> <want-exit> <want-log> [<arg>]; runs the copy and compares the suites it ran.
ran() {
  local rc=0 got
  : >"$work/log"
  RUN_LOG=$work/log "$work/tests/run" ${4:+"$4"} >"$work/out" 2>&1 || rc=$?
  got=$(sort "$work/log" | paste -sd' ')
  [ "$rc" -eq "$2" ] || fail "$1: exit $rc, want $2: $(<"$work/out")"
  [ "$got" = "$3" ] || fail "$1: ran '$got', want '$3'"
}

# AC: tests/run --unit runs no file under tests/integration/; tests/run runs it.
ran "all suites" 0 "tests/gates/nested.test.sh tests/integration/flow.test.sh tests/top.test.sh"
ran "unit only" 0 "tests/gates/nested.test.sh tests/top.test.sh" --unit
ran "unknown argument" 2 "" --integration

[ "$failures" -eq 0 ] && echo "run: all passed"
exit $((failures > 0))
