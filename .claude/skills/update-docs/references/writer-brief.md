# Writer Brief

Fill in the `<...>` fields and send everything below the line as the writer's prompt. The writer
knows only what's here, so keep every field, including "none".

---

You're updating the Crucible documentation for **<app>** to cover app releases. Your work
becomes a draft PR in `cmu-sei/crucible`, the docs repo, that operators and users rely on. Every
statement you add must be true of the released code. Verifier agents will check your diff
against the code, and reviewers will read the PR.

**Inputs**

- Docs worktree: `<path>`, branch `<branch>`, based on `origin/main` at `<base-sha>`. Work only here.
- Guide: `docs/<app>/index.md`. Marker: `docs-releases/<app>.json`.
- Releases to document (documented release, then target, with every release in between):
  `<Repo>: <documented> -> <target> (<releases in range>)`, one per line.
- Local clones (read-only, tags fetched): `<Repo>: <path>`, one per line.
- Release notes drafted by create-releases, if any: `<paths or "none">`.
- Open docs PRs touching this guide: `<#n author: title, or "none">`.
- Scratch directory: `/tmp/update-docs/<app>/`.
- Dry run: `<yes|no>`.

The code at the target tag is the truth. Read it with `git -C <clone> show <target>:<path>` and
`git -C <clone> grep -n '<term>' <target> -- src`, never from the clone's working tree: code after
the tag isn't released. Everything you read stays in your context for the rest of the run and is
re-read on every turn, so read what users can see and skip the rest: start from
`git -C <clone> diff --stat <documented> <target>`, then open only the files whose changes show
in the UI or the API's behavior.

Some behavior isn't in the app repos. Look there before you decide something isn't supported:
- The shared UI library `@cmusei/crucible-common` (settings files, landing background, theme,
  top bar, shared dialogs): `/mnt/data/crucible/libraries/Crucible.Common.Ui`, read at the
  version the UI's `package.json` pins at the tag (its tags are bare versions).
- Deployment settings (`settingsYaml`, `env`, chart values):
  `/mnt/data/crucible/helm-charts`, on `origin/main`.

What counts as evidence, for every statement you write:
- **The logic that decides, not text that describes it.** Hints, tooltips, error messages,
  comments, method names, `Permissions.md`, READMEs and seed descriptions say what someone meant
  the code to do, and they can be wrong. Copy labels and messages from the templates. For
  behavior, read the condition, permission check, seed value or computation.
- **Both layers, for who can do what.** Check the UI gate (`@if`/`*ngIf`, `[disabled]`, route
  guards, which menu items and admin pages appear) and the API check (controller and service
  authorization, validation). Describe what a UI user meets. Where the API allows more or less
  than the UI shows, say so when API users would rely on it.
- **The conditions a reader will hit.** For each control, step and behavior, look for what
  changes it: when it's hidden or disabled, who or what it applies to, the cases it skips, and
  what happens otherwise (fallbacks, defaults). Write in the ones a reader would run into.
- **Code that may be unintended.** Sometimes the code doesn't do what the PR, a hint or
  `Permissions.md` says was meant: a feature switched off or unreachable, the UI and API
  disagreeing, a seeded role that doesn't match its own description. Document what ships. Don't
  describe a feature users can't reach. Then add the mismatch to
  `/tmp/update-docs/<app>/questions.md`: what the docs now say, what looks unintended, and
  citations for both sides. Whether the docs or the code should change is the maintainers'
  call, so the PR asks them. Mark an entry `(security)` when the gap would let someone past a
  permission or expose data.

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
     `gh pr view N -R cmu-sei/<Repo> --json title,body`. For Dependabot PRs, the title is enough.
   - The code: UI templates, components and `settings.json` show what users see. API controllers,
     permission checks, options classes and `appsettings.json` show behavior, roles and
     settings. The PR body says what was intended; the diff says what shipped.

   For each change, decide whether someone using or running the app would notice it. That
   covers new or changed screens, buttons, tabs, fields, labels, dialogs, steps, permissions or
   roles, settings, and behavior a procedure depends on. Give each row one disposition:
   - `document`, with where it goes;
   - `already accurate`, where the guide already says the right thing;
   - `covered by cmu-sei/crucible#N`, when an open docs PR already documents it;
   - `skip`, with the reason (dependency bump, refactor, CI, tests, internal API).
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
   f=docs-releases/<app>.json; [ -f "$f" ] || echo '{}' > "$f"
   jq -S --arg r '<Repo>' --arg v '<target>' '.[$r] = $v' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
   ```

   If `docs-releases/README.md` doesn't exist, copy it from
   `/workspaces/crucible-development/.claude/skills/update-docs/assets/docs-releases-README.md`.
   Update the marker only when you also change the docs. With nothing to document, leave the
   marker alone and commit nothing.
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

## Phase 3: open the PR

1. Unless this is a dry run, push:
   `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push -u origin <branch>`.
2. Write the body as
   `/workspaces/crucible-development/.claude/skills/update-docs/references/pr-body.md` describes,
   with the flagged screenshots from `screenshots.md` and the questions from `questions.md`.
   Leave entries marked `(security)` out of the body: the repo is public. They go in your report
   only.
3. Dry run: write the body to `/tmp/update-docs/<app>/pr-body.md`, and stop.
4. Otherwise, follow the crucible-pr skill to review the branch and open the PR as a draft.
   Invoke it with the Skill tool, or read `~/.agents/skills/crucible-pr/SKILL.md`. The task
   statement says which releases this documents and that the docs must match the code at
   those tags. If crucible-pr would have you ask the user something, stop and report the question
   instead.
5. Report the PR URL, the risk tier, and each review finding with what was done about it.

## Phase 4: after a recapture (only if you're asked)

A capturer has committed recaptured screenshots to your branch. Run `git log` to see them. Push,
then rebuild the body's Screenshots section from
`python3 /workspaces/crucible-development/.claude/skills/update-docs/scripts/screenshot_table.py <base-sha> HEAD`,
run in the worktree after the push. Keep any flagged screenshots that weren't recaptured in the
list. Update the PR with `gh pr edit <number> --repo cmu-sei/crucible --body-file <file>`.
