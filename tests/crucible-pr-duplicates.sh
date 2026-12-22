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
  "pr list") # Only the requested fields, as gh does.
    while [[ $1 != --json ]]; do shift; done
    jq --arg f "$2" 'map(with_entries(select(.key as $k | $f | split(",") | index([$k]))))' "$T/prs.json" ;;
  "api --paginate") jq -c "${@: -1}" "$T/files.json" ;;
  *) echo "unexpected gh $*" >&2; exit 1 ;;
esac
STUB
cat >"$T/bin/git" <<'STUB'
#!/usr/bin/env bash
[[ $1 != ls-remote ]] || { sleep "${GIT_DELAY:-0}"; echo "$("$REAL_GIT" -C "$T/repo" rev-parse HEAD) refs/heads/dup"; exit; }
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
# open_pr <head-branch> <head-commit> <base> <file> [<changed-file-count>] [<change-type>] [<from-fork>]
open_pr() {
  jq -n --arg h "$1" --arg o "$2" --arg b "$3" --arg f "$4" --argjson c "${5:-1}" --arg t "${6:-MODIFIED}" --argjson x "${7:-false}" '[{number: 7, title: "T", url: "u/7",
    isDraft: true, isCrossRepository: $x, headRefName: $h, headRefOid: $o, baseRefName: $b, changedFiles: $c, files: [{path: $f, changeType: $t}]}]' >"$T/prs.json"
}
failures=0
# The gate as the hook runs it, or with a shorter deadline when DEADLINE is set.
gate() {
  if [[ -z ${DEADLINE:-} ]]; then python3 "$SCRIPTS/check-pr.py"; return; fi
  python3 -c 'import os, sys; sys.path.insert(0, sys.argv[1]); sys.dont_write_bytecode = True
gate = __import__("check-pr"); gate.DEADLINE_SECONDS = int(os.environ["DEADLINE"]); gate.main()' "$SCRIPTS"
}
# expect <name> <text the deny reason contains, or "" for allowed>
expect() {
  local got
  got=$(jq -n --arg d "$T/repo" --arg b "$T/body.md" --arg h "${HEAD_ARG:-dup}" '{cwd: $d, tool_input: {command:
      "gh pr create --draft --repo cmu-sei/Fake.Api --base main --head \($h) --title t --body-file \($b)"}}' \
    | gate | jq -r '.hookSpecificOutput | "\(.permissionDecision): \(.permissionDecisionReason)"')
  if [[ -n $2 && $got == "deny: "*"$2"* ]] || [[ -z $2 && -z $got ]]; then echo "ok: $1"
  else echo "FAIL: $1: ${got:-allowed}"; failures=$((failures + 1)); fi
}

new_record
{ printf '## Summary\n## User-Facing Changes\n<details><summary>Technical Details</summary></details>\n'; record summary; } >"$T/body.md"

echo '[]' >"$T/prs.json";              expect "no open PRs: allowed" ""
open_pr other abc main b.txt;          expect "unrelated files: allowed" ""
open_pr main abc other a.txt;          expect "the PR this is stacked on: allowed" ""
open_pr child abc dup a.txt;           expect "a PR stacked on this: allowed" ""
HEAD_ARG=me:dup;                       expect "based on a same-named branch, but this is in a fork: denied" "also changes a.txt"
HEAD_ARG=cmu-sei:dup;                  expect "a PR stacked on this, with the owner given: allowed" ""; unset HEAD_ARG
open_pr dup abc main b.txt;            expect "same branch name: denied" "has the same branch name"
open_pr main abc main a.txt 1 MODIFIED true; expect "a fork's own main branch: denied" "also changes a.txt"
echo '[{"filename": "z"}, {"filename": "a.txt"}]' >"$T/files.json"
open_pr other abc main b.txt 2;        expect "shared file beyond gh's file list: denied" "also changes a.txt"
echo '[{"filename": "z"}]' >"$T/files.json"
open_pr other abc main b.txt 2;        expect "too many files to compare: denied" "too many files"
record distinct 7 "different change";  expect "too many files, recorded as distinct: allowed" ""; new_record
echo '[{"filename": "new.txt", "previous_filename": "a.txt"}]' >"$T/files.json"
open_pr other abc main new.txt 1 RENAMED; expect "renamed from a shared file: denied" "also changes a.txt"
export GIT_DELAY=3 DEADLINE=1;         expect "checks run past the deadline: denied" "took too long"; unset GIT_DELAY DEADLINE
open_pr other abc main a.txt;          expect "shared file: denied" "also changes a.txt"
export GH_FAIL=1; expect "GitHub unreachable: denied" "couldn't check for open PRs"; unset GH_FAIL
if record distinct 7 " " 2>/dev/null; then echo "FAIL: blank reason accepted"; failures=$((failures + 1)); else echo "ok: blank reason rejected"; fi
record distinct 7 "different change";  expect "recorded as distinct: allowed" ""
open_pr other def main a.txt;          expect "new commits on a distinct PR: denied" "also changes a.txt"
open_pr other abc release a.txt;       expect "a distinct PR moved to another base: denied" "also changes a.txt"
open_pr dup "$head" other a.txt;       expect "same commit, even if recorded as distinct: denied" "already open for this commit"
new_record; open_pr other abc main a.txt; expect "a new record clears the reasons: denied" "also changes a.txt"
jq -n '[range(1000) | {number: ., files: []}]' >"$T/prs.json"
expect "more PRs than one listing returns: denied" "too many open PRs"

# A branch with the same name as the base (a fork's main) isn't the parent of every PR into that base.
open_pr other abc main a.txt
git checkout -q -B main; git update-ref refs/remotes/origin/main HEAD~1; record init main claude cmu-sei/Fake.Api >/dev/null
listed=$(record duplicates 2>&1) || true
if [[ $listed == *"also changes a.txt"* ]]; then echo "ok: branch named like its base: listed"
else echo "FAIL: branch named like its base: not listed"; failures=$((failures + 1)); fi

# The gate has to answer before either CLI's hook timeout.
deadline=$(sed -n 's/^DEADLINE_SECONDS = //p' "$SCRIPTS/check-pr.py")
timeouts=$(python3 - "$SCRIPTS/../../.." <<'PY'
import json, sys, tomllib
from pathlib import Path
for config in (json.loads(Path(sys.argv[1], "claude/managed-settings.json").read_text()),
               tomllib.loads(Path(sys.argv[1], "codex/requirements.toml").read_text())):
    hooks = [h for group in config["hooks"]["PreToolUse"] for h in group["hooks"] if "check-pr.py" in h["command"]]
    assert hooks, "no crucible-pr hook"
    print(*(int(h["timeout"]) for h in hooks))
PY
)
for t in $timeouts; do
  if [[ $deadline -lt $t ]]; then echo "ok: deadline ${deadline}s is under the ${t}s hook timeout"
  else echo "FAIL: deadline ${deadline}s isn't under the ${t}s hook timeout"; failures=$((failures + 1)); fi
done

[[ $failures -eq 0 ]] || { echo "$failures failed"; exit 1; }
echo "all passed"
