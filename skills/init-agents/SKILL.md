---
name: init-agents
description: Make a repository ready for /work-issue. Inspects it, asks one question about the test layers, writes stagecrew.json and AGENTS.md from the templates next to this file, and checks the result with scripts/config-check. Triggers: /init-agents, init agents, set up stagecrew.
---

# /init-agents

`/init-agents`, run from the repository's checkout `<repo-path>`. Every `scripts/` path is
relative to the plugin root, two directories above this file. The fields, their types and the
allowed models are in `skills/work-issue/config-fields.json`.

## Sequence

1. Inspect the repository: build, test and lint commands (package manifests, `Makefile`, script
   folders), CI workflows under `.github/workflows/`, test folders, the default branch. Without
   `.github/workflows/`, the Closer merges without CI evidence. Tell the user so.
2. If `<repo-path>/stagecrew.json` exists, it keeps every value it has and is never rewritten
   from the template. When it has no `test_layers`, ask the question of step 4 and add only that
   answer to the file; when it has `test_layers`, leave the file as it is. Either way, skip
   step 3 and the writing in step 5, and go on with the `config-check` run in step 5.
3. Propose a value for every `{{<field>}}` of `stagecrew.json.template` from what step 1 found;
   the user confirms or edits each. `commit_identity` is a personal or GitHub noreply address,
   never a shared one. Add an optional field only when the user names a value for it.
4. Ask one question about the test layers. Show what step 1 found per layer: unit, integration
   and smoke, each with its command or `none found`. If no integration layer was found, the
   question carries a proposal. Propose a concrete integration command for the detected stack,
   with a one-line reason. The user may
   accept, edit or decline; a decline writes no integration layer. The answer is
   `test_layers`, a list of `{"name": ..., "command": ...}` named `unit`, `integration` and
   `smoke` (`/create-issue` looks up `integration`); with no layer at all, there is no
   `test_layers`.
5. For a new file, write `<repo-path>/stagecrew.json`: the template with every placeholder
   filled, plus the optional fields the user named in step 3, plus `test_layers` from step 4.
   Run `scripts/config-check <repo-path>`; on exit 2, list every missing and invalid field and do not
   finish. Fix them with the user and run it again; in an existing file, change only those
   fields. On exit 3, show its stderr line and do not finish.
6. Write `<repo-path>/AGENTS.md` from `AGENTS.md.template`: replace `{{repository}}` with the
   repository's name and each instruction line with plain prose about this repository. An existing `AGENTS.md` is kept; propose its missing
   sections instead.
7. Report the written files. Commit them only when the user asks.
