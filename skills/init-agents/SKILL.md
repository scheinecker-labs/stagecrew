---
name: init-agents
description: Make a repository ready for /work-issue. Inspects it, asks about the test layers and the rules, writes stagecrew.json and AGENTS.md from the templates next to this file, appends confirmed rules to an existing stagecrew.json, and checks the result with scripts/config-check. Triggers: /init-agents, init agents, set up stagecrew.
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
   from the template. When it has no `test_layers`, ask the question of step 4 and add that
   answer to the file; when it has `test_layers`, step 4 is not asked. Either way, the questions
   of steps 3 and 6 are not asked. The question about rules of step 5 is asked, the two rules of
   step 6 are proposed only when the file has `visual`, and steps 7 and 8 run on what the user
   confirms.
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
5. Ask for the rules the repository keeps. On an existing `stagecrew.json`, first show the rules
   the file has, and propose only what they do not cover.
   `/etc/stagecrew/rules.json` is an optional file of the machine with the owner's own rules: a
   JSON list of entries in the form of `rules`. When it exists, propose each entry with its
   check; the user confirms, changes or drops it. When it is not such a list, say so and go on
   without it. When it does not exist, go on without it. Never write the file.
   For each rule the user names, ask for the command
   that checks it, and suggest one from what step 1 found: the linter, the analyzer settings, a
   test. With a command, the entry is `{"rule": ..., "check": <command>}`. Without one, record
   `"check": "none"` and ask for the reason no tool can check it: `{"rule": ..., "check":
   "none", "reason": ...}`. In every repository, also propose `max_comment_percent` with 15 as the
   suggested default: with it set, the Tester fails a round in which a changed file's comment
   ratio exceeds the limit and rises, or a comment with history is added. A repository that keeps
   its own form, such as "doc comments only on types, at most three lines", records that form as
   a rule, with its own check if it has one (a linter or analyzer rule), else with `"check":
   "none"` and its reason.
   In every repository, also propose a rule on code size, next to the one on comments. Suggested
   default: no function longer than 60 lines or with more than 15 branches, at most 3 %
   duplicated lines, no unused import, and old code may not get worse. Leave it out when a rule
   of the machine's file covers code size. The user changes the numbers, drops parts or declines
   the rule. Record it like every other rule, with the command the user names or one found in
   step 1.
   Name no tool and no command as the one to use; stagecrew installs nothing. Record each check
   as a command only: write no check script and change no linter configuration, for any rule of
   steps 5 and 6.
   The answer is `rules` and `max_comment_percent`; with no rule named, there is no `rules`, and
   with no limit accepted, no `max_comment_percent`.
6. Ask whether the repository has a user interface. If so, ask for the command that starts the
   application in the foreground from the repository root, its base URL and the paths of the
   pages to open, and propose each from what step 1 found. The answer is `visual`,
   `{"start": ..., "url": ..., "pages": [...]}`; without a user interface, there is no `visual`.
   When this step records a user interface, or an existing `stagecrew.json` has `visual`, also
   propose two rules, worded with the repository's own paths and stack:
   - Styling: one file holds the design tokens (colours, radii, spacing, type), and no other
     file sets a literal value for them.
   - Components: one catalogue file lists every shared component with its purpose and variants;
     a new shared component comes with its entry, and the UI library is imported only inside the
     components folder.

   For each rule, propose a check from what step 1 found: a rule of a linter the repository
   already runs, else a short script in the repository, or `"check": "none"` with its reason.
   An existing `stagecrew.json` without `visual` gets neither rule. The user confirms, changes or
   declines each. Whether two components duplicate each other stays with the Critic.
7. Run the check of each new rule of steps 5 and 6 once in the checkout and say what came out; a
   rule with `"check": "none"` has nothing to run. When a rule's command does not exist in the
   checkout yet, do not run it and say: `The check <command> does not exist yet; write it before
   the first loop that should report this rule.` When a check fails, tell the user: `The Tester
   reports this rule only after the check passes on <pr_base>.` Then offer three ways: a check
   that compares with the base, a limit at today's value, or keeping the rule as it is. The user
   decides, and the entry is recorded as decided.
8. For a new file, write `<repo-path>/stagecrew.json`: the template with every field placeholder
   filled, plus the optional fields the user named in step 3, plus `test_layers` from step 4,
   plus `max_comment_percent` from step 5, plus `visual` from step 6.
   Its `rules` holds one entry per rule from steps 5 and 6, as decided in step 7, in the form the
   template shows for it, and is left out with no rule.
   For an existing file, show the additions before writing: the confirmed rules, appended after
   the rules the file has, and `max_comment_percent` when the file had none and the user
   confirmed it. Every other value stays as it is, and existing rules are neither changed nor
   removed. When the user confirms nothing, the question about rules writes nothing; adding
   `test_layers` by step 2 is unaffected.
   Run `scripts/config-check <repo-path>`; on exit 2, list every missing and invalid field and do not
   finish. Fix them with the user and run it again; in an existing file, change only those
   fields. On exit 3, show its stderr line and do not finish.
9. Write `<repo-path>/AGENTS.md` from `AGENTS.md.template`: replace `{{repository}}` with the
   repository's name and each instruction line with plain prose about this repository. An existing `AGENTS.md` is kept; propose its missing
   sections instead.
10. Report the written files. Commit them only when the user asks.
