# Audit Mode

Refresh one whole app guide against the latest release of each of its repositories:
`/update-docs <app>`. It ends with verified commits on a local branch and no PR, and it never
touches the `docs-releases/` markers. Markers record that a release's changes were documented,
and an audit doesn't go through a release's changes.

**Core contract:**

1. **The code at each repository's latest release tag is the truth.** The running app is how you
   find screens and take screenshots, but it runs whatever the clones have checked out, often
   `main`, so it can show features that aren't released. Tests, existing docs and old plans are
   hints.
2. Never implement without a plan the user approved.
3. Verifiers check every changed claim against the code at the tags before you report: an
   accuracy verifier, and a permissions and conditions verifier.
4. Lint reports no errors in files you changed.

## Workflow

```text
1. CONTEXT       latest releases and clone state (docs-range.sh), the app running,
                 the whole guide in your context, a Haiku digest of the tests, any old plan
2. CHECK         every claim in the guide against the code at the tags; the app for
                 navigation and labels; screenshot audit
3. PLAN          plans/<app>-update-plan.md with replacement copy and code citations;
                 the user approves it
4. IMPLEMENT     in a worktree on a local branch; lint; commit
5. VERIFY        Sonnet accuracy and permissions verifiers on the diff; fix or rebut; re-check
6. REPORT        branch, releases checked, findings, questions, unreleased features
```

## Step 1: Context

**1a. Find the releases.** Run `<skill-dir>/scripts/docs-range.sh --ignore-markers <app>` (see SKILL.md for `<skill-dir>`). For each repository it prints the
latest release (its "target") and the local clone's state against that tag. Those tags are what
you document. `--ignore-markers` skips the release-mode markers, so a bad one doesn't hide the releases. Ignore
its baseline lines: they're for release mode.

Note which clones are "ahead of", "behind" or "diverged from" their tag, or DIRTY. For those the
running app isn't the release. Anything you see in it must also be in the code at the tag before
it goes into the docs.

**1b. Check the app is running.** Call `mcp__aspire__list_resources` and check that the app's API
and UI resources are `Running` / `Healthy`. If they aren't, ask the user whether to start them
(with the aspire-orchestration skill, starting only this app in prod UI mode as release mode
step 8 describes, including its check of the user's `Launch` settings) or to audit from the code alone and
skip the screenshot audit.

**1c. Pin the docs base.** Create the worktree now, so the guide you read, the plan you write
and the edits you make all start from the same commit:

```bash
git -C /mnt/data/crucible/crucible-docs fetch origin
git -C /mnt/data/crucible/crucible-docs worktree add --no-track \
  -b docs/<app>-audit-<short>-<tag>[-<short>-<tag>] /tmp/update-docs/<app>-audit/crucible-docs origin/main
```

For example `docs/cite-audit-api-1.14.0-ui-1.14.0`. Keep `/docs/` out of the worktree path: the
docs repo's `no-empty-sections` lint rule applies to any path containing `/docs/`. If the
worktree or branch exists from an earlier audit, ask whether to reuse or remove it. Note the
base commit (`git -C <worktree> rev-parse HEAD`) in the plan's header.

**1d. Read the current guide fully into your context.** Use `Read` on
`/tmp/update-docs/<app>-audit/crucible-docs/docs/<app>/index.md` with no offset. Don't summarize it with a
subagent. You'll write replacement copy that matches its style and cite its line numbers, and a
summary loses that. A guide is typically 1000-2000 lines, which fits.

**1e. Dispatch a Haiku subagent, in parallel with 1d, to digest the tests.** Tests are a hint
source, not something you edit, so a summary is fine:

> Read the Playwright test plan at `/mnt/data/crucible/crucible-tests/<app>/<app>-test-plan.md`
> if present, plus the directory structure of `/mnt/data/crucible/crucible-tests/<app>/tests/`.
> Return a list of feature areas covered and the specific claims each test asserts about the
> running app (button names, tabs, URL routes, statuses, field names). Under 800 words. Do not
> editorialize.

**1f. Read any old plan** at `plans/<app>-update-plan.md` in the docs clone. It's one more hint:
it may describe changes already made.

## Step 2: Check the guide against the code

Read code only at the tags: `git -C <clone> show <tag>:<path>` and
`git -C <clone> grep -n '<term>' <tag>`, never the clone's working tree.

Go through the guide section by section. For each checkable statement (bold UI names, steps,
"can", "can't", "only" and "must", permissions, roles, settings, defaults, and described behavior),
find the code at the tag that decides it, and record matches, doc wrong, or not in the code, with
`<Repo>@<tag>:<path>:<line>`. Judge it by [evidence.md](evidence.md), the same rules the
verifiers apply: where to look besides the app repositories, the logic rather than text that
describes it, the UI gate and the API check for who can do what, and the conditions a reader
will hit. Code that may be unintended goes on the plan's "Docs or code?" list.

Use the app with Playwright to find each screen and confirm what it shows. Set up once with
`mcp__playwright-test__planner_setup_page` (default seed `/mnt/data/crucible/crucible-tests/seed.spec.ts`),
then navigate to the UI URL. Auth is Keycloak at `https://localhost:8443`, `admin` / `admin`.
Prefer `browser_snapshot` (the accessibility tree) to screenshots for checking. When the app and
the code at the tag disagree, the code at the tag wins. If the app shows something the tag doesn't
have, find the commit (`git -C <clone> log --oneline <tag>..HEAD -S '<term>'`) and put it on the
plan's "Unreleased" list. A release-mode run documents it once it ships.

The tour below is for coverage: it's how an audit finds features the guide doesn't mention at
all, which checking the guide's statements can't. Anything you find still has to be in the code
at the tag. Put anything that isn't in the code at the tag on the Unreleased list and move on.

**Minimum coverage per app:**

- Login landing page and top bar.
- Primary navigation: every top-level item.
- The admin section, if there is one: every admin page.
- The detail view of at least one representative object.
- At least one create or edit form (open it; don't save).
- Any URL patterns the docs mention.

Don't run destructive flows (delete, push integrations, launch event) unless the user asked.

### Screenshot audit

Check every `![...](img/...)` reference in the guide.

1. For each one, open the matching view, view the existing image with `Read`, and take a fresh
   `mcp__playwright-test__browser_take_screenshot`. It's stale if elements in it no longer exist,
   new ones are missing from it, labels or wording differ, or the layout or branding changed.
2. **Only capture views the release serves.** That takes every clone the app runs to be clean
   and at its tag, or with 0 files differing from it (step 1a's clone lines), as release mode
   step 8 requires. A view's templates matching the tag isn't enough: its component code, the
   shared UI library and the API also decide what it shows. Otherwise the capture may show
   unreleased behavior. Ask the user once whether to check out the tags in the clean clones that
   need it, as release mode step 8 does, and restore the clones at the end. Clean clones at the
   tag aren't enough either: the running UI may still serve a `dist/` built from `main`. Before
   saving any replacement, rebuild every UI you'll capture (delete its `dist/` and restart its
   resource, release mode step 8.3), whether or not you changed its checkout. If you can't,
   list those screenshots as stale but not recaptured.
3. Save a replacement to `/mnt/data/crucible/crucible-docs/plans/img/<app>/<same-filename>.png`.
   The per-app folder matters: other guides have images with the same names.
   Match the original's framing: 1920x1080, the same view, the same dialogs or menus open.
4. Don't overwrite anything in `docs/<app>/img/`. Replacements stay in `plans/img/<app>/` until the
   plan is approved.

Flag references to images that don't exist.

## Step 3: Plan

Write `/mnt/data/crucible/crucible-docs/plans/<app>-update-plan.md` (`plans/` is gitignored;
create it if missing). The plan must contain:

1. **Header:** target file, the docs base commit from step 1c, the release checked for each
   repository, and the clone state from step 1a.
2. **Executive summary:** 3-6 bullets of change.
3. **Section-by-section edits.** For each one: the line numbers or heading, the replacement copy
   (not "update X"), and why, with the code citation at the tag.
4. **Screenshot updates:** each stale image, its section, why it's stale, and the replacement's
   path under `plans/img/<app>/` (or "not recaptured: view differs from the tag"). Broken image
   references too.
5. **Docs or code?:** places where the code may not do what was intended, with citations for
   both sides.
6. **Unreleased:** what the running app or `main` has that the tags don't, with the commit.
7. **Flagged for verification:** claims you couldn't confirm.
8. **Execution checklist:** every concrete edit, including "Replace `img/<file>.png` with
   `plans/img/<app>/<file>.png`".
9. **Out of scope:** what's deliberately left alone.

When an old plan exists, check every section of it again. Keep what's still valid, drop what's
already done, add what's newly out of date. The new plan is a full rewrite, not a diff.

Before drafting copy, skim 2-3 finished sections of the guide for its heading depth, step style,
field tables and admonition style.

Give the user the plan path and a one-paragraph summary, and ask for approval before step 4.

## Step 4: Implement

After approval, edit in the worktree from step 1c, at the base the plan was written against.
Don't rebase it onto a newer `origin/main` first: if you must, check the sections the plan
touches again before applying it. The user's own clone stays as it is.

Apply the plan yourself with `Edit`: you have the guide in context, and the plan has the copy.
Work through the execution checklist in order and change nothing the plan doesn't. For each
approved screenshot, copy it from `plans/img/<app>/` into `docs/<app>/img/` under the next versioned
name (`name.png` becomes `name-v2.png`, `name-v2.png` becomes `name-v3.png`), delete the old file,
and update every link that resolves to it: `img/<name>` in `docs/<app>/`, `../<app>/img/<name>`
elsewhere. Other guides often have their own image with the same name; leave their links alone.

Run `bash lint-docs.sh` in the worktree. Fix errors in files you changed by editing the content.
Errors `origin/main` already has in other files are pre-existing: report them. Touch `.vale.ini`
or `.markdownlint-cli2.yaml` only when no content fix exists, and tell the user why.

Commit: imperative one-line subjects, no trailers. Don't push.

## Step 5: Verify

Spawn an **accuracy verifier** with `model: "sonnet"` and the accuracy verifier brief from
[verifier-briefs.md](verifier-briefs.md). Fill in the shared block for an audit (each repository
as `<Repo>: <tag>`, "audit, whole guide"), the worktree, the base commit from step 1c, your
commit, the scope "text: the whole diff" and the claims file `/tmp/update-docs/<app>-audit/claims-1.md`.
For a diff that adds more than about 300 lines, split it by heading across up to 3 verifiers. If
you replaced screenshots, add one verifier with the scope "screenshots only". Alongside them,
spawn a **permissions and conditions verifier** (same file, `model: "sonnet"`) over the whole
diff, with the claims file `/tmp/update-docs/<app>-audit/gates-1.md`. Don't give
verifiers your plan or your reasoning: a verifier handed someone's conclusions tends to agree.

For each finding, check it against the code at the tag, then fix it (commit, re-run lint) or
rebut it with a citation. QUESTION findings go on the "Docs or code?" list, and the docs still
have to describe what ships. Resume each verifier that raised a fixed finding with `SendMessage`
to confirm. Two rounds at most; what's still disputed goes in the report as "Not settled", with
both positions.

## Step 6: Report

- The branch, its worktree, and its commits.
- The release checked for each repository.
- Docs changes, by heading.
- Screenshots replaced, and stale ones not recaptured.
- Verifier results: claims checked, findings fixed, rebutted, not settled.
- **Docs or code?** questions for the maintainers. Name the ones that would let someone past a
  permission or expose data separately, and say they shouldn't go in a public PR.
- **Unreleased:** what's on `main` but not in a release, for a release-mode run later.

Leave the plan in `plans/`. If the user wants a PR, use the crucible-pr skill, as a draft, with
the "Docs or code?" list in the body (minus the security ones). Before pushing, check the PR
title, the final body (Risk & Review included) and every commit's message and patch
(`git log -p --format='%H%n%B' origin/main..HEAD`) for anything about those security gaps, and
squash or reword unpushed commits that mention one: a pushed commit stays public.

## Typical discrepancies

| Symptom | Usual cause |
| --- | --- |
| Doc references buttons that don't exist | UI was refactored; doc wasn't updated |
| Doc missing entire sections or tabs | Features added without a doc update |
| Doc uses outdated terminology | A rename happened (e.g. "Role" to "Duty") |
| App shows a feature the code at the tag doesn't have | The clone is ahead of the release |
| Doc says "only X can"; the API also lets Y | The doc was written from the UI or `Permissions.md` |
| A hint in the UI agrees with the doc, but the logic doesn't | The hint is wrong too; ask in "Docs or code?" |
| Screenshot shows missing tabs or old branding | UI refactor since the last capture |

## Common mistakes

- **Documenting what the running app shows.** It runs the clones' checkouts, not the release.
  Check the code at the tag.
- **Implementing without an approved plan.**
- **Trusting tests, hints or `Permissions.md`.** They drift too. The logic at the tag wins.
- **Skipping "obvious" sections.** Every section gets its claims checked.
- **Loosening lint rules** to avoid fixing content.
- **Not rewriting a stale plan.** Old plans may describe changes already made.

## Red flags: stop and re-check

- About to write a statement with no `<Repo>@<tag>:<path>:<line>` behind it.
- About to cite a tooltip or `Permissions.md` as evidence of behavior.
- About to describe who can do something after checking only the UI or only the API.
- About to edit `.vale.ini` to silence an error.
- About to skip lint because "it was probably fine".

## Files this mode produces

```text
/mnt/data/crucible/crucible-docs/plans/      gitignored, in the user's clone
  <app>-update-plan.md                       the plan
  img/<filename>.png                         proposed screenshot replacements
/tmp/update-docs/<app>-audit/
  crucible-docs/                             worktree on docs/<app>-audit-..., commits not pushed
  claims-<n>.md                              the verifiers' claims lists
```
