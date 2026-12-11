#!/usr/bin/env bash
# Usage: tests/claim.test.sh
# Runs scripts/claim and scripts/claim-id against tests/stubs/gh with fixture issues built at runtime.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
claim=$root/scripts/claim
claim_id=$root/scripts/claim-id
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="$root/tests/stubs:$PATH"
failures=0
repo=example/project
issue=4
rethink=$(jq -r .labels.rethink "$root/skills/work-issue/config-fields.json")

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

# Usage: fresh <name> <labels-json> [<comment-body>...]; a new stub directory whose issue carries
# the labels and comments, with no open PR.
fresh() {
  export GH_STUB_DIR=$work/$1
  local labels=$2
  shift 2
  mkdir -p "$GH_STUB_DIR"
  jq -n --argjson labels "$labels" '{labels: $labels, comments: ($ARGS.positional | map({body: .}))}' \
    --args "$@" >"$GH_STUB_DIR/issue.json"
  echo '[]' >"$GH_STUB_DIR/prs.json"
}

# Usage: first_lines; prints the first line of every comment on the stub issue.
first_lines() { jq -r '.comments[].body | split("\n")[0]' "$GH_STUB_DIR/issue.json"; }
posts() { grep -c '^issue comment' "$GH_STUB_DIR/calls" || true; }

fresh double '[]'
run "first acquire" 0 "$claim" acquire "$repo" "$issue" --agent-id loop-a
expect "first acquire" '[.acquired, .holder]' '[true,"loop-a"]'
[ "$(first_lines)" = "## [claim] loop-a" ] || fail "first acquire: comments are $(first_lines)"
run "second acquire" 2 "$claim" acquire "$repo" "$issue" --agent-id loop-b
expect "second acquire" '[.acquired, .holder]' '[false,"loop-a"]'
[[ $err == *"claimed by loop-a"* ]] || fail "second acquire: stderr does not name the holder: $err"
run "same id again" 0 "$claim" acquire "$repo" "$issue" --agent-id loop-a
expect "same id again" .reason '"already held by this id"'
[ "$(posts)" -eq 1 ] || fail "double acquire: $(posts) comments posted, want 1"

fresh release '[]' "## [claim] loop-a"
run "release by a non-holder" 0 "$claim" release "$repo" "$issue" --agent-id loop-b --reason done
expect "release by a non-holder" .released false
run "release" 0 "$claim" release "$repo" "$issue" --agent-id loop-a --reason "stopped by the validator"
expect "release" .released true
[ "$(jq -r '.comments[-1].body' "$GH_STUB_DIR/issue.json")" = $'## [claim:released] loop-a\n\nstopped by the validator' ] \
  || fail "release: note is $(jq '.comments[-1].body' "$GH_STUB_DIR/issue.json")"
run "acquire after release" 0 "$claim" acquire "$repo" "$issue" --agent-id loop-b
expect "acquire after release" '[.acquired, .holder]' '[true,"loop-b"]'
[ "$(posts)" -eq 2 ] || fail "release: $(posts) comments posted, want 2"

fresh rethink "[{\"name\": \"bug\"}, {\"name\": \"$rethink\"}]"
run "rethink label" 2 "$claim" acquire "$repo" "$issue" --agent-id loop-a
[[ $err == *"$rethink"* ]] || fail "rethink label: stderr does not name $rethink: $err"
[ "$(posts)" -eq 0 ] || fail "rethink label: a comment was posted"

fresh open-pr '[]'
echo '[{"number": 31, "body": "Fixes #40"}, {"number": 32, "body": "Summary\n\nCloses #4"}]' >"$GH_STUB_DIR/prs.json"
run "open closing PR" 2 "$claim" acquire "$repo" "$issue" --agent-id loop-a
[[ $err == *"#32"* && $err != *"#31"* ]] || fail "open closing PR: stderr: $err"
[ "$(posts)" -eq 0 ] || fail "open closing PR: a comment was posted"
echo '[{"number": 31, "body": "Fixes #40"}]' >"$GH_STUB_DIR/prs.json"
run "PR for another issue" 0 "$claim" acquire "$repo" "$issue" --agent-id loop-a

fresh race '[]'
echo '[{"body": "## [claim] loop-r"}]' >"$GH_STUB_DIR/before-comment.json"
run "lost race" 2 "$claim" acquire "$repo" "$issue" --agent-id loop-b
expect "lost race" .holder '"loop-r"'
[ "$(first_lines | tail -1)" = "## [claim:released] loop-b" ] || fail "lost race: comments are $(first_lines)"

fresh route '[]' "## [stage:critic] REVISE" "## [stage:critic] APPROVE"
echo '[{"number": 41, "body": "Closes #4"}]' >"$GH_STUB_DIR/prs.json"
run "resume-route approved" 0 "$claim" resume-route "$repo" "$issue"
expect "resume-route approved" '[.route, .pr]' '["merge",41]'
echo '[{"number": 41, "body": "Closes #4"}, {"number": 42, "body": "resolves #4"}]' >"$GH_STUB_DIR/prs.json"
run "resume-route two PRs" 0 "$claim" resume-route "$repo" "$issue"
expect "resume-route two PRs" '[.route, .prs]' '["stop",[41,42]]'
fresh route-revise '[]' "## [stage:critic] APPROVE" "## [stage:critic] REVISE"
echo '[{"number": 41, "body": "Closes #4"}]' >"$GH_STUB_DIR/prs.json"
run "resume-route revised" 0 "$claim" resume-route "$repo" "$issue"
expect "resume-route revised" '[.route, .pr]' '["stop",41]'
echo '[]' >"$GH_STUB_DIR/prs.json"
run "resume-route no PR" 2 "$claim" resume-route "$repo" "$issue"

mkdir -p "$work/gh-down"
export GH_STUB_DIR=$work/gh-down
echo '[]' >"$GH_STUB_DIR/prs.json"
run "gh fails" 3 "$claim" acquire "$repo" "$issue" --agent-id loop-a
[ -z "$out" ] || fail "gh fails: stdout not empty: $out"
run "usage" 3 "$claim" acquire "$repo" "$issue"

mkdir -p "$work/run"
run "claim-id" 0 env STAGECREW_TMP_DIR="$work/run" "$claim_id"
first_id=$out
[[ $first_id =~ ^loop-[0-9a-f]{8}$ ]] || fail "claim-id: shape of '$first_id'"
run "claim-id again" 0 env STAGECREW_TMP_DIR="$work/run" "$claim_id"
[ "$out" = "$first_id" ] || fail "claim-id: second call printed '$out', want '$first_id'"
run "claim-id without a tmp dir" 3 env -u STAGECREW_TMP_DIR "$claim_id"

[ "$failures" -eq 0 ] && echo "claim: all passed"
exit $((failures > 0))
