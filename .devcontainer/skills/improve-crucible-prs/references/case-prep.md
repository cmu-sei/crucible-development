# Case prep brief: one replay case

You're given a run directory (`$RD`) and one case from `$RD/cases.json`: its id, PR (`<owner/name>#<n>`), role and tier. Set it up so reviewers can replay it later without seeing anything from after the PR opened. Read-only on GitHub. `<skill>` is the improve-crucible-prs skill directory.

1. **Head.** From `bash <skill>/scripts/replay.sh first-body <owner/name> <n>`, take the SHA in the `<!-- crucible-pr: head=... -->` marker: that's the commit the pre-PR reviewers saw. Expand it to the full 40 characters with `gh api repos/<owner/name>/commits/<sha> -q .sha`.
2. **Clone.** `bash <skill>/scripts/replay.sh prepare "$RD" <id> <owner/name> <n> <full-sha> <tier>`. It builds `$RD/sandbox/<id>/repo` with only that commit and its history, and checks there's nothing later in it. Don't add remotes, fetch or check out anything else in it.
3. **Task statement.** Write `$RD/sandbox/<id>/task.md`: what the change is for and why, as the author would brief a reviewer. Use only the first title and the first body's **Summary** and **User-Facing Changes** (or "User-facing changes"), both from `first-body`. Leave out:
   - the Risk & Review section;
   - Technical Details;
   - anything about later fixes;
   - anything that hints at a known defect.
4. **Ground truth.** Write `$RD/cases/<id>/ground-truth.md`, starting from the triage notes for this PR's misses (`$RD/triage/notes/<miss-id>.md`, ids in the case's `misses`). List each one as `GT1`, `GT2`, ..., with:
   - a one-line description;
   - where it is;
   - a **catch criterion**: what a finding must state about the mechanism to count as caught, what counts as partial, and what's too vague (for example "consider edge cases" is too vague).
   Check each one against the code at the head and drop any that isn't real there. A clean case has no known defects: write `No known defects.`

Write all of this before any review runs for the case. Don't read anything under `$RD/runs`, `$RD/grading` or `$RD/labels`.

Reply with one line: `<id>: <owner/name>#<n> <base>..<head>, <k> known defects`.
