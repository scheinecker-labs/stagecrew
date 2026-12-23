#!/usr/bin/env bash
# Usage: tests/render-brief.test.sh
# Renders the stage briefs of this repository with scripts/render-brief from a run that
# scripts/run-state keeps on the scripts/config-check output, and fixture briefs in a copy of the
# script and its schema.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
render=$root/scripts/render-brief
fields=$root/skills/work-issue/config-fields.json
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
issue=5
sets=(--set slug=example/project --set branch=feature/parser-5 --set worktree=/tmp/example-worktree
  --set run_file=/tmp/example-run.json --set config_file=/tmp/example-config.json)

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

# Usage: new_run <name> <stagecrew.json>; a run started on the config-check output of <stagecrew.json>,
# leaving the run in $work/<name>/run.json and the config in $work/<name>/config.json.
new_run() {
  mkdir -p "$work/$1/repo"
  cp -f "$2" "$work/$1/repo/stagecrew.json"
  "$root/scripts/config-check" "$work/$1/repo" >"$work/$1/config.json"
  STAGECREW_TMP_DIR=$work/$1 STAGECREW_NOW=1000 "$root/scripts/run-state" init "$issue" \
    --config "$work/$1/config.json" >/dev/null
}

new_run repo "$root/stagecrew.json"
for stage in validator implementer tester critic; do
  brief=$root/skills/work-issue/stages/$stage.md
  grep -q 'Only a safety or permission refusal stops you' "$brief" || fail "$stage: no refusal rule"
  grep -q 'never with `sleep`' "$brief" || fail "$stage: no rule against sleep"
  run "$stage: render" 0 "$render" --stage "$stage" --run "$work/repo/run.json" --config "$work/repo/config.json" \
    --out "$work/out" "${sets[@]}"
  expect "$stage: path" .path "\"$work/out/$stage-round-1.md\""
  expect "$stage: model and effort from stagecrew.json" '[.model, .effort]' \
    "$(jq -c --arg st "$stage" '[.models[$st], .efforts[$st]]' "$root/stagecrew.json")"
  rendered=$work/out/$stage-round-1.md
  [ -f "$rendered" ] || { fail "$stage: no rendered file"; continue; }
  ! grep -q '{{' "$rendered" || fail "$stage: {{ left in the output: $(grep -n '{{' "$rendered")"
  ! grep -q 'placeholders:' "$rendered" || fail "$stage: the placeholder line is rendered"
  grep -q "issue #$issue in example/project" "$rendered" || fail "$stage: issue and slug not filled"
done
# AC: the rendered Validator, Implementer and Critic briefs pass the run's round to scripts/audit-line.
for stage in validator implementer critic; do
  grep -qE "scripts/audit-line $stage --model [^ ]+ --effort [^ ]+ --verdict <verdict> --round 1\`" \
    "$work/out/$stage-round-1.md" || fail "$stage: the audit-line call lacks --round 1: $(grep -n audit-line "$work/out/$stage-round-1.md")"
done
grep -q 'A loop never amends its own spec' "$root/skills/work-issue/stages/validator.md" \
  || fail "validator: does not state that a loop never amends its own spec"
impl=$work/out/implementer-round-1.md
# AC: the implementer brief sets no commit identity of its own.
for key in user.email= user.name=; do
  ! grep -qF "$key" "$impl" || fail "implementer: the brief sets $key: $(grep -nF "$key" "$impl")"
done
[ -f "$impl" ] || fail "implementer: no rendered brief to check"
grep -qF "$(jq -r .markers.implementer_summary "$fields") <one sentence" "$impl" \
  || fail "implementer: no summary marker line"
grep -qF "$(jq -r .markers.critic_items "$fields")" "$work/out/critic-round-1.md" || fail "critic: no items marker"
grep -qF "keep its first line unchanged across rounds" "$work/out/critic-round-1.md" \
  || fail "critic: no stable-first-line rule"
grep -qF "$(jq -r '.loop.verdicts.critic | keys_unsorted | join(", ")' "$fields")" "$work/out/critic-round-1.md" \
  || fail "critic: verdicts not filled from the schema"

# Usage: says <name> <file> <phrase>...; the phrases occur in <file> in this order, line breaks and
# indentation read as one space.
says() {
  local name=$1 text rest phrase
  text=$(tr -s ' \n' '  ' <"$2")
  shift 2
  for phrase in "$@"; do
    rest=${text#*"$phrase"}
    [ "$rest" != "$text" ] || { fail "$name: lacks, or out of order: $phrase"; return; }
    text=$rest
  done
}
says "implementer: test duty" "$impl" 'every behaviour criterion gets a test through the real entry point' \
  'and the test names its criterion' 'Unit tests for dense logic only' \
  'No interface or wrapper introduced only for testability'
critic=$work/out/critic-round-1.md
says "critic: lens in order" "$critic" '1. correct;' '2. tested at the layer the criterion names;' \
  '3. no history in comments;' '4. no repeated or meaningful literal without a name;' \
  '5. no abstraction with a single implementation;' '6. nothing the criteria do not require.'
# AC: each stage brief states its scope rule, the critic's right after lens point 6.
says "validator: notes name no behaviour" "$work/out/validator-round-1.md" \
  'A note never says what to build, keep, add or handle: behaviour the spec leaves open and the implementation would have to decide is a gap under `### Gaps`, and the verdict is STOP.'
says "critic: out-of-scope behaviour is removed" "$critic" \
  '6. nothing the criteria do not require. A defect in behaviour the diff adds and no criterion asks for is a REVISE item to remove that behaviour, never to fix or extend it; it may name a follow-up issue.'
# AC: the rendered Critic brief carries the seventh lens item, after the sixth.
says "critic: seventh lens item" "$critic" '6. nothing the criteria do not require.' \
  '7. a suppression without a reason, and a rename of a file or of an existing public name that the spec does not ask for, are REVISE items;' \
  'a `file-length` finding is judged: REVISE when the growth is not needed by the criteria.'
says "implementer: notes are hints" "$impl" \
  "The Validator's notes are hints; the acceptance criteria alone decide what to build."
# AC: the rendered Critic brief accepts a machine criterion on the Tester's evidence.
says "critic: machine criteria on evidence" "$critic" \
  "Except: a \`machine\` criterion the Tester's table records as met is \`verified\` by that row, without re-checking;" \
  'judge the `test` and `judgment` criteria.' \
  "A check that misses its criterion's wording is a note for the issue's author, not a REVISE item." \
  'Machine criteria the Tester skipped you check yourself.'
# AC: step 5 of the rendered Tester brief asks GitHub for the push right and names no role.
says "tester: machine criteria by hand" "$work/out/tester-round-1.md" \
  '`.user.permissions.push` of each login from' \
  '`gh api repos/example/project/collaborators/<login>/permission`, as GitHub reports it. Only when each is `true`, run once in `/tmp/example-worktree`' \
  'a criterion run misses its expectation (`criterion-fails`)' \
  '`machine criteria not run: issue text not from a collaborator`'
step_5=$(sed -n '/^5\. Machine criteria/,/^6\. /p' "$work/out/tester-round-1.md")
[ -n "$step_5" ] || fail "tester: no step 5 in the rendered brief"
! grep -qwE 'write|maintain|admin|triage|role' <<<"$step_5" || fail "tester: step 5 names a role: $step_5"
# AC: the rendered Implementer brief lists the rules with their checks, and the rendered Critic
# brief carries the three rules for them.
grep -qF "$(jq -c .rules "$root/stagecrew.json")" "$impl" || fail "implementer: the rules are not listed: $(grep -n rule "$impl")"
while IFS=$'\t' read -r rule check; do
  grep -qF "{\"rule\":$(jq -n --arg r "$rule" '$r'),\"check\":$(jq -n --arg c "$check" '$c')" "$impl" \
    || fail "implementer: rule without its check: $rule"
done < <(jq -r '.rules[] | [.rule, .check] | @tsv' "$root/stagecrew.json")
says "implementer: run the checks" "$impl" 'Keep every rule; each names the command that checks it' \
  'Run each check in the worktree before you commit.'
says "critic: rules" "$critic" "**Rules**: \`$(jq -c .rules "$root/stagecrew.json")\`." \
  "A rule the Tester's table records as held on the branch is accepted without re-checking;" \
  'a rule with `check: "none"` is judged like a hard gate;' \
  'a rule the Tester records as already failing on base is not a REVISE item for this change.'
says "critic: old names" "$critic" 'For a renamed or removed name, search for the old name outside the diff.'
says "critic: concrete case" "$critic" 'Every finding names a concrete case as `file:line`'
says "critic: built-in review" "$critic" \
  "\`/code-review high\` on \`feature/parser-5\` against \`$(jq -r .pr_base "$root/stagecrew.json")\`" \
  'never `max` or `ultra`' \
  'A finding you confirm becomes a REVISE item with its `file:line`' 'one you reject is listed with the reason' \
  'When you cannot run it, review without it' 'write `built-in reviews: unavailable — <reason>`'
# A slash command reviews the session directory, never the worktree, so the brief names none it cannot run.
for f in "$critic" "$root/skills/work-issue/stages/critic.md"; do
  ! grep -qF 'security-review' "$f" || fail "critic: mentions security-review: $(grep -nF 'security-review' "$f")"
done
says "critic: head-sha line" "$critic" 'One line `head-sha: <40-hex sha>`, the head of `feature/parser-5` you reviewed' \
  '`git -C /tmp/example-worktree rev-parse feature/parser-5`'
says "critic: deferred forms" "$critic" 'one of the only two forms you may use: `check: <name>`' '`pr-body: <text>`'
says "critic: appended report" "$critic" \
  'The block appended after this brief is the `diff-smells` report of the added lines, or its unavailable line:' \
  'facts for you to judge, not verdicts.'

# AC: the visual brief renders without leftover placeholders, on a run with a visual block.
visual_block='{"start":"npm start","url":"http://localhost:3000","pages":["/","/about"]}'
jq --argjson v "$visual_block" '.visual = $v' "$root/stagecrew.json" >"$work/visual.json"
new_run visual "$work/visual.json"
visual_brief=$root/skills/work-issue/stages/visual.md
run "visual: render" 0 "$render" --stage visual --run "$work/visual/run.json" --config "$work/visual/config.json" \
  --out "$work/out-visual" "${sets[@]}"
expect "visual: model and effort of the critic" '[.model, .effort]' \
  "$(jq -c '[.models.critic, .efforts.critic]' "$root/stagecrew.json")"
rendered=$work/out-visual/visual-round-1.md
if [ -f "$rendered" ]; then
  ! grep -q '{{' "$rendered" || fail "visual: {{ left in the output: $(grep -n '{{' "$rendered")"
  ! grep -q 'placeholders:' "$rendered" || fail "visual: the placeholder line is rendered"
  for value in "$(jq -r .start <<<"$visual_block")" "$(jq -r .url <<<"$visual_block")" "$(jq -c .pages <<<"$visual_block")"; do
    grep -qF "$value" "$rendered" || fail "visual: $value not filled in"
  done
  grep -qF "$(jq -r '.loop.verdicts.visual | keys_unsorted | join(", ")' "$fields")" "$rendered" \
    || fail "visual: verdicts not filled from the schema"
  grep -qE 'scripts/audit-line visual --model [^ ]+ --effort [^ ]+ --verdict <verdict> --round 1`' "$rendered" \
    || fail "visual: no audit-line call: $(grep -n audit-line "$rendered")"
else
  fail "visual: no rendered file"
fi
grep -q 'Only a safety or permission refusal stops you' "$visual_brief" || fail "visual: no refusal rule"
grep -q 'never with `sleep`' "$visual_brief" || fail "visual: no rule against sleep"
says "visual: FAIL and UNAVAILABLE conditions" "$rendered" \
  '**FAIL**: the application does not answer within 60 seconds, a page does not load, a page logs a console error, or a visible criterion does not hold.' \
  '**UNAVAILABLE**: the Playwright MCP tools are not available in the session.'
says "visual: the last 20 log lines" "$rendered" 'with the last 20 lines of the log'
# Review item: the log file stays out of the worktree, so cleanup and later commits never see it.
says "visual: the log outside the worktree" "$rendered" 'its output to a log file outside `/tmp/example-worktree`, made with `mktemp`.'
run "visual: not rendered without the block" 3 "$render" --stage visual --run "$work/repo/run.json" \
  --config "$work/repo/config.json" --out "$work/out-visual" "${sets[@]}"
# AC: the rendered Critic brief reads the visual comment as Spec 6 says.
says "critic: the visual comment" "$critic" \
  '`[stage:visual]` `PASS` is evidence for the visible criteria;' \
  'its `UNAVAILABLE` is noted in your comment and is not by itself a REVISE item.'

review_heading='## Review rules'
review_section="$review_heading"$'\n\n- Name every meaningful literal.\n- Test through the real entry point.'
# The frontmatter carries the heading too, as a YAML comment: it is not the body's section.
printf -- '---\nwork-issue:\n  pr_base: dev\n%s\n---\n\n# Example\n\n## Layout\n\n- A layout line.\n\n' "$review_heading" \
  >"$work/agents-head.md"
{ cat "$work/agents-head.md"; printf '%s\n\n## Later\n\n- A later line.\n' "$review_section"; } >"$work/agents-rules.md"
{ cat "$work/agents-head.md"; printf '## Later\n\n- A later line.\n'; } >"$work/agents-none.md"
# Usage: render_critic <dir> [<argument>]...; renders the critic brief into $work/<dir>, its text in $rendered.
render_critic() {
  local dir=$work/$1
  shift
  run "critic into $dir" 0 "$render" --stage critic --run "$work/repo/run.json" --config "$work/repo/config.json" \
    --out "$dir" "${sets[@]}" "$@"
  rendered=$(cat "$dir"/critic-round-*.md 2>/dev/null) || rendered=''
}
render_critic plain
plain=$rendered
render_critic rules --agents-md "$work/agents-rules.md"
[[ $rendered == *$'\n'"$review_section"$'\n\n## Answer'* ]] || fail "review rules: the section is not inserted before ## Answer"
[[ $rendered != *"layout line"* && $rendered != *"later line"* ]] || fail "review rules: more than the section"
render_critic no-section --agents-md "$work/agents-none.md"
[ "$rendered" = "$plain" ] || fail "review rules: something added without the section"
render_critic no-file --agents-md "$work/none.md"
[ "$rendered" = "$plain" ] || fail "review rules: something added without the file"
! grep -qxF "$review_heading" <<<"$plain" || fail "review rules: a heading without --agents-md"

run "missing --set value" 2 "$render" --stage implementer --run "$work/repo/run.json" --config "$work/repo/config.json" \
  --out "$work/missing" --set slug=example/project --set worktree=/tmp/example-worktree
[[ $err == *"branch: no value"* ]] || fail "missing --set value: stderr: $err"
[ ! -e "$work/missing" ] || fail "missing --set value: output written"

printf 'Round two items.\n{{not_a_placeholder}}\n' >"$work/items.md"
STAGECREW_TMP_DIR=$work/repo STAGECREW_NOW=1000 bash -c 'for p in validator:GO implementer:PASS tester:PASS critic:REVISE; do
  "$0" record "${p%%:*}" "${p#*:}" >/dev/null; done' "$root/scripts/run-state"
run "round 2 with an appended file" 0 "$render" --stage implementer --run "$work/repo/run.json" \
  --config "$work/repo/config.json" --out "$work/out" "${sets[@]}" --append-file "$work/items.md"
expect "round 2: path" .path "\"$work/out/implementer-round-2.md\""
tail -n 5 "$work/out/implementer-round-2.md" >"$work/tail"
printf -- '\n---\n\nRound two items.\n{{not_a_placeholder}}\n' | cmp -s - "$work/tail" \
  || fail "appended file not verbatim after ---: $(cat "$work/tail")"
grep -q '^# Implementer: issue #5 in example/project, round 2$' "$work/out/implementer-round-2.md" \
  || fail "round 2: round not filled"
grep -qF -- '--verdict <verdict> --round 2`' "$work/out/implementer-round-2.md" \
  || fail "round 2: the audit-line call lacks --round 2: $(grep -n audit-line "$work/out/implementer-round-2.md")"

jq 'del(.efforts)' "$root/stagecrew.json" >"$work/no-efforts.json"
new_run no-efforts "$work/no-efforts.json"
run "unset effort" 0 "$render" --stage critic --run "$work/no-efforts/run.json" \
  --config "$work/no-efforts/config.json" --out "$work/out-no-efforts" "${sets[@]}"
expect "unset effort from the schema" '[.model, .effort]' "[\"opus\",$(jq -c .loop.unset_effort "$fields")]"

# A copy of the script and its schema, with fixture briefs in place of the real ones.
fixture=$work/plugin
mkdir -p "$fixture/scripts" "$fixture/skills/work-issue/stages"
cp -f "$render" "$fixture/scripts/"
cp -f "$fields" "$fixture/skills/work-issue/"
# Usage: fixture_brief <name> <want-exit> <brief-text> [<stderr-part>]; renders it as the critic brief.
fixture_brief() {
  printf '%b' "$3" >"$fixture/skills/work-issue/stages/critic.md"
  run "$1" "$2" "$fixture/scripts/render-brief" --stage critic --run "$work/repo/run.json" \
    --config "$work/repo/config.json" --out "$work/out-fixture" "${sets[@]}"
  [ -z "${4:-}" ] || [[ $err == *"$4"* ]] || fail "$1: stderr lacks '$4': $err"
}
fixture_brief "unknown placeholder" 2 '<!-- placeholders: issue -->\n#{{issue}} {{nonsense}}\n' \
  "nonsense: used but not declared"
fixture_brief "a placeholder with a value but not declared" 2 '<!-- placeholders: issue -->\n#{{issue}} {{slug}}\n' \
  "slug: used but not declared"
fixture_brief "declared but not used" 2 '<!-- placeholders: issue slug -->\n#{{issue}}\n' "slug: declared but not used"
fixture_brief "declared without a value" 2 '<!-- placeholders: nonsense -->\n{{nonsense}}\n' "nonsense: no value"
fixture_brief "malformed placeholder" 2 '<!-- placeholders: -->\n{{ issue }}\n' "not a {{name}} placeholder"
fixture_brief "no placeholder line" 2 '#{{issue}}\n' "first line"
[ ! -e "$work/out-fixture" ] || fail "a placeholder error wrote output"
fixture_brief "dotted names and computed values" 0 \
  '<!-- placeholders: models markers.critic_items stage plugin_dir issue -->\n{{models}}|{{markers.critic_items}}|{{stage}}|{{plugin_dir}}|{{issue}}\n'
[ "$(cat "$work/out-fixture/critic-round-2.md")" = \
  "$(jq -c .standards.models "$work/repo/config.json")|$(jq -r .markers.critic_items "$fields")|critic|$fixture|$issue" ] \
  || fail "dotted names and computed values: $(cat "$work/out-fixture/critic-round-2.md")"
fixture_brief "filled values are not scanned again" 0 '<!-- placeholders: slug -->\n{{slug}}\n'
run "a --set value that names a placeholder" 0 "$fixture/scripts/render-brief" --stage critic --run "$work/repo/run.json" \
  --config "$work/repo/config.json" --out "$work/out-fixture" --set 'slug={{issue}}'
[ "$(cat "$work/out-fixture/critic-round-2.md")" = '{{issue}}' ] || fail "a filled value was scanned again"

run "a dispatched stage without a brief" 3 "$fixture/scripts/render-brief" --stage tester --run "$work/repo/run.json" \
  --config "$work/repo/config.json" --out "$work/out" "${sets[@]}"
[[ $err == *"no brief for tester"* ]] || fail "a dispatched stage without a brief: stderr: $err"
run "a scripted stage" 3 "$render" --stage closer --run "$work/repo/run.json" --config "$work/repo/config.json" --out "$work/out"
run "usage" 3 "$render" --stage critic
run "unknown argument" 3 "$render" --stage critic --run "$work/repo/run.json" --config "$work/repo/config.json" \
  --out "$work/out" --bogus x
run "unreadable run" 3 "$render" --stage critic --run "$work/none.json" --config "$work/repo/config.json" --out "$work/out"
run "unreadable append file" 3 "$render" --stage critic --run "$work/repo/run.json" \
  --config "$work/repo/config.json" --out "$work/out" --append-file "$work/none.md"

[ "$failures" -eq 0 ] && echo "render-brief: all passed"
exit $((failures > 0))
