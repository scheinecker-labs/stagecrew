#!/usr/bin/env bash
# Usage: tests/worktree.test.sh
# Runs scripts/worktree against a bare repository and a clone built at runtime.
# Exit: 0 all passed, 1 a case failed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
worktree=$root/scripts/worktree
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
failures=0
own_email=1+loop@users.noreply.github.com
foreign_email=2+someone@users.noreply.github.com
export GIT_AUTHOR_NAME=Loop GIT_COMMITTER_NAME=Loop GIT_AUTHOR_EMAIL=$own_email GIT_COMMITTER_EMAIL=$own_email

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

# Usage: push_branch <name> <author-email>; pushes <name> with one commit by <author-email> on dev.
push_branch() {
  local scratch=$work/scratch-${1//\//-}
  git clone --quiet --branch dev "$work/origin.git" "$scratch"
  git -C "$scratch" switch --quiet -c "$1"
  git -C "$scratch" -c user.email="$2" commit --quiet --allow-empty --author="Someone <$2>" -m "work on $1"
  git -C "$scratch" push --quiet origin "$1"
}

registered() { git -C "$checkout" worktree list --porcelain | grep -qxF "worktree $1"; }

git init --quiet --bare "$work/origin.git"
checkout=$work/checkout
git clone --quiet "$work/origin.git" "$checkout" 2>/dev/null
git -C "$checkout" switch --quiet -c dev
jq --arg e "$own_email" '.pr_base = "dev" | .commit_identity.email = $e' "$root/stagecrew.json" >"$checkout/stagecrew.json"
git -C "$checkout" add stagecrew.json
git -C "$checkout" commit --quiet -m "initial"
git -C "$checkout" push --quiet origin dev
git -C "$checkout" worktree add --quiet "$work/preexisting" -b operator-branch dev
dev_tip=$(git -C "$checkout" rev-parse dev)
run_dir=$work/run
mkdir -p "$run_dir"
in_run() { env STAGECREW_TMP_DIR="$run_dir" "$worktree" "$@"; }

run "create" 0 in_run create "$checkout" 7 --branch feature/demo-7
expect "create" '[.branch, .base, .reused]' '["feature/demo-7","origin/dev",false]'
path=$(jq -r .worktree_path <<<"$out" 2>/dev/null) || path=''
[[ $path == "$run_dir"/* ]] || fail "create: worktree_path '$path' is not in the run's tmp dir"
[ "$(git -C "$path" symbolic-ref --short HEAD 2>&1)" = feature/demo-7 ] || fail "create: HEAD is not feature/demo-7"
[ "$(git -C "$path" rev-parse HEAD 2>&1)" = "$dev_tip" ] || fail "create: not cut from dev"
run "second create in the same run" 2 in_run create "$checkout" 8 --branch feature/other-8

run "cleanup" 0 in_run cleanup
expect "cleanup" '[.removed, .branch_deleted]' '[true,true]'
[ ! -e "$path" ] || fail "cleanup: $path still exists"
! registered "$path" || fail "cleanup: $path still registered"
[ -d "$work/preexisting" ] && registered "$work/preexisting" || fail "cleanup: the pre-existing worktree is gone"
git -C "$checkout" show-ref --verify --quiet refs/heads/operator-branch || fail "cleanup: operator-branch is gone"
run "cleanup again" 0 in_run cleanup
expect "cleanup again" .removed false

dirty_branch=feature/dirty-13
for change in staged unstaged untracked hidden-untracked; do
  run "create for a $change change" 0 in_run create "$checkout" 13 --branch "$dirty_branch"
  path=$run_dir/worktree-13
  case $change in
    staged) echo work >"$path/new-file" && git -C "$path" add new-file ;;
    unstaged) echo work >>"$path/stagecrew.json" ;;
    untracked) echo work >"$path/new-file" ;;
    hidden-untracked) git -C "$checkout" config status.showUntrackedFiles no && echo work >"$path/new-file" ;;
  esac
  run "cleanup with a $change change" 4 in_run cleanup
  [[ $err == *"$path"* ]] || fail "cleanup with a $change change: stderr does not name $path: $err"
  [ -d "$path" ] && registered "$path" || fail "cleanup with a $change change: the worktree is gone"
  [ -f "$run_dir/worktree.json" ] || fail "cleanup with a $change change: the record is gone"
  git -C "$checkout" show-ref --verify --quiet "refs/heads/$dirty_branch" \
    || fail "cleanup with a $change change: $dirty_branch is gone"
  [ -d "$path" ] || continue
  git -C "$path" reset --quiet --hard
  git -C "$path" clean --quiet --force
  run "cleanup once the $change change is gone" 0 in_run cleanup
  expect "cleanup once the $change change is gone" .removed true
done
git -C "$checkout" config --unset status.showUntrackedFiles

# A worktree with a checked-out submodule; protocol.file.allow lets git clone the local submodule.
git init --quiet "$work/sub"
echo content >"$work/sub/sub-file"
git -C "$work/sub" add sub-file
git -C "$work/sub" commit --quiet -m "submodule content"
scratch=$work/scratch-sub
git clone --quiet --branch dev "$work/origin.git" "$scratch"
git -C "$scratch" switch --quiet -c feature/sub-14
git -C "$scratch" -c protocol.file.allow=always submodule --quiet add "$work/sub" sub
git -C "$scratch" commit --quiet -m "add a submodule"
git -C "$scratch" push --quiet origin feature/sub-14
run "create with a submodule" 0 in_run create "$checkout" 14 --branch feature/sub-14
path=$run_dir/worktree-14
git -C "$path" -c protocol.file.allow=always submodule --quiet update --init
git -C "$checkout" config submodule.sub.ignore all
echo work >>"$path/sub/sub-file"
run "cleanup with a change in an ignored submodule" 4 in_run cleanup
[ -f "$path/sub/sub-file" ] || fail "cleanup with a change in an ignored submodule: the worktree is gone"
git -C "$checkout" config --unset submodule.sub.ignore
[ -d "$path/sub" ] && git -C "$path/sub" checkout --quiet -- sub-file
run "cleanup of a clean worktree with a submodule" 0 in_run cleanup
expect "cleanup of a clean worktree with a submodule" .removed true
[ ! -e "$path" ] && ! registered "$path" || fail "cleanup of a clean worktree with a submodule: $path is still there"

push_branch feature/foreign-9 "$foreign_email"
run "foreign commits" 2 in_run create "$checkout" 9 --branch feature/foreign-9
[[ $err == *"$foreign_email"* ]] || fail "foreign commits: stderr does not name the author: $err"
[ ! -e "$run_dir/worktree-9" ] && [ ! -e "$run_dir/worktree.json" ] || fail "foreign commits: something was created"

push_branch feature/resume-10 "$own_email"
run "own commits" 0 in_run create "$checkout" 10 --branch feature/resume-10
expect "own commits" '[.base, .reused]' '["origin/feature/resume-10",true]'
[ "$(git -C "$run_dir/worktree-10" rev-parse HEAD 2>&1)" = "$(git -C "$checkout" rev-parse origin/feature/resume-10)" ] \
  || fail "own commits: HEAD is not the remote tip"
run "cleanup after resume" 0 in_run cleanup

ahead_tip=$(git -C "$checkout" commit-tree -p dev -m "unpushed work" "dev^{tree}")
git -C "$checkout" branch feature/ahead-11 "$ahead_tip"
run "local branch ahead" 2 in_run create "$checkout" 11 --branch feature/ahead-11
[ "$(git -C "$checkout" rev-parse feature/ahead-11 2>&1)" = "$ahead_tip" ] || fail "local branch ahead: the unpushed commit is gone"
[ ! -e "$run_dir/worktree-11" ] && [ ! -e "$run_dir/worktree.json" ] || fail "local branch ahead: something was created"

git -C "$checkout" branch feature/pre-12 dev
run "pre-existing local branch" 0 in_run create "$checkout" 12 --branch feature/pre-12
run "cleanup of a pre-existing branch" 0 in_run cleanup
expect "cleanup of a pre-existing branch" '[.removed, .branch_deleted]' '[true,false]'
git -C "$checkout" show-ref --verify --quiet refs/heads/feature/pre-12 || fail "cleanup: the pre-existing feature/pre-12 is gone"

run "no tmp dir" 3 env -u STAGECREW_TMP_DIR "$worktree" cleanup
run "usage" 3 in_run create "$checkout" 7

[ "$failures" -eq 0 ] && echo "worktree: all passed"
exit $((failures > 0))
