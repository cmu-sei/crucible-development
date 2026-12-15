# Copyright 2026 Carnegie Mellon University. All Rights Reserved.
# Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.

#!/usr/bin/env python3
"""Pick the replay cases, holding some misses out before any change is written.

    pick-cases.py <run-dir> --group <group> [--tiers low,medium,high] [--inspiring 3] [--held-out 2] [--clean 1] [--seed N]

Reads <run-dir>/triage/misses.jsonl (one miss per line: id, repo, number, tier, group, raised_pre_pr) and
<run-dir>/survey/prs.jsonl. Writes <run-dir>/cases.json and prints which triage notes the person
writing the change may read: everything except the held-out PRs' notes.

A case is one PR. Held-out PRs are drawn at random from the target group first, then from other
groups. Misses a pre-PR reviewer raised are left out of the defect cases: the baseline already catches them,
so they can't show a difference. So are misses that needed another repo's code, which a replay can't see. The clean case is a closely reviewed PR with no triaged miss and no changes requested, or,
failing that, one a person approved with nothing after opening.
Exits 3 when there aren't enough misses for the held-out set, so the caller can widen the window.
"""
import argparse
import json
import random
import sys
from pathlib import Path


def load_jsonl(path):
    return [json.loads(line) for line in Path(path).read_text().splitlines() if line.strip()]


def key(r):
    return f"{r['repo']}#{r['number']}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run_dir")
    ap.add_argument("--group", required=True)
    ap.add_argument("--tiers", default="low,medium,high", help="tiers whose reviewers the change affects")
    ap.add_argument("--inspiring", type=int, default=3)
    ap.add_argument("--held-out", type=int, default=2)
    ap.add_argument("--clean", type=int, default=1)
    ap.add_argument("--seed", type=int, default=None)
    a = ap.parse_args()
    if a.held_out < 1:
        sys.exit("pick-cases.py: --held-out must be at least 1; without held-out cases the replay only fits the change")
    rd = Path(a.run_dir)
    out = rd / "cases.json"
    if out.exists():
        sys.exit(f"pick-cases.py: {out} already exists; the held-out set is picked once per change")
    seed = a.seed if a.seed is not None else random.SystemRandom().randrange(1 << 30)
    rng = random.Random(seed)
    tiers = set(a.tiers.split(","))

    # One record per miss id (the last wins), in case a PR was triaged twice.
    misses = list({m["id"]: m for m in load_jsonl(rd / "triage" / "misses.jsonl")}.values())
    any_miss = {key(m) for m in misses}
    misses = [m for m in misses if m.get("tier") in tiers]
    prs = {key(p): p for p in load_jsonl(rd / "survey" / "prs.jsonl")}
    by_pr = {}
    for m in misses:
        if not m.get("raised_pre_pr") and not m.get("other_repo"):
            by_pr.setdefault(key(m), []).append(m)
    in_group = sorted(k for k, ms in by_pr.items() if any(m["group"] == a.group for m in ms))
    other = sorted(k for k in by_pr if k not in in_group)
    if not in_group:
        sys.exit(f"pick-cases.py: no misses in group '{a.group}' at tiers {a.tiers}")

    notes = []
    # Hold out from the target group, keeping at least one PR there to write the change from.
    n_group = min(a.held_out, len(in_group) - 1)
    held = rng.sample(in_group, n_group)
    if n_group < a.held_out:
        extra = rng.sample(other, min(a.held_out - n_group, len(other)))
        if extra:
            notes.append(f"only {len(in_group)} PRs in '{a.group}': {len(extra)} held-out case(s) come from other groups")
        held += extra
    if len(held) < a.held_out:
        print(f"pick-cases.py: only {len(held)} of {a.held_out} held-out cases available; widen the survey window",
              file=sys.stderr)
        sys.exit(3)
    rest = [k for k in in_group if k not in held]
    inspiring = rng.sample(rest, min(a.inspiring, len(rest)))
    if len(inspiring) < a.inspiring:
        notes.append(f"only {len(inspiring)} inspiring case(s) available")

    clean_pool = sorted(k for k, p in prs.items() if p.get("closely_reviewed") and k not in any_miss
                        and p.get("changes_requested", 0) == 0 and p.get("tier") in tiers)
    clean = rng.sample(clean_pool, min(a.clean, len(clean_pool)))
    if len(clean) < a.clean:
        # Close human review is rare: fall back to PRs a person approved with nothing after opening.
        approved = sorted(k for k, p in prs.items() if k not in any_miss and k not in clean and p.get("human_reviews", 0) > 0
                          and p.get("signals", 0) == 0 and p.get("tier") in tiers)
        more = rng.sample(approved, min(a.clean - len(clean), len(approved)))
        if more:
            notes.append(f"{len(more)} clean case(s) were approved without written review, so a defect may have gone unnoticed")
        clean += more
    if len(clean) < a.clean:
        notes.append(f"only {len(clean)} clean case(s) available")

    def case(k, role):
        p = prs.get(k, {})
        ms = by_pr.get(k, [])
        return {"id": k.split("/")[-1].replace("#", "-").lower(), "pr": k, "role": role,
                "tier": (ms[0]["tier"] if ms else None) or p.get("tier"),
                "misses": [m["id"] for m in ms]}

    cases = [case(k, "inspiring") for k in inspiring] + [case(k, "held-out") for k in held] + [case(k, "clean") for k in clean]
    readable = sorted(m["id"] for m in misses if key(m) not in held)
    out.write_text(json.dumps({"group": a.group, "tiers": sorted(tiers), "seed": seed, "notes": notes,
                               "cases": cases, "readable_misses": readable}, indent=2) + "\n")
    for c in cases:
        print(f"{c['role']:<10} {c['pr']} ({c['tier']}, {len(c['misses'])} misses)")
    for n in notes:
        print(f"note: {n}")
    print("triage notes you may read while writing the change: " + (" ".join(readable) or "none"))


if __name__ == "__main__":
    main()
