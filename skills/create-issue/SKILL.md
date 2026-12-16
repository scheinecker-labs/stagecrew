---
name: create-issue
description: Turn an idea into a GitHub issue that a /work-issue loop can run, from template.md, checked by scripts/spec-check before it is filed. Triggers: /create-issue, create issue, new issue, file issue.
---

# /create-issue

`/create-issue <idea>`, run from the repository's checkout `<repo-path>`; `<slug>` is its
`owner/repo`. Every `scripts/` path is relative to the plugin root, two directories above this
file.

## Sequence

1. `scripts/config-check <repo-path>`. On an exit other than 0, show its output or stderr line to
   the author and file nothing. Its `standards` give `ac_templates`, `default_oos` and
   `test_layers`.
2. Ask the author what the idea leaves open: behaviour, inputs and outputs, the files it touches.
   Decide nothing for the author.
3. Write the body from `template.md` next to this file, every section filled and in its order:
   - **Acceptance Criteria**: one checkbox line each, each naming an observable and starting with
     its kind. Prefer `machine`, then `test`; use `judgment` only for what no command or test can
     decide: readability, structure, "nothing more than needed". Every entry of `ac_templates` is
     a criterion, verbatim.
     - `machine:` one backticked command, `→` and one expectation: `exit <n>`, `prints` and a
       backticked text equal to the trimmed output, or `contains` and a backticked text in it.
     - `test:` a backticked test file first and a backticked layer name of `test_layers`.
     - `judgment:` free text.
   - **Files to Touch**: every path the change touches, in backticks; paths that do not exist yet
     go under `### New`.
   - **Test Plan**: every list line whose first backticked token is a test file names how it runs:
     a layer name or command of `test_layers`, or `CI job` and the job; a line without one says
     `manual verification` and its steps. For a change that crosses a component boundary or
     changes user-visible behaviour, propose a test in the layer named `integration` of
     `test_layers`; when the author declines it, the Test Plan states the decline.
   - **Out of Scope**: every entry of `default_oos`, verbatim.
4. Write the body to a file `<file>`. Run `scripts/spec-check <repo-path> --body-file <file>`
   before `gh issue create`. On exit 2, show the gaps and file nothing. Revise the body with the
   author and run it again. On exit 3, show its stderr line; the Validator checks the structure
   instead.
5. `gh issue create --repo <slug> --title "<type>: <summary>" --body-file <file>` on exit 0 or 3,
   and report the issue's URL.
