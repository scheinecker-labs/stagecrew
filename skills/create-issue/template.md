## Idea

<Why this change: the problem, who has it, what is wrong today.>

## Spec

1. <What the change does, one numbered point per behaviour: names, inputs, outputs, exit codes.>

## Acceptance Criteria

- [ ] machine: `<command>` → exit 0
- [ ] machine: `<command>` → prints `<its whole output>`
- [ ] machine: `<command>` → contains `<part of its output>`
- [ ] test: `tests/<test file>` covers <the behaviour>, in layer `unit`
- [ ] judgment: <only what no command or test can decide>
- [ ] <one line per entry of ac_templates, verbatim>

## Files to Touch

### New
- `<path>`

### Changed
- <path>, backticked in the issue

## Test Plan

- `<test file>`: <what it covers>. Run by `<layer name or command of test_layers>`, or in CI job `<job>`.
- <manual verification: the steps and the expected result>

## Out of Scope

- <one line per entry of default_oos, verbatim>
