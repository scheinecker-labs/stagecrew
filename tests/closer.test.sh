#!/usr/bin/env bash
# Usage: tests/closer.test.sh
# Runs scripts/closer against tests/stubs/gh with PR, workflow, check-run, merge-gate and issue
# fixtures built at runtime, on runs built with scripts/run-state, and checks the calls it made.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
run_state=$root/scripts/run-state
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The closer runs from a plugin tree of links to the real one, whose scripts/worktree logs its
# arguments to $GH_STUB_DIR/worktree-calls and then runs the real script.
plugin=$work/plugin
mkdir -p "$plugin/scripts"
ln -s "$root/skills" "$plugin/skills"
for script in "$root"/scripts/*; do
  [ "${script##*/}" = worktree ] || ln -s "$script" "$plugin/scripts/"
done
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"$GH_STUB_DIR/worktree-calls"\nexec %q "$@"\n' \
  "$root/scripts/worktree" >"$plugin/scripts/worktree"
chmod +x "$plugin/scripts/worktree"
closer=$plugin/scripts/closer
export PATH="$root/tests/stubs:$PATH"
# Above the cap: a check left pending ends the run at once instead of sleeping.
export STAGECREW_POLL_S=$((24 * 60 * 60))
failures=0
repo=example/project
issue=5
pr=7
head=$(printf '%040d' "$pr")
ref=feature/example-$issue
agent=loop-0000abcd
label=$(jq -r .labels.merge_approved "$root/skills/work-issue/config-fields.json")
"$root/scripts/config-check" "$root" >"$work/config.json"
merge_call='^pr merge|^api .*/merge( |$)'
merge_refusal='GraphQL: example refusal'
admin_hint='Use --admin to merge anyway'
hint_prefixed='hint: the base branch policy prohibits the merge'
to_hint='To get past the policy, ask a maintainer'
warning_hint='warning: an earlier line'
max_doc_bytes=5120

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

calls() { cat "$GH_STUB_DIR/calls" 2>/dev/null || true; }
called() { calls | grep -qE -- "$2" || fail "$1: no call matching '$2' in: $(calls)"; }
not_called() { ! calls | grep -qE -- "$2" || fail "$1: a call matching '$2' in: $(calls)"; }
comment() { jq -r '.comments | last | .body' "$GH_STUB_DIR/issue.json"; }

classes=$(sed -n 's/^#   <class> from this list: //p' "$root/scripts/closer")
seen_classes=()

# Usage: commented <name> <verdict> [<class>]; the last issue comment is the closer's with that
# verdict, ending with the audit line of the fixture's round and, when given, the class.
commented() {
  local body
  body=$(comment)
  [ "$(head -1 <<<"$body")" = "## [stage:closer] $2" ] || fail "$1: comment header: $(head -1 <<<"$body")"
  [ "$(tail -1 <<<"$body")" = "model: script, effort: script, stage: closer, verdict: $2, round: $round${3:+, class: $3}" ] \
    || fail "$1: comment does not end with the audit line: $(tail -1 <<<"$body")"
  [ -z "${3:-}" ] || seen_classes+=("$3")
}

# Usage: says <name> <text>; the cause in the last stdout contains <text>.
says() { [[ $(jq -r .cause <<<"$out" 2>/dev/null) == *"$2"* ]] || fail "$1: cause does not say '$2': $out"; }

# Usage: checks <json-array of [name, status, conclusion]> [next]; the check runs on the head, or the
# ones served from the second read on.
checks() {
  local file=$GH_STUB_DIR/api/repos/$repo/commits/$head/check-runs${2:+.$2}.json
  jq -n --argjson r "$1" '{total_count: ($r | length), check_runs: ($r | map({name: .[0], status: .[1], conclusion: .[2]}))}' >"$file"
}

# Usage: [revised=1] fresh <name> [<deferred-line>...]; stub fixtures for a mergeable PR with passing
# CI, and a run in $tmp whose Critic recorded the deferred lines, one round later after a REVISE
# when revised is set; $round is the run's round.
fresh() {
  local name=$1 api pairs="validator:GO implementer:PASS tester:PASS"
  shift
  export GH_STUB_DIR=$work/$name/gh
  tmp=$work/$name/tmp
  api=$GH_STUB_DIR/api/repos/$repo
  mkdir -p "$api/pulls" "$api/issues/$pr" "$api/commits/$head" "$api/actions" "$api/collaborators/owner" "$api/contents/.github" "$tmp"
  jq -n --argjson n "$pr" --arg h "$head" --arg r "$ref" --arg l "$label" --arg b "Closes #$issue" \
    --arg repo "$repo" '{number: $n, state: "open", title: "feat: example", body: $b, labels: [{name: $l}],
      head: {sha: $h, ref: $r, repo: {full_name: $repo}}}' \
    >"$api/pulls/$pr.json"
  jq -n --arg h "$head" '{total_count: 1, workflow_runs: [{head_sha: $h, created_at: "2026-12-01T10:00:00Z"}]}' >"$api/actions/runs.json"
  jq -n --arg l "$label" '[{event: "labeled", label: {name: $l}, actor: {login: "owner"}, created_at: "2026-12-01T11:00:00Z"}]' \
    >"$api/issues/$pr/timeline.json"
  jq -n '{role_name: "admin"}' >"$api/collaborators/owner/permission.json"
  jq -n '[{name: "ci.yml", type: "file"}]' >"$api/contents/.github/workflows.json"
  checks '[["test", "completed", "success"]]'
  jq -n --arg c "## [claim] $agent" '{labels: [], comments: [{body: $c}]}' >"$GH_STUB_DIR/issue.json"
  printf '%s\n' "$agent" >"$tmp/agent-id"
  jq -n --arg r "$work/$name/no-repo" --arg p "$work/$name/no-repo/wt" --arg b "$ref" \
    '{repo_path: $r, worktree_path: $p, branch: $b, created_branch: false}' >"$tmp/worktree.json"
  printf '%s\n' "$@" >"$tmp/deferred"
  STAGECREW_TMP_DIR=$tmp STAGECREW_NOW=1000 "$run_state" init "$issue" --config "$work/config.json" >/dev/null
  [ -z "${revised:-}" ] || pairs+=" critic:REVISE implementer:PASS tester:PASS"
  for pair in $pairs; do
    STAGECREW_TMP_DIR=$tmp STAGECREW_NOW=1000 "$run_state" record "${pair%%:*}" "${pair#*:}" >/dev/null
  done
  STAGECREW_TMP_DIR=$tmp STAGECREW_NOW=1000 "$run_state" record critic APPROVE --deferred-file "$tmp/deferred" >/dev/null
  round=$(jq .round "$tmp/run.json")
}

# Usage: close <name> <want-exit> [<config.json>]; runs the closer on the current fixtures.
close() { run "$1" "$2" "$closer" "$repo" "$issue" "$pr" --run "$tmp/run.json" --config "${3:-$work/config.json}"; }

[ "$(jq .standards.ci_poll_cap_min "$work/config.json")" = 30 ] || fail "ci_poll_cap_min: default is not 30"
[ "$(wc -c <"$root/skills/work-issue/stages/closer.md")" -le "$max_doc_bytes" ] || fail "closer.md: over $max_doc_bytes bytes"

fresh merged "check: test" "pr-body: Closes #$issue"
close merged 0
expect "merged" '[.verdict, .exit, .pr, .head, .outbound_removed]' "[\"merged\",0,$pr,\"$head\",0]"
called "merged: workflows read on the head" "^api repos/$repo/contents/.github/workflows\\?ref=$head\$"
calls | grep -qxF "pr merge $pr --repo $repo --squash --match-head-commit $head --subject feat: example (#$pr) --body Closes #$issue" \
  || fail "merged: no squash-merge in: $(calls)"
# AC: the merge call carries no --author-email.
not_called "merged: no author email" "--author-email"
called "merged: issue closed" "^issue close $issue --repo $repo\$"
called "merged: remote branch deleted" "^api -X DELETE repos/$repo/git/refs/heads/$ref\$"
expect "merged: branch note" '.notes | index("branch: deleted") != null' true
grep -qF "## [claim:released] $agent" "$GH_STUB_DIR/issue.json" || fail "merged: the claim was not released"
# AC: after merged the temporary directory is gone, removed after the claim release and the cleanup.
[ ! -e "$tmp" ] || fail "merged: the temporary directory $tmp is still there"
expect "merged: the last steps in order" '[.notes[] | select(endswith(": done") and (startswith("claim") or startswith("worktree") or startswith("temporary")))]' \
  '["claim released: done","worktree cleanup: done","temporary directory removed: done"]'
# AC: the cleanup after the merge names the head it merged.
[ "$(cat "$GH_STUB_DIR/worktree-calls" 2>&1)" = "cleanup --merged $head" ] \
  || fail "merged: worktree call is not 'cleanup --merged $head': $(cat "$GH_STUB_DIR/worktree-calls" 2>&1)"
commented merged merged
gate_line=$(calls | grep -n "issues/$pr/timeline" | head -1 | cut -d: -f1)
merge_line=$(calls | grep -nE "$merge_call" | head -1 | cut -d: -f1)
[ -n "$gate_line" ] && [ -n "$merge_line" ] && [ "$gate_line" -lt "$merge_line" ] || fail "merged: the merge gate did not run before the merge"

fresh no-workflows
rm -f "$GH_STUB_DIR/api/repos/$repo/contents/.github/workflows.json" "$GH_STUB_DIR/api/repos/$repo/commits/$head/check-runs.json"
: >"$GH_STUB_DIR/api/repos/$repo/contents/.github/workflows.404"
close no-workflows 0
expect "no workflows: merged" .verdict '"merged"'
not_called "no workflows: no wait for CI" "check-runs"
called "no workflows: the merge gate ran" "issues/$pr/timeline"

fresh pending
checks '[["test", "completed", "success"], ["e2e", "in_progress", null]]'
close pending 2
expect "pending" '[.verdict, .exit]' '["failed",2]'
says "pending: names the check" "e2e (in_progress)"
not_called "pending: no merge" "$merge_call"
not_called "pending: no merge gate" "issues/$pr/timeline"
commented pending failed ci-pending
# AC: after failed the temporary directory still exists, its run state with it.
[ -f "$tmp/run.json" ] || fail "pending: the temporary directory $tmp was removed"

fresh no-run-yet
checks '[]'
close no-run-yet 2
says "no check run yet" "no check run yet"
not_called "no check run yet: no merge" "$merge_call"

fresh ci-failed
checks '[["test", "completed", "failure"], ["e2e", "in_progress", null]]'
close ci-failed 6
expect "ci failed" '[.verdict, .exit]' '["ci-failed",6]'
says "ci failed: names the check" "test (failure)"
not_called "ci failed: no merge" "$merge_call"
commented ci-failed ci-failed

fresh poll
checks '[["test", "in_progress", null]]'
checks '[["test", "completed", "success"]]' next
jq '.standards.ci_poll_cap_min = 1' "$work/config.json" >"$work/one-minute.json"
STAGECREW_POLL_S=1 close poll 0 "$work/one-minute.json"
[ "$(calls | grep -c check-runs)" -eq 2 ] || fail "poll: check runs not read twice: $(calls)"
called "poll: merged after CI passed" "$merge_call"
fresh body-missing "pr-body: Fixes the example"
close body-missing 5
says "pr-body missing" "1 deferred criteria"
grep -qF '"pr-body: Fixes the example": the PR body lacks that text' <<<"$(comment)" || fail "pr-body missing: line not named: $(comment)"
not_called "pr-body missing: no merge" "$merge_call"
not_called "pr-body missing: no merge gate" "issues/$pr/timeline"
commented body-missing failed deferred-unmet

# AC: the body-missing case again, the missing text a home-directory path: the comment arrives
# redacted, and the exit stays the body-missing case's 5.
home_path=$(printf '/%s/alice/notes' home)
fresh private-path "pr-body: see $home_path"
close private-path 5
expect "private path: removed passages" .outbound_removed 1
grep -qF '"pr-body: see [removed: private-path]notes": the PR body lacks that text' <<<"$(comment)" \
  || fail "private path: not redacted: $(comment)"
! grep -qF "$home_path" <<<"$(comment)" || fail "private path: posted unredacted: $(comment)"
[ "$(comment | tail -2 | head -1)" = "outbound-check: 1 passages removed (private-path)" ] \
  || fail "private path: the outbound-check line is not above the audit line: $(comment)"
commented private-path failed deferred-unmet

fresh check-missing "check: e2e"
close check-missing 5
grep -qF '"check: e2e": no successful check run of that name' <<<"$(comment)" || fail "check missing: line not named: $(comment)"
not_called "check missing: no merge" "$merge_call"

fresh check-skipped "check: e2e"
checks '[["test", "completed", "success"], ["e2e", "completed", "skipped"]]'
close check-skipped 5
grep -qF '"check: e2e": no successful check run of that name' <<<"$(comment)" || fail "check skipped: line not named: $(comment)"

fresh neither "The PR body links the issue."
close neither 5
grep -qF '"The PR body links the issue.": neither check: <name> nor pr-body: <text>' <<<"$(comment)" \
  || fail "neither form: line not named: $(comment)"
not_called "neither form: no merge" "$merge_call"

fresh check-no-ci "check: external"
rm -f "$GH_STUB_DIR/api/repos/$repo/contents/.github/workflows.json"
: >"$GH_STUB_DIR/api/repos/$repo/contents/.github/workflows.404"
checks '[["external", "completed", "success"]]'
close check-no-ci 0
called "check without CI: check runs read for the criterion" "check-runs"

# AC: a merge-gate refusal ends with the failed verdict, the run's round and its class.
revised=1 fresh gate-refused
[ "$round" = 2 ] || fail "gate refused: the fixture is in round $round, want 2"
jq '.labels = []' "$GH_STUB_DIR/api/repos/$repo/pulls/$pr.json" >"$work/pr.json"
mv -f "$work/pr.json" "$GH_STUB_DIR/api/repos/$repo/pulls/$pr.json"
close gate-refused 4
expect "gate refused" '[.verdict, .exit]' '["failed",4]'
says "gate refused: reason" "label $label is missing"
not_called "gate refused: no merge" "$merge_call"
commented gate-refused failed gate-refused

fresh gate-unavailable
jq -n '{}' >"$GH_STUB_DIR/api/repos/$repo/collaborators/owner/permission.json"
close gate-unavailable 3
expect "gate unavailable" '[.verdict, .exit]' '["failed",3]'
says "gate unavailable: cause" "merge gate: merge-gate: unavailable"
called "gate unavailable: the gate ran" "issues/$pr/timeline"
not_called "gate unavailable: no merge" "$merge_call"
commented gate-unavailable failed gate-unavailable

fresh listing-error
rm -f "$GH_STUB_DIR/api/repos/$repo/contents/.github/workflows.json"
: >"$GH_STUB_DIR/api/repos/$repo/contents/.github/workflows.500"
close listing-error 3
says "listing error" "cannot list .github/workflows on $head"
not_called "listing error: no check runs read" "check-runs"
not_called "listing error: no merge" "$merge_call"
commented listing-error failed ci-unreadable

for status in 404 422 500; do
  fresh "branch-$status"
  mkdir -p "$(dirname "$GH_STUB_DIR/api/repos/$repo/git/refs/heads/$ref")"
  : >"$GH_STUB_DIR/api/repos/$repo/git/refs/heads/$ref.$status"
  if [ "$status" = 500 ]; then
    close "branch-$status" 3
    says "branch $status" "merged, but failed after the merge: branch"
  else
    close "branch-$status" 0
    expect "branch $status: already deleted" '.notes | index("branch: already deleted") != null' true
  fi
done

fresh fork
jq '.head.repo.full_name = "someone/project"' "$GH_STUB_DIR/api/repos/$repo/pulls/$pr.json" >"$work/pr.json"
mv -f "$work/pr.json" "$GH_STUB_DIR/api/repos/$repo/pulls/$pr.json"
close fork 0
not_called "fork: no branch deleted" "-X DELETE"
grep -qF "branch: not deleted, the head is in 'someone/project'" <<<"$(comment)" || fail "fork: skip not said: $(comment)"

fresh merge-fails
: >"$GH_STUB_DIR/merge-fails"
close merge-fails 3
says "merge fails" "squash-merge of PR $pr failed"
not_called "merge fails: no issue close" "^issue close"
commented merge-fails failed merge-failed

# Usage: refused <name> <stderr> <want>; a merge whose gh fails with <stderr> exits 3 with a cause
# that ends with the line <want>.
refused() {
  fresh merge-refused
  printf '%s\n' "$2" >"$GH_STUB_DIR/merge-fails"
  close "$1" 3
  [[ $(jq -r .cause <<<"$out" 2>/dev/null) == *"failed: $3" ]] || fail "$1: cause does not end with '$3': $out"
  rm -rf "$work/merge-refused"
}

# AC: with a single stderr line, the reason ends with that line.
refused "merge refused: single line" "$merge_refusal" "$merge_refusal"
# AC: with a refusal line and then a hint line, the reason ends with the refusal line.
for hint in "$admin_hint" "$hint_prefixed" "$to_hint" "$warning_hint"; do
  refused "merge refused: then '$hint'" "$merge_refusal"$'\n'"$hint" "$merge_refusal"
done
refused "merge refused: after a hint" "$warning_hint"$'\n'"$merge_refusal" "$merge_refusal"
refused "merge refused: only hints" "$warning_hint"$'\n'"$admin_hint" "$admin_hint"

jq --arg f "$work/deployed" '.standards.deploy_command = "printf done >\"\($f)\""' "$work/config.json" >"$work/deploy.json"
fresh deploy
close deploy 0 "$work/deploy.json"
[ "$(cat "$work/deployed" 2>/dev/null)" = done ] || fail "deploy: deploy_command did not run"
jq '.standards.deploy_command = "exit 7"' "$work/config.json" >"$work/deploy-fails.json"
fresh deploy-fails
close deploy-fails 3 "$work/deploy-fails.json"
says "deploy fails" "merged, but failed after the merge: deploy_command"
called "deploy fails: merged before" "$merge_call"
grep -qF "## [claim:released] $agent" "$GH_STUB_DIR/issue.json" || fail "deploy fails: the claim was not released"
# AC: a step after the merge failed, so the verdict is failed and the temporary directory stays.
expect "deploy fails: verdict" .verdict '"failed"'
[ -f "$tmp/run.json" ] || fail "deploy fails: the temporary directory $tmp was removed"
commented deploy-fails failed after-merge

fresh pr-closed
jq '.state = "closed"' "$GH_STUB_DIR/api/repos/$repo/pulls/$pr.json" >"$work/pr.json"
mv -f "$work/pr.json" "$GH_STUB_DIR/api/repos/$repo/pulls/$pr.json"
close pr-closed 3
says "pr closed" "PR $pr is not open"
commented pr-closed failed pr-not-open
not_called "pr closed: no merge" "$merge_call"

fresh pr-unreadable
rm -f "$GH_STUB_DIR/api/repos/$repo/pulls/$pr.json"
close pr-unreadable 3
says "pr unreadable" "cannot read PR $pr"
commented pr-unreadable failed pr-unreadable

fresh no-round
jq 'del(.round)' "$tmp/run.json" >"$work/run.json"
mv -f "$work/run.json" "$tmp/run.json"
close no-round 3
[[ $err == *"no round in"* ]] || fail "no round: stderr: $err"
[ -z "$(calls)" ] || fail "no round: gh was called: $(calls)"

# AC: every class in the closer's header is named by the comment of at least one case.
[ -n "$classes" ] || fail "no class list in the header of scripts/closer"
for class in $classes; do
  [[ " ${seen_classes[*]} " == *" $class "* ]] || fail "class $class not seen in any comment"
done

fresh usage
run "usage" 3 "$closer" "$repo" "$issue" "$pr" --run "$tmp/run.json"
[ -z "$(calls)" ] || fail "usage: gh was called: $(calls)"
run "another issue" 3 "$closer" "$repo" 6 "$pr" --run "$tmp/run.json" --config "$work/config.json"
STAGECREW_POLL_S=0 close zero-poll 3
[[ $err == *"STAGECREW_POLL_S"* ]] || fail "zero poll: stderr: $err"
[ -z "$(calls)" ] || fail "usage errors: gh was called: $(calls)"

[ "$failures" -eq 0 ] && echo "closer: all passed"
exit $((failures > 0))
