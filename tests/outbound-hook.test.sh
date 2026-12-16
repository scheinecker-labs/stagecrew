#!/usr/bin/env bash
# Usage: tests/outbound-hook.test.sh
# Feeds PreToolUse events to hooks/outbound-hook, with tests/stubs/gh first on PATH so that no call
# reaches the network, and checks its decisions, the body files it rewrites and its attempt counts.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
hook=$root/hooks/outbound-hook
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="$root/tests/stubs:$PATH"
export GH_STUB_DIR=$work/gh TMPDIR=$work/tmp
mkdir -p "$GH_STUB_DIR" "$TMPDIR" "$work/cwd"
failures=0
repo=example/project
home_path=$(printf '/%s/alice/notes' home)
finding=$'first line\n'"see $home_path"
redacted=$'first line\nsee [removed: private-path]notes\noutbound-check: 1 passages removed (private-path)'

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: hook <name> <command> [<session>]; runs the hook on a Bash event, leaving stdout in $out.
hook() {
  local rc=0
  out=$(jq -n --arg c "$2" --arg d "$work/cwd" --arg s "${3:-s1}" \
    '{session_id: $s, cwd: $d, hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}}' \
    | "$hook" 2>"$work/stderr") || rc=$?
  [ "$rc" -eq 0 ] || fail "$1: exit $rc; stderr: $(<"$work/stderr")"
}

decision() { jq -r '.hookSpecificOutput.permissionDecision // empty' <<<"$out" 2>/dev/null || echo "not JSON: $out"; }
reason() { jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$out" 2>/dev/null || true; }

# Usage: denied <name> <attempt>; the last decision is a deny naming the line, the class and the attempt.
denied() {
  [ "$(decision)" = deny ] || fail "$1: decision is '$(decision)', want deny: $out"
  [[ $(reason) == "stagecrew outbound check"*"attempt $2 of 3"*"line 2: private-path"* ]] || fail "$1: reason: $(reason)"
}

# Usage: undecided <name>; the hook printed no decision.
undecided() { [ -z "$out" ] || fail "$1: a decision: $out"; }

body() { printf '%s\n' "$1" >"$work/cwd/body.md"; }
post_file="gh issue comment 5 --repo $repo --body-file body.md"

# AC: hooks/hooks.json registers both hooks on Bash.
registered=$(jq -c '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | capture("hooks/(?<h>[a-z-]+)").h]' \
  "$root/hooks/hooks.json")
[ "$registered" = '["merge-gate-hook","outbound-hook"]' ] || fail "hooks.json registers $registered"

# AC: attempts 1 and 2 with a finding are denied with line and class; attempt 3 is allowed redacted.
body "$finding"
hook "attempt 1" "$post_file"
denied "attempt 1" 1
[[ $(reason) != *redacted* ]] || fail "attempt 1: announces the redaction: $(reason)"
hook "attempt 2" "$post_file"
denied "attempt 2" 2
[[ $(reason) == *"next attempt with findings is redacted"* ]] || fail "attempt 2: no redaction announced: $(reason)"
[ "$(<"$work/cwd/body.md")" = "$finding" ] || fail "attempt 2: the body file changed"
hook "attempt 3" "$post_file"
[ "$(decision)" = allow ] || fail "attempt 3: decision is '$(decision)', want allow: $out"
[ "$(<"$work/cwd/body.md")" = "$redacted" ] || fail "attempt 3: body file holds
$(<"$work/cwd/body.md")"
[[ $(jq -r '.hookSpecificOutput.additionalContext' <<<"$out") == *"(private-path)"* ]] || fail "attempt 3: no note naming the class: $out"

# AC: on attempt 3 a text ending with an audit line keeps it last, the outbound-check line above it,
# an audit line with a round and a class as well.
session=0
for audit in "model: opus, effort: high, stage: critic, verdict: APPROVE" \
  "model: script, effort: script, stage: closer, verdict: failed, round: 2, class: gate-refused"; do
  session=$((session + 1))
  body "$finding"$'\n\n'"$audit"
  for attempt in 1 2 3; do hook "audit line $session, attempt $attempt" "$post_file" "audit-$session"; done
  [ "$(decision)" = allow ] || fail "audit line $session: decision is '$(decision)', want allow: $out"
  [ "$(<"$work/cwd/body.md")" = $'first line\nsee [removed: private-path]notes\n\noutbound-check: 1 passages removed (private-path)\n'"$audit" ] \
    || fail "audit line $session: body file holds
$(<"$work/cwd/body.md")"
  [[ $(jq -r '.hookSpecificOutput.additionalContext' <<<"$out") == *"(private-path)" ]] || fail "audit line $session: note: $out"
done

# AC: a clean text after a finding is allowed and resets the count.
body "$finding"
hook "finding before a clean text" "$post_file"
denied "finding before a clean text" 1
body "first line"
hook "clean text" "$post_file"
undecided "clean text"
body "$finding"
hook "finding after a clean text" "$post_file"
denied "finding after a clean text" 1

# Counts are kept per issue and per session.
hook "another issue" "gh issue comment 6 --repo $repo --body-file body.md"
denied "another issue" 1
hook "another session" "$post_file" s2
denied "another session" 1

# AC: a command it cannot parse is allowed unchanged.
for command in "$post_file && echo done" "gh issue comment 5 --body \"\$TEXT\"" "gh issue comment 5 --body-file -"; do
  hook "unparsable: $command" "$command"
  undecided "unparsable: $command"
done
[ "$(<"$work/cwd/body.md")" = "$finding" ] || fail "unparsable: the body file changed"

# AC: a command that writes no text gets no decision.
hook "gh pr view" "gh pr view 3 --repo $repo"
undecided "gh pr view"
hook "gh api read" "gh api repos/$repo/issues/5/comments"
undecided "gh api read"

# An inline body: denied twice, then the updated command posts the redacted text.
inline="gh pr comment 7 -R $repo --body '$finding'"
hook "inline attempt 1" "$inline"
denied "inline attempt 1" 1
hook "inline attempt 2" "$inline"
hook "inline attempt 3" "$inline"
[ "$(decision)" = allow ] || fail "inline attempt 3: decision is '$(decision)', want allow: $out"
updated=$(jq -r '.hookSpecificOutput.updatedInput.command' <<<"$out")
echo '{"labels": [], "comments": []}' >"$GH_STUB_DIR/issue.json"
sed 's/^gh pr comment/gh issue comment/' <<<"$updated" | bash
[ "$(jq -r '.comments[0].body' "$GH_STUB_DIR/issue.json")" = "$redacted" ] || fail "inline attempt 3: posted
$(jq -r '.comments[0].body' "$GH_STUB_DIR/issue.json")"

# The other text sources, each in a session of its own.
sources=("gh api repos/$repo/issues/5/comments -f 'body=$finding'"
  "gh api -X POST repos/$repo/issues/5/comments -F body=@body.md"
  "gh issue create --repo $repo --title Example --body '$finding'"
  "gh api -XPOST repos/$repo/issues/5/comments -f 'body=$finding'"
  "gh api repos/$repo/issues/5/comments -f'body=$finding'"
  "gh api repos/$repo/issues/5/comments --raw-field='body=$finding'"
  "gh api repos/$repo/issues/5/comments -Fbody=@body.md"
  "gh issue edit 3 -R $repo --remove-milestone --body '$finding'"
  "gh pr edit 3 -R $repo --remove-milestone --body-file body.md"
  "gh api -X PATCH repos/$repo/pulls/4 -F body=@body.md"
  "gh api --method PATCH repos/$repo/issues/4 -f 'body=$finding'"
  "gh api -X patch repos/$repo/issues/comments/77 -F body=@body.md")
for i in "${!sources[@]}"; do
  hook "${sources[i]}" "${sources[i]}" "source-$i"
  denied "${sources[i]}" 1
done

# AC: the Closer's PR body calls, read from skills/work-issue/stages/closer.md with every placeholder
# filled by a literal value, are denied on attempt 1 when the body file holds a finding.
closer_brief=$root/skills/work-issue/stages/closer.md
mkdir -p "$work/closer"
printf '%s\n' "$finding" >"$work/closer/pr-body.md"
for call in 'gh pr create' 'gh api -X PATCH'; do
  line=$(grep -m1 -F "$call" "$closer_brief" | sed 's/^ *//') || true
  [ -n "$line" ] || { fail "closer brief: no '$call' line"; continue; }
  line=${line//<slug>/$repo}
  line=${line//<pr_base>/dev}
  line=${line//<branch>/feature/example-1}
  line=${line//<title>/Example}
  line=${line//<pr>/4}
  line=${line//<tmp_dir>/$work/closer}
  [[ $line != *'<'*'>'* ]] || fail "closer brief: '$call' keeps a placeholder: $line"
  hook "closer brief: $call" "$line" "closer-${call// /-}"
  denied "closer brief: $call" 1
done

# Only POST and PATCH on the four endpoints are checked; every other write path is passed over.
others=("gh api -XGET repos/$repo/issues/5/comments -f 'body=$finding'"
  "gh api -X PUT repos/$repo/issues/5/comments -f 'body=$finding'"
  "gh api repos/$repo/pulls/4/comments -f 'body=$finding'"
  "gh api repos/$repo/pulls/4/reviews -f 'body=$finding'")
for command in "${others[@]}"; do
  hook "$command" "$command" other
  undecided "$command"
done

# A --repo of the form HOST/OWNER/REPO names the same target as OWNER/REPO: a private repository
# mentioned for a public target is found under both.
mkdir -p "$GH_STUB_DIR/api/repos/example"
echo '{"private": false}' >"$GH_STUB_DIR/api/repos/$repo.json"
echo '{"private": true}' >"$GH_STUB_DIR/api/repos/example/hidden.json"
for target in "$repo" "github.com/$repo"; do
  hook "--repo $target" "gh issue comment 3 -R $target --body 'see example/hidden#3'" "target-${target//\//-}"
  [ "$(decision)" = deny ] && [[ $(reason) == *"line 1: private-repo"* ]] || fail "--repo $target: $out"
done

# The check runs in the call's directory: a bare owner/repo that is a path there is no mention.
bare="gh issue comment 3 -R $repo --body 'see example/hidden'"
hook "bare private" "$bare" bare-1
[ "$(decision)" = deny ] || fail "bare private: decision is '$(decision)', want deny: $out"
mkdir -p "$work/cwd/example/hidden"
hook "bare path in the cwd" "$bare" bare-2
undecided "bare path in the cwd"

# A command that is no gh call is passed over before it is parsed, so its length costs nothing.
max_ms=3000
long="python3 -c '$(printf 'x%.0s' $(seq 100000))'"
start=$(date +%s%N)
hook "long command" "$long"
elapsed_ms=$((($(date +%s%N) - start) / 1000000))
undecided "long command"
[ "$elapsed_ms" -lt "$max_ms" ] || fail "long command: $elapsed_ms ms, want under $max_ms"

[ "$failures" -eq 0 ] && echo "outbound-hook: all passed"
exit $((failures > 0))
