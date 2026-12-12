# stagecrew

A Claude Code plugin that takes an idea, a requirement or a bug to working code: tested at unit,
integration and smoke level, sparingly commented, cleanly structured and no more complex than the
issue needs.

Under construction. The build plan is issue #1.

## Commands (planned)

- `/init-agents`: prepare a repository (writes `stagecrew.json` and `AGENTS.md`).
- `/create-issue`: turn an idea into a specified issue.
- `/work-issue`: run an issue through Validator, Implementer, Tester, Critic and Closer.
- Release notes from merged work.

## Principles

- Scripts decide; skill text says what to do and which script to call.
- Self-contained: no dependency on other plugins or repositories.

## License

Apache-2.0
