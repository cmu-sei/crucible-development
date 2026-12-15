#!/usr/bin/env python3
"""Unblind the grades, total them per side, and apply the improvement bar.

    tally.py <run-dir>

Reads cases.json, cases/<id>/case.json, labels/<id>.json, grades/<id>.json and the run dirs under runs/.
Prints markdown tables and the verdict, writes verdict.json, and exits 0 when the candidate passes, 1 when
it doesn't, 2 on missing or malformed input.

The bar: across all cases, with every run grading each known defect by the best grade any of that run's
reviewers got (caught 1, partial 0.5), the candidate must
  1. catch more in total than the baseline,
  2. score no lower than the baseline on any case, and
  3. have no more than 25% more not-real findings (nits excluded) than the baseline, or at most 1 more per
     case when the baseline has none.
Cost and time are reported, not judged.
"""
import json
import sys
from collections import defaultdict
from pathlib import Path

SCORE = {"caught": 1.0, "partial": 0.5, "missed": 0.0}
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
    all_cases = load(rd / "cases.json")["cases"]
    cases = [c for c in all_cases if not c.get("excluded")]
    if not cases:
        fail("no cases left to tally")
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
        grades = load(rd / "grades" / f"{cid}.json").get("runs", {})
        missing = set(labels) - set(grades)
        if missing:
            fail(f"case {cid}: no grades for {', '.join(sorted(missing))}")
        best = defaultdict(dict)   # (side, rep) -> {gt: best score}
        gts = set()
        for label, m in labels.items():
            g = grades[label]
            side, rep, prof = m["side"], m["rep"], m["profile"]
            if m.get("network"):
                network.append(f"{cid} {side}-r{rep}-{prof}: {m['network'][0][:100]}")
            reps[side][cid].add(rep)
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
        if reps["baseline"][cid] != reps["candidate"][cid]:
            fail(f"case {cid}: the sides have different runs ({sorted(reps['baseline'][cid])} vs "
                 f"{sorted(reps['candidate'][cid])}); rerun the missing ones")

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

    print("| Case | Role | Tier | Known defects | Runs | Baseline | Candidate | Not-real (B / C) |")
    print("| --- | --- | --- | --- | --- | --- | --- | --- |")
    for c in cases:
        cid = c["id"]
        print(f"| {c['pr']} | {c['role']} | {c['tier']} | {gt_count[cid]} | {len(reps['baseline'][cid])} | "
              f"{score['baseline'][cid]:g} | {score['candidate'][cid]:g} | {noise['baseline'][cid]} / {noise['candidate'][cid]} |")
    print()
    print("| Cases | Baseline | Candidate |")
    print("| --- | --- | --- |")
    for role in ("inspiring", "held-out", "clean"):
        ids = [c["id"] for c in cases if c["role"] == role]
        if ids:
            print(f"| {role} ({len(ids)}) | {sum(score['baseline'][i] for i in ids):g} | {sum(score['candidate'][i] for i in ids):g} |")
    print(f"| all | {tot['baseline']:g} | {tot['candidate']:g} |")
    print()
    print("| Reviewer | Side | Catches |")
    print("| --- | --- | --- |")
    for (side, prof), v in sorted(per_reviewer.items(), key=lambda kv: (kv[0][1], kv[0][0])):
        print(f"| {prof} | {side} | {v:g} |")
    print()
    print("| Side | Runs | Avg minutes per run | Claude cost (USD) | Codex tokens |")
    print("| --- | --- | --- | --- | --- |")
    for s in SIDES:
        usd, tok, secs, n = cost[s]
        print(f"| {s} | {n} | {secs / 60 / max(n, 1):.1f} | {usd:.2f} | {tok} |")
    print()
    for n in network:
        print(f"- fetched from the network, check for leaks: {n}")
    for c in all_cases:
        if c.get("excluded"):
            print(f"- excluded: {c['pr']} ({c.get('excluded')})")
    for name, ok in checks.items():
        print(f"- {'PASS' if ok else 'FAIL'}: {name}")
    if worse:
        print(f"  lower on: {', '.join(worse)}")
    print(f"\nVerdict: {'the candidate passes' if passed else 'the candidate does not pass'} "
          f"({tot['baseline']:g} -> {tot['candidate']:g} caught; not-real {nz['baseline']} -> {nz['candidate']}, limit {noise_limit:g})")
    (rd / "verdict.json").write_text(json.dumps({
        "passed": passed, "checks": checks, "total": tot, "not_real": nz, "noise_limit": noise_limit,
        "worse_cases": worse, "by_case": {s: dict(score[s]) for s in SIDES}}, indent=2) + "\n")
    sys.exit(0 if passed else 1)


if __name__ == "__main__":
    main()
