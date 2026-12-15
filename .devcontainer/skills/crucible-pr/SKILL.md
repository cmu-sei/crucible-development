---
name: crucible-pr
description: Open a reviewed pull request for Crucible work. Use whenever the user asks to open, create, put up, raise or draft a PR, or to get a branch ready for review, in any Crucible repo (the cmu-sei app repos under /mnt/data/crucible, or crucible-development), even if they don't mention review or the description. Also use to run this review on an existing PR given by number or URL and update its Risk & Review, to refresh an existing PR's description after new commits, for PRs stacked on another PR's branch, and for the same change across several repos.
---

# Crucible PR

Opens a PR that has been independently reviewed, with a description that reads like release notes. Operators read these descriptions to learn what they must do when deploying, teammates to learn what changed, and reviewers to decide how much attention the PR needs and where to look.

The review steps use the crucible-review skill's `~/.agents/skills/crucible-review/scripts/review.sh` and `~/.agents/skills/crucible-review/reviewers.json`. `~/.agents/skills/crucible-pr/scripts/record.sh` keeps the review record that the PR gate checks before it lets the PR open; run it from inside the repo. Below, `review.sh` and `record.sh` mean these paths.

## Before reviewing

- Only open a PR when the user asked for one. Asking for a commit or a push isn't asking for a PR.
- Run the relevant build and tests at the branch tip if they haven't run at this commit. Only the tip, not each commit: PRs are squash-merged.
- The base is the repo's default branch. If the user says the branch is stacked on another PR's branch, the parent branch is the base, so only this layer is reviewed and shown.
- Start the record, in the repo: `record.sh init <base> <cli>`, where `<cli>` is the CLI you're running in (a key under `tiers` in `reviewers.json`).
- Write a task statement to a file outside the repo: what the change is for and why, from what the user asked. Leave out your own opinion of the change, so reviewers judge it fresh.
- For the same change across several repos, read [references/batch-mode.md](references/batch-mode.md).

## Review

Run each step with `review.sh run <profile> <lens> <repo> <base>..<head> <task-file>`, taking the profile from the matching tier in `reviewers.json` for your CLI. Record each completed run with `record.sh add-run <pass> <run-dir>`. A run that exits non-zero is incomplete: fix the cause or tell the user, and never treat it as a clean review.

1. **Simplify** (tier `simplify`, lens `simplify`). Apply or decline each suggestion, and record it with `record.sh dispose`. If there's an `approach` finding, rework the change or decline with a reason. A rework starts this step again, so you don't polish code that's about to be replaced.
2. **Risk** (tier `risk`, lens `risk`). Add the tests that ran at the tip, and their results, to the task file. The scorer's tier picks the reviewers. Its Verification gaps are recorded as findings (`verification-1`, ...): add the missing tests in step 4, or decline a gap with the reason it can't be tested here.
3. **Review** (the scored tier: `low`, `medium` or `high`; lens `review`). When there are two reviewers, run them in parallel.
4. **Fix.** Check each finding against the code before changing anything. Then print your plan to the user, one line per finding: fix (and how), decline (and why), or ask. Ask instead of fixing when the fix would add a new mechanism (a class, table, setting or endpoint), change a file the branch hadn't changed, or change how the code behaved before this branch: tell the user the finding, the fix and its rough size, and the alternatives (decline it as a known limit, or leave it for a follow-up PR). Make the other fixes, then wait for the user's answer before writing any of those.
   Commit each fix, or decline the finding with a technical reason. Record each one with `record.sh dispose <run-dir> <id> fixed <commit>` or `declined "<reason>"`. A reasoned decline is final.
5. **Re-check.** At medium and high risk, re-check unless every commit since a reviewer last looked fixes a minor or nit finding. At any risk, re-check when those commits changed a test file. Resume each reviewer with `review.sh resume <run-dir> <prompt-file>`. The prompt lists the dispositions, the fix commits, and the test files they changed (`record.sh test-changes <commit the reviewer last saw>`). It asks the reviewer to confirm each fix, to check each of those test changes with the review's Test changes rules, and to flag anything new. Tell it that declined findings, with their reasons, are settled, so it doesn't raise them again. Record the re-check with pass `recheck`, and handle its findings the same way. After 3 rounds, stop and ask the user whether to keep going, decline what's left with reasons, or open the PR themselves.
6. **Final check.**
   - Run the relevant tests at the final HEAD unless they already ran at this commit, and record each run with `record.sh tests`.
   - If the code or the test evidence changed since the scorer ran, resume it with the new test results and any fix commits, and record it as pass `risk`. The latest score is the one shown in the PR, and only its gaps need a disposition.
   - If the tier went up, run the new tier's additional reviewers and handle their findings the same way.
7. `record.sh finalize`, then `record.sh check`. Fix whatever it lists.

## Write the description

Write from what you know from doing the work: why it was needed, what the user asked for, the decisions made, and approaches that were ruled out. Use the diff against the base to confirm what the code ends up as.

Follow [assets/template.md](assets/template.md) for the sections, what counts as a breaking change or an API change, and the writing rules. `record.sh summary` prints the Risk & Review section; place it where the template shows. The risk label carries the tier everywhere else, so there's no separate risk line.

These repos are public. Don't reference internal or private material.

## Open it

Push the branch if needed (never force-push unless the user says to), write the body to a temporary file outside the repo, and open it with every target explicit. Open it as a draft unless the user says otherwise:

```bash
gh pr create --draft --repo <owner/name> --base <base> --head <head> \
  --title "<title>" --body-file <file>
```

Add the risk labels with `record.sh label <number>`. It adds `risk:<tier>` from the latest score. A high PR also gets a `risk-reason:` label for each area minimum that applies (`auth`, `data` or `realm`), or `risk-reason:score` when only the ratings made it high. It creates labels the repo doesn't have yet and removes stale `risk:` and `risk-reason:` labels. Then report the PR URL, the risk tier and its main gaps, and each finding with what was done: fixed (with the commit) or declined (with the reason). Take them from the review record (`record.sh path`), not from memory.

**Stacked PRs:** review and open each layer this way, with its parent branch as `--base`. Once every layer has a PR, link them, bottom first, using PR numbers:

```bash
gh stack link <bottom-pr> <next-pr> ...
```

Use PR numbers, not branch names: given a branch, `gh stack link` creates an unreviewed PR for it. For the same reason, don't use `gh stack submit`.

## Existing PRs

When the user asks for this flow on an existing PR by number or URL (re-review it, refresh its Risk & Review, fix what the review finds), review the PR's own base and head, on a temporary branch:

1. **Resolve it.** A URL names the repo. For a bare number, use the repo the user is working in.

   ```bash
   gh pr view <number> --repo <owner/name> \
     --json number,url,state,title,body,labels,baseRefName,headRefName,headRefOid,isCrossRepository
   ```

   If it's merged or closed, tell the user and stop. If it's from a fork (`isCrossRepository`), tell the user this flow doesn't review fork PRs, and stop: the reviewers would run inside the fork's checkout, with its own agent settings. The base is `baseRefName` (for a stacked PR, the parent PR's branch). The head is `headRefOid`, not a local branch with the same name, which can be behind, ahead, or another change.
2. **Check out the head on a temporary branch named for the PR, in a worktree outside the repo.** The user's checkout stays as it is. Fetch from the PR's repo, which may not be `origin`, into refs named for the PR:

   ```bash
   git -C <repo> fetch https://github.com/<owner/name>.git \
     +refs/heads/<baseRefName>:refs/crucible-pr/pr-<number>/base \
     +refs/pull/<number>/head:refs/crucible-pr/pr-<number>/head
   git -C <repo> worktree add -b crucible-pr/pr-<number> <tmp-dir> <headRefOid>
   ```

   If `crucible-pr/pr-<number>` already exists, an earlier run kept it with unpushed fixes or open findings. If the PR's head hasn't moved since (`git -C <repo> merge-base --is-ancestor <headRefOid> crucible-pr/pr-<number>`), continue in its worktree (`git -C <repo> worktree list`) and skip `record.sh init`, so its record keeps the earlier findings. If the head moved, tell the user the kept fixes are on the old head: they need rebasing onto the new head and pushing, or dropping with the branch, before a fresh review.

   Run every `record.sh` and `review.sh` step from `<tmp-dir>`, starting with `record.sh init refs/crucible-pr/pr-<number>/base <cli> <owner/name>`. The review range is `refs/crucible-pr/pr-<number>/base..HEAD`. The record lives in the worktree and goes when it's removed.
3. **Task statement:** the PR's title, its Summary and User-Facing Changes, the tests the author reports running (marked as the author's, not run at the tip), and what the user said about it. Leave out its Risk & Review section and any earlier review discussion: this review replaces the old one.
4. **Review** with the steps above. Commit fixes on the temporary branch. They reach the PR only if the user asked for fixes: push with `git -C <tmp-dir> push https://github.com/<owner/name>.git HEAD:<headRefName>`. Never force-push. Unpushed fixes are reported, not written into the PR.
5. **Update the PR only when the user asked for it,** only after `record.sh check` passes, and only when the PR's head is your HEAD: if fixes aren't pushed, push them (step 4) or tell the user the update waits for them. Run `gh pr view` again first. If `headRefOid` isn't your HEAD, someone pushed since; if `baseRefName` changed, the PR was retargeted. Either way, review it again from step 1, or tell the user.
   - The Risk & Review section runs from `<details>` with `<summary>Risk & Review:` (`Risk & review:` in older PRs) through the `<!-- crucible-pr: head=... -->` marker after it. Replace it with `record.sh summary`, or add the summary where the template shows if there isn't one. Change the other sections only where pushed fixes changed what they say, and keep the rest of the author's text as written.
   - Update the body with `gh pr edit <number> --repo <owner/name> --body-file <file>`, then the labels with `record.sh label <number>`.

6. **Report** as "Open it" describes, taking it from the record, then remove the worktree, the branch and the fetched refs: `git -C <repo> worktree remove <tmp-dir>`, `git -C <repo> branch -D crucible-pr/pr-<number>`, and `git -C <repo> update-ref -d` for `refs/crucible-pr/pr-<number>/base` and `.../head`. If unpushed fixes or findings are left for the user to decide on, keep both and say where they are.

## Keep it current

When later commits change what the description says, rewrite the template's sections and keep any section a person added, such as a walkthrough video or screenshots. Update it with `gh pr edit <number> --repo <owner/name> --body-file <file>`. Update the title too if the outcome changed. New commits aren't reviewed yet, so add ", later commits not reviewed" after the commit in the Risk & Review header. To review them, follow "Existing PRs".
