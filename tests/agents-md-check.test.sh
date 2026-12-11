#!/usr/bin/env bash
# Usage: tests/agents-md-check.test.sh
# Runs scripts/agents-md-check on this repository and on AGENTS.md fixtures built at runtime.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
check_script=$root/scripts/agents-md-check
yaml_parser=ruby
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

# Usage: fixture <name> <line>...; writes the lines as <name>/AGENTS.md and prints the directory.
fixture() {
  local dir=$work/$1
  shift
  mkdir -p "$dir"
  printf '%s\n' "$@" >"$dir/AGENTS.md"
  echo "$dir"
}

# Usage: edited <line> <replacement>...; prints the complete fixture with each <line> replaced,
# dropped when its replacement is empty.
edited() {
  local line i
  for line in "${complete[@]}"; do
    for ((i = 1; i < $#; i += 2)); do
      if [ "$line" = "${!i}" ]; then
        i=$((i + 1))
        line=${!i}
        break
      fi
    done
    [ -z "$line" ] || printf '%s\n' "$line"
  done
}

# Usage: bin_dir <name> <tool>...; prints a directory holding links to the named tools only.
bin_dir() {
  local dir=$work/$1 tool
  shift
  mkdir -p "$dir"
  for tool in "$@"; do ln -s "$(command -v "$tool")" "$dir/$tool"; done
  echo "$dir"
}

complete=(
  "---"
  "work-issue:"
  "  branch_pattern: \"feature/<short>-<issue>\""
  "  default_branch: main"
  "  pr_base: main"
  "  commit_format: conventional"
  "  syntax_check: \"make lint\""
  "  smoke_test: \"\""
  "  commit_identity:"
  "    name: \"Example Author\""
  "    email: \"12345+example@users.noreply.github.com\""
  "  models:"
  "    validator: haiku"
  "    implementer: opus"
  "    tester: sonnet"
  "    critic: fable"
  "  efforts:"
  "    critic: max"
  "  deploy_command: \"make deploy\""
  "---"
  "# Example"
)

run "this repository" 0 "$check_script" "$root"
expect "this repository: stages" .stages \
  '{"validator":{"model":"sonnet","effort":"medium"},"implementer":{"model":"opus","effort":"high"},"tester":{"model":"sonnet","effort":"medium"},"critic":{"model":"opus","effort":"high"}}'
expect "this repository: nothing missing" '[.missing, .invalid]' '[[],[]]'
expect "this repository: key outside the schema not resolved" '.standards | has("test_globs")' false

dir=$(fixture complete "${complete[@]}")
run "complete" 0 "$check_script" "$dir"
expect "complete: stages" .stages \
  '{"validator":{"model":"haiku","effort":null},"implementer":{"model":"opus","effort":null},"tester":{"model":"sonnet","effort":null},"critic":{"model":"fable","effort":"max"}}'
expect "complete: empty mandatory string is set" .standards.smoke_test '""'
expect "complete: set optional field" .standards.deploy_command '"make deploy"'
expect "complete: defaults" '.standards | [.linter, .docs_command, .hard_gates, .default_oos, .ac_templates, .revise_cap, .wallclock_min]' \
  '["","",[],[],[],3,240]'
expect "complete: identity" .standards.commit_identity '{"name":"Example Author","email":"12345+example@users.noreply.github.com"}'

mapfile -t lines < <(edited "  pr_base: main" "" "    tester: sonnet" "")
dir=$(fixture two-missing "${lines[@]}")
run "two mandatory fields missing" 2 "$check_script" "$dir"
expect "two missing: both named" .missing '["pr_base","models.tester"]'
expect "two missing: no standards" '[.standards, .stages, .invalid]' '[null,null,[]]'

mapfile -t lines < <(edited "    critic: fable" "    critic: gpt" "    critic: max" "    critic: extreme" \
  "  deploy_command: \"make deploy\"" $'  revise_cap: 0\n  hard_gates: "one gate"')
dir=$(fixture invalid "${lines[@]}")
run "invalid values" 2 "$check_script" "$dir"
expect "invalid: every field named" '.invalid | map(.field)' '["models.critic","hard_gates","efforts.critic","revise_cap"]'
expect "invalid: expected vocabulary" '.invalid[0].problem' '"expected one of opus, sonnet, haiku, fable"'
expect "invalid: nothing missing" .missing '[]'

dir=$(fixture yaml-error "---" "work-issue:" "  pr_base: [unclosed" "---")
run "YAML syntax error" 2 "$check_script" "$dir"
expect "YAML syntax error: frontmatter named" '[.invalid[].field, .missing]' '["frontmatter",[]]'

dir=$(fixture no-fences "work-issue:" "  pr_base: dev")
run "no frontmatter" 2 "$check_script" "$dir"
expect "no frontmatter: named" '.invalid[0].problem' '"not parseable: no frontmatter between --- fences"'

mkdir "$work/empty"
run "no AGENTS.md" 3 "$check_script" "$work/empty"
[ -z "$out" ] || fail "no AGENTS.md: stdout not empty: $out"
[[ $err == *"no AGENTS.md"* ]] || fail "no AGENTS.md: stderr: $err"

run "usage" 3 "$check_script"

# The same PATH with and without the parser: only the parser decides between exit 0 and exit 3.
bin=$(bin_dir bin-with-parser bash jq "$yaml_parser")
run "parser on PATH" 0 env PATH="$bin" "$check_script" "$root"
bin=$(bin_dir bin-without-parser bash jq)
run "parser missing" 3 env PATH="$bin" "$check_script" "$root"
[ -z "$out" ] || fail "parser missing: stdout not empty: $out"
[[ $err == *"YAML parser not found: $yaml_parser"* ]] || fail "parser missing: stderr: $err"

[ "$failures" -eq 0 ] && echo "agents-md-check: all passed"
exit $((failures > 0))
