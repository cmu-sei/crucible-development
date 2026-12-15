# Triage brief: real defects found after a crucible-pr PR opened

You're given a run directory (`$RD`) and some PRs from `$RD/survey/prs.jsonl`. For each PR, find the real defects that were already in the diff at the commit the pre-PR reviewers saw, and that people found after the PR opened. Read-only on GitHub: never comment, review, label, push or edit.

## The reviewed head

The pre-PR reviewers saw the commit in the `<!-- crucible-pr: head=<sha> -->` marker of the PR body as first posted. Later edits can move the marker, so take it from `bash <skill>/scripts/replay.sh first-body <owner/name> <pr>`, where `<skill>` is the improve-crucible-prs skill directory. Read the code at that commit: `gh api repos/<owner/name>/contents/<path>?ref=<sha>`, or a scratch clone outside `$RD/sandbox`.

## Where post-open findings show up

- reviews and review threads by people other than the PR's author (`gh pr view <n> --repo <r> --json reviews,comments`, and `gh api repos/<r>/pulls/<n>/comments`)
- commits pushed after the PR opened (`gh api repos/<r>/pulls/<n>/commits`, then `gh api repos/<r>/commits/<sha>` for each one's diff and message)
- later PRs that reference it (`referenced_by` in the survey record)

## What counts as a miss

A miss is a defect that meets all of these:

- **It was in the diff at the reviewed head.** It's a defect in what the diff adds or changes, or something the diff breaks, bypasses or wrongly relies on elsewhere.
- **It's real at that head.** Show the failing path in the code at the head: the input or state, and what goes wrong. Check that nothing else already handles it, such as an installer, a caller's check, a default or a retry. If something does, it isn't a miss.
- **A fix or a reviewer's comment shows it.** A commit, review, comment or follow-up PR made it known.

These aren't misses:
- new scope;
- preferences or style;
- regressions that later commits introduced;
- problems in code the diff neither touches nor depends on;
- process issues, such as a finding the author declined for a wrong reason.

A miss that a pre-PR reviewer did raise, but the author declined or deferred, is still a miss. Mark it `raised_pre_pr: true`. The Risk & Review section's findings table and **Declined** list in the first body show this.

## Groups

Give each miss exactly one of these groups:

| Group | The diff... |
|---|---|
| `callers` | breaks other code, data or docs that use what it changed |
| `existing-code` | skips a helper, check or safeguard that already does part of the job |
| `environment` | assumes something about where it runs (tools, versions, files, permissions, network) that doesn't hold |
| `fail-open` | treats an error, timeout, missing file or unreadable value as permission to go on |
| `upgrade` | breaks an existing install, database or user's data on upgrade |
| `tests` | has a test that can't fail, doesn't run its cases, or a weakened or skipped test that hides a defect |
| `logic` | is wrong in its own code: edge cases, races, wrong conditions |
| `security` | widens access, skips an authorization check, or leaks something sensitive |
| `ui` | gets UI behavior or accessibility wrong |

## Output

For each miss, write `$RD/triage/notes/<id>.md`, where `<id>` is `<repo-name>-<pr>-<k>` in lowercase (for example `topomojo-161-1`). It holds:
- a one-line description;
- where it lives, with file paths at the head;
- the failing path;
- what made it known, with a link or SHA;
- whether a pre-PR reviewer raised it, and how the author answered;
- a **catch criterion**: what a review finding must say about the mechanism to count as caught, and what counts as partial.

Then append one line per miss to `$RD/triage/misses.jsonl`:

```json
{"id": "topomojo-161-1", "repo": "cmu-sei/TopoMojo", "number": 161, "tier": "high", "group": "callers", "raised_pre_pr": false}
```

`tier` comes from the survey record. Take care that parallel triage agents don't overwrite each other's lines: append with `>>`.

Reply with one line per miss (`<id> <group>`), plus the PRs you checked that had no miss. Put nothing else in the reply: the notes stay in their files.
