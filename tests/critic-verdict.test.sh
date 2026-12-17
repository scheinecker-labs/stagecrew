#!/usr/bin/env bash
# Usage: tests/critic-verdict.test.sh
# Runs scripts/critic-verdict on Critic comments shaped like the Critic brief asks for, ending with
# the scripts/audit-line output, and on malformed ones.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
verdict=$root/scripts/critic-verdict
items_heading=$(jq -r .markers.critic_items "$root/skills/work-issue/config-fields.json")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
zero='{"blocker":0,"important":0,"nit":0,"unverified":0,"deferred":0}'
reviewed=0123456789abcdef0123456789abcdef01234567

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

# Usage: [head_line=<line>] comment <header-verdict> <severity-line> [<item-line>...]; writes
# $work/comment.md with the criteria, the items section, a later section with list lines, the severity
# line, the head line (by default "head-sha: $reviewed", none when empty) and the audit line.
comment() {
  local header=$1 severity=$2 head=${head_line-"head-sha: $reviewed"}
  shift 2
  {
    printf '## [stage:critic] %s\n\n### Acceptance criteria\n- AC 1: verified, tests/x.test.sh:10\n\n' "$header"
    printf '%s\n' "$items_heading" "$@"
    printf '\n### Notes\n- not an item\n\n%s\n' "$severity"
    [ -z "$head" ] || printf '%s\n' "$head"
    "$root/scripts/audit-line" critic --model opus --effort high
  } >"$work/comment.md"
}

# Usage: severity <key>=<value>...; the severity line with the given counts, the rest 0.
severity() {
  local pair json=$zero
  for pair in "$@"; do json=$(jq -c --arg k "${pair%%=*}" --argjson v "${pair#*=}" '.[$k] = $v' <<<"$json"); done
  printf 'severity: %s' "$json"
}

comment APPROVE "$(severity)"
run "approve" 0 "$verdict" "$work/comment.md"
expect "approve" '[.verdict, .severity, .items]' "[\"APPROVE\",$zero,[]]"
comment APPROVE "$(severity deferred=2)"
run "approve with deferred" 0 "$verdict" "$work/comment.md"
expect "approve with deferred" .severity.deferred 2
comment APPROVE "$(severity unverified=1 deferred=2)"
run "approve with unverified" 4 "$verdict" "$work/comment.md"
expect "approve with unverified: printed" '[.verdict, .severity.unverified]' '["APPROVE",1]'
[[ $err == *"inconsistent"* ]] || fail "approve with unverified: stderr: $err"
comment APPROVE "$(severity blocker=1)"
run "approve with a blocker" 4 "$verdict" "$work/comment.md"
comment APPROVE "$(severity nit=1)" '- nit: the usage line is long.'
run "approve with a nit" 0 "$verdict" "$work/comment.md"
expect "approve with a nit" .items '["nit: the usage line is long."]'

comment REVISE "$(severity blocker=1 important=1)" '- blocker: AC 2 fails, scripts/x:12.' \
  '  continued on an indented line' '1. [ ] important: no test for exit 3.' 'plain text, not an item'
run "revise" 0 "$verdict" "$work/comment.md"
expect "revise" '[.verdict, .items]' '["REVISE",["blocker: AC 2 fails, scripts/x:12.","important: no test for exit 3."]]'
comment ESCALATE "$(severity blocker=1)" '- blocker: the spec contradicts AGENTS.md.'
run "escalate" 0 "$verdict" "$work/comment.md"
expect "escalate" '[.verdict, (.items | length)]' '["ESCALATE",1]'
comment APPROVE "$(severity)"
sed -i 's/$/\r/' "$work/comment.md"
run "CRLF line ends" 0 "$verdict" "$work/comment.md"
expect "CRLF line ends" .verdict '"APPROVE"'

# AC 1: an APPROVE needs a line "head-sha: <40-hex sha>"; exit 4 wins over exit 5.
head_line='' comment APPROVE "$(severity)"
run "AC 1: approve without head-sha" 5 "$verdict" "$work/comment.md"
expect "AC 1: approve without head-sha: printed" '[.verdict, .severity, .items]' "[\"APPROVE\",$zero,[]]"
[[ $err == *'no head-sha: APPROVE has no line "head-sha: <40-hex sha>"'* ]] || fail "AC 1: approve without head-sha: stderr: $err"
for line in "head-sha: ${reviewed:0:7}" "head-sha: $reviewed done" "Head-sha: $reviewed" " head-sha: $reviewed"; do
  head_line=$line comment APPROVE "$(severity)"
  run "AC 1: approve with '$line'" 5 "$verdict" "$work/comment.md"
done
head_line="head-sha: ${reviewed:0:7}"$'\n'"head-sha: $reviewed" comment APPROVE "$(severity)"
run "AC 1: approve with a later valid head-sha line" 0 "$verdict" "$work/comment.md"
head_line='' comment APPROVE "$(severity unverified=1)"
run "AC 1: approve with unverified, without head-sha" 4 "$verdict" "$work/comment.md"
expect "AC 1: approve with unverified, without head-sha: printed" .severity.unverified 1
[[ $err == *"inconsistent: APPROVE with blocker 0, unverified 1"* && $err == *"no head-sha: "* ]] \
  || fail "AC 1: approve with unverified, without head-sha: stderr lacks a reason: $err"
head_line='' comment REVISE "$(severity important=1)" '- important: no test for exit 3.'
run "AC 1: revise without head-sha" 0 "$verdict" "$work/comment.md"
[ -z "$err" ] || fail "AC 1: revise without head-sha: stderr: $err"

# Usage: malformed <name> <stderr-part>; $work/comment.md must be refused as malformed, with the JSON
# that records nothing.
malformed() {
  run "$1" 2 "$verdict" "$work/comment.md"
  expect "$1: printed" . '{"verdict":null,"severity":null,"items":[],"record":null}'
  [[ $err == *"malformed: "*"$2"* ]] || fail "$1: stderr lacks '$2': $err"
}
comment APPROVE "$(severity)"
sed -i '1s/.*/## Critic review/' "$work/comment.md"
malformed "no header" "first line"
comment GO "$(severity)"
malformed "unknown verdict" 'verdict "GO"'
comment '' "$(severity)"
malformed "no verdict" 'verdict ""'
# AC 2: the first line is exactly "## [stage:critic] <verdict>".
comment 'APPROVE extra' "$(severity)"
malformed "AC 2: text after the verdict" 'not exactly "## [stage:critic] <verdict>"'
comment 'REVISE two items to fix' "$(severity important=2)"
malformed "AC 2: text after a revise" "not exactly"
comment ' APPROVE' "$(severity)"
malformed "AC 2: two spaces before the verdict" "not exactly"
comment 'APPROVE ' "$(severity)"
malformed "AC 2: a space after the verdict" "not exactly"
comment APPROVE "$(severity)"
sed -i '1s/.*/## [stage:critic]APPROVE/' "$work/comment.md"
malformed "AC 2: no space before the verdict" "first line"
comment APPROVE 'no severity here'
malformed "no severity line" 'found 0'
comment APPROVE "$(severity)"$'\n'"$(severity)"
malformed "two severity lines" 'found 2'
comment APPROVE 'severity: {"blocker":0,'
malformed "invalid JSON" "not a JSON object"
comment APPROVE 'severity: [0, 0, 0, 0, 0]'
malformed "not an object" "not a JSON object"
comment APPROVE 'severity: {"blocker":0,"important":0,"nit":0,"unverified":0}'
malformed "missing key" "keys are not exactly"
comment APPROVE "$(severity extra=0)"
malformed "unknown key" "keys are not exactly"
comment APPROVE "$(severity nit=-1)"
malformed "negative count" "non-negative integer"
comment APPROVE "$(severity nit=1.5)"
malformed "fractional count" "non-negative integer"
comment APPROVE "$(severity nit='"1"')"
malformed "string count" "non-negative integer"

# AC 1: record says what to record for each exit.
comment APPROVE "$(severity)"
run "AC 1: record, approve with head-sha" 0 "$verdict" "$work/comment.md"
expect "AC 1: record, approve with head-sha" .record '"APPROVE"'
comment REVISE "$(severity important=1)" '- important: no test for exit 3.'
run "AC 1: record, revise" 0 "$verdict" "$work/comment.md"
expect "AC 1: record, revise" .record '"REVISE"'
comment APPROVE "$(severity blocker=1)"
run "AC 1: record, approve with a blocker" 4 "$verdict" "$work/comment.md"
expect "AC 1: record, approve with a blocker" '[.verdict, .record]' '["APPROVE","REVISE"]'
head_line='' comment APPROVE "$(severity)"
run "AC 1: record, approve without head-sha" 5 "$verdict" "$work/comment.md"
expect "AC 1: record, approve without head-sha" '[.verdict, .record]' '["APPROVE",null]'
head_line='' comment APPROVE "$(severity unverified=1)"
run "AC 1: record, approve with unverified, without head-sha" 4 "$verdict" "$work/comment.md"
expect "AC 1: record, approve with unverified, without head-sha" .record '"REVISE"'
comment APPROVE "$(severity)"
sed -i '1s/.*/## Critic review/' "$work/comment.md"
run "AC 1: record, malformed header" 2 "$verdict" "$work/comment.md"
expect "AC 1: record, malformed header" '[.verdict, .severity, .items, .record]' '[null,null,[],null]'

run "usage" 3 "$verdict"
[ -z "$out" ] || fail "usage: stdout not empty: $out"
run "missing file" 3 "$verdict" "$work/none.md"
[ -z "$out" ] || fail "missing file: stdout not empty: $out"

[ "$failures" -eq 0 ] && echo "critic-verdict: all passed"
exit $((failures > 0))
