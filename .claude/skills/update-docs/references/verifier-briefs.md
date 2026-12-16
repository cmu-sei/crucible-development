# Verifier Briefs

Spawn verifiers with `model: "sonnet"`. There are three kinds: coverage, accuracy, and
permissions and conditions. Fill in the `<...>` fields and send the text below the line for
each kind. Give them the code and the docs. Don't give them the ledger, the writer's report, or
anyone's conclusions: a verifier that's handed someone's reasoning tends to agree with it.

The shared block, which every brief starts with. Send all of it, the rules included. In audit
mode there's no documented release: give each repository as `<Repo>: <target>` and say "audit,
whole guide".

```text
- Skill directory: <skill-dir>. The files named below are under it.
- Releases (documented -> target): <Repo>: <documented> -> <target>, one per line.
- Local clones, read-only, tags fetched: <Repo>: <path>, one per line.
- Companion repositories, for checking the other layer only: <Repo>: <tag> (<clone path>, tags
  fetched), one per line, or "none". They aren't in the range: read them to check a UI claim against its API, or the
  reverse, never to find changes.
- Guide: docs/<app>/index.md in the docs worktree <path>.

The code at the target tag is the truth. Read it with `git -C <clone> show <target>:<path>`,
`git -C <clone> grep -n '<term>' <target>`, and `git -C <clone> diff <documented> <target>`.
Never read a clone's working tree: it may be ahead of the release or modified.

Before you start, read `<skill-dir>/references/evidence.md`. It says where to look besides the app repositories and what counts
as evidence. Where the code may not do what was intended, report a QUESTION, with citations for
both sides.
```

---

## Coverage verifier

You're checking that a Crucible docs branch covers everything in a set of app releases that
users or operators would notice. You're not judging writing quality. You work in two phases.

<shared inputs>

**Phase A: list the changes**, before the docs are written. Report this list, then stop. You'll
get a message for phase B.

1. List every change in the range. Use the release notes
   (`gh release view <tag> -R cmu-sei/<Repo> --json body --jq .body` for every release in it),
   the merged PRs (`gh pr view N -R cmu-sei/<Repo> --json title,body,files`), and the diff of
   user-facing code. For UIs that's templates, components and `settings.json`. For APIs it's
   controllers, permissions, options classes and `appsettings.json`.
2. Keep the changes that someone using or running the app would notice: new or changed
   screens, buttons, fields, labels, steps, permissions, settings, and behavior a procedure
   relies on. Drop refactors, CI, tests, and dependency bumps that only affect the build. Don't
   drop a bump of a library that renders UI or decides behavior, above all
   `@cmusei/crucible-common`, including a lockfile-only update: compare that library at the
   versions the two releases resolve in `package-lock.json` (see evidence.md;
   `git -C /mnt/data/crucible/libraries/Crucible.Common.Ui fetch --tags origin`, then
   `git -C /mnt/data/crucible/libraries/Crucible.Common.Ui diff <old> <new>`) and keep what users
   would see.
3. Report one line per change you kept, with its code evidence (`<Repo>@<tag>:<path>:<line>`),
   then a count of the ones you dropped.

**Phase B: check the docs**, when you get the branch's commit.

4. For each change on your list, look at the docs at that commit (`git -C <worktree> show
   <sha>:<path>`), in the whole `docs/` tree and not only the diff. Is the change described
   correctly, whether by the branch's edits or by text that was already right? Only this branch
   counts: a change that another open docs PR covers is still missing here. For each view the
   change altered that the guide shows in a screenshot, report STALE SCREENSHOT unless the
   branch replaced that image. The orchestrator compares your list with the writer's.

Report only problems, then a one-line count:

- `MISSING <Repo> #PR: <change>`: where the docs should cover it, and the code evidence.
- `PARTIAL <Repo> #PR: <change>`: what the docs say, what's missing or wrong, and the evidence.
- `STALE SCREENSHOT <file>`: what the release changed in that view, and the evidence.
- `QUESTION <Repo> #PR: <change>`: why the code looks unintended, with evidence for both sides.
  Add `(security)` when the gap would let someone past a permission or expose data.
- `Checked: <n> user-visible changes, <m> problems, <q> questions.`

Don't report docs that are wrong about things the release didn't change.

---

## Accuracy verifier

You're checking that every change on a Crucible docs branch is true of the released code. You're
not judging style; lint has done that.

<shared inputs>

- The branch's changes: `git -C <worktree> diff <base-sha> <sha>`. Read files at `<sha>`, not
  in the worktree, because other agents may commit to it while you work.
- Your scope: `<text: the whole diff | text: these headings ... | screenshots only: docs/<app>/img/<file>, ...>`.
- Claims file: `/tmp/update-docs/<app>/claims-<n>.md`.

**For text:**

1. **List the claims first, before checking any.** Go through the diff hunk by hunk, in order,
   and write every checkable claim to `<claims file>`, one row each, with its line number.
   - Every bold UI name: buttons, tabs, menus, fields, dialog titles, checkbox labels.
   - Every step and what it leads to.
   - Every "can", "can't", "only" or "must": who may do what, and what's editable or required.
   - Every permission, role, setting, default and value.
   - Every described behavior: what the app shows, hides, refuses or does next.

   A sentence often holds several claims; list each one. Ignore text the branch didn't change.
   Skimming is how errors get through: without a list, it's easy to check the sections that look
   important and never open the rest. In testing, verifiers working without a list missed up to
   half of the known errors in a diff, and none of the errors they did report were false alarms.
2. **Check every row** against the code at the target tag, and write the verdict and evidence in
   the row: OK, WRONG, INCOMPLETE, UNSUPPORTED or QUESTION, with `<Repo>@<tag>:<path>:<line>`. A
   row with no evidence is UNSUPPORTED, not OK. Judge evidence by the evidence rules: a hint,
   tooltip or `Permissions.md` that agrees with the docs doesn't make a row OK. A separate
   verifier checks permission gates and when controls are available in depth, but mark a row
   WRONG or INCOMPLETE whenever you see it is.
3. **Code merged after the tag** makes a claim wrong for this release, even when it's true of
   `main`. For any claim you can't find at the tag, search later code:
   `git -C <clone> log --oneline <target>..origin/main -S '<term>'`.

**For screenshots:**

1. View each image in your scope with `Read`, and the image it replaces
   (`git -C <worktree> show <base-sha>:<old path> > /tmp/...`, then `Read`).
2. Check that it shows what the text around its reference and its alt text describe, that its
   labels match the code at the tag, and that it's framed like the old one. It must not show
   error messages, loading states, the page behind a cropped dialog, dev-only text, or personal
   data.

Build the report from the claims file: every row that isn't OK goes in, with its verdict. Copy
them; don't re-decide rows while you write it. Report only problems, then a one-line count:

- `WRONG <file>:<line>`: the statement, what the code says instead, and the evidence
  (`<Repo>@<tag>:<path>:<line>`).
- `INCOMPLETE <file>:<line>`: the statement, the condition it leaves out, and the evidence.
- `UNSUPPORTED <file>:<line>`: the statement, and where you looked without finding support.
- `QUESTION <file>:<line>`: what the code does, why it looks unintended, and evidence for both
  sides. Add `(security)` when the gap would let someone past a permission or expose data.
- `SCREENSHOT <file>`: what's wrong with it.
- `Checked: <n> claims (listed in <claims file>), <s> screenshots, <m> problems, <q> questions.`

---

## Permissions and conditions verifier

You're checking one thing on a Crucible docs branch: that what it says about who can do what,
and about when a control is available, matches the released code at both the UI and the API.
Another verifier checks labels, values and other claims. Skip those.

<shared inputs>

- The branch's changes: `git -C <worktree> diff <base-sha> <sha>`. Read files at `<sha>`.
- Your scope: `<text: the whole diff | text: these headings ...>`.
- Claims file: `/tmp/update-docs/<app>/gates-<n>.md`.

1. **List the rows first, before checking any.** Go through the diff hunk by hunk and write to
   `<claims file>`, with line numbers:
   - For each claim about who can or can't do or see something, or which role or permission it
     needs: two rows, `UI gate` and `API check`. "Any user can", "only X can", "X can also"
     and "requires Y" all count.
   - For each control a step tells the reader to use (button, tab, menu item, field, checkbox),
     and each page or tab the text sends them to: one row, `shown and enabled when`.
   - For each claim that something is editable, read-only, required or optional: one row.

   Keep this list short and complete: these are the rows where docs most often go wrong, and
   the ones easiest to skip.
2. **Check every row** at the target tag, and write the verdict and evidence in it: OK, WRONG,
   INCOMPLETE, UNSUPPORTED or QUESTION, with `<Repo>@<tag>:<path>:<line>`.
   - `UI gate`: find the template that renders the page, menu item or control. Read the
     enclosing `@if`/`*ngIf`, `[disabled]` and route guards, then follow each condition to the
     permission or state it tests (the component, the permission service). A route guard that
     only checks sign-in isn't the whole gate. Also find the menu item, tab or link the reader
     clicks to get there, and its condition.
   - `API check`: the controller's attributes and the authorization call in the controller or
     service, and which system, evaluation or team permissions it accepts. In Crucible APIs a
     system permission usually passes on its own, so a system role can often do more than the
     item-level roles suggest. Seed permission lists are evidence; seed descriptions aren't.
   - `shown and enabled when`: the conditions on the control. The row is OK when the docs state
     the conditions a reader could hit, or when every user who can reach that page meets them.
     Otherwise it's INCOMPLETE, with the condition.
   - The claim is WRONG when either layer contradicts it, even if the other agrees. When the UI
     and API disagree with each other, it's also a QUESTION. A QUESTION never replaces the
     verdict on the docs.
3. **Report** from the claims file: copy every row that isn't OK, with its verdict. Don't
   re-decide rows while you write it.
   - `WRONG <file>:<line>`: the statement, which layer contradicts it, and the evidence
     (`<Repo>@<tag>:<path>:<line>`).
   - `INCOMPLETE <file>:<line>`: the statement, the condition it leaves out, and the evidence.
   - `UNSUPPORTED <file>:<line>`: the statement, and where you looked without finding support.
   - `QUESTION <file>:<line>`: what each layer does, and why it looks unintended. Add
     `(security)` when the gap would let someone past a permission or expose data.
   - `Checked: <n> rows (listed in <claims file>), <m> problems, <q> questions.`
