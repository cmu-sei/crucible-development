#!/usr/bin/env bash
# Copyright 2026 Carnegie Mellon University. All Rights Reserved.
# Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.
#
# For update-docs release mode. For each app guide in the docs repo, report:
#   - the release each of its repositories was last documented at
#     (docs-releases/<app>.json on the docs repo's origin/main),
#   - the release to document now and every release in between,
#   - the local clone's state against that release (for screenshots),
#   - open docs PRs that touch the same guide.
# Read-only, apart from fetching tags into the local clones and origin/main into the docs clone.
#
# Usage:
#   docs-range.sh [--ignore-markers] [--to <Repo>=<tag>]... [<target>...]
#
# Targets (case-insensitive):
#   all                         every app guide below
#   <app>                       every repository of that guide
#   <project>.api|<project>.ui  one repository (create-releases names, e.g. cite.ui, vm.api)
#   <Repo>                      one repository by its GitHub name, e.g. Blueprint.Ui, topomojo-ui
#   vm, console                 Vm.Api + Vm.Ui, Console.Ui (documented in the player guide)
# Apps: alloy blueprint caster cite gallery player steamfitter topomojo gameboard
#
# --to pins the release to document for one repository and adds it to the targets.
# --ignore-markers treats every guide as having no marker (audit mode only needs the releases).
# Without --to, a repository's target is its latest application release.
#
# Exit status: 0; 2 for a bad target or --to syntax; 3 when something below printed an ERROR: a
# GitHub call or the docs fetch failed (rerun), or a marker or --to pin names something that
# isn't a published release (fix the marker or the pin; rerunning won't help).

set -uo pipefail

ORG=cmu-sei
DOCS_GH=cmu-sei/crucible
CRUCIBLE_ROOT=${CRUCIBLE_ROOT:-/mnt/data/crucible}
DOCS=${DOCS_CLONE:-$CRUCIBLE_ROOT/crucible-docs}
APPS=(alloy blueprint caster cite gallery player steamfitter topomojo gameboard)

declare -A APP_REPOS=(
  [alloy]="Alloy.Api Alloy.Ui" [blueprint]="Blueprint.Api Blueprint.Ui"
  [caster]="Caster.Api Caster.Ui" [cite]="CITE.Api CITE.Ui" [gallery]="Gallery.Api Gallery.Ui"
  [player]="Player.Api Player.Ui Vm.Api Vm.Ui Console.Ui"
  [steamfitter]="Steamfitter.Api Steamfitter.Ui" [topomojo]="TopoMojo topomojo-ui"
  [gameboard]="Gameboard gameboard-ui"
)
# create-releases project names that aren't app names.
declare -A PROJECT_REPOS=( [vm]="Vm.Api Vm.Ui" [console]="Console.Ui" )
declare -A API=(
  [alloy]=Alloy.Api [blueprint]=Blueprint.Api [caster]=Caster.Api [cite]=CITE.Api
  [gallery]=Gallery.Api [player]=Player.Api [vm]=Vm.Api [steamfitter]=Steamfitter.Api
  [topomojo]=TopoMojo [gameboard]=Gameboard
)
declare -A UI=(
  [alloy]=Alloy.Ui [blueprint]=Blueprint.Ui [caster]=Caster.Ui [cite]=CITE.Ui
  [gallery]=Gallery.Ui [player]=Player.Ui [vm]=Vm.Ui [console]=Console.Ui
  [steamfitter]=Steamfitter.Ui [topomojo]=topomojo-ui [gameboard]=gameboard-ui
)
declare -A CLONE=(
  [Alloy.Api]=alloy/alloy.api [Alloy.Ui]=alloy/alloy.ui
  [Blueprint.Api]=blueprint/blueprint.api [Blueprint.Ui]=blueprint/blueprint.ui
  [Caster.Api]=caster/caster.api [Caster.Ui]=caster/caster.ui
  [CITE.Api]=cite/cite.api [CITE.Ui]=cite/cite.ui
  [Gallery.Api]=gallery/gallery.api [Gallery.Ui]=gallery/gallery.ui
  [Player.Api]=player/player.api [Player.Ui]=player/player.ui
  [Vm.Api]=player/vm.api [Vm.Ui]=player/vm.ui [Console.Ui]=player/console.ui
  [Steamfitter.Api]=steamfitter/steamfitter.api [Steamfitter.Ui]=steamfitter/steamfitter.ui
  [TopoMojo]=topomojo/topomojo [topomojo-ui]=topomojo/topomojo-ui
  [Gameboard]=gameboard/gameboard [gameboard-ui]=gameboard/gameboard-ui
)
declare -A REPO_BY_LC=()
for a in "${APPS[@]}"; do
  for r in ${APP_REPOS[$a]}; do REPO_BY_LC[${r,,}]=$r; done
done

usage() { echo "usage: docs-range.sh [--ignore-markers] [--to <Repo>=<tag>]... [all|<app>|<project>.api|<project>.ui|<Repo>]..." >&2; exit 2; }

declare -A want=() pin=(); ignore_markers=""
add_repo() { want[$1]=1; }
while [[ $# -gt 0 ]]; do
  case $1 in
    --to) [[ $# -ge 2 ]] || usage; spec=$2; shift 2 ;;
    --to=*) spec=${1#--to=}; shift ;;
    --ignore-markers) ignore_markers=1; shift; continue ;;
    -h|--help) usage ;;
    *)
      t=${1,,}; shift
      if [[ $t == all ]]; then for a in "${APPS[@]}"; do for r in ${APP_REPOS[$a]}; do add_repo "$r"; done; done
      elif [[ -n ${APP_REPOS[$t]:-} ]]; then for r in ${APP_REPOS[$t]}; do add_repo "$r"; done
      elif [[ -n ${PROJECT_REPOS[$t]:-} ]]; then for r in ${PROJECT_REPOS[$t]}; do add_repo "$r"; done
      elif [[ $t == *.api && -n ${API[${t%.api}]:-} ]]; then add_repo "${API[${t%.api}]}"
      elif [[ $t == *.ui && -n ${UI[${t%.ui}]:-} ]]; then add_repo "${UI[${t%.ui}]}"
      elif [[ -n ${REPO_BY_LC[$t]:-} ]]; then add_repo "${REPO_BY_LC[$t]}"
      else echo "error: unknown target '$t' (apps: ${APPS[*]}; or a repository name)" >&2; exit 2
      fi
      continue ;;
  esac
  lc=${spec%%=*}; lc=${lc,,}
  r=${REPO_BY_LC[$lc]:-}
  tag=${spec#*=}
  if [[ -z $r || $spec != *=* || -z $tag ]]; then echo "error: bad --to '$spec' (want <Repo>=<tag>)" >&2; exit 2; fi
  pin[$r]=$tag; add_repo "$r"
done
[[ ${#want[@]} -gt 0 ]] || usage

export GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1
retry() { # retry <cmd...>: GitHub drops connections now and then; an error must not read as "nothing"
  local out attempt
  for attempt in 1 2 3; do
    if out=$(timeout 120 "$@" 2>/dev/null); then printf '%s' "$out"; return 0; fi
    [[ $attempt -lt 3 ]] && sleep $((attempt * 2))
  done
  return 1
}
clone_state() { # clone_state <repo> <tag>: the local clone against a release tag, for recapture
  local r=$1 tag=$2 clone tsha head branch st dirty untracked ndiff rel state
  clone="$CRUCIBLE_ROOT/${CLONE[$r]}"
  if [[ ! -e $clone/.git ]]; then echo "  clone: NONE at $clone"; return; fi
  timeout 120 git -C "$clone" fetch origin --tags --quiet 2>/dev/null || echo "  warning: tag fetch failed in $clone"
  tsha=$(git -C "$clone" rev-parse -q --verify "refs/tags/$tag^{commit}")
  if [[ -z $tsha ]]; then echo "  clone: $clone (tag $tag not found locally)"; return; fi
  head=$(git -C "$clone" rev-parse HEAD)
  branch=$(git -C "$clone" rev-parse --abbrev-ref HEAD)
  if ! st=$(git -C "$clone" status --porcelain --untracked-files=normal) ||
     ! ndiff=$(git -C "$clone" diff --name-only "$tsha" HEAD); then
    echo "  clone: $clone  ERROR reading its state; don't treat it as ready"; errors=$((errors + 1)); bump ERROR; return
  fi
  dirty=$(grep -vc '^??' <<<"$st"); untracked=$(grep -c '^??' <<<"$st")
  [[ -n $st ]] || dirty=0
  ndiff=$(sed '/^$/d' <<<"$ndiff" | wc -l)
  if [[ $head == "$tsha" ]]; then rel="at $tag"
  elif git -C "$clone" merge-base --is-ancestor "$tsha" HEAD; then rel="ahead of $tag"
  elif git -C "$clone" merge-base --is-ancestor HEAD "$tsha"; then rel="behind $tag"
  else rel="diverged from $tag"; fi
  state="clean"
  if [[ $dirty -gt 0 || $untracked -gt 0 ]]; then state="DIRTY: $dirty modified, $untracked untracked"; fi
  echo "  clone: $clone  branch: $branch  head: ${head:0:7} ($state)  $rel, $ndiff files differ from the tag"
}
rank() { case $1 in UP-TO-DATE) echo 0 ;; TO-DOCUMENT) echo 1 ;; NEEDS-BASELINE) echo 2 ;; *) echo 3 ;; esac; }
bump() { [[ $(rank "$1") -gt $(rank "$app_status") ]] && app_status=$1; return 0; } # bump <status>: keep the worst
releases_of() { # releases_of <repo>: "<tag>\t<published_at>" for each application release, oldest version first
  local out
  out=$(retry gh api --paginate "repos/$ORG/$1/releases?per_page=100" --jq \
    '.[] | select(.draft|not) | select(.prerelease|not) | select(.tag_name | test("^[0-9]+\\.[0-9]+\\.[0-9]+$")) | "\(.tag_name)\t\(.published_at)"') || return 1
  sort -V -k1,1 <<<"$out" | sed '/^$/d'
}
vgt() { [[ $1 != "$2" && $(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1) == "$1" ]]; } # $1 > $2

errors=0
if ! timeout 120 git -C "$DOCS" fetch origin main --quiet 2>/dev/null; then
  echo "error: couldn't fetch origin/main in $DOCS; the markers below may be stale" >&2
  errors=$((errors + 1))
fi
prs_failed=""
if ! prs=$(retry gh pr list -R "$DOCS_GH" --state open -L 200 --json number,title,headRefName,author,isDraft,files); then
  prs='[]'; prs_failed=1; echo "error: couldn't list open PRs in $DOCS_GH after 3 tries" >&2; errors=$((errors + 1))
fi

for a in "${APPS[@]}"; do
  repos=()
  for r in ${APP_REPOS[$a]}; do [[ -n ${want[$r]:-} ]] && repos+=("$r"); done
  [[ ${#repos[@]} -gt 0 ]] || continue

  echo "=== $a  (guide: docs/$a/index.md, marker: docs-releases/$a.json)"
  marker=""
  if [[ -n $ignore_markers ]]; then
    echo "marker on origin/main: ignored (--ignore-markers)"
  elif git -C "$DOCS" cat-file -e "origin/main:docs-releases/$a.json" 2>/dev/null; then
    if ! marker=$(git -C "$DOCS" show "origin/main:docs-releases/$a.json" 2>/dev/null) ||
       ! jq -e 'type == "object" and all(.[]; type == "string" and length > 0)' >/dev/null 2>&1 <<<"$marker"; then
      echo "marker on origin/main: ERROR docs-releases/$a.json isn't a JSON object of release strings. Fix it before documenting $a."
      errors=$((errors + 1)); echo "status: ERROR"; echo; continue
    fi
    unknown=$(jq -r --arg repos "${APP_REPOS[$a]}" '($repos | split(" ")) as $r | keys[] | select(. as $k | $r | index($k) | not)' <<<"$marker")
    if [[ -n $unknown ]]; then
      echo "marker on origin/main: ERROR docs-releases/$a.json has keys that aren't $a repositories: $(tr '\n' ' ' <<<"$unknown")(expected: ${APP_REPOS[$a]}). Fix it before documenting $a."
      errors=$((errors + 1)); echo "status: ERROR"; echo; continue
    fi
    echo "marker on origin/main: $(jq -c . <<<"$marker")"
  elif ! git -C "$DOCS" rev-parse -q --verify origin/main >/dev/null; then
    echo "marker on origin/main: ERROR no origin/main in $DOCS"; errors=$((errors + 1)); echo "status: ERROR"; echo; continue
  else
    echo "marker on origin/main: MISSING"
  fi

  app_status=UP-TO-DATE; ref_date=""; uptodate=()
  for r in "${repos[@]}"; do
    if ! rel=$(releases_of "$r"); then
      echo "$r: ERROR reading releases after 3 tries. Rerun: docs-range.sh $r"; errors=$((errors + 1)); bump ERROR; continue
    fi
    tags=$(cut -f1 <<<"$rel" | sed '/^$/d')
    documented=""
    [[ -n $marker ]] && documented=$(jq -r --arg r "$r" '.[$r] // empty' <<<"$marker")
    if [[ -z $tags ]]; then
      if [[ -n $documented ]]; then
        echo "$r: ERROR the marker says $documented, but $r has no published application releases. Fix docs-releases/$a.json."; errors=$((errors + 1)); bump ERROR
      elif [[ -n ${pin[$r]:-} ]]; then
        echo "$r: ERROR --to ${pin[$r]}, but $r has no published application releases"; errors=$((errors + 1)); bump ERROR
      else echo "$r: no application releases"; fi
      continue
    fi
    latest=$(tail -1 <<<"$tags")
    target=${pin[$r]:-$latest}
    if ! grep -qxF "$target" <<<"$tags"; then
      echo "$r: ERROR --to $target is not a published application release (latest is $latest)"; errors=$((errors + 1)); bump ERROR; continue
    fi
    if [[ -n $documented ]] && ! grep -qxF "$documented" <<<"$tags"; then
      echo "$r: ERROR the marker says $documented, which isn't a published application release (latest is $latest). Fix docs-releases/$a.json."
      errors=$((errors + 1)); bump ERROR; continue
    fi

    if [[ -z $documented ]]; then
      prev=$(awk -v t="$target" '$0==t{print p; exit} {p=$0}' <<<"$tags")
      echo "$r: documented NONE -> target $target  NEEDS-BASELINE (the release before $target is ${prev:-none})"
      bump NEEDS-BASELINE
    elif [[ $documented == "$target" ]] || vgt "$documented" "$target"; then
      echo "$r: documented $documented, target $target: up to date"
      uptodate+=("$r=$target")
      continue
    else
      range=$(while read -r t; do vgt "$t" "$documented" && ! vgt "$t" "$target" && echo "$t"; done <<<"$tags" | tr '\n' ' ')
      echo "$r: documented $documented -> target $target  releases: ${range% }"
      bump TO-DOCUMENT
    fi
    tdate=$(awk -F'\t' -v t="$target" '$1==t{print $2}' <<<"$rel")
    [[ $tdate > $ref_date ]] && ref_date=$tdate
    echo "  releases: https://github.com/$ORG/$r/releases (target: https://github.com/$ORG/$r/releases/tag/$target)"

    clone_state "$r" "$target"
  done

  # Companions: the guide's repositories with nothing to document in this run (not targeted, or
  # up to date), at the highest application release published by the time the newest target with
  # work came out, but never below the release the marker says the guide already documents for
  # them: the docs already describe that one. Not documented here; the writer and verifiers read
  # them to check the other layer (a UI's who-can claims against its API), and a recapture runs them.
  if [[ -z $ref_date ]]; then
    for u in "${uptodate[@]}"; do clone_state "${u%%=*}" "${u#*=}"; done
  else
    companions=()
    for c in ${APP_REPOS[$a]}; do [[ -z ${want[$c]:-} ]] && companions+=("$c"); done
    for u in "${uptodate[@]}"; do companions+=("${u%%=*}"); done
    for c in "${companions[@]}"; do
      if ! crel=$(releases_of "$c"); then
        echo "companion $c: ERROR reading releases after 3 tries"; errors=$((errors + 1)); bump ERROR; continue
      fi
      ctag=$(awk -F'\t' -v d="$ref_date" '$2 <= d {t=$1} END {print t}' <<<"$crel")
      floor=""
      [[ -n $marker ]] && floor=$(jq -r --arg r "$c" '.[$r] // empty' <<<"$marker")
      if [[ -n $floor ]] && ! cut -f1 <<<"$crel" | grep -qxF "$floor"; then
        echo "companion $c: ERROR the marker says $floor, which isn't a published application release. Fix docs-releases/$a.json."
        errors=$((errors + 1)); bump ERROR; continue
      fi
      if [[ -n $floor ]] && { [[ -z $ctag ]] || vgt "$floor" "$ctag"; }; then
        echo "companion $c: $floor (the release the guide already documents, newer than any published by the target's date; for checking the other layer, not documented)"
        clone_state "$c" "$floor"; continue
      fi
      if [[ -z $ctag ]]; then echo "companion $c: none (no application release before the target)"; continue; fi
      echo "companion $c: $ctag (highest release published by the target's release; for checking the other layer, not documented)"
      clone_state "$c" "$ctag"
    done
  fi

  open=$(jq -r --arg a "$a" '
    .[] | select(any(.files[]?.path; startswith("docs/\($a)/") or . == "docs-releases/\($a).json"))
    | "  #\(.number) \(.author.login) \(.headRefName)\(if .isDraft then " (draft)" else "" end)\(if any(.files[]?.path; . == "docs-releases/\($a).json") then " [RELEASE-MODE]" else "" end): \(.title)"' <<<"$prs")
  if [[ -n $prs_failed ]]; then echo "open docs PRs touching this guide: ERROR, unknown (listing PRs failed; rerun)"; bump ERROR
  elif [[ -n $open ]]; then echo "open docs PRs touching this guide:"; echo "$open"; else echo "open docs PRs touching this guide: none"; fi
  echo "status: $app_status"
  echo
done

echo "--- errors: $errors"
[[ $errors -eq 0 ]] || exit 3
