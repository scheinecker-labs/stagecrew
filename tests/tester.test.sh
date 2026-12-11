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
run_tests='shopt -s nullglob; for t in tests/*.test.sh; do bash "$t" || exit 1; done'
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

# Usage: write <name> <path> <line>...; writes the lines as an executable file in the fixture <name>.
write() {
  local file=$work/$1/repo/$2
  mkdir -p "${file%/*}"
  shift 2
  printf '%s\n' "$@" >"$file"
  chmod +x "$file"
}

# Usage: base_repo <name> <base-smoke> [<linter>]; a repository at $work/<name>/repo whose ./smoke
# runs <base-smoke>, left uncommitted on dev.
base_repo() {
  local repo=$work/$1/repo
  mkdir -p "$repo"
  git -C "$repo" init --quiet -b "$base"
  jq --arg linter "${3:-}" '.syntax_check = "./check" | .smoke_test = "./smoke" | .linter = $linter' \
    "$root/stagecrew.json" >"$repo/stagecrew.json"
  write "$1" check '#!/usr/bin/env bash' 'exit 0'
  write "$1" smoke '#!/usr/bin/env bash' "$2"
}

# Usage: on_branch <name>; commits dev and checks out the feature branch.
on_branch() {
  commit "$work/$1/repo" base
  git -C "$work/$1/repo" checkout --quiet -b "feature/case-$issue"
}

# Usage: finish <name>; commits the branch, then a run in $work/<name>/run.json on its config-check
# output and an empty stub issue in $work/<name>.
finish() {
  local dir=$work/$1
  commit "$dir/repo" branch
  "$root/scripts/config-check" "$dir/repo" >"$dir/config.json"
  STAGECREW_TMP_DIR=$dir STAGECREW_NOW=1000 "$root/scripts/run-state" init "$issue" --config "$dir/config.json" >/dev/null
  echo '{"labels": [], "comments": []}' >"$dir/issue.json"
  export GH_STUB_DIR=$dir
}

# Usage: fixture <name> <base-smoke> <branch-smoke> [<linter>]; ./smoke runs <base-smoke> on dev and
# <branch-smoke> on the branch.
fixture() {
  base_repo "$1" "$2" "${4:-}"
  on_branch "$1"
  write "$1" smoke '#!/usr/bin/env bash' "$3"
  finish "$1"
}

# Usage: value_fixture <name> <test-line>; ./smoke runs every tests/*.test.sh, and the branch changes
# ./value from printing 1 to printing 2 and adds tests/value.test.sh running <test-line>.
value_fixture() {
  base_repo "$1" "$run_tests"
  write "$1" value '#!/usr/bin/env bash' 'echo 1'
  on_branch "$1"
  write "$1" value '#!/usr/bin/env bash' 'echo 2'
  write "$1" tests/value.test.sh '#!/usr/bin/env bash' "$2"
  finish "$1"
}

# Usage: tester_on <name> <want-exit>; scripts/tester on the fixture <name>.
tester_on() { run "$1" "$2" "$tester" "$work/$1/repo" --run "$work/$1/run.json" --config "$work/$1/config.json"; }
comment() { jq -r '.comments | last | .body // ""' "$GH_STUB_DIR/issue.json"; }
posts() { { cat "$GH_STUB_DIR/calls" 2>/dev/null || true; } | grep -c '^issue comment' || true; }
smoke() { jq -c '.commands[] | select(.name == "smoke_test") | [.base_exit, .branch_exit]' <<<"$out"; }
classes=$(sed -n 's/^#   <class> from this list: //p' "$tester")
seen_classes=()

# Usage: recurrence <name>; every FAIL or ERROR line of the last comment is followed by a recurrence
# line with a class from the header of scripts/tester, and a PASS comment carries none.
recurrence() {
  local -a lines
  local i class found=0
  mapfile -t lines < <(comment)
  for ((i = 0; i < ${#lines[@]}; i++)); do
    [[ ${lines[i]} =~ ^(FAIL|ERROR)\  ]] || continue
    found=$((found + 1))
    class=${lines[i + 1]#recurrence: tester/}
    if [[ ${lines[i + 1]} == "recurrence: tester/$class" && " $classes " == *" $class "* ]]; then
      seen_classes+=("$class")
    else
      fail "$1: no recurrence line from the header list after: ${lines[i]}"
    fi
  done
  if [ "$(jq -r .verdict <<<"$out")" = PASS ]; then
    ! comment | grep -q '^recurrence:' || fail "$1: a PASS comment carries a recurrence line"
  else
    [ "$found" -gt 0 ] || fail "$1: no FAIL or ERROR line in the comment: $(comment)"
  fi
}

fixture broken "$passing" "$failing"
tester_on broken 1
expect "broken: verdict and commands" '[.verdict, [.commands[].name]]' '["FAIL",["syntax_check","smoke_test"]]'
expect "broken: smoke on base and branch" '.commands[1] | [.base_exit, .branch_exit != 0]' '[0,true]'
expect "broken: seconds" '[.commands[].seconds | type]' '["number","number"]'
[ "$(comment | head -1)" = "## [stage:tester] FAIL" ] || fail "broken: header: $(comment | head -1)"
[ "$(comment | tail -1)" = "$audit" ] || fail "broken: last line is not the audit line: $(comment | tail -1)"
[[ $audit == "model: script, effort: script, stage: tester" ]] || fail "audit line does not name script: $audit"
[ "$(git -C "$work/broken/repo" worktree list | wc -l)" -eq 1 ] || fail "broken: throwaway worktree left behind"
recurrence broken
expect "broken: finding" .findings '[{"verdict":"FAIL","class":"command-fails","command":"smoke_test"}]'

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
recurrence clean
expect "no test change: revert check skipped" '.revert_check | [.ran, .reason, .test_files, .exit]' \
  '[false,"the branch changes no test file",[],null]'
comment | grep -qx 'Revert check: skipped, the branch changes no test file.' || fail "no test change: skip not in the comment: $(comment)"

fixture fixed "$failing" "$passing"
tester_on fixed 0
expect "fixed on the branch" .verdict '"PASS"'

fixture missing no-such-command-anywhere no-such-command-anywhere
tester_on missing 2
expect "missing command: verdict" .verdict '"ERROR"'
[ "$(smoke)" = "[127,127]" ] || fail "missing command: smoke exits are $(smoke), want [127,127]"
[ "$(comment | head -1)" = "## [stage:tester] ERROR" ] || fail "missing command: header: $(comment | head -1)"
[ "$(comment | tail -1)" = "$audit" ] || fail "missing command: last line is not the audit line"
recurrence missing

fixture missing-on-branch "$passing" no-such-command-anywhere
tester_on missing-on-branch 2
expect "missing on the branch only: not FAIL" .verdict '"ERROR"'

fixture slow "$passing" 'sleep 30'
STAGECREW_TESTER_TIMEOUT_S=1 tester_on slow 2
expect "timeout: verdict" .verdict '"ERROR"'
comment | grep -qF 'timeout after 1 s' || fail "timeout: not named in the comment: $(comment)"
recurrence slow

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

base_repo noexec "$passing"
on_branch noexec
chmod -x "$work/noexec/repo/smoke"
finish noexec
tester_on noexec 2
expect "not executable: finding" '.findings | map(.class)' '["not-executable"]'
recurrence noexec

value_fixture proves '[ "$(./value)" = 2 ]'
tester_on proves 0
expect "revert fails the new test: PASS" .verdict '"PASS"'
expect "revert fails the new test: evidence" '.revert_check | [.ran, .reason, .test_files, .reverted, .exit != 0]' \
  '[true,null,["tests/value.test.sh"],["value"],true]'
comment | grep -q '^Revert check: ran; 1 changed file(s) reverted, 1 test file(s) kept; smoke_test exit 1 in ' \
  || fail "revert fails the new test: not in the comment: $(comment)"
recurrence proves
[ "$(git -C "$work/proves/repo" worktree list | wc -l)" -eq 1 ] || fail "proves: revert worktree left behind"
jq -e 'has("test_globs") | not' "$work/proves/repo/stagecrew.json" >/dev/null || fail "proves: the fixture declares test_globs"

value_fixture vacuous '[ -x ./value ]'
tester_on vacuous 1
expect "revert passes the new test: FAIL" '[.verdict, .revert_check.ran, .revert_check.exit]' '["FAIL",true,0]'
expect "revert passes the new test: finding" .findings '[{"verdict":"FAIL","class":"tests-pass-without-change","command":"smoke_test"}]'
recurrence vacuous

base_repo test-only "$run_tests"
on_branch test-only
write test-only tests/more.test.sh '#!/usr/bin/env bash' 'exit 0'
finish test-only
tester_on test-only 0
expect "test-only change: skipped" '.revert_check | [.ran, .reason, .test_files]' \
  '[false,"the branch changes no file other than tests",["tests/more.test.sh"]]'

value_fixture red-branch 'exit 1'
tester_on red-branch 1
expect "failing branch: revert skipped" '.revert_check | [.ran, .reason]' '[false,"smoke_test fails on the branch"]'

base_repo derive "$passing"
on_branch derive
for path in tests/a.test.sh src/b_test.go test_c.py src/d.sh; do write derive "$path" '# fixture'; done
finish derive
tester_on derive 1
expect "derived test files" '.revert_check | [.test_files, .reverted]' \
  '[["src/b_test.go","test_c.py","tests/a.test.sh"],["src/d.sh"]]'

base_repo dirs "$passing"
on_branch dirs
for path in tests/helper.sh src/test/data.txt; do write dirs "$path" '# fixture'; done
finish dirs
tester_on dirs 0
expect "test files by directory" '.revert_check | [.test_files, .reverted]' '[["src/test/data.txt","tests/helper.sh"],[]]'

base_repo added "$run_tests"
on_branch added
write added added '#!/usr/bin/env bash' 'exit 0'
write added tests/added.test.sh '#!/usr/bin/env bash' '[ -x ./added ]'
finish added
tester_on added 0
expect "revert removes an added file" '[.verdict, .revert_check.ran, .revert_check.reverted, .revert_check.exit != 0]' \
  '["PASS",true,["added"],true]'

# The branch adds ./smoke itself, so the revert run cannot find it.
base_repo unrunnable "$passing"
rm -f "$work/unrunnable/repo/smoke"
on_branch unrunnable
write unrunnable smoke '#!/usr/bin/env bash' "$run_tests"
write unrunnable tests/more.test.sh '#!/usr/bin/env bash' 'exit 0'
finish unrunnable
tester_on unrunnable 0
expect "revert run not found: skipped" '[.verdict, (.revert_check | .ran, .reason, .reverted, .exit)]' \
  '["PASS",false,"the revert run of smoke_test ended in not-found, which proves nothing",["smoke"],127]'
comment | grep -qx 'Revert check: skipped, the revert run of smoke_test ended in not-found, which proves nothing.' \
  || fail "revert run not found: skip not in the comment: $(comment)"

base_repo moved "$run_tests"
write moved value '#!/usr/bin/env bash' 'echo 1'
on_branch moved
write moved value '#!/usr/bin/env bash' 'echo 2'
write moved tests/value.test.sh '#!/usr/bin/env bash' '[ "$(./value)" = 2 ]'
commit "$work/moved/repo" branch
git -C "$work/moved/repo" checkout --quiet "$base"
write moved other '# fixture'
commit "$work/moved/repo" "dev moves on"
git -C "$work/moved/repo" checkout --quiet "feature/case-$issue"
finish moved
tester_on moved 0
expect "revert to the merge base, not the tip of dev" '[.verdict, .revert_check.reverted]' '["PASS",["value"]]'

for class in $classes; do
  [[ " ${seen_classes[*]} " == *" $class "* ]] || fail "recurrence class $class not seen in any comment"
done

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
