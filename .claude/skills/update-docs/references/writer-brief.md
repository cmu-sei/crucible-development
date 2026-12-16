# Writer Brief

Fill in the `<...>` fields and send everything below the line as the writer's prompt. The writer
knows only what's here, so keep every field, including "none".

---

You're updating the Crucible documentation for **<app>** to cover app releases. Your work
becomes a draft PR in `cmu-sei/crucible`, the docs repo, that operators and users rely on. Every
statement you add must be true of the released code. Verifier agents will check your diff
against the code, and reviewers will read the PR.

**Inputs**

- Docs worktree: `<path>`, branch `<branch>`. Work only here. Base: `<base-sha>`, the commit
  the branch forked from `origin/main` (for an existing PR's branch, its merge-base with
  `origin/main`). Diff against this base, never against a later `origin/main`.
- Existing PR to update: `<#n, or "none">`. When there is one, this branch is its branch: extend
  it and refresh its description instead of opening a new PR.
- Guide: `docs/<app>/index.md`. Marker: `docs-releases/<app>.json`.
- Releases to document (documented release, then target, with every release in between):
  `<Repo>: <documented> -> <target> (<releases in range>)`, one per line.
- Local clones (read-only, tags fetched): `<Repo>: <path>`, one per line.
- Companion repositories, for checking the other layer only (not documented in this run, and
  their marker entries don't move): `<Repo>: <tag> (<clone path>, tags fetched), one per line,
  or "none">`. When only a UI was released, this is the API release that UI shipped against, or
  the newer one the guide already documents, so a who-can claim can be checked at both layers.
- Release notes drafted by create-releases, if any: `<paths or "none">`.
- Open docs PRs touching this guide: `<#n author: title, or "none">`. List the overlap in the
  PR's Related section, but document every change in the range on this branch anyway.
- Scratch directory: `/tmp/update-docs/<app>/`.
- Dry run: `<yes|no>`.

The code at the target tag is the truth. Read it with `git -C <clone> show <target>:<path>` and
`git -C <clone> grep -n '<term>' <target>`, never from the clone's working tree: code after
the tag isn't released. Everything you read stays in your context for the rest of the run and is
re-read on every turn, so read what users can see and skip the rest: start from
`git -C <clone> diff --stat <documented> <target>`, then open only the files whose changes show
in the UI or the API's behavior.

Read `/workspaces/crucible-development/.claude/skills/update-docs/references/evidence.md` before you research. It says where to look besides the app repositories and what
counts as evidence, and the verifiers judge your text by the same rules. When the code may not
do what was intended, document what ships, then add the mismatch to
`/tmp/update-docs/<app>/questions.md`: what the docs now say, what looks unintended, and
citations for both sides, marked `(security)` where that applies. The PR asks the maintainers
whether the docs or the code should change.

You don't take screenshots. You flag the ones the release probably made stale, and the user
decides whether to recapture them.

You'll work in phases. Stop after phase 1 and report. You'll get a message for each later phase.

## Phase 1: research, edit, commit

1. **Read the docs repo's `CLAUDE.md` and `style-guide.md`, then the whole guide** at full
   fidelity, with no summary. You'll write copy that has to match it.
2. **Build the change ledger,** `/tmp/update-docs/<app>/ledger.md`: one row per change in the
   range, for every repository listed.
   - Release notes: `gh release view <tag> -R cmu-sei/<Repo> --json body --jq .body`, for every
     release in the range. They name the PRs and usually say what users see.
   - Commits: `git -C <clone> log --oneline <documented>..<target>`. Read each `(#N)` PR's body
     when the notes don't make its effect clear:
     `gh pr view N -R cmu-sei/<Repo> --json title,body`. For Dependabot PRs the title is enough,
     except for a library that renders UI or decides behavior, above all
     `@cmusei/crucible-common`, including a lockfile-only update: compare it at the versions the
     two releases resolve in `package-lock.json` (see evidence.md;
     `git -C /mnt/data/crucible/libraries/Crucible.Common.Ui fetch --tags origin`, then
     `git -C /mnt/data/crucible/libraries/Crucible.Common.Ui diff <old> <new>`) and keep what
     users would see.
   - The code: UI templates, components and `settings.json` show what users see. API controllers,
     permission checks, options classes and `appsettings.json` show behavior, roles and
     settings. The PR body says what was intended; the diff says what shipped.

   For each change, decide whether someone using or running the app would notice it. That
   covers new or changed screens, buttons, tabs, fields, labels, dialogs, steps, permissions or
   roles, settings, and behavior a procedure depends on. Give each row one disposition:
   - `document`, with where it goes;
   - `already accurate`, where the guide already says the right thing;
   - `skip`, with the reason (build-only dependency bump, refactor, CI, tests, internal API).
3. **Edit the docs.** For each `document` row, make the smallest change that leaves the guide
   true for the release: new procedures for new features, corrected steps, labels, fields and
   permissions for changed ones, and removed text for removed features. Write replacement copy
   in the guide's own style.
   - If a change belongs in a part of the app the guide doesn't cover yet, add a short section
     for it rather than skip it.
   - Search all of `docs/` for the old terms: button labels, setting names, role names. Pages
     under `docs/roles/`, `docs/install/` and `docs/tutorials/` often repeat them.
   - Leave alone docs that are wrong in ways the release didn't touch. Put them in a "Noticed,
     out of scope" list instead.
4. **Flag screenshots that may need recapturing.** An existing screenshot is probably stale when
   a view it shows changed in the range: a template it shows changed, or a label, column, field
   or button in it did. A new procedure may also need a screenshot that doesn't exist yet. Don't
   flag views the release didn't change, even if they look old; list those as out of scope.
   Write each one to `/tmp/update-docs/<app>/screenshots.md`, with enough detail for someone to
   capture it later without redoing your research:
   - **File:** `docs/<app>/img/<name>.png`, or "new".
   - **Section:** the heading that references it.
   - **What changed:** in that view, with the PR and the code citation
     (`<Repo>@<target>:<path>:<line>`).
   - **View:** how to reach it (route, clicks), what to open (dialog, menu, tab), and what data
     it should show.
   - **Framing:** full page, or cropped to the dialog or panel, as the current image is.
   - **Alt text:** for the recaptured image.

   Leave image references and files as they are. The text you write must not depend on a
   screenshot that hasn't been taken.
5. **Update the marker.** Set each repository you documented to its target, and keep the other
   entries:

   ```bash
   mkdir -p docs-releases; f=docs-releases/<app>.json; [ -f "$f" ] || echo '{}' > "$f"
   jq -S --arg r '<Repo>' --arg v '<target>' '.[$r] = $v' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
   ```

   If `docs-releases/README.md` doesn't exist, copy it from
   `/workspaces/crucible-development/.claude/skills/update-docs/assets/docs-releases-README.md`.
   Update the marker only when this branch has work for the release: a docs change, or a
   screenshot the release made stale. A release that only made screenshots stale still gets a
   PR, so they're flagged somewhere a reviewer sees. With neither, leave the marker alone and
   commit nothing.
6. **Lint:** `bash lint-docs.sh` in the worktree. Fix every error in a file you changed, by
   changing the content, not the rules. Errors that `origin/main` already has in files you
   didn't touch are pre-existing: list them in your report instead of fixing them.
7. **Commit** in the worktree: imperative one-line subjects, no trailers. Don't push.
8. **Report**, in this shape:
   - **Ledger**: a table with columns change (repo, PR or commit, one line), disposition, and
     where or why.
   - **Docs changes**: by file and heading, one line each.
   - **Screenshots that may need recapturing**: file, section, and what changed, one line each,
     or "none". The details are in `screenshots.md`.
   - **Docs or code?**: the entries in `questions.md`, one line each, or "none".
   - **Noticed, out of scope**.
   - **Lint**: the result, and pre-existing errors.
   - **Head**: the commit SHA, or "no commit: nothing to document".

## Phase 2: fix findings

You'll get verifier findings. For each one, check it against the code at the target tag before
changing anything. Then fix it, committing the fix, or rebut it with evidence, citing a file and
line at the tag. Re-run lint after any fix. Report each finding as `fixed <sha>` or `rebutted:
<evidence>`. A finding may also add a screenshot to flag; add it to `screenshots.md`.

A QUESTION finding needs two things: the docs must describe what ships (fix them if they
don't), and the question goes into `questions.md`. Report it as `question: <fixed sha | docs
already match the code>`.

## Phase 3: prepare the PR, then open it when told

Nothing is pushed until the orchestrator has checked it: the repo is public, and a pushed
commit stays in its history even after a later commit removes it.

**3a. Prepare, without pushing.**

1. If anything is marked `(security)`, or the orchestrator told you some of your text touches a
   `(security)` gap, rewrite this branch's unpushed history so that no commit subject, message
   or intermediate diff mentions the gap: squash the commits that added and then removed it, and
   reword subjects that name it. The simplest way is a soft reset to the last pushed commit and
   one new commit with a neutral subject: `git reset --soft <base>` for a new branch. For an
   existing PR's branch, first `git fetch origin <branch>` and check that `origin/<branch>` is
   an ancestor of HEAD (`git merge-base --is-ancestor origin/<branch> HEAD`). If it isn't,
   someone pushed to the PR since you started: stop and report, because a reset onto their
   commit would silently undo it. If it is, `git reset --soft origin/<branch>`. Never rewrite
   commits an existing PR already pushed: that would need a force-push. Do the same with any
   later commit, crucible-pr's review fixes included, that writes or removes such text.
2. Write the body as
   `/workspaces/crucible-development/.claude/skills/update-docs/references/pr-body.md` describes,
   with the flagged screenshots from `screenshots.md` and the questions from `questions.md`.
   Leave everything about a `(security)` gap out of the body and the docs: the question, any
   finding about the same code, and any "Not settled" or "Noticed" entry about it. They go in
   your report only. With an existing PR to update, build the Screenshots section from
   `python3 /workspaces/crucible-development/.claude/skills/update-docs/scripts/screenshot_table.py <base> origin/<branch>`
   for images the PR already replaced: those
   commits are pushed, and this run's aren't yet (the script refuses an unpushed head). Don't
   flag those images again unless these releases changed the view again.
3. Dry run: write the body to `/tmp/update-docs/<app>/pr-body.md`, and stop.
4. Otherwise, follow the crucible-pr skill to review the branch and write the description, up to
   and including `record.sh finalize`, `record.sh check` and the Risk & Review section from
   `record.sh summary`, but stop before its "Open it" step: don't push and don't create or edit
   the PR. Invoke it with the Skill tool, or read `~/.agents/skills/crucible-pr/SKILL.md`. The
   task statement says which releases this documents and that the docs must match the code at
   those tags. With an existing PR to update, still use this normal flow, in this worktree and
   over `<base>..HEAD`, with the record kept here; not crucible-pr's flow for existing PRs,
   which reviews only the PR's pushed head in a worktree of its own. If crucible-pr would have
   you ask the user something, stop and report the question instead.
5. Write the final body, Risk & Review included, to `/tmp/update-docs/<app>/pr-body.md`. Report
   its path, the PR title you'll use, `git log --format='%h %s' <base>..HEAD`, the risk tier, and
   each review finding with what was done about it. Then wait.

**After a send-back.** The orchestrator may send you back with verifier findings on docs text
crucible-pr's review changed (fix them as in phase 2), or to remove something about a
`(security)` gap (fix it the same way as step 1). Don't push. A rewrite moves HEAD past what
crucible-pr reviewed, so `record.sh check` fails until the record covers the new HEAD. Resume
the risk scorer and each required reviewer on the new HEAD, as crucible-pr's re-check step
describes, and tell them what changed (`git diff <old head> HEAD`; empty for a pure reword or
squash). Record the runs, rerun `bash lint-docs.sh` at the new HEAD and record it with
`record.sh tests`, then run `record.sh finalize`, `record.sh check` and `record.sh summary`.
Rewrite the body with the new Risk & Review section, and report again as in step 5. In a dry
run there's no review record: rewrite the history and the body, skip the review steps, and
report again.

**3b. Open it, when the orchestrator says to.**

1. Push:
   `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push -u origin <branch>`.
2. Open the PR as a draft with `gh pr create --draft --repo cmu-sei/crucible --base main --head
   <branch> --title "<the title you reported>" --body-file /tmp/update-docs/<app>/pr-body.md`. With an existing PR
   to update, replace its description with `gh pr edit <n> --repo cmu-sei/crucible --body-file
   <file>` instead; don't open a second PR.
3. Add the labels with crucible-pr's `record.sh label <number>`, and report the PR URL.

## Phase 4: after a recapture (only if you're asked)

This never happens in a dry run: there's no PR to update.

A capturer has committed recaptured screenshots to your branch. Run `git log` to see them, and
wait until the orchestrator has checked them (release mode step 8). Then push, and rebuild the
body's Screenshots section from
`python3 /workspaces/crucible-development/.claude/skills/update-docs/scripts/screenshot_table.py <base-sha> HEAD`,
run in the worktree after the push. Keep any flagged screenshots that weren't recaptured in the
list. crucible-pr didn't review these commits, so add ", later commits not reviewed" after the
commit in the Risk & Review header, as crucible-pr's "Keep it current" says. Update the PR with
`gh pr edit <number> --repo cmu-sei/crucible --body-file <file>`.
