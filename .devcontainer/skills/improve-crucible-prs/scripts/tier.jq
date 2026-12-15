# The tier that picked a past PR's reviewers, shared by survey.sh and replay.sh (jq -L <scripts> 'include "tier"').
#
# $history: [{since: <epoch seconds the reviewers.json version landed on main>, tiers: {...}}], oldest first
# (from `replay.sh tier-history`). $created is the PR's createdAt (ISO 8601, UTC).
# A re-score after fixes can lower the header's tier (it shows the latest score) after the reviewers ran, so the
# answer is the lowest tier, at or above the header's, for which one author's lists fit what ran: that tier's
# reviewers all ran, and everyone who ran is in that tier's or a lower tier's list (a tier that went up adds the
# new tier's reviewers to the earlier ones). Lists are reviewers.json's as it stood when the PR opened. With no
# reviewer set, or none that fits, it's the header's tier.

def tiers_at($history; $created):
  ($created | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) as $c
  | ([$history[] | select(.since <= $c)] | last // $history[0]) | .tiers;

def tier_for($history; $created; $set; $header):
  tiers_at($history; $created) as $t
  | ["low", "medium", "high"] as $order
  | ($order | index($header // "low") // 0) as $from
  | if ($set | length) == 0 then $header
    else ([("claude", "codex") as $a
           | first(range($from; 3) as $i
                   | ($t[$order[$i]][$a] // []) as $own
                   | ([range(0; $i + 1) as $j | $t[$order[$j]][$a] // [] | .[]] | unique) as $all
                   | select(($own | length) > 0 and ($own - $set | length) == 0 and ($set - $all | length) == 0)
                   | $i)] | min) as $i
         | if $i == null then $header else $order[$i] end
    end;
