#!/usr/bin/env bash
# Usage: tests/outbound-check.test.sh
# Runs scripts/outbound-check on texts built at runtime, with tests/stubs/gh serving the visibility
# of the target and of the mentioned repositories. Every sample is assembled from parts, so this
# file passes tests/gates/leak-scan itself.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
check=$root/scripts/outbound-check
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="$root/tests/stubs:$PATH"
export GH_STUB_DIR=$work/gh
failures=0
target=example/project

fail() { echo "not ok: $*"; failures=$((failures + 1)); }
repeat() { printf "%0.s$1" $(seq "$2"); }
ip() { local IFS=.; echo "$*"; }

# Usage: run <name> <want-exit> <text> <arg>...; outbound-check <arg>... on the text, leaving stdout in $out.
run() {
  local name=$1 want=$2 text=$3 rc=0
  shift 3
  out=$(printf '%s\n' "$text" | "$check" "$@" 2>"$work/stderr") || rc=$?
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out; stderr: $(<"$work/stderr")"
}

# Usage: expect <name> <jq-filter> <want>; the filter on the last stdout must print <want> (compact).
expect() {
  local got
  got=$(jq -c "$2" <<<"$out" 2>/dev/null) || got="not JSON: $out"
  [ "$got" = "$3" ] || fail "$1: $2 is $got, want $3"
}

# Usage: visibility <owner/repo> <private: true|false, or an HTTP status>; the stub's answer for it.
visibility() {
  mkdir -p "$GH_STUB_DIR/api/repos/${1%/*}"
  rm -f "$GH_STUB_DIR/api/repos/$1".*
  case $2 in
    true | false) jq -n --argjson p "$2" '{private: $p}' >"$GH_STUB_DIR/api/repos/$1.json" ;;
    *) : >"$GH_STUB_DIR/api/repos/$1.$2" ;;
  esac
}
lookups() { { cat "$GH_STUB_DIR/calls" 2>/dev/null || true; } | grep -c '^api repos/' || true; }

mkdir -p "$GH_STUB_DIR"
visibility "$target" false
samples=(
  "credential|token $(printf 'gh%s_%s' p "$(repeat A 36)") here"
  "credential|$(printf -- '-----BEGIN %s PRIVATE KEY-----' RSA)"
  "credential|Authorization: $(printf '%s %s' Bearer "$(repeat c 32)")"
  "private-host|ping $(ip 192 168 1 1) now"
  "private-host|ssh $(printf '%s.%s.%s' box tail0 ts.net) next"
  "private-path|see $(printf '/%s/alice/notes' home)"
  "email|mail $(printf '%s@%s' alice example.com) today"
  "private-repo|see $(printf '%s/%s#%s' example secret 3)"
)
visibility example/secret true

# AC: one sample per class gives exactly that class with its line number and no matched text.
for sample in "${samples[@]}"; do
  class=${sample%%|*} text=${sample#*|}
  run "$class sample" 1 $'first line\n'"$text" "$target"
  expect "$class sample" . "{\"findings\":[{\"line\":2,\"class\":\"$class\"}],\"unchecked\":[]}"
  matched=${text#* }
  matched=${matched%% *}
  [[ $out != *"$matched"* ]] || fail "$class sample: matched text printed: $out"
done

# AC: a clean text exits 0.
clean="Contact $(printf '%s@%s' 12345+someone users.noreply.github.com) or $(printf '%s@%s' noreply example.com).
Public $(ip 8 8 8 8); settings.local.json; scripts/tester on feature/outbound-check-69 and/or $target#4."
run "clean text" 0 "$clean" "$target"
expect "clean text" . '{"findings":[],"unchecked":[]}'

# AC: --redact replaces each passage and ends with the outbound-check line.
all=$(printf '%s\n' "${samples[@]#*|}")
run "redact" 0 "$all" "$target" --redact
want=$(printf '%s\n' "token [removed: credential] here" "[removed: credential]" \
  "Authorization: [removed: credential]" "ping [removed: private-host] now" "ssh [removed: private-host] next" \
  "see [removed: private-path]notes" "mail [removed: email] today" "see [removed: private-repo]" \
  "outbound-check: 8 passages removed (credential, private-host, private-path, email, private-repo)")
[ "$out" = "$want" ] || fail "redact: output is
$out"
run "redact a clean text" 0 "$clean" "$target" --redact
[ "$out" = "$clean" ] || fail "redact a clean text: changed to
$out"
run "redact two neighbouring addresses" 0 "at $(ip 10 0 0 1) $(ip 10 0 0 2)." "$target" --redact
[ "$(head -1 <<<"$out")" = "at [removed: private-host] [removed: private-host]." ] || fail "neighbouring addresses: $out"

# AC: a mentioned repository reported private, the target public: private-repo; target private: none.
url=$(printf 'https://%s/%s/%s/pull/2' github.com example secret)
run "private mention" 1 "see $url" "$target"
expect "private mention" . '{"findings":[{"line":1,"class":"private-repo"}],"unchecked":[]}'
visibility example/open false
run "public mention" 0 "see $(printf '%s/%s@%s' example open abcdef1)" "$target"
expect "public mention" .findings '[]'
visibility "$target" true
run "target private" 0 "see $url" "$target"
expect "target private" . '{"findings":[],"unchecked":[]}'
visibility "$target" false

# AC: the lookup answering HTTP 404 counts as private.
visibility example/gone 404
run "lookup 404" 1 "see $(printf '%s/%s#%s' example gone 9)" "$target"
expect "lookup 404" .findings '[{"line":1,"class":"private-repo"}]'

# AC: any other lookup failure lists private-repo in unchecked, exit 0 for an otherwise clean text.
for status in 403 500; do
  visibility example/flaky "$status"
  run "lookup $status" 0 "see $(printf '%s/%s#%s' example flaky 9)" "$target"
  expect "lookup $status" . '{"findings":[],"unchecked":["private-repo"]}'
done
visibility "$target" 502
run "target lookup fails" 0 "see $url" "$target"
expect "target lookup fails" .unchecked '["private-repo"]'
visibility "$target" false
run "target unknown" 0 "see $url" ''
expect "target unknown" .unchecked '["private-repo"]'

rm -f "$GH_STUB_DIR/calls"
run "bare owner/repo not looked up" 0 "scripts/tester and example/secret" "$target"
[ "$(lookups)" -eq 0 ] || fail "bare owner/repo: $(lookups) lookups"

# AC: --patterns prints the four shared classes as JSON.
out=$("$check" --patterns </dev/null)
expect "patterns" 'keys_unsorted' '["credential","private-host","private-path","email"]'
expect "patterns are strings" '[.[] | type] | unique' '["string"]'

run "usage" 3 "" "$target" --other
run "not owner/repo" 3 "" "not a slug"

[ "$failures" -eq 0 ] && echo "outbound-check: all passed"
exit $((failures > 0))
