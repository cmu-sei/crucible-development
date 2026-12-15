#!/usr/bin/env bash
# Replay past PRs through two versions of the crucible-review reviewers, isolated from anything after the PR.
#
#   replay.sh skills <run-dir>                         copy this branch's crucible-review into skills/baseline and skills/candidate
#   replay.sh diff <run-dir>                           write and print change.patch (candidate vs baseline)
#   replay.sh first-body <owner/name> <pr>             print the PR's first title and body, as first posted
#   replay.sh reviewed <owner/name> <pr>               print, as JSON, the head, tier and reviewers the pre-PR review had
#   replay.sh tier-history [--fetch]                   print every version of reviewers.json's tiers on main, with its date
#   replay.sh prepare <run-dir> <case-id> <owner/name> <pr>
#                                                      leak-free clone at the head the pre-PR reviewers saw
#   replay.sh run <run-dir> <case-id> <side> <rep> <profile>
#                                                      one sandboxed review.sh run (side: baseline|candidate)
#   replay.sh run-all <run-dir> [runs-per-side] [jobs]  every case x side x rep x tier profile not yet complete (default 2, 4)
#   replay.sh blind <run-dir> <case-id>                copy a case's findings under random labels for the grader
#
# Layout under <run-dir> (reviewers see only their own clone, task and output; the grader sees grading/ and cases/):
#   cases/<id>/        case.json, ground-truth.md (private)
#   sandbox/<id>/      repo/ (the clone), task.md, design-specs/ (as of the PR's opening)
#   runs/<id>/<side>-r<rep>-<profile>/   review.sh output
#   homes/<id>/<run>/  each reviewer's fresh $HOME
#   grading/<id>/      blinded findings; labels/<id>.json maps labels back (private)
set -euo pipefail

die() { echo "replay.sh: $*" >&2; exit 2; }
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
SKILLS_SRC=$(cd "$HERE/../.." && pwd)   # .devcontainer/skills
DEV_TOP=$(git -C "$SKILLS_SRC" rev-parse --show-toplevel)
SPECS=/workspaces/crucible-development/design-specs   # the path the review lenses name
abs() { (cd "$1" && pwd); }
ghq() { timeout 120 gh "$@"; }   # a hung GitHub call fails instead of blocking the run

cmd=${1:-}; shift || true
case $cmd in
  skills)
    [[ $# -eq 1 ]] || die "usage: replay.sh skills <run-dir>"
    mkdir -p "$1"; rd=$(abs "$1")
    [[ ! -e $rd/skills ]] || die "$rd/skills already exists"
    rel=${SKILLS_SRC#"$DEV_TOP"/}
    for side in baseline candidate; do
      mkdir -p "$rd/skills/$side"
      # The committed version on this branch, not the working tree.
      git -C "$DEV_TOP" archive HEAD "$rel/crucible-review" "$rel/crucible-merge-risk" | tar -x -C "$rd/skills/$side" --strip-components=2
    done
    echo "$rd/skills/candidate/crucible-review"
    ;;

  diff)
    [[ $# -eq 1 ]] || die "usage: replay.sh diff <run-dir>"
    rd=$(abs "$1")
    # -N so a file the candidate adds is in the patch, not just named.
    (cd "$rd/skills" && diff -ruN baseline candidate || true) >"$rd/change.patch"
    [[ -s $rd/change.patch ]] || die "the candidate doesn't differ from the baseline"
    cat "$rd/change.patch"
    ;;

  first-body)
    [[ $# -eq 2 ]] || die "usage: replay.sh first-body <owner/name> <pr>"
    # The first version is the edit with the earliest editedAt (its createdAt can tie with the next edit's).
    # The first title is the earliest rename's previousTitle: a later title can name a fix.
    resp=$(ghq api graphql -f query='query($o: String!, $n: String!, $pr: Int!) { repository(owner: $o, name: $n) {
        pullRequest(number: $pr) { title body userContentEdits(first: 100) { totalCount nodes { diff editedAt } }
          timelineItems(first: 100, itemTypes: [RENAMED_TITLE_EVENT]) { nodes { ... on RenamedTitleEvent { createdAt previousTitle } } } } } }' \
      -f o="${1%%/*}" -f n="${1#*/}" -F pr="$2") || die "can't read $1#$2"
    [[ $(jq '.data.repository.pullRequest.userContentEdits.totalCount' <<<"$resp") -le 100 ]] \
      || die "$1#$2 has more than 100 body edits, so the first version may not be in the first page: skip it"
    jq -r '.data.repository.pullRequest
        | "# " + ((.timelineItems.nodes | sort_by(.createdAt) | first | .previousTitle) // .title), "",
          ((.userContentEdits.nodes | map(select(.diff != null)) | sort_by(.editedAt) | first | .diff) // .body)' <<<"$resp"
    ;;

  tier-history)
    [[ $# -eq 0 || $* == --fetch ]] || die "usage: replay.sh tier-history [--fetch]"
    rel=${SKILLS_SRC#"$DEV_TOP"/}/crucible-review/reviewers.json
    # A stale origin/main would resolve newer PRs against older tier lists. survey.sh fetches once per run
    # (read-only, leaving FETCH_HEAD alone); the parallel triage and prep calls after it only read.
    if [[ ${1:-} == --fetch ]]; then
      timeout 120 git -C "$DEV_TOP" fetch -q --no-write-fetch-head origin main 2>/dev/null \
        || echo "replay.sh: couldn't fetch origin/main; tier lists may be out of date" >&2
    fi
    { git -C "$DEV_TOP" log --first-parent --format='%H %ct' origin/main -- "$rel" 2>/dev/null | while read -r h t; do
        git -C "$DEV_TOP" show "$h:$rel" | jq -c --argjson t "$t" '{since: $t, tiers}'; done
      # Nothing on main yet: this branch's version.
      jq -c '{since: 0, tiers}' "$SKILLS_SRC/crucible-review/reviewers.json"
    } | jq -sc 'sort_by(.since) | if length > 1 then map(select(.since > 0)) else . end'
    ;;

  reviewed)
    [[ $# -eq 2 ]] || die "usage: replay.sh reviewed <owner/name> <pr>"
    # From the first body: the Risk & Review header names the commit the reviewers saw ("reviewed by ... at <sha>").
    # The marker is HEAD when the section was written, which can be later (", later commits not reviewed").
    # The tier comes from the reviewer set (see tier.jq): the header shows the latest score, which can be lower.
    body=$(bash "$0" first-body "$1" "$2")
    created=$(ghq pr view "$2" --repo "$1" --json createdAt -q .createdAt) || die "can't read $1#$2"
    jq -Rs -L "$HERE" --argjson hist "$(bash "$0" tier-history)" --arg created "$created" 'include "tier";
      ([capture("<!-- crucible-pr: head=(?<m>[0-9a-f]{7,40})").m] | first) as $m
      | ([capture("<summary>Risk & [Rr]eview: (?<t>[A-Za-z]+)[^<]*?reviewed by (?<r>[a-z0-9+ -]+?) at (?<h>[0-9a-f]{7,40})(?<rest>[^<]*)</summary>")] | first // {}) as $s
      | (($s.r // "") | split(" + ") | map(select(. != ""))) as $rv
      | (($s.t // "") | ascii_downcase | select(test("^(low|medium|high)$")) // null) as $ht
      | {head: ($s.h // $m), marker: $m, tier: tier_for($hist; $created; $rv; $ht), header_tier: $ht, reviewers: $rv,
         later_not_reviewed: (($s.rest // "") | test("later commits not (re-)?reviewed"))}' <<<"$body"
    ;;

  prepare)
    [[ $# -eq 4 ]] || die "usage: replay.sh prepare <run-dir> <case-id> <owner/name> <pr>"
    mkdir -p "$1"; rd=$(abs "$1") id=$2 repo=$3 pr=$4
    url=https://github.com/$repo.git
    clone=$rd/sandbox/$id/repo tmp=$rd/cases/$id/tmp-bare
    [[ ! -e $clone ]] || die "$clone already exists"
    rv=$(bash "$0" reviewed "$repo" "$pr")
    short=$(jq -r '.head // empty' <<<"$rv") tier=$(jq -r '.tier // empty' <<<"$rv")
    [[ -n $short ]] || die "$repo#$pr's first body has no crucible-pr marker"
    [[ -n $tier ]] || die "$repo#$pr's first body has no Risk & Review tier"
    head=$(ghq api "repos/$repo/commits/$short" -q .sha) && [[ $head =~ ^[0-9a-f]{40}$ ]] \
      || die "can't resolve the reviewed head $short in $repo"
    info=$(ghq api graphql -f query='query($o: String!, $n: String!, $pr: Int!) { repository(owner: $o, name: $n) {
        pullRequest(number: $pr) { baseRefName createdAt
          timelineItems(first: 20, itemTypes: [BASE_REF_CHANGED_EVENT, AUTOMATIC_BASE_CHANGE_SUCCEEDED_EVENT, BASE_REF_FORCE_PUSHED_EVENT]) {
            nodes { __typename } } } } }' \
      -f o="${repo%%/*}" -f n="${repo#*/}" -F pr="$pr" | jq -c .data.repository.pullRequest) || die "can't read $repo#$pr"
    base=$(jq -r .baseRefName <<<"$info") created=$(jq -r .createdAt <<<"$info")
    # A stacked PR retargeted after its parent merged (by hand or by GitHub), or a base that was force-pushed,
    # no longer has the base it was reviewed against.
    # (Count nodes: totalCount ignores the itemTypes filter.)
    [[ $(jq '.timelineItems.nodes | length' <<<"$info") -eq 0 ]] \
      || die "$repo#$pr's base was changed or force-pushed after it opened, so the reviewed range can't be rebuilt: exclude it"
    mkdir -p "$rd/cases/$id" "$rd/sandbox/$id"
    # The fork point, against the base as it was when the PR opened (today's base may already contain the head).
    git init -q --bare "$tmp"
    timeout 10m git -C "$tmp" fetch -q "$url" "+refs/heads/$base:refs/base" "+refs/pull/$pr/head:refs/pr" 2>/dev/null \
      || timeout 10m git -C "$tmp" fetch -q "$url" "+refs/heads/$base:refs/base" || die "can't fetch $base from $repo"
    git -C "$tmp" cat-file -e "$head^{commit}" 2>/dev/null || timeout 10m git -C "$tmp" fetch -q "$url" "$head" \
      || die "can't fetch $head from $repo (force-pushed away?)"
    base_then=$(git -C "$tmp" rev-list -1 --first-parent --before="$created" refs/base) \
      && [[ -n $base_then ]] || die "no commit on $base before $created"
    mb=$(git -C "$tmp" merge-base "$base_then" "$head") || die "no merge base between $base and $head"
    [[ $mb != "$head" ]] || die "$head was already in $base when the PR opened: nothing to review"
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
    # The design specs as they were when the PR opened: later specs can describe the very defect.
    specs_rev=$(git -C "$DEV_TOP" rev-list -1 --first-parent --before="$created" origin/main 2>/dev/null || true)
    if [[ -n $specs_rev ]] && git -C "$DEV_TOP" cat-file -e "$specs_rev:design-specs" 2>/dev/null; then
      git -C "$DEV_TOP" archive "$specs_rev" design-specs | tar -x -C "$rd/sandbox/$id"
    fi
    jq -n --arg id "$id" --arg repo "$repo" --argjson pr "$pr" --arg base "$base" --arg mb "$mb" --arg head "$head" \
      --arg tier "$tier" --arg created "$created" --arg specs "${specs_rev:-}" --argjson rv "$rv" \
      '{id: $id, repo: $repo, pr: $pr, base_branch: $base, created: $created, merge_base: $mb, head: $head, tier: $tier,
        reviewers: $rv.reviewers, later_not_reviewed: $rv.later_not_reviewed, specs_rev: $specs}' >"$rd/cases/$id/case.json"
    note=""; [[ $(jq -r .later_not_reviewed <<<"$rv") == true ]] && note=", later commits weren't reviewed"
    echo "$id: $repo#$pr $mb..$head ($(git -C "$clone" rev-list --count "$mb..$head") commits, tier $tier$note)"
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
    cli=$(jq -r --arg p "$profile" '.profiles[$p].cli // empty' "$skill/reviewers.json")
    [[ $cli =~ ^(claude|codex)$ ]] || die "profile $profile has no claude or codex cli in $side's reviewers.json"
    command -v "$cli" >/dev/null || die "$cli isn't installed; profile $profile needs it"
    name=$side-r$rep-$profile out=$rd/runs/$id/$name home=$rd/homes/$id/$name
    [[ ! -e $out ]] || die "$out already exists"
    mkdir -p "$out" "$home/.codex" "$home/bin"
    clone=$rd/sandbox/$id/repo task=$rd/sandbox/$id/task.md
    range="$(jq -r .merge_base "$c")..$(jq -r .head "$c")"
    # The CLI installs under $HOME, which the sandbox replaces: link the resolved binary instead.
    bin=$(readlink -f "$(command -v "$cli")"); ln -sf "$bin" "$home/bin/$cli"
    ro=(--ro-bind "$clone" "$clone" --ro-bind "$task" "$task" --ro-bind "$rd/skills/$side" "$rd/skills/$side")
    if [[ $cli == codex ]]; then ro+=(--ro-bind "$(dirname "$(dirname "$bin")")" "$(dirname "$(dirname "$bin")")")
    else ro+=(--ro-bind "$bin" "$bin"); fi
    [[ -d $rd/sandbox/$id/design-specs ]] && ro+=(--ro-bind "$rd/sandbox/$id/design-specs" "$SPECS")
    # AWS credentials for Bedrock, mounted inside the fresh home (after it, so the home mount doesn't cover them).
    REAL_HOME=$HOME
    aws=(); [[ -d $HOME/.aws ]] && aws=(--ro-bind "$HOME/.aws" "$home/.aws")
    # GitHub resolves to nowhere: today's code there (this repo's later commits, other repos' current main)
    # would show reviewers the fixes. Bedrock and package registries still resolve.
    hosts=$rd/homes/$id/$name.hosts
    blocked="github.com api.github.com codeload.github.com uploads.github.com raw.githubusercontent.com
             objects.githubusercontent.com gist.githubusercontent.com"
    # Existing entries for those names (in any case, comments aside) are dropped, so the only address left
    # for them is 0.0.0.0.
    { awk -v b="$blocked" 'BEGIN { n = split(b, a, /[ \n]+/); for (i = 1; i <= n; i++) x[a[i]] = 1 }
           { line = $0; sub(/#.*/, "", line); n = split(line, f); for (i = 2; i <= n; i++) if (tolower(f[i]) in x) next; print }' /etc/hosts
      for h in $blocked; do printf '0.0.0.0 %s\n:: %s\n' "$h" "$h"; done; } >"$hosts"
    ro+=(--ro-bind "$hosts" /etc/hosts)
    # The Docker socket stays outside: a reviewer has no use for the daemon.
    [[ -S /run/docker.sock ]] && ro+=(--ro-bind /dev/null /run/docker.sock)
    # Only what the CLIs need from the environment: model and Bedrock settings, AWS, CA bundles and locale. No
    # GitHub, Jira or other tokens, and none of the parent Claude Code session's own variables. Settings missing
    # from the environment (a run started outside Claude Code) come from the Claude settings files.
    keep='^(AWS_[A-Z_]+|CLAUDE_CODE_(USE_BEDROCK|USE_VERTEX|SKIP_BEDROCK_AUTH|MAX_OUTPUT_TOKENS|DISABLE_[A-Z_]+)|ANTHROPIC_[A-Z_]+|NODE_EXTRA_CA_CERTS|SSL_CERT_FILE|SSL_CERT_DIR|REQUESTS_CA_BUNDLE|TERM|LANG|LC_[A-Z]+|TZ)$'
    settings=$(for f in "$DEV_TOP/.claude/settings.json" "$HOME/.claude/settings.json"; do
                 [[ -f $f ]] && jq -r '.env // {} | to_entries[] | "\(.key)=\(.value)"' "$f" 2>/dev/null; done; true)
    # Read-only everywhere except its own output dir and fresh $HOME (and an empty /tmp), in its own PID
    # namespace. Hidden: today's app repos (/mnt/data), this workspace, /tmp (earlier replays), and the real
    # $HOME (authoring transcripts, memory, settings). Each reviewer sees only its own run.
    rc=0 limit=${REPLAY_TIMEOUT:-60m}
    # The environment is trimmed in a subshell and inherited, so no value shows on a command line.
    ( while IFS='=' read -r k v; do [[ $k =~ $keep && -z ${!k:-} ]] && export "$k=$v"; done <<<"$settings"
      for k in $(compgen -e); do [[ $k =~ $keep ]] || unset "$k" 2>/dev/null || true; done
      export HOME=$home CODEX_HOME=$home/.codex PATH=$home/bin:/usr/local/bin:/usr/bin:/bin
      exec timeout "$limit" bwrap --ro-bind / / --dev /dev --unshare-pid --proc /proc \
        --tmpfs /mnt/data --tmpfs /workspaces --tmpfs /tmp --tmpfs "$REAL_HOME" \
        "${ro[@]}" --bind "$out" "$out" --bind "$home" "$home" "${aws[@]}" --chdir "$clone" \
        bash "$skill/scripts/review.sh" run "$profile" review "$clone" "$range" "$task" "$out" ) >"$out/replay.log" 2>&1 || rc=$?
    # The sandbox can't cut the network (the CLIs need it), so flag every web tool call and every command that
    # looks like it reached outside: it could have seen later commits or the PR itself. Non-JSON lines are skipped.
    net=$(cat "$out"/events*.jsonl "$out"/code-review.jsonl 2>/dev/null \
      | jq -rR 'fromjson? // empty
          | if .type == "assistant" then .message.content[]? | select(.type == "tool_use")
              | if (.name | test("^(WebFetch|WebSearch)$|^mcp__")) then "\(.name) \(.input | tostring)" else .input.command? // empty end
            elif (.type == "item.completed" or .type == "item.started") then .item
              | if .type == "command_execution" then .command // empty
                elif (.type | test("web_search|mcp_tool_call")) then "\(.type) \(. | tostring)" else empty end
            else empty end' 2>/dev/null \
      | grep -E '^(WebFetch|WebSearch|mcp__[^ ]+|web_search|mcp_tool_call) |(^|[^A-Za-z0-9_-])(curl|wget|gh|nc|ssh|scp)([^A-Za-z0-9_-]|$)|git( +-[^ ]+( +[^ -][^ ]*)?)* +(fetch|clone|pull|ls-remote)|https?://|urllib|requests\.|http\.client|fetch\(' \
      | awk '!seen[$0]++' || true)
    # On stdin: the list has no cap, so it could pass the argument size limit.
    printf '%s' "$net" | jq -Rs --arg side "$side" --argjson rep "$rep" --arg profile "$profile" --argjson rc "$rc" \
      '{side: $side, rep: $rep, profile: $profile, exit_code: $rc, network: (split("\n") | map(select(. != "")))}' >"$out/replay.json"
    [[ -z $net ]] || echo "$id $name: fetched from the network (see network in $out/replay.json)" >&2
    [[ $rc -eq 0 ]] || { echo "$id $name: incomplete (exit $rc; see $out/replay.log)" >&2; exit 1; }
    echo "$id $name: complete"
    ;;

  run-all)
    [[ $# -ge 1 ]] || die "usage: replay.sh run-all <run-dir> [runs-per-side] [jobs]"
    rd=$(abs "$1") reps=${2:-2} jobs=${3:-4}
    plan=$(mktemp); trap 'rm -f "$plan"' EXIT
    excluded=$(jq -r '.cases[] | select(.excluded) | .id' "$rd/cases.json" 2>/dev/null || true)
    # tally checks every case has exactly these reps.
    if [[ -f $rd/cases.json ]]; then
      jq --argjson r "$reps" '.reps = ([.reps // 0, $r] | max)' "$rd/cases.json" >"$plan" && cp "$plan" "$rd/cases.json" && : >"$plan"
    fi
    for c in "$rd"/cases/*/case.json; do
      id=$(jq -r .id "$c") tier=$(jq -r .tier "$c")
      grep -qxF "$id" <<<"$excluded" && continue
      for side in baseline candidate; do
        # Each side reviews the case the way its own reviewers.json reviews that tier for a Claude author.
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
    rc=0; xargs -r -P "$jobs" -L 1 bash "$0" run <"$plan" || rc=$?
    exit $rc
    ;;

  blind)
    [[ $# -eq 2 ]] || die "usage: replay.sh blind <run-dir> <case-id>"
    rd=$(abs "$1") id=$2
    [[ ! -e $rd/grading/$id ]] || die "$rd/grading/$id already exists"
    mkdir -p "$rd/grading/$id" "$rd/labels"
    map='{}'
    # In random order, with one shared timestamp, so neither file order nor mtimes give the sides away.
    while read -r o; do
      o=${o%/}; [[ -f $o/replay.json ]] && jq -e '.exit_code == 0' "$o/replay.json" >/dev/null || continue
      l=$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')
      jq '{summary, findings}' "$o/findings.json" >"$rd/grading/$id/$l.json"
      map=$(jq --arg l "$l" --slurpfile m "$o/replay.json" '. + {($l): $m[0]}' <<<"$map")
    done < <(printf '%s\n' "$rd"/runs/"$id"/*/ | shuf)
    touch -d '2000-01-01 00:00:00' "$rd/grading/$id" "$rd/grading/$id"/*.json 2>/dev/null || true
    jq . <<<"$map" >"$rd/labels/$id.json"
    echo "$(jq length <<<"$map") runs blinded into grading/$id"
    ;;

  *) die "usage: replay.sh skills|diff|first-body|reviewed|prepare|run|run-all|blind ..." ;;
esac
