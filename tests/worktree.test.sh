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
own_name='Example Author'
own_email=1+example@users.noreply.github.com
foreign_email=2+someone@users.noreply.github.com
# The only git identity is the fixture's own, in a global config inside the temp dir.
export GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --file "$GIT_CONFIG_GLOBAL" user.name "$own_name"
git config --file "$GIT_CONFIG_GLOBAL" user.email "$own_email"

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
jq '.pr_base = "dev"' "$root/stagecrew.json" >"$checkout/stagecrew.json"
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
expect "create: printed keys" 'keys' '["base","branch","reused","worktree_path"]'
[ "$(jq -r .base_ref "$run_dir/worktree.json" 2>&1)" = origin/dev ] || fail "create: the record has no base_ref origin/dev"
path=$(jq -r .worktree_path <<<"$out" 2>/dev/null) || path=''
[[ $path == "$run_dir"/* ]] || fail "create: worktree_path '$path' is not in the run's tmp dir"
[ "$(git -C "$path" symbolic-ref --short HEAD 2>&1)" = feature/demo-7 ] || fail "create: HEAD is not feature/demo-7"
[ "$(git -C "$path" rev-parse HEAD 2>&1)" = "$dev_tip" ] || fail "create: not cut from dev"
run "second create in the same run" 2 in_run create "$checkout" 8 --branch feature/other-8

# AC: a branch made by create whose tip is an ancestor of the base is deleted.
run "cleanup" 0 in_run cleanup
expect "cleanup" '[.removed, .branch_deleted]' '[true,true]'
! git -C "$checkout" show-ref --verify --quiet refs/heads/feature/demo-7 || fail "cleanup: feature/demo-7 is still there"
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

run "create for a locked worktree" 0 in_run create "$checkout" 13 --branch "$branch"
git -C "$checkout" worktree lock "$path"
kept_case "a lock" "$path/stagecrew.json"
[[ $err == *"git refused"* ]] || fail "cleanup with a lock: stderr does not say git refused: $err"
git -C "$checkout" worktree unlock "$path"
run "cleanup once unlocked" 0 in_run cleanup
! grep -nE 'worktree remove[^#]*(--force|[[:space:]]-f)' "$worktree" || fail "scripts/worktree passes --force to worktree remove"

# A clean worktree with a checked-out submodule; protocol.file.allow lets git clone a local one.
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
branch=feature/sub-14
run "create with a submodule" 0 in_run create "$checkout" 14 --branch "$branch"
path=$run_dir/worktree-14
git -C "$path" -c protocol.file.allow=always submodule --quiet update --init
[ -z "$(git -C "$path" status --porcelain)" ] || fail "create with a submodule: the worktree is not clean"
kept_case "a submodule" "$path/sub/sub-file"
[[ $err == *"contains submodules"* ]] || fail "cleanup with a submodule: stderr does not say contains submodules: $err"
git -C "$checkout" worktree remove --force --force "$path"
rm -f "$run_dir/worktree.json"

# AC: a remote branch authored only by the checkout's user.email is reused; another author is not.
[ "$(git -C "$checkout" config user.email)" = "$own_email" ] || fail "fixture: the checkout's user.email is not $own_email"
push_branch feature/foreign-9 "$foreign_email"
run "foreign commits" 2 in_run create "$checkout" 9 --branch feature/foreign-9
[[ $err == *"$foreign_email"* ]] || fail "foreign commits: stderr does not name the author: $err"
[ ! -e "$run_dir/worktree-9" ] && [ ! -e "$run_dir/worktree.json" ] || fail "foreign commits: something was created"

# AC: an empty user.email or user.name in the checkout stops the preflight, naming the key.
for key in user.email user.name; do
  for form in unset empty; do
    config=$work/gitconfig-$form-$key
    cp -f "$GIT_CONFIG_GLOBAL" "$config"
    case $form in
      unset) git config --file "$config" --unset "$key" ;;
      empty) git config --file "$config" "$key" '' ;;
    esac
    run "$form $key" 2 env GIT_CONFIG_GLOBAL="$config" STAGECREW_TMP_DIR="$run_dir" "$worktree" create "$checkout" 15 \
      --branch feature/identity-15
    [[ $err == *"git config $key is empty"* ]] || fail "$form $key: stderr does not name $key: $err"
    [ ! -e "$run_dir/worktree-15" ] && [ ! -e "$run_dir/worktree.json" ] || fail "$form $key: something was created"
  done
done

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
# AC: a branch create reused is kept by --merged at its own tip as well.
run "reuse of a pre-existing branch" 0 in_run create "$checkout" 12 --branch feature/pre-12
run "cleanup --merged of a pre-existing branch" 0 in_run cleanup --merged "$(git -C "$checkout" rev-parse feature/pre-12)"
expect "cleanup --merged of a pre-existing branch" .branch_deleted false
git -C "$checkout" show-ref --verify --quiet refs/heads/feature/pre-12 || fail "cleanup --merged: feature/pre-12 is gone"

# Usage: made_branch <issue> <branch>; create makes <branch>, which gets one commit pushed with
# git push -u, so it has an upstream; sets $path and $tip.
made_branch() {
  run "create $2" 0 in_run create "$checkout" "$1" --branch "$2"
  path=$run_dir/worktree-$1
  git -C "$path" commit --quiet --allow-empty -m "work on $2"
  git -C "$path" push --quiet -u origin "$2" 2>/dev/null
  tip=$(git -C "$path" rev-parse HEAD)
}

# Usage: branch_kept <name> <branch>; the last cleanup removed the worktree and kept <branch>.
branch_kept() {
  expect "$1" '[.removed, .branch_deleted]' '[true,false]'
  git -C "$checkout" show-ref --verify --quiet "refs/heads/$2" || fail "$1: $2 is gone"
}

# AC: a pushed branch with an upstream that never reached the base stays.
made_branch 16 feature/pushed-16
run "cleanup of a pushed branch" 0 in_run cleanup
branch_kept "cleanup of a pushed branch" feature/pushed-16

# AC: --merged deletes a branch not in the base only at its own tip.
made_branch 17 feature/squashed-17
run "cleanup --merged another sha" 0 in_run cleanup --merged "$dev_tip"
branch_kept "cleanup --merged another sha" feature/squashed-17
made_branch 18 feature/squashed-18
run "cleanup --merged its tip" 0 in_run cleanup --merged "$tip"
expect "cleanup --merged its tip" '[.removed, .branch_deleted]' '[true,true]'
! git -C "$checkout" show-ref --verify --quiet refs/heads/feature/squashed-18 || fail "cleanup --merged its tip: the branch is still there"
# A branch pushed without -u has no upstream, and its tip is not in the checkout's HEAD.
branch=feature/no-upstream-21
run "create $branch" 0 in_run create "$checkout" 21 --branch "$branch"
git -C "$run_dir/worktree-21" commit --quiet --allow-empty -m "work on $branch"
git -C "$run_dir/worktree-21" push --quiet origin "$branch" 2>/dev/null
tip=$(git -C "$run_dir/worktree-21" rev-parse HEAD)
! git -C "$checkout" rev-parse --verify --quiet "$branch@{upstream}" >/dev/null 2>&1 || fail "fixture: $branch has an upstream"
run "cleanup --merged a branch without upstream" 0 in_run cleanup --merged "$tip"
expect "cleanup --merged a branch without upstream" .branch_deleted true

# AC: a record without base_ref, or a base_ref the fetch cannot reach, keeps a branch in the base.
for form in no-base-ref unreachable-base-ref; do
  run "create for a record with $form" 0 in_run create "$checkout" 19 --branch "feature/$form-19"
  case $form in
    no-base-ref) edit='del(.base_ref)' ;;
    unreachable-base-ref) edit='.base_ref = "origin/missing"' ;;
  esac
  jq "$edit" "$run_dir/worktree.json" >"$work/record.json"
  mv -f "$work/record.json" "$run_dir/worktree.json"
  run "cleanup of a record with $form" 0 in_run cleanup
  branch_kept "cleanup of a record with $form" "feature/$form-19"
done
# AC: a record without base_ref keeps the branch under --merged at its tip as well.
branch=feature/no-base-ref-merged-22
run "create for a record without base_ref" 0 in_run create "$checkout" 22 --branch "$branch"
jq 'del(.base_ref)' "$run_dir/worktree.json" >"$work/record.json"
mv -f "$work/record.json" "$run_dir/worktree.json"
run "cleanup --merged of a record without base_ref" 0 in_run cleanup --merged "$(git -C "$checkout" rev-parse "$branch")"
branch_kept "cleanup --merged of a record without base_ref" "$branch"

# A failed fetch keeps the branch even while a stale local tracking ref of base_ref holds its tip:
# base_ref names a branch deleted in the origin directly, so the checkout still has its ref.
branch=feature/gone-base-23 gone=base-gone-23
run "create for a base_ref deleted in the origin" 0 in_run create "$checkout" 23 --branch "$branch"
git -C "$checkout" push --quiet origin "refs/heads/$branch:refs/heads/$gone"
git -C "$checkout" fetch --quiet origin "+refs/heads/$gone:refs/remotes/origin/$gone"
git -C "$work/origin.git" update-ref -d "refs/heads/$gone"
jq --arg b "origin/$gone" '.base_ref = $b' "$run_dir/worktree.json" >"$work/record.json"
mv -f "$work/record.json" "$run_dir/worktree.json"
git -C "$checkout" merge-base --is-ancestor "$branch" "refs/remotes/origin/$gone" \
  || fail "fixture: the local origin/$gone does not hold the tip of $branch"
run "cleanup with a base_ref deleted in the origin" 0 in_run cleanup
branch_kept "cleanup with a base_ref deleted in the origin" "$branch"

# The base is fetched at cleanup: a branch that reached the remote base after create is deleted.
made_branch 20 feature/landed-20
scratch=$work/scratch-landed
git clone --quiet --branch dev "$work/origin.git" "$scratch"
git -C "$scratch" push --quiet origin "origin/feature/landed-20:refs/heads/dev"
! git -C "$checkout" merge-base --is-ancestor "$tip" origin/dev || fail "fixture: the local origin/dev already holds $tip"
run "cleanup of a branch the base reached" 0 in_run cleanup
expect "cleanup of a branch the base reached" .branch_deleted true

run "no tmp dir" 3 env -u STAGECREW_TMP_DIR "$worktree" cleanup
run "usage" 3 in_run create "$checkout" 7
for args in "--merged" "--merged ${dev_tip:0:12}" "--merged ${dev_tip^^}" "--other $dev_tip"; do
  read -ra words <<<"$args"
  run "cleanup $args" 3 in_run cleanup "${words[@]}"
done

[ "$failures" -eq 0 ] && echo "worktree: all passed"
exit $((failures > 0))
