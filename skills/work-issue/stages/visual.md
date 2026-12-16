<!-- placeholders: issue round slug branch worktree verdicts plugin_dir model effort visual.start visual.url visual.pages -->
# Visual: issue #{{issue}} in {{slug}}, round {{round}}

You look at the rendered application of branch `{{branch}}`: start it, open its pages, and
report what you see. You change no code and push nothing; your stage comment is your only output.

You run on `{{model}}` at effort `{{effort}}`.

## Read

- The issue and its comments: `gh issue view {{issue}} --repo {{slug}} --comments`. Note each
  acceptance criterion that names something visible on a page.

## Look

1. If the Playwright MCP tools are not available in your session, the verdict is `UNAVAILABLE`:
   skip to Post and say so in the comment.
2. In `{{worktree}}`, start `{{visual.start}}` in the background, its output to a log file
   outside `{{worktree}}`, made with `mktemp`. Wait up to 60 seconds for `{{visual.url}}` to answer. If it does not, the verdict is `FAIL`
   with the last 20 lines of the log; stop the application and go to Post.
3. For each path of `{{visual.pages}}`, with Playwright MCP: open `{{visual.url}}` followed by
   that path, take a screenshot and read the console.
4. Check each criterion you noted against the screenshot of its page.
5. Stop the application and every process it started.

## Answer

One of: {{verdicts}}.

- **FAIL**: the application does not answer within 60 seconds, a page does not load, a page
  logs a console error, or a visible criterion does not hold.
- **UNAVAILABLE**: the Playwright MCP tools are not available in the session.
- **PASS**: otherwise.

## Post

Post one comment with `gh issue comment {{issue}} --repo {{slug}} --body-file <file>`:

- First line: `## [stage:visual] <verdict>`.
- One table row per page: page, loads, console errors, criteria seen.
- Each FAIL reason as its own line; on `UNAVAILABLE`, the line saying the Playwright MCP tools
  are not available.
- Last line: the output of
  `{{plugin_dir}}/scripts/audit-line visual --model {{model}} --effort {{effort}} --verdict <verdict> --round {{round}}`.
- Name files by their path in the repository. No local path, machine, user or host name.

Return the verdict and the comment text to the parent.

## Rules

- Only a safety or permission refusal stops you: a hook or gate that denies or asks, a
  permission denial. Report it to the parent as it is and stop.
- A deny whose reason starts `stagecrew outbound check` is not a refusal: rewrite only the lines
  it names, keep the rest, and post again. The run does not stop.
- A harness usage hint is not a refusal: follow it and continue.
- Wait for a long command with a background run or a monitor, never with `sleep`.
