#!/usr/bin/env bash
# Keep the review record for the current branch. Run from inside the repo (or worktree).
#
#   record.sh init <base> <author-cli> [<owner/name>]  start a fresh record (author-cli: the CLI you're running in;
#                                                 owner/name: the PR's repo, if it isn't origin's)
#   record.sh add-run <pass> <run-dir>            add a completed review.sh run (pass: simplify|risk|review|recheck)
#   record.sh dispose <run-dir> <id> fixed|applied <commit>
#   record.sh dispose <run-dir> <id> declined "<reason>"
#   record.sh tests "<command>" pass|fail         record an automated test run at HEAD
#   record.sh duplicates [--fork]                 exit non-zero, listing them, if open PRs may already make this change
#                                                 (--fork: this branch is in a fork of the PR's repo)
#   record.sh distinct <pr-number> "<reason>"     record how a listed PR's change differs from this one
#   record.sh finalize                            pin the record to the current HEAD and merge base
#   record.sh check                               exit non-zero, listing problems, unless the record is complete
#   record.sh summary                             print the PR body's Risk & Review section
#   record.sh test-changes [<commit>]             list the branch's test files changed since <commit> (default: the merge base)
#   record.sh label <pr-number>                   put the latest score's risk labels on the PR, replacing stale ones
#   record.sh path                                print the record's path
#
# The record lives in the repo's git dir, so it's never committed and works in linked worktrees.
set -euo pipefail

SKILL_DIR=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
REVIEWERS="$SKILL_DIR/../crucible-review/reviewers.json"

die() { echo "record.sh: $*" >&2; exit 2; }

branch=$(git symbolic-ref --short -q HEAD) || die "not on a branch"
dir=$(git rev-parse --git-path crucible-pr)
[[ $dir = /* ]] || dir="$PWD/$dir"
mkdir -p "$dir"
rec="$dir/$(jq -rn --arg b "$branch" '$b | @uri').json"

upd() { local tmp; tmp=$(mktemp); jq "$@" "$rec" >"$tmp" && mv "$tmp" "$rec"; }
need() { [[ -f $rec ]] || die "no record for $branch; run: record.sh init <base> <author-cli>"; }
base_ref() { local b; b=$(jq -r .base "$rec"); git rev-parse -q --verify "origin/$b" >/dev/null && echo "origin/$b" || echo "$b"; }

# Test files, by the conventions in the Crucible repos: xUnit projects (Foo.Tests, Foo.Tests.Unit),
# Angular/Vitest/Playwright specs, Moodle PHPUnit and Behat, test directories, and the fixtures, helpers,
# setup files, snapshots, skip lists and runner configs that decide what a test checks. In crucible-tests,
# every file is part of the test suite.
export TEST_RE='(^|/)(tests?|__tests__|specs?|e2e|__mocks__|__snapshots__|__fixtures__|mocks?|fixtures?|test-utils|testing)/|(^|/)global-teardown\.[cm]?[jt]s$|\.Tests?[./]|Tests?\.cs$|\.(spec|test)\.[cm]?[jt]sx?$|(^|/)test_[^/]*\.py$|_test\.(py|go|php)$|(^|/)(fixtures|test-helpers|test-setup|global-setup|ci-skip)\.[cm]?[jt]s$|(^|/)skip-in-ci\.json$|(^|/)(playwright|vitest|karma|jest)\.conf(ig)?\.[cm]?[jt]s$|\.snap$'
# Test files changed from <commit> to HEAD, as git's name-status lines ("M\tpath", "R100\told\tnew").
# With "existing", only tests that were already there at <commit>: modified, deleted or renamed.
test_changes() {
  local all=; [[ $(jq -r '.repo // "" | ascii_downcase' "$rec") == */crucible-tests ]] && all=1
  git diff --name-status -M "$1" HEAD | awk -F'\t' -v existing="${2:-}" -v all="$all" '
    (all || $2 ~ ENVIRON["TEST_RE"] || $3 ~ ENVIRON["TEST_RE"]) && !(existing && $1 ~ /^[AC]/)'
}
# Test files changed from <commit> to HEAD that the branch itself changes, now or as of <commit>,
# so a rebase onto a base that changed other tests doesn't count.
branch_test_changes() {
  local mine changes
  mine=$(mktemp)
  { git diff --name-only -M "$(git merge-base "$(base_ref)" HEAD)" HEAD &&
    git diff --name-only -M "$(git merge-base "$(base_ref)" "$1")" "$1"; } >"$mine" &&
    changes=$(test_changes "$1") || { rm -f "$mine"; return 1; }
  local rc=0
  awk -F'\t' 'NR == FNR { mine[$0] = 1; next } ($2 in mine) || ($3 != "" && $3 in mine)' "$mine" - <<<"$changes" || rc=$?
  rm -f "$mine"
  return $rc
}

cmd=${1:-}; shift || true
case $cmd in
  init)
    [[ $# -eq 2 || $# -eq 3 ]] || die "usage: record.sh init <base> <author-cli> [<owner/name>]"
    jq -e --arg a "$2" '.tiers.low | has($a)' "$REVIEWERS" >/dev/null || die "no tiers for author CLI '$2' in reviewers.json"
    repo=${3:-$(gh repo view --json nameWithOwner -q .nameWithOwner </dev/null)}
    # The branch name, as gh pr create --base takes it (origin/main -> main).
    jq -n --arg repo "$repo" --arg base "${1#origin/}" --arg head "$branch" --arg author "$2" \
      '{version: 1, repo: $repo, base: $base, head_branch: $head, author_cli: $author,
        tier: null, risk: null, runs: [], findings: [], tests: [], final: null}' >"$rec"
    echo "$rec"
    ;;

  add-run)
    [[ $# -eq 2 ]] || die "usage: record.sh add-run <pass> <run-dir>"
    need; pass=$1; run=$(cd "$2" && pwd)
    [[ $pass =~ ^(simplify|risk|review|recheck)$ ]] || die "unknown pass '$pass'"
    jq -e '.status == "complete"' "$run/meta.json" >/dev/null || die "run $run is incomplete; an incomplete review can't be recorded"
    want=$pass; [[ $pass == recheck ]] && want=review
    lens=$(jq -r .lens "$run/meta.json")
    [[ $lens == "$want" ]] || die "a $pass pass needs a run with the $want lens; this run used $lens"
    upd --arg pass "$pass" --arg d "$run" --slurpfile m "$run/meta.json" --slurpfile o "$run/findings.json" '
      def rank: {"low": 1, "medium": 2, "high": 3}[.];
      .runs += [{pass: $pass, run_dir: $d} + ($m[0] | {profile, cli, model, effort, lens, session_id, range, head})]
      | if $pass == "risk" then
          .risk = $o[0]
          | .tier = (if .tier == null or ($o[0].tier | rank) > (.tier | rank) then $o[0].tier else .tier end)
        else . end
      # Verification gaps from the scorer are findings too: add the test, or decline with a reason.
      | (if $pass == "risk" then [$o[0].categories.verification.gaps // [] | to_entries[]
           | {id: "verification-\(.key + 1)", severity: "minor", category: "verification", file: null, line: null, summary: .value}]
         else $o[0].findings // [] end) as $new
      | .findings += [$new[] | {run_dir: $d, pass: $pass, id, severity, category, file, line, summary,
                                disposition: null, commit: null, reason: null}]'
    jq -r --arg d "$run" '"tier: \(.tier // "not scored")  open findings from this run: \([.findings[] | select(.run_dir == $d and .disposition == null)] | length)"' "$rec"
    ;;

  dispose)
    [[ $# -eq 4 ]] || die "usage: record.sh dispose <run-dir> <id> fixed|applied <commit> | declined <reason>"
    need; run=$(cd "$1" && pwd); id=$2; disp=$3; val=$4
    [[ $disp =~ ^(fixed|applied|declined)$ ]] || die "disposition must be fixed, applied or declined"
    [[ -n $val ]] || die "a $disp disposition needs a ${disp/declined/reason}"
    jq -e --arg d "$run" --arg id "$id" 'any(.findings[]; .run_dir == $d and .id == $id)' "$rec" >/dev/null || die "no finding $id from $run"
    if [[ $disp != declined ]]; then
      # Store the full SHA, so a ref like HEAD can't later point at a different commit.
      val=$(git rev-parse -q --verify "$val^{commit}") || die "no commit $4"
      mb=$(git merge-base "$(base_ref)" HEAD) || die "can't find the merge base of $(base_ref) and HEAD"
      # On the branch: an ancestor of HEAD, and not of the merge base (exit 1; any other code is an error).
      git merge-base --is-ancestor "$val" HEAD || die "commit $4 isn't on this branch"
      rc=0; git merge-base --is-ancestor "$val" "$mb" || rc=$?
      [[ $rc -eq 1 ]] || die "commit $4 isn't on this branch"
    fi
    upd --arg d "$run" --arg id "$id" --arg disp "$disp" --arg v "$val" '
      (.findings[] | select(.run_dir == $d and .id == $id)) |= . + {disposition: $disp}
        + (if $disp == "declined" then {reason: $v} else {commit: $v} end)'
    ;;

  tests)
    [[ $# -eq 2 && $2 =~ ^(pass|fail)$ ]] || die "usage: record.sh tests \"<command>\" pass|fail"
    need; upd --arg c "$1" --arg r "$2" --arg h "$(git rev-parse HEAD)" '.tests += [{command: $c, result: $r, commit: $h}]'
    ;;

  duplicates)
    # Open PRs that may already make this change: they have this branch or commit as their head, or change
    # a file this branch changes. A PR this one is stacked on, or that is stacked on it, isn't listed.
    # The gate runs this again when the PR opens, so it also catches a PR opened during the review.
    [[ $# -eq 0 || ( $# -eq 1 && $1 == --fork ) ]] || die "usage: record.sh duplicates [--fork]"
    need; fork=false; [[ $# -eq 0 ]] || fork=true
    repo=$(jq -r .repo "$rec"); head=$(git rev-parse HEAD)
    work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
    git -c core.quotePath=false diff --name-only --no-renames "$(git merge-base "$(base_ref)" HEAD)" HEAD >"$work/mine" \
      || die "couldn't list this branch's changes"
    timeout 20 gh pr list --repo "$repo" --state open --limit 1000 \
      --json number,url,isDraft,isCrossRepository,headRefName,headRefOid,baseRefName,changedFiles,files </dev/null >"$work/prs" \
      || die "couldn't list the open PRs in $repo"
    [[ $(jq length "$work/prs") -lt 1000 ]] || die "$repo has too many open PRs to list them all"
    # gh lists at most 100 files per PR, and only the new path of a renamed file, so get the full list for those PRs.
    mkdir "$work/files"
    jq -r '.[] | select(.changedFiles > (.files | length) or any(.files[]; .changeType == "RENAMED")) | .number' "$work/prs" \
      | REPO=$repo DIR=$work/files timeout 30 xargs -r -P 8 -I{} sh -c 'timeout 20 gh api --paginate "repos/$REPO/pulls/{}/files?per_page=100" \
          --jq ".[] | {pr: {}, path: .filename, old: .previous_filename}" >"$DIR/{}"' \
      || die "couldn't list the files of every open PR in $repo"
    find "$work/files" -type f -exec cat {} + >"$work/full"
    # Titles and branch names are left out: anyone can write them, and the agent reads this as the gate's own text.
    found=$(jq -r --arg h "$head" --arg b "$branch" --argjson fork "$fork" --rawfile mine "$work/mine" --slurpfile full "$work/full" --slurpfile rec "$rec" '
      ($mine | split("\n") | map(select(. != ""))) as $mine
      | $rec[0] as $r
      | .[]
      | .number as $n | .headRefOid as $o | .baseRefName as $t
      | ([$full[] | select(.pr == $n)] | if length > 0 then . else null end) as $all
      | ($all // .files) as $files
      | ([$files[] | .path, .old // empty] | unique | map(select(. as $p | $mine | index([$p])))) as $shared
      | "#\($n)\(if .isDraft then " (draft)" else "" end) \(.url)" as $pr
      | if .headRefOid == $h then "\($pr): already open for this commit; update that PR instead"
        elif (.headRefName == $r.base and (.isCrossRepository | not)) then empty
        elif .baseRefName == $b and $b != $r.base and ($fork | not) then empty
        elif ($r.distinct // {})[$n | tostring] | .head == $o and .base == $t then empty
        elif .headRefName == $b then "\($pr): has the same branch name"
        elif ($shared | length) > 0 then
          "\($pr): also changes \($shared[:5] | join(", "))\(if ($shared | length) > 5 then " and \(($shared | length) - 5) more" else "" end)"
        elif ($files | length) < .changedFiles then "\($pr): changes too many files to compare them all"
        else empty end' "$work/prs") || die "couldn't compare the open PRs in $repo"
    # What each PR was when listed, so a reason only covers the version the agent was told to read.
    upd --slurpfile prs "$work/prs" '.open_prs = ($prs[0] | map({("\(.number)"): {head: .headRefOid, base: .baseRefName}}) | add // {})'
    if [[ -n $found ]]; then echo "$found" >&2; exit 1; fi
    echo "no unexplained overlap with open PRs in $repo"
    ;;

  distinct)
    [[ $# -eq 2 && $1 =~ ^[1-9][0-9]*$ && $2 =~ [^[:space:]] ]] || die "usage: record.sh distinct <pr-number> \"<reason>\""
    # Tied to the PR's head and base when it was listed, so new commits or a retarget need another look.
    need
    jq -e --arg n "$1" '.open_prs // {} | has($n)' "$rec" >/dev/null || die "PR #$1 isn't in the last listing; run record.sh duplicates first"
    upd --arg n "$1" --arg r "$2" '.distinct = (.distinct // {}) + {($n): (.open_prs[$n] + {reason: $r})}'
    ;;

  finalize)
    need; upd --arg h "$(git rev-parse HEAD)" --arg mb "$(git merge-base "$(base_ref)" HEAD)" '.final = {head: $h, merge_base: $mb}'
    ;;

  check)
    need
    # For each commit a reviewer saw, how many of the branch's test files changed between it and HEAD
    # (1 if the commit is gone).
    test_counts=$(jq -r '[.runs[] | select(.pass == "review" or .pass == "recheck") | .head] | unique[]' "$rec" \
      | while read -r seen; do
          # A gone commit, or a failure to list the changes, counts as changed.
          n=1
          if git cat-file -e "$seen^{commit}" 2>/dev/null && list=$(branch_test_changes "$seen"); then
            n=$(grep -c . <<<"$list" || true)
          fi
          printf '%s %s\n' "$seen" "$n"
        done | jq -Rn '[inputs | split(" ") | {(.[0]): (.[1] | tonumber)}] | add // {}')
    # For each commit a reviewer saw, how many commits since then are anything but a recorded minor or nit
    # fix (a blocker or major fix, a revert, new work). A commit that also fixes a blocker or major finding
    # isn't a minor fix. If HEAD no longer contains the commit (gone, rewound or rebased), it counts as changed.
    fix_commits() { # full SHAs of the fix commits for findings matching the jq condition $1
      jq -r ".findings[] | select((.disposition == \"fixed\" or .disposition == \"applied\") and ($1)) | .commit // empty" "$rec" \
        | while read -r c; do [[ $c =~ ^[0-9a-f]{7,40}$ ]] && git rev-parse -q --verify "$c^{commit}" || true; done | sort -u
    }
    # Only an explicit minor or nit severity earns the exemption, and only for a commit that fixes nothing else.
    other_fixes=$(fix_commits '.severity != "minor" and .severity != "nit"')
    minor_fixes=$(fix_commits '.severity == "minor" or .severity == "nit"' | grep -vxF -e "${other_fixes:-none}" || true)
    unchecked_counts=$(jq -r '[.runs[] | select(.pass == "review" or .pass == "recheck") | .head] | unique[]' "$rec" \
      | while read -r seen; do
          # A failure to list the commits counts as changed too.
          n=1
          if git merge-base --is-ancestor "$seen" HEAD 2>/dev/null && list=$(git rev-list "$seen..HEAD"); then
            n=$(printf '%s' "$list" | grep -cvxF -e "${minor_fixes:-none}" || true)
          fi
          printf '%s %s\n' "$seen" "$n"
        done | jq -Rn '[inputs | split(" ") | {(.[0]): (.[1] | tonumber)}] | add // {}')
    problems=$(jq -r --arg h "$(git rev-parse HEAD)" --arg mb "$(git merge-base "$(base_ref)" HEAD)" --slurpfile rv "$REVIEWERS" \
      --argjson tests_since "$test_counts" --argjson unchecked_since "$unchecked_counts" '
      . as $r
      | ($rv[0].tiers[$r.tier // "high"][$r.author_cli] // []) as $required
      # Only the latest score counts; gaps from earlier scores are superseded.
      | ([$r.runs[] | select(.pass == "risk")] | last | .run_dir) as $latest_risk
      | [ (if $r.final == null then "not finalized (record.sh finalize)" else empty end),
          (if $r.final != null and $r.final.head != $h then "HEAD has moved since the record was finalized" else empty end),
          (if $r.final != null and $r.final.merge_base != $mb then "the base has changed since the record was finalized" else empty end),
          (if any($r.runs[]; .pass == "simplify") then empty else "no simplify pass" end),
          (if $r.tier == null then "no risk score" else empty end),
          (if ($r.risk.high_minimums // [] | length) > 0 and $r.risk.tier != "high"
           then "the latest risk score lists at-least-high minimums (\($r.risk.high_minimums | join(", "))) but scores \($r.risk.tier); resume the scorer"
           else empty end),
          ($required[] as $p | if any($r.runs[]; .pass == "review" and .profile == $p) then empty
                               else "missing the \($p) review the \($r.tier // "high") tier requires" end),
          (if ([$r.runs[] | select(.pass == "risk")] | last | .head) == $h then empty
           else "the latest risk score does not cover HEAD; resume the scorer" end),
          ($required[] as $p | [$r.runs[] | select((.pass == "review" or .pass == "recheck") and .profile == $p)] | last
           | if . == null or .head == $h then empty
             # Medium and High re-check every commit since the review except fixes for minor and nit findings,
             # unless they change tests: that is where a fix can hide a defect, so test changes need one at any tier.
             elif $r.tier != "low" and ($unchecked_since[.head] // 1) > 0 then
               "commits other than minor or nit fixes landed after the \($p) review; resume it to re-check them"
             elif ($tests_since[.head] // 1) > 0 then
               "test files changed after the \($p) review; resume it to re-check them (record.sh test-changes \(.head[0:7]))"
             else empty end),
          ($r.findings[] | select(.disposition == null and (.pass != "risk" or .run_dir == $latest_risk)) | "finding \(.id) from \(.pass) (\(.run_dir | split("/") | last)) has no disposition"),
          (if any($r.tests[]; .commit == $h) then empty else "no automated test run recorded at HEAD" end)
        ] | .[]' "$rec")
    if [[ -n $problems ]]; then echo "$problems" >&2; exit 1; fi
    echo "record complete: tier $(jq -r .tier "$rec")"
    ;;

  summary)
    # The Risk & Review section for the PR body. Its collapsed header carries the tier and review status.
    need
    jq -e .risk "$rec" >/dev/null || die "no risk score yet; run the risk pass first"
    # Existing tests the branch changed, listed so a human can check that none was weakened to pass.
    mb=$(git merge-base "$(base_ref)" HEAD)
    changed_tests=$(test_changes "$mb" existing | while IFS=$'\t' read -r st old new; do
        read -r added removed _ < <(git diff --numstat -M "$mb" HEAD -- ":(top)$old" ${new:+":(top)$new"} | head -1)
        jq -n --arg s "${st:0:1}" --arg p "$old" --arg n "$new" --arg a "${added:-0}" --arg d "${removed:-0}" \
          '{status: $s, path: $p, new: $n, added: $a, removed: $d}'
      done | jq -s .)
    jq -r --arg h "$(git rev-parse HEAD)" --slurpfile changed_tests <(printf '%s' "$changed_tests") '
      ($changed_tests[0]) as $changed_tests |
      def mark: {"low": "✅", "medium": "👀", "high": "⚠️", "n/a": ""}[.] // "";
      def cap: (.[0:1] | ascii_upcase) + .[1:];
      def name: {"alignment": "Alignment", "impact": "Impact", "verification": "Verification",
                 "rollback_cost": "Rollback Cost", "error_detection": "Error Detection"}[.];
      def count($n; $word): "\($n) \($word)\(if $n == 1 then "" else "s" end)";
      . as $r
      | ([$r.runs[] | select(.pass == "risk")] | last | .run_dir) as $latest_risk
      | [$r.findings[] | select(.disposition == "declined" and (.pass != "risk" or .run_dir == $latest_risk))] as $declined_all
      # Show the latest score. The record keeps the highest tier only to decide which reviews are required.
      | ($r.risk.tier // $r.tier) as $tier
      | ([$r.findings[] | select(.pass == "review" or .pass == "recheck")]) as $rf
      | ([$rf[] | select(.disposition == "fixed")] | length) as $fixed
      | ([$rf[] | select(.disposition == "declined")] | length) as $declined
      | ([$r.runs[] | select(.pass == "review") | .profile] | unique | join(" + ")) as $who
      | ([$r.runs[] | select(.pass == "review" or .pass == "recheck")] | last | .head // "") as $seen
      | "<details>",
        "<summary>Risk & Review: \($tier | cap) \($tier | mark) · reviewed by \($who) at \($seen[0:7])"
          + (if $seen != $h then ", later commits not reviewed" else "" end) + " · "
          + (if ($rf | length) == 0 then "no findings"
             else count($fixed; "finding") + " fixed, \($declined) declined" end)
          + "</summary>",
        ($r.risk.categories | to_entries[]
          | "", "**\(.key | name):** \(.value.rating) \(.value.rating | mark)", (.value.gaps[] | "- \(.)")),
        (if ($r.risk.minimums_applied | length) > 0 then "", "Minimum Tier: \($r.risk.minimums_applied | join("; "))" else empty end),
        "",
        "| Pass | Reviewer | Findings | Outcome |",
        "| --- | --- | --- | --- |",
        ($r.runs[] | select(.pass != "risk") | . as $run
          | [$r.findings[] | select(.run_dir == $run.run_dir)] as $f
          | "| \($run.pass | cap) | \($run.profile) | \($f | length) | "
            + (if ($f | length) == 0 then "none" else
                ([$f | group_by(.disposition)[] | "\(length) \(.[0].disposition)"] | join(", ")) end) + " |"),
        (if ($changed_tests | length) > 0 then
          "", "**Existing Tests Changed:**",
          ($changed_tests[:50][] | "- `\(.path)`: "
            + (if .status == "D" then "deleted" elif .status == "R" then "renamed to `\(.new)`" else "modified" end)
            + (if .added == "-" then " (binary)" else " (+\(.added)/-\(.removed))" end)),
          (if ($changed_tests | length) > 50 then "- and \(($changed_tests | length) - 50) more" else empty end)
         else empty end),
        (if ($declined_all | length) > 0 then
          "", "**Declined:**", ($declined_all[] | "- *\(.summary)*: \(.reason)")
         else empty end),
        "</details>",
        "",
        "<!-- crucible-pr: head=\($h) -->"' "$rec"
    ;;

  test-changes)
    # The branch's test files changed since <commit> (default: the merge base), for pointing a re-check at them.
    need; branch_test_changes "${1:-$(git merge-base "$(base_ref)" HEAD)}" || die "couldn't list the test changes"
    ;;

  label)
    # risk:<tier> for the latest score. A high PR also gets a risk-reason label for each at-least-high
    # minimum that applies (auth, data, realm), or risk-reason:score when only the ratings made it high.
    [[ $# -eq 1 ]] || die "usage: record.sh label <pr-number>"
    need
    jq -e .risk "$rec" >/dev/null || die "no risk score yet; run the risk pass first"
    jq -e '.risk.tier != "high" or (.risk | has("high_minimums"))' "$rec" >/dev/null \
      || die "the latest risk score has no high_minimums; resume the scorer to score it again"
    repo=$(jq -r .repo "$rec")
    pr=$(gh pr view "$1" --repo "$repo" --json headRefOid,labels </dev/null) || die "couldn't read PR #$1 in $repo"
    [[ $(jq -r .headRefOid <<<"$pr") == "$(git rev-parse HEAD)" ]] \
      || die "PR #$1's head isn't this branch's HEAD; label the PR this record reviewed, after pushing"
    want=$(jq -r '.risk | "risk:\(.tier)", (if .tier != "high" then empty
      elif (.high_minimums | length) > 0 then (.high_minimums | unique)[] | "risk-reason:\(.)"
      else "risk-reason:score" end)' "$rec")
    while read -r l; do
      case $l in
        risk:low) c=0e8a16 d="Merge risk: low" ;;
        risk:medium) c=fbca04 d="Merge risk: medium" ;;
        risk:high) c=d93f0b d="Merge risk: high" ;;
        risk-reason:auth) c=5319e7 d="High risk: authorization, authentication or widened access" ;;
        risk-reason:data) c=5319e7 d="High risk: EF migration or other irreversible data change" ;;
        risk-reason:realm) c=5319e7 d="High risk: Keycloak realm change" ;;
        risk-reason:score) c=5319e7 d="High risk from the category ratings, not an area minimum" ;;
        *) die "no color for label $l" ;;
      esac
      gh label create "$l" --repo "$repo" --color "$c" --description "$d" </dev/null >/dev/null 2>&1 || true
    done <<<"$want"
    stale=$(jq -r '.labels[].name' <<<"$pr" | { grep -E '^risk(-reason)?:' || true; } | { grep -vxF "$want" || true; })
    args=(--add-label "$(paste -sd, <<<"$want")")
    [[ -z $stale ]] || args+=(--remove-label "$(paste -sd, <<<"$stale")")
    gh pr edit "$1" --repo "$repo" "${args[@]}" </dev/null >/dev/null
    echo "$want"
    ;;

  path) echo "$rec" ;;
  *) die "usage: record.sh init|add-run|dispose|tests|duplicates|distinct|finalize|check|summary|test-changes|label|path ..." ;;
esac
