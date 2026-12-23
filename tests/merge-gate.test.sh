#!/usr/bin/env bash
# Usage: tests/merge-gate.test.sh
# Runs scripts/merge-gate and hooks/merge-gate-hook against tests/stubs/gh with PR, timeline, issue
# comment and permission fixtures built at runtime.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
gate=$root/scripts/merge-gate
hook=$root/hooks/merge-gate-hook
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="$root/tests/stubs:$PATH"
failures=0
repo=example/project
label=$(jq -r .labels.merge_approved "$root/skills/work-issue/config-fields.json")
pushed=2026-12-01T10:00:00Z
before=2026-12-01T09:00:00Z
after=2026-12-01T11:00:00Z
later=2026-12-01T12:00:00Z
approve='## [stage:critic] APPROVE'
revise='## [stage:critic] REVISE'
closes='Closes #7'

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: run <name> <want-exit> <command>...; leaves stdout in $out and stderr in $err.
run() {
  local name=$1 want=$2 rc=0
  shift 2
  "$@" >"$work/stdout" 2>"$work/stderr" <"$work/stdin" || rc=$?
  out=$(<"$work/stdout") err=$(<"$work/stderr")
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out; stderr: $err"
}

# Usage: expect <name> <jq-filter> <want>; the filter on the last stdout must print <want> (compact).
expect() {
  local got
  got=$(jq -c "$2" <<<"$out" 2>/dev/null) || got="not JSON: $out"
  [ "$got" = "$3" ] || fail "$1: $2 is $got, want $3"
}

# Usage: says <name> <text>; the last stderr must contain <text>.
says() { [[ $err == *"$2"* ]] || fail "$1: stderr does not say '$2': $err"; }

# Usage: fresh <name>; a new, empty stub directory.
fresh() {
  export GH_STUB_DIR=$work/$1
  mkdir -p "$GH_STUB_DIR/api/repos/$repo"
  : >"$work/stdin"
}

sha() { printf '%040d' "$1"; }

# Usage: pr <number> <labels-json> <timeline-event-json>...; the PR, its timeline and its pr view.
pr() {
  local number=$1 labels=$2 dir=$GH_STUB_DIR/api/repos/$repo
  shift 2
  mkdir -p "$dir/pulls" "$dir/issues/$number"
  jq -n --argjson n "$number" --argjson l "$labels" --arg h "$(sha "$number")" \
    '{number: $n, labels: ($l | map({name: .})), head: {sha: $h}}' >"$dir/pulls/$number.json"
  jq -n '$ARGS.positional | map(fromjson)' --args "$@" >"$dir/issues/$number/timeline.json"
  jq -n --argjson n "$number" --arg r "$repo" '{number: $n, url: "https://github.com/\($r)/pull/\($n)"}' >"$GH_STUB_DIR/pr-view.json"
}

# Usage: role <login> <role> [<push>]; the actor's permission on the repository, as GitHub reports it:
# the role name and whether the actor may push (default true).
role() {
  mkdir -p "$GH_STUB_DIR/api/repos/$repo/collaborators/$1"
  jq -n --arg r "$2" --argjson p "${3:-true}" \
    '{permission: (if $p then "write" else "read" end), role_name: $r, user: {login: "actor", permissions: {push: $p}}}' \
    >"$GH_STUB_DIR/api/repos/$repo/collaborators/$1/permission.json"
}

# Usage: no_push_field <login>; a permission response without .user.permissions.
no_push_field() {
  mkdir -p "$GH_STUB_DIR/api/repos/$repo/collaborators/$1"
  jq -n '{permission: "write", role_name: "write", user: {login: "actor"}}' >"$GH_STUB_DIR/api/repos/$repo/collaborators/$1/permission.json"
}

# Usage: runs <number> <created-at>...; the workflow runs of the PR's head, none when no time is given.
runs() {
  local dir=$GH_STUB_DIR/api/repos/$repo/actions head
  head=$(sha "$1")
  shift
  mkdir -p "$dir"
  jq -n --arg h "$head" '$ARGS.positional | {total_count: length, workflow_runs: map({head_sha: $h, created_at: .})}' \
    --args "$@" >"$dir/runs.json"
}

# Usage: committed <number> <date>; the committer date of the PR's head.
committed() {
  mkdir -p "$GH_STUB_DIR/api/repos/$repo/commits"
  jq -n --arg t "$2" '{commit: {committer: {date: $t}}}' >"$GH_STUB_DIR/api/repos/$repo/commits/$(sha "$1").json"
}

labeled() { jq -nc --arg l "$label" --arg a "$1" --arg t "$2" '{event: "labeled", label: {name: $l}, actor: {login: $a}, created_at: $t}'; }

# Usage: body <number> <text>; the PR's body.
body() {
  local file=$GH_STUB_DIR/api/repos/$repo/pulls/$1.json
  jq --arg b "$2" '.body = $b' "$file" >"$file.new"
  mv -f "$file.new" "$file"
}

# Usage: comments <issue> <comment-json>...; the issue's comments, on one page.
comments() {
  local dir=$GH_STUB_DIR/api/repos/$repo/issues/$1
  shift
  mkdir -p "$dir"
  rm -f "$dir/comments.page-2.json"
  jq -n '$ARGS.positional | map(fromjson)' --args "$@" >"$dir/comments.json"
}

# Usage: page_2 <issue> <comment-json>...; the issue's second page of comments.
page_2() {
  local dir=$GH_STUB_DIR/api/repos/$repo/issues/$1
  shift
  jq -n '$ARGS.positional | map(fromjson)' --args "$@" >"$dir/comments.page-2.json"
}

# Usage: comment <first-line> <login> <created-at> [<head-sha>]; one issue comment with a second line,
# and a line "head-sha: <head-sha>" when one is given.
comment() {
  local text=$1$'\n\nSecond line.'
  [ -z "${4:-}" ] || text+=$'\n'"head-sha: $4"
  jq -nc --arg b "$text" --arg a "$2" --arg t "$3" '{body: $b, user: {login: $a}, created_at: $t}'
}

# Usage: event <command>; the PreToolUse event for a Bash call, as the hook's stdin.
event() { jq -n --arg c "$1" --arg d "$work" '{hook_event_name: "PreToolUse", tool_name: "Bash", cwd: $d, tool_input: {command: $c}}' >"$work/stdin"; }

fresh pass
pr 5 "[\"$label\"]" "$(labeled owner-a "$after")"
runs 5 "$pushed"
role owner-a admin
run "AC 1: label after the newest workflow run" 0 "$gate" "$repo" 5
expect "AC 1: label after the newest workflow run" '[.pass, .actor, .role, .labeled_at, .last_push, .push_source, .head]' \
  "[true,\"owner-a\",\"admin\",\"$after\",\"$pushed\",\"workflow run\",\"$(sha 5)\"]"
grep -qx "api --paginate repos/$repo/actions/runs?head_sha=$(sha 5)" "$GH_STUB_DIR/calls" \
  || fail "AC 1: label after the newest workflow run: the runs of the head were not read: $(<"$GH_STUB_DIR/calls")"
! grep -q check-suites "$GH_STUB_DIR/calls" || fail "AC 1: label after the newest workflow run: the check suites were read"
role owner-a maintain
run "maintain after push" 0 "$gate" "$repo" 5
expect "maintain after push" .role '"maintain"'

fresh relabeled
pr 5 "[\"$label\"]" "$(labeled owner-a "$before")" "$(labeled owner-a "$after")"
runs 5 "$pushed"
role owner-a admin
run "added again after push" 0 "$gate" "$repo" 5

fresh missing
pr 5 '["bug"]'
runs 5 "$pushed"
run "label missing" 2 "$gate" "$repo" 5
expect "label missing" '[.pass, .reason]' "[false,\"label $label is missing\"]"
says "label missing" "label $label is missing"
! grep -q timeline "$GH_STUB_DIR/calls" || fail "label missing: the timeline was read"

fresh stale
pr 5 "[\"$label\"]" "$(labeled owner-a "$before")"
runs 5 "$pushed"
role owner-a admin
run "AC 1: label before the workflow run" 2 "$gate" "$repo" 5
says "AC 1: label before the workflow run" "label $label (added $before) is older than the last push ($pushed, workflow run of $(sha 5))"
expect "AC 1: label before the workflow run" '[.pass, .reason]' \
  "[false,\"label $label (added $before) is older than the last push ($pushed, workflow run of $(sha 5))\"]"

fresh newest-run
pr 5 "[\"$label\"]" "$(labeled owner-a "$pushed")"
runs 5 "$before" "$after"
role owner-a admin
run "label before the newest workflow run" 2 "$gate" "$repo" 5
says "label before the newest workflow run" "is older than the last push ($after, workflow run"

fresh same-second
pr 5 "[\"$label\"]" "$(labeled owner-a "$pushed")"
runs 5 "$pushed"
role owner-a admin
run "label at the push time" 2 "$gate" "$repo" 5
says "label at the push time" "is older than the last push"

fresh no-run
pr 5 "[\"$label\"]" "$(labeled owner-a "$after")"
runs 5
committed 5 "$pushed"
role owner-a admin
run "AC 1: no workflow run, label after the committer date" 0 "$gate" "$repo" 5
expect "AC 1: no workflow run, label after the committer date" '[.pass, .last_push, .push_source]' \
  "[true,\"$pushed\",\"committer date\"]"
pr 5 "[\"$label\"]" "$(labeled owner-a "$before")"
run "no workflow run, label before the commit" 2 "$gate" "$repo" 5
says "no workflow run, label before the commit" "older than the last push ($pushed, committer date of $(sha 5))"

fresh writer
pr 5 "[\"$label\"]" "$(labeled dev-b "$after")"
runs 5 "$pushed"
# AC: push true passes whatever the role is called; push false is refused; no push field is unreadable.
for permitted in write maintain admin release-manager; do
  role dev-b "$permitted"
  run "AC 1: label by $permitted with push" 0 "$gate" "$repo" 5
  expect "AC 1: label by $permitted with push" '[.pass, .path, .actor, .role]' "[true,\"label\",\"dev-b\",\"$permitted\"]"
done
role dev-b triage false
run "AC 1: label by triage without push" 2 "$gate" "$repo" 5
says "AC 1: label by triage without push" "dev-b added label $label: dev-b has no push permission on $repo (role triage)"
expect "AC 1: label by triage without push" .pass false
no_push_field dev-b
run "AC 1: label: permission without push field" 3 "$gate" "$repo" 5
says "AC 1: label: permission without push field" "cannot read the permission of dev-b"
[ -z "$out" ] || fail "AC 1: label: permission without push field: stdout is $out"

fresh no-pr
run "PR read fails" 3 "$gate" "$repo" 5
says "PR read fails" "cannot read the labels and the head of PR 5"
[ -z "$out" ] || fail "PR read fails: stdout is $out"

fresh no-runs
pr 5 "[\"$label\"]" "$(labeled owner-a "$after")"
run "workflow run read fails" 3 "$gate" "$repo" 5
says "workflow run read fails" "cannot read the workflow runs of $(sha 5)"
runs 5 "$pushed"
: >"$GH_STUB_DIR/api/repos/$repo/actions/runs.403"
run "workflow run read forbidden" 3 "$gate" "$repo" 5
says "workflow run read forbidden" "cannot read the workflow runs of $(sha 5)"
[ -z "$out" ] || fail "workflow run read forbidden: stdout is $out"

fresh no-commit
pr 5 "[\"$label\"]" "$(labeled owner-a "$after")"
runs 5
run "commit read fails" 3 "$gate" "$repo" 5
says "commit read fails" "cannot read the committer date of $(sha 5)"

fresh no-timeline
pr 5 "[\"$label\"]"
runs 5 "$pushed"
rm -f "$GH_STUB_DIR/api/repos/$repo/issues/5/timeline.json"
run "timeline read fails" 3 "$gate" "$repo" 5
says "timeline read fails" "from the timeline of PR 5"

fresh no-event
pr 5 "[\"$label\"]"
runs 5 "$pushed"
run "no labeled event" 3 "$gate" "$repo" 5
says "no labeled event" "cannot read the add of label $label"

fresh no-permission
pr 5 "[\"$label\"]" "$(labeled owner-a "$after")"
runs 5 "$pushed"
run "permission read fails" 3 "$gate" "$repo" 5
says "permission read fails" "cannot read the permission of owner-a"

fresh usage
run "no arguments" 3 "$gate"
run "not a PR number" 3 "$gate" "$repo" five

# The loop path: PR 8 without the label closes issue 7, whose Critic approves its head.
head8=$(sha 8)
fresh loop
pr 8 '[]'
body 8 $'## Summary\n\n'"$closes"$'\nCloses #9'
comments 7 "$(comment "$revise" owner-a "$before" "$head8")" "$(comment "$approve" owner-a "$after" "$head8")" \
  "$(comment '## [stage:closer] failed' dev-b "$later")" "$(comment 'Looks good.' dev-b "$later")"
role owner-a admin
run "loop: admin APPROVE of the head" 0 "$gate" "$repo" 8
expect "loop: admin APPROVE of the head" '[.pass, .path, .issue, .actor, .role, .comment_at, .head]' \
  "[true,\"loop\",7,\"owner-a\",\"admin\",\"$after\",\"$head8\"]"
expect "loop: admin APPROVE of the head" '[has("labeled_at"), has("last_push")]' '[false,false]'
! grep -q actions/runs "$GH_STUB_DIR/calls" || fail "loop: admin APPROVE of the head: the workflow runs were read"
role owner-a maintain
run "loop: maintain APPROVE of the head" 0 "$gate" "$repo" 8
expect "loop: maintain APPROVE of the head" .role '"maintain"'
# A workflow run created after the APPROVE, as opening the PR starts one, does not matter.
runs 8 "$later"
run "loop: workflow run after the APPROVE" 0 "$gate" "$repo" 8

fresh loop-revise
pr 8 '[]'
body 8 "$closes"
comments 7 "$(comment "$revise" owner-a "$later" "$head8")" "$(comment "$approve" owner-a "$after" "$head8")"
role owner-a admin
run "loop: REVISE after an APPROVE" 2 "$gate" "$repo" 8
says "loop: REVISE after an APPROVE" "loop: the latest critic comment on issue 7 ($later) is not APPROVE"
expect "loop: REVISE after an APPROVE" '[.pass, .reason, .loop_reason]' \
  "[false,\"label $label is missing\",\"the latest critic comment on issue 7 ($later) is not APPROVE\"]"
comments 7 "$(comment "$approve with notes" owner-a "$after" "$head8")"
run "loop: APPROVE with more text" 2 "$gate" "$repo" 8
says "loop: APPROVE with more text" "loop: the latest critic comment on issue 7 ($after) is not APPROVE"
# AC 2: a newer first line that only starts like a critic heading hides an older exact APPROVE.
comments 7 "$(comment "$approve" owner-a "$after" "$head8")" "$(comment "$approve extra" owner-a "$later" "$head8")"
run "AC 2: APPROVE extra after an APPROVE" 2 "$gate" "$repo" 8
says "AC 2: APPROVE extra after an APPROVE" "loop: the latest critic comment on issue 7 ($later) is not APPROVE"

fresh loop-head
pr 8 '[]'
body 8 "$closes"
role owner-a admin
comments 7 "$(comment "$approve" owner-a "$after")"
run "loop: APPROVE without head-sha" 2 "$gate" "$repo" 8
says "loop: APPROVE without head-sha" "loop: the critic APPROVE on issue 7 ($after) has no line \"head-sha: <sha>\""
comments 7 "$(comment "$approve" owner-a "$after" "$(sha 9)")"
run "loop: APPROVE of another head" 2 "$gate" "$repo" 8
says "loop: APPROVE of another head" "loop: the critic APPROVE on issue 7 ($after) names head-sha $(sha 9), not the PR head $head8"
comments 7 "$(comment "$approve" owner-a "$after" "$(sha 9)"$'\n'"head-sha: $head8")"
run "loop: the first head-sha line counts" 2 "$gate" "$repo" 8
says "loop: the first head-sha line counts" "names head-sha $(sha 9)"
comments 7 "$(comment "$approve" owner-a "$after" "${head8} ")"
run "loop: head-sha with trailing text" 2 "$gate" "$repo" 8
says "loop: head-sha with trailing text" "has no line \"head-sha: <sha>\""

fresh loop-writer
pr 8 '[]'
body 8 "$closes"
comments 7 "$(comment "$approve" dev-b "$after" "$head8")"
for permitted in write maintain admin release-manager; do
  role dev-b "$permitted"
  run "AC 1: loop: APPROVE by $permitted with push" 0 "$gate" "$repo" 8
  expect "AC 1: loop: APPROVE by $permitted with push" '[.pass, .path, .actor, .role]' "[true,\"loop\",\"dev-b\",\"$permitted\"]"
done
role dev-b triage false
run "AC 1: loop: APPROVE by triage without push" 2 "$gate" "$repo" 8
says "AC 1: loop: APPROVE by triage without push" \
  "loop: dev-b posted the critic APPROVE on issue 7: dev-b has no push permission on $repo (role triage)"
expect "AC 1: loop: APPROVE by triage without push" .pass false
no_push_field dev-b
run "AC 1: loop: permission without push field" 2 "$gate" "$repo" 8
says "AC 1: loop: permission without push field" "loop: cannot read the permission of dev-b"

fresh loop-no-closes
pr 8 '[]'
body 8 "Fixes the gate. Closes #7 later."
comments 7 "$(comment "$approve" owner-a "$after" "$head8")"
role owner-a admin
run "loop: no Closes line, no label" 2 "$gate" "$repo" 8
says "loop: no Closes line, no label" "refused: label: label $label is missing; loop: PR 8 has no line \"Closes #<n>\""
! grep -q issues/7/comments "$GH_STUB_DIR/calls" || fail "loop: no Closes line: the comments were read"
body 8 "See $closes"
run "loop: Closes in mid-line" 2 "$gate" "$repo" 8
says "loop: Closes in mid-line" "loop: PR 8 has no line \"Closes #<n>\""

fresh loop-crlf
pr 8 '[]'
body 8 $'Summary.\r\n'"$closes"$'\r\n'
comments 7 "$(jq -nc --arg b "$approve"$'\r\nBody.\r\nhead-sha: '"$head8"$'\r\n' --arg t "$after" \
  '{body: $b, user: {login: "owner-a"}, created_at: $t}')"
role owner-a admin
run "loop: CRLF line ends" 0 "$gate" "$repo" 8
expect "loop: CRLF line ends" '[.path, .issue]' '["loop",7]'

# AC 3: one --paginate read serves two pages; the APPROVE is only on the second.
fresh loop-paged
pr 8 '[]'
body 8 "$closes"
role owner-a admin
comments 7 "$(comment "$revise" owner-a "$before" "$head8")" "$(comment 'Looks good.' dev-b "$after")"
page_2 7 "$(comment '## [stage:closer] failed' dev-b "$after")" \
  "$(jq -nc --arg b "$approve"$'\n\nText before the line.\nhead-sha: '"$head8" --arg t "$later" \
  '{body: $b, user: {login: "owner-a"}, created_at: $t}')"
run "AC 3: APPROVE on the second page" 0 "$gate" "$repo" 8
expect "AC 3: APPROVE on the second page" '[.path, .issue, .comment_at, .head]' "[\"loop\",7,\"$later\",\"$head8\"]"
grep -qx "api --paginate repos/$repo/issues/7/comments" "$GH_STUB_DIR/calls" \
  || fail "AC 3: APPROVE on the second page: the comments were not read with --paginate: $(<"$GH_STUB_DIR/calls")"

fresh loop-reads
pr 8 '[]'
body 8 "$closes"
run "loop: comments read fails" 2 "$gate" "$repo" 8
says "loop: comments read fails" "loop: cannot read the comments of issue 7"
comments 7 "$(comment 'Not yet.' owner-a "$after")"
run "loop: no critic comment" 2 "$gate" "$repo" 8
says "loop: no critic comment" "loop: issue 7 has no critic comment"
comments 7 "$(comment "$approve" owner-a "$after" "$head8")"
run "loop: permission read fails" 2 "$gate" "$repo" 8
says "loop: permission read fails" "loop: cannot read the permission of owner-a"
comments 7 "$(comment "$approve" 'a/b' "$after" "$head8")"
run "loop: author not a login" 2 "$gate" "$repo" 8
says "loop: author not a login" "loop: the author of the critic APPROVE on issue 7 is not a login"

# The label path runs first; a label that fails leaves the loop path.
fresh both
pr 8 "[\"$label\"]" "$(labeled owner-a "$after")"
body 8 "$closes"
runs 8 "$pushed"
comments 7 "$(comment "$approve" owner-a "$before" "$head8")"
role owner-a admin
run "both: label passes first" 0 "$gate" "$repo" 8
expect "both: label passes first" '[.path, .labeled_at]' "[\"label\",\"$after\"]"
! grep -q issues/7/comments "$GH_STUB_DIR/calls" || fail "both: label passes first: the comments were read"
pr 8 "[\"$label\"]" "$(labeled owner-a "$before")"
body 8 "$closes"
run "both: stale label, loop passes" 0 "$gate" "$repo" 8
expect "both: stale label, loop passes" '[.path, .comment_at]' "[\"loop\",\"$before\"]"

# The hook: PR 5 passes, PR 6 is refused.
fresh hook
pr 6 '[]'
pr 5 "[\"$label\"]" "$(labeled owner-a "$after")"
runs 5 "$pushed"
role owner-a admin

event "git status && ls"
run "hook: no merge" 0 "$hook"
[ ! -f "$GH_STUB_DIR/calls" ] || fail "hook: no merge: gh was called: $(<"$GH_STUB_DIR/calls")"
event 'echo "gh pr merge 6"'
run "hook: quoted text" 0 "$hook"

event "gh pr merge 5 --squash --subject 'feat: x'"
run "hook: pr merge passing" 0 "$hook"
grep -qx 'pr view 5 --json number,url' "$GH_STUB_DIR/calls" || fail "hook: pr merge passing: calls $(<"$GH_STUB_DIR/calls")"
event "gh pr merge --squash -R $repo"
run "hook: current branch passing" 0 "$hook"
grep -qx "pr view --repo $repo --json number,url" "$GH_STUB_DIR/calls" || fail "hook: current branch: calls $(<"$GH_STUB_DIR/calls")"

pr 6 '[]'
event "cd $work && gh pr merge 6 --squash"
run "hook: pr merge refused" 2 "$hook"
says "hook: pr merge refused" "PR 6 in $repo: merge-gate: refused: label: label $label is missing"
event "\"gh\" pr 'merge' 6"
run "hook: quoted command words" 2 "$hook"
says "hook: quoted command words" "PR 6 in $repo: merge-gate: refused"
event "x=\`gh pr merge 6\`"
run "hook: merge in backticks" 2 "$hook"
says "hook: merge in backticks" "PR 6 in $repo: merge-gate: refused"
event "GH_REPO=other/project gh pr merge 6"
run "hook: inline GH_REPO" 2 "$hook"
says "hook: inline GH_REPO" "sets GH_REPO"

# Heredocs: a body its command only reads is skipped; a body fed to an interpreter is scanned.
nl=$'\n' tab=$'\t'
event "git commit -F - <<'EOF'${nl}feat: deny gh pr merge 6 calls${nl}EOF"
run "hook: heredoc commit message" 0 "$hook"
event "cat > $work/note.md <<EOF${nl}Run gh pr merge 6 later, don't forget.${nl}EOF"
run "hook: heredoc into a file" 0 "$hook"
event "gh issue comment 9 --repo $repo --body-file - <<'EOF'${nl}Then: gh pr merge 6${nl}EOF"
run "hook: heredoc comment body" 0 "$hook"
event "cat <<-EOF >$work/note.md${nl}${tab}gh pr merge 6${nl}${tab}EOF"
run "hook: heredoc with tabs stripped" 0 "$hook"
for shell in bash sh zsh eval /bin/bash; do
  event "$shell <<'EOF'${nl}gh pr merge 6${nl}EOF"
  run "hook: heredoc fed to $shell" 2 "$hook"
  says "hook: heredoc fed to $shell" "PR 6 in $repo: merge-gate: refused"
done
event "python3 <<'EOF'${nl}import subprocess${nl}subprocess.run(\"gh pr merge 6\", shell=True)${nl}EOF"
run "hook: heredoc fed to python3" 2 "$hook"
says "hook: heredoc fed to python3" "PR 6 in $repo: merge-gate: refused"
event "cat <<'EOF' | bash${nl}gh pr merge 6${nl}EOF"
run "hook: heredoc piped to bash" 2 "$hook"
says "hook: heredoc piped to bash" "PR 6 in $repo: merge-gate: refused"
event "cat <<'EOF'${nl}gh pr merge 6"
run "hook: heredoc without its end line" 2 "$hook"
says "hook: heredoc without its end line" "PR 6 in $repo: merge-gate: refused"
event "git commit -F - <<'EOF'${nl}a message${nl}EOF${nl}gh pr merge 6"
run "hook: merge after a heredoc" 2 "$hook"
says "hook: merge after a heredoc" "PR 6 in $repo: merge-gate: refused"
event "cat <<< x${nl}gh pr merge 6${nl}${nl}echo done"
run "hook: merge after a here-string" 2 "$hook"
says "hook: merge after a here-string" "PR 6 in $repo: merge-gate: refused"
event "gh pr \\${nl}merge 6"
run "hook: line continuation" 2 "$hook"
says "hook: line continuation" "PR 6 in $repo: merge-gate: refused"

# Usage: hook_cases <want-exit> [<stderr-text>] < <commands>; one command per block, blocks separated
# by a line ---. PR 6 is refused, so every command that runs a merge of it is denied.
hook_cases() {
  local want=$1 text=${2:-} block='' line
  local -a blocks=()
  while IFS= read -r line; do
    if [ "$line" = --- ]; then blocks+=("${block%$'\n'}") block=''; else block+=$line$'\n'; fi
  done
  [ -z "$block" ] || blocks+=("${block%$'\n'}")
  for block in "${blocks[@]}"; do
    event "$block"
    run "hook: [$block]" "$want" "$hook"
    [ -z "$text" ] || says "hook: [$block]" "$text"
  done
}

# A substitution runs inside double quotes, and a shell string runs: both are scanned as commands.
hook_cases 2 "PR 6 in $repo: merge-gate: refused" <<'CASES'
out="$(gh pr merge 6 --squash 2>&1)"; echo "$out"
---
echo "merged: $(gh pr merge 6 --squash)"
---
bash -c "gh pr merge 6 --squash"
---
sh -c 'gh pr merge 6'
---
eval "gh pr merge 6"
---
echo "`gh pr merge 6`"
---
echo "a $(echo "b $(gh pr merge 6)")"
---
env zsh -lc "cd /; gh pr merge 6"
---
cat <(gh pr merge 6)
---
echo "gh pr merge 6" | bash
---
bash <<< "gh pr merge 6"
---
echo "$(cat <<'EOF'
gh pr merge 6
EOF
)" | bash
---
git commit -m "$(bash <<'EOF'
gh pr merge 6
EOF
)"
---
(cat <<'EOF'
gh pr merge 6
EOF
) | bash
---
cat <<'EOF' |
gh pr merge 6
EOF
bash
---
cat <<'EOF' | tee note.sh | sh
gh pr merge 6
EOF
---
tee >(bash) <<'EOF'
gh pr merge 6
EOF
---
gh issue comment 9 --body-file - <<EOF
merged: $(gh pr merge 6)
EOF
---
gh issue comment 9 --body-file - <<EOF
merged: `gh pr merge 6`
EOF
---
x="$(case a in a) echo a ;; esac; gh pr merge 6)"
---
python3 -c "import os; os.system('gh pr merge 6')"
---
{ cat <<'EOF'
gh pr merge 6
EOF
} | bash
---
bash <<'A'
cat note.md
A
bash <<'B'
gh pr merge 6
B
---
gh pr -R example/project merge 6
---
gh pr --repo=example/project merge 6
---
gh pr -Rexample/project merge 6
---
gh pr --repo example/project merge 6
---
gh -R example/project pr merge 6
---
gh pr --squash=true merge 6
---
gh pr --admin merge 6
---
gh --verbose pr merge 6
---
gh pr -b "a body" --subject x merge 6
---
tee >(bash) <<< "gh pr merge 6"
---
bash -c "true \# ; gh pr merge 6"
---
tests/run # a comment ends with its line
gh pr merge 6
---
x=${l%% #*}; gh pr merge 6
---
# note \
gh pr merge 6
---
  # gh pr view 6 \
gh pr merge 6
---
tests/run  # then gh pr merge 6 once approved
CASES
: >"$GH_STUB_DIR/calls"
event "gh pr -R $repo merge 6"
run "hook: repository before the subcommand" 2 "$hook"
grep -qx "pr view 6 --repo $repo --json number,url" "$GH_STUB_DIR/calls" \
  || fail "hook: repository before the subcommand: calls $(<"$GH_STUB_DIR/calls")"

# What the hook cannot resolve from the text is denied.
hook_cases 2 "cannot check what" <<'CASES'
x='gh pr merge 6'; $x
---
"$(cat <<'EOF'
gh pr merge 6
EOF
)"
---
eval "$(cat <<'EOF'
gh pr merge 6
EOF
)"
---
c='gh pr merge 6'; bash -c "$c"
---
source <(echo "gh pr merge 6")
CASES

# python, python3, node, perl and ruby run code that is not shell: their arguments and a heredoc fed to
# them are searched as text. Criterion: a $ line and a gh api call that does not merge are allowed.
hook_cases 0 <<'CASES'
python3 <<'EOF'
$key_begin gh api repos/o/r/issues/1/comments
EOF
---
python3 - <<'EOF'
import subprocess
$key_begin = subprocess.run(["gh", "api", "repos/o/r/issues/1/comments"])
EOF
---
cat <<'EOF' | python3
$key_begin gh api repos/o/r/issues/1/comments
EOF
---
node -e 'const $x = "gh api repos/o/r/pulls/6"; console.log($x)'
---
ruby -e '$stdout.puts `gh api repos/o/r/issues/1/comments`'
CASES

# Criterion: a merge with a PR number found in a script goes to the gate, which refuses PR 6.
hook_cases 2 "PR 6 in $repo: merge-gate: refused" <<'CASES'
python3 <<'EOF'
import subprocess
subprocess.run(["gh", "pr", "merge", "6"])
EOF
---
node -e "require('child_process').execSync('gh api -X PUT repos/o/r/pulls/6/merge')"
---
python3 <<'EOF'
$key_begin = 1
os.system("gh pr --repo o/r merge 6 --squash")
EOF
---
ruby -e 'system("gh api -X PUT /REPOS/O/R/PULLS/6/MERGE?merge_method=squash")'
---
cat <<'EOF' | python3 | bash
gh pr merge 6
EOF
CASES
: >"$GH_STUB_DIR/calls"
event "node -e \"require('child_process').execSync('gh api -X PUT repos/o/r/pulls/6/merge')\""
run "hook: node api merge names its repository" 2 "$hook"
grep -qx 'pr view 6 --repo o/r --json number,url' "$GH_STUB_DIR/calls" \
  || fail "hook: node api merge names its repository: calls $(<"$GH_STUB_DIR/calls")"

# Criterion: a merge without a PR number found in a script is denied and named.
hook_cases 2 "mergePullRequest" <<'CASES'
perl <<'EOF'
my $q = 'mutation { mergePullRequest(input: {pullRequestId: "x"}) { clientMutationId } }';
system("gh", "api", "graphql", "-f", "query=$q");
EOF
CASES
hook_cases 2 "a merge in a python3 script cannot be checked: repos/o/r/merges; run gh pr merge as a shell command" <<'CASES'
python3 -c "import os; os.system('gh api repos/o/r/merges -f base=dev -f head=feature/x')"
CASES
hook_cases 2 "a merge in a python script cannot be checked: gh pr merge without a PR number" <<'CASES'
python <<'EOF'
subprocess.run(["gh", "pr", "merge", number, "--squash"])
EOF
CASES

# Criterion: ssh and su, shell commands, and bash stay with the shell rules.
hook_cases 2 "PR 6 in $repo: merge-gate: refused" <<'CASES'
ssh host 'gh pr merge 6'
---
su -c 'gh pr merge 6'
CASES
hook_cases 2 "cannot check what" <<'CASES'
$x && echo "gh pr merge 6"
---
c="import os; os.system('gh pr merge 6')"; python3 <<< "$c"
---
bash <<'EOF'
$key_begin gh api repos/o/r/issues/1/comments
EOF
---
ssh host <<'EOF'
$key_begin gh api repos/o/r/issues/1/comments
EOF
CASES

# A branch merge names no PR to check.
hook_cases 2 "a branch merge has no PR to check" <<'CASES'
gh api repos/example/project/merges -f base=dev -f head=feature/x
---
gh api -X POST /repos/example/project/merges/ -f base=dev -f head=feature/x
---
gh api --method=POST 'https://api.github.com/repos/example/project/merges?x=1' --input body.json
---
gh api -XPOST REPOS/Example/Project/Merges -f base=dev
CASES

# Inline merge mutations, and a body file named by an attached flag.
printf '%s\n' '{"query": "mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }"}' >"$work/m.json"
hook_cases 2 "a GraphQL merge cannot be checked" <<'CASES'
gh api graphql -f query='mutation { mergeBranch(input: {repositoryId: "x", base: "dev", head: "f"}) { clientMutationId } }'
---
gh api /graphql -f query='mutation { MERGEBRANCH(input: {}) { clientMutationId } }'
---
gh api https://api.github.com/graphql -f query='mutation { enqueuePullRequest(input: {pullRequestId: "x"}) { clientMutationId } }'
---
gh api graphql -Fquery=@m.json
---
gh api graphql --input=m.json
CASES
hook_cases 2 "cannot tell which PR this merges" <<'CASES'
gh pr merge "$(gh pr list --json number --jq '.[0].number')"
---
echo 6 | xargs gh pr merge --squash
---
cd "$somewhere" && gh pr merge 6
CASES

# A quoted mention, a heredoc that only cat reads, and a chain of readers stay allowed.
hook_cases 0 <<'CASES'
bash -c "echo 'gh pr merge 6'"
---
"$root/scripts/check" && bash "$root/tests/run" && echo "gh pr merge 6"
---
echo "\$(gh pr merge 6) is how the loop merges"
---
gh issue comment 9 --body "Run \`gh pr merge 6\` once approved"
---
git commit -m "$(cat <<'EOF'
feat: document "run gh pr merge 6" in the loop

Body line.
EOF
)"
---
gh pr create --title "feat: x" --body "$(cat <<'EOF'
Next: gh pr merge 6 once "approved".
EOF
)"
---
cat <<'EOF' | gh issue comment 9 --body-file -
Then: gh pr merge 6
EOF
---
cat <<'EOF' | tee note.md | gh issue comment 9 --body-file -
Then: gh pr merge 6
EOF
---
cat <<'EOF' >note.md || true
gh pr merge 6
EOF
---
gh issue comment 9 --body-file - <<'EOF'
merged: $(gh pr merge 6)
EOF
---
gh api repos/example/project/issues/9/comments --input - <<'EOF'
{"body": "Then gh pr merge 6; mergePullRequest stays denied."}
EOF
---
gh api graphql -F query=@- <<'EOF'
query { viewer { login } }
EOF
---
gh pr -R example/project comment 6 --body "merge 6 once approved"
---
gh -R example/project pr list --search "merge"
---
gh api repos/example/project/issues/9/comments -f body='The hook denies mergePullRequest calls'
---
gh api repos/example/project/issues/9/comments -f body='Branch merges through /merges and mergeBranch are denied'
---
gh api "repos/$repo/pulls/$n"
---
gh api -X POST "repos/$repo/issues/9/comments" -f body="merge after approval"
---
gh api graphql -f query='query($owner: String!) { repository(owner: $owner, name: "x") { mergeCommitAllowed } }' -F owner=example
CASES

# A GraphQL merge read from stdin or a file, and a REST merge with a query string.
hook_cases 2 "a GraphQL merge cannot be checked" <<'CASES'
gh api graphql -F query=@- <<'EOF'
mutation { mergePullRequest(input: {pullRequestId: "x"}) { clientMutationId } }
EOF
---
gh api graphql --input - <<'EOF'
{"query": "mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }"}
EOF
---
echo '{"query": "mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }"}' | gh api graphql --input -
---
gh api graphql -f query='mutation { enablePullRequestAutoMerge(input: {pullRequestId: "x"}) { clientMutationId } }'
CASES
printf '%s\n' '{"query": "mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }"}' >"$work/merge.json"
event "gh api graphql --input merge.json"
run "hook: graphql merge from a file" 2 "$hook"
says "hook: graphql merge from a file" "a GraphQL merge cannot be checked"
event "gh api -X PUT repos/$repo/pulls/6/merge?merge_method=squash"
run "hook: api merge with a query string" 2 "$hook"
says "hook: api merge with a query string" "PR 6 in $repo: merge-gate: refused"

# PR 5 passes: a merge inside a substitution is allowed, and the arguments after one are kept.
pr 5 "[\"$label\"]" "$(labeled owner-a "$after")"
event "gh api -X PUT 'repos/$repo/pulls/5/merge?merge_method=squash'"
run "hook: api merge with a query string passing" 0 "$hook"
event "out=\"\$(gh pr merge 5 --squash)\""
run "hook: quoted merge passing" 0 "$hook"
event "gh pr --repo=$repo merge 5 --squash"
run "hook: repository before the subcommand passing" 0 "$hook"
event "python3 <<'EOF'${nl}subprocess.run([\"gh\", \"pr\", \"merge\", \"5\"])${nl}EOF"
run "hook: python3 merge passing" 0 "$hook"
event "node -e \"execSync('gh api -X PUT repos/$repo/pulls/5/merge')\""
run "hook: node api merge passing" 0 "$hook"
: >"$GH_STUB_DIR/calls"
event "gh pr merge 5 --squash --body \"\$(cat <<'EOF'${nl}feat: x \"y\"${nl}EOF${nl})\" -R $repo"
run "hook: arguments after a substitution" 0 "$hook"
grep -qx "pr view 5 --repo $repo --json number,url" "$GH_STUB_DIR/calls" \
  || fail "hook: arguments after a substitution: calls $(<"$GH_STUB_DIR/calls")"
pr 6 '[]'
rm -f "$GH_STUB_DIR/pr-view.json"
event "gh pr merge 5"
run "hook: PR unresolved" 2 "$hook"
says "hook: PR unresolved" "cannot tell which PR this merges"

event "gh api -X PUT repos/$repo/pulls/5/merge -f merge_method=squash"
run "hook: api merge passing" 0 "$hook"
event "gh api --method PUT /repos/$repo/pulls/5/merge; gh api -X PUT repos/$repo/pulls/6/merge"
run "hook: second api merge refused" 2 "$hook"
says "hook: second api merge refused" "PR 6 in $repo: merge-gate: refused"
event "gh api -X PUT 'repos/{owner}/{repo}/pulls/5/merge'"
run "hook: api placeholders" 2 "$hook"
says "hook: api placeholders" "cannot tell which PR this merges"
event "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }'"
run "hook: graphql merge" 2 "$hook"
event "gh api repos/$repo/pulls/6"
run "hook: api read" 0 "$hook"

event "gh api -X PUT repos/$repo/pulls/5/merge"
TMPDIR=$work/no-such-dir run "hook: mktemp fails" 2 "$hook"
says "hook: mktemp fails" "cannot create a temporary directory"
run "hook: gate unavailable" 2 env GH_STUB_DIR="$work/usage" "$hook"
says "hook: gate unavailable" "merge-gate: unavailable"

# The hook removes its own mktemp directory and nothing else.
mkdir -p "$work/tmp" "$work/keep" "$work/bin"
printf '#!/usr/bin/env bash\necho "%s"\n' "$work/keep" >"$work/bin/mktemp"
chmod +x "$work/bin/mktemp"
event "gh api -X PUT repos/$repo/pulls/6/merge"
TMPDIR=$work/tmp run "hook: own directory removed" 2 "$hook"
says "hook: own directory removed" "PR 6 in $repo: merge-gate: refused"
[ -z "$(ls -A "$work/tmp")" ] || fail "hook: own directory removed: left $(ls -A "$work/tmp")"
PATH=$work/bin:$PATH TMPDIR=$work/tmp run "hook: other directory kept" 2 "$hook"
says "hook: other directory kept" "PR 6 in $repo: merge-gate: refused"
[ -d "$work/keep" ] || fail "hook: other directory kept: $work/keep was removed"

if [ "$failures" -gt 0 ]; then
  echo "merge-gate: $failures failed"
  exit 1
fi
echo "merge-gate: all passed"
