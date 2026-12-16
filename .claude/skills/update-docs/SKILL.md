---
name: update-docs
description: Update the Crucible documentation (crucible-docs, the cmu-sei/crucible repo) for an app. Two modes. Release mode documents what changed in app releases since the docs were last updated, has the changes checked by verification subagents, opens one draft docs PR per app guide that links the releases, and flags screenshots the releases made stale (recapturing them with before/after tables when the user asks). Audit mode (`/update-docs <app>`) refreshes a whole guide against the code at the latest releases, with a plan the user approves and a verification subagent. Use whenever the user asks to document a release or version, to open or update a docs PR, to catch the docs up with recent releases, or says the docs for an app are out of date; and from create-releases when the user wants docs PRs for the releases it published.
argument-hint: "<app> | --release [--dry-run] [--to <Repo>=<tag>]... <target>..."
---

# update-docs

The Crucible docs live in `/mnt/data/crucible/crucible-docs` (GitHub `cmu-sei/crucible`, a
MkDocs site): one guide per app at `docs/<app>/index.md` with images in `docs/<app>/img/`, plus
cross-app pages under `docs/roles/`, `docs/install/`, `docs/integrations/` and `docs/tutorials/`.

## Pick the mode

| Mode | Use when | Scope | Ends with |
|---|---|---|---|
| **Release** | the user names a release or version, says the docs are behind recent releases, asks for a docs PR, or create-releases hands off its published releases | only what changed between the release each repo was last documented at and the release being documented | one draft PR per app guide |
| **Audit** | `/update-docs <app>` with no release, or "refresh/review the whole Blueprint guide" | the whole guide, checked against the code at each repository's latest release, with the running app for navigation | approved plan, verified commits on a local branch, no PR |

`/update-docs --release ...` is always release mode. If a request could be either, ask. Then
read the mode's reference and follow it:

- Release mode: [references/release-mode.md](references/release-mode.md)
- Audit mode: [references/audit-mode.md](references/audit-mode.md)

**The skill directory.** `scripts/`, `references/` and `assets/` paths are relative to this
skill's own directory: the "Base directory for this skill" shown when it loads, or the directory
that holds this file. Run the scripts by that absolute path. The briefs say `<skill-dir>`: fill
in the same absolute path, so every subagent reads this copy of the skill. Don't assume the
skill is in `/workspaces/crucible-development`: it may be running from another worktree or
branch, and that checkout may hold a different version.

## Apps and repositories

| App (guide) | Repositories (local clone under `/mnt/data/crucible/`) |
|---|---|
| `alloy` | Alloy.Api (`alloy/alloy.api`), Alloy.Ui (`alloy/alloy.ui`) |
| `blueprint` | Blueprint.Api, Blueprint.Ui (`blueprint/...`) |
| `caster` | Caster.Api, Caster.Ui (`caster/...`) |
| `cite` | CITE.Api, CITE.Ui (`cite/...`) |
| `gallery` | Gallery.Api, Gallery.Ui (`gallery/...`) |
| `player` | Player.Api, Player.Ui, Vm.Api, Vm.Ui, Console.Ui (all under `player/`) |
| `steamfitter` | Steamfitter.Api, Steamfitter.Ui (`steamfitter/...`) |
| `topomojo` | TopoMojo, topomojo-ui (`topomojo/...`) |
| `gameboard` | Gameboard, gameboard-ui (`gameboard/...`) |

`scripts/docs-range.sh` holds this map and accepts the create-releases target names too
(`vm`, `console`, `cite.ui`, ...).

## Rules for both modes

- **Style.** Read the docs repo's `CLAUDE.md` and `style-guide.md` before writing. They cover voice,
  headings, procedures, bold UI names, admonitions and the Oxford comma. Match the guide you're
  editing: its heading depth, step format and field-table layout. Plain ASCII punctuation: no
  smart quotes, and `>` rather than a Unicode angle quote for menu paths.
- **The released code is the truth.** Both modes document the code at a release tag: in release
  mode the release being documented, in audit mode each repository's latest release. Code merged
  after the tag isn't released, even if the running app shows it. Existing docs, Playwright
  tests, PR descriptions and release notes are hints. A statement goes into the docs only when
  the code at the tag backs it. [references/evidence.md](references/evidence.md) says what counts
  as evidence, and every agent in both modes reads it. When the code looks like it doesn't do what
  was intended, document what ships, then ask the maintainers whether the docs or the code should
  change.
- **Screenshots.**
  - Capture at 1920x1080, the theme and framing of the screenshot being replaced. Open the
    same dialog or menu the original shows; view the original with `Read` first.
  - Never ship a capture showing an error toast, a loading spinner, a dev-only banner or real
    people's data. Look at every capture with `Read` before using it.
  - Replace a file under a new versioned name: `name.png` becomes `name-v2.png`, and `name-v2.png`
    becomes `name-v3.png`. Delete the old file and update every reference to it. The new name
    gives readers a fresh image instead of a cached one, and it lets
    `scripts/screenshot_table.py` pair the old and new files for a PR.
  - Alt text says what the image shows, not "Screenshot of".
- **Lint.** `bash lint-docs.sh` in the docs clone (Vale and markdownlint-cli2) must report no
  errors in files you changed. Errors that `main` already has in other files are pre-existing:
  report them, don't fix them in a docs update. Fix the content, not the rules. Touch `.vale.ini`, `.github/styles/` or `.markdownlint-cli2.yaml` only
  when no content fix exists, and say why. Accepted vocabulary goes in
  `.github/styles/config/vocabularies/crucible/accept.txt`.
- **Docs PRs** go through the crucible-pr skill: the PR gate requires its review record. They
  open as drafts. Commit subjects are imperative, one line, with no trailers.
