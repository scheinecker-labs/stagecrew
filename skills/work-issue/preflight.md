# Pre-flight: one reaction per exit

The scripts of steps 1 to 5 of `SKILL.md`, in that order. "Stop" means: run the exit of
`SKILL.md` and report the script's stderr line to the owner as it is. Before step 3 holds a
claim, a stop releases nothing.

## `scripts/preflight-probe`

| Exit | Reaction |
|---|---|
| 0 | Export `tmp_dir` as `STAGECREW_TMP_DIR`; continue. |
| 2 | Stop. A prerequisite (`bash`, `git`, `gh`, `jq`) is missing or `gh` is not logged in; name it to the owner. Install nothing. |
| 3 | Stop. No temporary directory could be made. |

## `scripts/config-check <repo-path>`

| Exit | Reaction |
|---|---|
| 0 | Keep the output as `<config.json>`; continue. |
| 2 | Stop. List every entry of `missing` and `invalid` to the owner; each names a field of `stagecrew.json` to add, fix or remove. |
| 3 | Stop. No readable `stagecrew.json`, or `jq` is missing. |

## `scripts/claim-id`

| Exit | Reaction |
|---|---|
| 0 | The printed id is `<agent>` for every claim call of this run. |
| 3 | Stop. |

## `scripts/claim acquire <slug> <issue> --agent-id <agent>`

| Exit | Reaction |
|---|---|
| 0 | The claim is held; continue. |
| 2 | Refused, `reason` says why. An open PR closes the issue: run `claim resume-route`. The issue carries the rethink label, or another id holds it: stop and name the reason; do not take it over. |
| 3 | Stop. |

## `scripts/claim resume-route <slug> <issue>`

| Exit | Reaction |
|---|---|
| 0 | Route `merge` or `critic`: continue with its `pr` at step 4, on that PR's head ref. Route `stop`: stop and name the `reason` and `prs`. |
| 2 | Stop. No open PR closes the issue, so the refusal of `claim acquire` stands. |
| 3 | Stop. |

## `scripts/worktree create <repo-path> <issue> --branch <branch>`

| Exit | Reaction |
|---|---|
| 0 | `worktree_path` is `<worktree>`; with `reused` true the branch already exists on the remote and the run continues on it. |
| 2 | Stop. The checkout's `git config user.email` or `user.name` is empty (the reason names the key; the person running the loop sets it, the loop never does), the remote branch carries a commit not authored by the checkout's `user.email`, the local branch has commits the start point lacks, or this run already made a worktree. Do not delete or force anything; name the reason to the owner. |
| 3 | Stop. |

## `scripts/run-state init <issue> --config <config.json>`

| Exit | Reaction |
|---|---|
| 0 | Continue with the loop. |
| 2 | Stop. A run already exists in this `tmp_dir`; a new run starts with a new `preflight-probe`. |
| 3 | Stop. |
