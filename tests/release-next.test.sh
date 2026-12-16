#!/usr/bin/env bash
# Usage: tests/release-next.test.sh
# Runs scripts/release-next in a git repository built at runtime with tags v1.0.0 and v1.0.2, and in
# one without tags.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
next=$root/scripts/release-next
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --file "$GIT_CONFIG_GLOBAL" user.name 'Example Author'
git config --file "$GIT_CONFIG_GLOBAL" user.email 1+example@users.noreply.github.com
failures=0
tagged=$work/tagged
untagged=$work/untagged

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: run <name> <repo> <want-exit> <arg>...; runs release-next inside <repo>, leaves stdout in
# $out and stderr in $err.
run() {
  local name=$1 dir=$2 want=$3 rc=0
  shift 3
  (cd "$dir" && "$next" "$@") >"$work/stdout" 2>"$work/stderr" || rc=$?
  out=$(<"$work/stdout") err=$(<"$work/stderr")
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out; stderr: $err"
}

# Usage: prints <name> <version>; the last stdout is exactly <version> and stderr is empty.
prints() {
  [ "$out" = "$2" ] || fail "$1: stdout is '$out', want '$2'"
  [ -z "$err" ] || fail "$1: stderr $err"
}

# Usage: one_line <name>; nothing on stdout and one line on stderr.
one_line() {
  [ -z "$out" ] || fail "$1: stdout $out"
  [ "$(wc -l <"$work/stderr")" -eq 1 ] || fail "$1: stderr is not one line: $err"
}

for dir in "$tagged" "$untagged"; do
  git init --quiet "$dir"
  git -C "$dir" commit --quiet --allow-empty -m initial
done
# v1.0.2 is the highest; v1.0.10-rc1 and a bare v2 are not v<X.Y.Z> and must be ignored.
for tag in v1.0.0 v1.0.2 v1.0.10-rc1 v2; do git -C "$tagged" tag "$tag"; done
git -C "$untagged" tag not-a-version

# Criterion: no argument prints 1.0.3.
run default "$tagged" 0
prints default 1.0.3
run patch "$tagged" 0 patch
prints patch 1.0.3

# Criterion: minor prints 1.1.0.
run minor "$tagged" 0 minor
prints minor 1.1.0

# Criterion: major prints 2.0.0.
run major "$tagged" 0 major
prints major 2.0.0

# Criterion: 1.0.2 exits 1; so does any explicit version below the last tag.
for low in 1.0.2 1.0.1 0.9.9; do
  run "explicit $low" "$tagged" 1 "$low"
  one_line "explicit $low"
done

# Criterion: 2.0.0 prints 2.0.0; the comparison is numeric, not by text.
for high in 2.0.0 1.0.10 1.1.0; do
  run "explicit $high" "$tagged" 0 "$high"
  prints "explicit $high" "$high"
done

# Criterion: a repository without tags exits 3.
run "no tag" "$untagged" 3
one_line "no tag"

# The highest tag is found by version, not by text: v1.0.10 is above v1.0.2.
git -C "$tagged" tag v1.0.10
run "highest by version" "$tagged" 0
prints "highest by version" 1.0.11

for bad in fix 1.0 v2.0.0; do
  run "invalid $bad" "$tagged" 3 "$bad"
  one_line "invalid $bad"
done
run "two arguments" "$tagged" 3 minor major
one_line "two arguments"

[ "$failures" -eq 0 ] && echo "release-next: all passed"
exit $((failures > 0))
