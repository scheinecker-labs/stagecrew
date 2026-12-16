# Releasing

Work merges into `dev`; users install from `main`. The `version` in `.claude-plugin/plugin.json`
decides whether Claude Code offers an update, so it changes only in a release. The CI job
`version` (`scripts/version-guard`) refuses a version change in any other pull request.

## Testing `dev`

Add the `dev` branch as the marketplace and install from it:

```
/plugin marketplace add scheinecker-labs/stagecrew#dev
/plugin install stagecrew@stagecrew
```

The version does not change on `dev`, so Claude Code offers no update for a new state. To get it,
uninstall the plugin and install it again:

```
/plugin uninstall stagecrew@stagecrew
/plugin marketplace update stagecrew
/plugin install stagecrew@stagecrew
```

## Releasing a version

A release happens only on the owner's word.

1. Compute the version. The default is the next patch step after the last tag `v<X.Y.Z>`; name
   `minor`, `major` or an explicit `X.Y.Z` only for a larger step:

   ```
   scripts/release-next
   ```

2. Open a pull request against `dev` titled `release: <version>`. It sets `version` in
   `.claude-plugin/plugin.json` to `<version>` and adds `docs/release-notes/<version>.md`, checked
   with:

   ```
   scripts/release-notes-check docs/release-notes/<version>.md
   ```

3. After its merge, bring `main` to `dev` by fast-forward, tag that commit and publish a GitHub
   release with the notes file:

   ```
   git fetch origin
   git switch main
   git merge --ff-only origin/dev
   git push origin main
   git tag v<version>
   git push origin v<version>
   gh release create v<version> --notes-file docs/release-notes/<version>.md
   ```
