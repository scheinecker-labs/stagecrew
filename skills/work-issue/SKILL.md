---
name: work-issue
description: Drive one GitHub issue through Validator, Implementer, Tester, Critic and Closer to a merged pull request. Scripts decide the next step; this skill runs them in order and dispatches the stages they name. Triggers: /work-issue, work issue.
---

# /work-issue

`/work-issue <issue>`, run from the repository's checkout `<repo-path>`; `<slug>` is its
`owner/repo`. Every `scripts/` path is relative to the plugin root, two directories above this
file; every script prints JSON and states its contract in its header. A script of steps 1 to 5
that exits other than 0 gets the reaction for that exit in `preflight.md` next to this file. In
the loop, an exit this file does not name ends the run.

## Sequence

1. `scripts/preflight-probe`. Export its `tmp_dir` as `STAGECREW_TMP_DIR` for every later call.
2. `scripts/config-check <repo-path> > "$STAGECREW_TMP_DIR/config.json"`. This file is the
   `<config.json>` of every later call.
3. The claim. `scripts/claim-id` prints this run's `<agent>`, then
   `scripts/claim acquire <slug> <issue> --agent-id <agent>`. When it refuses because an open PR
   already closes the issue, `scripts/claim resume-route <slug> <issue> --config <config.json>`
   instead: route `stop` ends the run; route `merge` goes on at step 4 and resumes at the Closer with its `pr`; route
   `critic` goes on at step 4 and resumes at the Tester with its `pr`.
4. The branch: on the `merge` and `critic` routes, the head ref of its `pr`,
   `gh api repos/<slug>/pulls/<pr> --jq .head.ref`, never a name built anew; otherwise
   `branch_pattern` from `<config.json>`, `<short>` two or three words of the issue title.
   `scripts/worktree create <repo-path> <issue> --branch <branch>`; its `worktree_path` is
   `<worktree>`.
5. `scripts/run-state init <issue> --config <config.json>`. On the `merge` route, replay the
   issue's latest Validator `GO`, Implementer `PASS`, Tester `PASS` and Critic `APPROVE`
   comments with `run-state record`, as step 4 of the loop records them; `next-step` then names
   the Closer. On the `critic` route, replay only the latest Validator `GO` and Implementer
   `PASS`; `next-step` then names the Tester, and the loop runs the Tester and the Critic on that
   branch: a REVISE goes back to the Implementer there, an APPROVE to the Closer.
6. The loop below, until `next-step` prints `done` or `stop`, or the Closer prints `merged`.
7. The exit below.

## Loop

Ask `scripts/next-step "$STAGECREW_TMP_DIR/run.json"` and act on its `action`.

**`dispatch`**: a subagent runs the stage.

1. Render its brief:
   `scripts/render-brief --stage <stage> --run "$STAGECREW_TMP_DIR/run.json" --config <config.json> --out "$STAGECREW_TMP_DIR/briefs" --set slug=<slug> --set branch=<branch> --set worktree=<worktree>`.
   From round 2 on, the Implementer's brief also gets `--append-file` with the comment whose
   verdict sent the run back. The Critic's brief also gets `--agents-md <worktree>/AGENTS.md`,
   and `--append-file` with the output of `scripts/diff-smells <worktree> origin/<pr_base> HEAD`,
   run right before; on its exit 3, with the line `diff-smells: unavailable — <its stderr line>`
   instead, and the Critic reviews without the report. The Validator's brief comes after
   `scripts/spec-check <worktree> --issue <slug> <issue>`, run right before; on its exit 2, render
   and dispatch nothing: post one comment, `## [spec-check] gaps` and one list line per gap (its
   section, line, problem and proposals, if any), without an audit line, then
   `scripts/run-state record validator STOP --detail-file <its output>`, and ask `next-step`,
   which prints `stop`. On its exit 3, the brief also gets `--append-file` with the line
   `spec-check: unavailable — <its stderr line>`. The `merge` and `critic` routes replay the
   Validator and run no spec-check.
2. Dispatch the stage with the `model` and `effort` that `next-step` printed. Pass both to the
   Agent tool as its `model` and `effort` parameters, and as the prompt the path of the rendered
   brief, `path`, not its content: the stage reads the file itself. An effort of `default` means
   no `effort` parameter. Never pick a model or an effort
   yourself.
3. The stage posts its comment and returns it. Its last line is the audit line, which names
   that model and that effort; a comment without it is not a verdict.
4. Record the verdict from the comment's first line,
   `scripts/run-state record <stage> <verdict> --detail-file <comment>`. For the Critic, run
   `scripts/critic-verdict <comment>` and record only its `record`, never the comment's verdict,
   with `--deferred-file <file>`: the criteria the Critic marked deferred, one per line, each
   `check: <name>` or `pr-body: <text>`. When `record` is `null`, record nothing and dispatch the
   Critic once more in this round, its brief with `--append-file` holding the script's stderr
   reason; when `record` is `null` again, record `ESCALATE`, which stops the run.

**`script`**: the stage's own script runs it; no subagent.

- `tester`: `scripts/tester <worktree> --run "$STAGECREW_TMP_DIR/run.json" --config <config.json>`.
  Exit 0 records `PASS`, 1 `FAIL`, 2 `ERROR`, 3 `UNAVAILABLE`, each with its output as
  `--detail-file`. After `UNAVAILABLE`, `next-step` dispatches the Tester brief instead.
- `closer`: open or refresh the PR and run `scripts/closer` as `stages/closer.md` says, react to
  its exit by that brief's table, and record the `verdict` it prints. On `merged` it has removed
  `$STAGECREW_TMP_DIR` with `run.json`: record nothing, and the run is `done`.

**`done`** or **`stop`**: leave the loop; `reason` says why.

### Stopping a stage

Only a safety or permission refusal stops a stage: a hook or gate that denies or asks, the merge gate, a permission denial.
A deny whose reason starts `stagecrew outbound check` is not a refusal: rewrite only the lines it names, keep the rest, and post again. The run does not stop.
A harness usage hint is not a refusal: follow it, and the stage continues.

When the loop waits for the owner (an answer, a permission, the approval label), run
`scripts/run-state wait-start` before the wait and `scripts/run-state wait-end` after it. That
time does not count against the wallclock.

## Exit

- **`done`**: the Closer merged, released the claim and removed the worktree and the run's
  temporary directory. Release nothing.
- **`stop`**, and every other end of the run after step 3, a script's exit included: when the
  reason is `revise-cap`, first `scripts/rethink <slug> <issue>`. Then
  `scripts/claim release <slug> <issue> --agent-id <agent> --reason "<reason>"`, the reason
  being `next-step`'s or the failing script's stderr line, and `scripts/worktree cleanup`. A
  release where this run holds no claim posts nothing. Cleanup exit 4: the worktree contains
  submodules or holds uncommitted or unpushed work and stays, with its branch; never force it.

Report to the owner: the action, its reason, the round, the last stage comment, and after a
cleanup exit 4 the worktree's path and the reason from its stderr line, such as
`contains submodules`.
