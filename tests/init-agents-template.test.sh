#!/usr/bin/env bash
# Usage: tests/init-agents-template.test.sh
# Checks the templates of skills/init-agents against the mandatory fields of config-fields.json,
# runs scripts/config-check on the filled stagecrew.json template, and checks the fixed sentences
# of skills/init-agents/SKILL.md.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
skill_dir=$root/skills/init-agents
check=$root/scripts/config-check
config_template=$skill_dir/stagecrew.json.template
agents_template=$skill_dir/AGENTS.md.template
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
export TMPDIR=$work/tmp
mkdir -p "$TMPDIR"
failures=0
headings=('## Purpose' '## Layout' '## Conventions' '## Review rules')
lens_phrases=('history in comments' 'single implementation')

declare -A fixture=(
  [branch_pattern]='feature/<short>-<issue>'
  [default_branch]=main
  [pr_base]=main
  [commit_format]=conventional
  [syntax_check]='make lint'
  [smoke_test]='make test'
  [models.validator]=sonnet
  [models.implementer]=opus
  [models.tester]=sonnet
  [models.critic]=opus
)
# The placeholders of the two rule forms the template shows.
declare -A rule_fixture=([rule]='No secrets in the repository' [check]='make leak-scan' [reason]='judged in review')

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: run <name> <want-exit> <command>...; leaves stdout in $out and stderr in $err.
run() {
  local name=$1 want=$2 rc=0
  shift 2
  "$@" >"$work/stdout" 2>"$work/stderr" || rc=$?
  out=$(<"$work/stdout") err=$(<"$work/stderr")
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out; stderr: $err"
}

mapfile -t mandatory < <(jq -r '.fields[] | select(.mandatory) | .name' "$root/skills/work-issue/config-fields.json")
[ "${#mandatory[@]}" -gt 0 ] || fail "config-fields.json names no mandatory field"

# AC: every mandatory field occurs as {{<name>}} in the stagecrew.json template.
template=$(<"$config_template")
for name in "${mandatory[@]}"; do
  [[ $template == *"{{$name}}"* ]] || fail "placeholder: {{$name}} missing from stagecrew.json.template"
done

# AC: the filled template passes config-check; one mandatory key deleted, it exits 2 naming the key.
filled=$template
for name in "${mandatory[@]}"; do
  [ -n "${fixture[$name]+set}" ] || { fail "fixture: no value for $name"; continue; }
  filled=${filled//"{{$name}}"/"${fixture[$name]}"}
done
for name in "${!rule_fixture[@]}"; do
  [[ $template == *"{{$name}}"* ]] || fail "placeholder: {{$name}} missing from the rules of stagecrew.json.template"
  filled=${filled//"{{$name}}"/"${rule_fixture[$name]}"}
done
[[ $filled != *'{{'* ]] || fail "fill: a placeholder is left: $filled"
mkdir -p "$work/filled"
printf '%s\n' "$filled" >"$work/filled/stagecrew.json"
run filled 0 "$check" "$work/filled"
# AC: the template shows both rule forms, a command and check "none" with its reason.
jq -e '.standards | (.rules | map(keys)) == [["check", "rule"], ["check", "reason", "rule"]] and .rules_unchecked == 1' \
  <<<"$out" >/dev/null || fail "filled: the rules do not show both forms: $out"
for name in "${mandatory[@]}"; do
  mkdir -p "$work/without-$name"
  if ! jq --arg key "$name" 'delpaths([$key | split(".")])' "$work/filled/stagecrew.json" \
    >"$work/without-$name/stagecrew.json" 2>"$work/stderr"; then
    fail "without-$name: filled stagecrew.json is not valid JSON: $(<"$work/stderr")"
    continue
  fi
  run "without-$name" 2 "$check" "$work/without-$name"
  jq -e --arg key "$name" '.missing | index($key) != null' <<<"$out" >/dev/null 2>&1 ||
    fail "without-$name: .missing does not name $name: $out"
done

# AC: the AGENTS.md template has no frontmatter, the four headings in order, and a Review rules
# section without the Critic lens.
[ "$(head -n 1 "$agents_template")" != '---' ] || fail "AGENTS.md.template starts with frontmatter"
mapfile -t found < <(grep '^## ' "$agents_template")
[ "${found[*]}" = "${headings[*]}" ] || fail "AGENTS.md.template headings: ${found[*]}, want ${headings[*]}"
review=$(awk '/^## / { inside = ($0 == "## Review rules"); next } inside' "$agents_template")
[ "$(grep -c . <<<"$review")" -eq 1 ] || fail "Review rules: want one instruction line, got: $review"
for phrase in "${lens_phrases[@]}"; do
  ! grep -qiF -- "$phrase" <<<"$review" || fail "Review rules repeats the Critic lens: $phrase"
done

# AC: the fixed sentences of SKILL.md, line breaks folded to spaces: the test layers, a check per
# rule, max_comment_percent with 15, then the machine's rules file, the code size rule, the one run
# of each new check, appending to an existing stagecrew.json, and the two interface rules.
flat=$(tr '\n' ' ' <"$skill_dir/SKILL.md" | tr -s ' ')
for sentence in \
  'Ask one question about the test layers.' \
  'Propose a concrete integration command for the detected stack, with a one-line reason.' \
  'The user may accept, edit or decline; a decline writes no integration layer.' \
  'Run `scripts/config-check <repo-path>`; on exit 2, list every missing and invalid field and do not finish.' \
  'Without `.github/workflows/`, the Closer merges without CI evidence.' \
  'For each rule the user names, ask for the command that checks it, and suggest one from what step 1 found: the linter, the analyzer settings, a test.' \
  'Without one, record `"check": "none"` and ask for the reason no tool can check it' \
  'For a compiled language, propose the build with its analyzers as its own test layer, or, in step 5, as the check behind the rules it enforces.' \
  'In every repository, also propose `max_comment_percent` with 15 as the suggested default' \
  '`/etc/stagecrew/rules.json` is an optional file of the machine with the owner'"'"'s own rules: a JSON list of entries in the form of `rules`.' \
  'When it exists, propose each entry with its check; the user confirms, changes or drops it.' \
  'When it is not such a list, say so and go on without it.' \
  'When it does not exist, go on without it. Never write the file.' \
  'In every repository, also propose a rule on code size, next to the one on comments.' \
  'no function longer than 60 lines or with more than 15 branches' \
  'at most 3 % duplicated lines' \
  'no unused import' \
  'and old code may not get worse.' \
  'Leave it out when a rule of the machine'"'"'s file covers code size.' \
  'Name no tool and no command as the one to use; stagecrew installs nothing.' \
  'write no check script and change no linter configuration' \
  'Run the check of each new rule of steps 5 and 6 once in the checkout and say what came out' \
  'When a rule'"'"'s command does not exist in the checkout yet, do not run it and say: `The check <command> does not exist yet; write it before the first loop that should report this rule.`' \
  'When a check fails, tell the user: `The Tester reports this rule only after the check passes on <pr_base>.`' \
  'Then offer three ways: a check that compares with the base, a limit at today'"'"'s value, or keeping the rule as it is. The user decides' \
  'Either way, the questions of steps 3 and 6 are not asked. The question about rules of step 5 is asked' \
  'On an existing `stagecrew.json`, first show the rules the file has, and propose only what they do not cover.' \
  'For an existing file, show the additions before writing: the confirmed rules, appended after the rules the file has' \
  'Every other value stays as it is, and existing rules are neither changed nor removed.' \
  'When the user confirms nothing, the question about rules writes nothing; adding `test_layers` by step 2 is unaffected.' \
  'When this step records a user interface, or an existing `stagecrew.json` has `visual`, also propose two rules, worded with the repository'"'"'s own paths and stack' \
  'Styling: one file holds the design tokens (colours, radii, spacing, type), and no other file sets a literal value for them.' \
  'Components: one catalogue file lists every shared component with its purpose and variants; a new shared component comes with its entry, and the UI library is imported only inside the components folder.' \
  'a rule of a linter the repository already runs, else a short script in the repository, or `"check": "none"` with its reason.' \
  'An existing `stagecrew.json` without `visual` gets neither rule.' \
  'Whether two components duplicate each other stays with the Critic.'; do
  [[ $flat == *"$sentence"* ]] || fail "init-agents SKILL.md lacks: $sentence"
done

[ "$failures" -eq 0 ] && echo "init-agents-template: all passed"
exit $((failures > 0))
