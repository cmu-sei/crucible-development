#!/usr/bin/env bash
# Copyright 2026 Carnegie Mellon University. All Rights Reserved.
# Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.

# Checks that the crucible-pr gate blocks a PR that duplicates an open one. Runs offline: gh and
# git ls-remote are stubbed, and the review record is a complete one for a scratch repo.
#   bash tests/crucible-pr-duplicates.sh
set -euo pipefail

SCRIPTS=$(cd "$(dirname "$0")/../.devcontainer/skills/crucible-pr/scripts" && pwd)
REVIEWERS="$SCRIPTS/../../crucible-review/reviewers.json"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export T REAL_GIT; REAL_GIT=$(command -v git)
mkdir "$T/bin" "$T/repo"
cat >"$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
[[ -z ${GH_FAIL:-} ]] || { echo "network down" >&2; exit 1; }
case "$1 $2" in
  "pr list") cat "$T/prs.json" ;;
  "api --paginate") cat "$T/files" ;;
  *) echo "unexpected gh $*" >&2; exit 1 ;;
esac
STUB
cat >"$T/bin/git" <<'STUB'
#!/usr/bin/env bash
[[ $1 != ls-remote ]] || { echo "$("$REAL_GIT" -C "$T/repo" rev-parse HEAD) refs/heads/dup"; exit; }
exec "$REAL_GIT" "$@"
STUB
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

cd "$T/repo"
git init -q -b main; echo a >a.txt; echo b >b.txt; git add .; git commit -qm base
git checkout -qb dup; echo x >>a.txt; git commit -qam change
head=$(git rev-parse HEAD)
record() { "$SCRIPTS/record.sh" "$@"; }
new_record() {
  record init main claude cmu-sei/Fake.Api >/dev/null
  local rec; rec=$(record path)
  jq --arg h "$head" --argjson p "$(jq -c .tiers.low.claude "$REVIEWERS")" '
    .tier = "low" | .risk = {tier: "low", high_minimums: [], minimums_applied: [], categories: {}}
    | .runs = [{pass: "simplify", run_dir: "/s", profile: "s", head: $h}, {pass: "risk", run_dir: "/r", profile: "r", head: $h},
               ($p[] | {pass: "review", run_dir: "/v", profile: ., head: $h})]' "$rec" >"$T/rec" && mv "$T/rec" "$rec"
  record tests t pass; record finalize; record check >/dev/null
}
# open_pr <head-branch> <head-commit> <base> <file> [<changed-file-count>]
open_pr() {
  jq -n --arg h "$1" --arg o "$2" --arg b "$3" --arg f "$4" --argjson c "${5:-1}" '[{number: 7, title: "T", url: "u/7",
    isDraft: true, headRefName: $h, headRefOid: $o, baseRefName: $b, changedFiles: $c, files: [{path: $f}]}]' >"$T/prs.json"
}
failures=0
# expect <name> <text the deny reason contains, or "" for allowed>
expect() {
  local got
  got=$(jq -n --arg d "$T/repo" --arg b "$T/body.md" '{cwd: $d, tool_input: {command:
      "gh pr create --draft --repo cmu-sei/Fake.Api --base main --head dup --title t --body-file \($b)"}}' \
    | python3 "$SCRIPTS/check-pr.py" | jq -r '.hookSpecificOutput.permissionDecisionReason')
  if [[ -n $2 && $got == *"$2"* ]] || [[ -z $2 && -z $got ]]; then echo "ok: $1"
  else echo "FAIL: $1: ${got:-allowed}"; failures=$((failures + 1)); fi
}

new_record
{ printf '## Summary\n## User-Facing Changes\n<details><summary>Technical Details</summary></details>\n'; record summary; } >"$T/body.md"

echo '[]' >"$T/prs.json";              expect "no open PRs: allowed" ""
open_pr other abc main b.txt;          expect "unrelated files: allowed" ""
open_pr main abc other a.txt;          expect "the PR this is stacked on: allowed" ""
open_pr child abc dup a.txt;           expect "a PR stacked on this: allowed" ""
open_pr dup abc main b.txt;            expect "same branch name: denied" "has the same branch name"
printf 'z\na.txt\n' >"$T/files"
open_pr other abc main b.txt 2;        expect "shared file beyond gh's file list: denied" "also changes a.txt"
open_pr other abc main a.txt;          expect "shared file: denied" "also changes a.txt"
export GH_FAIL=1; expect "GitHub unreachable: denied" "couldn't check for open PRs"; unset GH_FAIL
if record distinct 7 " " 2>/dev/null; then echo "FAIL: blank reason accepted"; failures=$((failures + 1)); else echo "ok: blank reason rejected"; fi
record distinct 7 "different change";  expect "recorded as distinct: allowed" ""
open_pr dup "$head" other a.txt;       expect "same commit, even if recorded as distinct: denied" "already open for this commit"
new_record; open_pr other abc main a.txt; expect "a new record clears the reasons: denied" "also changes a.txt"

[[ $failures -eq 0 ]] || { echo "$failures failed"; exit 1; }
echo "all passed"
