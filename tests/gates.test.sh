#!/usr/bin/env bash
# Usage: tests/gates.test.sh
# Runs the gates in tests/gates, and tests/lint, against fixture repositories built at runtime.
# Every sample a gate must catch is assembled here from parts, so this file passes the gates itself.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
gates=$root/tests/gates
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

fail() { echo "not ok: $*"; failures=$((failures + 1)); }
repeat() { printf "%0.s$1" $(seq "$2"); }
ip() { local IFS=.; echo "$*"; }

# Usage: new_repo <name>; prints the path of a fresh git work tree.
new_repo() { mkdir -p "$work/$1" && git -C "$work/$1" init -q && echo "$work/$1"; }

# Usage: put <repo> <file> <line>...; writes the lines to the file and stages it.
put() {
  local repo=$1 file=$2
  shift 2
  mkdir -p "$(dirname "$repo/$file")"
  printf '%s\n' "$@" >"$repo/$file"
  git -C "$repo" add -- "$file"
}

# Usage: check <name> <want-exit> <command>...; leaves the output in $out.
check() {
  local name=$1 want=$2 rc=0
  shift 2
  out=$("$@" 2>&1) || rc=$?
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; output: $out"
}

# Usage: has_line <name> <line>; the last check's output must contain the line exactly.
has_line() { grep -qxF -- "$2" <<<"$out" || fail "$1: no line '$2' in: $out"; }

token=$(printf 'gh%s_%s' p "$(repeat A 36)")
aws_key=$(printf 'AK%s%s' IA "$(repeat B 16)")

leak_samples=(
  "credential|$token"
  "credential|$aws_key"
  "credential|$(printf -- '-----BEGIN %s PRIVATE KEY-----' RSA)"
  "credential|Authorization: $(printf '%s %s' Bearer "$(repeat c 32)")"
  "private-host|$(ip 10 1 2 3)"
  "private-host|$(ip 172 20 0 1)"
  "private-host|$(ip 192 168 1 1)"
  "private-host|$(ip 100 100 0 1)"
  "private-host|$(printf '%s.%s.%s' box tail0 ts.net)"
  "private-host|$(printf '%s.%s' db internal)"
  "private-host|$(printf '%s.%s' printer local)"
  "private-host|Ask $(printf '%s.%s' printer local). Then print."
  "private-host|$(printf '%s.%s' nas lan)"
  "private-path|$(printf '/%s/alice/notes' home)"
  "private-path|$(printf '/%s/alice/notes' Users)"
  "private-path|$(printf '/%s/notes' root)"
  "email|$(printf '%s@%s' alice example.com)"
  "foreign-reference|$(printf 'see %s%s' Mem Palace)"
)
repo=$(new_repo leaks)
for i in "${!leak_samples[@]}"; do put "$repo" "leak-$i.txt" "first line" "${leak_samples[$i]#*|}"; done
check "leak-scan on leaks" 1 "$gates/leak-scan" "$repo"
for i in "${!leak_samples[@]}"; do
  has_line "leak-scan sample $i" "leak-$i.txt:2: ${leak_samples[$i]%%|*}"
  sample=${leak_samples[$i]#*|}
  if [[ $out == *"$sample"* ]]; then fail "leak-scan sample $i: matched text printed"; fi
done
[ "$(wc -l <<<"$out")" -eq "${#leak_samples[@]}" ] || fail "leak-scan: want ${#leak_samples[@]} findings, got: $out"

repo=$(new_repo foreign)
put "$repo" README.md "$(printf 'see %s%s' Mem Palace)"
check "leak-scan on foreign" 1 "$gates/leak-scan" "$repo"
[ "$out" = "README.md:1: foreign-reference" ] || fail "leak-scan on foreign: want one foreign-reference finding, got: $out"

repo=$(new_repo clean)
put "$repo" README.md \
  "Contact $(printf '%s@%s' 12345+someone users.noreply.github.com) or $(printf '%s@%s' noreply example.com)." \
  "Public addresses such as $(ip 8 8 8 8), $(ip 100 63 0 1) and $(ip 172 32 0 1) pass." \
  "A version like 1.10.0.1.2 and the path /usr/local/bin pass." \
  "We understand the sound of a sinking ship." \
  "Copy .claude/settings.local.json first; self.local_cache and host.local-name pass."
check "leak-scan on clean" 0 "$gates/leak-scan" "$repo"
check "english-only on clean" 0 "$gates/english-only" "$repo"

repo=$(new_repo german)
put "$repo" a.md "plain English" "$(printf 'Gr\303\274\303\237e')"
put "$repo" b.md "this $(printf '%s%s' u nd) that"
put "$repo" c.md "$(printf 'GR\303\226SSE')"
check "english-only on german" 1 "$gates/english-only" "$repo"
has_line "english-only letter" "a.md:2"
has_line "english-only word" "b.md:1"
has_line "english-only upper-case letter" "c.md:1"

repo=$(new_repo history)
put "$repo" scripts/tool "#!/usr/bin/env bash" "echo previously" "echo 'no longer'"
put "$repo" tests/case.test.sh \
  "#!/usr/bin/env bash" \
  "# fixed in round 2" \
  "# previously a loop" \
  "# no longer needed" \
  "# see #42" \
  "# per ADR 7" \
  "  # see docs/adr/0001-x.md" \
  "# what and why only"
check "comment-ratio on history" 1 "$gates/comment-ratio" "$repo"
for line in 2 3 4 5 6 7; do has_line "comment-ratio marker $line" "tests/case.test.sh:$line: history"; done
[ "$(grep -c ': history$' <<<"$out")" -eq 6 ] || fail "comment-ratio: want 6 history findings, got: $out"

# AC: comment-ratio takes its history pattern from scripts/diff-smells beside it: a copy of the gate
# beside a diff-smells that prints another pattern reports that pattern only, and without a
# diff-smells it exits 2.
plugin=$work/plugin
mkdir -p "$plugin/tests/gates" "$plugin/scripts"
cp "$gates/comment-ratio" "$plugin/tests/gates/"
printf '%s\n' '#!/usr/bin/env bash' "echo 'marker-[0-9]+'" >"$plugin/scripts/diff-smells"
chmod +x "$plugin/scripts/diff-smells"
repo=$(new_repo own-marker)
put "$repo" tests/case.test.sh "#!/usr/bin/env bash" "# previously a loop" "# see marker-12"
check "comment-ratio with the marker of diff-smells" 1 "$plugin/tests/gates/comment-ratio" "$repo"
[ "$(grep ': history$' <<<"$out")" = "tests/case.test.sh:3: history" ] || fail "comment-ratio: not the marker of diff-smells: $out"
rm "$plugin/scripts/diff-smells"
check "comment-ratio without diff-smells" 2 "$plugin/tests/gates/comment-ratio" "$repo"
has_line "comment-ratio without diff-smells" "comment-ratio: no history marker from scripts/diff-smells"

repo=$(new_repo ratio-high)
put "$repo" scripts/tool "#!/usr/bin/env bash" "# what it does" "echo a" "" "echo b"
check "comment-ratio over the limit" 1 "$gates/comment-ratio" "$repo"
has_line "comment-ratio per file" "scripts/tool: 25.0% (1/4)"
has_line "comment-ratio exceeded" "total: exceeds 15%"

repo=$(new_repo ratio-ok)
put "$repo" scripts/tool "#!/usr/bin/env bash" "# what it does" $(repeat 'echo\n' 6)
put "$repo" scripts/other "#!/usr/bin/env bash" "echo a" "echo b"
check "comment-ratio within the limit" 0 "$gates/comment-ratio" "$repo"
has_line "comment-ratio shebang excluded" "scripts/other: 0.0% (0/3)"
has_line "comment-ratio total" "total: 9.1% (1/11)"

# AC: comment-ratio --max with a value the fixture exceeds fails; without --max the limit is 15.
check "comment-ratio --max exceeded" 1 "$gates/comment-ratio" "$repo" --max 9
has_line "comment-ratio --max exceeded" "total: exceeds 9%"
check "comment-ratio --max kept" 0 "$gates/comment-ratio" "$repo" --max 10
repo=$work/ratio-high
check "comment-ratio --max at the ratio" 0 "$gates/comment-ratio" "$repo" --max 25
check "comment-ratio default 15" 1 "$gates/comment-ratio" "$repo"
has_line "comment-ratio default 15" "total: exceeds 15%"
for args in "--max" "--max x" "--max 9 extra" "extra --max 9"; do
  read -ra words <<<"$args"
  check "comment-ratio usage: $args" 2 "$gates/comment-ratio" "$repo" "${words[@]}"
done

repo=$(new_repo ratio-hooks)
put "$repo" scripts/tool "#!/usr/bin/env bash" "echo a" "echo b" "echo c"
put "$repo" hooks/hook "#!/usr/bin/env bash" "# what it does" "echo a"
put "$repo" hooks/hooks.json "{" '  "hooks": {}' "}"
check "comment-ratio with hooks" 0 "$gates/comment-ratio" "$repo"
has_line "comment-ratio hook counted" "hooks/hook: 33.3% (1/3)"
has_line "comment-ratio hook total" "total: 14.3% (1/7)"
if grep -q 'hooks.json' <<<"$out"; then fail "comment-ratio: hooks.json counted: $out"; fi
put "$repo" hooks/other "#!/usr/bin/env bash" "# what it does" "echo a"
check "comment-ratio over the limit with hooks" 1 "$gates/comment-ratio" "$repo"
has_line "comment-ratio hooks exceeded" "total: exceeds 15%"

repo=$(new_repo history-hooks)
put "$repo" hooks/hook "#!/usr/bin/env bash" "# previously a loop" "echo a"
check "comment-ratio history in hooks" 1 "$gates/comment-ratio" "$repo"
has_line "comment-ratio hook history" "hooks/hook:2: history"

mkdir "$work/plain"
for gate in leak-scan english-only comment-ratio; do
  check "$gate usage" 2 "$gates/$gate" "$work/clean" extra
  check "$gate on a missing directory" 2 "$gates/$gate" "$work/no-such-dir"
  check "$gate outside a git work tree" 2 env GIT_CEILING_DIRECTORIES="$work" "$gates/$gate" "$work/plain"
  usage_line="usage: $gate [<repo-dir>]"
  [ "$gate" != comment-ratio ] || usage_line+=" [--max <percent>]"
  has_line "$gate outside a git work tree" "$usage_line"
done

# tests/lint on a copy of this tree: clean first, then one red run per gate.
lint_copy() {
  local copy
  copy=$(new_repo "lint-$1")
  git -C "$root" ls-files -z | tar -C "$root" --null -T - -cf - | tar -C "$copy" -xf -
  git -C "$copy" add -A
  echo "$copy"
}
copy=$(lint_copy clean)
check "tests/lint on a clean copy" 0 "$copy/tests/lint"
grep -qE '^lint: [0-9]+\.[0-9]{2} s$' <<<"$out" || fail "tests/lint prints no time: $out"
copy=$(lint_copy leak)
put "$copy" fixture.txt "$token"
check "tests/lint with a leak" 1 "$copy/tests/lint"
has_line "tests/lint leak finding" "fixture.txt:1: credential"
has_line "tests/lint leak gate" "gate failed: leak-scan"
copy=$(lint_copy german)
put "$copy" fixture.md "$(printf 'Gr\303\274\303\237e')"
check "tests/lint with German text" 1 "$copy/tests/lint"
has_line "tests/lint german finding" "fixture.md:1"
has_line "tests/lint german gate" "gate failed: english-only"
copy=$(lint_copy history)
put "$copy" scripts/tool "#!/usr/bin/env bash" "# previously a loop" "echo a"
check "tests/lint with a history comment" 1 "$copy/tests/lint"
has_line "tests/lint history finding" "scripts/tool:2: history"
has_line "tests/lint history gate" "gate failed: comment-ratio"
copy=$(lint_copy hook-syntax)
put "$copy" hooks/broken "#!/usr/bin/env bash" "if then" "echo a"
check "tests/lint with a syntax error in hooks" 1 "$copy/tests/lint"
has_line "tests/lint hook syntax finding" "syntax: hooks/broken"

[ "$failures" -eq 0 ] && echo "gates: all passed"
exit $((failures > 0))
