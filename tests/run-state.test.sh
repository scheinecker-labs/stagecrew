#!/usr/bin/env bash
# Usage: tests/run-state.test.sh
# Runs scripts/run-state on a run resumed on an open PR by the critic route of scripts/claim
# resume-route: the Validator and Implementer replayed, then the Tester and the Critic run anew.
# Also runs its init on configs with and without a visual block.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
run_state=$root/scripts/run-state
next_step=$root/scripts/next-step
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
issue=6
export STAGECREW_NOW=1000000
"$root/scripts/config-check" "$root" >"$work/config.json"
revise_cap=$(jq .standards.revise_cap "$work/config.json")
replayed=(validator:GO implementer:PASS)

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: run <name> <want-exit> <command>...; leaves stdout in $out and stderr in $err.
run() {
  local name=$1 want=$2 rc=0
  shift 2
  "$@" >"$work/stdout" 2>"$work/stderr" || rc=$?
  out=$(<"$work/stdout") err=$(<"$work/stderr")
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out; stderr: $err"
}

# Usage: resumed <name>; a new run directory with a run whose Validator and Implementer are replayed.
resumed() {
  export STAGECREW_TMP_DIR=$work/$1
  mkdir -p "$STAGECREW_TMP_DIR"
  run "$1: init" 0 "$run_state" init "$issue" --config "$work/config.json"
  record "$1" "${replayed[@]}"
}

# Usage: record <name> <stage:verdict>...; records each verdict, every one accepted.
record() {
  local name=$1 pair
  shift
  for pair in "$@"; do run "$name: record $pair" 0 "$run_state" record "${pair%%:*}" "${pair#*:}"; done
}

history() { jq -c '[.history[] | "\(.stage):\(.verdict)"]' "$STAGECREW_TMP_DIR/run.json"; }

# Criterion: run-state accepts critic → implementer → tester → critic → closer on a resumed run.
resumed critic-route
record critic-route tester:PASS critic:REVISE implementer:PASS tester:PASS critic:APPROVE closer:merged
want='["validator:GO","implementer:PASS","tester:PASS","critic:REVISE","implementer:PASS","tester:PASS","critic:APPROVE","closer:merged"]'
[ "$(history)" = "$want" ] || fail "critic route: history $(history), want $want"
run "critic route: next-step" 0 "$next_step" "$STAGECREW_TMP_DIR/run.json"
[ "$(jq -c '[.action, .round]' <<<"$out")" = '["done",2]' ] || fail "critic route: next-step $out, want done in round 2"

# Criterion: the resumed run still refuses a revise past the cap.
resumed revise-cap
for round in $(seq "$revise_cap"); do
  [ "$round" -eq 1 ] || record revise-cap implementer:PASS
  record revise-cap tester:PASS critic:REVISE
done
run "revise cap: the next round's implementer" 2 "$run_state" record implementer PASS
[[ $err == *revise-cap* ]] || fail "revise cap: stderr does not name revise-cap: $err"
run "revise cap: one more critic REVISE" 2 "$run_state" record critic REVISE
revises=$(jq '[.history[] | select(.stage == "critic" and .verdict == "REVISE")] | length' "$STAGECREW_TMP_DIR/run.json")
[ "$revises" -eq "$revise_cap" ] || fail "revise cap: $revises critic REVISEs recorded, want $revise_cap"

# Usage: visual_init <name> <jq-filter on stagecrew.json>; inits a run on the edited config and
# prints its stages.visual, or null without one.
visual_init() {
  mkdir -p "$work/$1/repo"
  jq "$2" "$root/stagecrew.json" >"$work/$1/repo/stagecrew.json"
  "$root/scripts/config-check" "$work/$1/repo" >"$work/$1/config.json" || fail "$1: config-check exit $?"
  run "$1: init" 0 env STAGECREW_TMP_DIR="$work/$1" "$run_state" init "$issue" --config "$work/$1/config.json"
  jq -c '.stages.visual' "$work/$1/run.json"
}
visual_block='{"start":"npm start","url":"http://localhost:3000","pages":["/"]}'
critic_entry=$(jq -c '{model: .models.critic, effort: .efforts.critic}' "$root/stagecrew.json")

# Criterion: init with a visual block writes stages.visual on the Critic's model and effort.
got=$(visual_init visual-critic ".visual = $visual_block")
[ "$got" = "$critic_entry" ] || fail "visual block: stages.visual $got, want $critic_entry"

# Criterion: init with models.visual and efforts.visual set writes those.
got=$(visual_init visual-own ".visual = $visual_block | .models.visual = \"haiku\" | .efforts.visual = \"low\"")
[ "$got" = '{"model":"haiku","effort":"low"}' ] || fail "visual block with its own model: stages.visual $got"

# Criterion: init without a visual block writes no stages.visual, even with models.visual set.
got=$(visual_init no-visual '.models.visual = "haiku"')
[ "$got" = null ] || fail "no visual block: stages.visual $got, want none"
[ "$(jq -c '.stages | keys' "$work/no-visual/run.json")" = '["critic","implementer","tester","validator"]' ] \
  || fail "no visual block: stages $(jq -c '.stages | keys' "$work/no-visual/run.json")"

[ "$failures" -eq 0 ] && echo "run-state: all passed"
exit $((failures > 0))
