# Existing PRs: re-review a PR by number or URL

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
4. **Review** with SKILL.md's Review steps. Commit fixes on the temporary branch. They reach the PR only if the user asked for fixes: push with `git -C <tmp-dir> push https://github.com/<owner/name>.git HEAD:<headRefName>`. Never force-push. Unpushed fixes are reported, not written into the PR.
5. **Update the PR only when the user asked for it,** only after `record.sh check` passes, and only when the PR's head is your HEAD: if fixes aren't pushed, push them (step 4) or tell the user the update waits for them. Run `gh pr view` again first. If `headRefOid` isn't your HEAD, someone pushed since; if `baseRefName` changed, the PR was retargeted. Either way, review it again from step 1, or tell the user.
   - The Risk & Review section runs from `<details>` with `<summary>Risk & Review:` (`Risk & review:` in older PRs) through the `<!-- crucible-pr: head=... -->` marker after it. Replace it with `record.sh summary`, or add the summary where the template (`assets/template.md`) shows if there isn't one. Change the other sections only where pushed fixes changed what they say, and keep the rest of the author's text as written.
   - Update the body with `gh pr edit <number> --repo <owner/name> --body-file <file>`, then the labels with `record.sh label <number>`.

6. **Report** as SKILL.md's "Open it" describes, taking it from the record, then remove the worktree, the branch and the fetched refs: `git -C <repo> worktree remove <tmp-dir>`, `git -C <repo> branch -D crucible-pr/pr-<number>`, and `git -C <repo> update-ref -d` for `refs/crucible-pr/pr-<number>/base` and `.../head`. If unpushed fixes or findings are left for the user to decide on, keep both and say where they are.
