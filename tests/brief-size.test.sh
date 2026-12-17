#!/usr/bin/env bash
# Usage: tests/brief-size.test.sh
# Runs tests/gates/brief-size in fixture trees whose stage briefs have known sizes.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
gate=$root/tests/gates/brief-size
stages_dir=skills/work-issue/stages
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: check <name> <want-exit> <dir> <arg>...; runs the gate in <dir>, leaves stdout in $out.
check() {
  local name=$1 want=$2 dir=$3 rc=0
  shift 3
  out=$(cd "$dir" && "$gate" "$@" 2>/dev/null) || rc=$?
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out"
}

# Usage: brief <dir> <name> <bytes>; writes a brief of exactly <bytes> bytes.
brief() { mkdir -p "$1/$stages_dir" && head -c "$3" /dev/zero | tr '\0' x >"$1/$stages_dir/$2.md"; }

tree=$work/tree
brief "$tree" validator 100
brief "$tree" critic 120
printf 'not a brief\n' >"$tree/$stages_dir/notes.txt"

# AC: a brief under the limit, exit 0 and no output.
check "under the limit" 0 "$tree" 120
[ -z "$out" ] || fail "under the limit: output: $out"
check "leading zero" 0 "$tree" 0120

# AC: a brief over the limit, exit 1 with the file and its size.
check "over the limit" 1 "$tree" 110
[ "$out" = "$stages_dir/critic.md: 120" ] || fail "over the limit: want the critic brief, got: $out"
check "every brief over the limit" 1 "$tree" 99
[ "$(wc -l <<<"$out")" -eq 2 ] || fail "every brief over the limit: want 2 lines, got: $out"

# AC: a missing or non-numeric argument, exit 2.
for args in "" "abc" "12x" "-5" "120 extra"; do
  read -ra words <<<"$args"
  check "usage: '$args'" 2 "$tree" "${words[@]+"${words[@]}"}"
done
mkdir -p "$work/empty"
check "no stages directory" 2 "$work/empty" 120

# AC: this repository's briefs hold the limit its stagecrew.json rule names; CI runs no rule checks.
limit=$(jq -r '.rules[].check | capture("^tests/gates/brief-size (?<n>[0-9]+)$").n' "$root/stagecrew.json")
if [ -z "$limit" ]; then fail "stagecrew.json names no brief-size rule"
else check "the repository's own rule" 0 "$root" "$limit"; fi

[ "$failures" -eq 0 ] && echo "brief-size: all passed"
exit $((failures > 0))
