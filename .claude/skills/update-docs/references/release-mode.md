# Release Mode

Document what changed in app releases: one draft docs PR per app guide, covering every release
since that guide was last documented, checked by verification subagents, and linking every
release it documents. Screenshots the releases probably made stale are flagged in the PR and the
report, and recaptured only when the user asks.

**Arguments:** targets as `scripts/docs-range.sh` takes them (`blueprint`, `cite.ui`, `vm`, `all`,
or a repository name), and `--to <Repo>=<tag>` to document a specific release instead of the
latest. create-releases passes one `--to` per release it published. `--dry-run` does everything
except push and open PRs (see step 6).

## How the work is split

You (the session running this skill) orchestrate. Subagents can't ask the user anything, so every
decision that needs the user happens in steps 1 and 2, before any subagent starts. After that,
each guide gets these agents, with briefs in this directory:

| Role | Model | Does | Brief |
|---|---|---|---|
| Writer | your own model | researches the releases, edits the docs, flags stale screenshots, fixes findings, opens the PR | [writer-brief.md](writer-brief.md) |
| Coverage verifier | `sonnet` | lists the releases' user-visible changes on its own, then checks the docs cover them | [verifier-briefs.md](verifier-briefs.md) |
| Accuracy verifier | `sonnet` | checks every changed claim against the code at the tag, from a written claims list | [verifier-briefs.md](verifier-briefs.md) |
| Permissions and conditions verifier | `sonnet` | checks who-can claims at both the UI gate and the API, and when each control the docs use is shown and enabled | [verifier-briefs.md](verifier-briefs.md) |
| Capturer | `sonnet` | only when the user asks to recapture: takes the flagged screenshots and swaps them in | [capturer-brief.md](capturer-brief.md) |

Why it's split this way:

- **The writer's judgment is the product,** so it runs on your model and does its own research.
  It has to stand behind every statement, so a separate researcher only makes it check the same
  code twice. That was tried and cost more.
- **Verification is independent.** No verifier sees the writer's reasoning, only the code and the
  docs diff, so a miss in one doesn't carry into the check. The coverage verifier lists the
  release's changes while the writer works, so verification adds little time at the end.
- **Why permissions and conditions get their own verifier.** Reviewers of docs PRs most often
  catch claims that hold at one layer only ("any signed-in user can", when the UI hides the
  page) and steps that leave out when a control is hidden or disabled. Checking those means
  following each condition through the template and the API, and in testing an accuracy
  verifier given these rows as well left them unchecked. A separate verifier with only these
  rows checks them.
- **Why verifiers aren't on Haiku.** In a test with 8 errors planted in a real docs diff, Haiku
  verifiers caught 2 or 3, with or without a claims list, and marked some of the wrong claims
  as verified. Sonnet with the claims list caught 6 and 8. A verifier is only worth running if
  it catches errors, and a Sonnet pass costs about a dollar.
- **Screenshots wait for the user.** Capturing means a running app at the release tags, clean
  demo data and careful framing. It was the slowest and most expensive part of a run, and it
  often needs a person's eye anyway. Flagging the stale ones costs almost nothing.

Writers and verifiers are long-lived: you continue each one with `SendMessage`, so it keeps its
context. Every agent runs in the background and notifies you when it's done. Don't schedule
wakeups, check-ins or polling loops while you wait: a pending wakeup keeps the session open after
the work is finished.

Keep your own context light. You pass findings between agents and decide disputes, so you don't
need to read the release diffs or view images yourself.

## Markers: `docs-releases/<app>.json`

Each guide has a marker file at the docs repo root, outside `docs/`, so MkDocs doesn't publish it.
It maps each repository to the release the guide was last documented for:

```json
{
  "Blueprint.Api": "1.10.0",
  "Blueprint.Ui": "1.12.0"
}
```

A docs PR updates its guide's marker on the same branch as the docs, so the marker on `origin/main`
moves only when documentation actually merges. If a release is never documented, or its docs PR
is closed, the next run still starts from the last documented release and covers the skipped
ones. There's one file per guide because a release run can open several docs PRs at once, and
separate files don't conflict. The marker records the text being current for that release.
Stale screenshots flagged in the PR don't hold it back.

When a guide has no relevant changes, and no screenshots the releases made stale, don't open a
PR just to move the marker. The next run
reviews that range again, which costs little. Say so in the report.

## 1. Range

Run `<skill-dir>/scripts/docs-range.sh <targets> [--to ...]` (see SKILL.md for `<skill-dir>`). For each guide it prints the marker on
`origin/main`, each repository's documented release, the target release and the releases in
between, the local clone's state against the target tag, and open docs PRs touching the guide.
It exits 3 when it printed an ERROR. Read those lines: rerun for a failed GitHub call or fetch,
and fix the marker or the `--to` pin for one that names something that isn't a published release.
A guide whose status is ERROR isn't up to date; decide nothing about it until the error is gone.

Drop repositories that are up to date, and guides with nothing left. For each guide you keep,
the script also prints its **companions** (`companion <Repo>: <tag>`): the guide's
repositories with nothing to document in this run (not targeted, or up to date), at the highest
application release published by the time the newest target came out, or at the release the
marker already documents for them when that's newer, with each clone's state (the script
fetches their tags). They aren't documented, but the writer and
verifiers read them to check the other layer: a UI release's who-can claims also depend on its
API. Pass them to every agent as printed. Show the user a short table
of guide, repository, documented release, target, releases in range, and open docs PRs. This
table is information, not a question.

## 2. Settle what the user must decide

Ask once, with AskUserQuestion, combining what applies:

- **Baseline for a repository with no marker** (`NEEDS-BASELINE`). Recommend the release just
  before the target (the script prints it), so this run documents only the target release.
  From create-releases, that's the "last release" its survey showed. Let the user name an older
  release if the docs are known to be further behind.
- **An open `[RELEASE-MODE]` docs PR for the same guide** (it edits the guide's marker). If it's
  a draft, recommend updating that PR: the writer works on its branch, extends it to the new target, and refreshes
  the description. A second PR would conflict on the marker and the same sections. If the user
  agrees, read the marker on that PR's branch. Add each of its entries as a `--to <Repo>=<tag>`
  pin, unless this run targets a newer release of that repository, and rerun `docs-range.sh`.
  Ranges start from the marker on `origin/main`, so the result covers the draft's releases and
  the new ones together, and the PR keeps its links to both. A repository the draft documents
  but `origin/main` has no marker for comes back NEEDS-BASELINE: take its baseline from the
  draft body's Range line (`<Repo>: <documented> -> <target>`) without asking again, so the
  draft's earlier releases stay in scope. Only extend a branch in `cmu-sei/crucible` (check that
  `gh pr view <n> --repo cmu-sei/crucible --json headRepository,headRepositoryOwner` gives
  `cmu-sei/crucible`); for a PR from a fork, recommend a new PR instead. If the PR is ready for
  review, its reviewers may already be reading it: ask whether to return it to draft
  (`gh pr ready <n> --undo`) before extending it, or to wait until it merges.
- **Leftovers from an earlier run** of the same guide. A dry run, or an interrupted run, keeps
  its worktree, branch and scratch files under `/tmp/update-docs/<app>/`. Check the worktree for
  uncommitted changes (`git -C <path> status --porcelain`) and the branch for commits that no PR
  holds. If there's either, ask whether to delete them. If the user keeps them, move the
  leftover aside before step 3: `mkdir -p /tmp/update-docs/<app>-kept-<n>`, `git -C
  /mnt/data/crucible/crucible-docs worktree move <path> /tmp/update-docs/<app>-kept-<n>/crucible-docs`,
  then move the scratch files there too, and tell the user where it is. A kept branch also means
  this run uses a new branch name with a `-2` (or next free) suffix. A kept leftover on an
  existing PR's branch can't be renamed, and step 3 needs that branch: detach the kept worktree
  (`git -C <kept path> checkout --detach`, which keeps its uncommitted changes) and tell the user
  its changes aren't on the branch any more. Otherwise remove the leftover without asking.

Other people's open PRs that touch the guide aren't a question. Pass them to the writer, which
still documents every change in the range on its own branch, even one another PR also covers.
This PR moves the marker past those releases, so leaving a change to a PR that might close
unmerged would lose it for good. The PR body lists the overlap so the authors can coordinate.

## 3. Start each guide

Start each guide clean. If `/tmp/update-docs/<app>/` exists, remove its worktree
(`git -C /mnt/data/crucible/crucible-docs worktree remove <path>`, adding `--force` only when
step 2 settled that its uncommitted changes can go) and its branch as step 2 settled, then
delete the directory. Anything the user kept was already moved aside in step 2. Stale `questions.md` or `screenshots.md` entries would
otherwise end up in the new PR.

For each guide, create its worktree from the latest `origin/main`, on a new branch that doesn't
track it, so a push can't land on `main`. Step 1 read the marker from an earlier `origin/main`.
After the fetch below, compare `git show origin/main:docs-releases/<app>.json` with the marker
step 1 printed; if it moved (another docs PR merged), rerun step 1 for that guide before going
on, so the range starts where the docs now are. Name the branch after what it documents, so it's
unique and readable: `docs/<app>-` followed by each repository's short name and target, for
example `docs/player-api-3.10.0-ui-3.7.0` or `docs/player-vm-ui-3.10.1`.

```bash
git -C /mnt/data/crucible/crucible-docs fetch origin
git -C /mnt/data/crucible/crucible-docs worktree add --no-track \
  -b <branch> /tmp/update-docs/<app>/crucible-docs origin/main
```

Keep `/docs/` out of the worktree path. The docs repo's `no-empty-sections` lint rule applies to
any file whose path contains `/docs/`, so a worktree at `.../<app>/docs` makes it flag
`README.md` and `CLAUDE.md`. When step 2 chose to update an open release-mode PR, check out that
PR's branch in the worktree instead: `git fetch origin <pr-branch>`, then
`git worktree add <path> <pr-branch>`. If a local branch of that name already exists and isn't
the same commit as `origin/<pr-branch>`, ask before using either.
Then the base for the writer and verifiers is that branch's merge-base with `origin/main`, not
`origin/main` itself. Pass the PR number to the writer.

Save step 1's output for the guide (its repository, target and companion lines, as last run) to
`/tmp/update-docs/<app>/range.txt`. Recapture (step 8) checks the clones against those tags, so
it serves what the verifiers checked even after the marker moves.

Then, in one turn and for every guide, spawn:

- the **writer**, with [writer-brief.md](writer-brief.md) filled in;
- the **coverage verifier, phase A**: it lists the releases' user-visible changes from the code,
  without the docs. Its brief is in [verifier-briefs.md](verifier-briefs.md).

## 4. Verify

When a writer reports with a commit, start all three of these in one turn:

- the **accuracy verifier**, pinned to the writer's commit. For a diff that adds more than about
  300 lines, split it by heading across up to 3 verifiers.
- the **permissions and conditions verifier**, pinned to the same commit, over the whole diff;
- **phase B of the coverage verifier**: `SendMessage` it the worktree and the writer's commit.

Give every verifier the guide's companions as well as its releases.

When a writer reports that there's nothing to document, it has committed nothing. Still run
phase B, with the base SHA as the commit, so that "nothing to document" gets checked too.

## 5. Reconcile and fix

For each guide, merge the verifier findings:

- **Out of scope:** drop findings about text the branch didn't change and the release didn't
  affect. Docs that were already wrong outside the release's scope stay out of scope. Keep them as
  a "Noticed, out of scope" list for the PR body.
- **Coverage gaps:** compare them with the writer's `skip` decisions. Decide from the evidence;
  don't just take one side's word. When the release did change what a gap describes, it gets
  documented. A wrong suggested location or a section the guide doesn't have yet isn't a reason
  to skip it: document it in the right place, and add a short section if one is needed. Skip a
  gap only when the release didn't change the behavior, or users can't see it.
- **Stale screenshots** a verifier names that the writer didn't flag go onto the writer's list.
  If the writer committed nothing, send it back to add them to `screenshots.md`, update the
  marker, lint, and commit, so there's a branch to open the PR from.
- **Questions** (code that may be unintended) go to the writer for `questions.md` and the PR's
  "Docs or code?" section. The docs still have to describe what ships, so a QUESTION that also
  shows the docs are wrong gets fixed like any other finding.
- **Security gaps.** Everything about a `(security)` gap stays out of the PR: the question, any
  WRONG or other finding that cites the same code, and any "Not settled" or "Noticed" entry about
  it. Give them to the user in your report instead. Tell the writer which of its text touches a
  `(security)` gap (the lines or the claim, not the gap's details), so it removes that text and
  squashes it out of its history in phase 3a. Step 6 checks the branch and the body for them
  before anything is pushed.
- Send the rest to the writer with `SendMessage`. It fixes each one or rebuts it with evidence
  from the code at the tag.

Once the fixes are committed, resume each verifier that raised a fixed finding with `SendMessage`
to confirm the fix. Two rounds at most. Whatever is still disputed goes into the PR's Technical
details as "Not settled", with both positions, and into your report (security gaps into the
report only).

## 6. Open the PRs

Tell each writer to prepare its PR (phase 3a of its brief). Without pushing, it runs the
crucible-pr skill's review and writes the final body from [pr-body.md](pr-body.md), including
the list of screenshots that may need recapturing and the Risk & Review section, to
`/tmp/update-docs/<app>/pr-body.md`. Writers do this in parallel.

When a writer reports, check two things before anything is public.

- **Docs changed after the verifiers.** crucible-pr's review can change the docs: a simplify
  edit, a review fix. Diff the commit the verifiers last confirmed with HEAD (`git -C <worktree>
  diff <verified sha> HEAD -- docs`). If any docs text changed, resume the accuracy and
  permissions verifiers on that diff, and send their findings back to the writer as in step 5.
- **Anything that would disclose a `(security)` gap.** Read the PR title and the body file it
  reports, and every commit that isn't pushed yet, message and patch:
  `git -C <worktree> log -p --format='%H%n%B' <pushed>..HEAD`, where `<pushed>` is `<base>`
  for a new branch and `origin/<branch>` for an existing PR. A gap written in one commit and
  removed in the next is still in the history. If anything would disclose a gap, send the
  writer back to remove it (rewording or squashing unpushed commits).

Either kind of send-back moves HEAD past what crucible-pr reviewed and scored, so the writer
then brings its review record up to the new HEAD and rewrites the body (phase 3a, "After a
send-back"). Check the new title, body and history again. Then tell it to push and open the PR
(phase 3b), with the title you checked.

With `--dry-run`, writers don't push and don't run crucible-pr. Each one writes its PR body to
`/tmp/update-docs/<app>/pr-body.md` and keeps its branch local.

## 7. Report, and offer to recapture

End with:

- a table of each guide: PR link (or dry-run body path), releases documented, docs sections
  changed, screenshots flagged, questions, and verifier results (findings, fixed, rebutted, not
  settled);
- the screenshots that may need recapturing, per guide: file, section, and what changed in
  the view;
- guides with nothing to document, and a note that their marker didn't move, so the next run
  reviews that range again;
- the "Docs or code?" questions per guide, and separately any marked `(security)`, which are
  in no PR;
- the "Noticed, out of scope" lists, briefly, as candidates for an audit-mode run.

Then, if any screenshots were flagged and this isn't a dry run, ask with AskUserQuestion whether
to recapture them now:
all of them, the ones the user picks, or none. None leaves them as the PR says, for a person
to recapture later. Remove the docs worktrees with `git worktree remove` once their branches
are pushed, unless the user wants a recapture, which needs them. Keep them for a dry run.

## 8. Recapture (only when the user asks)

1. **The clones must serve the release.** That means every repository the app runs, not only
   the ones this run documents: the documented ones at their target tag, the companions at the
   tag step 1 printed for them, the same releases the verifiers checked. Take those tags from
   `/tmp/update-docs/<app>/range.txt` (step 3), not from a new `docs-range.sh` run: once the PR
   merges, the marker equals the targets, and a rerun would print no companions. If the file is
   gone, ask the user for the tags rather than guessing. For each clone (paths in SKILL.md), run
   `git -C <clone> fetch origin --tags`, `git -C <clone> status --porcelain
   --untracked-files=normal` and `git -C <clone> diff --name-only <tag> HEAD`. A clone is ready
   only when both print nothing: clean, and serving the tag. Otherwise the app would show
   something other than the release. A DIRTY clone serves its uncommitted changes, so it isn't
   ready, even at the tag. A companion printed as `none` has no release to run: tell the user
   its views may show unreleased code, and leave the shots that depend on it flagged unless the
   user says to go ahead. Changing a clone's checkout changes the user's working
   tree, so ask before checking out the tag, detached, in the clean clones that need it. Never
   stash, reset or discard anyone's changes. Note each clone's original branch, and restore it
   at the end.
2. **Aspire must be running** with the guide's API and UI resources healthy (the Aspire MCP
   `list_resources` tool or `aspire describe`). Start or restart it with the aspire-orchestration
   skill. Launch the guide's app in prod UI mode, and only that app: set
   `Launch__AddAllApplications=false` and `Launch__Prod__0=<App>` (for example
   `Launch__Prod__0=Cite`) in the environment of `aspire start`. That leaves the user's
   appsettings alone. Don't use `Launch__<App>=true`: it starts the UI in dev mode (`npm start`),
   which doesn't reinstall packages for the tag's lockfile and may link the user's local
   Crucible.Common.Ui build (`Launch:LinkCommonUI`). The AppHost checks the app's own
   `Launch:<App>` flag first and the `Launch:Dev` list next, both ahead of `Launch:Prod`, and the
   override replaces only the first `Launch:Prod` entry. So before starting, read `Launch` in
   `Crucible.AppHost/appsettings.Development.json` and the environment (`Launch__*`). If the app
   is in `Dev`, its flag is set, or other apps are listed, tell the user and ask how to proceed.
   Some views show another app's data: Gameboard's challenge search comes from TopoMojo, and
   Alloy's event templates show Player, Caster and Steamfitter items. When a flagged shot needs
   another app, start that one too (`Launch__Prod__1=<Other>`), from a clean clone at its latest
   release, and check its clone the same way. If it can't run, leave those shots flagged rather
   than capture an empty view.
   After the start, check the UI really is in prod mode: in `aspire describe` it's an executable
   running `bash` whose command ends in `npx serve`, and its console log ends with serve's
   `Accepting connections`. Dev mode shows `ng serve` and the Angular dev server instead.
3. **Rebuild every UI you'll capture,** whoever changed its checkout and when: delete its `dist/`
   directory and restart its resource. In the default prod UI mode, Aspire serves the built
   `dist/browser` and doesn't rebuild just because the checkout changed, so a clean clone at
   the tag can still serve a build of `main`. With `dist/` gone, prod mode runs `npm install`
   and builds again, against the library versions the tag pins. Wait for healthy resources
   with `aspire wait <resource>`.
4. Spawn one **capturer** per guide, with [capturer-brief.md](capturer-brief.md), the UI URL and
   the writer's flagged list. It captures with `scripts/capture.mjs`, swaps the images in under
   versioned names, and commits.
5. Spawn an **accuracy verifier** with the scope "screenshots only" for the images it committed.
   Send problems back to the capturer.
6. Check the capturer's commits before anything is pushed, as step 6 does for the writer's:
   `git -C <worktree> log -p --format='%H%n%B' origin/<branch>..HEAD` for every message and
   patch, and view each new image with `Read`. They should only swap images under
   `docs/<app>/img/` and the links to them, and no message, link text or image may disclose a
   `(security)` gap. Then tell the writer
   to push and refresh the PR body (phase 4 of its brief): the Screenshots section becomes
   before/after tables from `scripts/screenshot_table.py`, keeping any flagged screenshots that
   weren't recaptured, and the Risk & Review header notes the later commits weren't reviewed.
7. Put each clone you checked out back on its original branch, and restart those resources.
   First run `git -C <clone> status --porcelain` in each one. Prod mode's `npm install` can
   rewrite a tracked `package-lock.json` at the tag, and the checkout then refuses to switch
   branches. Those changes came from the build, not the user: say so, and ask before discarding
   them with `git -C <clone> checkout -- <file>`. Never discard anything else.

## Pitfalls

- **Documenting `main` instead of the release.** Code merged after the target tag isn't released.
  Every agent reads the code at the tag (`git show <tag>:<path>`, `git grep <term> <tag>`), not the
  clone's working tree.
- **One PR per release instead of per guide.** API and UI releases for the same app change the
  same page. One PR per guide links all its releases and avoids conflicts.
- **Lint errors that were already there.** `lint-docs.sh` can fail on `main` itself. The branch
  must add no errors: every error in a file it changed gets fixed, and errors that `origin/main`
  already has in files the branch didn't touch are reported, not fixed.
- **Agents sharing a browser.** The Playwright MCP server is one browser that every agent shares.
  Capturers use `scripts/capture.mjs`, which starts its own.
- **Pushing.** `git push` over HTTPS has no stored credentials. Push with
  `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push -u origin <branch>`.
