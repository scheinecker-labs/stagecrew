#!/usr/bin/env bash
# Usage: tests/diff-smells.test.sh
# Runs scripts/diff-smells on fixture repositories, each with a base and a head commit.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
smells=$root/scripts/diff-smells
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
export TMPDIR=$work/tmp
mkdir -p "$TMPDIR"
export GIT_AUTHOR_NAME=Test GIT_COMMITTER_NAME=Test GIT_AUTHOR_EMAIL=1+test@users.noreply.github.com GIT_COMMITTER_EMAIL=1+test@users.noreply.github.com
failures=0
history='"history"'
repeated='"repeated-literal"'
suppression='"suppression"'
length='"file-length"'
rename='"rename"'
unavailable_prefix='diff-smells: unavailable: '
history_at="[.findings[] | select(.kind == $history) | \"\(.file):\(.line)\"]"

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

# Usage: fixture <name>; a new repository in $repo whose first commit, the base, is empty.
fixture() {
  repo=$work/$1
  git init --quiet "$repo"
  git -C "$repo" commit --quiet --allow-empty -m base
}

# Usage: put <file> <line>...; writes the lines as <file> in $repo.
put() {
  local file=$1
  shift
  printf '%s\n' "$@" >"$repo/$file"
}

# Usage: commit <message>; commits everything in $repo.
commit() {
  git -C "$repo" add -A
  git -C "$repo" commit --quiet -m "$1"
}

# Usage: smells <name>; commits $repo as the head and runs diff-smells on HEAD~ against HEAD.
smells() {
  commit head
  run "$1" 0 "$smells" "$repo" HEAD~ HEAD
}

# Usage: one_line <name>; the last run printed nothing on stdout and one unavailable line on stderr.
one_line() {
  [ -z "$out" ] || fail "$1: stdout $out"
  [ "$(wc -l <"$work/stderr")" -eq 1 ] && [[ $err == "$unavailable_prefix"* ]] ||
    fail "$1: stderr is not one unavailable line: $err"
}

fixture history
put fix.sh 'x=2' '# fixed in round 2'
put see.js 'let y = 2;' '// see #12'
smells history
expect history "$history_at" '["fix.sh:2","see.js:2"]'

fixture markers
put marks.py 'x = 2' '# PREVIOUSLY this did X' '# no longer needed' '# per ADR-13' '# per ADR 14' \
  '# per docs/adr/0013-x.md' '# Round 3 cleanup' 'y = "see #12, previously"'
put marks.js 'let previously = 2;'
smells markers
expect markers "$history_at" '["marks.py:2","marks.py:3","marks.py:4","marks.py:5","marks.py:6","marks.py:7"]'

fixture context
put ctx.sh '# fixed in round 2' 'x=2'
commit context
put ctx.sh '# fixed in round 2' 'x=2' 'y=3'
smells context
expect context '.findings' '[]'
expect context '.ratio.files' '{"ctx.sh":0}'

fixture modified
put mod.sh 'a=x' 'b=y' 'c=z' 'd=w'
commit modified
put mod.sh 'a=x' 'b=y' '# round 4' 'c=z' 'd=w' 'e=v' '# no longer used'
smells modified
expect modified "$history_at" '["mod.sh:3","mod.sh:7"]'

fixture literals
put lit.sh 'a="three"' 'b="three"' 'n=7' 'z=0' 'z=0' 'z=0' 'o=1' 'o=1' 'o=1' 'echo "$v" "${v}" "$1"' 'echo "$v" "${v}" "$1"' 'echo "$v" "${v}" "$1"'
put lit.py 'c = "three"' 'd = "twice"' 'e = "twice"' 'n = 7' 'm = 7'
smells literals
expect literals "[.findings[] | select(.kind == $repeated) | [.file, .line, .detail]]" \
  '[["lit.py",1,"\"three\" at lit.py:1, lit.sh:1, lit.sh:2"],["lit.py",4,"7 at lit.py:4, lit.py:5, lit.sh:3"]]'

fixture empty-strings
put empty.sh 'a=""' 'b=""' 'c=""' "d=''" "e=''" "f=''" 'g=" "' 'h=" "' 'i=" "'
put empty.js 'let a = "";' "let b = '';" 'let c = "";' 'let x = "x";' 'let y = "x";' 'let z = "x";'
put empty.ts 'let p = ``;' 'let q = ``;' 'let r = ``;'
smells empty-strings
expect empty-strings "[.findings[] | select(.kind == $repeated) | .detail]" \
  '["\"x\" at empty.js:4, empty.js:5, empty.js:6","\" \" at empty.sh:7, empty.sh:8, empty.sh:9","\"\" at empty.ts:1, empty.ts:2, empty.ts:3"]'

fixture ratio
put ratio.sh '# one' 'a=x' '' '# two' 'b=y' 'c=z' '  # three' '' 'd=w' 'e=v' '# four' 'f=u'
smells ratio
expect ratio '.ratio' '{"total":0.4,"files":{"ratio.sh":0.4}}'

fixture unsupported
put notes.txt '# fixed in round 2' 'v="same"' 'v="same"' 'v="same"'
put Makefile '# see #12'
smells unsupported
expect unsupported '.' '{"findings":[],"ratio":{"total":0,"files":{}},"skipped":["Makefile","notes.txt"]}'

fixture languages
put lang.sh 'echo "# sh string"' 'x=${#y} # see #7' '# sh comment'
put lang.py 'print("# py string")' 'x = 2  # see #7' '# py comment'
put lang.js 'log("// js string");' 'let x = 2; // see #7' '/* js comment */'
put lang.ts 'const s: string = "/* ts string */";' 'let x = 2; /* see #7 */' '// ts comment'
put lang.go 's := `// go string`' 'x := 2 // see #7' '/* go' '   comment */'
smells languages
expect languages "$history_at" '["lang.go:2","lang.js:2","lang.py:2","lang.sh:2","lang.ts:2"]'
expect languages '.ratio.files' '{"lang.go":0.5,"lang.js":0.33,"lang.py":0.33,"lang.sh":0.33,"lang.ts":0.33}'
expect languages '.skipped' '[]'

# AC: each suppression directive without a reason is reported, in a file outside syntax_by_extension.
fixture suppressions
put bare.txt '#pragma warning disable CS1591' 'code' \
  '[SuppressMessage("Microsoft.Design", "CA1031:Do not catch general exception types")]' 'code' \
  '// eslint-disable-next-line no-console' 'code' \
  '// @ts-ignore' 'code' \
  '// @ts-expect-error' 'code' \
  'x = 1  # noqa: E501' 'code' \
  'x = 1  # type: ignore[attr-defined]' 'code' \
  '# pylint: disable=invalid-name' 'code' \
  '# shellcheck disable=SC2086' 'code' \
  '_ = f() //nolint:errcheck' 'code' \
  '#[allow(dead_code)]' 'code' \
  'x = 1  # noqa: E501 too long' 'code' \
  '_ = f() //nolint:errcheck // fine here' 'code' \
  '[SuppressMessage("Style", "IDE0060", Justification = "")]'
smells suppressions
expect suppressions "[.findings[] | select(.kind == $suppression) | [.line, .detail]]" \
  '[[1,"#pragma warning disable"],[3,"SuppressMessage("],[5,"eslint-disable"],[7,"@ts-ignore"],[9,"@ts-expect-error"],[11,"# noqa"],[13,"# type: ignore"],[15,"pylint: disable"],[17,"shellcheck disable"],[19,"//nolint"],[21,"#[allow("],[23,"# noqa"],[25,"//nolint"],[27,"SuppressMessage("]]'
expect suppressions '.skipped' '["bare.txt"]'

# AC: a reason on the line, whatever separates it, in a comment line above, or in a Justification.
fixture reasons
put kept.txt 'code' '# kept for the plugin API' 'code'
commit reasons
put kept.txt 'code' '# kept for the plugin API' '#[allow(dead_code)]' 'code'
put reasons.txt 'x = 1  # noqa: E501 long line from template' 'code' \
  '// eslint-disable-next-line no-console -- logs are needed here' 'code' \
  '#pragma warning disable CS1591, public API documented elsewhere' 'code' \
  'x = 1  # type: ignore  # third-party stubs missing' 'code' \
  '_ = f() //nolint:errcheck // close never fails here' 'code' \
  '// @ts-expect-error: third-party typings lag' 'code' \
  '# the generated parser is untyped' 'x = parse()  # type: ignore' 'code' \
  '  // the handler signature is fixed' '  // eslint-disable-next-line no-unused-vars' 'code' \
  '[SuppressMessage("Style", "IDE0060", Justification = "Interface contract needs it")]'
smells reasons
expect reasons '.findings' '[]'

# AC: max_file_lines reports a file growing past the limit with both counts; a file added counts 0 at
# the base, a renamed file is counted under its old path, a file over the limit that does not grow is
# not reported.
limit=3
fixture limits
jq --argjson limit "$limit" '.max_file_lines = $limit' "$root/stagecrew.json" >"$repo/stagecrew.json"
put grow.txt 'a' 'b'
put over.txt 'a' 'b' 'c' 'd' 'e'
put old.txt 'a' 'b' 'c' 'd' 'e'
commit limits
put grow.txt 'a' 'b' 'c' 'd' 'e'
put over.txt 'a' 'b' 'x' 'd' 'e'
git -C "$repo" mv old.txt moved.txt
put added.txt 'a' 'b' 'c' 'd'
smells limits
expect limits "[.findings[] | select(.kind == $length) | [.file, .line, .detail]]" \
  "[[\"added.txt\",null,\"4 lines at head, 0 at base, limit $limit\"],[\"grow.txt\",null,\"5 lines at head, 2 at base, limit $limit\"]]"

# AC: a file the diff adds counts 0 at the base, even where the base has added it too.
fixture added-twice
git -C "$repo" branch fork
put twice.txt 'a' 'b' 'c' 'd' 'e'
commit target
target=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" checkout --quiet fork
put twice.txt 'a' 'b' 'c' 'd' 'e'
commit fork
jq --argjson limit "$limit" '.max_file_lines = $limit' "$root/stagecrew.json" >"$repo/stagecrew.json"
run added-twice 0 "$smells" "$repo" "$target" HEAD
expect added-twice "[.findings[] | select(.kind == $length) | .detail]" "[\"5 lines at head, 0 at base, limit $limit\"]"

# AC: without max_file_lines, no file-length finding.
fixture no-limit
jq 'del(.max_file_lines, .max_comment_percent)' "$root/stagecrew.json" >"$repo/stagecrew.json"
commit no-limit
put grow.txt 'a' 'b' 'c' 'd' 'e'
smells no-limit
expect no-limit '.findings' '[]'

# An invalid max_file_lines leaves the report unavailable.
fixture bad-limit
jq '.max_file_lines = 0' "$root/stagecrew.json" >"$repo/stagecrew.json"
commit bad-limit
run "invalid max_file_lines" 3 "$smells" "$repo" HEAD~ HEAD
one_line "invalid max_file_lines"

# AC: max_comment_percent reports, per changed file, a whole-file comment ratio over the limit that
# rose since the base: a file that rose, a file over the limit that did not rise, a file under the
# limit, a new file over the limit; a renamed file compares with its old path.
percent=20
fixture comment-ratio
jq --argjson p "$percent" '.max_comment_percent = $p' "$root/stagecrew.json" >"$repo/stagecrew.json"
put rose.sh '#!/usr/bin/env bash' '# one' 'a=1' 'b=2' 'c=3' 'd=4' 'e=5' 'f=6' 'g=7' 'h=8'
put steady.sh '# one' '# two' 'a=1' 'b=2'
put under.py '# one' 'a = 1' 'b = 2' 'c = 3' 'd = 4' 'e = 5' 'f = 6' 'g = 7' 'h = 8' 'i = 9'
put before.js '// one' '// two' 'let a = 1;'
commit comment-ratio
put rose.sh '#!/usr/bin/env bash' '# one' '# two' '# three' 'a=1' 'b=2' 'c=3' 'd=4' 'e=5' 'f=6' 'g=7' 'h=8'
put steady.sh '# one' '# two' 'a=1' 'b=2' '' 'c=3' '# three' 'd=4'
put under.py '# one' '' '# two' 'a = 1' 'b = 2' 'c = 3' 'd = 4' 'e = 5' 'f = 6' 'g = 7' 'h = 8' 'i = 9'
put added.ts '// one' 'let a = 1;'
put notes.txt '# one' '# two'
git -C "$repo" mv before.js after.js
smells comment-ratio
expect comment-ratio "[.findings[] | select(.kind == \"comment-ratio\") | [.file, .line, .detail]]" \
  "[[\"added.ts\",null,\"50.0 % at head, 0.0 % at base, limit $percent %\"],[\"rose.sh\",null,\"25.0 % at head, 10.0 % at base, limit $percent %\"]]"

# AC: a file without an extension takes its syntax from a bash, sh, python3 (through env -S) or node
# shebang, each with a history and a comment-ratio finding; one without a shebang and one with a ruby
# shebang are skipped; tool.sh with a Python shebang keeps the syntax sh, where a hash after a
# letter starts no comment.
# The base ratio reads the shebang at the base: kept compares with its base ratio, became with 0.
# A file renamed to a name without an extension keeps the syntax of its old extension at the base:
# tool.py and deploy.sh lower their ratio as tool and deploy and give no comment-ratio finding.
fixture shebangs
jq --argjson p "$percent" '.max_comment_percent = $p' "$root/stagecrew.json" >"$repo/stagecrew.json"
put kept '#!/bin/sh' '# one' 'a=1' 'b=2'
put became 'a=1' '# one' 'b=2' 'c=3'
put tool.py '# one' '# two' 'a = 1' 'b = 2'
put deploy.sh '# one' 'a=1'
commit shebangs
git -C "$repo" mv tool.py tool
git -C "$repo" mv deploy.sh deploy
put tool '#!/usr/bin/env python3' '# one' '# two' 'a = 1' 'b = 2'
put deploy '#!/bin/sh' '# one' 'a=1'
mkdir "$repo/bin"
put bin/run-bash '#!/usr/bin/env bash' '# see #7' 'a=1'
put run-sh '#!/bin/sh' '# see #7' 'a=1'
put run-py '#!/usr/bin/env -S python3 -u' '# see #7' 'a = 1'
put run-node '#!/usr/bin/env node' '// see #7' 'let a = 1;'
put plain '# see #7' 'a=1'
put run-ruby '#!/usr/bin/env ruby' '# see #7' 'a = 1'
put tool.sh '#!/usr/bin/env python3' 'echo a#7' '# one'
put kept '#!/bin/sh' '# one' '# two' 'a=1' 'b=2'
put became '#!/bin/sh' '# one' 'a=1' 'b=2'
smells shebangs
expect shebangs "$history_at" '["bin/run-bash:2","run-node:2","run-py:2","run-sh:2"]'
expect shebangs "[.findings[] | select(.kind == \"comment-ratio\") | [.file, .detail]]" \
  "[[\"became\",\"25.0 % at head, 0.0 % at base, limit $percent %\"],[\"bin/run-bash\",\"33.3 % at head, 0.0 % at base, limit $percent %\"],[\"kept\",\"40.0 % at head, 25.0 % at base, limit $percent %\"],[\"run-node\",\"33.3 % at head, 0.0 % at base, limit $percent %\"],[\"run-py\",\"33.3 % at head, 0.0 % at base, limit $percent %\"],[\"run-sh\",\"33.3 % at head, 0.0 % at base, limit $percent %\"],[\"tool.sh\",\"33.3 % at head, 0.0 % at base, limit $percent %\"]]"
expect shebangs '.ratio.files | keys' '["became","bin/run-bash","deploy","kept","run-node","run-py","run-sh","tool","tool.sh"]'
expect shebangs "[.findings[] | select(.kind == $rename) | .detail]" '["deploy.sh -> deploy","tool.py -> tool"]'
expect shebangs '.skipped' '["plain","run-ruby"]'

# Shebang records that together exceed the 128 KiB one environment string may hold still reach the
# scan: 48 scripts under a path of about 3,000 bytes each.
fixture many-shebangs
deep=$(printf 'd%.0s' {1..240})
deep=$deep/$deep/$deep/$deep/$deep/$deep/$deep/$deep/$deep/$deep/$deep/$deep
mkdir -p "$repo/$deep"
for n in {1..48}; do put "$deep/run-$n" '#!/bin/sh' 'a=1'; done
smells many-shebangs
expect many-shebangs '[(.ratio.files | length), .skipped]' '[48,[]]'

# A limit written with a fractional zero, as 15.0, is the integer limit.
fixture decimal-limit
jq '.max_comment_percent = 15.0 | .max_file_lines = 2.0' "$root/stagecrew.json" >"$repo/stagecrew.json"
put added.sh '# one' '# two' 'a=1'
smells decimal-limit
expect decimal-limit '[.findings[] | select(.file == "added.sh") | [.kind, .detail]]' \
  '[["comment-ratio","66.7 % at head, 0.0 % at base, limit 15 %"],["file-length","3 lines at head, 0 at base, limit 2"]]'
[ -z "$err" ] || fail "decimal-limit: stderr: $err"

# AC: without max_comment_percent, no comment-ratio finding.
fixture no-comment-limit
jq 'del(.max_file_lines, .max_comment_percent)' "$root/stagecrew.json" >"$repo/stagecrew.json"
put added.sh '# one' '# two' 'a=1'
smells no-comment-limit
expect no-comment-limit '[.findings[] | select(.kind == "comment-ratio")]' '[]'

# Usage: stricter <name> <base-filter> <branch-filter>; the base commits this repository's
# stagecrew.json edited by <base-filter>; the head edits it by <branch-filter> and adds added.sh, one
# comment in two lines, and long.txt, four lines; uncommitted.
stricter() {
  fixture "$1"
  jq "$2" "$root/stagecrew.json" >"$repo/stagecrew.json"
  commit base-config
  jq "$3" "$root/stagecrew.json" >"$repo/stagecrew.json"
  put added.sh '# one' 'a=1'
  put long.txt a b c d
}

# Usage: percent_filter <percent>; a jq filter setting max_comment_percent to <percent>, or removing
# the field when <percent> is empty.
percent_filter() {
  if [ -n "$1" ]; then echo ".max_comment_percent = $1"; else echo 'del(.max_comment_percent)'; fi
}

# Usage: ratio_limit <name> <base-percent> <branch-percent> <limit>; on the stricter fixture with those
# max_comment_percent values, empty for none, one comment-ratio finding for added.sh, at <limit>.
ratio_limit() {
  stricter "$1" "$(percent_filter "$2")" "$(percent_filter "$3")"
  smells "$1"
  expect "$1" '[.findings[] | select(.kind == "comment-ratio") | .detail]' \
    "[\"50.0 % at head, 0.0 % at base, limit $4 %\"]"
}

# AC: the stricter max_comment_percent of base and branch applies, per field the lower value set:
# base 15 and branch without the field, base 15 and branch 30, base without the field and branch 15
# (limit 15), base 20 and branch 10 (limit 10).
strict=15 lower=10
ratio_limit base-only "$strict" '' "$strict"
ratio_limit branch-higher "$strict" 30 "$strict"
ratio_limit branch-only '' "$strict" "$strict"
ratio_limit branch-lower 20 "$lower" "$lower"

# AC: the base's max_file_lines applies where the branch sets none.
stricter lines-base-only '.max_file_lines = 3' 'del(.max_file_lines)'
smells "base 3 lines, branch without max_file_lines"
expect "base 3 lines, branch without max_file_lines" "[.findings[] | select(.kind == $length) | .detail]" \
  '["4 lines at head, 0 at base, limit 3"]'

# AC: an invalid configuration at the base leaves the report unavailable, naming the base.
stricter bad-base '.max_file_lines = 0' .
commit head
run "invalid base configuration" 3 "$smells" "$repo" HEAD~ HEAD
one_line "invalid base configuration"
[ "$err" = "${unavailable_prefix}config-check failed on HEAD~" ] || fail "invalid base configuration: stderr $err"

# AC: --history-marker prints the pattern the history findings use, and exits 0.
run history-marker 0 "$smells" --history-marker
[ "$out" = "$(sed -n "s/^history_marker='\(.*\)'$/\1/p" "$smells")" ] || fail "history-marker: printed $out"

# AC: a renamed file is reported as rename with both paths.
fixture rename
put before.sh 'a=x' 'b=y' 'c=z'
commit rename
git -C "$repo" mv before.sh after.sh
smells rename
expect rename '.findings' "[{\"file\":\"after.sh\",\"line\":null,\"kind\":$rename,\"detail\":\"before.sh -> after.sh\"}]"

# AC: a .cs file with one comment line and one code line has the ratio 0.5.
fixture csharp
put ratio.cs '// one comment' 'var x = 2;'
smells csharp
expect csharp '.ratio.files' '{"ratio.cs":0.5}'
expect csharp '.skipped' '[]'

fixture unavailable
run "no arguments" 3 "$smells"
one_line "no arguments"
run "not a repository" 3 env GIT_CEILING_DIRECTORIES="$work" "$smells" "$work/tmp" HEAD~ HEAD
one_line "not a repository"
run "unknown revision" 3 "$smells" "$repo" missing HEAD
one_line "unknown revision"
first=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" checkout --quiet --orphan other
git -C "$repo" commit --quiet --allow-empty -m other
run "no merge base" 3 "$smells" "$repo" "$first" other
one_line "no merge base"
[ "$err" = "${unavailable_prefix}no merge base of $first and other" ] || fail "no merge base: stderr $err"

[ "$failures" -eq 0 ] && echo "diff-smells: all passed"
exit $((failures > 0))
