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

# Usage: comment <header-verdict> <severity-line> [<item-line>...]; writes $work/comment.md with the
# criteria, the items section, a later section with list lines, the severity line and the audit line.
comment() {
  local header=$1 severity=$2
  shift 2
  {
    printf '## [stage:critic] %s\n\n### Acceptance criteria\n- AC 1: verified, tests/x.test.sh:10\n\n' "$header"
    printf '%s\n' "$items_heading" "$@"
    printf '\n### Notes\n- not an item\n\n%s\n' "$severity"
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
comment 'REVISE two items to fix' "$(severity important=2)"
run "header text after the verdict" 0 "$verdict" "$work/comment.md"
expect "header text after the verdict" .verdict '"REVISE"'
comment APPROVE "$(severity)"
sed -i 's/$/\r/' "$work/comment.md"
run "CRLF line ends" 0 "$verdict" "$work/comment.md"
expect "CRLF line ends" .verdict '"APPROVE"'

# Usage: malformed <name> <stderr-part>; $work/comment.md must be refused as malformed.
malformed() {
  run "$1" 2 "$verdict" "$work/comment.md"
  [ -z "$out" ] || fail "$1: stdout not empty: $out"
  [[ $err == *"malformed: "*"$2"* ]] || fail "$1: stderr lacks '$2': $err"
}
comment APPROVE "$(severity)"
sed -i '1s/.*/## Critic review/' "$work/comment.md"
malformed "no header" "first line"
comment GO "$(severity)"
malformed "unknown verdict" 'verdict "GO"'
comment '' "$(severity)"
malformed "no verdict" 'verdict ""'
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

run "usage" 3 "$verdict"
run "missing file" 3 "$verdict" "$work/none.md"

[ "$failures" -eq 0 ] && echo "critic-verdict: all passed"
exit $((failures > 0))
