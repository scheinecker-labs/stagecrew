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
# The comment's last line, less the verdict: written out here rather than taken from
# scripts/audit-line, so a change to that script cannot move the expectation with it.
audit='model: script, effort: script, stage: tester, verdict:'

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
  jq --arg linter "${3:-}" 'del(.test_layers, .rules, .max_file_lines, .max_comment_percent) | .syntax_check = "./check" | .smoke_test = "./smoke" | .linter = $linter' \
    "$root/stagecrew.json" >"$repo/stagecrew.json"
  write "$1" check '#!/usr/bin/env bash' 'exit 0'
  write "$1" smoke '#!/usr/bin/env bash' "$2"
}

# Usage: on_branch <name>; commits dev, writes its config-check output to $work/<name>/config.json and
# checks out the feature branch.
on_branch() {
  commit "$work/$1/repo" base
  "$root/scripts/config-check" "$work/$1/repo" >"$work/$1/config.json"
  git -C "$work/$1/repo" checkout --quiet -b "feature/case-$issue"
}

# Usage: finish <name>; commits the branch, then a run in $work/<name>/run.json on the config-check
# output of dev and an empty stub issue in $work/<name>.
finish() {
  local dir=$work/$1
  commit "$dir/repo" branch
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
smoke() { jq -c '.layers[] | select(.name == "smoke") | [.base_exit, .branch_exit]' <<<"$out"; }
classes=$(sed -n 's/^#   <class> from this list: //p' "$tester")
seen_classes=()

# Usage: recurrence <name>; every FAIL or ERROR line of the last comment is followed by a recurrence
# line with a class from the header of scripts/tester, and a PASS comment carries none. The comment
# ends with the audit line of the fixture's round, with the class of the first recurrence line, if any.
recurrence() {
  local -a lines
  local i class found=0 first=''
  mapfile -t lines < <(comment)
  for ((i = 0; i < ${#lines[@]}; i++)); do
    [[ ${lines[i]} =~ ^(FAIL|ERROR)\  ]] || continue
    found=$((found + 1))
    class=${lines[i + 1]#recurrence: tester/}
    if [[ ${lines[i + 1]} == "recurrence: tester/$class" && " $classes " == *" $class "* ]]; then
      seen_classes+=("$class")
      first=${first:-$class}
    else
      fail "$1: no recurrence line from the header list after: ${lines[i]}"
    fi
  done
  if [ "$(jq -r .verdict <<<"$out")" = PASS ]; then
    ! comment | grep -q '^recurrence:' || fail "$1: a PASS comment carries a recurrence line"
  else
    [ "$found" -gt 0 ] || fail "$1: no FAIL or ERROR line in the comment: $(comment)"
  fi
  [ "${lines[-1]}" = "$audit $(jq -r .verdict <<<"$out"), round: 1${first:+, class: $first}" ] \
    || fail "$1: the audit line lacks the round or the class of the first finding: ${lines[-1]}"
}

fixture broken "$passing" "$failing"
tester_on broken 1
expect "broken: verdict, commands and layers" '[.verdict, [.commands[].name], [.layers[].name]]' '["FAIL",["syntax_check"],["smoke"]]'
expect "broken: smoke on base and branch" '.layers[0] | [.base_exit, .branch_exit != 0]' '[0,true]'
expect "broken: seconds" '[.commands[].seconds, .layers[].seconds | type]' '["number","number"]'
[ "$(comment | head -1)" = "## [stage:tester] FAIL" ] || fail "broken: header: $(comment | head -1)"
# AC: a FAIL comment ends with the round and the class of its first finding.
[ "$(comment | tail -1)" = "$audit FAIL, round: 1, class: command-fails" ] || fail "broken: last line is not the audit line: $(comment | tail -1)"
[ "$(git -C "$work/broken/repo" worktree list | wc -l)" -eq 1 ] || fail "broken: throwaway worktree left behind"
recurrence broken
expect "broken: finding" .findings '[{"verdict":"FAIL","class":"command-fails","command":"smoke"}]'

fixture already "$failing" "$failing"
tester_on already 0
expect "already failing: verdict" .verdict '"PASS"'
[ "$(smoke)" = "[1,1]" ] || fail "already failing: smoke exits are $(smoke), want [1,1]"
comment | grep -qx 'Already failing on base, not a FAIL: smoke.' || fail "already failing: not recorded: $(comment)"
[ "$(comment | head -1)" = "## [stage:tester] PASS" ] || fail "already failing: header: $(comment | head -1)"

fixture clean "$passing" "$passing" ./check
tester_on clean 0
expect "clean: verdict and commands" '[.verdict, [.commands[].name]]' '["PASS",["syntax_check","linter"]]'
# AC: a PASS comment ends with the round and no class.
[ "$(comment | tail -1)" = "$audit PASS, round: 1" ] || fail "clean: last line is not the audit line: $(comment | tail -1)"
! comment | grep -q 'Already failing' || fail "clean: records a base failure: $(comment)"
recurrence clean
expect "no test change: revert check skipped" '[.revert_check.test_files, .revert_check.reverted, .layers[0].revert]' \
  '[[],[],{"ran":false,"reason":"the branch changes no test file","exit":null}]'
comment | grep -qx 'Revert check: skipped, the branch changes no test file.' || fail "no test change: skip not in the comment: $(comment)"

fixture fixed "$failing" "$passing"
tester_on fixed 0
expect "fixed on the branch" .verdict '"PASS"'

fixture missing no-such-command-anywhere no-such-command-anywhere
tester_on missing 2
expect "missing command: verdict" .verdict '"ERROR"'
[ "$(smoke)" = "[127,127]" ] || fail "missing command: smoke exits are $(smoke), want [127,127]"
[ "$(comment | head -1)" = "## [stage:tester] ERROR" ] || fail "missing command: header: $(comment | head -1)"
[ "$(comment | tail -1)" = "$audit ERROR, round: 1, class: not-found" ] || fail "missing command: last line is not the audit line: $(comment | tail -1)"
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
expect "revert fails the new test: evidence" '[(.revert_check | .test_files, .reverted, .unassigned), (.layers[0].revert | .ran, .reason, .exit != 0)]' \
  '[["tests/value.test.sh"],["value"],["tests/value.test.sh"],true,null,true]'
comment | grep -qx 'Revert check: 1 changed file(s) reverted, 1 test file(s) kept, 1 unassigned.' \
  || fail "revert fails the new test: not in the comment: $(comment)"
recurrence proves
[ "$(git -C "$work/proves/repo" worktree list | wc -l)" -eq 1 ] || fail "proves: revert worktree left behind"
jq -e 'has("test_globs") | not' "$work/proves/repo/stagecrew.json" >/dev/null || fail "proves: the fixture declares test_globs"

value_fixture vacuous '[ -x ./value ]'
tester_on vacuous 1
expect "revert passes the new test: FAIL" '[.verdict, .layers[0].revert.ran, .layers[0].revert.exit]' '["FAIL",true,0]'
expect "revert passes the new test: finding" .findings '[{"verdict":"FAIL","class":"tests-pass-without-change","command":"unassigned"}]'
expect "no passage removed" .outbound_removed 0
recurrence vacuous

# AC: the vacuous case again, its test file under a directory named "copy:", so that the path the
# comment names holds an absolute home-directory path: that passage arrives redacted, and the exit
# stays the vacuous case's 1.
nested=tests/copy:$(printf '/%s/%s' home alice)/value.test.sh
base_repo private-path 'shopt -s nullglob globstar; for t in tests/**/*.test.sh; do bash "$t" || exit 1; done'
write private-path value '#!/usr/bin/env bash' 'echo 1'
on_branch private-path
write private-path value '#!/usr/bin/env bash' 'echo 2'
write private-path "$nested" '#!/usr/bin/env bash' '[ -x ./value ]'
finish private-path
tester_on private-path 1
expect "private path: verdict and removed passages" '[.verdict, .outbound_removed]' '["FAIL",1]'
comment | grep -qF 'tests/copy:[removed: private-path]value.test.sh named by no layer' || fail "private path: not redacted: $(comment)"
! comment | grep -qF "$nested" || fail "private path: posted unredacted: $(comment)"
[ "$(comment | tail -2 | head -1)" = "outbound-check: 1 passages removed (private-path)" ] \
  || fail "private path: the outbound-check line is not above the audit line: $(comment)"
[ "$(comment | tail -1)" = "$audit FAIL, round: 1, class: tests-pass-without-change" ] || fail "private path: last line is not the audit line: $(comment | tail -1)"

base_repo test-only "$run_tests"
on_branch test-only
write test-only tests/more.test.sh '#!/usr/bin/env bash' 'exit 0'
finish test-only
tester_on test-only 0
expect "test-only change: skipped" '[.layers[0].revert.ran, .layers[0].revert.reason, .revert_check.test_files]' \
  '[false,"the branch changes no file other than tests",["tests/more.test.sh"]]'

value_fixture red-branch 'exit 1'
tester_on red-branch 1
expect "failing branch: revert skipped" '.layers[0].revert | [.ran, .reason]' '[false,"smoke fails on the branch"]'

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
expect "revert removes an added file" '[.verdict, .layers[0].revert.ran, .revert_check.reverted, .layers[0].revert.exit != 0]' \
  '["PASS",true,["added"],true]'

# The branch adds ./smoke itself, so the revert run cannot find it.
base_repo unrunnable "$passing"
rm -f "$work/unrunnable/repo/smoke"
on_branch unrunnable
write unrunnable smoke '#!/usr/bin/env bash' "$run_tests"
write unrunnable tests/more.test.sh '#!/usr/bin/env bash' 'exit 0'
finish unrunnable
tester_on unrunnable 0
expect "revert run not found: skipped" '[.verdict, (.layers[0].revert | .ran, .reason), .revert_check.reverted, .layers[0].revert.exit]' \
  '["PASS",false,"the revert run of smoke ended in not-found, which proves nothing",["smoke"],127]'
comment | grep -qF '| skipped, the revert run of smoke ended in not-found, which proves nothing |' \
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

# Usage: layered_repo <name> [<integration-style>]; base_repo whose ./runner <style> <dir> runs each
# <dir>/*.sh and prints TAP lines (tap), a pytest summary (pytest) or nothing countable (none). The
# unit layer runs tests/unit in TAP style, integration tests/integration in <integration-style>
# (pytest by default). ./value prints 1; tests/unit holds one test, tests/integration two.
layered_repo() {
  base_repo "$1" "$passing"
  jq --arg style "${2:-pytest}" '.test_layers = [{name: "unit", command: "./runner tap tests/unit/"},
    {name: "integration", command: "./runner \($style) tests/integration"}]' "$work/$1/repo/stagecrew.json" >"$work/$1/layers.json"
  mv -f "$work/$1/layers.json" "$work/$1/repo/stagecrew.json"
  write "$1" runner '#!/usr/bin/env bash' 'n=0 passed=0 failed=0' \
    'for t in "$2"/*.sh; do' \
    '  n=$((n + 1))' \
    '  if bash "$t"; then passed=$((passed + 1)) result="ok $n"; else failed=$((failed + 1)) result="not ok $n"; fi' \
    '  if [ "$1" = tap ]; then echo "$result"; fi' \
    'done' \
    'if [ "$1" = pytest ]; then echo "==== $passed passed, $failed failed in 0.01s ===="; fi' \
    '[ "$failed" -eq 0 ]'
  write "$1" value '#!/usr/bin/env bash' 'echo 1'
  for path in tests/unit/one.sh tests/integration/one.sh tests/integration/two.sh; do write "$1" "$path" 'exit 0'; done
}
layer() { jq -c --arg n "$1" ".layers[] | select(.name == \$n) | $2" <<<"$out"; }

layered_repo layers
on_branch layers
write layers value '#!/usr/bin/env bash' 'echo 2'
write layers tests/unit/value.sh '[ "$(./value)" = 2 ]'
finish layers
tester_on layers 0
expect "layers: names in order" '[.layers[].name]' '["unit","integration"]'
[ "$(posts)" -eq 1 ] || fail "layers: $(posts) comments posted, want 1"
[ "$(comment | grep -c '^## \[stage:tester\]')" -eq 1 ] || fail "layers: not exactly one verdict line: $(comment)"
expect "layers: counts" '[.layers[] | [.base_count, .branch_count]]' '[[1,2],[2,2]]'
expect "layers: smoke_test not run" '[.commands[].name]' '["syntax_check"]'
expect "layers: assigned by the command's directory" .revert_check.assigned '{"unit":["tests/unit/value.sh"]}'
[ "$(layer unit '.revert | [.ran, .exit]')" = "[true,1]" ] || fail "layers: unit revert: $(layer unit .revert)"
[ "$(layer integration .revert.ran)" = false ] || fail "layers: integration revert ran: $(layer integration .revert)"
comment | grep -qxF '| `unit` | pass | pass | 1 | 2 | exit 1 | '"$(layer unit .seconds)"' |' || fail "layers: unit row: $(comment)"
recurrence layers

layered_repo removed
on_branch removed
rm -f "$work/removed/repo/tests/integration/two.sh"
finish removed
tester_on removed 1
expect "deleted test: finding" .findings '[{"verdict":"FAIL","class":"tests-removed","command":"integration"}]'
expect "deleted test: counts" '[.layers[] | [.base_count, .branch_count]]' '[[1,1],[2,1]]'
comment | grep -qxF 'FAIL `integration`: 2 tests on base, 1 on the branch (-1).' || fail "deleted test: finding line: $(comment)"
recurrence removed

layered_repo uncounted none
on_branch uncounted
write uncounted value '#!/usr/bin/env bash' 'echo 2'
finish uncounted
tester_on uncounted 0
expect "unknown count: null" '[.layers[].branch_count]' '[1,null]'
comment | grep -qF '| `integration` | pass | pass | unknown | unknown |' || fail "unknown count: cell: $(comment)"

# The branch's runner drops the duration that the pytest rule needs: a known base count against an
# unknown branch count is no tests-removed.
layered_repo uncounted-branch
on_branch uncounted-branch
sed -i 's/ in 0.01s / /' "$work/uncounted-branch/repo/runner"
finish uncounted-branch
tester_on uncounted-branch 0
expect "unknown branch count: counts" '[.layers[] | select(.name == "integration") | [.base_count, .branch_count]]' '[[2,null]]'
expect "unknown branch count: no finding" .findings '[]'

layered_repo vacuous-layer
on_branch vacuous-layer
write vacuous-layer value '#!/usr/bin/env bash' 'echo 2'
write vacuous-layer tests/integration/value.sh '[ -x ./value ]'
finish vacuous-layer
tester_on vacuous-layer 1
expect "layer passes reverted: finding" .findings '[{"verdict":"FAIL","class":"tests-pass-without-change","command":"integration"}]'
expect "layer passes reverted: unit not run" '[.layers[].revert.ran]' '[false,true]'
jq -e 'has("test_globs") | not' "$work/vacuous-layer/repo/stagecrew.json" >/dev/null || fail "vacuous-layer: declares test_globs"
jq -e '.standards | has("test_globs") | not' "$work/vacuous-layer/config.json" >/dev/null || fail "vacuous-layer: config has test_globs"
recurrence vacuous-layer

layered_repo unnamed
on_branch unnamed
write unnamed value '#!/usr/bin/env bash' 'echo 2'
write unnamed tests/unit/one.sh '[ "$(./value)" = 2 ]'
write unnamed tests/value.test.sh 'exit 0'
finish unnamed
tester_on unnamed 0
expect "unassigned file: no vacuous finding" '[.findings[] | select(.class == "tests-pass-without-change")]' '[]'
expect "unassigned file: every layer ran" '[.revert_check.unassigned, [.layers[].revert | [.ran, .exit]]]' \
  '[["tests/value.test.sh"],[[true,1],[true,0]]]'

# One layer per count rule, each printing a canned runner output; the last matching line counts,
# and tests/run's rule decides over the TAP line in the same output. dotnet test's summaries are
# added over all test projects instead.
base_repo formats "$passing"
write formats out/vstest.txt \
  'Passed!  - Failed:     0, Passed:    12, Skipped:     0, Total:    12, Duration: 41 ms - App.Tests.dll (net8.0)' \
  'Failed!  - Failed:     1, Passed:     4, Skipped:     0, Total:     5, Duration: 9 ms - Lib.Tests.dll (net8.0)'
write formats out/mtp.txt 'Test run summary: Passed! - bin/Debug/net8.0/App.Tests.dll (net8.0|x64)' \
  '  total: 9' '  failed: 0' '  succeeded: 9' '  skipped: 0' '  duration: 1s 204ms'
write formats out/run.txt 'tests: 9 passed, 0 failed' 'ok 1' 'tests: 3 passed, 1 failed'
write formats out/jest.txt 'Tests:       1 failed, 2 passed, 3 total'
write formats out/vitest.txt '      Tests  4 passed (4)'
write formats out/pytest.txt '===== 5 passed, 2 failed in 0.12s ====='
write formats out/go.txt '=== RUN   TestA' '--- PASS: TestA (0.00s)' '    --- FAIL: TestB/sub (0.00s)' '--- FAIL: TestB (0.00s)'
write formats out/tap.txt '1..3' 'ok 1' 'not ok 2' 'ok 3 - last'
jq '.test_layers = ([("run", "jest", "vitest", "pytest", "go", "tap", "vstest", "mtp") | {name: ., command: "cat out/\(.).txt"}])' \
  "$work/formats/repo/stagecrew.json" >"$work/formats/layers.json"
mv -f "$work/formats/layers.json" "$work/formats/repo/stagecrew.json"
on_branch formats
finish formats
tester_on formats 0
expect "count rules, dotnet test's VSTest 12 + 5 and Microsoft.Testing.Platform 9" \
  '[.layers[] | [.base_count, .branch_count]]' '[[4,4],[3,3],[4,4],[7,7],[3,3],[3,3],[17,17],[9,9]]'

# The same fixture with the implicit smoke layer and with it declared: outputs equal but for seconds.
for name in implicit explicit; do
  base_repo "$name" "$run_tests"
  if [ "$name" = explicit ]; then
    jq '.test_layers = [{name: "smoke", command: .smoke_test}]' "$work/$name/repo/stagecrew.json" >"$work/$name/layers.json"
    mv -f "$work/$name/layers.json" "$work/$name/repo/stagecrew.json"
  fi
  write "$name" value '#!/usr/bin/env bash' 'echo 1'
  on_branch "$name"
  write "$name" value '#!/usr/bin/env bash' 'echo 2'
  write "$name" tests/value.test.sh '#!/usr/bin/env bash' '[ "$(./value)" = 2 ]'
  finish "$name"
  tester_on "$name" 0
  printf '%s\n' "$out" | jq -c 'walk(if type == "object" then del(.seconds) else . end)' >"$work/$name/out.json"
done
jq -e '.layers[0].name == "smoke" and .layers[0].revert.ran' "$work/implicit/out.json" >/dev/null \
  || fail "implicit layer: not a ran smoke layer: $(cat "$work/implicit/out.json")"
cmp -s "$work/implicit/out.json" "$work/explicit/out.json" \
  || fail "implicit and declared smoke layer differ: $(cat "$work/implicit/out.json") vs $(cat "$work/explicit/out.json")"

# Usage: rules_fixture <name> <rules-json>; base_repo passing on both refs whose stagecrew.json
# carries <rules-json> as rules, left uncommitted on dev.
rules_fixture() {
  base_repo "$1" "$passing"
  jq --argjson rules "$2" '.rules = $rules' "$work/$1/repo/stagecrew.json" >"$work/$1/rules.json"
  mv -f "$work/$1/rules.json" "$work/$1/repo/stagecrew.json"
}
row() { jq -c --arg r "$1" ".rules[] | select(.rule == \$r) | $2" <<<"$out"; }

# AC: a rule check passing on both refs, one failing on both (recorded, verdict PASS), two rules
# sharing one check (run once per ref, both rows filled) and a check "none" entry (listed with its
# reason, not run).
rules_fixture rules '[{"rule": "Holds", "check": "./rules/hold"},
  {"rule": "Already broken", "check": "./rules/broken"},
  {"rule": "Shared one", "check": "./rules/shared"}, {"rule": "Shared two", "check": "./rules/shared"},
  {"rule": "Judged", "check": "none", "reason": "no tool can tell"}]'
write rules rules/hold '#!/usr/bin/env bash' 'exit 0'
write rules rules/broken '#!/usr/bin/env bash' 'exit 1'
write rules rules/shared '#!/usr/bin/env bash' "echo run >>'$work/rules/shared.runs'"
on_branch rules
finish rules
tester_on rules 0
expect "rules: verdict, findings and exits" '[.verdict, .findings, [.rules[] | [.rule, .base_exit, .branch_exit]]]' \
  '["PASS",[],[["Holds",0,0],["Already broken",1,1],["Shared one",0,0],["Shared two",0,0]]]'
expect "rules: seconds" '[.rules[].seconds | type] | unique' '["number"]'
[ "$(wc -l <"$work/rules/shared.runs")" -eq 2 ] \
  || fail "rules: the shared check ran $(wc -l <"$work/rules/shared.runs") times, want once per ref"
[ "$(row 'Shared one' 'del(.rule)')" = "$(row 'Shared two' 'del(.rule)')" ] || fail "rules: shared rows differ: $out"
for line in '| rule | base | branch | result |' '| Holds | pass | pass | held |' \
  '| Already broken | exit 1 | exit 1 | already failing on base |' '| Shared one | pass | pass | held |' \
  '| Shared two | pass | pass | held |' 'not checked by script: Judged (no tool can tell)'; do
  comment | grep -qxF "$line" || fail "rules: comment lacks '$line': $(comment)"
done
[ "$(comment | grep -n -e '^| Shared two ' -e '^not checked by script: Judged' | cut -d: -f1 | sort -n | head -1)" \
  = "$(comment | grep -n '^| Shared two ' | cut -d: -f1)" ] || fail "rules: the unchecked rule is not below the table: $(comment)"
! comment | grep -q '^| Judged ' || fail "rules: the unchecked rule has a table row: $(comment)"
recurrence rules

# AC: a rule check failing only on the branch: FAIL with class rule-fails, its table row and a
# recurrence line.
rules_fixture rule-broken '[{"rule": "Gate | kept", "check": "./rules/gate"}]'
write rule-broken rules/gate '#!/usr/bin/env bash' 'exit 0'
on_branch rule-broken
write rule-broken rules/gate '#!/usr/bin/env bash' 'exit 1'
finish rule-broken
tester_on rule-broken 1
expect "rule fails on the branch: verdict and finding" '[.verdict, .findings]' \
  '["FAIL",[{"verdict":"FAIL","class":"rule-fails","rule":"Gate | kept"}]]'
comment | grep -qxF '| Gate \| kept | pass | exit 1 | FAIL |' || fail "rule fails on the branch: row: $(comment)"
comment | grep -A1 -xF 'FAIL rule "Gate | kept": pass on base, exit 1 on the branch.' | tail -1 \
  | grep -qxF 'recurrence: tester/rule-fails' || fail "rule fails on the branch: finding and recurrence lines: $(comment)"
recurrence rule-broken

# Usage: permission_fixture <file> <role>:<push>; the permission response GitHub gives for a login:
# its role name and whether it may push; <push> "none" leaves out .user.permissions.
permission_fixture() {
  jq -n --arg r "${2%:*}" --arg p "${2##*:}" '{role_name: $r, user: {login: "login"}}
    | if $p == "none" then . else .user.permissions = {push: ($p == "true")} end' >"$1"
}

# Usage: criteria_fixture <name> <author> <editor> <criterion>...; a fixture passing on base and branch
# whose stub issue has the criteria from line 3 of its body, an author with <author> and a last editor
# with <editor> (each <role>:<push>, see permission_fixture), none when empty.
criteria_fixture() {
  local dir=$work/$1 author_role=$2 editor_role=$3 body
  local permission=$work/$1/api/repos/{owner}/{repo}/collaborators
  fixture "$1" "$passing" "$passing"
  shift 3
  body=$(printf '## Acceptance Criteria\n\n'; printf -- '- [ ] %s\n' "$@")
  mkdir -p "$permission/author-login" "$permission/editor-login"
  jq -n --arg body "$body" --arg editor "$editor_role" '{data: {repository: {issue: {body: $body,
    author: {login: "author-login"}, editor: (if $editor == "" then null else {login: "editor-login"} end)}}}}' \
    >"$dir/api/graphql.json"
  permission_fixture "$permission/author-login/permission.json" "$author_role"
  [ -z "$editor_role" ] || permission_fixture "$permission/editor-login/permission.json" "$editor_role"
}

# AC: a met and an unmet machine criterion.
criteria_fixture criteria write:true admin:true 'machine: `echo 2` → prints `2`' 'machine: `echo 2` → exit 1' \
  'machine: `echo a b c` → contains `b c`'
tester_on criteria 1
expect "machine criteria: verdict and criteria" '[.verdict, .criteria, .criteria_skipped]' \
  '["FAIL",[{"line":3,"ok":true,"exit":0},{"line":4,"ok":false,"exit":0},{"line":5,"ok":true,"exit":0}],null]'
expect "machine criteria: finding" .findings '[{"verdict":"FAIL","class":"criterion-fails","line":4}]'
comment | grep -qxF '| 3 | `echo 2` | prints `2` | met |' || fail "machine criteria: met row: $(comment)"
comment | grep -qxF '| 4 | `echo 2` | exit 1 | not met |' || fail "machine criteria: unmet row: $(comment)"
comment | grep -A1 -xF 'FAIL machine criterion on line 4: `echo 2` → exit 1: not met, exit 0.' \
  | tail -1 | grep -qxF 'recurrence: tester/criterion-fails' || fail "machine criteria: finding and recurrence lines: $(comment)"
recurrence criteria

# AC: an author whose push is true under a custom role name: the criteria run.
criteria_fixture criteria-met release-manager:true '' 'machine: `echo 2` → prints `2`'
tester_on criteria-met 0
expect "AC: push under a custom role: verdict" '[.verdict, .criteria, .findings, .criteria_skipped]' \
  '["PASS",[{"line":3,"ok":true,"exit":0}],[],null]'
comment | grep -qxF '| 3 | `echo 2` | prints `2` | met |' || fail "AC: push under a custom role: row: $(comment)"

# A criterion command that cannot be invoked is an ERROR, which outranks the unmet criterion.
criteria_fixture criteria-missing write:true write:true 'machine: `no-such-command-anywhere` → exit 0' 'machine: `true` → exit 1'
tester_on criteria-missing 2
expect "criterion not found: findings" .findings \
  '[{"verdict":"ERROR","class":"not-found","line":3},{"verdict":"FAIL","class":"criterion-fails","line":4}]'
recurrence criteria-missing

# AC: the author, then the last editor, has push false, then a response without push: nothing runs
# and the verdict is unchanged.
for who in author editor unreadable; do
  case $who in
    author) roles=(read:false write:true) reason='the author author-login has no push permission (role read)' ;;
    editor) roles=(admin:true triage:false) reason='the last editor editor-login has no push permission (role triage)' ;;
    *) roles=(write:none '') reason='the permission of the author author-login cannot be read' ;;
  esac
  criteria_fixture "untrusted-$who" "${roles[@]}" 'machine: `touch ran; exit 0` → exit 1'
  tester_on "untrusted-$who" 0
  [ ! -e "$work/untrusted-$who/repo/ran" ] || fail "untrusted $who: a criterion ran"
  expect "untrusted $who: verdict, criteria and reason" '[.verdict, .criteria, .findings, .criteria_skipped]' \
    "[\"PASS\",[],[],\"$reason\"]"
  comment | grep -qxF "machine criteria not run: issue text not from a collaborator: $reason." \
    || fail "untrusted $who: skip not in the comment: $(comment)"
done

grep -qF '`tests-removed`' "$root/skills/work-issue/stages/tester.md" || fail "the fallback brief does not name tests-removed"

# Usage: reconfigure <name> <jq-filter>; applies the filter to stagecrew.json of the fixture <name>.
reconfigure() {
  jq "$2" "$work/$1/repo/stagecrew.json" >"$work/$1/edited.json"
  mv -f "$work/$1/edited.json" "$work/$1/repo/stagecrew.json"
}

# AC: a branch that adds a layer with a new test file: PASS, the layer is from the branch and its
# revert check runs.
layered_repo add-layer
on_branch add-layer
reconfigure add-layer '.test_layers += [{name: "extra", command: "./runner tap tests/extra"}]'
write add-layer value '#!/usr/bin/env bash' 'echo 2'
write add-layer tests/extra/value.sh '[ "$(./value)" = 2 ]'
finish add-layer
tester_on add-layer 0
expect "added layer: verdict and layers" '[.verdict, [.layers[] | [.name, .from_branch]]]' \
  '["PASS",[["unit",false],["integration",false],["extra",true]]]'
expect "added layer: revert check" '[.revert_check.assigned, (.layers[] | select(.name == "extra") | .revert | [.ran, .exit != 0])]' \
  '[{"extra":["tests/extra/value.sh"]},[true,true]]'
comment | grep -qF '| `extra` (from the branch) | exit 1 | pass |' || fail "added layer: row not marked: $(comment)"
recurrence add-layer

# AC: a branch that adds the new test to an existing layer's command: PASS, the changed layer runs
# beside the base one under its own name.
base_repo extended "$passing"
reconfigure extended '.test_layers = [{name: "unit", command: "bash tests/a.test.sh"}]'
write extended tests/a.test.sh 'exit 0'
write extended value '#!/usr/bin/env bash' 'echo 1'
on_branch extended
reconfigure extended '.test_layers[0].command += " && bash tests/b.test.sh"'
write extended value '#!/usr/bin/env bash' 'echo 2'
write extended tests/b.test.sh '[ "$(./value)" = 2 ]'
finish extended
tester_on extended 0
expect "extended command: verdict and layers" '[.verdict, [.layers[] | [.name, .from_branch, .base_exit != 0, .branch_exit]]]' \
  '["PASS",[["unit",false,false,0],["unit (branch)",true,true,0]]]'
expect "extended command: revert check" '[.revert_check.assigned, [.layers[].revert | [.ran, .exit]]]' \
  '[{"unit (branch)":["tests/b.test.sh"]},[[false,null],[true,1]]]'

# AC: a branch that removes a layer of the base configuration: the layer still runs on the branch,
# where its test now fails.
layered_repo drop-layer
on_branch drop-layer
reconfigure drop-layer '.test_layers |= map(select(.name == "unit"))'
write drop-layer tests/integration/two.sh 'exit 1'
finish drop-layer
tester_on drop-layer 1
expect "removed layer: layers" '[.layers[] | [.name, .from_branch, .branch_exit]]' '[["unit",false,0],["integration",false,1]]'
expect "removed layer: finding" .findings '[{"verdict":"FAIL","class":"command-fails","command":"integration"}]'

# AC: a branch that changes a layer's command so that it passes without testing anything while the
# base layer fails on the branch: FAIL.
base_repo weakened "$passing"
on_branch weakened
write weakened smoke '#!/usr/bin/env bash' "$failing"
reconfigure weakened '.smoke_test = "true"'
finish weakened
tester_on weakened 1
expect "weakened command: layers and findings" '[[.layers[] | [.name, .from_branch, .branch_exit]], .findings]' \
  '[[["smoke",false,1],["smoke (branch)",true,0]],[{"verdict":"FAIL","class":"command-fails","command":"smoke"}]]'
comment | grep -qF '| `smoke (branch)` (from the branch) | pass | pass |' || fail "weakened command: row: $(comment)"

# AC: identical commands run once: the branch keeps syntax_check and the rule's check, renames the
# rule and declares the default layer under another name; a new rule with check "none" is listed.
base_repo identical "$passing"
write identical check '#!/usr/bin/env bash' "echo run >>'$work/identical/check.runs'"
reconfigure identical '.rules = [{rule: "Holds", check: "./check"}]'
on_branch identical
reconfigure identical '.rules = [{rule: "Holds still", check: "./check"}, {rule: "Judged", check: "none", reason: "by hand"}]
  | .test_layers = [{name: "renamed", command: "./smoke"}]'
finish identical
tester_on identical 0
expect "identical commands: entries" '[[.commands[], .layers[] | [.name, .from_branch]], [.rules[] | [.rule, .from_branch]]]' \
  '[[["syntax_check",false],["smoke",false]],[["Holds",false]]]'
[ "$(wc -l <"$work/identical/check.runs")" -eq 4 ] \
  || fail "identical commands: ./check ran $(wc -l <"$work/identical/check.runs") times, want once per ref as command and as rule"
comment | grep -qxF 'not checked by script: Judged (from the branch) (by hand)' || fail "identical commands: unchecked rule: $(comment)"

# AC: a branch with an invalid stagecrew.json: FAIL with config-invalid naming the entry, nothing runs.
base_repo invalid "touch '$work/invalid/ran'"
on_branch invalid
reconfigure invalid '.test_layers = [{name: "Bad Name", command: "./smoke"}]'
finish invalid
tester_on invalid 1
problem='test_layers: name "Bad Name" does not match ^[a-z][a-z0-9_-]*$'
expect "invalid config: output" '[.verdict, .commands, .rules, .layers, .revert_check, .criteria, .criteria_skipped]' \
  '["FAIL",[],[],[],null,[],"config-invalid"]'
expect "invalid config: finding" .findings "[{\"verdict\":\"FAIL\",\"class\":\"config-invalid\",\"problems\":[$(jq -n --arg p "$problem" '$p')]}]"
[ ! -e "$work/invalid/ran" ] || fail "invalid config: a layer ran"
comment | grep -qxF "FAIL \`stagecrew.json\` on the branch: $problem." || fail "invalid config: finding line: $(comment)"
recurrence invalid

base_repo no-config "$passing"
on_branch no-config
git -C "$work/no-config/repo" rm --quiet stagecrew.json
finish no-config
tester_on no-config 1
expect "no config on the branch: finding" '.findings[] | [.class, (.problems | length), (.problems[0] | contains("no stagecrew.json"))]' \
  '["config-invalid",1,true]'

base_repo bad-base "$passing"
reconfigure bad-base 'del(.syntax_check)'
commit "$work/bad-base/repo" base
git -C "$work/bad-base/repo" checkout --quiet -b "feature/case-$issue"
reconfigure bad-base '.syntax_check = "./check"'
"$root/scripts/config-check" "$work/bad-base/repo" >"$work/bad-base/config.json"
finish bad-base
tester_on bad-base 3
[[ $err == *"scripts/config-check fails on $base"* ]] || fail "invalid config on base: stderr: $err"
[ "$(posts)" -eq 0 ] || fail "invalid config on base: posted"

# AC: a branch that changes syntax_check: both run, the branch one named "syntax_check (branch)".
base_repo new-check "$passing"
on_branch new-check
reconfigure new-check '.syntax_check = "bash check"'
finish new-check
tester_on new-check 0
expect "changed syntax_check: commands" '[.commands[] | [.name, .from_branch, .base_exit, .branch_exit]]' \
  '[["syntax_check",false,0,0],["syntax_check (branch)",true,0,0]]'
comment | grep -qxF '| `syntax_check (branch)` (from the branch) | pass | pass | '"$(jq '.commands[1].seconds' <<<"$out")"' |' \
  || fail "changed syntax_check: row: $(comment)"

# Usage: smells_fixture <name> <jq-filter>; base_repo passing on both refs, its stagecrew.json edited
# by <jq-filter> and long.sh committed on dev; the branch grows long.sh to ten lines, adds noted.sh
# with one comment in three lines and history.sh with one comment naming an issue in a code span in
# eight lines.
smells_fixture() {
  base_repo "$1" "$passing"
  reconfigure "$1" "$2"
  write "$1" long.sh '#!/usr/bin/env bash' 'a=x'
  on_branch "$1"
  write "$1" long.sh '#!/usr/bin/env bash' 'a=x' 'b=x' 'c=x' 'd=x' 'e=x' 'f=x' 'g=x' 'h=x' 'i=x'
  write "$1" noted.sh '#!/usr/bin/env bash' '# what it does' 'a=x'
  write "$1" history.sh '#!/usr/bin/env bash' 'a=x' '# see `#12`' 'b=x' 'c=x' 'd=x' 'e=x' 'f=x'
  finish "$1"
}

# AC: with max_comment_percent set, a comment-ratio and a history finding of scripts/diff-smells are
# a FAIL with class comment-ratio and comment-history; a file-length finding is a FAIL with class
# file-length.
smells_fixture smells '.max_comment_percent = 15 | .max_file_lines = 8'
tester_on smells 1
expect "diff-smells: findings" .findings '[{"verdict":"FAIL","class":"comment-history","file":"history.sh","line":3,"detail":"#12 in: # see `#12`"},{"verdict":"FAIL","class":"file-length","file":"long.sh","line":null,"detail":"10 lines at head, 2 at base, limit 8"},{"verdict":"FAIL","class":"comment-ratio","file":"noted.sh","line":null,"detail":"33.3 % at head, 0.0 % at base, limit 15 %"}]'
expect "diff-smells: output" '[.diff_smells.ran, [.diff_smells.findings[] | [.file, .kind]]]' \
  '[true,[["history.sh","history"],["long.sh","file-length"],["noted.sh","comment-ratio"]]]'
for line in 'FAIL `history.sh` line 3: `` #12 in: # see `#12` ``.' 'FAIL `long.sh`: `10 lines at head, 2 at base, limit 8`.' \
  'FAIL `noted.sh`: `33.3 % at head, 0.0 % at base, limit 15 %`.'; do
  comment | grep -qxF "$line" || fail "diff-smells: comment lacks '$line': $(comment)"
done
recurrence smells

# AC: without max_comment_percent, a history or comment-ratio finding is no FAIL.
smells_fixture smells-unlimited .
tester_on smells-unlimited 0
expect "diff-smells without max_comment_percent" '[.verdict, .findings, .diff_smells]' '["PASS",[],{"ran":true,"findings":[]}]'

# AC: a branch that removes max_comment_percent set on the base and adds a comment over the limit:
# FAIL with class comment-ratio, the base's limit applying.
base_repo smells-dropped "$passing"
reconfigure smells-dropped '.max_comment_percent = 15'
on_branch smells-dropped
reconfigure smells-dropped 'del(.max_comment_percent)'
write smells-dropped noted.sh '#!/usr/bin/env bash' '# what it does' 'a=x'
finish smells-dropped
tester_on smells-dropped 1
expect "dropped max_comment_percent: findings" .findings \
  '[{"verdict":"FAIL","class":"comment-ratio","file":"noted.sh","line":null,"detail":"33.3 % at head, 0.0 % at base, limit 15 %"}]'
recurrence smells-dropped

# AC: scripts/diff-smells unavailable, here because git diff refuses the repository's configuration:
# its stderr line is in the comment and its findings count for nothing.
smells_fixture smells-unavailable '.max_comment_percent = 15 | .max_file_lines = 8'
git -C "$work/smells-unavailable/repo" config diff.algorithm unknown
tester_on smells-unavailable 0
expect "diff-smells unavailable: output" '[.verdict, .findings, .diff_smells]' '["PASS",[],{"ran":false,"findings":[]}]'
comment | grep -qx 'diff-smells: unavailable — diff-smells: unavailable: git diff [0-9a-f]*\.\.\.[0-9a-f]* failed' \
  || fail "diff-smells unavailable: no unavailable line: $(comment)"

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

jq '.standards.test_layers[0].command = ""' "$work/no-base/config.json" >"$work/no-base/empty.json"
run "empty layer command" 3 "$tester" "$work/no-base/repo" --run "$work/no-base/run.json" --config "$work/no-base/empty.json"
[[ $err == *"empty command: smoke"* ]] || fail "empty layer command: stderr: $err"
jq 'del(.standards.test_layers)' "$work/no-base/config.json" >"$work/no-base/no-layers.json"
run "no test_layers" 3 "$tester" "$work/no-base/repo" --run "$work/no-base/run.json" --config "$work/no-base/no-layers.json"
[[ $err == *"no test_layers"* ]] || fail "no test_layers: stderr: $err"
jq 'del(.round)' "$work/no-base/run.json" >"$work/no-base/no-round.json"
run "no round" 3 "$tester" "$work/no-base/repo" --run "$work/no-base/no-round.json" --config "$work/no-base/config.json"
[[ $err == *"no round in"* ]] || fail "no round: stderr: $err"
[ "$(posts)" -eq 0 ] || fail "no round: posted"

rm -f "$GH_STUB_DIR/issue.json"
tester_on no-base 3
[[ $err == *"comment not posted"* ]] || fail "post failure: stderr: $err"
[ -z "$out" ] || fail "post failure: stdout: $out"
run "usage" 3 "$tester" "$work/no-base/repo" --run "$work/no-base/run.json"

[ "$failures" -eq 0 ] && echo "tester: all passed"
exit $((failures > 0))
