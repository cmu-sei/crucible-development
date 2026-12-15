#!/usr/bin/env bash
# Find PRs opened through crucible-pr in a window and record what happened after each one opened.
#
#   survey.sh [--days N | --since YYYY-MM-DD] [--until YYYY-MM-DD] [--org cmu-sei] <out-dir>
#
# Writes <out-dir>/prs.jsonl (one object per crucible-pr PR) and prints the count.
# A crucible-pr PR is one whose body carries the `<!-- crucible-pr: head=<sha> -->` marker.
# Default window: the last 30 days. Read-only on GitHub.
set -euo pipefail

die() { echo "survey.sh: $*" >&2; exit 2; }
REVIEWERS=$(cd "$(dirname "$(readlink -f "$0")")/../../crucible-review" && pwd)/reviewers.json
days=30 since="" until="" org=cmu-sei out=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --days) days=$2; shift 2 ;;
    --since) since=$2; shift 2 ;;
    --until) until=$2; shift 2 ;;
    --org) org=$2; shift 2 ;;
    -*) die "unknown option $1" ;;
    *) out=$1; shift ;;
  esac
done
[[ -n $out ]] || die "usage: survey.sh [--days N | --since YYYY-MM-DD] [--until YYYY-MM-DD] [--org ORG] <out-dir>"
[[ $days =~ ^[0-9]+$ ]] || die "--days takes a number"
until=${until:-$(date -u +%F)}
[[ $days =~ ^[1-9][0-9]*$ ]] || die "--days must be a positive number"
since=${since:-$(date -u -d "$until - $((days - 1)) days" +%F)}
date -d "$since" >/dev/null 2>&1 && date -d "$until" >/dev/null 2>&1 || die "dates must be YYYY-MM-DD"
mkdir -p "$out"
raw=$(mktemp); trap 'rm -f "$raw"' EXIT

# GitHub search returns at most 1000 results per query, so query a week at a time.
query='query($q: String!, $after: String) {
  search(query: $q, type: ISSUE, first: 50, after: $after) {
    pageInfo { hasNextPage endCursor }
    nodes { ... on PullRequest {
      number url title body createdAt state mergedAt closedAt
      author { login }
      repository { nameWithOwner }
      labels(first: 20) { nodes { name } }
      reviews(first: 100) { nodes { author { login __typename } state submittedAt body } }
      reviewThreads(first: 100) { nodes { comments(first: 50) { nodes { author { login __typename } createdAt } } } }
      comments(first: 100) { nodes { author { login __typename } createdAt } }
      commits(last: 100) { nodes { commit { oid committedDate } } }
      timelineItems(first: 50, itemTypes: [CROSS_REFERENCED_EVENT]) { nodes { ... on CrossReferencedEvent {
        source { ... on PullRequest { url createdAt } } } } }
    } }
  }
}'
# Both ends are inclusive: stop is the day after --until.
start=$since stop=$(date -u -d "$until + 1 day" +%F)
while [[ $(date -d "$start" +%s) -lt $(date -d "$stop" +%s) ]]; do
  end=$(date -u -d "$start + 7 days" +%F)
  [[ $(date -d "$end" +%s) -gt $(date -d "$stop" +%s) ]] && end=$stop
  q="org:$org is:pr created:$start..$(date -u -d "$end - 1 day" +%F)"
  after=null
  while :; do
    args=(-f query="$query" -f q="$q")
    [[ $after != null ]] && args+=(-f after="$after")
    page=$(timeout 120 gh api graphql "${args[@]}") || die "GitHub query failed (or timed out) for $q"
    jq -c '.data.search.nodes[] | select(.body // "" | test("<!-- crucible-pr: head=[0-9a-f]{7,40}"))' <<<"$page" >>"$raw"
    [[ $(jq -r .data.search.pageInfo.hasNextPage <<<"$page") == true ]] || break
    after=$(jq -r .data.search.pageInfo.endCursor <<<"$page")
  done
  start=$end
done

# One record per PR. "Human" means not a bot and not the PR's author (agents post as the author).
jq -c --slurpfile rj "$REVIEWERS" '
  # The tier that picked the reviewers: the highest whose reviewers all ran (Claude-author lists, then Codex).
  # The risk label and the header show the latest score, which a re-score can lower afterwards.
  def tier_of($set): first(("claude", "codex") as $a | ("high", "medium", "low") as $t
    | select(($rj[0].tiers[$t][$a] // []) as $l | ($l | length) > 0 and ($l - $set | length) == 0) | $t) // null;
  def human($a): (.author.__typename // "User") != "Bot" and (.author.login // "" | test("\\[bot\\]$") | not)
                 and (.author.login // "") != $a;
  .author.login as $a | .createdAt as $c
  | (.body | capture("<!-- crucible-pr: head=(?<h>[0-9a-f]{7,40})").h) as $head
  | (.body | capture("<summary>Risk & [Rr]eview: [^<]*?reviewed by (?<r>[a-z0-9+ -]+?) at").r // "" ) as $rv
  | [.reviews.nodes[] | select(human($a))] as $hr
  | [.reviewThreads.nodes[].comments.nodes[] | select(human($a))] as $hrc
  | [.comments.nodes[] | select(human($a))] as $hc
  | [.commits.nodes[] | select(.commit.committedDate > $c) | .commit.oid] as $after
  # A follow-up fix opens after the PR merged or closed; PRs opened alongside it (a batch, a stack) are not fixes.
  | (.mergedAt // .closedAt) as $done
  | [.timelineItems.nodes[].source | select(.url? // "" | test("/pull/")) | select($done != null and .createdAt > $done) | .url] as $followups
  | {repo: .repository.nameWithOwner, number, url, title, author: $a, created: $c, state,
     merged_at: .mergedAt, closed_at: .closedAt,
     tier: (tier_of($rv | split(" + ") | map(select(. != "")))
            // ([.labels.nodes[].name | select(startswith("risk:")) | ltrimstr("risk:")] | first) // null),
     reviewers: ($rv | split(" + ") | map(select(. != ""))),
     marker_head: $head,
     human_reviews: ($hr | length),
     changes_requested: ([$hr[] | select(.state == "CHANGES_REQUESTED")] | length),
     human_review_comments: ($hrc | length),
     human_comments: ($hc | length),
     commits_after_open: ($after | length),
     referenced_by: [.timelineItems.nodes[].source.url // empty | select(test("/pull/"))],
     follow_up_prs: ($followups | length),
     closely_reviewed: (($hrc | length) > 0 or any($hr[]; (.body // "") != "")),
     signals: (([$hr[] | select(.state == "CHANGES_REQUESTED" or (.body // "") != "")] | length)
               + ($hrc | length) + ($hc | length) + ($after | length) + ($followups | length))}' \
  "$raw" | jq -sc 'unique_by(.url)[]' >"$out/prs.jsonl"

echo "$(wc -l <"$out/prs.jsonl") crucible-pr PRs in $org from $since to $until (with signals: $(jq -s '[.[] | select(.signals > 0)] | length' "$out/prs.jsonl"))"
