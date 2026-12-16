#!/usr/bin/env bash
# Usage: tests/spec-check.test.sh
# Runs scripts/spec-check on issue bodies against a fixture repository with a workflow, built at
# runtime, and against tests/stubs/gh; checks skills/create-issue/template.md against this
# repository and the fixed sentences of skills/create-issue/SKILL.md.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
check=$root/scripts/spec-check
create_skill=$root/skills/create-issue/SKILL.md
template=$root/skills/create-issue/template.md
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
export TMPDIR=$work/tmp
mkdir -p "$TMPDIR" "$work/bin"
export GIT_AUTHOR_NAME=Test GIT_COMMITTER_NAME=Test GIT_AUTHOR_EMAIL=1+test@users.noreply.github.com GIT_COMMITTER_EMAIL=1+test@users.noreply.github.com
failures=0
unavailable_prefix='spec-check: unavailable: '
sections='[.gaps[].section]'
plan_lines='[.gaps[] | select(.section == "Test Plan") | .line]'
slug=example/project
issue=7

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

# Usage: one_line <name>; the last run printed nothing on stdout and one unavailable line on stderr.
one_line() {
  [ -z "$out" ] || fail "$1: stdout $out"
  [ "$(wc -l <"$work/stderr")" -eq 1 ] && [[ $err == "$unavailable_prefix"* ]] ||
    fail "$1: stderr is not one unavailable line: $err"
}

# Usage: copy <name>; prints the path of a new copy of the clean body.
copy() { cp -f "$clean" "$work/$1.md" && echo "$work/$1.md"; }

# Usage: replace <file> <section-name> [<line>...]; replaces the content of that section in <file>.
replace() {
  local file=$1 name=$2
  shift 2
  awk -v name="$name" -v repl="$(printf '%s\n' "$@")" '
    /^## / { skip = ($0 == "## " name); print; if (skip) print repl; next }
    !skip' "$file" >"$file.new"
  mv -f "$file.new" "$file"
}

# Usage: drop <file> <section-name>; deletes that section, its heading included, from <file>.
drop() {
  awk -v name="$2" '/^## / { skip = ($0 == "## " name) } !skip' "$1" >"$1.new"
  mv -f "$1.new" "$1"
}

repo=$work/repo
clean=$work/clean.md
no_config=$work/no-config
git init --quiet "$repo"
mkdir -p "$repo/tests/sub" "$repo/scripts" "$repo/.github/workflows"
jq '.test_layers = [{name: "unit", command: "tests/run"}, {name: "integration", command: "tests/integration"}]' \
  "$root/stagecrew.json" >"$repo/stagecrew.json"
for f in tests/test_gates_part3.py tests/test_gaps.py tests/test_a.py tests/tz.py tests/zzz.py tests/sub/test_gates.py scripts/build; do
  : >"$repo/$f"
done
printf '%s\n' 'name: ci' 'on: push' 'jobs:' '  test:' '    runs-on: ubuntu-latest' '  lint:' '    runs-on: ubuntu-latest' \
  >"$repo/.github/workflows/ci.yml"
git -C "$repo" add -A
git -C "$repo" commit --quiet -m fixture

printf '%s\n' '## Idea' '' 'An idea.' '' '## Spec' '' '1. A spec.' '' '## Acceptance Criteria' '' \
  '- [ ] `scripts/build` exits 0' '- [x] `tests/run` passes' '' '## Files to Touch' '' '### New' '- `scripts/fresh`' '' \
  '### Changed' '- `scripts/build`, `tests/` and `tests/sub`' '' '## Test Plan' '' \
  '- `tests/test_gaps.py`: run by `tests/run`.' '- A note without a file.' '' \
  '## Out of Scope' '' '- Anything else.' >"$clean"

run clean 0 "$check" "$repo" --body-file "$clean"
expect clean .gaps '[]'
expect clean-untagged .criteria '[{"line":11,"kind":"judgment"},{"line":12,"kind":"judgment"}]'

file=$(copy kinds)
replace "$file" 'Acceptance Criteria' \
  '- [ ] machine: `scripts/build` → exit 0' \
  '- [x] machine: `jq -r .version stagecrew.json` → prints `1.0.0`' \
  '- [ ] machine:`tests/run && tests/lint` → contains `all passed`' \
  '- [ ] test: `tests/a.test.sh` covers the parser, in layer `unit`' \
  '- [ ] judgment: The output reads well.' \
  '- [ ] An untagged line.' \
  '- [ ] machine: `scripts/build` exits 0' \
  '- [ ] machine: scripts/build → exit 0' \
  '- [ ] machine: `scripts/build` `tests/run` → exit 0' \
  '- [ ] machine: `scripts/build` → returns `0`' \
  '- [ ] test: `tests/a.test.sh` in layer `e2e`' \
  '- [ ] test: `scripts/build` in layer `unit`'
run kinds 2 "$check" "$repo" --body-file "$file"
first=$(grep -n -m1 'machine: `scripts/build` → exit 0' "$file" | cut -d: -f1)
expect kinds '[.criteria[].kind]' \
  '["machine","machine","machine","test","judgment","judgment","machine","machine","machine","machine","test","test"]'
expect kinds-lines '[.criteria[].line]' "[$(seq -s, "$first" $((first + 11)))]"
expect kinds-gaps '[.gaps[] | [.line - '"$first"', .problem]]' \
  '[[6,"machine criterion has no →"],[7,"machine criterion has no single backticked command before →"],[8,"machine criterion has no single backticked command before →"],[9,"machine criterion expects neither exit <n>, prints `<text>` nor contains `<text>`"],[10,"test criterion names no layer of test_layers"],[11,"test criterion names no test file first: scripts/build"]]'

run template 0 "$check" "$root" --body-file "$template"
expect template '[.criteria[].kind] | unique' '["judgment","machine","test"]'

file=$(copy no-plan)
replace "$file" 'Files to Touch' '- `tests/test_gates.py`'
drop "$file" 'Test Plan'
run sections 2 "$check" "$repo" --body-file "$file"
expect sections "$sections | index(\"Test Plan\") != null and index(\"Files to Touch\") != null" true
expect sections "$plan_lines" '[null]'

file=$(copy nearest)
replace "$file" 'Files to Touch' '- `tests/test_gates.py`' '- `tests/test_b.py`' '- `docs/guide.md`' '### New' '- `docs/new.md`'
run nearest 2 "$check" "$repo" --body-file "$file"
expect nearest '.gaps[0].proposals[0]' '"tests/test_gates_part3.py"'
expect nearest '.gaps[0].proposals' '["tests/test_gates_part3.py","tests/test_gaps.py","tests/test_a.py"]'
expect nearest-ties '.gaps[1].proposals' '["tests/test_a.py","tests/test_gaps.py","tests/test_gates_part3.py"]'
expect nearest-none '[.gaps[2].problem, .gaps[2].proposals]' '["not tracked and not under ### New: docs/guide.md",[]]'
expect nearest-new '.gaps | length' 3

file=$(copy minimum)
replace "$file" 'Files to Touch' '- `scripts/zap`'
run minimum 2 "$check" "$repo" --body-file "$file"
expect minimum '[.gaps[] | [.problem, .proposals]]' '[["not tracked and not under ### New: scripts/zap",[]]]'

file=$(copy empty-path)
replace "$file" 'Files to Touch' '- `/`' '- `./`'
run empty-path 2 "$check" "$repo" --body-file "$file"
expect empty-path '[.gaps[] | [.section, .problem]]' '[["Files to Touch","empty path"],["Files to Touch","empty path"]]'

file=$(copy new-prefix)
replace "$file" 'Files to Touch' '### New (only if needed)' '- `docs/new.md`' '### Changed (only if needed)' '- `docs/gone.md`' \
  '### Newer' '- `docs/newer.md`'
run new-prefix 2 "$check" "$repo" --body-file "$file"
expect new-prefix '[.gaps[].problem]' \
  '["not tracked and not under ### New: docs/gone.md","not tracked and not under ### New: docs/newer.md"]'

file=$(copy plan)
replace "$file" 'Test Plan' \
  '- `tests/a.test.sh`: run it.' \
  '- `tests/a.test.sh`: run in layer `unit`.' \
  '- `tests/a.test.sh`: run by `tests/integration`.' \
  '- `tests/a.test.sh`: run in CI job `test`.' \
  '- `tests/a.test.sh`: run in CI job `deploy`.' \
  '- `src/thing_test.go`: Manual verification by the owner.' \
  '- `scripts/build`: no test file first, `tests/a.test.sh` second.' \
  '- `lib/test_x.py`: run in layer unit, not backticked.'
run plan 2 "$check" "$repo" --body-file "$file"
first=$(grep -n -m1 'run it' "$file" | cut -d: -f1)
expect plan "$plan_lines" "[$first,$((first + 4)),$((first + 7))]"
expect plan-sections "$sections | unique" '["Test Plan"]'

file=$(copy structure)
replace "$file" 'Acceptance Criteria' '- [ ] `scripts/build` exits 0' 'a wrapped line' '* [ ] another list' '```' '## Spec' '```'
replace "$file" Idea
run structure 2 "$check" "$repo" --body-file "$file"
expect structure '[.gaps[] | [.section, .problem]]' \
  '[["Idea","empty section"],["Acceptance Criteria","not a checkbox line"],["Acceptance Criteria","not a checkbox line"],["Acceptance Criteria","not a checkbox line"],["Acceptance Criteria","not a checkbox line"],["Acceptance Criteria","not a checkbox line"]]'

values=$work/empty-values
cp -a "$repo" "$values"
printf '%s\n' 'jobs:' '  ::' '  test:' >"$values/.github/workflows/odd.yml"
jq 'del(.test_layers) | .smoke_test = "make smoke"' "$root/stagecrew.json" >"$values/stagecrew.json"
file=$(copy empty-job)
replace "$file" 'Test Plan' '- `tests/test_gaps.py`: run in layer `smoke`.' '- `tests/test_a.py`: run in CI job `test`.' \
  '- `tests/tz.py`: run by `tests/run`.'
run empty-job 2 "$check" "$values" --body-file "$file"
expect empty-job '[.gaps[].problem | startswith("test file tests/tz.py ")]' '[true]'
jq 'del(.test_layers) | .smoke_test = ""' "$root/stagecrew.json" >"$values/stagecrew.json"
run empty-smoke 3 "$check" "$values" --body-file "$file"
one_line empty-smoke
jq '.test_layers = [{name: "unit", command: "tests/run\n"}]' "$root/stagecrew.json" >"$values/stagecrew.json"
run newline-command 0 "$check" "$values" --body-file "$clean"

ln -s "$root/tests/stubs/gh" "$work/bin/gh"
export GH_STUB_DIR=$work/gh
mkdir -p "$GH_STUB_DIR"
jq -Rs '{body: ., labels: [], comments: []}' "$clean" >"$GH_STUB_DIR/issue.json"
PATH="$work/bin:$PATH" run issue 0 "$check" "$repo" --issue "$slug" "$issue"
expect issue .gaps '[]'
grep -qxF "issue view $issue --repo $slug --json body" "$GH_STUB_DIR/calls" || fail "issue: no gh issue view: $(cat "$GH_STUB_DIR/calls")"

rm -f "$GH_STUB_DIR/issue.json"
PATH="$work/bin:$PATH" run issue-unreadable 3 "$check" "$repo" --issue "$slug" "$issue"
one_line issue-unreadable
mkdir -p "$work/bare-bin"
for tool in bash git jq; do ln -s "$(command -v "$tool")" "$work/bare-bin/$tool"; done
PATH=$work/bare-bin run no-gh 3 "$check" "$repo" --issue "$slug" "$issue"
one_line no-gh
run unreadable 3 "$check" "$repo" --body-file "$work/missing.md"
one_line unreadable
for args in "$repo" "$repo --body-file" "$repo --issue $slug" "$repo --body-file $clean extra"; do
  run "usage $args" 3 "$check" $args
  one_line "usage $args"
done
git init --quiet "$no_config"
run config-check-fails 3 "$check" "$no_config" --body-file "$clean"
one_line config-check-fails

flat=$(tr '\n' ' ' <"$create_skill" | tr -s ' ')
for sentence in \
  'Run `scripts/spec-check <repo-path> --body-file <file>` before `gh issue create`.' \
  'On exit 2, show the gaps and file nothing.' \
  '**Test Plan**: every list line whose first backticked token is a test file names how it runs:' \
  'Prefer `machine`, then `test`; use `judgment` only for what no command or test can decide'; do
  [[ $flat == *"$sentence"* ]] || fail "create-issue SKILL.md lacks: $sentence"
done
old_plan_rule='starts with a test file'
[[ $flat != *"$old_plan_rule"* ]] || fail "create-issue SKILL.md still says: $old_plan_rule"

[ "$failures" -eq 0 ] && echo "spec-check: all passed"
exit $((failures > 0))
