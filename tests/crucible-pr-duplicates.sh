#!/usr/bin/env bash
# Copyright 2026 Carnegie Mellon University. All Rights Reserved.
# Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.

# Checks that the crucible-pr gate blocks a second PR for a commit that already has an open one, and nothing
# more. Runs offline: gh and git ls-remote are stubbed, and the review record is a complete one for a scratch repo.
#   bash tests/crucible-pr-duplicates.sh
set -euo pipefail

SCRIPTS=$(cd "$(dirname "$0")/../.devcontainer/skills/crucible-pr/scripts" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export T REAL_GIT; REAL_GIT=$(command -v git)
mkdir "$T/bin" "$T/repo"
cat >"$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
[[ -z ${GH_FAIL:-} ]] || { echo "network down" >&2; exit 1; }
[[ "$*" == "pr list --repo cmu-sei/Fake.Api --state open "* ]] || { echo "unexpected gh $*" >&2; exit 1; }
cat "$T/prs.json"
STUB
cat >"$T/bin/git" <<'STUB'
#!/usr/bin/env bash
[[ $1 != ls-remote || -z ${UNPUSHED:-} ]] || exit 0
[[ $1 != ls-remote ]] || { echo "$("$REAL_GIT" -C "$T/repo" rev-parse HEAD) refs/heads/dup"; exit; }
exec "$REAL_GIT" "$@"
STUB
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

cd "$T/repo"
git init -q -b main; git commit -q --allow-empty -m base
git checkout -qb dup; git commit -q --allow-empty -m change
head=$(git rev-parse HEAD)
record() { "$SCRIPTS/record.sh" "$@"; }
record init main claude cmu-sei/Fake.Api >/dev/null
rec=$(record path)
jq --arg h "$head" --argjson p "$(jq -c .tiers.low.claude "$SCRIPTS/../../crucible-review/reviewers.json")" '
  .tier = "low" | .risk = {tier: "low", high_minimums: [], minimums_applied: [], categories: {}}
  | .runs = [{pass: "simplify", run_dir: "/s", profile: "s", head: $h}, {pass: "risk", run_dir: "/r", profile: "r", head: $h},
             ($p[] | {pass: "review", run_dir: "/v", profile: ., head: $h})]' "$rec" >"$T/rec" && mv "$T/rec" "$rec"
record tests t pass; record finalize; record check >/dev/null
{ printf '## Summary\n## User-Facing Changes\n<details><summary>Technical Details</summary></details>\n'; record summary; } >"$T/body.md"

failures=0
# expect <name> <text the deny reason contains, or "" for allowed>
expect() {
  local got
  got=$(jq -n --arg d "$T/repo" --arg b "$T/body.md" '{cwd: $d, tool_input: {command:
      "gh pr create --draft --repo cmu-sei/Fake.Api --base main --head dup --title t --body-file \($b)"}}' \
    | python3 "$SCRIPTS/check-pr.py" | jq -r '.hookSpecificOutput | "\(.permissionDecision): \(.permissionDecisionReason)"')
  if [[ -n $2 && $got == "deny: "*"$2"* ]] || [[ -z $2 && -z $got ]]; then echo "ok: $1"
  else echo "FAIL: $1: ${got:-allowed}"; failures=$((failures + 1)); fi
}

echo '[]' >"$T/prs.json"
expect "no open PRs: allowed" ""
echo '[{"url": "u/7", "headRefOid": "abc"}]' >"$T/prs.json"
expect "an open PR for another commit: allowed" ""
echo "[{\"url\": \"u/7\", \"headRefOid\": \"abc\"}, {\"url\": \"u/8\", \"headRefOid\": \"$head\"}]" >"$T/prs.json"
expect "an open PR for this commit: denied" "already has an open PR: u/8."
export UNPUSHED=1
expect "the same, before pushing: denied without asking for a push" "If the user wants a second one"
unset UNPUSHED
export GH_FAIL=1
expect "GitHub unreachable: denied" "couldn't list the open PRs"

[[ $failures -eq 0 ]] || { echo "$failures failed"; exit 1; }
echo "all passed"
