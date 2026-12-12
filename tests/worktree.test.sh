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
export GIT_CONFIG_GLOBAL=$work/gitconfig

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

# Usage: kept_case <name> <path>; the last cleanup must exit 4 and keep the worktree, record, branch and <path>.
kept_case() {
  run "cleanup with $1" 4 in_run cleanup
  [[ $err == *"$path"* ]] || fail "cleanup with $1: stderr does not name $path: $err"
  [ -d "$path" ] && registered "$path" || fail "cleanup with $1: the worktree is gone"
  [ -e "$2" ] || fail "cleanup with $1: $2 is gone"
  [ -f "$run_dir/worktree.json" ] || fail "cleanup with $1: the record is gone"
  git -C "$checkout" show-ref --verify --quiet "refs/heads/$branch" || fail "cleanup with $1: $branch is gone"
}

# Each case hides its change from a plain git status where git allows; the fsmonitor hook reports no change.
printf '#!/bin/sh\nexit 0\n' >"$work/fsmonitor-hook"
chmod +x "$work/fsmonitor-hook"
echo stagecrew.json >"$work/excludes"
branch=feature/dirty-13
for change in staged unstaged untracked hidden-untracked ignored-tracked assume-unchanged skip-worktree \
  fsmonitor detached-commit; do
  run "create for a $change change" 0 in_run create "$checkout" 13 --branch "$branch"
  path=$run_dir/worktree-13 file=$run_dir/worktree-13/stagecrew.json
  case $change in
    staged) file=$path/new-file && echo work >"$file" && git -C "$path" add new-file ;;
    unstaged) echo work >>"$file" ;;
    untracked) file=$path/new-file && echo work >"$file" ;;
    hidden-untracked) git -C "$checkout" config status.showUntrackedFiles no && file=$path/new-file && echo work >"$file" ;;
    ignored-tracked) git -C "$checkout" config core.excludesFile "$work/excludes" && echo work >>"$file" ;;
    assume-unchanged) git -C "$path" update-index --assume-unchanged stagecrew.json && echo work >>"$file" ;;
    skip-worktree)
      git -C "$checkout" config sparse.expectFilesOutsideOfPatterns true
      git -C "$path" update-index --skip-worktree stagecrew.json && echo work >>"$file" ;;
    fsmonitor)
      git -C "$checkout" config core.fsmonitor "$work/fsmonitor-hook"
      git -C "$checkout" config core.fsmonitorHookVersion 1
      git -C "$path" status --porcelain >/dev/null && echo work >>"$file" ;;
    detached-commit) git -C "$path" switch --quiet --detach && git -C "$path" commit --quiet --allow-empty -m "detached" ;;
  esac
  kept_case "a $change change" "$file"
  [ -d "$path" ] || continue
  for key in status.showUntrackedFiles core.excludesFile sparse.expectFilesOutsideOfPatterns core.fsmonitor \
    core.fsmonitorHookVersion; do
    git -C "$checkout" config --unset "$key" || true
  done
  git -C "$path" update-index --no-assume-unchanged stagecrew.json
  git -C "$path" update-index --no-skip-worktree stagecrew.json
  git -C "$path" switch --quiet --force "$branch"
  git -C "$path" reset --quiet --hard
  git -C "$path" clean --quiet --force
  run "cleanup once the $change change is gone" 0 in_run cleanup
  expect "cleanup once the $change change is gone" .removed true
done

# A worktree with a submodule that has a nested one; protocol.file.allow lets git clone local submodules.
git init --quiet "$work/nested"
echo content >"$work/nested/nested-file"
git -C "$work/nested" add nested-file
git -C "$work/nested" commit --quiet -m "nested content"
git init --quiet "$work/sub"
echo content >"$work/sub/sub-file"
git -C "$work/sub" add sub-file
git -C "$work/sub" -c protocol.file.allow=always submodule --quiet add "$work/nested" nested
git -C "$work/sub" commit --quiet -m "submodule content"
scratch=$work/scratch-sub
git clone --quiet --branch dev "$work/origin.git" "$scratch"
git -C "$scratch" switch --quiet -c feature/sub-14
git -C "$scratch" -c protocol.file.allow=always submodule --quiet add "$work/sub" sub
git -C "$scratch" commit --quiet -m "add a submodule"
git -C "$scratch" push --quiet origin feature/sub-14
branch=feature/sub-14
populate() { git -C "$path" -c protocol.file.allow=always submodule --quiet update --init --recursive "$@"; }
for change in ignored-submodule sub-config-untracked global-config-untracked nested-ignored unpushed-submodule-commit \
  unpopulated-submodule; do
  run "create with a submodule for $change" 0 in_run create "$checkout" 14 --branch "$branch"
  path=$run_dir/worktree-14 file=$run_dir/worktree-14/sub/notes.txt
  [ "$change" = unpopulated-submodule ] || populate
  case $change in
    ignored-submodule) git -C "$checkout" config submodule.sub.ignore all && file=$path/sub/sub-file && echo work >>"$file" ;;
    sub-config-untracked) git -C "$path/sub" config status.showUntrackedFiles no && echo work >"$file" ;;
    global-config-untracked) git config --global status.showUntrackedFiles no && echo work >"$file" ;;
    nested-ignored)
      git -C "$path/sub" config submodule.nested.ignore all
      file=$path/sub/nested/nested-file && echo work >>"$file" ;;
    unpushed-submodule-commit)
      git -C "$path/sub" commit --quiet --allow-empty -m "only here" && file=$path/sub/.git
      git -C "$path" add sub && git -C "$path" commit --quiet -m "point at it" ;;
    unpopulated-submodule) echo work >"$file" ;;
  esac
  kept_case "$change" "$file"
  [ -d "$path" ] || continue
  git -C "$checkout" config --unset submodule.sub.ignore || true
  git config --global --unset status.showUntrackedFiles || true
  rm -f "$path/sub/notes.txt"
  git -C "$path" reset --quiet --hard "origin/$branch"
  populate --force
  git -C "$path/sub" config --unset submodule.nested.ignore || true
  git -C "$path/sub" config --unset status.showUntrackedFiles || true
  run "cleanup once the $change change is gone" 0 in_run cleanup
  expect "cleanup once the $change change is gone" .removed true
done
run "create with a checked-out submodule" 0 in_run create "$checkout" 14 --branch "$branch"
path=$run_dir/worktree-14
populate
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
