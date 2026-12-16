# Documented Releases

Each file here records, for one app guide in `docs/`, the release of each repository that the
guide was last updated for. For example, `blueprint.json`:

```json
{
  "Blueprint.Api": "1.10.0",
  "Blueprint.Ui": "1.12.0"
}
```

A docs pull request that documents a release updates this file in the same pull request, so
the versions on `main` change only when the documentation does. The next documentation update
starts from these versions, so it also covers any release that was never documented.

These files sit outside `docs/`, so the site doesn't publish them.
