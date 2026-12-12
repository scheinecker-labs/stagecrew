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
unavailable_prefix='diff-smells: unavailable: '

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

# Usage: smells <name>; commits $repo as the head and runs diff-smells on HEAD~ against HEAD.
smells() {
  git -C "$repo" add -A
  git -C "$repo" commit --quiet -m head
  run "$1" 0 "$smells" "$repo" HEAD~ HEAD
}

fixture history
put fix.sh 'x=2' '# fixed in round 2'
put see.js 'let y = 2;' '// see #12'
smells history
expect history "[.findings[] | select(.kind == $history) | \"\(.file):\(.line)\"]" '["fix.sh:2","see.js:2"]'

fixture context
put ctx.sh '# fixed in round 2' 'x=2'
git -C "$repo" add -A
git -C "$repo" commit --quiet -m context
put ctx.sh '# fixed in round 2' 'x=2' 'y=3'
smells context
expect context '.findings' '[]'
expect context '.ratio.files' '{"ctx.sh":0}'

fixture literals
put lit.sh 'a="three"' 'b="three"' 'n=7' 'z=0' 'z=0' 'z=0' 'o=1' 'o=1' 'o=1' 'echo "$v" "${v}" "$1"' 'echo "$v" "${v}" "$1"' 'echo "$v" "${v}" "$1"'
put lit.py 'c = "three"' 'd = "twice"' 'e = "twice"' 'n = 7' 'm = 7'
smells literals
expect literals "[.findings[] | select(.kind == $repeated) | [.file, .line, .detail]]" \
  '[["lit.py",1,"\"three\" at lit.py:1, lit.sh:1, lit.sh:2"],["lit.py",4,"7 at lit.py:4, lit.py:5, lit.sh:3"]]'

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
expect languages "[.findings[] | select(.kind == $history) | \"\(.file):\(.line)\"]" \
  '["lang.go:2","lang.js:2","lang.py:2","lang.sh:2","lang.ts:2"]'
expect languages '.ratio.files' '{"lang.go":0.5,"lang.js":0.33,"lang.py":0.33,"lang.sh":0.33,"lang.ts":0.33}'
expect languages '.skipped' '[]'

fixture unavailable
run "no arguments" 3 "$smells"
run "not a repository" 3 env GIT_CEILING_DIRECTORIES="$work" "$smells" "$work/tmp" HEAD~ HEAD
run "unknown revision" 3 "$smells" "$repo" missing HEAD
[ -z "$out" ] || fail "unknown revision: stdout $out"
[[ $err == "$unavailable_prefix"* && $err != *$'\n'* ]] || fail "unknown revision: stderr is not one line: $err"

[ "$failures" -eq 0 ] && echo "diff-smells: all passed"
exit $((failures > 0))
