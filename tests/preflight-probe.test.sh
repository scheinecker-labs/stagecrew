#!/usr/bin/env bash
# Usage: tests/preflight-probe.test.sh
# Runs scripts/preflight-probe with a PATH of linked and stubbed tools built at runtime.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
probe=$root/scripts/preflight-probe
yaml_parser=ruby
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

fail() { echo "not ok: $*"; failures=$((failures + 1)); }

# Usage: bin_dir <name> <tool>...; prints a directory holding links to the named tools only.
bin_dir() {
  local dir=$work/$1 tool
  shift
  mkdir -p "$dir"
  for tool in "$@"; do ln -s "$(command -v "$tool")" "$dir/$tool"; done
  echo "$dir"
}

# Usage: stub <bin-dir> <name> <exit>; writes a command that logs its call to $calls and exits.
stub() {
  printf '#!/usr/bin/env bash\necho "%s $*" >>"%s"\nexit %s\n' "$2" "$calls" "$3" >"$1/$2"
  chmod +x "$1/$2"
}

# Usage: probe_with <name> <want-exit> <bin-dir>; runs the probe with only <bin-dir> on PATH and
# fresh, empty TMPDIR, HOME and working directories; leaves stdout in $out and stderr in $err.
probe_with() {
  local name=$1 want=$2 bin=$3 rc=0
  tmp=$work/$name/tmp home=$work/$name/home cwd=$work/$name/cwd
  mkdir -p "$tmp" "$home" "$cwd"
  (cd "$cwd" && env PATH="$bin" TMPDIR="$tmp" HOME="$home" "$probe") >"$work/stdout" 2>"$work/stderr" || rc=$?
  out=$(<"$work/stdout") err=$(<"$work/stderr")
  [ "$rc" -eq "$want" ] || fail "$name: exit $rc, want $want; stdout: $out; stderr: $err"
}

# Usage: expect <name> <jq-filter> <want>; the filter on the last stdout must print <want> (compact).
expect() {
  local got
  got=$(jq -c "$2" <<<"$out" 2>/dev/null) || got="not JSON: $out"
  [ "$got" = "$3" ] || fail "$1: $2 is $got, want $3"
}

# Usage: nothing_created <name>; the last run left its TMPDIR, HOME and working directory empty.
nothing_created() {
  local left
  left=$(find "$tmp" "$home" "$cwd" -mindepth 1)
  [ -z "$left" ] || fail "$1: created $left"
}

calls=$work/calls
linked=(bash git jq "$yaml_parser" mktemp)
all_ok='{"bash":"ok","git":"ok","gh":"ok","jq":"ok","ruby":"ok"}'

bin=$(bin_dir bin-ready "${linked[@]}")
stub "$bin" gh 0
probe_with ready 0 "$bin"
expect "ready: tools" .tools "$all_ok"
tmp_dir=$(jq -r .tmp_dir <<<"$out" 2>/dev/null) || tmp_dir=''
[[ $tmp_dir == "$tmp"/* && -d $tmp_dir ]] || fail "ready: tmp_dir '$tmp_dir' is no directory under TMPDIR"
grep -qx 'gh auth status' "$calls" || fail "ready: gh login not checked: $(<"$calls")"

: >"$calls"
bin=$(bin_dir bin-no-mktemp bash git jq "$yaml_parser")
stub "$bin" gh 0
stub "$bin" mktemp 1
stub "$bin" mkdir 1
probe_with mktemp-fails 3 "$bin"
[ -z "$out" ] || fail "mktemp fails: stdout not empty: $out"
[[ $err == *"mktemp -d failed"* ]] || fail "mktemp fails: stderr: $err"
nothing_created "mktemp fails"
grep -qx 'mktemp -d' "$calls" || fail "mktemp fails: mktemp -d not called: $(<"$calls")"
! grep -q '^mkdir' "$calls" || fail "mktemp fails: fell back to mkdir: $(<"$calls")"

bin=$(bin_dir bin-no-jq bash git "$yaml_parser" mktemp)
stub "$bin" gh 0
probe_with jq-missing 2 "$bin"
expect "jq missing: tools" .tools '{"bash":"ok","git":"ok","gh":"ok","jq":"missing","ruby":"ok"}'
expect "jq missing: no directory" .tmp_dir null
[[ $err == *"prerequisite missing: jq (missing)"* ]] || fail "jq missing: stderr: $err"
nothing_created "jq missing"

bin=$(bin_dir bin-no-parser bash git jq mktemp)
stub "$bin" gh 0
probe_with parser-missing 2 "$bin"
expect "parser missing: tools" ".tools.$yaml_parser" '"missing"'
nothing_created "parser missing"

bin=$(bin_dir bin-gh-logged-out "${linked[@]}")
stub "$bin" gh 1
probe_with gh-logged-out 2 "$bin"
expect "gh logged out: tools" .tools.gh '"not logged in"'
[[ $err == *"gh (not logged in)"* ]] || fail "gh logged out: stderr: $err"

[ "$failures" -eq 0 ] && echo "preflight-probe: all passed"
exit $((failures > 0))
