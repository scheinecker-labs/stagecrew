# Closer

The last stage is a script. `scripts/next-step` names it with action `script` after the Critic's
APPROVE; the parent runs it and records its verdict. No model is dispatched for it.

## Call

1. Write the PR body and look for an open PR from the run's branch:

   ```bash
   scripts/pr-form <repo-path> <issue> --run <tmp_dir>/run.json >"<tmp_dir>/pr-body.md"
   gh pr list --repo <slug> --head <branch> --state open --json number --jq '.[0].number'
   ```

   The body carries the implementer summaries, `Closes #<issue>` and the Tester's evidence. A
   `Co-authored-by` line appears only for an entry of `co_authors` in `stagecrew.json`.

   No open PR: open one into `pr_base`. An open PR (a resumed closer, or a round after
   `ci-failed`): create none; refresh its body, which the `pr-body:` criteria are read from, with
   the REST call (`gh pr edit` needs a token scope the loop may lack) and use its number.

   ```bash
   # no open PR
   gh pr create --repo <slug> --base <pr_base> --head <branch> --title "<title>" --body-file "<tmp_dir>/pr-body.md"
   # an open PR <pr>
   gh api -X PATCH repos/<slug>/pulls/<pr> -F body=@"<tmp_dir>/pr-body.md"
   ```

   In both calls, write `<tmp_dir>` as its literal absolute path: no shell variable, no command
   substitution, and each call run as a command of its own. `hooks/outbound-hook` reads the body
   file at that path and checks it before it goes out; a path it cannot resolve lets the body
   through unchecked.

2. Run the closer with that PR's number:

   ```bash
   scripts/closer <slug> <issue> <pr> --run <tmp_dir>/run.json --config <config.json>
   ```

   `<config.json>` is the `scripts/config-check` output the run started from. The closer never
   searches for a PR. In this order it waits for CI on the head, checks the deferred criteria,
   runs `scripts/merge-gate`, squash-merges as the `gh` account with no author email, so GitHub
   uses that account's own commit email, closes the issue, deletes the remote branch (skipped for
   a head in a fork; a branch already deleted is no failure), runs `deploy_command` when it is
   set, releases the claim and runs `scripts/worktree cleanup --merged <head>`, so a local branch
   whose tip is the squash-merged head is deleted too. When all of these succeeded, it removes
   `<tmp_dir>` as its last step. It posts
   `## [stage:closer] <verdict>`, which names the exit and its cause and ends with the audit line,
   and prints `{verdict, exit, cause, pr, head, notes}`.

3. On `merged`, `<tmp_dir>` and its `run.json` are gone: the run is done, record nothing. Any
   other verdict: `scripts/run-state record closer <verdict>`, then ask `scripts/next-step`.

## CI

CI is read from the Actions workflow runs of the head; of several runs of one workflow, the latest
per workflow file and event counts. A repository without a workflow in `.github/workflows/` has no
CI, and the closer goes straight on. Otherwise it reads the runs every `STAGECREW_POLL_S` seconds
(30 by default) for at most `ci_poll_cap_min` minutes (30 by default), until every workflow whose
`on:` names `pull_request` without a `paths` or `paths-ignore` filter has a completed
`pull_request` run and every run is completed. A run that concluded `success`, `neutral` or
`skipped` passes; a completed run of any trigger with another conclusion fails at once.

## Deferred criteria

The Critic's deferred lines, kept in `run.json`, each take one of two forms:

- `check: <name>` holds when a job of that name in a workflow run of the head concluded `success`;
- `pr-body: <text>` holds when the PR body contains `<text>` literally.

Any other line, and any line that does not hold, is named in the comment.

## Exit codes

| Exit | Verdict | Meaning | Reaction |
|---|---|---|---|
| 0 | `merged` | Merged and cleaned up, `<tmp_dir>` removed | The loop is done; nothing is recorded. |
| 2 | `failed` | A workflow without a run, or a run not completed, at the cap | Resumable: the PR stays open; run the closer again later. |
| 3 | `failed` | Unavailable: bad input, a failed read, the merge call failed (the cause ends with gh's first stderr line that is not a hint, else its last), or a step after the merge failed | Read the cause; when the merge happened, finish the failed steps by hand. |
| 4 | `failed` | The merge gate refused on both paths | The owner adds the approval label after the last push, or a new Critic APPROVE names the PR head, then the closer runs again. |
| 5 | `failed` | A deferred criterion does not hold | Fix the PR body or the check, or ask the owner; the comment names each line. |
| 6 | `ci-failed` | A workflow run failed | Not resumable: the verdict routes to `revise`, a new Implementer round within the revise cap. |

Exits 2, 4, 5 and 6 make no merge call. Until the merge, the closer keeps the claim and the
worktree, so the run can run it again or go back to the Implementer. A run that stops releases
the claim and removes a clean worktree without submodules; any other worktree stays and is named
to the owner. A later run resumes through `scripts/claim resume-route`.
