#!/usr/bin/env bash
# Usage: tests/tester.test.sh
# Runs scripts/tester on fixture repositories with a base commit and a branch commit, one per
# verdict case, posting to tests/stubs/gh.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tester=$root/scripts/tester
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="$root/tests/stubs:$PATH"
failures=0
issue=7
base=dev
passing='exit 0'
failing='exit 1'
audit=$("$root/scripts/audit-line" tester --model script --effort script)

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: run <name> <want-exit> <command>...; leaves stdout in $out and stderr in $err.
run() {
  local name=$1 want=$2 rc=0
  shift 2
  "$@" >"$work/stdout" 2>"$work/stderr" || rc=$?
  out=$(<"$work/stdout") err=$(<"$work/stderr")
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out; stderr: $err"
}

# Usage: expect <name> <jq-filter> <want>; the filter on the last stdout must print <want> (compact).
expect() {
  local got
  got=$(jq -c "$2" <<<"$out" 2>/dev/null) || got="not JSON: $out"
  [ "$got" = "$3" ] || fail "$1: $2 is $got, want $3"
}

commit() { git -C "$1" add -A && git -C "$1" -c user.name=Fixture -c user.email=noreply@example.com commit --quiet --allow-empty -m "$2"; }

# Usage: fixture <name> <base-smoke> <branch-smoke> [<linter>]; a repository at $work/<name>/repo
# whose ./smoke runs <base-smoke> on dev and <branch-smoke> on the checked-out branch, a run in
# $work/<name>/run.json on its config-check output, and an empty stub issue in $work/<name>.
fixture() {
  local dir=$work/$1 repo=$work/$1/repo
  mkdir -p "$repo"
  git -C "$repo" init --quiet -b "$base"
  jq --arg linter "${4:-}" '.syntax_check = "./check" | .smoke_test = "./smoke" | .linter = $linter' \
    "$root/stagecrew.json" >"$repo/stagecrew.json"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$repo/check"
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$repo/smoke"
  chmod +x "$repo/check" "$repo/smoke"
  commit "$repo" base
  git -C "$repo" checkout --quiet -b "feature/case-$issue"
  printf '#!/usr/bin/env bash\n%s\n' "$3" >"$repo/smoke"
  commit "$repo" branch
  "$root/scripts/config-check" "$repo" >"$dir/config.json"
  STAGECREW_TMP_DIR=$dir STAGECREW_NOW=1000 "$root/scripts/run-state" init "$issue" --config "$dir/config.json" >/dev/null
  echo '{"labels": [], "comments": []}' >"$dir/issue.json"
  export GH_STUB_DIR=$dir
}

# Usage: tester_on <name> <want-exit>; scripts/tester on the fixture <name>.
tester_on() { run "$1" "$2" "$tester" "$work/$1/repo" --run "$work/$1/run.json" --config "$work/$1/config.json"; }
comment() { jq -r '.comments | last | .body // ""' "$GH_STUB_DIR/issue.json"; }
posts() { { cat "$GH_STUB_DIR/calls" 2>/dev/null || true; } | grep -c '^issue comment' || true; }
smoke() { jq -c '.commands[] | select(.name == "smoke_test") | [.base_exit, .branch_exit]' <<<"$out"; }

fixture broken "$passing" "$failing"
tester_on broken 1
expect "broken: verdict and commands" '[.verdict, [.commands[].name]]' '["FAIL",["syntax_check","smoke_test"]]'
expect "broken: smoke on base and branch" '.commands[1] | [.base_exit, .branch_exit != 0]' '[0,true]'
expect "broken: seconds" '[.commands[].seconds | type]' '["number","number"]'
[ "$(comment | head -1)" = "## [stage:tester] FAIL" ] || fail "broken: header: $(comment | head -1)"
[ "$(comment | tail -1)" = "$audit" ] || fail "broken: last line is not the audit line: $(comment | tail -1)"
[[ $audit == "model: script, effort: script, stage: tester" ]] || fail "audit line does not name script: $audit"
[ "$(git -C "$work/broken/repo" worktree list | wc -l)" -eq 1 ] || fail "broken: throwaway worktree left behind"

fixture already "$failing" "$failing"
tester_on already 0
expect "already failing: verdict" .verdict '"PASS"'
[ "$(smoke)" = "[1,1]" ] || fail "already failing: smoke exits are $(smoke), want [1,1]"
comment | grep -qx 'Already failing on base, not a FAIL: smoke_test.' || fail "already failing: not recorded: $(comment)"
[ "$(comment | head -1)" = "## [stage:tester] PASS" ] || fail "already failing: header: $(comment | head -1)"

fixture clean "$passing" "$passing" ./check
tester_on clean 0
expect "clean: verdict and commands" '[.verdict, [.commands[].name]]' '["PASS",["syntax_check","linter","smoke_test"]]'
! comment | grep -q 'Already failing' || fail "clean: records a base failure: $(comment)"

fixture fixed "$failing" "$passing"
tester_on fixed 0
expect "fixed on the branch" .verdict '"PASS"'

fixture missing no-such-command-anywhere no-such-command-anywhere
tester_on missing 2
expect "missing command: verdict" .verdict '"ERROR"'
[ "$(smoke)" = "[127,127]" ] || fail "missing command: smoke exits are $(smoke), want [127,127]"
[ "$(comment | head -1)" = "## [stage:tester] ERROR" ] || fail "missing command: header: $(comment | head -1)"
[ "$(comment | tail -1)" = "$audit" ] || fail "missing command: last line is not the audit line"

fixture missing-on-branch "$passing" no-such-command-anywhere
tester_on missing-on-branch 2
expect "missing on the branch only: not FAIL" .verdict '"ERROR"'

fixture slow "$passing" 'sleep 30'
STAGECREW_TESTER_TIMEOUT_S=1 tester_on slow 2
expect "timeout: verdict" .verdict '"ERROR"'
comment | grep -qF 'timeout after 1 s' || fail "timeout: not named in the comment: $(comment)"

# The sleep outlasts the 1 s timeout plus the 10 s kill grace of scripts/tester by one second, so
# the run ignores TERM and is killed.
fixture stubborn "$passing" 'trap "" TERM; sleep 12'
STAGECREW_TESTER_TIMEOUT_S=1 tester_on stubborn 2
expect "timeout ignoring TERM: verdict" .verdict '"ERROR"'
[ "$(smoke)" = "[0,124]" ] || fail "timeout ignoring TERM: smoke exits are $(smoke), want [0,124]"
comment | grep -qF 'timeout after 1 s' || fail "timeout ignoring TERM: not named in the comment: $(comment)"
[ -z "$err" ] || fail "timeout ignoring TERM: stderr: $err"

fixture killed "$passing" 'kill -KILL $$'
STAGECREW_TESTER_TIMEOUT_S=5 tester_on killed 1
expect "killed before the timeout: verdict" .verdict '"FAIL"'
[ "$(smoke)" = "[0,137]" ] || fail "killed before the timeout: smoke exits are $(smoke), want [0,137]"

fixture remote "$passing" "$failing"
git clone --quiet "$work/remote/repo" "$work/remote/clone"
git -C "$work/remote/clone" checkout --quiet -b stale "origin/$base"
printf '#!/usr/bin/env bash\n%s\n' "$failing" >"$work/remote/clone/smoke"
commit "$work/remote/clone" "stale local base"
git -C "$work/remote/clone" branch --quiet -f "$base" stale
git -C "$work/remote/clone" checkout --quiet "feature/case-$issue"
run "remote base preferred" 1 "$tester" "$work/remote/clone" --run "$work/remote/run.json" --config "$work/remote/config.json"
expect "remote base preferred" .verdict '"FAIL"'

fixture no-base "$passing" "$passing"
jq '.standards.pr_base = "no-such-branch"' "$work/no-base/config.json" >"$work/no-base/other.json"
run "no pr_base ref" 3 "$tester" "$work/no-base/repo" --run "$work/no-base/run.json" --config "$work/no-base/other.json"
[ -z "$out" ] || fail "no pr_base ref: stdout: $out"
[ "$(posts)" -eq 0 ] || fail "no pr_base ref: posted"

jq '.standards.smoke_test = ""' "$work/no-base/config.json" >"$work/no-base/empty.json"
run "empty smoke_test" 3 "$tester" "$work/no-base/repo" --run "$work/no-base/run.json" --config "$work/no-base/empty.json"
[[ $err == *"empty command: smoke_test"* ]] || fail "empty smoke_test: stderr: $err"

rm -f "$GH_STUB_DIR/issue.json"
tester_on no-base 3
[[ $err == *"comment not posted"* ]] || fail "post failure: stderr: $err"
[ -z "$out" ] || fail "post failure: stdout: $out"
run "usage" 3 "$tester" "$work/no-base/repo" --run "$work/no-base/run.json"

[ "$failures" -eq 0 ] && echo "tester: all passed"
exit $((failures > 0))
