# Copyright 2026 Carnegie Mellon University. All Rights Reserved.
# Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.

#!/usr/bin/env python3
"""Unblind the grades, total them per side, and apply the improvement bar.

    tally.py <run-dir>

Reads cases.json, labels/<id>.json, grades/<id>.json, each side's reviewers.json and the run dirs under runs/.
Prints markdown tables and the verdict, writes them to tally.md, and exits 0 when the candidate passes, 1 when
it doesn't, 2 on missing or malformed input: a missing run, no held-out case left, or a run that fetched
from the network in a case without a "network_checked" note in cases.json.

The bar: across all cases, with every run grading each known defect by the best grade any of that run's
reviewers got (caught 1, partial 0.5), the candidate must
  1. catch more in total than the baseline,
  2. score no lower than the baseline on any case, and
  3. have no more than 25% more not-real findings (nits excluded) than the baseline, or at most 1 more per
     case when the baseline has none.
Cost and time are reported, not judged.
"""
import json
import re
import sys
from collections import defaultdict
from pathlib import Path

SCORE = {"caught": 1.0, "partial": 0.5, "missed": 0.0}
VERDICTS = {"real", "not_real", "nit"}
SIDES = ("baseline", "candidate")


def fail(msg):
    print(f"tally.py: {msg}", file=sys.stderr)
    sys.exit(2)


def load(path):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError) as e:
        fail(f"can't read {path}: {e}")


def run_cost(run_dir):
    """Claude: the session's cost, the largest total_cost_usd reported (a resumed session reports the
    running total, so the schema step's result.json includes the review before it). Codex: total tokens."""
    usd, tokens = 0.0, 0
    for f in ("code-review.jsonl", "events.jsonl"):
        p = run_dir / f
        if not p.exists():
            continue
        for line in p.read_text().splitlines():
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get("type") == "result":
                usd = max(usd, e.get("total_cost_usd") or 0)
            if e.get("type") == "turn.completed":
                u = e.get("usage") or {}
                tokens += (u.get("input_tokens") or 0) + (u.get("output_tokens") or 0)
    r = run_dir / "result.json"
    if r.exists():
        try:
            usd = max(usd, json.loads(r.read_text()).get("total_cost_usd") or 0)
        except ValueError:
            pass
    return usd, tokens


def run_seconds(run_dir):
    from datetime import datetime
    m = run_dir / "meta.json"
    if not m.exists():
        return 0
    meta = json.loads(m.read_text())
    f = "%Y-%m-%dT%H:%M:%SZ"
    try:
        return (datetime.strptime(meta["finished"], f) - datetime.strptime(meta["started"], f)).total_seconds()
    except (KeyError, ValueError):
        return 0


def main():
    if len(sys.argv) != 2:
        fail("usage: tally.py <run-dir>")
    rd = Path(sys.argv[1])
    # A case whose runs failed twice is marked "excluded" (with a reason) and left out of both sides.
    plan = load(rd / "cases.json")
    all_cases = plan["cases"]
    if not isinstance(plan.get("reps"), int) or plan["reps"] < 1:
        fail("cases.json has no \"reps\": run-all records the runs per side it planned (or add \"reps\": N by hand)")
    cases = [c for c in all_cases if not c.get("excluded")]
    if not cases:
        fail("no cases left to tally")
    for c in cases:
        # The tier the pre-PR review ran at, from prepare (the survey's label can have changed since).
        cj = rd / "cases" / c["id"] / "case.json"
        if cj.exists():
            c["tier"] = load(cj)["tier"]
        # The known defects: every GT id the ground truth names.
        gt = rd / "cases" / c["id"] / "ground-truth.md"
        if not gt.exists():
            fail(f"case {c['id']}: no cases/{c['id']}/ground-truth.md")
        c["gts"] = set(re.findall(r"\bGT\d+\b", gt.read_text()))
    if not any(c["role"] == "held-out" and c["gts"] for c in cases):
        fail("no held-out case with known defects left; the verdict would only show that the change fits the "
             "cases it was written from")
    # Each side's reviewers for a tier: every rep must have a run for each of them.
    tiers = {s: load(rd / "skills" / s / "crucible-review" / "reviewers.json")["tiers"] for s in SIDES}
    # score[side][case] = total over reps; noise[side][case] = not-real findings over every reviewer
    score = {s: defaultdict(float) for s in SIDES}
    noise = {s: defaultdict(int) for s in SIDES}
    reps = {s: defaultdict(set) for s in SIDES}
    per_reviewer = defaultdict(float)   # (side, profile) -> caught total
    cost = {s: [0.0, 0, 0.0, 0] for s in SIDES}   # usd, tokens, seconds, runs
    gt_count = {}
    network = []
    for c in cases:
        cid = c["id"]
        labels = load(rd / "labels" / f"{cid}.json")
        if not labels:
            fail(f"case {cid}: no run completed; rerun it, or mark it \"excluded\" in cases.json")
        grades = load(rd / "grades" / f"{cid}.json").get("runs", {})
        missing = set(labels) - set(grades)
        if missing:
            fail(f"case {cid}: no grades for {', '.join(sorted(missing))}")
        best = defaultdict(dict)   # (side, rep) -> {gt: best score}
        profiles = defaultdict(set)   # (side, rep) -> profiles that ran
        gts = set()
        for label, m in labels.items():
            g = grades[label]
            side, rep, prof = m["side"], m["rep"], m["profile"]
            # Every run grades exactly the known defects and gives every other finding a verdict.
            graded = set(g.get("grades", {}))
            if graded != c["gts"]:
                fail(f"case {cid} run {label}: grades {sorted(graded)}, but the ground truth lists {sorted(c['gts'])}")
            for o in g.get("other", []):
                if o.get("verdict") not in VERDICTS:
                    fail(f"case {cid} run {label}: verdict '{o.get('verdict')}' for {o.get('finding')} isn't real, not_real or nit")
            ids = {str(f.get("id")) for f in load(rd / "grading" / cid / f"{label}.json").get("findings", [])
                   if f.get("id") is not None}
            # Evidence is "<finding id>: <quote>": only the leading id counts, and only for a known defect the
            # run caught or partly caught. A catch has to point at a finding the run actually made.
            ev_ids = {}
            for gt_id, grade in g.get("grades", {}).items():
                if grade not in ("caught", "partial"):
                    continue
                ev = str(g.get("evidence", {}).get(gt_id, ""))
                lead = ev.split(":", 1)[0].strip() if ":" in ev else None
                if lead not in ids:
                    fail(f"case {cid} run {label}: {gt_id} is {grade} without evidence that starts with one of the "
                         "run's finding ids (\"F3: ...\")")
                ev_ids[gt_id] = {lead}
            cited = {o.get("finding") for o in g.get("other", [])} | set().union(*ev_ids.values())
            if ids - cited:
                fail(f"case {cid} run {label}: findings {sorted(ids - cited)} are neither GT evidence nor in other")
            if m.get("network"):
                if not c.get("network_checked"):
                    fail(f"case {cid}: run {side}-r{rep}-{prof} made {len(m['network'])} flagged network call(s), listed under "
                         f"network in runs/{cid}/{side}-r{rep}-{prof}/replay.json. Check every one: rerun or exclude the "
                         "case if any could see the PR or later commits, or add \"network_checked\": \"<what they fetched>\" "
                         "to the case in cases.json")
                network.append(f"{cid} {side}-r{rep}-{prof} ({len(m['network'])} calls): {c['network_checked']}")
            reps[side][cid].add(rep)
            profiles[(side, rep)].add(prof)
            for gt, grade in g.get("grades", {}).items():
                if grade not in SCORE:
                    fail(f"case {cid} run {label}: grade '{grade}' for {gt} isn't caught, partial or missed")
                gts.add(gt)
                v = SCORE[grade]
                best[(side, rep)][gt] = max(best[(side, rep)].get(gt, 0.0), v)
                per_reviewer[(side, prof)] += v
            noise[side][cid] += sum(1 for o in g.get("other", []) if o.get("verdict") == "not_real")
            usd, tok = run_cost(rd / "runs" / cid / f"{side}-r{rep}-{prof}")
            secs = run_seconds(rd / "runs" / cid / f"{side}-r{rep}-{prof}")
            cost[side][0] += usd; cost[side][1] += tok; cost[side][2] += secs; cost[side][3] += 1
        gt_count[cid] = len(gts)
        for (side, rep), d in best.items():
            score[side][cid] += sum(d.values())
        for (side, rep), have in profiles.items():
            want = set(tiers[side].get(c["tier"], {}).get("claude", []))
            if have != want:
                fail(f"case {cid}: {side} rep {rep} has runs for {sorted(have)}, but the {c['tier']} tier runs "
                     f"{sorted(want)}; rerun the missing ones")
        if reps["baseline"][cid] != reps["candidate"][cid]:
            fail(f"case {cid}: the sides have different runs ({sorted(reps['baseline'][cid])} vs "
                 f"{sorted(reps['candidate'][cid])}); rerun the missing ones")
    # Every case has the reps run-all planned, so a rep missing on both sides (or from every case) still shows.
    rep_sets = {c["id"]: reps["baseline"][c["id"]] for c in cases}
    if any(v != set(range(1, plan["reps"] + 1)) for v in rep_sets.values()):
        fail(f"run-all planned {plan['reps']} runs per side, but the cases have: "
             + ", ".join(f"{k} {sorted(v)}" for k, v in rep_sets.items()) + "; rerun the missing ones")
    if len({frozenset(v) for v in rep_sets.values()}) > 1:
        fail("the cases have different runs: " + ", ".join(f"{k} {sorted(v)}" for k, v in rep_sets.items())
             + "; rerun the missing ones")

    tot = {s: sum(score[s].values()) for s in SIDES}
    nz = {s: sum(noise[s].values()) for s in SIDES}
    worse = [c["id"] for c in cases if score["candidate"][c["id"]] < score["baseline"][c["id"]]]
    noise_limit = nz["baseline"] * 1.25 if nz["baseline"] > 0 else len(cases)
    checks = {
        "catches more in total": tot["candidate"] > tot["baseline"],
        "no case scores lower": not worse,
        "not-real findings within the limit": nz["candidate"] <= noise_limit,
    }
    passed = all(checks.values())

    out = []
    say = out.append
    say("| Case | Role | Tier | Known defects | Runs | Baseline | Candidate | Not-real (B / C) |")
    say("| --- | --- | --- | --- | --- | --- | --- | --- |")
    for c in cases:
        cid = c["id"]
        say(f"| {c['pr']} | {c['role']} | {c['tier']} | {gt_count[cid]} | {len(reps['baseline'][cid])} | "
              f"{score['baseline'][cid]:g} | {score['candidate'][cid]:g} | {noise['baseline'][cid]} / {noise['candidate'][cid]} |")
    say("")
    say("| Cases | Baseline | Candidate |")
    say("| --- | --- | --- |")
    for role in ("inspiring", "held-out", "clean"):
        ids = [c["id"] for c in cases if c["role"] == role]
        if ids:
            say(f"| {role} ({len(ids)}) | {sum(score['baseline'][i] for i in ids):g} | {sum(score['candidate'][i] for i in ids):g} |")
    say(f"| all | {tot['baseline']:g} | {tot['candidate']:g} |")
    say("")
    say("| Reviewer | Side | Catches |")
    say("| --- | --- | --- |")
    for (side, prof), v in sorted(per_reviewer.items(), key=lambda kv: (kv[0][1], kv[0][0])):
        say(f"| {prof} | {side} | {v:g} |")
    say("")
    say("| Side | Runs | Avg minutes per run | Claude cost (USD) | Codex tokens |")
    say("| --- | --- | --- | --- | --- |")
    for s in SIDES:
        usd, tok, secs, n = cost[s]
        say(f"| {s} | {n} | {secs / 60 / max(n, 1):.1f} | {usd:.2f} | {tok} |")
    say("")
    for n in network:
        say(f"- fetched from the network, checked: {n}")
    for c in all_cases:
        if c.get("excluded"):
            say(f"- excluded: {c['pr']} ({c.get('excluded')})")
    for name, ok in checks.items():
        say(f"- {'PASS' if ok else 'FAIL'}: {name}")
    if worse:
        say(f"  lower on: {', '.join(worse)}")
    held = [c["id"] for c in cases if c["role"] == "held-out"]
    hb, hc = sum(score["baseline"][i] for i in held), sum(score["candidate"][i] for i in held)
    say(f"- held-out cases: {hb:g} -> {hc:g} caught" + ("" if hc > hb else ", no gain: the change may only fit the cases it came from"))
    say(f"\nVerdict: {'the candidate passes' if passed else 'the candidate does not pass'} "
          f"({tot['baseline']:g} -> {tot['candidate']:g} caught; not-real {nz['baseline']} -> {nz['candidate']}, limit {noise_limit:g})")
    (rd / "tally.md").write_text("\n".join(out) + "\n")
    print("\n".join(out))
    sys.exit(0 if passed else 1)


if __name__ == "__main__":
    main()
