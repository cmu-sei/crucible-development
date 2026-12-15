# Case prep brief: one replay case

You're given a run directory (`$RD`) and one case from `$RD/cases.json`: its id, PR (`<owner/name>#<n>`), role and tier. Set it up so reviewers can replay it later without seeing anything from after the PR opened. Read-only on GitHub. `<skill>` is the improve-crucible-prs skill directory.

1. **Clone.** `bash <skill>/scripts/replay.sh prepare "$RD" <id> <owner/name> <n>`. From the body as first posted, it takes the commit the pre-PR reviewers saw and the tier whose reviewers ran. It builds `$RD/sandbox/<id>/repo` with only that commit and its history, against the base as it was when the PR opened, and checks there's nothing later in it. Don't add remotes, fetch or check out anything else in it. If it refuses the case (a retargeted base, nothing to review, too many body edits), stop and reply with its message: the case gets excluded.
2. **Task statement.** Write `$RD/sandbox/<id>/task.md`: what the change is for and why, as the author would brief a reviewer. Use only the first title and the first body's **Summary** and **User-Facing Changes** (or "User-facing changes"), both from `bash <skill>/scripts/replay.sh first-body <owner/name> <n>`. Leave out:
   - the Risk & Review section;
   - Technical Details;
   - anything about later fixes;
   - anything that hints at a known defect.
3. **Ground truth.** Write `$RD/cases/<id>/ground-truth.md`, starting from the triage notes for this PR's misses (`$RD/triage/notes/<miss-id>.md`, ids in the case's `misses`). List each one as `GT1`, `GT2`, ..., with:
   - a one-line description;
   - where it is;
   - a **catch criterion**: what a finding must state about the mechanism to count as caught, what counts as partial, and what's too vague (for example "consider edge cases" is too vague).
   Check each one against the code at the head and drop any that isn't real there. A clean case has no known defects: write `No known defects.`

Write all of this before any review runs for the case. Don't read anything under `$RD/runs`, `$RD/grading` or `$RD/labels`.

Reply with one line: `<id>: <owner/name>#<n> <base>..<head>, <k> known defects`.
