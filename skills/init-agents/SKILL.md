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
   folders), analyzer settings, CI workflows under `.github/workflows/`, test folders, the
   default branch. Without `.github/workflows/`, the Closer merges without CI evidence. Tell the
   user so.
2. If `<repo-path>/stagecrew.json` exists, it keeps every value it has and is never rewritten
   from the template. When it has no `test_layers`, ask the question of step 4 and add only that
   answer to the file; when it has `test_layers`, leave the file as it is. Either way, skip
   steps 3, 5 and 6 and the writing in step 7, and go on with the `config-check` run in step 7.
3. Propose a value for every `{{<field>}}` of `stagecrew.json.template` outside `rules` from
   what step 1 found; the user confirms or edits each. No field names a person: a loop commits
   and merges as whoever runs it. Add an optional field only when the user names a value for it.
4. Ask one question about the test layers. Show what step 1 found per layer: unit, integration
   and smoke, each with its command or `none found`. If no integration layer was found, the
   question carries a proposal. Propose a concrete integration command for the detected stack,
   with a one-line reason. The user may
   accept, edit or decline; a decline writes no integration layer. The answer is
   `test_layers`, a list of `{"name": ..., "command": ...}` named `unit`, `integration` and
   `smoke` (`/create-issue` looks up `integration`); with no layer at all, there is no
   `test_layers`. For a compiled language, propose the build with its analyzers as its own test
   layer, or, in step 5, as the check behind the rules it enforces.
5. Ask for the rules the repository keeps. For each rule the user names, ask for the command
   that checks it, and suggest one from what step 1 found: the linter, the analyzer settings, a
   test. With a command, the entry is `{"rule": ..., "check": <command>}`. Without one, record
   `"check": "none"` and ask for the reason no tool can check it: `{"rule": ..., "check":
   "none", "reason": ...}`. In every repository, also propose `max_comment_percent` with 15 as the
   suggested default: with it set, the Tester fails a round in which a changed file's comment
   ratio exceeds the limit and rises, or a comment with history is added. A repository that keeps
   its own form, such as "doc comments only on types, at most three lines", records that form as
   a rule, with its own check if it has one (a linter or analyzer rule), else with `"check":
   "none"` and its reason. The answer is `rules` and `max_comment_percent`; with no rule named,
   there is no `rules`, and with no limit accepted, no `max_comment_percent`.
6. Ask whether the repository has a user interface. If so, ask for the command that starts the
   application in the foreground from the repository root, its base URL and the paths of the
   pages to open, and propose each from what step 1 found. The answer is `visual`,
   `{"start": ..., "url": ..., "pages": [...]}`; without a user interface, there is no `visual`.
7. For a new file, write `<repo-path>/stagecrew.json`: the template with every field placeholder
   filled, plus the optional fields the user named in step 3, plus `test_layers` from step 4,
   plus `max_comment_percent` from step 5, plus `visual` from step 6.
   Its `rules` holds one entry per rule from step 5, in the form the template shows for it, and
   is left out with no rule.
   Run `scripts/config-check <repo-path>`; on exit 2, list every missing and invalid field and do not
   finish. Fix them with the user and run it again; in an existing file, change only those
   fields. On exit 3, show its stderr line and do not finish.
8. Write `<repo-path>/AGENTS.md` from `AGENTS.md.template`: replace `{{repository}}` with the
   repository's name and each instruction line with plain prose about this repository. An existing `AGENTS.md` is kept; propose its missing
   sections instead.
9. Report the written files. Commit them only when the user asks.
