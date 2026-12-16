#!/usr/bin/env python3
# Copyright 2026 Carnegie Mellon University. All Rights Reserved.
# Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.

"""Before/after screenshot tables for a docs PR body.

Run inside the docs worktree:

    screenshot_table.py <base> <head> [--repo cmu-sei/crucible] [--local DIR]

Finds every image under docs/**/img/ that the branch adds, deletes, renames, or modifies
between <base> and <head>. It pairs a deleted `name.png` or `name-vN.png` with the added
`name-vM.png` (the update-docs versioning rule), and prints one Markdown section per screenshot:
the doc heading it sits under, its alt text, and a two-column Before | After table.

Images are linked as raw.githubusercontent.com URLs pinned to <base> and <head>, so they keep
working after the PR merges and the old file is gone. <head> must be pushed first; the script
refuses otherwise. With --local DIR it instead copies both versions into DIR and links them by
relative path, for previewing a run that doesn't push.

Exit status: 0 (prints nothing when no screenshots changed); 1 when <head> isn't pushed.
"""
import argparse
import html
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

IMG = re.compile(r"^docs/.+/img/[^/]+\.(png|jpe?g|gif|webp|svg)$", re.I)
VERSION = re.compile(r"-v\d+$")


def git(*args: str) -> str:
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def stem_key(path: str) -> str:
    p = Path(path)
    return str(p.parent / VERSION.sub("", p.stem))


def version(path: str) -> int:
    """N for name-vN.png, 1 for an unversioned name.png."""
    m = re.search(r"-v(\d+)$", Path(path).stem)
    return int(m.group(1)) if m else 1


LINK = re.compile(r"!\[([^\]]*)\]\(\s*<?([^)\s>]+)")


def heading_before(lines):
    """The last Markdown heading in lines, skipping '#' comment lines inside code fences."""
    heading, fence = None, None
    for l in lines:
        m = re.match(r"^\s*(```|~~~)", l)
        if m:
            fence = None if fence == m.group(1) else (fence or m.group(1))
        elif fence is None and re.match(r"^#{1,6} ", l):
            heading = l.lstrip("#").strip()
    return heading


def reference(commit: str, path: str):
    """(markdown file, heading, alt text) of the first doc whose image link resolves to path.

    Several guides have images with the same file name, so a link counts only when it resolves,
    relative to the page that holds it, to this exact path."""
    try:
        hits = git("grep", "-n", "-F", Path(path).name, commit, "--", "docs").splitlines()
    except subprocess.CalledProcessError:
        return None, None, None
    for hit in hits:
        _, md, line, text = hit.split(":", 3)
        for m in LINK.finditer(text):
            target = m.group(2).split("#")[0]
            if os.path.normpath(os.path.join(os.path.dirname(md), target)) != os.path.normpath(path):
                continue
            return md, heading_before(git("show", f"{commit}:{md}").splitlines()[: int(line)]), m.group(1)
    return None, None, None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("base")
    ap.add_argument("head")
    ap.add_argument("--repo", default="cmu-sei/crucible", help="owner/name the head commit is pushed to")
    ap.add_argument("--local", metavar="DIR", help="copy images into DIR and link them relatively")
    a = ap.parse_args()
    head = git("rev-parse", a.head).strip()
    # Compare from where the branch forked, so main's later commits (or a merge of main into the
    # branch) don't show up as this PR's screenshots.
    base = git("merge-base", a.base, head).strip()

    if not a.local and not git("branch", "-r", "--contains", head).strip():
        print(f"error: {head[:7]} isn't on any remote branch; push it first (or use --local)", file=sys.stderr)
        return 1

    added, deleted, pairs = {}, {}, []
    # No rename detection: two screenshots of similar views can look alike to git, so a deleted
    # image could pair with an unrelated new one. Replacements pair by their versioned name.
    for row in git("diff", "--name-status", "--no-renames", base, head, "--", "docs").splitlines():
        status, *paths = row.split("\t")
        if not all(IMG.match(p) for p in paths):
            continue
        if status == "M":
            pairs.append((paths[0], paths[0]))
        elif status == "A":
            added.setdefault(stem_key(paths[0]), []).append(paths[0])
        elif status == "D":
            deleted.setdefault(stem_key(paths[0]), []).append(paths[0])
    # Several files can share a key (x.png and a leftover x-v2.png): pair the newest of each side,
    # and list the rest as new or removed.
    for key in sorted(set(added) & set(deleted)):
        old = max(deleted[key], key=version)
        new = max(added[key], key=version)
        deleted[key].remove(old)
        added[key].remove(new)
        pairs.append((old, new))
    pairs += [(None, p) for p in sorted(p for v in added.values() for p in v)]
    pairs += [(p, None) for p in sorted(p for v in deleted.values() for p in v)]
    if not pairs:
        return 0

    def url(commit: str, path: str) -> str:
        if not a.local:
            return f"https://raw.githubusercontent.com/{a.repo}/{commit}/{path}"
        out = Path(a.local) / ("before" if commit == base else "after") / path
        out.parent.mkdir(parents=True, exist_ok=True)
        with open(out, "wb") as f:
            f.write(subprocess.run(["git", "show", f"{commit}:{path}"], check=True, capture_output=True).stdout)
        return str(out.relative_to(a.local))

    def cell(commit, path, alt, missing):
        if path is None:
            return f"_{missing}_"
        text = html.escape(alt or Path(path).name, quote=True).replace("|", "&#124;")
        return f'<img src="{url(commit, path)}" alt="{text}">'

    out = []
    for old, new in sorted(pairs, key=lambda p: p[1] or p[0]):
        md_new, heading_new, alt_new = reference(head, new) if new else (None, None, None)
        md_old, heading_old, alt_old = reference(base, old) if old else (None, None, None)
        md, heading, alt = (md_new, heading_new, alt_new) if new else (md_old, heading_old, alt_old)
        names = " -> ".join(f"`{Path(p).name}`" for p in (old, new) if p) if old != new else f"`{Path(new).name}`"
        kind = "new" if old is None else "removed" if new is None else "updated"
        where = f"{heading} ({md})" if heading else (md or (new or old))
        out += [f"#### {where}", "", f"{kind}: {names}" + (f" - {html.escape(alt)}" if alt else ""), "",
                "| Before | After |", "| --- | --- |",
                f"| {cell(base, old, alt_old, 'none: new screenshot')} | {cell(head, new, alt_new, 'removed')} |", ""]
    print("\n".join(out).rstrip())
    return 0


if __name__ == "__main__":
    sys.exit(main())
