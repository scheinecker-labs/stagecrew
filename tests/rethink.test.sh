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
label=$(jq -r .labels.rethink "$root/skills/work-issue/config-fields.json")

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

three_rounds=(
  $'## [stage:critic] REVISE\n\n- Left over from an earlier run.'
  "## [claim] loop-a"
  $'## [stage:validator] GO\n\n- Not a Critic item.'
  $'## [stage:implementer] ready for test\n\nAdded the parser.'
  $'## [stage:tester] PASS'
  $'## [stage:critic] REVISE\n\n1. The parser ignores empty lines.\n2. Rename `tmp` to a meaningful name.'
  $'## [stage:implementer] ready for test\n\nHandled empty lines in the parser.'
  $'## [stage:critic] REVISE\n\n- [ ] The parser ignores empty lines.\n- The exit code 4 is undocumented.'
  $'## [stage:implementer] ready for test\n\nRewrote the parser loop.'
  $'## [stage:critic] REVISE\n\n* the parser   ignores empty lines.\n* Rename `tmp` to a meaningful name.\n* Add a test for a missing file.'
)

fresh three-rounds "${three_rounds[@]}"
echo '["bug"]' >"$GH_STUB_DIR/repo-labels.json"
run "three rounds" 0 "$rethink" "$repo" "$issue"
expect "three rounds: summary" '[.label, .rounds]' "[\"$label\",3]"
expect "three rounds: recurring" .recurring '["The parser ignores empty lines.","Rename `tmp` to a meaningful name."]'
expect "three rounds: raised once" .once '["The exit code 4 is undocumented.","Add a test for a missing file."]'
[ "$(posts)" -eq 1 ] || fail "three rounds: $(posts) comments posted, want 1"
body=$(last_comment)
want_body="## [rethink] revise cap reached

Revise verdicts from the Critic: 3. Step back and rethink the approach; remove the label \`$label\` to release the issue.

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

fresh no-revise "## [claim] loop-a" $'## [stage:implementer] ready for test\n\nAdded the parser.' $'## [stage:critic] APPROVE\n\n- Fine.'
run "no revise" 2 "$rethink" "$repo" "$issue"
[[ $err == *"no Critic revise verdict"* ]] || fail "no revise: stderr: $err"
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
