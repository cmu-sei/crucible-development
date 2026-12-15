#!/usr/bin/env bash
# Replay past PRs through two versions of the crucible-review reviewers, isolated from anything after the PR.
#
#   replay.sh skills <run-dir>                         copy this branch's crucible-review into skills/baseline and skills/candidate
#   replay.sh diff <run-dir>                           write and print change.patch (candidate vs baseline)
#   replay.sh first-body <owner/name> <pr>             print the PR's first title and body, as first posted
#   replay.sh prepare <run-dir> <case-id> <owner/name> <pr> <tier>
#                                                      leak-free clone at the head the pre-PR reviewers saw
#   replay.sh run <run-dir> <case-id> <side> <rep> <profile>
#                                                      one sandboxed review.sh run (side: baseline|candidate)
#   replay.sh run-all <run-dir> [runs-per-side] [jobs]  every case x side x rep x tier profile not yet complete (default 2, 4)
#   replay.sh blind <run-dir> <case-id>                copy a case's findings under random labels for the grader
#
# Layout under <run-dir> (reviewers see only their own clone, task and output; the grader sees grading/ and cases/):
#   cases/<id>/        case.json, ground-truth.md (private)
#   sandbox/<id>/      repo/ (the clone), task.md
#   runs/<id>/<side>-r<rep>-<profile>/   review.sh output
#   homes/<id>/<run>/  each reviewer's fresh $HOME
#   grading/<id>/      blinded findings; labels/<id>.json maps labels back (private)
set -euo pipefail

die() { echo "replay.sh: $*" >&2; exit 2; }
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
SKILLS_SRC=$(cd "$HERE/../.." && pwd)   # .devcontainer/skills
abs() { (cd "$1" && pwd); }

cmd=${1:-}; shift || true
case $cmd in
  skills)
    [[ $# -eq 1 ]] || die "usage: replay.sh skills <run-dir>"
    mkdir -p "$1"; rd=$(abs "$1")
    [[ ! -e $rd/skills ]] || die "$rd/skills already exists"
    top=$(git -C "$SKILLS_SRC" rev-parse --show-toplevel); rel=${SKILLS_SRC#"$top"/}
    for side in baseline candidate; do
      mkdir -p "$rd/skills/$side"
      # The committed version on this branch, not the working tree.
      git -C "$top" archive HEAD "$rel/crucible-review" "$rel/crucible-merge-risk" | tar -x -C "$rd/skills/$side" --strip-components=2
    done
    echo "$rd/skills/candidate/crucible-review"
    ;;

  diff)
    [[ $# -eq 1 ]] || die "usage: replay.sh diff <run-dir>"
    rd=$(abs "$1")
    (cd "$rd/skills" && diff -ru baseline candidate || true) >"$rd/change.patch"
    [[ -s $rd/change.patch ]] || die "the candidate doesn't differ from the baseline"
    cat "$rd/change.patch"
    ;;

  first-body)
    [[ $# -eq 2 ]] || die "usage: replay.sh first-body <owner/name> <pr>"
    # The first version is the edit with the earliest editedAt (its createdAt can tie with the next edit's).
    # The first title is the earliest rename's previousTitle: a later title can name a fix.
    gh api graphql -f query='query($o: String!, $n: String!, $pr: Int!) { repository(owner: $o, name: $n) {
        pullRequest(number: $pr) { title body userContentEdits(first: 100) { nodes { diff editedAt } }
          timelineItems(first: 100, itemTypes: [RENAMED_TITLE_EVENT]) { nodes { ... on RenamedTitleEvent { createdAt previousTitle } } } } } }' \
      -f o="${1%%/*}" -f n="${1#*/}" -F pr="$2" \
      | jq -r '.data.repository.pullRequest
          | "# " + ((.timelineItems.nodes | sort_by(.createdAt) | first | .previousTitle) // .title), "",
            ((.userContentEdits.nodes | map(select(.diff != null)) | sort_by(.editedAt) | first | .diff) // .body)'
    ;;

  prepare)
    [[ $# -eq 5 ]] || die "usage: replay.sh prepare <run-dir> <case-id> <owner/name> <pr> <tier>"
    mkdir -p "$1"; rd=$(abs "$1") id=$2 repo=$3 pr=$4 tier=$5
    [[ $tier =~ ^(low|medium|high)$ ]] || die "tier must be low, medium or high"
    url=https://github.com/$repo.git
    clone=$rd/sandbox/$id/repo tmp=$rd/cases/$id/tmp-bare
    # The head the pre-PR reviewers saw is the marker in the body as first posted, not the current one.
    marker=$(bash "$0" first-body "$repo" "$pr" | grep -oE 'crucible-pr: head=[0-9a-f]{7,40}' | head -1 | cut -d= -f2) || true
    [[ -n $marker ]] || die "$repo#$pr's first body has no crucible-pr marker"
    head=$(gh api "repos/$repo/commits/$marker" -q .sha) && [[ $head =~ ^[0-9a-f]{40}$ ]] \
      || die "can't resolve the reviewed head $marker in $repo"
    [[ ! -e $clone ]] || die "$clone already exists"
    mkdir -p "$rd/cases/$id" "$rd/sandbox/$id"
    base=$(gh pr view "$pr" --repo "$repo" --json baseRefName -q .baseRefName) || die "can't read $repo#$pr"
    # The fork point, computed in a throwaway bare repo that also holds the base branch's later history.
    git init -q --bare "$tmp"
    git -C "$tmp" fetch -q "$url" "+refs/heads/$base:refs/base" "+refs/pull/$pr/head:refs/pr" 2>/dev/null \
      || git -C "$tmp" fetch -q "$url" "+refs/heads/$base:refs/base"
    git -C "$tmp" cat-file -e "$head^{commit}" 2>/dev/null || git -C "$tmp" fetch -q "$url" "$head" \
      || die "can't fetch $head from $repo (force-pushed away?)"
    mb=$(git -C "$tmp" merge-base refs/base "$head") || die "no merge base between $base and $head"
    # The clone gets only the head and its ancestors: no branches, tags, remotes or later commits.
    git init -q "$clone"
    git -C "$clone" fetch -q --no-tags "$tmp" "$head"
    git -C "$clone" checkout -q --detach "$head"
    rm -f "$clone/.git/FETCH_HEAD" "$clone/.git/ORIG_HEAD"
    rm -rf "$tmp"
    [[ -z $(git -C "$clone" for-each-ref) ]] || die "the clone has refs; it must only have a detached HEAD"
    [[ $(git -C "$clone" rev-list --all | wc -l) -eq $(git -C "$clone" rev-list "$head" | wc -l) ]] \
      || die "the clone has commits beyond $head"
    git -C "$clone" merge-base --is-ancestor "$mb" "$head" || die "the merge base isn't in the clone"
    jq -n --arg id "$id" --arg repo "$repo" --argjson pr "$pr" --arg base "$base" --arg mb "$mb" --arg head "$head" --arg tier "$tier" \
      '{id: $id, repo: $repo, pr: $pr, base_branch: $base, merge_base: $mb, head: $head, tier: $tier}' >"$rd/cases/$id/case.json"
    echo "$id: $repo#$pr $mb..$head ($(git -C "$clone" rev-list --count "$mb..$head") commits, tier $tier)"
    ;;

  run)
    [[ $# -eq 5 ]] || die "usage: replay.sh run <run-dir> <case-id> <side> <rep> <profile>"
    rd=$(abs "$1") id=$2 side=$3 rep=$4 profile=$5
    [[ $side =~ ^(baseline|candidate)$ ]] || die "side must be baseline or candidate"
    c=$rd/cases/$id/case.json skill=$rd/skills/$side/crucible-review
    [[ -f $c ]] || die "no case $id (run prepare)"
    [[ -f $rd/sandbox/$id/task.md ]] || die "no task statement at sandbox/$id/task.md"
    [[ -f $rd/cases/$id/ground-truth.md ]] || die "write cases/$id/ground-truth.md before any run"
    command -v bwrap >/dev/null || die "bwrap (bubblewrap) is required to sandbox the reviewers"
    name=$side-r$rep-$profile out=$rd/runs/$id/$name home=$rd/homes/$id/$name
    [[ ! -e $out ]] || die "$out already exists"
    mkdir -p "$out" "$home/.codex" "$home/bin"
    clone=$rd/sandbox/$id/repo task=$rd/sandbox/$id/task.md
    range="$(jq -r .merge_base "$c")..$(jq -r .head "$c")"
    # The CLIs install under $HOME, which the sandbox replaces: link the resolved binaries instead.
    cl=$(readlink -f "$(command -v claude)") cx=$(readlink -f "$(command -v codex)")
    ln -sf "$cl" "$home/bin/claude"; ln -sf "$cx" "$home/bin/codex"
    ro=(--ro-bind "$clone" "$clone" --ro-bind "$task" "$task" --ro-bind "$rd/skills/$side" "$rd/skills/$side"
        --ro-bind "$cl" "$cl" --ro-bind "$(dirname "$(dirname "$cx")")" "$(dirname "$(dirname "$cx")")")
    # AWS credentials for Bedrock, mounted inside the fresh home (after it, so the home mount doesn't cover them).
    aws=(); [[ -d $HOME/.aws ]] && aws=(--ro-bind "$HOME/.aws" "$home/.aws")
    specs=/workspaces/crucible-development/design-specs
    [[ -d $specs ]] && ro+=(--ro-bind "$specs" "$specs")
    # Read-only everywhere except its own output dir and fresh $HOME (and an empty /tmp). Hidden: today's app
    # repos (/mnt/data), this workspace, /tmp (earlier replays), and the real $HOME (authoring transcripts,
    # memory, settings). Each reviewer sees only its own run.
    rc=0
    timeout "${REPLAY_TIMEOUT:-60m}" bwrap --ro-bind / / --dev /dev --proc /proc --tmpfs /mnt/data --tmpfs /workspaces --tmpfs /tmp --tmpfs "$HOME" \
      "${ro[@]}" --bind "$out" "$out" --bind "$home" "$home" "${aws[@]}" \
      --setenv HOME "$home" --setenv CODEX_HOME "$home/.codex" --setenv PATH "$home/bin:/usr/local/bin:/usr/bin:/bin" \
      --chdir "$clone" \
      bash "$skill/scripts/review.sh" run "$profile" review "$clone" "$range" "$task" "$out" >"$out/replay.log" 2>&1 || rc=$?
    # The sandbox can't cut the network (the CLIs need it), so flag any command that fetched from outside:
    # it could have seen later commits or the PR itself.
    net=$(cat "$out"/events*.jsonl "$out"/code-review.jsonl 2>/dev/null \
      | jq -r 'select(.type == "item.completed" or .type == "item.started" or .type == "assistant")
               | (.item.command? // (.message.content[]? | select(.type == "tool_use") | .input.command? // .input.url? // empty)) // empty' 2>/dev/null \
      | grep -E '(^|[^a-z])(curl|wget|gh|git (fetch|clone|pull|ls-remote)|https?://)([^a-z]|$)' | head -5 || true)
    jq -n --arg side "$side" --argjson rep "$rep" --arg profile "$profile" --argjson rc "$rc" --arg net "$net" \
      '{side: $side, rep: $rep, profile: $profile, exit_code: $rc, network: ($net | split("\n") | map(select(. != "")))}' >"$out/replay.json"
    [[ -z $net ]] || echo "$id $name: fetched from the network (see network in $out/replay.json)" >&2
    [[ $rc -eq 0 ]] || { echo "$id $name: incomplete (exit $rc; see $out/replay.log)" >&2; exit 1; }
    echo "$id $name: complete"
    ;;

  run-all)
    [[ $# -ge 1 ]] || die "usage: replay.sh run-all <run-dir> [runs-per-side] [jobs]"
    rd=$(abs "$1") reps=${2:-2} jobs=${3:-4}
    plan=$(mktemp); trap 'rm -f "$plan"' EXIT
    for c in "$rd"/cases/*/case.json; do
      id=$(jq -r .id "$c") tier=$(jq -r .tier "$c")
      for side in baseline candidate; do
        # Each side reviews the case the way its own reviewers.json reviews that tier (Claude author).
        for p in $(jq -r --arg t "$tier" '.tiers[$t].claude[]' "$rd/skills/$side/crucible-review/reviewers.json"); do
          for r in $(seq 1 "$reps"); do
            # Skip complete runs; an incomplete one is moved aside and retried.
            o=$rd/runs/$id/$side-r$r-$p
            if [[ -f $o/replay.json ]] && jq -e '.exit_code == 0' "$o/replay.json" >/dev/null; then continue; fi
            [[ -e $o ]] && mv "$o" "$o.failed-$(date +%s)" && rm -rf "$rd/homes/$id/$side-r$r-$p"
            printf '%s\n' "$rd $id $side $r $p" >>"$plan"
          done
        done
      done
    done
    echo "$(wc -l <"$plan") runs to do, $jobs at a time"
    rc=0; xargs -P "$jobs" -L 1 bash "$0" run <"$plan" || rc=$?
    exit $rc
    ;;

  blind)
    [[ $# -eq 2 ]] || die "usage: replay.sh blind <run-dir> <case-id>"
    rd=$(abs "$1") id=$2
    [[ ! -e $rd/grading/$id ]] || die "$rd/grading/$id already exists"
    mkdir -p "$rd/grading/$id" "$rd/labels"
    map='{}'
    for o in "$rd"/runs/"$id"/*/; do
      o=${o%/}; [[ -f $o/replay.json ]] && jq -e '.exit_code == 0' "$o/replay.json" >/dev/null || continue
      l=$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')
      jq '{summary, findings}' "$o/findings.json" >"$rd/grading/$id/$l.json"
      map=$(jq --arg l "$l" --slurpfile m "$o/replay.json" '. + {($l): $m[0]}' <<<"$map")
    done
    jq . <<<"$map" >"$rd/labels/$id.json"
    echo "$(jq length <<<"$map") runs blinded into grading/$id"
    ;;

  *) die "usage: replay.sh skills|diff|first-body|prepare|run|run-all|blind ..." ;;
esac
