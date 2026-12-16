#!/usr/bin/env bash
# Usage: tests/rethink.test.sh
# Runs scripts/rethink against tests/stubs/gh on an issue with three rounds of Critic comments, and
# checks that scripts/claim acquire refuses the labelled issue.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
rethink=$root/scripts/rethink
claim=$root/scripts/claim
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="$root/tests/stubs:$PATH"
failures=0
repo=example/project
issue=5
fields=$root/skills/work-issue/config-fields.json
label=$(jq -r .labels.rethink "$fields")
items_heading=$(jq -r .markers.critic_items "$fields")
summary_marker=$(jq -r .markers.implementer_summary "$fields")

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

# Usage: fresh <name> [<comment-body>...]; a new stub directory whose issue carries the comments,
# no label and no open PR.
fresh() {
  export GH_STUB_DIR=$work/$1
  shift
  mkdir -p "$GH_STUB_DIR"
  jq -n '{labels: [], comments: ($ARGS.positional | map({body: .}))}' --args "$@" >"$GH_STUB_DIR/issue.json"
  echo '[]' >"$GH_STUB_DIR/prs.json"
}

posts() { grep -c '^issue comment' "$GH_STUB_DIR/calls" || true; }
last_comment() { jq -r '.comments[-1].body' "$GH_STUB_DIR/issue.json"; }

# Stage comments shaped like the loop's own: list lines outside the items section, indented
# continuation lines and a later summary line must not be read as items or as what was tried.
critic_revise() {
  printf '## [stage:critic] REVISE\n\n### AC review\n- AC 1: OK, tests/x.test.sh:10\n- AC 2: OK, tests/x.test.sh:20\n\n'
  printf '%s\n' "$items_heading" "$@"
  printf '\n### Non-blocking notes\n- nit: the usage line is long.\n'
}
implementer_ready() {
  printf '## [stage:implementer] ready for test\n\n- Branch: `feature/parser-5`\n'
  printf '%s\n' "$@" '- AC 1: done, scripts/parse'
}
three_rounds=(
  "$(critic_revise '- Left over from an earlier run.')"
  $'## [rethink] revise cap reached\n\nFrom an earlier run.'
  "## [claim] loop-a"
  $'## [stage:validator] GO\n\n- Not a Critic item.'
  "$(implementer_ready "$summary_marker Added the parser." "$summary_marker see the AC list below.")"
  $'## [stage:tester] PASS'
  "$(critic_revise '1. The parser ignores empty lines.' '   - Read the lines in one loop.' \
    '2. Rename `tmp` to a meaningful name.')"
  "$(implementer_ready "  $summary_marker   Handled empty lines in the parser.  ")"
  "$(critic_revise '- [ ] The parser ignores empty lines.' '   - Read the lines in one loop.' '- The exit code 4 is undocumented.')"
  "$(implementer_ready "$summary_marker Rewrote the parser loop.")"
  "$(critic_revise '* the parser   ignores empty lines.' '* Rename `tmp` to a meaningful name.' \
    '* Add a test for a missing file.')"
)

fresh three-rounds "${three_rounds[@]}"
echo '["bug"]' >"$GH_STUB_DIR/repo-labels.json"
run "three rounds" 0 "$rethink" "$repo" "$issue"
expect "three rounds: summary" '[.label, .rounds, .posted, .outbound_removed]' "[\"$label\",3,true,0]"
expect "three rounds: recurring" .recurring '["The parser ignores empty lines.","Rename `tmp` to a meaningful name."]'
expect "three rounds: raised once" .once '["The exit code 4 is undocumented.","Add a test for a missing file."]'
[ "$(posts)" -eq 1 ] || fail "three rounds: $(posts) comments posted, want 1"
body=$(last_comment)
want_body="## [rethink] revise cap reached

Revise verdicts: 3 (tester 0, visual 0, critic 3, closer 0). Step back and rethink the approach; remove the label \`$label\` to release the issue.

### What was tried per round
- Round 1: Added the parser.
- Round 2: Handled empty lines in the parser.
- Round 3: Rewrote the parser loop.

### Critic items that recur across rounds
- The parser ignores empty lines. (rounds 1, 2, 3)
- Rename \`tmp\` to a meaningful name. (rounds 1, 3)

### Critic items raised once
- The exit code 4 is undocumented. (round 2)
- Add a test for a missing file. (round 3)"
[ "$body" = "$want_body" ] || fail "three rounds: comment is
$body"
[ "$(jq -c '[.labels[].name]' "$GH_STUB_DIR/issue.json")" = "[\"$label\"]" ] || fail "three rounds: labels $(jq -c .labels "$GH_STUB_DIR/issue.json")"
[ "$(jq -c . "$GH_STUB_DIR/repo-labels.json")" = "[\"bug\",\"$label\"]" ] || fail "three rounds: the label was not created"
run "claim refuses the rethink issue" 2 "$claim" acquire "$repo" "$issue" --agent-id loop-b
[[ $err == *"$label"* ]] || fail "claim refuses the rethink issue: stderr: $err"

fresh label-exists "${three_rounds[@]}"
echo "[\"bug\", \"$label\"]" >"$GH_STUB_DIR/repo-labels.json"
run "label exists" 0 "$rethink" "$repo" "$issue"
! grep -q '^label create' "$GH_STUB_DIR/calls" || fail "label exists: the label was created again"
[ "$(jq -c '[.labels[].name]' "$GH_STUB_DIR/issue.json")" = "[\"$label\"]" ] || fail "label exists: labels not set"

fresh rerun "${three_rounds[@]}" $'## [rethink] revise cap reached\n\nPosted before the label step failed.'
run "rerun after a failed label step" 0 "$rethink" "$repo" "$issue"
expect "rerun after a failed label step" .posted false
[ "$(posts)" -eq 0 ] || fail "rerun after a failed label step: $(posts) comments posted, want 0"
[ "$(jq -c '[.labels[].name]' "$GH_STUB_DIR/issue.json")" = "[\"$label\"]" ] || fail "rerun: labels not set"

fresh tester-fails "## [claim] loop-a" "$(implementer_ready "$summary_marker Added the parser.")" \
  $'## [stage:tester] FAIL\n\n- tests/x.test.sh fails.' "$(implementer_ready "$summary_marker Fixed the test.")" \
  $'## [stage:tester] FAIL\n\n- tests/x.test.sh still fails.'
run "cap reached through Tester failures" 0 "$rethink" "$repo" "$issue"
expect "cap reached through Tester failures" '[.rounds, .recurring, .once]' '[2,[],[]]'
[[ $(last_comment) == *"Revise verdicts: 2 (tester 2, visual 0, critic 0, closer 0)."* ]] || fail "Tester failures: comment is
$(last_comment)"

fresh closer-ci-failed "## [claim] loop-a" "$(implementer_ready "$summary_marker Added the parser.")" \
  $'## [stage:closer] ci-failed\n\nPR #7: exit 6, CI failed: test (failure).'
run "a closer ci-failed counts as a revise" 0 "$rethink" "$repo" "$issue"
[[ $(last_comment) == *"Revise verdicts: 1 (tester 0, visual 0, critic 0, closer 1)."* ]] || fail "closer ci-failed: comment is
$(last_comment)"

# AC: a Critic item with a home-directory path arrives redacted; the exit stays 0.
home_path=$(printf '/%s/alice/notes' home)
fresh private-path "## [claim] loop-a" "$(implementer_ready "$summary_marker Added the parser.")" \
  "$(critic_revise "- Read the settings from $home_path.")"
run "private path" 0 "$rethink" "$repo" "$issue"
expect "private path" '[.posted, .outbound_removed]' '[true,1]'
[[ $(last_comment) == *"- Read the settings from [removed: private-path]notes. (round 1)"* ]] || fail "private path: not redacted:
$(last_comment)"
[[ $(last_comment) != *"$home_path"* ]] || fail "private path: posted unredacted"
[ "$(last_comment | tail -1)" = "outbound-check: 1 passages removed (private-path)" ] || fail "private path: last line: $(last_comment | tail -1)"

fresh no-revise "## [claim] loop-a" $'## [stage:implementer] ready for test\n\nAdded the parser.' $'## [stage:critic] APPROVE\n\n- Fine.'
run "no revise" 2 "$rethink" "$repo" "$issue"
[[ $err == *"no revise verdict"* ]] || fail "no revise: stderr: $err"
[ "$(posts)" -eq 0 ] || fail "no revise: a comment was posted"
! grep -q "^issue edit" "$GH_STUB_DIR/calls" || fail "no revise: a label was set"

mkdir -p "$work/gh-down"
export GH_STUB_DIR=$work/gh-down
run "gh fails" 3 "$rethink" "$repo" "$issue"
[ -z "$out" ] || fail "gh fails: stdout not empty: $out"
run "usage" 3 "$rethink" "$repo"
run "not an issue number" 3 "$rethink" "$repo" five

[ "$failures" -eq 0 ] && echo "rethink: all passed"
exit $((failures > 0))
