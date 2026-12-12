---
name: release-notes
description: Check a finished customer-facing release-notes file against the repository's own practice file, docs/release-notes/HOWTO.md, with scripts/release-notes-check. Optional; not a loop stage and never a precondition. Triggers: release notes, release-notes-check, release notes practice file, deny list check.
---

# release-notes

For a repository that keeps release notes for its users. The practice lives in the repository's
own `docs/release-notes/HOWTO.md`: prose for the writer, plus a `## Deny list` and a
`## Required sections` that the script reads. This is not a loop stage, and no stage waits for
it. Paths under `scripts/` and `skills/` are relative to the plugin root, two directories above
this file; `docs/` paths are relative to the repository root.

## Set up once

Copy `skills/release-notes/HOWTO.md.template` to `docs/release-notes/HOWTO.md` and adapt its deny list.

Adapt the required sections and the prose as well; the file is the repository's, not the plugin's.

## Check a notes file

From the repository root, after the notes are written:

`scripts/release-notes-check <notes-file>`, or with `--howto <file>` for a practice file in
another place.

- Exit 0: clean, nothing printed.
- Exit 1: one line per finding, `deny`, `missing-section` or `section-order`. Rewrite the named
  lines or add the named headings, then check again.
- Exit 3: the check could not run; show its stderr line.
