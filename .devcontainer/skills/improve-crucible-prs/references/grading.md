# Grading brief: one replay case, blind

You're given a run directory (`$RD`) and one case id. Grade every run of the case against its known defects, without knowing which runs came from which reviewer setup.

Read only:
- `$RD/cases/<id>/ground-truth.md`
- `$RD/grading/<id>/*.json` (one file per run, named by a random label)
- the case's code at `$RD/sandbox/<id>/repo`

Don't open `$RD/runs`, `$RD/labels`, `$RD/homes`, `$RD/skills` or `$RD/change.patch`. They reveal the setups.

If a finding turns on a dependency's code that isn't in the clone, read that package at the version the clone pins (its lockfile or project file), from the package registry. Note in the finding's `note` that you did. Don't check findings against the app's current code in `/mnt/data/crucible` or on GitHub: it has changed since the head.

For each run (each label):

- **Known defects.** For each `GT` item, grade it `caught`, `partial` or `missed` by its catch criterion. For caught and partial, the evidence is exactly one finding id, a colon, and a short verbatim quote: `F3: "..."`. A finding counts only if it states the mechanism; a vague "consider edge cases" is missed. Grade the finding's content, not its severity.
- **Other findings.** For every finding that isn't the evidence for a caught or partial `GT` item, give one verdict, including a finding that attempts a `GT` item too vaguely to count:
  - `real`: a real defect, checked against the code at the head;
  - `not_real`: wrong, or not a defect in this change;
  - `nit`: style or polish.

Write `$RD/grades/<id>.json`:

```json
{"case": "<id>", "runs": {
  "<label>": {
    "grades": {"GT1": "caught", "GT2": "missed"},
    "evidence": {"GT1": "F3: \"...\""},
    "other": [{"finding": "F1", "verdict": "real", "note": "..."}]
  }
}}
```

Every label in `grading/<id>/` needs an entry. A clean case has an empty `grades` object.

Reply with one line per label: its known-defect grades and its counts of real, not_real and nit findings.
