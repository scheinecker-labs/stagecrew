---
work-issue:
  branch_pattern: "feature/<short>-<issue>"
  default_branch: dev
  pr_base: dev
  commit_format: conventional
  syntax_check: "tests/lint"
  smoke_test: "tests/run"
  test_globs:
    - "tests/**/*.test.sh"
  deploy_command: ""
  linter: ""
  docs_command: ""
  commit_identity:
    name: "Dominik Scheinecker"
    email: "269312923+domek-at@users.noreply.github.com"
  models:
    validator: sonnet
    implementer: opus
    tester: sonnet
    critic: opus
  efforts:
    validator: medium
    implementer: high
    tester: medium
    critic: high
  hard_gates:
    - "No direct commits to dev or main"
    - "No secrets in the repository"
    - "no_unconfigured_coauthors"
    - "English only in code, comments, docs, issues, PRs and commits"
    - "No reference to or dependency on another plugin or repository"
    - "Code comments state what and why; never history, review rounds, issue numbers or ADR pointers"
  default_oos:
    - "Features outside init-agents, create-issue, work-issue and release notes"
  ac_templates:
    - "tests/lint and tests/run pass"
    - "Every new or changed script has tests under tests/"
    - ".claude-plugin/plugin.json version follows semver for the change"
---

# stagecrew

## Purpose

Take a GitHub issue to working code: tested (unit, integration, smoke), sparingly commented,
cleanly structured, values extracted instead of hard-coded, not over-engineered. The build plan is
issue #1.

## Layout

- `skills/<name>/SKILL.md`: what a command does and which script it calls. Short.
- `scripts/`: the logic. Each script has a usage line and its exit codes in the header, nothing more.
- `tests/`: `tests/lint` (fast structural check plus the gates), `tests/run` (runs every `tests/**/*.test.sh`).
- `tests/gates/`: this repository's own CI gates: `leak-scan`, `english-only`, `comment-ratio`.

## Conventions

- Bash scripts with `set -euo pipefail`; JSON output for anything another script or a stage reads.
- A rule that can be computed lives in a script, not in skill text.
- Decisions are recorded in the PR that makes them. An ADR under `docs/adr/` only when a contract
  changes: an AGENTS.md field, a verdict, an exit code.

## Review rules

- No history, review rounds, issue numbers or ADR pointers in comments; comments say what and why.
- No repeated or meaningful literal without a name.
- No abstraction with a single implementation.
- Nothing the ACs do not require.
- Every behaviour AC is tested through the real entry point; unit tests only for dense logic.
- For a renamed or removed name, search for the old name outside the diff.
