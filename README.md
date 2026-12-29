# stagecrew

stagecrew is a Claude Code plugin that takes a GitHub issue to a reviewed, tested and merged pull
request. Five stages work on each issue, each from its own context, and scripts decide what
happens next. The aim is code that is tested, sparingly commented and no more complex than the
issue needs.

## What it does

You describe a change as an issue; stagecrew builds it, checks it and merges it.

- `/init-agents` prepares a repository once. It writes `stagecrew.json` (branches, the commands
  that check the code, the test layers, the model per stage, the hard gates) and `AGENTS.md` (the
  repository's conventions and review rules). It proposes the rules the repository keeps, among
  them one on code size and, with a user interface, one on styling and one on components, and runs
  each new rule's check once. In a repository that already has `stagecrew.json`, it appends only
  the rules you confirm.
- `/create-issue` turns an idea into an issue with acceptance criteria, the files to touch, a test
  plan and an out-of-scope list. `scripts/spec-check` checks its structure before it is filed.
- `/work-issue` runs one issue through Validator, Implementer, Tester, Critic and Closer. Every
  stage posts its verdict as a comment on the issue, where the run can be followed. A Tester FAIL
  or a Critic REVISE sends the work back to the Implementer, up to the `revise_cap` of
  `stagecrew.json`; at the cap, `scripts/rethink` labels the issue for its author. After the
  Critic approves, the Closer merges the pull request into the configured base branch.

## Your role

With stagecrew you work at the two ends of a change. At the start you are the client: before an
issue exists, you bring the idea, and `/create-issue` turns it into a specified issue together
with you. At the end you are the acceptor: you accept the result, that is what the loop has
merged, and in the end the finished system. Where a repository wants it, you approve a merge
yourself with the approval label.

Everything in between is handed to AI agents. You become the orchestrator, and your time goes to
what people do better: keeping the whole in view, giving the ideas, accepting the result.

## Why five stages

Months of building software with AI agents show one thing clearly: a fresh session sees a change
differently from the session that wrote it. The difference grows when the fresh session starts
from a different prompt that points it in another direction and draws on other knowledge. Whoever
built a change is not its neutral reviewer.

Anthropic works in the same direction. Its article
[Building effective agents](https://www.anthropic.com/research/building-effective-agents)
describes the evaluator-optimizer workflow, in which one model call produces a result and another
evaluates it.

stagecrew splits the work on an issue into five stages, defined in `skills/work-issue/stages/`.
Three run as an agent session with a brief of their own; two run as scripts, the Tester with an
agent session as its fallback.

| Stage | Runs as | Job |
|---|---|---|
| Validator | agent session, `skills/work-issue/stages/validator.md` | Judges whether the spec can be implemented as written: GO or STOP. |
| Implementer | agent session, `skills/work-issue/stages/implementer.md` | Implements the spec and its tests on the issue's branch and pushes it. |
| Tester | script, `scripts/tester`; an agent session with `skills/work-issue/stages/tester.md` only when the script cannot run | Runs the repository's checks and tests on the base branch and on the branch and compares them. |
| Critic | agent session, `skills/work-issue/stages/critic.md` | Reviews the diff against the spec from a fresh context: APPROVE, REVISE or ESCALATE. |
| Closer | script, `scripts/closer` | Waits for CI, runs the merge gate, squash-merges, closes the issue and cleans up. |

`scripts/next-step` names the next stage from the last verdict; the order and the route of every
verdict are in `skills/work-issue/config-fields.json`. Each agent stage runs on the model that
`stagecrew.json` sets for it, so the Critic can run on another model than the Implementer.

## What it guards against

Six faults are typical of AI-written code. For each one, this is what in this repository addresses
it, and whether a script decides or a stage's brief asks for it.

`scripts/outbound-check` checks the texts a loop posts: `hooks/outbound-hook` reads the `--body` or
`--body-file` of a plain `gh` command, returns the findings to the writing agent and redacts on the
third attempt, and lets other forms, such as a body built by a command substitution, pass
unchecked; the scripted stages redact their texts at once.

### Superfluous comments

`scripts/diff-smells` computes the comment-to-code ratio of the added lines, per file and in
total, and the loop hands that report to the Critic (`skills/work-issue/stages/critic.md`). It
reads shell, Python, JavaScript, TypeScript and Go files, chosen by the file extension, or by the
shebang for a file without one: a `sh`, `bash`, `dash`, `zsh`, `ksh`, `python` or `node`
interpreter, also through `/usr/bin/env`. A project sets its limit as
`max_comment_percent` in `stagecrew.json`, an integer from 1 to 100; `/init-agents` proposes 15.
With it set, `scripts/diff-smells` reports a `comment-ratio` finding for each changed file whose
comment lines (the shebang excluded) exceed that percentage of its non-blank lines at the head and
rose since the base, a file the branch adds counting 0 at the base. Of the base and the branch,
the stricter limit applies: `scripts/diff-smells` reads `max_comment_percent` and `max_file_lines`
from `stagecrew.json` at the base and on the branch and takes, per field, the lower value set, so a
branch that raises or drops a limit is still held to the base's. `scripts/tester` runs
`scripts/diff-smells` once per round and, when `max_comment_percent` is set on the base or the
branch, turns each such finding into a FAIL with class `comment-ratio`, as it does with a
`file-length` finding when `max_file_lines` is set. Whether a comment says why or only retells the
code stays with the Critic. This repository also holds its own scripts to a limit in CI:
`tests/gates/comment-ratio` fails when the comment lines exceed 15 percent of the non-blank lines
of the scripts in `scripts/` and `hooks/` together.

### History in comments

`scripts/diff-smells` lists every added comment with a history marker: a review round,
"previously", "no longer", an issue number or an ADR pointer. The pattern is defined once, in
`scripts/diff-smells`, and `scripts/diff-smells --history-marker` prints it. With
`max_comment_percent` set on the base or the branch, the Tester turns each such finding into a
FAIL with class `comment-history`; without it, the finding stays a report, and "No history in
comments" is a point of the Critic's review in `skills/work-issue/stages/critic.md`. In this
repository's own CI, `tests/gates/comment-ratio` reads the same pattern from `scripts/diff-smells`
and fails on such a comment in `scripts/`, `hooks/` or `tests/`.

### Rules a project sets but the AI does not keep

- `scripts/render-brief` writes the `hard_gates` of `stagecrew.json` into the Validator,
  Implementer and Critic briefs, and the review rules of `AGENTS.md` into the Critic's brief. The
  Critic checks the diff against each of them. This part is a brief rule: an agent applies it.
- A rule the project can express as a command runs as one. `scripts/tester` runs the
  `syntax_check`, the `linter` and each test layer of `stagecrew.json` on the base branch and on
  the branch; a command that passes on the base and fails on the branch fails the round.
- `scripts/merge-gate` lets a merge through only on the Critic's APPROVE of exactly the pull
  request's head, or on the approval label added after the last push. The approver must have the
  right to push, as GitHub reports it for the approver (`.user.permissions.push` of the
  collaborator permission); stagecrew keeps no list of roles, so a custom role GitHub lets push
  passes, and the gate requires nothing beyond that right. `scripts/tester` asks the same of the
  issue's author and last editor before it runs machine criteria. The Closer runs the gate before
  it merges.
  `hooks/merge-gate-hook` applies the same gate to a merge command in a Claude Code session, as a
  guard against an accidental merge; it is best effort, and the gate itself is `scripts/merge-gate`.

### Tests that pass without proving anything

`scripts/tester` runs a revert check: in a throwaway worktree it reverts every changed file that
is not a test to the merge base and runs the tests again. A layer whose new or changed tests still
pass without the change fails the round (`tests-pass-without-change`). A layer that runs fewer
tests on the branch than on the base fails it too (`tests-removed`). The Tester runs the checks and
layers of both configurations, the base's `stagecrew.json` and the branch's: a test the branch
adds and registers in its own `stagecrew.json` runs, so the revert check can see it prove the
change, and a layer or rule the branch drops or weakens still runs as the base declares it. When
a branch changes no test file, the revert check is skipped and the Tester's comment says so; the
Implementer's brief (`skills/work-issue/stages/implementer.md`) asks for a test for every
behaviour criterion, and the Critic checks that each criterion is tested at the layer it names.

### Code longer or more complicated than the task needs

No script of stagecrew measures this. `/init-agents` proposes a rule on code size with a check the
repository names, which the Tester runs like every rule. Beyond that, it rests on the Critic's
brief (`skills/work-issue/stages/critic.md`): no abstraction with a single implementation, and
nothing the criteria do not require. A defect in
behaviour the diff adds and no criterion asks for is a REVISE item to remove that behaviour, never
to fix or extend it. The spec bounds the work from the other side:
`/create-issue` writes an out-of-scope list into every issue (`skills/create-issue/SKILL.md`).

### Values hard-coded where a variable or a component belongs

`scripts/diff-smells` lists every literal that the diff adds three times or more, with each place
it occurs (the numbers 0 and 1 and empty strings are not counted). "No repeated or meaningful
literal without a name" is a point of the Critic's review in `skills/work-issue/stages/critic.md`.
No script decides whether a value belongs in a shared component.

## Install

The pre-flight checks these before every run (`skills/work-issue/preflight.md`):

- `bash`, `git` and `jq`.
- `gh`, logged in (`gh auth login`).
- A git identity in the checkout: `git config user.name` and `git config user.email` set. The loop
  commits and merges as you and never sets them.
- `stagecrew.json` at the repository root, written by `/init-agents`.

In Claude Code, add this repository as a marketplace (`.claude-plugin/marketplace.json`) and
install the plugin:

```
/plugin marketplace add scheinecker-labs/stagecrew
/plugin install stagecrew@stagecrew
```

Then run `/init-agents` in the repository you want stagecrew to work on.

Rules you keep in many repositories can live in `/etc/stagecrew/rules.json`, an optional file of
the machine: a JSON list of entries in the form of `rules` in `stagecrew.json`. `/init-agents`
proposes each entry with its check; you confirm, change or drop it. It never writes the file, and
stagecrew installs no tool for a check. One entry:

```json
[{"rule": "No secrets in the repository", "check": "make leak-scan"}]
```

To try unreleased work, install from the `dev` channel as [docs/RELEASING.md](docs/RELEASING.md) describes.

## Commands

- `/init-agents`: inspect the repository, ask about its test layers and the rules it keeps, and
  write `stagecrew.json` and `AGENTS.md`; an existing `stagecrew.json` gains only the confirmed
  rules.
- `/create-issue <idea>`: turn an idea into a specified issue, checked by `scripts/spec-check`
  before it is filed.
- `/work-issue <issue>`: run one issue through the five stages to a merged pull request.
- Release notes (`skills/release-notes/SKILL.md`): check a finished release-notes file against the
  repository's own practice file with `scripts/release-notes-check`. Optional, and not a loop stage.

## Principles

- Scripts decide; a skill's text says what to do and which script to call. Every script states
  its usage and exit codes in its header.
- A loop never amends its own spec: what an issue leaves open goes back to its author.
- Every stage leaves its verdict on the issue, so a run can be read after the fact.
- Self-contained: no dependency on another plugin or repository.

## License

Apache-2.0. See `LICENSE` and `NOTICE`.
