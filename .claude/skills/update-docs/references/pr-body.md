# Docs PR Body

A release-mode docs PR uses the crucible-pr template (its `assets/template.md`) with three
additions: release links, a "Docs or code?" section and a Screenshots section. Readers come to it
from a release and want to know what changed in the docs. Maintainers want to know where the
code may be wrong. Reviewers want to know which screenshots are now out of date, or to see
recaptured ones without checking the branch out, and how the claims were checked.

**Title:** `Document <the headline changes> from <Repo> <version>[ and <Repo> <version>]`, for
example "Document Blueprint's MSEL templates and Facilitator View from Blueprint.Ui 1.12.0". If
there's no headline, use "Document the Blueprint.Api 1.10.0 and Blueprint.Ui 1.12.0 releases".

**Body**, in this order:

```markdown
## Summary

Documents [Blueprint.Api 1.10.0](https://github.com/cmu-sei/Blueprint.Api/releases/tag/1.10.0)
and [Blueprint.Ui 1.12.0](https://github.com/cmu-sei/Blueprint.Ui/releases/tag/1.12.0).
<2-4 sentences: what changed for users in these releases and what the guide now covers.>

## User-facing changes

- <one bullet per docs change a reader would notice, e.g. "**Add a MSEL** describes the new
  **Template** field and what it copies.">

## Related

- Releases: <every release in the range, linked, per repository, including any not documented
  before: "Blueprint.Ui [1.11.1](...), [1.12.0](...)">
- <open docs PRs that overlap this one, so the authors can coordinate: "cmu-sei/crucible#237
  also documents cmu-sei/Blueprint.Ui#412's technique frameworks">

## Docs or code?

<The entries from questions.md, except those marked (security). Leave the section out when
there are none.>

The docs describe what these releases do. In these places the code may not do what was
intended. For each one, should the code change, or should the docs stay as they are?

- **Start Event** launch card: the guide no longer describes launching from an invitation,
  because the card never appears in Blueprint.Ui 1.12.0. It shows only when the invitation list
  isn't empty (`dashboard.component.html:87`), and Blueprint.Api 1.10.0 always returns an empty
  list (`MselService.cs:3305-3310`). Is this switched off for good, or should it come back?

## Screenshots

<Before any recapture: the flagged list, one bullet per screenshot. Leave the section out when
none were flagged.>

These screenshots may need recapturing, because these releases changed the views they show. The
text above already describes the release.

- `docs/blueprint/img/new-msel.png` (**Add a MSEL**): the dialog has a new **Template** field
  (cmu-sei/Blueprint.Ui#412).

<After a recapture: the output of scripts/screenshot_table.py, then any flagged screenshots that
weren't recaptured, still as a list.>

<details>
<summary>Technical details</summary>

- Range: <Repo>: <documented> -> <target>, per repository. `docs-releases/<app>.json` now records
  the targets.
- Release changes not documented, and why: <one line per group, e.g. "dependency and CI
  updates (12 PRs)", "cmu-sei/Blueprint.Api#240: internal mapping refactor, no visible change">.
- Screenshots: <"flagged, not recaptured" | "recaptured from the local Aspire environment
  running the release tags">.
- Noticed, out of scope: <docs that are wrong in ways these releases didn't touch; left for a
  separate update>.
- Not settled: <findings the writer and verifiers still disagree on, with both positions; omit
  if none>.

**Testing**

- Coverage check: <n> user-visible changes in the range, <m> gaps found and fixed.
- Accuracy check: <n> claims checked against the code at the release tags, from a written
  claims list, <m> problems found and fixed. <After a recapture: and <s> screenshots.>
- Permissions and conditions check: <n> who-can claims checked at the UI gate and the API, and
  the controls the steps use checked for when they're shown and enabled, <m> problems found
  and fixed.
- `./lint-docs.sh`: <result>.

</details>

<record.sh summary output>
```

- Write release names with the repository and version ("Blueprint.Ui 1.12.0"), and other repos'
  PRs as `owner/repo#n`. A bare `#n` links to the docs repo.
- Link every release in the range, not only the target. A skipped release is covered here too,
  and its readers should be able to find this PR.
- After a recapture, the screenshot URLs are pinned to commits. If commits are added after the
  body is written, push them and regenerate the tables so the After images point at the final
  head.
- These repos are public: describe security fixes only as the release notes already do, and
  don't name unfixed issues. Anything marked `(security)` (a question, a finding, a "Not settled"
  or "Noticed" entry) goes to the user in the report, never into the PR.
