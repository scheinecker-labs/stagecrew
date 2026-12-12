#!/usr/bin/env bash
# Usage: tests/release-notes-check.test.sh
# Runs scripts/release-notes-check on practice and notes files built at runtime and on the template
# of skills/release-notes; checks the fixed sentence of skills/release-notes/SKILL.md.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
check=$root/scripts/release-notes-check
template=$root/skills/release-notes/HOWTO.md.template
skill=$root/skills/release-notes/SKILL.md
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
export TMPDIR=$work/tmp
mkdir -p "$TMPDIR"
failures=0
unavailable_prefix='release-notes-check: unavailable: '
usage_prefix="${unavailable_prefix}usage: "
howto=$work/HOWTO.md
template_term=hotfix

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: run <name> <want-exit> <arg>...; runs the check, leaves stdout in $out and stderr in $err.
run() {
  local name=$1 want=$2 rc=0
  shift 2
  "$check" "$@" >"$work/stdout" 2>"$work/stderr" || rc=$?
  out=$(<"$work/stdout") err=$(<"$work/stderr")
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out; stderr: $err"
}

# Usage: expect_out <name> <line>...; the last stdout is exactly these lines and stderr is empty.
expect_out() {
  local name=$1 want
  shift
  want=$(printf '%s\n' "$@")
  [ "$out" = "$want" ] || fail "$name: stdout is '$out', want '$want'"
  [ -z "$err" ] || fail "$name: stderr $err"
}

# Usage: silent <name>; the last run printed nothing at all.
silent() { [ -z "$out$err" ] || fail "$1: printed stdout '$out' stderr '$err'"; }

# Usage: one_line <name>; the last run printed nothing on stdout and one unavailable line on stderr.
one_line() {
  [ -z "$out" ] || fail "$1: stdout $out"
  [ "$(wc -l <"$work/stderr")" -eq 1 ] && [[ $err == "$unavailable_prefix"* ]] ||
    fail "$1: stderr is not one unavailable line: $err"
}

# Usage: notes <name> <line>...; writes the lines to a notes file and prints its path.
notes() {
  local file=$work/$1.md
  shift
  printf '%s\n' "$@" >"$file"
  echo "$file"
}

cat >"$howto" <<'EOF'
# Practice

Prose for the writer, with - dashes and wip in it.

## Deny list

- wip
- e-mail
- C++
- pull request

## Required sections

- New
- Fixes
EOF

clean=$(notes clean '# Release 1.0' '' '## New' '' 'Exports wipe old data. Email works.' '' '## Fixes' '' '- None.')
run clean 0 "$clean" --howto "$howto"
silent clean

deny3=$(notes deny3 '# Release 1.0' '' 'Still WIP here.' '## New' '## Fixes')
run deny-line-3 1 "$deny3" --howto "$howto"
expect_out deny-line-3 "$deny3:3: deny: wip"

words=$(notes words '## New' 'wiping, swip, wip_x, C++17 and e-mails' 'Send an E-Mail' 'Ask C++.' 'one pull  request' 'a Pull Request' '## Fixes')
run whole-words 1 "$words" --howto "$howto"
expect_out whole-words "$words:3: deny: e-mail" "$words:4: deny: C++" "$words:6: deny: pull request"

missing=$(notes missing '# Release 1.0' '## New' 'Nothing else.')
run missing-section 1 "$missing" --howto "$howto"
expect_out missing-section "$missing: missing-section: Fixes"

order=$(notes order '## Fixes wip' '## Fixes' '## New  ' '## Fixes')
run section-order 1 "$order" --howto "$howto"
expect_out section-order "$order:1: deny: wip" "$order:2: section-order: Fixes"

both=$(notes both '## Fixes' 'Use C++ or e-mail, wip.' '### New')
run output-order 1 "$both" --howto "$howto"
expect_out output-order "$both:2: deny: wip" "$both:2: deny: e-mail" "$both:2: deny: C++" \
  "$both: missing-section: New"

printf '%s\n' '## Deny list' '- absent term' >"$work/deny-only.md"
run no-required-sections 0 "$order" --howto "$work/deny-only.md"
silent no-required-sections

printf '%s\n' '# Practice' '## Deny list' '- wip' '### Process words' '- merge' >"$work/sub-howto.md"
sub=$(notes sub '## New' 'We merge it.')
run deny-sub-heading 1 "$sub" --howto "$work/sub-howto.md"
expect_out deny-sub-heading "$sub:2: deny: merge"

printf '%s\n' '## Deny list' '- ' '- wip' >"$work/empty-item-howto.md"
run empty-deny-item 0 "$clean" --howto "$work/empty-item-howto.md"
silent empty-deny-item

printf '%s\n' '## Deny list' '- wip' '## Required sections' '- One' '- Two' '- Three' >"$work/three-howto.md"
once=$(notes once '## Three' '## One' '## Two')
run section-order-once 1 "$once" --howto "$work/three-howto.md"
expect_out section-order-once "$once:1: section-order: Three"

mkdir -p "$work/repo/docs/release-notes"
cp -f "$howto" "$work/repo/docs/release-notes/HOWTO.md"
cd "$work/repo"
run default-practice-file 1 "$deny3"
cd "$root"
expect_out default-practice-file "$deny3:3: deny: wip"

run practice-missing 3 "$clean" --howto "$work/absent.md"
one_line practice-missing
printf '%s\n' '## Required sections' '- New' '### Deny list' '- wip' >"$work/no-deny.md"
run practice-without-deny-list 3 "$clean" --howto "$work/no-deny.md"
one_line practice-without-deny-list
printf '%s\n' '## Deny list' 'No terms yet.' '- ' '-   ' '### Process words' '## Required sections' '- New' \
  >"$work/empty-deny.md"
run empty-deny-list 3 "$clean" --howto "$work/empty-deny.md"
one_line empty-deny-list
[[ $err == *"$work/empty-deny.md" ]] || fail "empty-deny-list: stderr does not name the practice file: $err"
run notes-unreadable 3 "$work/absent-notes.md" --howto "$howto"
one_line notes-unreadable
for args in '' "--howto" "$clean --howto" "$clean $clean" "$clean --since x"; do
  run "usage '$args'" 3 --howto "$howto" $args
  one_line "usage '$args'"
  [[ $err == "$usage_prefix"* ]] || fail "usage '$args': stderr does not name the usage: $err"
done

grep -qx -- "- $template_term" "$template" || fail "template deny list lacks $template_term"
clean_t=$(notes template-clean '# Release 2.0' "## What's new" 'Reports open faster.' \
  '## Improvements' 'Search finds partial names.' '## Fixes' 'Dates show in the right zone.')
run template-clean 0 "$clean_t" --howto "$template"
silent template-clean
echo "Shipped as a ${template_term^^}." >>"$clean_t"
run template-deny-term 1 "$clean_t" --howto "$template"
expect_out template-deny-term "$clean_t:8: deny: $template_term"
forms=$(notes template-forms 'We refactored exports, merged two pull requests and shipped hotfixes from staging branches.')
run template-inflections 1 "$forms" --howto "$template"
inflected=()
for term in refactored 'pull requests' merged branches hotfixes staging; do inflected+=("$forms:1: deny: $term"); done
expect_out template-inflections "${inflected[@]}" "$forms: missing-section: What's new" \
  "$forms: missing-section: Improvements" "$forms: missing-section: Fixes"

flat=$(tr '\n' ' ' <"$skill" | tr -s ' ')
sentence='Copy `skills/release-notes/HOWTO.md.template` to `docs/release-notes/HOWTO.md` and adapt its deny list.'
[[ $flat == *"$sentence"* ]] || fail "release-notes SKILL.md lacks: $sentence"

[ "$failures" -eq 0 ] && echo "release-notes-check: all passed"
exit $((failures > 0))
