#!/usr/bin/env bash
# Usage: tests/next-step.test.sh
# Runs scripts/run-state, scripts/next-step and scripts/audit-line on runs built from the
# scripts/config-check output of this repository and of a fixture, with a fixed clock.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
run_state=$root/scripts/run-state
next_step=$root/scripts/next-step
audit_line=$root/scripts/audit-line
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
start=1000000
issue=5
"$root/scripts/config-check" "$root" >"$work/config.json"
wallclock_s=$(($(jq .standards.wallclock_min "$work/config.json") * 60))
revise_cap=$(jq .standards.revise_cap "$work/config.json")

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

# Usage: stored; leaves the stored run state in $out, for expect.
stored() { out=$(<"$STAGECREW_TMP_DIR/run.json"); }

# Usage: fresh <name> [<config.json>]; a new run directory with a run started at $start.
fresh() {
  export STAGECREW_TMP_DIR=$work/$1 STAGECREW_NOW=$start
  mkdir -p "$STAGECREW_TMP_DIR"
  run "$1: init" 0 "$run_state" init "$issue" --config "${2:-$work/config.json}"
}

# Usage: step [<at>]; next-step on the current run, at epoch <at> (default: the run start).
# Every stage action is also checked for a non-empty model and effort.
step() {
  run "next-step" 0 env STAGECREW_NOW="${1:-$start}" "$next_step" "$STAGECREW_TMP_DIR/run.json"
  if jq -e '.action == "dispatch" or .action == "script"' <<<"$out" >/dev/null 2>&1; then
    stage_actions=$((stage_actions + 1))
    jq -e '(.model | type) == "string" and .model != "" and (.effort | type) == "string" and .effort != ""' \
      <<<"$out" >/dev/null || fail "stage action without model or effort: $out"
  fi
}
stage_actions=0

# Usage: sequence <name> <want-jq-compact> <stage:verdict>...; records the verdicts on a fresh
# run, then [.action, .stage, .reason, .round, .revise_left] of next-step must equal <want>.
sequence() {
  local name=$1 want=$2 pair
  shift 2
  fresh "$name"
  for pair in "$@"; do
    run "$name: record $pair" 0 "$run_state" record "${pair%%:*}" "${pair#*:}"
  done
  step
  expect "$name" '[.action, .stage, .reason, .round, .revise_left]' "$want"
}

round_trip=(implementer:PASS tester:PASS critic:REVISE)
sequence fresh-run "[\"dispatch\",\"validator\",\"fresh run\",1,$revise_cap]"
expect "fresh run: model and effort from stagecrew.json" '[.model, .effort]' \
  "$(jq -c '[.models.validator, .efforts.validator]' "$root/stagecrew.json")"
expect "fresh run: brief" .brief '"skills/work-issue/stages/validator.md"'
sequence validator-go "[\"dispatch\",\"implementer\",\"validator GO\",1,$revise_cap]" validator:GO
sequence happy-path "[\"script\",\"closer\",\"critic APPROVE\",1,$revise_cap]" \
  validator:GO implementer:PASS tester:PASS critic:APPROVE
expect "happy path: scripted closer" '[.model, .effort, .brief]' '["script","script","scripts/closer"]'
run "happy path: record merged" 0 "$run_state" record closer merged
step
expect "happy path: done after merged" '[.action, .reason]' '["done","closer merged"]'
approved=(validator:GO implementer:PASS tester:PASS critic:APPROVE)
sequence closer-ci-failed "[\"dispatch\",\"implementer\",\"closer ci-failed\",2,$((revise_cap - 1))]" \
  "${approved[@]}" closer:ci-failed
expect "closer ci-failed: the implementer brief" .brief '"skills/work-issue/stages/implementer.md"'
sequence closer-failed "[\"stop\",\"closer\",\"closer failed\",1,$revise_cap]" "${approved[@]}" closer:failed
sequence one-revise "[\"dispatch\",\"implementer\",\"critic REVISE\",2,$((revise_cap - 1))]" validator:GO "${round_trip[@]}"
sequence tester-fail "[\"dispatch\",\"implementer\",\"tester FAIL\",2,$((revise_cap - 1))]" \
  validator:GO implementer:PASS tester:FAIL
sequence revise-cap "[\"stop\",\"implementer\",\"revise-cap\",4,0]" \
  validator:GO "${round_trip[@]}" "${round_trip[@]}" "${round_trip[@]}"
expect "revise cap: no model on a stop" '[.model, .effort]' '[null,null]'
sequence validator-stop "[\"stop\",\"validator\",\"validator STOP\",1,$revise_cap]" validator:STOP
run "record after a stop" 2 "$run_state" record implementer PASS
[[ $err == *"stop (validator STOP)"* ]] || fail "record after a stop: stderr: $err"
sequence critic-escalate "[\"stop\",\"critic\",\"critic ESCALATE\",1,$revise_cap]" \
  validator:GO implementer:PASS tester:PASS critic:ESCALATE

sequence tester-scripted "[\"script\",\"tester\",\"implementer PASS\",1,$revise_cap]" validator:GO implementer:PASS
expect "tester scripted: brief, model and effort" '[.brief, .model, .effort]' '["scripts/tester","script","script"]'
sequence tester-unavailable "[\"dispatch\",\"tester\",\"tester UNAVAILABLE\",1,$revise_cap]" \
  validator:GO implementer:PASS tester:UNAVAILABLE
expect "tester fallback: brief, model and effort from stagecrew.json" '[.brief, .model, .effort]' \
  "$(jq -c '["skills/work-issue/stages/tester.md", .models.tester, .efforts.tester]' "$root/stagecrew.json")"
run "tester fallback: record its FAIL" 0 "$run_state" record tester FAIL
step
expect "tester fallback FAIL: a revise" '[.action, .stage, .round, .revise_left]' "[\"dispatch\",\"implementer\",2,$((revise_cap - 1))]"
run "round 2: record implementer PASS" 0 "$run_state" record implementer PASS
step
expect "round 2: the tester is scripted again" '[.action, .stage, .brief]' '["script","tester","scripts/tester"]'
sequence tester-error "[\"stop\",\"tester\",\"tester ERROR\",1,$revise_cap]" validator:GO implementer:PASS tester:ERROR
run "record after a tester ERROR" 2 "$run_state" record critic APPROVE
[[ $err == *"stop (tester ERROR)"* ]] || fail "record after a tester ERROR: stderr: $err"

printf 'The PR body links the issue.\n\n  \nCI job test passes.\r\n' >"$work/deferred.md"
deferred='["The PR body links the issue.","CI job test passes."]'
fresh deferred
expect "deferred: none at init" .deferred '[]'
run "deferred from another stage" 2 "$run_state" record validator GO --deferred-file "$work/deferred.md"
[[ $err == *"only critic records deferred criteria"* ]] || fail "deferred from another stage: stderr: $err"
for pair in validator:GO implementer:PASS tester:PASS; do
  run "deferred: record $pair" 0 "$run_state" record "${pair%%:*}" "${pair#*:}"
done
run "deferred: record critic APPROVE" 0 "$run_state" record critic APPROVE --deferred-file "$work/deferred.md"
stored
expect "deferred: stored in run.json" .deferred "$deferred"
step
expect "deferred: the closer follows" '[.action, .stage]' '["script","closer"]'
fresh deferred-revise
for pair in validator:GO implementer:PASS tester:PASS; do run "deferred revise: $pair" 0 "$run_state" record "${pair%%:*}" "${pair#*:}"; done
run "deferred revise: REVISE" 0 "$run_state" record critic REVISE --deferred-file "$work/deferred.md"
# AC: record prints its entry's round, the one before the REVISE starts the next.
expect "record output: a REVISE" . "{\"issue\":$issue,\"round\":1,\"stage\":\"critic\",\"verdict\":\"REVISE\"}"
stored
expect "deferred revise: set by the REVISE" .deferred "$deferred"
for pair in implementer:PASS tester:PASS critic:APPROVE; do run "deferred revise: $pair" 0 "$run_state" record "${pair%%:*}" "${pair#*:}"; done
stored
expect "deferred: the latest critic verdict without a file sets none" .deferred '[]'

fresh history
printf 'The spec is testable.\n' >"$work/detail.md"
run "record with detail" 0 "$run_state" record validator GO --detail-file "$work/detail.md"
# AC: record prints exactly the keys issue, round, stage and verdict, the detail not among them.
expect "record output: keys" keys_unsorted '["issue","round","stage","verdict"]'
expect "record output: values" '[.issue, .round, .stage, .verdict]' "[$issue,1,\"validator\",\"GO\"]"
stored
expect "record with detail" '.history[0] | [.stage, .verdict, .round, .at, .detail]' \
  "[\"validator\",\"GO\",1,$start,\"The spec is testable.\\n\"]"
run "record out of order" 2 "$run_state" record critic APPROVE
[[ $err == *"next-step names implementer, not critic"* ]] || fail "record out of order: stderr: $err"
run "record an unknown verdict" 2 "$run_state" record implementer GO
[[ $err == *"implementer has no verdict GO"* ]] || fail "unknown verdict: stderr: $err"
run "record a missing detail file" 3 "$run_state" record implementer PASS --detail-file "$work/none.md"
run "second init" 2 "$run_state" init "$issue" --config "$work/config.json"
[ "$(jq '.history | length' "$STAGECREW_TMP_DIR/run.json")" -eq 1 ] || fail "refused writes changed the history"

fresh wallclock-no-wait
step $((start + wallclock_s - 1))
expect "wallclock: one second left" '[.action, .wallclock_left_s]' '["dispatch",1]'
step $((start + wallclock_s))
expect "wallclock: cap reached" '[.action, .stage, .reason, .wallclock_left_s]' '["stop","validator","wallclock",0]'

fresh wallclock-wait
run "wait-end without a wait" 2 "$run_state" wait-end
run "wait-start" 0 env STAGECREW_NOW=$((start + 100)) "$run_state" wait-start
run "second wait-start" 2 "$run_state" wait-start
step $((start + 400))
expect "wallclock: an open wait counts until now" .wallclock_left_s "$((wallclock_s - 100))"
run "wait-end" 0 env STAGECREW_NOW=$((start + 700)) "$run_state" wait-end
expect "wait recorded" .waits "[{\"start\":$((start + 100)),\"end\":$((start + 700))}]"
step $((start + 1000))
expect "wallclock: the wait is excluded" .wallclock_left_s "$((wallclock_s - 400))"
step $((start + wallclock_s + 100))
expect "wallclock: past the cap only with the wait counted" '[.action, .wallclock_left_s]' '["dispatch",500]'
step $((start + wallclock_s + 600))
expect "wallclock: cap reached after the wait" .reason '"wallclock"'

mkdir -p "$work/fixture"
jq '.models.validator = "haiku" | del(.efforts)' "$root/stagecrew.json" >"$work/fixture/stagecrew.json"
"$root/scripts/config-check" "$work/fixture" >"$work/fixture-config.json"
fresh other-config "$work/fixture-config.json"
step
expect "other config: model from stagecrew.json, unset effort" '[.model, .effort]' '["haiku","default"]'

run "next-step usage" 3 "$next_step"
run "next-step no state" 3 "$next_step" "$work/none.json"
echo '{"issue": 5' >"$work/broken.json"
run "next-step invalid JSON" 3 "$next_step" "$work/broken.json"
[ -z "$out" ] || fail "next-step invalid JSON: stdout not empty: $out"
echo '{"issue": 5, "round": 1}' >"$work/partial.json"
run "next-step missing fields" 3 "$next_step" "$work/partial.json"
mkdir -p "$work/no-config"
run "init without a config" 3 env STAGECREW_TMP_DIR="$work/no-config" "$run_state" init "$issue" --config "$work/none.json"
run "run-state without a tmp dir" 3 env -u STAGECREW_TMP_DIR "$run_state" wait-start
[ "$stage_actions" -ge 10 ] || fail "only $stage_actions stage actions were checked for model and effort"

# Usage: visual_sequence <name> <want-jq-compact> <stage:verdict>...; as sequence, on a run whose
# config carries a visual block.
visual_sequence() {
  local name=$1 want=$2 pair
  shift 2
  fresh "$name" "$work/visual-config.json"
  for pair in "$@"; do
    run "$name: record $pair" 0 "$run_state" record "${pair%%:*}" "${pair#*:}"
  done
  step
  expect "$name" '[.action, .stage, .reason, .round, .revise_left]' "$want"
}
mkdir -p "$work/visual"
jq '.visual = {start: "npm start", url: "http://localhost:3000", pages: ["/"]}' "$root/stagecrew.json" \
  >"$work/visual/stagecrew.json"
"$root/scripts/config-check" "$work/visual" >"$work/visual-config.json"
to_visual=(validator:GO implementer:PASS tester:PASS)
# AC: with stages.visual, a Tester PASS dispatches the visual stage.
visual_sequence visual-after-tester "[\"dispatch\",\"visual\",\"tester PASS\",1,$revise_cap]" "${to_visual[@]}"
expect "visual: brief, model and effort of the critic" '[.brief, .model, .effort]' \
  "$(jq -c '["skills/work-issue/stages/visual.md", .models.critic, .efforts.critic]' "$root/stagecrew.json")"
# AC: a visual FAIL starts a new round at the Implementer.
visual_sequence visual-fail "[\"dispatch\",\"implementer\",\"visual FAIL\",2,$((revise_cap - 1))]" \
  "${to_visual[@]}" visual:FAIL
# AC: a visual PASS and a visual UNAVAILABLE lead to the Critic.
for verdict in PASS UNAVAILABLE; do
  visual_sequence "visual-$verdict" "[\"dispatch\",\"critic\",\"visual $verdict\",1,$revise_cap]" \
    "${to_visual[@]}" "visual:$verdict"
done
run "visual: critic APPROVE after the visual stage" 0 "$run_state" record critic APPROVE
step
expect "visual: the closer follows" '[.action, .stage]' '["script","closer"]'
# AC: without stages.visual, a Tester PASS leads to the Critic.
sequence no-visual "[\"dispatch\",\"critic\",\"tester PASS\",1,$revise_cap]" "${to_visual[@]}"
run "no visual: a visual verdict is refused" 2 "$run_state" record visual PASS
[[ $err == *"next-step names critic, not visual"* ]] || fail "no visual: stderr: $err"

fresh audit
step
model=$(jq -r .model <<<"$out") effort=$(jq -r .effort <<<"$out")
run "audit-line from the action" 0 "$audit_line" validator --model "$model" --effort "$effort" --verdict GO
[ "$out" = "model: $model, effort: $effort, stage: validator, verdict: GO" ] || fail "audit-line from the action: $out"
run "audit-line scripted stage" 0 "$audit_line" closer --model script --effort script
[ "$out" = "model: script, effort: script, stage: closer" ] || fail "audit-line scripted stage: $out"
run "audit-line Critic escalation" 0 "$audit_line" critic --model opus --effort high --verdict ESCALATE
[ "$out" = "model: opus, effort: high, stage: critic, verdict: ESCALATE" ] || fail "audit-line Critic escalation: $out"
run "audit-line unset effort" 0 "$audit_line" tester --model haiku --effort default
[ "$out" = "model: haiku, effort: default, stage: tester" ] || fail "audit-line unset effort: $out"
run "audit-line without effort" 3 "$audit_line" critic --model opus
run "audit-line unknown model" 3 "$audit_line" critic --model gpt --effort high
[[ $err == *"model not in the vocabulary: gpt"* ]] || fail "audit-line unknown model: stderr: $err"
run "audit-line script for a dispatched stage" 3 "$audit_line" critic --model script --effort script
run "audit-line script for a dispatched stage with its own script" 0 "$audit_line" tester --model script --effort script
[ "$out" = "model: script, effort: script, stage: tester" ] || fail "audit-line own script: $out"
for verdict in PASS FAIL ERROR; do
  run "audit-line tester $verdict" 0 "$audit_line" tester --model script --effort script --verdict "$verdict"
  [ "$out" = "model: script, effort: script, stage: tester, verdict: $verdict" ] || fail "audit-line tester $verdict: $out"
done
# AC: --round appends the round, --class the class after it; an invalid round or class exits 3.
run "audit-line with a round" 0 "$audit_line" critic --model opus --effort high --verdict REVISE --round 2
[ "$out" = "model: opus, effort: high, stage: critic, verdict: REVISE, round: 2" ] || fail "audit-line with a round: $out"
run "audit-line with a round and a class" 0 "$audit_line" tester --model script --effort script --verdict FAIL \
  --round 1 --class tests-removed
[[ $out == *", verdict: FAIL, round: 1, class: tests-removed" ]] || fail "audit-line with a round and a class: $out"
run "audit-line round 0" 3 "$audit_line" tester --model script --effort script --verdict FAIL --round 0
[ -z "$out" ] || fail "audit-line round 0: stdout: $out"
run "audit-line class of two words" 3 "$audit_line" tester --model script --effort script --verdict FAIL \
  --round 1 --class 'Two Words'
[ -z "$out" ] || fail "audit-line class of two words: stdout: $out"
run "audit-line class without a round" 3 "$audit_line" tester --model script --effort script --verdict FAIL \
  --class tests-removed
run "audit-line tester unknown verdict" 3 "$audit_line" tester --model script --effort script --verdict GO
[[ $err == *"tester has no verdict GO"* ]] || fail "audit-line tester unknown verdict: stderr: $err"
run "audit-line half script for a dispatched stage" 3 "$audit_line" tester --model script --effort medium
run "audit-line model for the scripted stage" 3 "$audit_line" closer --model opus --effort high
run "audit-line unknown verdict" 3 "$audit_line" critic --model opus --effort high --verdict GO
run "audit-line visual stage" 0 "$audit_line" visual --model opus --effort high --verdict UNAVAILABLE --round 1
[ "$out" = "model: opus, effort: high, stage: visual, verdict: UNAVAILABLE, round: 1" ] || fail "audit-line visual: $out"
run "audit-line visual scripted" 3 "$audit_line" visual --model script --effort script
run "audit-line unknown stage" 3 "$audit_line" reviewer --model opus --effort high

[ "$failures" -eq 0 ] && echo "next-step: all passed"
exit $((failures > 0))
