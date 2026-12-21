# Evidence

What backs a statement in the Crucible docs. Writers, audits and verifiers all apply these rules,
so a statement that passed the writer is judged the same way by the verifier.

Read code only at the release tag (`git -C <clone> show <tag>:<path>`,
`git -C <clone> grep -n '<term>' <tag>`), never from a clone's working tree: it may be ahead of
the release or modified. Code merged after the tag isn't released.

## Where to look

- **The app repositories** at the tag. UI text is in templates (`*.html`), and sometimes in
  component code or translation files. API behavior is in controllers, services, permission
  checks, options classes and seed data.
- **The shared UI library** `@cmusei/crucible-common`: settings files, the landing background,
  theme, top bar and shared dialogs. It's at `/mnt/data/crucible/libraries/Crucible.Common.Ui`.
  Read it at the version the UI's `package-lock.json` resolves at the tag (`git -C <clone> show
  <tag>:package-lock.json | jq -r '.packages["node_modules/@cmusei/crucible-common"].version'`),
  not the range in `package.json`; its tags are bare versions. A lockfile-only update can change
  it while `package.json` stays the same.
- **Deployment settings** (`settingsYaml`, `env`, chart values): `/mnt/data/crucible/helm-charts`,
  on `origin/main`. For a release create-releases just published, the chart change may still
  be on an open helm-charts PR: check `gh pr list -R cmu-sei/helm-charts` and read that branch.
  A setting that's in neither isn't proof it can't be deployed; ask instead.

Look in all three before deciding a statement has no support.

## What counts

- **The logic that decides, not text that describes it.** Hints, tooltips, error messages,
  comments, method names, `Permissions.md`, READMEs and seed descriptions say what someone meant
  the code to do, and they can be wrong. Use such text only for what the screen shows: a label,
  a message. For behavior, use the condition, permission check, seed value or computation.
- **Both layers, for who can do what.** A claim about who can do or see something has to hold
  at the UI gate and at the API check.
  - The UI gate: the template's `@if`/`*ngIf` and `[disabled]`, route guards, and the menu item,
    tab or link the reader clicks to get there. A route guard that only checks sign-in isn't the
    whole gate.
  - The API check: the controller's attributes and the authorization call in the controller or
    service. In Crucible APIs a system permission usually passes on its own, so a system role
    can often do more than the item-level roles suggest. Seed permission lists are evidence;
    seed descriptions aren't.

  The docs describe what a UI user meets. Where the API allows more or less than the UI shows,
  the docs say so when API users would rely on it, unless the difference is a `(security)` gap
  (below).
- **The conditions a reader will hit.** For each control, step and behavior, look for what
  changes it: when it's hidden or disabled, who or what it applies to, the cases it skips, and
  what happens otherwise (fallbacks, defaults). A statement that leaves out a condition someone
  following the docs would run into is incomplete. A procedure written for one kind of user
  doesn't need to repeat conditions every such user meets.
- **Code that may be unintended:** a feature switched off or unreachable, the UI and API
  disagreeing, a hint or `Permissions.md` contradicting the logic, a seeded role that doesn't
  match its own description. The docs still describe what ships, and don't describe a feature
  users can't reach. Whether the docs or the code should change is the maintainers' call, so it
  becomes a question for them, with citations for both sides. A question never replaces the
  verdict on the docs: a statement the code contradicts is wrong, and can also be a question.
  Mark it `(security)` when the gap would let someone past a permission or expose data. Mark
  every other finding about the same code `(security)` too. None of them go into anything
  public: not the PR body (findings, "Not settled", "Noticed" or review summary), and not the
  docs either. Don't write the gap
  into the guide, not even as "the API also allows ...". Describe what a UI user meets, leave
  the gap out, and report it privately to the user, who decides what to publish.

Cite evidence as `<Repo>@<tag>:<path>:<line>`.
