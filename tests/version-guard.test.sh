#!/usr/bin/env bash
# Usage: tests/version-guard.test.sh
# Runs scripts/version-guard in a git repository built at runtime: one base commit, then the working
# tree changed per case.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
guard=$root/scripts/version-guard
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --file "$GIT_CONFIG_GLOBAL" user.name 'Example Author'
git config --file "$GIT_CONFIG_GLOBAL" user.email 1+example@users.noreply.github.com
failures=0
repo=$work/repo
plugin=.claude-plugin/plugin.json
marketplace=.claude-plugin/marketplace.json
base_ref=base
base_version=1.0.0
next_version=1.0.1
work_title='docs: x'
release_title="release: $next_version"
refused_outside_release='version changes only in a release pull request'

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: run <name> <want-exit> <arg>...; runs the guard inside the repository, leaves stdout in
# $out and stderr in $err.
run() {
  local name=$1 want=$2 rc=0
  shift 2
  (cd "$repo" && "$guard" "$@") >"$work/stdout" 2>"$work/stderr" || rc=$?
  out=$(<"$work/stdout") err=$(<"$work/stderr")
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out; stderr: $err"
}

# Usage: expect_out <name> <line>; the last stdout is exactly <line> and stderr is empty.
expect_out() {
  [ "$out" = "$2" ] || fail "$1: stdout is '$out', want '$2'"
  [ -z "$err" ] || fail "$1: stderr $err"
}

silent() { [ -z "$out$err" ] || fail "$1: printed stdout '$out' stderr '$err'"; }

# Usage: set_version <version>; writes <version> into the working tree's plugin.json.
set_version() {
  jq --arg v "$1" '.version = $v' "$repo/$plugin" >"$work/plugin.json"
  mv "$work/plugin.json" "$repo/$plugin"
}

# Usage: add_notes <version>; creates docs/release-notes/<version>.md in the working tree.
add_notes() {
  mkdir -p "$repo/docs/release-notes"
  echo "# $1" >"$repo/docs/release-notes/$1.md"
}

# Restores the working tree to the base commit.
reset() { git -C "$repo" checkout --quiet -- . && git -C "$repo" clean --quiet -fd; }

mkdir -p "$repo/.claude-plugin"
git -C "$repo" init --quiet
jq -n --arg v "$base_version" '{name: "example", version: $v}' >"$repo/$plugin"
jq -n '{name: "example", plugins: [{name: "example", source: "."}]}' >"$repo/$marketplace"
git -C "$repo" add .
git -C "$repo" commit --quiet -m initial
git -C "$repo" tag "$base_ref"

# Criterion: unchanged version.
run unchanged 0 "$base_ref" "$work_title"
silent unchanged
run "unchanged, release title" 0 "$base_ref" "$release_title"
silent "unchanged, release title"

# Criterion: changed without release:.
set_version "$next_version"
add_notes "$next_version"
run "changed without release:" 1 "$base_ref" "$work_title"
expect_out "changed without release:" "$refused_outside_release"
run "changed, release: not at the start" 1 "$base_ref" "docs: $release_title"
expect_out "changed, release: not at the start" "$refused_outside_release"
reset

# Criterion: changed with release:, the form condition fails.
for bad in 1.0 1.0.1-dev.1 v1.0.1 1.0.x; do
  set_version "$bad"
  add_notes "$bad"
  run "form $bad" 1 "$base_ref" "release: $bad"
  expect_out "form $bad" "version $bad is not of the form X.Y.Z"
  reset
done

# Criterion: changed with release:, the not-greater condition fails.
for lower in 0.9.9 0.10.0; do
  set_version "$lower"
  add_notes "$lower"
  run "not greater $lower" 1 "$base_ref" "release: $lower"
  expect_out "not greater $lower" "version $lower is not greater than $base_version"
  reset
done

# Criterion: changed with release:, the notes condition fails.
set_version "$next_version"
run "notes missing" 1 "$base_ref" "$release_title"
expect_out "notes missing" "release notes missing: docs/release-notes/$next_version.md"
reset

# Criterion: a passing release; the comparison is numeric, not by text.
for higher in "$next_version" 1.1.0 2.0.0 1.0.10; do
  set_version "$higher"
  add_notes "$higher"
  run "release $higher" 0 "$base_ref" "release: $higher"
  silent "release $higher"
  reset
done

# Criterion: a version in marketplace.json, also when plugin.json is unchanged.
jq '.plugins[0].version = "1.0.0"' "$repo/$marketplace" >"$work/marketplace.json"
mv "$work/marketplace.json" "$repo/$marketplace"
run "marketplace version" 1 "$base_ref" "$work_title"
expect_out "marketplace version" "plugin entry in $marketplace carries a version: example"
reset

# Criterion: an unreadable base ref exits 3 with one line on stderr only.
run "unreadable base ref" 3 no-such-ref "$work_title"
[ -z "$out" ] || fail "unreadable base ref: stdout $out"
[ "$(wc -l <"$work/stderr")" -eq 1 ] || fail "unreadable base ref: stderr is not one line: $err"

rm "$repo/$plugin"
run "unreadable plugin.json" 3 "$base_ref" "$work_title"
reset

run "usage" 3 "$base_ref"

# Criterion: the pull_request trigger lists the edited type, so a title change re-runs the guard.
grep -A1 -x '  pull_request:' "$root/.github/workflows/ci.yml" |
  grep -qx '    types: \[opened, synchronize, reopened, edited\]' ||
  fail "ci.yml: pull_request trigger does not list types opened, synchronize, reopened, edited"

[ "$failures" -eq 0 ] && echo "version-guard: all passed"
exit $((failures > 0))
