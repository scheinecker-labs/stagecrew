#!/usr/bin/env bash
# Usage: tests/config-check.test.sh
# Runs scripts/config-check on this repository and on stagecrew.json fixtures built at runtime.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
check_script=$root/scripts/config-check
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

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

# Usage: fixture <name> <jq-filter>; writes the complete config edited by <jq-filter> as
# <name>/stagecrew.json and prints the directory.
fixture() {
  local dir=$work/$1
  mkdir -p "$dir"
  jq "$2" <<<"$complete" >"$dir/stagecrew.json"
  echo "$dir"
}

# Usage: bin_dir <name> <tool>...; prints a directory holding links to the named tools only.
bin_dir() {
  local dir=$work/$1 tool
  shift
  mkdir -p "$dir"
  for tool in "$@"; do ln -s "$(command -v "$tool")" "$dir/$tool"; done
  echo "$dir"
}

complete='{
  "branch_pattern": "feature/<short>-<issue>",
  "default_branch": "main",
  "pr_base": "main",
  "commit_format": "conventional",
  "syntax_check": "make lint",
  "smoke_test": "make test",
  "models": {"validator": "haiku", "implementer": "opus", "tester": "sonnet", "critic": "fable"},
  "efforts": {"critic": "max"},
  "deploy_command": "make deploy"
}'

run "this repository" 0 "$check_script" "$root"
expect "this repository: stages" .stages \
  '{"validator":{"model":"sonnet","effort":"medium"},"implementer":{"model":"opus","effort":"high"},"tester":{"model":"sonnet","effort":"medium"},"critic":{"model":"opus","effort":"high"}}'
expect "this repository: nothing missing" '[.missing, .invalid]' '[[],[]]'
expect "this repository: declared test layers" .standards.test_layers \
  '[{"name":"unit","command":"tests/run --unit"},{"name":"integration","command":"bash tests/integration/work-issue.test.sh"},{"name":"smoke","command":"scripts/config-check ."}]'

dir=$(fixture complete .)
run "complete" 0 "$check_script" "$dir"
expect "complete: no identity in the standards" '.standards | has("commit_identity")' false
expect "complete: stages" .stages \
  '{"validator":{"model":"haiku","effort":null},"implementer":{"model":"opus","effort":null},"tester":{"model":"sonnet","effort":null},"critic":{"model":"fable","effort":"max"}}'
expect "complete: set optional field" .standards.deploy_command '"make deploy"'
expect "complete: defaults" '.standards | [.linter, .docs_command, .hard_gates, .default_oos, .ac_templates, .revise_cap, .wallclock_min]' \
  '["","",[],[],[],3,240]'

expect "complete: implicit smoke layer" .standards.test_layers '[{"name":"smoke","command":"make test"}]'
expect "complete: max_file_lines defaults to null" '.standards | [has("max_file_lines"), .max_file_lines]' '[true,null]'

# AC: max_file_lines of 0, -1 and "600" is refused, 600 is accepted.
for value in 0 -1 '"600"'; do
  dir=$(fixture "refused-max-file-lines" ".max_file_lines = $value")
  run "max_file_lines $value" 2 "$check_script" "$dir"
  expect "max_file_lines $value: invalid" '[.invalid, .standards]' \
    '[[{"field":"max_file_lines","problem":"expected a positive integer"}],null]'
done
dir=$(fixture accepted-max-file-lines '.max_file_lines = 600')
run "max_file_lines 600" 0 "$check_script" "$dir"
expect "max_file_lines 600: in the standards" .standards.max_file_lines 600

# AC: max_comment_percent 15 is in the standards, unset it is null there, and 0, 101 and "15" are
# refused as no integer from 1 to 100.
dir=$(fixture unset-max-comment-percent .)
run "max_comment_percent unset" 0 "$check_script" "$dir"
expect "max_comment_percent unset: null in the standards" '.standards | [has("max_comment_percent"), .max_comment_percent]' '[true,null]'
dir=$(fixture accepted-max-comment-percent '.max_comment_percent = 15')
run "max_comment_percent 15" 0 "$check_script" "$dir"
expect "max_comment_percent 15: in the standards" .standards.max_comment_percent 15
for value in 0 101 '"15"'; do
  dir=$(fixture refused-max-comment-percent ".max_comment_percent = $value")
  run "max_comment_percent $value" 2 "$check_script" "$dir"
  expect "max_comment_percent $value: invalid" '[.invalid, .standards]' \
    '[[{"field":"max_comment_percent","problem":"expected an integer from 1 to 100"}],null]'
done

dir=$(fixture empty-mandatory '.commit_format = ""')
run "empty mandatory string" 0 "$check_script" "$dir"
expect "empty mandatory string: set" .standards.commit_format '""'

for field in syntax_check smoke_test; do
  dir=$(fixture "empty-$field" ".$field = \"\"")
  run "empty $field" 2 "$check_script" "$dir"
  expect "empty $field: invalid" '[.invalid, .missing, .standards]' \
    "[[{\"field\":\"$field\",\"problem\":\"expected a non-empty command\"}],[],null]"
done

layers='[{"name":"unit","command":"make unit"},{"name":"integration-2","command":"make it"}]'
dir=$(fixture layers ".test_layers = $layers")
run "test_layers" 0 "$check_script" "$dir"
expect "test_layers: as declared" .standards.test_layers "$layers"

dir=$(fixture duplicate-layer '.test_layers = [{"name": "unit", "command": "a"}, {"name": "unit", "command": "b"}]')
run "duplicate layer name" 2 "$check_script" "$dir"
expect "duplicate layer name: invalid" .invalid '[{"field":"test_layers","problem":"duplicate name \"unit\""}]'

dir=$(fixture bad-layers '.test_layers = [{"name": "Unit", "command": ""}, "unit"]')
run "bad layers" 2 "$check_script" "$dir"
expect "bad layers: one entry per violation" '.invalid | map(.field)' '["test_layers","test_layers","test_layers"]'

dir=$(fixture no-layers '.test_layers = []')
run "empty test_layers" 2 "$check_script" "$dir"
expect "empty test_layers: invalid" '.invalid | map(.field)' '["test_layers"]'

# AC: a rules list with both forms is read as declared and counts its unchecked entry.
rules='[{"rule":"No secrets","check":"tests/gates/leak-scan"},{"rule":"Comments say why","check":"none","reason":"judged by the Critic"}]'
dir=$(fixture rules ".rules = $rules")
run "rules" 0 "$check_script" "$dir"
expect "rules: as read, one unchecked" '.standards | [.rules, .rules_unchecked]' "[$rules,1]"
run "rules default" 0 "$check_script" "$(fixture no-rules .)"
expect "no rules: empty, none unchecked" '.standards | [.rules, .rules_unchecked]' '[[],0]'

# AC: an entry without rule, one with check "none" and no reason, and one with an extra key are
# each refused with its index.
dir=$(fixture bad-rules '.rules = [{"rule": "Fine", "check": "make lint"}, {"check": "make lint"},
  {"rule": "Judged", "check": "none"}, {"rule": "Extra", "check": "make lint", "owner": "ops"}]')
run "bad rules" 2 "$check_script" "$dir"
expect "bad rules: each refused with its index" .invalid '[{"field":"rules","problem":"entry 1: rule is not a non-empty text"},{"field":"rules","problem":"entry 2: check \"none\" needs a non-empty reason"},{"field":"rules","problem":"entry 3: unexpected key \"owner\""}]'
dir=$(fixture rule-shapes '.rules = [{"rule": "Gate", "check": "make lint", "reason": "why"}, {"rule": "Gate", "check": ""}, "Gate"]')
run "rule shapes" 2 "$check_script" "$dir"
expect "rule shapes: each refused with its index" '.invalid | map(.problem)' \
  '["entry 0: a reason goes only with check \"none\"","entry 1: check is not a non-empty command","entry 2: expected {rule, check} or {rule, check: \"none\", reason}"]'
run "rules not a list" 2 "$check_script" "$(fixture rules-object '.rules = {"rule": "Gate", "check": "make lint"}')"
expect "rules not a list: refused" '.invalid | map(.field)' '["rules"]'

# AC: a valid visual block is read as declared; each missing or empty key, an extra key, a url
# without scheme and a page without leading / is refused, naming the key.
visual='{"start": "npm start", "url": "http://localhost:3000", "pages": ["/", "/about"]}'
dir=$(fixture visual ".visual = $visual")
run "visual block" 0 "$check_script" "$dir"
expect "visual block: in the standards" .standards.visual "$(jq -c . <<<"$visual")"
run "no visual block" 0 "$check_script" "$(fixture no-visual .)"
expect "no visual block: null" .standards.visual null
# Usage: visual_refused <name> <jq-filter on the block> <want-problem>; the edited block exits 2 with
# exactly that one problem on field visual.
visual_refused() {
  local dir
  dir=$(fixture "visual-$1" ".visual = ($visual | $2)")
  run "visual $1" 2 "$check_script" "$dir"
  expect "visual $1: refused, naming the key" '[.invalid, .standards]' \
    "[[{\"field\":\"visual\",\"problem\":$(jq -n --arg p "$3" '$p')}],null]"
}
for key in start url pages; do
  visual_refused "missing-$key" "del(.$key)" "visual.$key: missing"
done
visual_refused empty-start '.start = ""' "visual.start: expected a non-empty command"
visual_refused empty-url '.url = ""' "visual.url: expected a URL starting with http:// or https://"
visual_refused empty-pages '.pages = []' "visual.pages: expected a non-empty list of paths"
visual_refused extra-key '.port = 3000' "visual.port: unexpected key"
visual_refused url-without-scheme '.url = "localhost:3000"' "visual.url: expected a URL starting with http:// or https://"
visual_refused page-without-slash '.pages = ["/", "about"]' "visual.pages: entry 1: expected a path starting with /"
visual_refused start-not-a-string '.start = ["npm", "start"]' "visual.start: expected a non-empty command"
run "visual not an object" 2 "$check_script" "$(fixture visual-string '.visual = "npm start"')"
expect "visual not an object: refused" .invalid '[{"field":"visual","problem":"expected {start, url, pages}"}]'

dir=$(fixture two-missing 'del(.pr_base, .models.tester)')
run "two mandatory fields missing" 2 "$check_script" "$dir"
expect "two missing: both named" .missing '["pr_base","models.tester"]'
expect "two missing: no standards" '[.standards, .stages, .invalid]' '[null,null,[]]'

dir=$(fixture leftover-identity '.commit_identity = {"name": "Example Author", "email": "1+example@users.noreply.github.com"}')
run "leftover commit_identity" 2 "$check_script" "$dir"
expect "leftover commit_identity: names the field" '[.invalid[].field, .missing, .standards]' '["commit_identity",[],null]'
expect "leftover commit_identity: says to remove it" \
  '.invalid[0].problem | test("^remove the field") and test("person running the loop")' true

dir=$(fixture invalid-values '.models.critic = "gpt" | .efforts.critic = "extreme" | .revise_cap = 0 | .hard_gates = "one gate"')
run "invalid values" 2 "$check_script" "$dir"
expect "invalid values: every field named" '.invalid | map(.field)' '["models.critic","hard_gates","efforts.critic","revise_cap"]'
expect "invalid values: expected vocabulary" '.invalid[0].problem' '"expected one of opus, sonnet, haiku, fable"'
expect "invalid values: nothing missing" .missing '[]'

dir=$(fixture unknown-key '.test_globs = ["tests/**/*.test.sh"] | .models.reviewer = "opus"')
run "unknown key" 0 "$check_script" "$dir"
expect "unknown key: not in the output" '[paths[] | select(. == "test_globs" or . == "reviewer")]' '[]'
[[ $out != *test_globs* && $out != *reviewer* ]] || fail "unknown key: appears in the output: $out"
jq -e '[.fields[].name] | index("test_globs") == null' "$root/skills/work-issue/config-fields.json" >/dev/null \
  || fail "config-fields.json declares test_globs"

mkdir "$work/invalid-json"
printf '{"pr_base": "dev",\n' >"$work/invalid-json/stagecrew.json"
run "invalid JSON" 2 "$check_script" "$work/invalid-json"
expect "invalid JSON: invalid entry" '[.invalid[].field, .missing, .standards]' '["stagecrew.json",[],null]'
expect "invalid JSON: problem" '.invalid[0].problem | startswith("not valid JSON: ")' true

mkdir "$work/not-an-object"
echo '["pr_base"]' >"$work/not-an-object/stagecrew.json"
run "not an object" 2 "$check_script" "$work/not-an-object"
expect "not an object: invalid entry" '.invalid' '[{"field":"stagecrew.json","problem":"expected one JSON object"}]'

mkdir "$work/empty"
run "no stagecrew.json" 3 "$check_script" "$work/empty"
[ -z "$out" ] || fail "no stagecrew.json: stdout not empty: $out"
[[ $err == *"no stagecrew.json"* ]] || fail "no stagecrew.json: stderr: $err"

run "usage" 3 "$check_script"

# The same PATH with and without jq: only jq decides between exit 0 and exit 3.
bin=$(bin_dir bin-with-jq bash jq)
run "jq on PATH" 0 env PATH="$bin" "$check_script" "$root"
bin=$(bin_dir bin-without-jq bash)
run "jq missing" 3 env PATH="$bin" "$check_script" "$root"
[ -z "$out" ] || fail "jq missing: stdout not empty: $out"
[[ $err == *"jq not found"* ]] || fail "jq missing: stderr: $err"

[ "$failures" -eq 0 ] && echo "config-check: all passed"
exit $((failures > 0))
