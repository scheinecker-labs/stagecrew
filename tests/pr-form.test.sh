#!/usr/bin/env bash
# Usage: tests/pr-form.test.sh
# Runs scripts/pr-form on runs built with scripts/run-state, against fixture stagecrew.json files
# with and without configured co-authors.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
form=$root/scripts/pr-form
run_state=$root/scripts/run-state
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
issue=5
summary_marker=$(jq -r .markers.implementer_summary "$root/skills/work-issue/config-fields.json")
coauthor='Example Bot <1234+example-bot@users.noreply.github.com>'

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: run <name> <want-exit> <command>...; leaves stdout in $out and stderr in $err.
run() {
  local name=$1 want=$2 rc=0
  shift 2
  "$@" >"$work/stdout" 2>"$work/stderr" || rc=$?
  out=$(<"$work/stdout") err=$(<"$work/stderr")
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out; stderr: $err"
}

has() { [[ $out == *"$2"* ]] || fail "$1: body lacks '$2': $out"; }
lacks() { [[ $out != *"$2"* ]] || fail "$1: body has '$2': $out"; }

# Usage: repo <name> <jq-arg>...; a checkout with this repository's stagecrew.json changed by jq.
repo() {
  local name=$1
  shift
  mkdir -p "$work/$name"
  jq "$@" "$root/stagecrew.json" >"$work/$name/stagecrew.json"
  printf '%s\n' "$work/$name"
}

# Usage: new_run <name> <stage:verdict[:detail]>...; a run of $issue with those verdicts recorded.
new_run() {
  local name=$1 entry stage verdict detail
  shift
  export STAGECREW_TMP_DIR=$work/run-$name STAGECREW_NOW=1000
  mkdir -p "$STAGECREW_TMP_DIR"
  "$root/scripts/config-check" "$root" >"$STAGECREW_TMP_DIR/config.json"
  "$run_state" init "$issue" --config "$STAGECREW_TMP_DIR/config.json" >/dev/null
  for entry in "$@"; do
    IFS=: read -r stage verdict detail <<<"$entry"
    if [ -n "$detail" ]; then
      printf '%b' "$detail" >"$STAGECREW_TMP_DIR/detail"
      "$run_state" record "$stage" "$verdict" --detail-file "$STAGECREW_TMP_DIR/detail" >/dev/null
    else
      "$run_state" record "$stage" "$verdict" >/dev/null
    fi
  done
  printf '%s\n' "$STAGECREW_TMP_DIR/run.json"
}

plain=$(repo plain .)
with_co=$(repo with-co --arg c "$coauthor" '.co_authors = [$c]')
bad_co=$(repo bad-co '.co_authors = ["Example Bot"]')

one=$(new_run one validator:GO "implementer:PASS:## [stage:implementer] PASS\n$summary_marker Adds the form.\n" \
  "tester:PASS:## [stage:tester] PASS\n| smoke_test | pass | pass |\n" critic:APPROVE)
run "no co-authors" 0 "$form" "$plain" "$issue" --run "$one"
has "no co-authors" "Closes #$issue"
lacks "no co-authors" "Co-authored-by"
has "no co-authors: summary" "- Round 1: Adds the form."
has "no co-authors: tester verdict" "Tester verdict: PASS (round 1)."
# AC: a detail that is not JSON appears unchanged inside a code fence.
has "no co-authors: tester detail fenced" $'\n```\n## [stage:tester] PASS\n| smoke_test | pass | pass |\n```'
grep -qx "Closes #$issue" <<<"$out" || fail "no co-authors: the closing line is not a line of its own"

run "configured co-author" 0 "$form" "$with_co" "$issue" --run "$one"
has "configured co-author" "Closes #$issue"
[ "$(grep -cx "Co-authored-by: $coauthor" <<<"$out")" -eq 1 ] || fail "configured co-author: not exactly one line: $out"

run "malformed co-author" 3 "$form" "$bad_co" "$issue" --run "$one"
[[ $err == *"co_authors"* ]] || fail "malformed co-author: stderr: $err"

two=$(new_run two validator:GO "implementer:PASS:$summary_marker First try.\n" "tester:FAIL:command fails\n" \
  "implementer:PASS:no marker here\n" "tester:PASS")
run "two rounds" 0 "$form" "$plain" "$issue" --run "$two"
has "two rounds: first summary" "- Round 1: First try."
has "two rounds: no summary" "- Round 2: no summary recorded"
has "two rounds: the latest tester verdict" "Tester verdict: PASS (round 2)."
lacks "two rounds: no stale detail" "command fails"

# A scripts/tester output: one command, two layers, the first with a revert run, and one finding.
evidence=$(jq -nc '{verdict: "FAIL",
  commands: [{name: "syntax_check", base_exit: 0, branch_exit: 0, seconds: 2}],
  rules: [],
  layers: [{name: "unit", base_exit: 0, branch_exit: 0, base_count: 40, branch_count: 42, seconds: 30,
             revert: {ran: true, reason: null, exit: 1}},
           {name: "integration", base_exit: 0, branch_exit: 1, base_count: null, branch_count: 7, seconds: 90,
             revert: {ran: false, reason: "integration fails on the branch", exit: null}}],
  findings: [{verdict: "FAIL", class: "command-fails", command: "integration"}]}')
json=$(new_run json validator:GO "implementer:PASS:$summary_marker Adds the form.\n" "tester:FAIL:$evidence\n")
# AC: a Tester detail of one command, two layers and one finding is a Markdown table holding both
# layers and the line FAIL <command>: <class>, and no line starts with {.
run "tester evidence" 0 "$form" "$plain" "$issue" --run "$json"
has "tester evidence: verdict" "Verdict: FAIL."
has "tester evidence: command row" "| \`syntax_check\` | pass | pass | 2 |"
has "tester evidence: layer header" "| layer | base | branch | base count | branch count | revert |"
has "tester evidence: unit row" "| \`unit\` | pass | pass | 40 | 42 | exit 1 |"
has "tester evidence: integration row" "| \`integration\` | pass | exit 1 | unknown | 7 | integration fails on the branch |"
grep -qx "FAIL integration: command-fails" <<<"$out" || fail "tester evidence: no finding line: $out"
! grep -q '^{' <<<"$out" || fail "tester evidence: a line starts with {: $out"
lacks "tester evidence: no code fence" '```'

no_tester=$(new_run no-tester validator:GO "implementer:PASS:$summary_marker Only code.\n")
run "no tester verdict" 3 "$form" "$plain" "$issue" --run "$no_tester"
[ -z "$out" ] || fail "no tester verdict: stdout not empty: $out"
run "another issue" 3 "$form" "$plain" 6 --run "$one"
run "usage" 3 "$form" "$plain" "$issue"
run "no stagecrew.json" 3 "$form" "$work/none" "$issue" --run "$one"

[ "$failures" -eq 0 ] && echo "pr-form: all passed"
exit $((failures > 0))
