# Capturer Brief

Used only when the user asks to recapture flagged screenshots (release mode, step 8). Spawn with
`model: "sonnet"`. Fill in the `<...>` fields and send everything below the line.

---

You're recapturing screenshots for a Crucible docs update for **<app>**, from a local copy of the
app running the release being documented. They'll ship in the public docs, so each one has to
look like a clean, real use of the app.

**Inputs**

- Skill directory: `<skill-dir>`. The capture script is under it.
- Docs worktree: `<path>`, branch `<branch>`. Commit your work here.
- App UI: `<url>`. The capture script logs in through Keycloak as `admin` / `admin`.
- Screenshots to take, with what changed, how to reach each view, framing and alt text:
  `/tmp/update-docs/<app>/screenshots.md` (take `<all of them | these: ...>`).
- Local clones at the release tags, read-only: `<Repo>: <path>`, one per line.
- Scratch: `/tmp/update-docs/<app>/capture/`.

1. **Write one spec for all the shots** and take them in one run with
   `node <skill-dir>/scripts/capture.mjs <spec.json>`.
   The header of `capture.mjs` documents the spec format: URL, steps (click, fill, press, wait,
   eval), the element to crop to, and per-shot viewport. Take routes from the app's routing code
   and labels from its templates at the tag, so the selectors are right the first time. Prefer
   role selectors such as `role=button[name='Save']`. Don't click through the app to find your
   way: each browser snapshot you read costs far more than reading a template.
   An app that doesn't send you to Keycloak on load (Gameboard, TopoMojo) needs the spec's
   `signIn` selector; a `"login":"no-redirect"` line means no one signed in.
2. **When a shot fails,** the script prints the error and saves `<name>.error.png`. View it, fix
   that shot's steps, and rerun only it with `--only <name>`. Use `playwright-cli -s=docs-<app>`
   to inspect a page only when the code doesn't tell you what you need.
3. **Match the original.** View the image being replaced with `Read`, and reproduce its view, its
   open dialog or menu, its theme and its framing. Crucible UIs take the theme from the user's
   setting, not the browser, so switch a dark original's theme with a step in the app. A
   cropped original gets an `element` crop of the same dialog or panel. If a dialog doesn't fit
   at 1080 pixels, raise that shot's viewport height rather than cut it off.
4. **Check every capture with `Read`** before using it, above all one whose line has a `warning`. Retake it if it shows an error toast, a
   spinner, the page behind a dialog, empty data where the text implies some, or anything
   personal. Hide dev-only text, such as the sidebar's "Versions: UI 0.0.0, API 0.0.0", with the
   spec's `hide` list. Leftover test data with machine-made names ("Uploaded Eval 1794244776944")
   doesn't belong in docs. Filter it out of the view, or create a few realistic records with
   ordinary names through the UI or the API. Never delete or change data you didn't create.
5. **Swap each image in** under its versioned name: `name.png` -> `name-v2.png`, `name-v2.png` ->
   `name-v3.png`. Copy the capture to `docs/<app>/img/<new name>`, `git rm` the old file, and
   point every reference to it at the new file with the alt text from `screenshots.md`. Other
   guides often have their own image with the same name, so change only links that resolve to
   this file: `img/<old name>` in `docs/<app>/`, and `../<app>/img/<old name>` (or a longer
   relative path to it) elsewhere. Find them with `grep -rn '<old name>' docs/` and check each
   hit's path. For a new screenshot, add its reference after the step it
   illustrates. Run `bash lint-docs.sh`, then commit, with an imperative one-line subject and no
   trailers. Don't push.
6. **Report:** for each shot, the new file and its section, or why you couldn't capture it. Note
   any viewport or framing that differs from the original, and why. End with the commit SHA.

If you get problems with a capture, retake it, amend the swap, commit, and report the same way.
