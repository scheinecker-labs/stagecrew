#!/usr/bin/env bash
# Usage: tests/integration/work-issue.test.sh
# Drives fixture issues through the sequence of skills/work-issue/SKILL.md against tests/stubs/gh and
# a git repository built at runtime. Dispatched stages answer with stubbed comments; the Tester and
# the Closer run as scripts. Also checks the size and the fixed sentences of SKILL.md and preflight.md.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
scripts=$root/scripts
skill=$root/skills/work-issue/SKILL.md
preflight=$root/skills/work-issue/preflight.md
fields=$root/skills/work-issue/config-fields.json
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
export TMPDIR=$work/tmp
mkdir -p "$TMPDIR" "$work/bin"
failures=0
repo=example/project
issue=11
pr=12
head=$(printf '%040d' "$pr")
branch=feature/entry-$issue
pr_branch=feature/resumed-$issue
prior_reviewed=$head
prepare=:
max_total_bytes=30720
max_preflight_bytes=15360
max_steps=40
tester_verdicts=(PASS FAIL ERROR UNAVAILABLE)
approve_label=$(jq -r .labels.merge_approved "$fields")
rethink_label=$(jq -r .labels.rethink "$fields")
items_heading=$(jq -r .markers.critic_items "$fields")
summary_marker=$(jq -r .markers.implementer_summary "$fields")
critic_item="blocker: the claim stays after a stop"
released_marker='## [claim:released]'
smells_unavailable='diff-smells: unavailable — '
smells_base=''
spec_unavailable='spec-check: unavailable — '
gaps_heading='## [spec-check] gaps'
# The Critic's answer: critic_head=0 leaves out its head-sha line, critic_tail follows its verdict
# on the first line, and critic_exit is the exit scripts/critic-verdict must give. On any other
# than 0 the parent records nothing and the drive ends with the Critic's comment refused.
critic_head=1 critic_tail='' critic_exit=0
# The approver holds a custom repository role that GitHub lets push: the Closer merges because of
# the push right GitHub reports, whatever the role is named.
approver_role=release-manager
# The only git identity is the fixture's own, in a global config inside the temp dir.
export GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --file "$GIT_CONFIG_GLOBAL" user.name 'Example Author'
git config --file "$GIT_CONFIG_GLOBAL" user.email 1+example@users.noreply.github.com

# The shared stub lacks the login check and PR creation; this wrapper adds both, the PR as open PR $pr.
export STUB_GH=$root/tests/stubs/gh STUB_PR=$pr STUB_ISSUE=$issue
cat >"$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-} ${2:-}" in
  "auth status") ;;
  "pr create")
    printf '%s\n' "$*" >>"$GH_STUB_DIR/calls"
    jq --argjson n "$STUB_PR" --arg b "Closes #$STUB_ISSUE" '. + [{number: $n, body: $b}]' "$GH_STUB_DIR/prs.json" >"$GH_STUB_DIR/prs.new"
    mv -f "$GH_STUB_DIR/prs.new" "$GH_STUB_DIR/prs.json" ;;
  *) exec "$STUB_GH" "$@" ;;
esac
EOF
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: run <name> <want-exit> <command>...; leaves stdout in $out and stderr in $err; returns 1
# on another exit.
run() {
  local name=$1 want=$2 rc=0
  shift 2
  "$@" >"$work/stdout" 2>"$work/stderr" || rc=$?
  out=$(<"$work/stdout") err=$(<"$work/stderr")
  [ "$rc" -eq "$want" ] || { fail "$name: exit $rc, want $want; stdout: $out; stderr: $err"; return 1; }
}

git init --quiet --bare "$work/origin.git"
git clone --quiet "$work/origin.git" "$work/seed" 2>/dev/null
git -C "$work/seed" switch --quiet -c dev
# The seed's rules: one with a check the seed can run, one with check "none"; the Tester runs the
# first on both refs and lists the second, and the Implementer brief names both.
held_rule='The entry stays runnable' held_check=true
judged_rule='Names say what a thing is' judged_reason='no tool can tell'
jq --arg hr "$held_rule" --arg hc "$held_check" --arg jr "$judged_rule" --arg jw "$judged_reason" \
  'del(.test_layers) | .pr_base = "dev" | .syntax_check = "true" | .smoke_test = "true"
   | .rules = [{rule: $hr, check: $hc}, {rule: $jr, check: "none", reason: $jw}]' \
  "$root/stagecrew.json" >"$work/seed/stagecrew.json"
git -C "$work/seed" add stagecrew.json
git -C "$work/seed" commit --quiet -m "initial"
git -C "$work/seed" push --quiet origin dev
layer=$("$scripts/config-check" "$work/seed" | jq -r '.standards.test_layers[0].name')
plan_section=('## Test Plan' "- \`tests/entry.test.sh\`: run in layer \`$layer\`.")
body_head=('## Idea' 'An entry.' '## Spec' '1. The entry.' '## Acceptance Criteria' '- [ ] `true` exits 0'
  '## Files to Touch' '- `stagecrew.json`')
body_tail=('## Out of Scope' '- Anything else.')
clean_body=$(printf '%s\n' "${body_head[@]}" "${plan_section[@]}" "${body_tail[@]}")
issue_body=$clean_body

# Usage: fixture <name>; a new checkout and stub directory: an issue with $issue_body as its body,
# none when empty, and without comments, no open PR,
# and the API answers the Closer reads for PR $pr, approved after its last push, with no CI.
fixture() {
  export GH_STUB_DIR=$work/$1/gh
  checkout=$work/$1/checkout
  local api=$GH_STUB_DIR/api/repos/$repo
  mkdir -p "$api/pulls" "$api/issues/$pr" "$api/commits/$head" "$api/actions" "$api/collaborators/owner" "$api/contents/.github"
  git clone --quiet --branch dev "$work/origin.git" "$checkout"
  jq -n --arg b "$issue_body" '{labels: [], comments: []} + if $b == "" then {} else {body: $b} end' >"$GH_STUB_DIR/issue.json"
  echo '[]' >"$GH_STUB_DIR/prs.json"
  jq -n --argjson n "$pr" --arg h "$head" --arg r "$branch" --arg l "$approve_label" --arg b "Closes #$issue" \
    --arg repo "$repo" '{number: $n, state: "open", title: "feat: entry", body: $b, labels: [{name: $l}],
      head: {sha: $h, ref: $r, repo: {full_name: $repo}}}' >"$api/pulls/$pr.json"
  jq -n --arg h "$head" '{total_count: 1, workflow_runs: [{head_sha: $h, created_at: "2026-12-01T10:00:00Z"}]}' >"$api/actions/runs.json"
  jq -n --arg l "$approve_label" '[{event: "labeled", label: {name: $l}, actor: {login: "owner"}, created_at: "2026-12-01T11:00:00Z"}]' \
    >"$api/issues/$pr/timeline.json"
  jq -n --arg r "$approver_role" '{role_name: $r, user: {login: "owner", permissions: {push: true}}}' \
    >"$api/collaborators/owner/permission.json"
  : >"$api/contents/.github/workflows.404"
}

# Usage: [reviewed=<sha>] stage_comment <stage> <verdict> <model> <effort>; prints the stubbed comment
# of a dispatched stage, ending with the audit line; a Critic's names <sha> as its head-sha.
stage_comment() {
  printf '## [stage:%s] %s\n\n' "$1" "$2"
  case $1 in
    implementer) printf '%s change of round %s\n\n' "$summary_marker" "$(jq .round "$state")" ;;
    critic)
      if [ -n "${reviewed:-}" ]; then printf 'head-sha: %s\n\n' "$reviewed"; fi
      if [ "$2" = REVISE ]; then printf '%s\n\n- %s\n\n' "$items_heading" "$critic_item"; fi
      printf 'severity: {"blocker":%d,"important":0,"nit":0,"unverified":0,"deferred":0}\n\n' "$([ "$2" = REVISE ] && echo 1 || echo 0)" ;;
  esac
  "$scripts/audit-line" "$1" --model "$3" --effort "$4" --verdict "$2"
}

# Usage: smells; runs scripts/diff-smells on the worktree against $smells_base, origin/<pr_base> when
# empty, and leaves what the Critic's brief gets in $keep/smells.md.
smells() {
  local rc=0 base=${smells_base:-origin/$(jq -r .standards.pr_base "$config")}
  "$scripts/diff-smells" "$worktree" "$base" HEAD >"$keep/smells.md" 2>"$keep/smells.err" || rc=$?
  case $rc in
    0) ;;
    3) printf '%s%s\n' "$smells_unavailable" "$(<"$keep/smells.err")" >"$keep/smells.md" ;;
    *) fail "$name: diff-smells exit $rc: $(<"$keep/smells.err")"; return 1 ;;
  esac
}

# Usage: spec_check; runs scripts/spec-check on the issue before the Validator. Exit 2 posts the gaps
# and records the Validator's STOP, setting spec_gaps; exit 3 leaves the line for the brief in
# $keep/spec-check.md.
spec_check() {
  local rc=0
  spec_gaps=0
  rm -f "$keep/spec-check.md"
  "$scripts/spec-check" "$worktree" --issue "$repo" "$issue" >"$keep/spec-check.json" 2>"$keep/spec-check.err" || rc=$?
  case $rc in
    0) ;;
    2)
      spec_gaps=1
      { printf '%s\n\n' "$gaps_heading"
        jq -r '.gaps[] | "- \(.section), line \(.line // "none"): \(.problem)"
          + if .proposals == [] then "" else "; proposals: \(.proposals | map("`\(.)`") | join(", "))" end' \
          "$keep/spec-check.json"; } >"$keep/gaps.md"
      gh issue comment "$issue" --repo "$repo" --body "$(<"$keep/gaps.md")"
      run "$name: record spec-check" 0 "$scripts/run-state" record validator STOP --detail-file "$keep/spec-check.json" ;;
    3) printf '%s%s\n' "$spec_unavailable" "$(<"$keep/spec-check.err")" >"$keep/spec-check.md" ;;
    *) fail "$name: spec-check exit $rc: $(<"$keep/spec-check.err")"; return 1 ;;
  esac
}

# Usage: dispatch; renders the brief of the stage in $step, answers with the next stubbed verdict,
# posts and records it. A Critic's answer names the worktree's head as its head-sha unless
# critic_head is 0; a refused one sets refused and records nothing.
dispatch() {
  local stage model effort want next verdict comment reviewed=''
  stage=$(jq -r .stage <<<"$step") model=$(jq -r .model <<<"$step") effort=$(jq -r .effort <<<"$step")
  comment=$keep/$stage.md
  dispatches=$((dispatches + 1))
  want=$(jq -r --arg s "$stage" '"\(.stages[$s].model) \(.stages[$s].effort // "default")"' "$config")
  [ "$model $effort" = "$want" ] || fail "$name: dispatch of $stage with model and effort '$model $effort', want '$want'"
  local appended=()
  if [ "$stage" = implementer ] && [ -f "$keep/sent-back.md" ]; then appended=(--append-file "$keep/sent-back.md"); fi
  if [ "$stage" = critic ]; then smells || return 1; appended=(--append-file "$keep/smells.md"); fi
  if [ "$stage" = validator ] && [ -f "$keep/spec-check.md" ]; then appended=(--append-file "$keep/spec-check.md"); fi
  run "$name: render-brief $stage" 0 "$scripts/render-brief" --stage "$stage" --run "$state" --config "$config" \
    --out "$tmp/briefs" --set slug="$repo" --set branch="$run_branch" --set worktree="$worktree" \
    "${appended[@]+"${appended[@]}"}" || return 1
  [ "$(jq -r '"\(.model) \(.effort)"' <<<"$out")" = "$model $effort" ] || fail "$name: render-brief $stage: $out"
  [ -s "$(jq -r .path <<<"$out")" ] || fail "$name: no brief for $stage at $out"
  # A copy outlives the temporary directory the Closer removes.
  cp "$(jq -r .path <<<"$out")" "$keep/brief-${#briefs[@]}.md"
  briefs+=("$keep/brief-${#briefs[@]}.md")
  next=${queue[0]:-none}
  queue=("${queue[@]:1}")
  [ "${next%%:*}" = "$stage" ] || { fail "$name: dispatched $stage, the next stubbed verdict is $next"; return 1; }
  verdict=${next#*:}
  [ "$critic_head" -eq 0 ] || reviewed=$(git -C "$worktree" rev-parse HEAD)
  reviewed=$reviewed stage_comment "$stage" "$verdict" "$model" "$effort" >"$comment"
  if [ "$stage" = critic ] && [ -n "$critic_tail" ]; then
    { printf '%s%s\n' "$(head -1 "$comment")" "$critic_tail"; tail -n +2 "$comment"; } >"$comment.new"
    mv -f "$comment.new" "$comment"
  fi
  gh issue comment "$issue" --repo "$repo" --body "$(<"$comment")"
  [ "$(tail -1 "$comment")" = "model: $model, effort: $effort, stage: $stage, verdict: $verdict" ] \
    || fail "$name: $stage comment ends with $(tail -1 "$comment")"
  if [ "$stage" = critic ]; then
    local rc=0
    run "$name: critic-verdict" "$critic_exit" "$scripts/critic-verdict" "$comment" || rc=1
    printf '%s\n' "$out" >"$keep/critic-verdict.out"
    printf '%s\n' "$err" >"$keep/critic-verdict.err"
    [ "$rc" -eq 0 ] || return 1
    if [ "$critic_exit" -ne 0 ]; then
      actions+=("refused critic: exit $critic_exit")
      refused=1
      return 0
    fi
    verdict=$(jq -r .record <<<"$out")
    : >"$keep/deferred"
    run "$name: record critic" 0 "$scripts/run-state" record critic "$verdict" --deferred-file "$keep/deferred" || return 1
  else
    run "$name: record $stage" 0 "$scripts/run-state" record "$stage" "$verdict" --detail-file "$comment" || return 1
  fi
  if [ "$(jq -r --arg s "$stage" --arg v "$verdict" '.loop.verdicts[$s][$v]' "$fields")" = revise ]; then
    cp -f "$comment" "$keep/sent-back.md"
  fi
}

# Usage: script_stage; runs the scripted stage in $step and records its verdict.
script_stage() {
  local stage rc=0 number
  stage=$(jq -r .stage <<<"$step")
  case $stage in
    tester)
      "$scripts/tester" "$worktree" --run "$state" --config "$config" >"$keep/tester.json" 2>"$keep/tester.err" || rc=$?
      run "$name: record tester" 0 "$scripts/run-state" record tester "${tester_verdicts[$rc]}" --detail-file "$keep/tester.json" ;;
    closer)
      run "$name: pr-form" 0 "$scripts/pr-form" "$checkout" "$issue" --run "$state" || return 1
      printf '%s\n' "$out" >"$tmp/pr-body.md"
      number=$(gh pr list --repo "$repo" --head "$run_branch" --state open --json number | jq -r '.[0].number // empty')
      if [ -z "$number" ]; then
        gh pr create --repo "$repo" --base dev --head "$run_branch" --title "feat: entry" --body-file "$tmp/pr-body.md"
        number=$(gh pr list --repo "$repo" --head "$run_branch" --state open --json number | jq -r '.[0].number // empty')
      else
        gh api -X PATCH "repos/$repo/pulls/$number" -F body=@"$tmp/pr-body.md"
      fi
      "$scripts/closer" "$repo" "$issue" "$number" --run "$state" --config "$config" >"$keep/closer.json" 2>"$keep/closer.err" || rc=$?
      if [ "$(jq -r .verdict "$keep/closer.json")" = merged ]; then
        merged=1
        [ ! -e "$tmp" ] || fail "$name: the temporary directory $tmp is still there after merged"
      else
        run "$name: record closer" 0 "$scripts/run-state" record closer "$(jq -r .verdict "$keep/closer.json")"
      fi ;;
    *) fail "$name: no script for $stage"; return 1 ;;
  esac
}

# Usage: replay <route>; records the issue's latest comment of each stage, up to the Critic's
# APPROVE on route merge, up to the Implementer's PASS on route critic.
replay() {
  local pair stage verdict comment pairs=(validator:GO implementer:PASS)
  [ "$1" = critic ] || pairs+=(tester:PASS critic:APPROVE)
  for pair in "${pairs[@]}"; do
    stage=${pair%%:*} verdict=${pair#*:} comment=$keep/replay-${pair%%:*}.md
    jq -r --arg h "## [stage:$stage] $verdict" '[.comments[].body | select(split("\n")[0] == $h)] | last // empty' \
      "$GH_STUB_DIR/issue.json" >"$comment"
    [ -s "$comment" ] || { fail "$name: no $pair comment to replay"; return 1; }
    if [ "$stage" = critic ]; then
      run "$name: critic-verdict" 0 "$scripts/critic-verdict" "$comment" || return 1
      : >"$keep/deferred"
      run "$name: replay critic" 0 "$scripts/run-state" record critic "$(jq -r .record <<<"$out")" --deferred-file "$keep/deferred" || return 1
    else
      run "$name: replay $stage" 0 "$scripts/run-state" record "$stage" "$verdict" --detail-file "$comment" || return 1
    fi
  done
}

# Usage: open_pr; what an earlier run left: PR $pr open from $pr_branch, which the remote carries,
# the stage comments up to the Critic's APPROVE of $prior_reviewed (no head-sha when empty), and
# that run's claim released.
open_pr() {
  local pair prior=$work/$name/prior-run.json
  git -C "$work/seed" switch --quiet -c "$pr_branch"
  echo change >"$work/seed/change.txt"
  git -C "$work/seed" add change.txt
  git -C "$work/seed" commit --quiet -m "feat: entry"
  git -C "$work/seed" push --quiet origin "$pr_branch"
  git -C "$work/seed" switch --quiet dev
  jq --arg r "$pr_branch" '.head.ref = $r' "$GH_STUB_DIR/api/repos/$repo/pulls/$pr.json" >"$prior"
  mv -f "$prior" "$GH_STUB_DIR/api/repos/$repo/pulls/$pr.json"
  jq -n --argjson n "$pr" --arg b "Closes #$issue" '[{number: $n, body: $b}]' >"$GH_STUB_DIR/prs.json"
  echo '{"round": 1}' >"$prior"
  gh issue comment "$issue" --repo "$repo" --body "## [claim] earlier-run"
  for pair in validator:GO implementer:PASS tester:PASS critic:APPROVE; do
    gh issue comment "$issue" --repo "$repo" \
      --body "$(state=$prior reviewed=$prior_reviewed stage_comment "${pair%%:*}" "${pair#*:}" opus high)"
  done
  gh issue comment "$issue" --repo "$repo" --body "$released_marker earlier-run"
}

# Usage: drive <name> <stage:verdict>...; the sequence of SKILL.md on a new fixture, answering each
# dispatched stage with the next stubbed verdict. Leaves the actions taken in $actions, the last
# round in $round, and the driver's own files, brief copies among them, in $keep.
drive() {
  name=$1
  shift
  queue=("$@") actions=() briefs=() merged=0 refused=0
  fixture "$name"
  keep=$work/$name/keep
  mkdir -p "$keep"
  "$prepare"
  run "$name: preflight-probe" 0 "$scripts/preflight-probe" || return 1
  export STAGECREW_TMP_DIR
  STAGECREW_TMP_DIR=$(jq -r .tmp_dir <<<"$out")
  tmp=$STAGECREW_TMP_DIR config=$STAGECREW_TMP_DIR/config.json state=$STAGECREW_TMP_DIR/run.json
  [[ $tmp == "$TMPDIR"/* ]] || fail "$name: tmp_dir $tmp is not under TMPDIR"
  run "$name: config-check" 0 "$scripts/config-check" "$checkout" || return 1
  printf '%s\n' "$out" >"$config"
  run "$name: claim-id" 0 "$scripts/claim-id" || return 1
  agent=$out
  # An open PR that closes the issue makes claim acquire refuse; the run then resumes.
  local refusal resume_pr='' route=''
  refusal=$(jq 'if length > 0 then 2 else 0 end' "$GH_STUB_DIR/prs.json")
  run "$name: claim acquire" "$refusal" "$scripts/claim" acquire "$repo" "$issue" --agent-id "$agent" || return 1
  run_branch=$branch
  if [ "$refusal" -ne 0 ]; then
    run "$name: claim resume-route" 0 "$scripts/claim" resume-route "$repo" "$issue" || return 1
    route=$(jq -r .route <<<"$out")
    case $route in merge | critic) ;; *) fail "$name: route $out, want merge or critic"; return 1 ;; esac
    resume_pr=$(jq -r .pr <<<"$out")
    actions+=("resume #$resume_pr $route")
    run_branch=$(gh api "repos/$repo/pulls/$resume_pr" | jq -r .head.ref)
  fi
  run "$name: worktree create" 0 "$scripts/worktree" create "$checkout" "$issue" --branch "$run_branch" || return 1
  worktree=$(jq -r .worktree_path <<<"$out") reused=$(jq -r '"\(.reused) \(.branch)"' <<<"$out")
  run "$name: run-state init" 0 "$scripts/run-state" init "$issue" --config "$config" || return 1
  [ -z "$resume_pr" ] || replay "$route" || return 1
  local steps=0 action
  while :; do
    steps=$((steps + 1))
    [ "$steps" -le "$max_steps" ] || { fail "$name: no end after $max_steps steps"; return 1; }
    run "$name: next-step" 0 "$scripts/next-step" "$state" || return 1
    step=$out action=$(jq -r .action <<<"$out") round=$(jq .round "$state")
    case $action in
      dispatch)
        if [ "$(jq -r .stage <<<"$step")" = validator ]; then
          spec_check || return 1
          if [ "$spec_gaps" -eq 1 ]; then actions+=("spec-check gaps"); continue; fi
        fi
        actions+=("dispatch $(jq -r .stage <<<"$step")"); dispatch || return 1 ;;
      script) actions+=("script $(jq -r .stage <<<"$step")"); script_stage || return 1 ;;
      *) break ;;
    esac
    [ "$merged" -eq 0 ] || { actions+=("done closer: merged"); return 0; }
    [ "$refused" -eq 0 ] || return 0
  done
  actions+=("$(jq -r '"\(.action) \(.stage): \(.reason)"' <<<"$step")")
  [ "$action" != done ] || return 0
  if [ "$(jq -r .reason <<<"$step")" = revise-cap ]; then
    actions+=(rethink)
    run "$name: rethink" 0 "$scripts/rethink" "$repo" "$issue" || return 1
  fi
  actions+=(release)
  run "$name: claim release" 0 "$scripts/claim" release "$repo" "$issue" --agent-id "$agent" --reason "$(jq -r .reason <<<"$step")" || return 1
  actions+=(cleanup)
  run "$name: worktree cleanup" 0 "$scripts/worktree" cleanup || return 1
}

# Usage: expect_actions <want>...; the actions of the last drive, in order.
expect_actions() {
  local IFS=,
  [ "${actions[*]}" = "$*" ] || fail "$name: actions are ${actions[*]}, want $*"
}

releases() { jq -r --arg m "$released_marker" '[.comments[].body | select(startswith($m))] | .[]' "$GH_STUB_DIR/issue.json"; }
release_count() { jq --arg m "$released_marker" '[.comments[].body | select(startswith($m))] | length' "$GH_STUB_DIR/issue.json"; }
calls() { cat "$GH_STUB_DIR/calls" 2>/dev/null || true; }

# Usage: claimed_and_removed; the run posted its claim comment, and its worktree is removed.
claimed_and_removed() {
  ! jq -e --arg c "## [claim] $agent" '[.comments[].body] | index($c) == null' "$GH_STUB_DIR/issue.json" >/dev/null \
    || fail "$name: the run never claimed the issue"
  [ ! -e "$tmp/worktree.json" ] && [ ! -e "$worktree" ] || fail "$name: the worktree $worktree is still there"
}

dispatches=0
drive happy validator:GO implementer:PASS critic:APPROVE || fail "happy: the drive ended early"
expect_actions "dispatch validator" "dispatch implementer" "script tester" "dispatch critic" "script closer" \
  "done closer: merged"
[ "$(release_count)" -eq 1 ] || fail "happy: $(release_count) claim releases, want the Closer's one: $(releases)"
[[ $(releases) == *"merged with PR #$pr"* ]] || fail "happy: the release is not the Closer's: $(releases)"
claimed_and_removed
calls | grep -q '^pr create' || fail "happy: no PR was opened: $(calls)"
jq -e '.verdict == "PASS"' "$keep/tester.json" >/dev/null || fail "happy: tester: $(cat "$keep/tester.json" "$keep/tester.err")"
jq -e --arg r "$held_rule" '[.rules[] | {rule, base_exit, branch_exit}] == [{rule: $r, base_exit: 0, branch_exit: 0}]' \
  "$keep/tester.json" >/dev/null || fail "happy: tester rules: $(jq -c .rules "$keep/tester.json")"
for line in "| $held_rule | pass | pass | held |" "not checked by script: $judged_rule ($judged_reason)"; do
  jq -e --arg l "$line" 'any(.comments[].body; startswith("## [stage:tester]") and any(split("\n")[]; . == $l))' \
    "$GH_STUB_DIR/issue.json" >/dev/null || fail "happy: the tester comment lacks the line: $line"
done
for rule in "$held_rule" "$judged_rule"; do
  grep -qF -- "$rule" "${briefs[1]}" || fail "happy: the implementer brief lacks the rule: $rule"
done
[ "${#queue[@]}" -eq 0 ] || fail "happy: stubbed verdicts left over: ${queue[*]}"
jq -e 'has("findings") and has("ratio") and has("skipped")' "$keep/smells.md" >/dev/null \
  || fail "happy: diff-smells printed no report: $(cat "$keep/smells.md" "$keep/smells.err")"
[[ $(<"${briefs[2]}") == *"$(<"$keep/smells.md")" ]] || fail "happy: the critic brief lacks the diff-smells report"
jq -e '.gaps == []' "$keep/spec-check.json" >/dev/null || fail "happy: spec-check before the Validator: $(cat "$keep/spec-check.json" "$keep/spec-check.err")"

smells_base=origin/missing-base
drive smells-unavailable validator:GO implementer:PASS critic:APPROVE || fail "smells-unavailable: the drive ended early"
smells_base=''
expect_actions "dispatch validator" "dispatch implementer" "script tester" "dispatch critic" "script closer" \
  "done closer: merged"
[[ $(<"$keep/smells.err") == 'diff-smells: unavailable: '* ]] || fail "smells-unavailable: stderr $(<"$keep/smells.err")"
grep -qxF "$smells_unavailable$(<"$keep/smells.err")" "${briefs[2]}" \
  || fail "smells-unavailable: the critic brief lacks the line $smells_unavailable$(<"$keep/smells.err")"
! grep -qF '"findings"' "${briefs[2]}" || fail "smells-unavailable: the critic brief carries a report"

# AC 1: an APPROVE without a head-sha line stops at the parent, before the Closer, and the run
# still waits for a Critic verdict.
critic_head=0 critic_exit=5
drive critic-no-head validator:GO implementer:PASS critic:APPROVE || fail "critic-no-head: the drive ended early"
critic_head=1 critic_exit=0
expect_actions "dispatch validator" "dispatch implementer" "script tester" "dispatch critic" "refused critic: exit 5"
jq -e '.verdict == "APPROVE" and .record == null' "$keep/critic-verdict.out" >/dev/null \
  || fail "critic-no-head: critic-verdict stdout $(<"$keep/critic-verdict.out")"
grep -qF 'no head-sha' "$keep/critic-verdict.err" || fail "critic-no-head: critic-verdict stderr $(<"$keep/critic-verdict.err")"
run "critic-no-head: next-step after the refusal" 0 "$scripts/next-step" "$state" \
  && { jq -e '.action == "dispatch" and .stage == "critic"' <<<"$out" >/dev/null || fail "critic-no-head: next-step $out"; }
! calls | grep -q '^pr create' || fail "critic-no-head: a PR was opened"

# AC 2: an APPROVE with text after the verdict on its first line is malformed at the parent.
critic_tail=' extra' critic_exit=2
drive critic-heading validator:GO implementer:PASS critic:APPROVE || fail "critic-heading: the drive ended early"
critic_tail='' critic_exit=0
expect_actions "dispatch validator" "dispatch implementer" "script tester" "dispatch critic" "refused critic: exit 2"
jq -e '.record == null and .verdict == null' "$keep/critic-verdict.out" >/dev/null \
  || fail "critic-heading: critic-verdict stdout $(<"$keep/critic-verdict.out")"
grep -qF 'not exactly' "$keep/critic-verdict.err" || fail "critic-heading: critic-verdict stderr $(<"$keep/critic-verdict.err")"
! calls | grep -q '^pr create' || fail "critic-heading: a PR was opened"

drive validator-stop validator:STOP || fail "validator-stop: the drive ended early"
expect_actions "dispatch validator" "stop validator: validator STOP" release cleanup
[ "$(release_count)" -eq 1 ] || fail "validator-stop: $(release_count) claim releases, want 1: $(releases)"
[[ $(releases) == *"validator STOP"* ]] || fail "validator-stop: the release does not name the reason: $(releases)"
claimed_and_removed
! calls | grep -q '^pr create' || fail "validator-stop: a PR was opened"

issue_body=$(printf '%s\n' "${body_head[@]}" '- `stagecrew.yml`' "${body_tail[@]}")
drive spec-check-stop || fail "spec-check-stop: the drive ended early"
issue_body=$clean_body
expect_actions "spec-check gaps" "stop validator: validator STOP" release cleanup
[ "${#briefs[@]}" -eq 0 ] || fail "spec-check-stop: briefs rendered: ${briefs[*]}"
gap_line="- Files to Touch, line $((${#body_head[@]} + 1)): not tracked and not under ### New: stagecrew.yml; proposals: \`stagecrew.json\`"
jq -e --arg h "$gaps_heading" --arg l "$gap_line" \
  'any(.comments[].body; startswith($h) and contains("Test Plan") and any(split("\n")[]; . == $l))' "$GH_STUB_DIR/issue.json" >/dev/null \
  || fail "spec-check-stop: no comment starting $gaps_heading that names the Test Plan and has the line: $gap_line"
[ "$(release_count)" -eq 1 ] || fail "spec-check-stop: $(release_count) claim releases, want 1: $(releases)"
claimed_and_removed

issue_body=''
drive spec-check-unavailable validator:STOP || fail "spec-check-unavailable: the drive ended early"
issue_body=$clean_body
expect_actions "dispatch validator" "stop validator: validator STOP" release cleanup
[[ $(<"$keep/spec-check.err") == 'spec-check: unavailable: '* ]] || fail "spec-check-unavailable: stderr $(<"$keep/spec-check.err")"
grep -qxF "$spec_unavailable$(<"$keep/spec-check.err")" "${briefs[0]}" \
  || fail "spec-check-unavailable: the validator brief lacks the line $spec_unavailable$(<"$keep/spec-check.err")"

revise_cap=$(jq .standards.revise_cap "$config")
round_trip=(implementer:PASS critic:REVISE)
cap_queue=(validator:GO) cap_actions=("dispatch validator")
for _ in $(seq "$revise_cap"); do
  cap_queue+=("${round_trip[@]}")
  cap_actions+=("dispatch implementer" "script tester" "dispatch critic")
done
drive revise-cap "${cap_queue[@]}" || fail "revise-cap: the drive ended early"
expect_actions "${cap_actions[@]}" "stop implementer: revise-cap" rethink release cleanup
jq -e --arg l "$rethink_label" 'any(.labels[]; .name == $l)' "$GH_STUB_DIR/issue.json" >/dev/null \
  || fail "revise-cap: the issue lacks the label $rethink_label"
[ "$(release_count)" -eq 1 ] || fail "revise-cap: $(release_count) claim releases, want 1: $(releases)"
claimed_and_removed
grep -qF -- "- $critic_item" "${briefs[3]}" || fail "revise-cap: the second implementer brief lacks the Critic's item"
[ "$dispatches" -gt 0 ] || fail "no dispatch was checked for model and effort"

prepare=open_pr
drive merge || fail "merge: the drive ended early"
prepare=:
expect_actions "resume #$pr merge" "script closer" "done closer: merged"
[ "$reused" = "true $pr_branch" ] || fail "merge: the worktree's reused and branch are '$reused', want 'true $pr_branch'"
! calls | grep -q '^pr create' || fail "merge: a second PR was opened"
calls | grep -qF "api -X PATCH repos/$repo/pulls/$pr" || fail "merge: the open PR's body was not refreshed"
[ "$(release_count)" -eq 1 ] || fail "merge: $(release_count) claim releases, want the earlier run's one: $(releases)"
! grep -qF "## [claim] $agent" "$GH_STUB_DIR/issue.json" || fail "merge: the run claimed an issue with an open PR"
[ ! -e "$worktree" ] || fail "merge: the worktree $worktree is still there"
[ ! -e "$keep/spec-check.json" ] || fail "merge: spec-check ran on the merge route"

# The earlier run's APPROVE names no head-sha: the Tester and the Critic run again on the PR branch,
# and the Critic's REVISE goes back to the Implementer there.
prepare=open_pr pr_branch=feature/revised-$issue prior_reviewed=''
drive critic critic:REVISE implementer:PASS critic:APPROVE || fail "critic: the drive ended early"
prepare=:
expect_actions "resume #$pr critic" "script tester" "dispatch critic" "dispatch implementer" "script tester" \
  "dispatch critic" "script closer" "done closer: merged"
[ "$reused" = "true $pr_branch" ] || fail "critic: the worktree's reused and branch are '$reused', want 'true $pr_branch'"
[ "$round" -eq 2 ] || fail "critic: the run ended in round $round, want 2"
grep -qF -- "- $critic_item" "${briefs[1]:-/dev/null}" || fail "critic: the implementer brief lacks the Critic's item"
! calls | grep -q '^pr create' || fail "critic: a second PR was opened"
calls | grep -qF "api -X PATCH repos/$repo/pulls/$pr" || fail "critic: the open PR's body was not refreshed"
! grep -qF "## [claim] $agent" "$GH_STUB_DIR/issue.json" || fail "critic: the run claimed an issue with an open PR"
[ ! -e "$keep/spec-check.json" ] || fail "critic: spec-check ran on the critic route"

total=$(cat "$skill" "$preflight" | wc -c)
[ "$total" -le "$max_total_bytes" ] || fail "SKILL.md and preflight.md: $total bytes, over $max_total_bytes"
[ "$(wc -c <"$preflight")" -le "$max_preflight_bytes" ] || fail "preflight.md: over $max_preflight_bytes bytes"

flat=$(tr '\n' ' ' <"$skill" | tr -s ' ')
for sentence in \
  'Dispatch the stage with the `model` and `effort` that `next-step` printed.' \
  'Pass both to the Agent tool as its `model` and `effort` parameters' \
  'Its last line is the audit line, which names that model and that effort' \
  'Only a safety or permission refusal stops a stage: a hook or gate that denies or asks, the merge gate, a permission denial.' \
  'A harness usage hint is not a refusal: follow it, and the stage continues.' \
  'run `scripts/run-state wait-start` before the wait and `scripts/run-state wait-end` after it. That time does not count against the wallclock.' \
  'one list line per gap (its section, line, problem and proposals, if any)'; do
  [[ $flat == *"$sentence"* ]] || fail "SKILL.md lacks: $sentence"
done

# The steps the drive above takes, in the order SKILL.md names them.
last=0
for step_text in scripts/preflight-probe scripts/config-check scripts/claim-id 'scripts/claim acquire' \
  'scripts/claim resume-route' '--jq .head.ref' 'scripts/worktree create' 'scripts/run-state init' scripts/next-step \
  scripts/render-brief scripts/diff-smells scripts/spec-check 'scripts/run-state record' scripts/critic-verdict scripts/tester scripts/closer \
  scripts/rethink 'scripts/claim release' 'scripts/worktree cleanup'; do
  line=$(grep -nF -m1 -- "$step_text" "$skill" | cut -d: -f1 || true)
  [ -n "$line" ] && [ "$line" -ge "$last" ] || { fail "SKILL.md: $step_text missing or out of order"; continue; }
  last=$line
done

[ "$failures" -eq 0 ] && echo "work-issue: all passed"
exit $((failures > 0))
