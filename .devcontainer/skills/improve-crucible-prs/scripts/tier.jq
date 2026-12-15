# The tier that picked a past PR's reviewers, shared by survey.sh and replay.sh (jq -L <scripts> 'include "tier"').
#
# $history: [{since: <epoch seconds the reviewers.json version landed on main>, tiers: {...}}], oldest first
# (from `replay.sh tier-history`). $created is the PR's createdAt (ISO 8601, UTC).
# A re-score after fixes can lower the header's tier (it shows the latest score) after the reviewers ran, so the
# answer is the lowest tier, at or above the header's, whose reviewers and those of the tiers below it (either
# author's lists, as reviewers.json stood when the PR opened) include everyone who ran. With no reviewer set,
# or none that fits, it's the header's tier.

def tiers_at($history; $created):
  ($created | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) as $c
  | ([$history[] | select(.since <= $c)] | last // $history[0]) | .tiers;

def tier_for($history; $created; $set; $header):
  tiers_at($history; $created) as $t
  | ["low", "medium", "high"] as $order
  | ($order | index($header // "low") // 0) as $from
  | if ($set | length) == 0 then $header
    else first(range($from; 3) as $i
               | select(([range(0; $i + 1) as $j | $t[$order[$j]] // {} | .claude // [], .codex // [] | .[]] | unique) as $all
                        | ($set - $all | length) == 0)
               | $order[$i]) // $header
    end;
