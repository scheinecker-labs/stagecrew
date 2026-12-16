#!/usr/bin/env bash
# Usage: tests/outbound-check.test.sh
# Runs scripts/outbound-check on texts built at runtime, with tests/stubs/gh serving the visibility
# of the target and of the mentioned repositories, and their owners. Every sample is assembled from parts, so this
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
# The checkout a bare owner/repo is looked for in: the current directory, outside any git work tree.
checkout=$work/checkout
mkdir -p "$checkout"
cd "$checkout"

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
# Usage: account <owner> <found, or an HTTP status>; the stub's answer for the account.
account() {
  mkdir -p "$GH_STUB_DIR/api/users"
  rm -f "$GH_STUB_DIR/api/users/$1".*
  case $2 in
    found) jq -n --arg l "$1" '{login: $l}' >"$GH_STUB_DIR/api/users/$1.json" ;;
    *) : >"$GH_STUB_DIR/api/users/$1.$2" ;;
  esac
}
lookups() { { cat "$GH_STUB_DIR/calls" 2>/dev/null || true; } | grep -cE '^api (repos|users)/' || true; }
key_begin=$(printf -- '-----%s %s PRIVATE KEY-----' BEGIN OPENSSH)
key_end=$(printf -- '-----%s %s PRIVATE KEY-----' END OPENSSH)

mkdir -p "$GH_STUB_DIR"
visibility "$target" false
samples=(
  "credential|token $(printf 'gh%s_%s' p "$(repeat A 36)") here"
  "credential|$key_begin"$'\nb3BlbnNzaC1rZXktdjEAAAAA\n'"$key_end"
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

# AC: the lookup answering HTTP 404 counts as private under an owner the stub finds, and is no
# finding under an owner it does not find.
visibility example/gone 404
account example found
run "lookup 404, owner found" 1 "see $(printf '%s/%s#%s' example gone 9)" "$target"
expect "lookup 404, owner found" . '{"findings":[{"line":1,"class":"private-repo"}],"unchecked":[]}'
visibility nobody/gone 404
account nobody 404
run "lookup 404, owner 404" 0 "see $(printf 'https://%s/%s/%s' github.com nobody gone)" "$target"
expect "lookup 404, owner 404" . '{"findings":[],"unchecked":[]}'
account nobody 500
run "lookup 404, owner lookup fails" 0 "see $(printf 'https://%s/%s/%s' github.com nobody gone)" "$target"
expect "lookup 404, owner lookup fails" . '{"findings":[],"unchecked":["private-repo"]}'

# AC: a private-key block is removed from its BEGIN through its END line, or to the end of the text
# when it has none; its body is not looked up.
key=$'key:\n'"$key_begin"$'\nAAAA+example/secret\nBBBB==\n'"$key_end"$'\nafter'
rm -f "$GH_STUB_DIR/calls"
run "key block" 1 "$key" "$target"
expect "key block" . '{"findings":[{"line":2,"class":"credential"}],"unchecked":[]}'
[ "$(lookups)" -eq 0 ] || fail "key block: $(lookups) lookups"
run "key block redacted" 0 "$key" "$target" --redact
[ "$out" = $'key:\n[removed: credential]\nafter\noutbound-check: 1 passages removed (credential)' ] \
  || fail "key block redacted: output is
$out"
run "key block without END redacted" 0 $'key:\n'"$key_begin"$'\nAAAA\nBBBB==' "$target" --redact
[ "$out" = $'key:\n[removed: credential]\noutbound-check: 1 passages removed (credential)' ] \
  || fail "key block without END redacted: output is
$out"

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

run "target not owner/repo" 0 "see $url" "not a slug"
expect "target not owner/repo" .unchecked '["private-repo"]'

# AC: a bare owner/repo reported private gives private-repo; one answering 404 or a path in the
# checkout gives no finding and no unchecked.
run "bare private" 1 $'first line\nsee example/secret' "$target"
expect "bare private" . '{"findings":[{"line":2,"class":"private-repo"}],"unchecked":[]}'
run "bare private redacted" 0 "see example/secret." "$target" --redact
[ "$(head -1 <<<"$out")" = "see [removed: private-repo]." ] || fail "bare private redacted: $out"
# A bare name as in an SSH clone address, with .git and in any case, is looked up as the repository.
rm -f "$GH_STUB_DIR/calls"
run "bare private .git" 1 "clone Example/Secret.git" "$target"
expect "bare private .git" . '{"findings":[{"line":1,"class":"private-repo"}],"unchecked":[]}'
grep -qx 'api repos/example/secret' "$GH_STUB_DIR/calls" || fail "bare private .git: calls $(<"$GH_STUB_DIR/calls")"
run "bare private .git redacted" 0 "clone Example/Secret.git" "$target" --redact
[ "$(head -1 <<<"$out")" = "clone [removed: private-repo]" ] || fail "bare private .git redacted: $out"
run "bare 404" 0 "see example/gone" "$target"
expect "bare 404" . '{"findings":[],"unchecked":[]}'
run "bare other failure" 0 "see example/flaky" "$target"
expect "bare other failure" . '{"findings":[],"unchecked":[]}'
visibility example/hidden true
mkdir -p "$checkout/example/hidden"
rm -f "$GH_STUB_DIR/calls"
run "bare path in the checkout" 0 "see example/hidden" "$target"
expect "bare path in the checkout" . '{"findings":[],"unchecked":[]}'
[ "$(lookups)" -eq 0 ] || fail "bare path in the checkout: $(lookups) lookups"

# AC: more than 20 lookups list private-repo in unchecked. Every lookup answers, so the cap alone
# makes it unchecked; 19 mentions and the target are 20 lookups, still all checked.
mentions() { for i in $(seq "$1"); do visibility "example/r$i" false; printf 'example/r%s#1 ' "$i"; done; }
for count in 19 25; do
  rm -f "$GH_STUB_DIR/calls"
  run "$count mentions" 0 "$(mentions "$count")" "$target"
  [ "$(lookups)" -eq 20 ] || fail "$count mentions: $(lookups) lookups, want 20"
  [ "$count" -ne 19 ] || expect "exactly 20 lookups" . '{"findings":[],"unchecked":[]}'
done
expect "more than 20 lookups" . '{"findings":[],"unchecked":["private-repo"]}'
# An owner lookup counts too: the target, 19 repositories and the owner of the one answering 404.
rm -f "$GH_STUB_DIR/calls"
run "owner lookup past the cap" 0 "$(mentions 18)$(printf '%s/%s#%s' example gone 9)" "$target"
expect "owner lookup past the cap" . '{"findings":[],"unchecked":["private-repo"]}'
[ "$(lookups)" -eq 20 ] || fail "owner lookup past the cap: $(lookups) lookups, want 20"

# A page of GitHub itself, whose first segment is no account, is no finding; a URL on a host below
# github.com is not looked up; nor is a relative path with a home segment a private path.
for page in user-attachments/assets orgs/example; do
  visibility "$page" 404
  account "${page%/*}" 404
done
rm -f "$GH_STUB_DIR/calls"
no_repository=$(printf 'https://%s\n' github.com/user-attachments/assets/1a2b github.com/orgs/example/projects/1 \
  gist.github.com/alice/0123abcd api.github.com/repos/example/gone)
run "no repository named" 0 "$no_repository"$'\n'"see frontend/src/pages/home/hero/Hero.tsx" "$target"
expect "no repository named" . '{"findings":[],"unchecked":[]}'
grep -qE '^api repos/(alice|repos)/' "$GH_STUB_DIR/calls" && fail "no repository named: a host below github.com looked up"

# A home directory nested in an absolute path is a private path; the passage runs from the path's
# first slash.
nested=$(printf '%s\n' "and $(printf '/var/%s/alice/notes' home)" "see $(printf '/mnt/c/%s/alice/x' Users)")
run "nested home directory" 1 "$nested" "$target"
expect "nested home directory" .findings '[{"line":1,"class":"private-path"},{"line":2,"class":"private-path"}]'
run "nested home directory redacted" 0 "$nested" "$target" --redact
[ "$(head -2 <<<"$out")" = $'and [removed: private-path]notes\nsee [removed: private-path]x' ] \
  || fail "nested home directory redacted: output is
$out"

# A text over 128 KiB, more than the kernel takes as one argument, is checked as any other.
min_bytes=131073
large="$(repeat 'one line of filler text to make the comment long' 3000 | fold -w 70)"$'\n'"see $(printf '/%s/notes' root)"
[ "${#large}" -ge "$min_bytes" ] || fail "large text: only ${#large} bytes"
run "large text" 1 "$large" "$target"
expect "large text" '.findings | map(.class)' '["private-path"]'
run "large text redacted" 0 "$large" "$target" --redact
[ "$(tail -2 <<<"$out")" = $'see [removed: private-path]notes\noutbound-check: 1 passages removed (private-path)' ] \
  || fail "large text redacted: ends with $(tail -2 <<<"$out")"

# AC: --patterns prints the four shared classes as JSON.
out=$("$check" --patterns </dev/null)
expect "patterns" 'keys_unsorted' '["credential","private-host","private-path","email"]'
expect "patterns are strings" '[.[] | type] | unique' '["string"]'

run "usage" 3 "" "$target" --other

[ "$failures" -eq 0 ] && echo "outbound-check: all passed"
exit $((failures > 0))
