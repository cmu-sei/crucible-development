---
name: improve-crucible-prs
description: Use when asked to look back at recent crucible-pr PRs for defects humans found after the PR opened, to work out what change to the crucible-review reviewers (lens text, reviewers.json profiles or tiers, review.sh prompts) would have caught them, or to check whether a reviewer change would have caught past misses by replaying old PRs before and after it.
---

# Improve Crucible PRs

Finds what crucible-pr's reviewers missed recently, proposes one reviewer change aimed at the biggest kind of miss, and replays past PRs through the reviewers before and after the change to see whether it would have caught them. A change counts only if a blind replay shows it catching more known defects without adding noise.

The scripts are read-only on GitHub. Run them from inside the crucible-development repo, and keep everything in one run directory in its git dir, so nothing is committed:

```bash
S="$(git rev-parse --show-toplevel)/.devcontainer/skills/improve-crucible-prs/scripts"
RD="$(git rev-parse --absolute-git-dir)/improve-crucible-prs/$(date -u +%F)"; mkdir -p "$RD"
```

## What the change may edit

The candidate is one edit to the copy at `$RD/skills/candidate/crucible-review`, in any of:

- the review lens text: `references/lenses/review.md`, `references/lenses/code-review-context.md`, and `references/review-checks.md`, which `review.sh` adds to both
- `reviewers.json`: profiles (model, effort) and which profiles each tier runs for a Claude author (`tiers.<tier>.claude`); the replay runs those lists, so a change to the `codex` lists goes to Proposals
- the prompts `scripts/review.sh` builds for a review run

It keeps every finding about the diff: a defect in what the diff adds or changes, or something it breaks, bypasses or wrongly relies on elsewhere. `review-checks.md` says this in its "Look beyond the diff" section; keep that line.

If what would have prevented a miss is somewhere else, it goes in the report under **Proposals**, unreplayed: how the author agent handles findings (declines, simplify, re-check), crucible-pr's steps, an AGENTS.md, or reviewing code the diff neither touches nor depends on.

## Steps

1. **Survey.** `bash "$S/survey.sh" --days 30 "$RD/survey"`. Use the window the user asked for (`--days N`, or `--since`/`--until YYYY-MM-DD`); 30 days is the default.
2. **Triage.** For every PR in `survey/prs.jsonl` with `signals > 0`, find the real defects that were already in the diff at the reviewed head. Dispatch subagents with [references/triage.md](references/triage.md), about 5 PRs each, in parallel. They write the notes; you get back only miss ids and groups. Don't open `triage/notes/` yet: some of those PRs become held-out cases.
3. **Diagnose** from `triage/misses.jsonl` alone: misses per group, per tier and per reviewer set, how many PRs were closely reviewed (a floor on the miss rate), how many misses a pre-PR reviewer raised but the author declined (`raised_pre_pr`, a flow problem), and how many needed another repo's code (`other_repo`). Pick the target: the group with the most misses a reviewer could have caught from the diff and the repo at the head. Note which tiers run the reviewer you'll change (a Codex-only change doesn't reach Low, which runs only `opus-high`).
4. **Hold out.** `python3 "$S/pick-cases.py" "$RD" --group <group> --tiers <tiers>`. It picks the held-out PRs at random and prints the triage notes you may read. Read only those. If it exits 3, widen the window and survey again.
5. **Write the change.** `bash "$S/replay.sh" skills "$RD"`, then edit the candidate copy: one change, aimed at the target group. Match its form to the miss: a positive recipe for what the reviewer checks, a required slot in what it reports, or a conditional on something it can observe in the diff. Avoid a bare prohibition. `bash "$S/replay.sh" diff "$RD"` saves and prints it. Put every other idea under Proposals.
6. **Checkpoint.** Show the user the miss groups with counts, the diff, the cases and their roles, and the replay size: cases x 2 sides x 2 runs x each tier's reviewers. Rough times per run: `opus-high` 2-3 min, `opus-xhigh` 7-10 min, `sol-high` 3-5 min, 4 at a time. If `pick-cases.py` found no clean case, say that the noise check rests on the defect cases alone. Wait for a go-ahead.
7. **Prepare the cases.** One subagent per case, in parallel, with [references/case-prep.md](references/case-prep.md). Each makes the leak-free clone, the task statement and the ground truth, before any run. A case `prepare` refuses gets `"excluded": "<reason>"` in `cases.json`.
8. **Replay.** `bash "$S/replay.sh" run-all "$RD" 2 4`, in the background. It runs every case on both sides with that tier's reviewers, each in a sandbox, and skips complete runs. If any fail, run it again once. A case whose runs fail twice gets `"excluded": "<reason>"` in `cases.json`.
9. **Grade.** For each case, `bash "$S/replay.sh" blind "$RD" <id>`, then one grader per case with [references/grading.md](references/grading.md): a fresh subagent, not a fork of this session, given only the brief, `$RD` and the case id, so it hasn't seen the change or which run is which.
10. **Verdict.** `python3 "$S/tally.py" "$RD"`. It prints the tables and writes them to `$RD/tally.md`. Exit 0: the candidate passes the bar. Exit 1: it doesn't. Exit 2: fix what it names first (a missing run or grade, or an unchecked network fetch). If it says no held-out case with known defects is left, the replay is inconclusive: say so in the report, and don't pick new held-out cases after writing the change.
11. **Report.** Write `$RD/report.md` and show the user its path and the verdict. It has these sections:
    - **Survey:** the window, PR counts, misses per group and tier, how many were closely reviewed.
    - **The Change:** the target group, why it should help, and the diff.
    - **Replay:** the `tally.md` tables, split into inspiring, held-out and clean cases.
    - **Verdict:** pass or fail against the bar, with cost and time per side.
    - **Caveats:** sample size, excluded cases, any held-out case the change was written after seeing, and any case whose first body says later commits weren't reviewed (`later_not_reviewed` in its `case.json`). Replays see only the PR's own repo (no sibling repos, no GitHub), so `other_repo` misses aren't replayed and a change aimed at them can't show here. Replayed reviewers can't build or run tests (the clone is read-only and restores need the network), so a miss only a test run would show is under-counted on both sides.
    - **Proposals:** the unreplayed ideas.

    If the change passes and the user wants it, apply `$RD/change.patch` to `.devcontainer/skills` on a branch, and open the PR with the crucible-pr skill, using the report as the evidence.

## The bar

`tally.py` applies it. A run counts a known defect as caught if any reviewer in that run caught it: that's what the author would have seen. Across all cases, the candidate must:

- catch more in total (caught 1, partial 0.5);
- score no lower on any case;
- have no more than 25% more not-real findings (nits aside), or 1 more per case if the baseline had none.

Cost and time are reported, not judged.

## After a failed verdict

The user may ask for one revision. Make a new run directory, copy `survey/`, `triage/` and `cases.json` into it, and repeat from step 5. The held-out cases have now been seen: say so in the report.

## Without subagents

If you can't dispatch subagents (on Codex, for example), do the triage, case prep and grading yourself, in step order. You'll have read the held-out notes while triaging, and you'll know which side each run is. Say in the report that the held-out cases and the grading weren't blind.

## Common mistakes

| Mistake | What happens |
|---|---|
| Replaying the merged head or the current body's marker | The reviewers see later fixes; `replay.sh prepare` takes the head from the first body version |
| Cloning with `--shared`, `--reference` or a full clone | Later commits stay reachable; `replay.sh prepare` fetches only the head |
| Running reviewers without the sandbox | They read today's repos under `/mnt/data/crucible`, the authoring transcripts in `$HOME`, or earlier replay output |
| Choosing held-out cases after writing the change | The verdict only shows that the change fits the cases it was written from |
| Several changes in one candidate | A pass or fail can't be pinned on any one of them, and testing them separately multiplies the runs |
| A change aimed at declines, simplify or re-checks | Those are author-side and replay nothing here: put them in Proposals |
| A change that sends reviewers after code the diff doesn't touch or depend on | It breaks the rule that findings stay about the diff |
| Counting a "defect" that's handled elsewhere (an installer, a caller's check) | False ground truth: triage shows the failing path at the head |
| Grading while knowing which run is which | Use `replay.sh blind` and a separate grader |
| A change that makes reviewers report in a new format | The grader can tell the candidate's findings apart, so the grading isn't blind: change what reviewers check, not how they write it up |
| Ignoring a run flagged for network fetches | The sandbox blocks GitHub, but the reviewer may have reached later code another way. Check what it fetched: rerun or exclude the case, or, if it fetched only something from before the head (a pinned package, say), add `"network_checked": "<what it fetched>"` to the case in `cases.json`. `tally.py` won't give a verdict until you do |
