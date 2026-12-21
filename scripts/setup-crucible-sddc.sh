#!/usr/bin/env bash
# ============================================================
# Crucible SDDC sandbox manager
# Builds and tears down a self-contained test environment inside one resource pool of a shared VMware SDDC,
# and registers it in the local Crucible apps. <env> names a profile directory under
# Crucible.AppHost/resources/api/config/local/ (player-vm-api.conf, topomojo.conf, caster-api.conf).
# ============================================================
#
# The SDDC is shared and mostly production. Each developer gets a sandbox of their own, named by SDDC_DEV_ID: your
# initials, 2-4 lowercase letters (required; when unset, it is read from the state file). With SDDC_DEV_ID=abc,
# every vCenter write this script makes is confined to:
#   resource pool      SDDC_POOL      (default: SDDC-Datacenter/Cluster-1/CMU-Testing, shared by all developers)
#   datastore folder   SDDC_DS_DIR    (default: crucible-dev-abc, on the datastore from the profile)
#   VM folder          SDDC_VM_FOLDER (default: /SDDC-Datacenter/vm/Workloads/crucible-dev-abc)
# and every object it creates is named crucible-test-abc-*. Writes outside that scope are refused. clean/reset only
# remove objects recorded in the state file by setup, and only delete files under <SDDC_DS_DIR>/caster.
# TopoMojo's tenant (Core__Tenant) is also per developer: "mojo" plus the initials, with each hex letter a-f written as
# zg-zl and z as zz, because a tenant may hold no hex letters (abc -> mojozgzhzi, tim -> mojotim). Distinct ids always
# give distinct tenants. The pool can be shared because TopoMojo only sees VMs and networks of its own tenant. Pick an
# id no other developer uses; this script can't see other developers' ids.
# SDDC_DS_DIR and SDDC_VM_FOLDER can be overridden, but must keep a crucible-dev-<id> folder of your own in the path.
# On vSAN a VM's home folder can't sit inside another folder, so every VM (this script's and TopoMojo's) gets its own
# top-level folder at the datastore root, named after the VM. Disks and ISOs stay under SDDC_DS_DIR, and deleting the
# VM removes its home folder.
#
# Usage:
#   SDDC_DEV_ID=<initials> scripts/setup-crucible-sddc.sh <command> <env> [--dry-run] [--yes]
#
# Commands:
#   profile    Write the per-developer settings preflight checks (TopoMojo tenant, pool and stores, the console proxy, and
#              VMC's NSX values when unset) into an existing profile, backing up each file it changes.
#              configure-hypervisors.sh sddc makes a new profile and then runs this. The console proxy comes from
#              SDDC_CONSOLE_HOST, else the profile, else a prompt. So does the optional proxy player-vm-api uses to reach
#              the private ESXi hosts (SDDC_HOST_PROXY, e.g. socks5://host.docker.internal:1080; set it to empty for
#              none). Changes are printed; passwords are never touched.
#   preflight  Check profiles, TopoMojo safety settings, vCenter, console proxy, govc and local services
#   setup      preflight, then build the sandbox (folders, images, VMs), register it in Player, and add a TopoMojo
#              workspace that deploys into it
#   status     Show sandbox objects, Player registration, and whether each console gets past the RFB handshake
#   clean      Delete only what setup created (sandbox VMs/files, local Player rows, the TopoMojo workspace and
#              template); lists them and asks first
#   reset      clean, then setup
#
# Env: the name of a profile directory under Crucible.AppHost/resources/api/config/local/
#
# Seed content (public images, checksums verified; TinyCore's is pinned here):
#   crucible-test-<id>-tinycore   TinyCore ISO (24 MB) on a small VM: fast console/deploy tests
#   crucible-test-<id>-ubuntu     Ubuntu 24.04 cloud image, running, with VMware Tools and the login ubuntu/password (set by
#                            cloud-init), so Player VM API tasks (guest commands, file transfers) work on it as seeded.
#                            Its disk is streamed to an ESXi host, so the hosts must be reachable (see SDDC_HOST_PROXY).
#   TopoMojo                 a stock template crucible-test-<id>-tinycore-topomojo-<env> (the TinyCore ISO, no disk, no NIC) linked
#                            into the workspace "crucible-test-<id> SDDC lab (<env>)". Launching that workspace, from TopoMojo
#                            or a Moodle mod_topomojo activity, deploys a VM into the sandbox pool. The template has no
#                            network because TopoMojo builds NSX segments for networks, which needs the Pod__Sddc__* keys.
# Networks: nothing is created. TopoMojo makes its own per-workspace NSX segments at runtime through its Pod__Uplink and
# Pod__Vlan__Reservations settings; never create NSX objects by hand.
#
# Needs: curl, jq, govc (for anything that touches vCenter), node >= 22 (console check).
# --dry-run prints every vCenter and API write instead of making it. Never prints passwords or tokens.
# clean and reset list what they will remove and ask you to type yes. --yes skips the question for scripts; without a
# terminal and without --yes they refuse. --dry-run never asks.
# The vCenter login is read from the profile file when you run this and handed to govc through its environment.
# The state file (scripts/sddc/.state-<env>.json) records the vCenter, datastore and SDDC_DEV_ID setup used; clean
# refuses to run against any other, and destroys a VM only when its UUID still matches and all its disks are in its own folder.
# Tests: scripts/tests/setup-crucible-sddc-test.sh (fake govc, no vCenter needed).
# ============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

KEYCLOAK_URL="${KEYCLOAK_URL:-https://localhost:8443}"
KEYCLOAK_USER="${KEYCLOAK_USER:-admin}"
KEYCLOAK_PASSWORD="${KEYCLOAK_PASSWORD:-admin}"
PLAYER_API="${PLAYER_API:-http://localhost:4300}"
VM_API="${VM_API:-http://localhost:4302}"
TOPO_API="${TOPO_API:-http://localhost:5000}"
CONSOLE_UI="${CONSOLE_UI:-http://localhost:4305}"
VM_UI="${VM_UI:-http://localhost:4303}"

DEFAULT_SDDC_POOL="SDDC-Datacenter/Cluster-1/CMU-Testing"
SDDC_DEV_ID="${SDDC_DEV_ID:-}"   # your initials; set_sandbox_names derives every per-developer name from it
SDDC_POOL="${SDDC_POOL:-$DEFAULT_SDDC_POOL}"   # <datacenter>/<cluster>/<pool>, like TopoMojo's Pod__PoolPath
# govc needs the inventory path of the same pool, so it is derived and can't drift from SDDC_POOL
_pool_rest=${SDDC_POOL#*/}
SDDC_GOVC_POOL="/${SDDC_POOL%%/*}/host/${_pool_rest%%/*}/Resources/${_pool_rest#*/}"
SDDC_VM_NETWORK="${SDDC_VM_NETWORK:-none}"   # seed VMs attach here; govc needs a network name, and "none" is an unconnected standard network
TOPO_PUBLIC_ISO="00000000-0000-0000-0000-000000000000"   # the IsoStore sub-folder TopoMojo offers to every workspace
CACHE_DIR="${SDDC_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/crucible-sddc}"

UBUNTU_BASE="https://cloud-images.ubuntu.com/releases/24.04/release"
UBUNTU_OVA="ubuntu-24.04-server-cloudimg-amd64.ova"
# The host serves only plain http, so the checksum is pinned here rather than downloaded next to the ISO.
TINYCORE_ISO="TinyCore-15.0.iso"
TINYCORE_URL="http://tinycorelinux.net/15.x/x86/release/$TINYCORE_ISO"
TINYCORE_SHA256="c1d8dbf7e93de0a9de256e9d3e77e7c1a4c8c07507bf60445904ad51cc12ca2a"
# Debian's live Xfce desktop (~3.7 GB), for console tests on a full desktop: its Xorg follows VMware's absolute pointer,
# which TinyCore's X server does not. current-live renames the ISO each point release, so setup reads the name from
# SHA256SUMS. SDDC_DEBIAN=0 skips it.
DEBIAN_LIVE_BASE="https://cdimage.debian.org/debian-cd/current-live/amd64/iso-hybrid"
DEBIAN_LIVE_PATTERN='^debian-live-[0-9.]+-amd64-xfce\.iso$'
SDDC_DEBIAN="${SDDC_DEBIAN:-1}"

DRY_RUN=0
ASSUME_YES=0
FAILS=0
TOKEN=""
TOPO_TOKEN=""

usage() { sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | grep '^#' | grep -v '^# =====' | sed 's/^# \{0,1\}//'; }

ok()   { printf '  ok    %s\n' "$*"; }
warn() { printf '  warn  %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; FAILS=$((FAILS + 1)); }
# after a write: a dry run already printed the write it skipped, so it must not also report it as done
wrote() { [[ $DRY_RUN -eq 1 ]] || ok "$@"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

# conf_get <file> <key>: value of KEY=value. Call it only for non-secret keys, except inside load_vcenter and govc_run.
# Keys match case-insensitively and both sides are trimmed, and a UTF-8 BOM is dropped, as the AppHost reads these
# files; # lines are comments.
conf_get() {
    [[ -f "$1" ]] || return 0
    awk -v k="$2" 'BEGIN { k = tolower(k) }
        NR == 1 { sub(/^\xef\xbb\xbf/, "") }
        /^[[:space:]]*#/ { next }
        { i = index($0, "="); if (!i) next
          key = substr($0, 1, i - 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
          if (tolower(key) != k) next
          v = substr($0, i + 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", v); print v; exit }' "$1"
}

parse_args() {
    [[ $# -ge 1 ]] || { usage; exit 1; }
    case "$1" in -h|--help|help) usage; exit 0 ;; esac
    CMD="$1"; shift
    case "$CMD" in profile|preflight|setup|status|clean|reset) ;; *) die "unknown command '$CMD' (try --help)" ;; esac
    [[ $# -ge 1 ]] || die "missing env (the name of a profile directory under Crucible.AppHost/resources/api/config/local/)"
    ENV_NAME="$1"; shift
    [[ "$ENV_NAME" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "invalid env '$ENV_NAME' (lowercase letters, digits, - and _)"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run) DRY_RUN=1 ;;
            --yes) ASSUME_YES=1 ;;
            -h|--help) usage; exit 0 ;;
            *) die "unknown option '$1'" ;;
        esac
        shift
    done
    [[ "$SDDC_POOL" =~ ^[^/]+/[^/]+/[^/].*$ ]] || die "SDDC_POOL must be <datacenter>/<cluster>/<pool>, got '$SDDC_POOL'"
    PROFILE_DIR="$REPO_ROOT/Crucible.AppHost/resources/api/config/local/$ENV_NAME"
    SETTINGS_FILE="$REPO_ROOT/Crucible.AppHost/appsettings.Development.json"
    # profile says how to make a missing one
    [[ -d "$PROFILE_DIR" || "$CMD" == profile ]] || die "no profile directory for env '$ENV_NAME' (expected ${PROFILE_DIR#$REPO_ROOT/})"
    STATE_FILE="$SCRIPT_DIR/sddc/.state-$ENV_NAME.json"
    # every command can take the id from the state, so status and clean still work in a shell that doesn't set it
    [[ -n "$SDDC_DEV_ID" ]] || SDDC_DEV_ID=$(state_get '.devId // empty')
    set_sandbox_names
    # the id is in these too, so developers sharing a Player or TopoMojo don't find each other's by name
    VIEW_NAME="SDDC Console Test ($SDDC_DEV_ID, $ENV_NAME)"
    TOPO_WORKSPACE_NAME="crucible-test-$SDDC_DEV_ID SDDC lab ($ENV_NAME)"
}

# Everything this script makes on the SDDC carries the developer id, so developers sharing an SDDC don't share a sandbox.
set_sandbox_names() {
    [[ -n "$SDDC_DEV_ID" ]] || die "set SDDC_DEV_ID to your initials (2-4 lowercase letters), for example SDDC_DEV_ID=abc; every sandbox name on the SDDC carries it"
    [[ "$SDDC_DEV_ID" =~ ^[a-z]{2,4}$ ]] || die "SDDC_DEV_ID must be 2-4 lowercase letters (your initials), got '$SDDC_DEV_ID'"
    DEFAULT_SDDC_DS_DIR="crucible-dev-$SDDC_DEV_ID"
    DEFAULT_SDDC_VM_FOLDER="/SDDC-Datacenter/vm/Workloads/crucible-dev-$SDDC_DEV_ID"
    SDDC_DS_DIR="${SDDC_DS_DIR:-$DEFAULT_SDDC_DS_DIR}"
    SDDC_VM_FOLDER="${SDDC_VM_FOLDER:-$DEFAULT_SDDC_VM_FOLDER}"
    check_own_folder SDDC_DS_DIR "$SDDC_DS_DIR"
    check_own_folder SDDC_VM_FOLDER "$SDDC_VM_FOLDER"
    SDDC_CASTER_DIR="$SDDC_DS_DIR/caster"   # seed ISOs and Caster runs; the only datastore path clean/reset may delete from
    SDDC_TOPO_DIR="$SDDC_DS_DIR/topomojo"   # TopoMojo VmStore/DiskStore/IsoStore; TopoMojo manages these itself, so this script never deletes here
    NAME_PREFIX="crucible-test-$SDDC_DEV_ID-"
    NAME_TINYCORE="${NAME_PREFIX}tinycore"
    NAME_UBUNTU="${NAME_PREFIX}ubuntu"
    NAME_DEBIAN="${NAME_PREFIX}debian"
    # TopoMojo names its VMs <template>#<gamespace>, so vCenter shows whose they are. The env is in the name, like the
    # workspace's: two profiles sharing a template could never clean it, because the other's workspace still links it.
    NAME_TOPO_TEMPLATE="${NAME_PREFIX}tinycore-topomojo-$ENV_NAME"
    # TopoMojo reads a tenant as the leading non-hex letters of a name's tag, so the tenant can hold no a-f. Writing
    # z as zz and a-f as zg-zl keeps it reversible, so two ids never share a tenant (a plain a-f -> g-l shift would
    # give abc and ghi the same one, and each TopoMojo's network cleanup would then delete the other's networks).
    TOPO_TENANT="mojo$(sed 's/z/zz/g; s/a/zg/g; s/b/zh/g; s/c/zi/g; s/d/zj/g; s/e/zk/g; s/f/zl/g' <<< "$SDDC_DEV_ID")"
}

# An override may move the sandbox, but not into another developer's folder or the old shared one: the guards trust
# these paths, so clean could otherwise delete files there.
check_own_folder() { # check_own_folder <variable name> <path>
    local c own=0 parts
    # check_write_args compares -folder with SDDC_VM_FOLDER as a whole, so a .. in it would escape the folder named before it
    has_traversal "$2" && die "$1 '$2' has . or .. components or an empty one; give a plain path"
    # the guards and govc join paths onto these with a /, so a trailing one would make an empty component
    [[ "$2" != */ ]] || die "$1 '$2' ends in /; give it without the trailing slash"
    IFS=/ read -ra parts <<< "$2"
    for c in "${parts[@]}"; do
        if [[ "$c" == "crucible-dev-$SDDC_DEV_ID" ]]; then own=1
        elif [[ "${c,,}" == crucible-dev || "${c,,}" == crucible-dev-* ]]; then
            die "$1 '$2' is in '$c', another developer's sandbox folder or the old shared one; yours is crucible-dev-$SDDC_DEV_ID"
        fi
    done
    [[ $own -eq 1 ]] || die "$1 '$2' must keep your sandbox folder, crucible-dev-$SDDC_DEV_ID, in its path"
}

need_tools() {
    command -v curl >/dev/null || die "curl is required"
    command -v jq >/dev/null || die "jq is required"
}

http_code() { local c; c=$(curl -sk -m 15 -o /dev/null -w '%{http_code}' "$@" 2>/dev/null) || true; echo "${c:-000}"; }

# ------------------------------------------------------------
# vCenter access (govc). The login comes from the player-vm-api profile and lives only in govc's environment.
# ------------------------------------------------------------
HAVE_GOVC=0
DS_NAME=""
load_vcenter() {
    local f="$PROFILE_DIR/player-vm-api.conf"
    [[ -f "$f" ]] || die "missing ${f#$REPO_ROOT/}"
    DS_NAME=$(conf_get "$f" Vsphere__Hosts__0__DsName)
    VC_HOST=$(conf_get "$f" Vsphere__Hosts__0__Address)
    VC_USER=$(conf_get "$f" Vsphere__Hosts__0__Username)
    command -v govc >/dev/null && HAVE_GOVC=1 || HAVE_GOVC=0
}

govc_run() { # runs govc with the profile login; the password is not echoed or logged
    local f="$PROFILE_DIR/player-vm-api.conf" pw
    pw=$(conf_get "$f" Vsphere__Hosts__0__Password)
    # Any GOVC_* default in the caller's environment (GOVC_DATASTORE, GOVC_DATASTORE_CLUSTER, ...) would apply to what a
    # command leaves unnamed, or even override what it names, so the subshell drops them all. The login goes through the
    # environment, never the command line, so process listings don't show the password.
    (
        while IFS= read -r v; do unset "$v"; done < <(compgen -e | grep '^GOVC_' || true)
        # disk imports stream to an ESXi host, so govc goes through the same proxy as player-vm-api, when it has one
        local proxy; proxy=$(conf_get "$f" HTTPS_PROXY)
        if [[ -n "$proxy" ]]; then export HTTPS_PROXY="$proxy" NO_PROXY; NO_PROXY=$(conf_get "$f" NO_PROXY); fi
        GOVC_URL="https://$VC_HOST/sdk" GOVC_USERNAME="$VC_USER" GOVC_PASSWORD="$pw" GOVC_INSECURE=1 govc "$@"
    )
}

# A path with . or .. components, or an empty one, could resolve outside the prefix it starts with. Backslashes count
# as separators, because TopoMojo turns them into / when it builds datastore paths.
has_traversal() {
    local q="${1//\\//}"
    [[ -z "$q" || "/$q/" == *"/../"* || "/$q/" == *"/./"* || "$q" == *"//"* ]]
}

# The guard: every vCenter WRITE names the sandbox object it touches, and it must be inside the sandbox.
assert_sandbox() { # assert_sandbox <vm folder path | datastore dir path | vm name>
    local p="$1"
    has_traversal "$p" && die "refusing to touch '$p': . and .. path components are not allowed"
    case "$p" in
        "$SDDC_VM_FOLDER"|"$SDDC_VM_FOLDER"/*|"$SDDC_DS_DIR"|"$SDDC_DS_DIR"/*|"$NAME_PREFIX"*|"$SDDC_POOL"|"$SDDC_GOVC_POOL") return 0 ;;
    esac
    die "refusing to touch '$p': it is outside the sandbox ($SDDC_POOL, $SDDC_DS_DIR, $SDDC_VM_FOLDER)"
}

# Level 2, for deletes only: writes may go anywhere under the sandbox root, but a delete must be inside the caster
# sub-folder, and never inside the topomojo one (TopoMojo manages those disks itself).
assert_deletable() { # assert_deletable <datastore path>
    has_traversal "$1" && die "refusing to delete '$1': . and .. path components are not allowed"
    case "$1" in
        "$SDDC_TOPO_DIR"|"$SDDC_TOPO_DIR"/*) die "refusing to delete '$1': TopoMojo manages everything under $SDDC_TOPO_DIR" ;;
        "$SDDC_CASTER_DIR"/*) return 0 ;;
    esac
    die "refusing to delete '$1': deletes are limited to files under $SDDC_CASTER_DIR/"
}

# The label is what assert_sandbox checks, so it must be what govc acts on: one argument must be the label itself, the
# label inside the sandbox VM folder, or the label on the profile's datastore. -pool, -folder and -ds must be the
# sandbox's.
check_write_args() { # check_write_args <label> <govc args...>
    local target="$1" found=0 prev="" a; shift
    for a in "$@"; do
        case "$a" in   # the checks below read a flag's value from the next argument, so -flag=value must not slip past
            -pool=*|-folder=*|-ds=*) die "refusing govc $1: write '${a%%=*} <value>', not '$a'" ;;
            --*) die "refusing govc $1: use single-dash flags ('${a#-}'), which this check reads" ;;
        esac
        case "$prev" in
            -pool) [[ "$a" == "$SDDC_GOVC_POOL" ]] || die "refusing govc $1: -pool '$a' is not the sandbox pool" ;;
            -folder) [[ "$a" == "$SDDC_VM_FOLDER" ]] || die "refusing govc $1: -folder '$a' is not the sandbox VM folder" ;;
            -ds) [[ "$a" == "$DS_NAME" ]] || die "refusing govc $1: -ds '$a' is not the profile's datastore $DS_NAME" ;;
        esac
        [[ "$a" == "$target" || "$a" == "$SDDC_VM_FOLDER/$target" || "$a" == "[$DS_NAME] $target" ]] && found=1
        prev="$a"
    done
    [[ $found -eq 1 ]] || die "refusing govc $1: none of its arguments is the checked object '$target'"
    # without -ds a datastore write would fall back to a default datastore
    if [[ "$1" == datastore.* ]]; then
        local has_ds=0; for a in "$@"; do [[ "$a" == -ds ]] && has_ds=1; done
        [[ $has_ds -eq 1 ]] || die "refusing govc $1: it has no -ds"
    fi
}

vc_write() { # vc_write <sandbox-object> <govc args...>
    local target="$1"; shift
    assert_sandbox "$target"
    check_write_args "$target" "$@"
    if [[ $DRY_RUN -eq 1 ]]; then printf '  dry   govc %s\n' "$*"; return 0; fi
    [[ $HAVE_GOVC -eq 1 ]] || die "govc is not installed; install it, or run with --dry-run and run the printed commands yourself"
    govc_run "$@"
}

vc_read() { # read-only govc; skipped in dry-run
    if [[ $DRY_RUN -eq 1 ]]; then printf '  dry   govc %s\n' "$*" >&2; return 1; fi
    [[ $HAVE_GOVC -eq 1 ]] || return 1
    govc_run "$@" 2>/dev/null
}

# ------------------------------------------------------------
# Keycloak / local API helpers
# ------------------------------------------------------------
# kc_token <client> <scope>: prints an access token. The password goes to curl on stdin (printf is a builtin), so
# process listings never show it.
kc_token() {
    # every value is form-encoded, so a + or & in the username or password reaches Keycloak as typed
    printf '%s' "$KEYCLOAK_PASSWORD" | curl -sk -m 20 -d grant_type=password --data-urlencode "client_id=$1" \
        --data-urlencode "username=$KEYCLOAK_USER" --data-urlencode password@- \
        --data-urlencode "scope=$2" "$KEYCLOAK_URL/realms/crucible/protocol/openid-connect/token" \
        | jq -r '.access_token // empty'
}

get_token() {
    [[ -n "$TOKEN" ]] && return 0
    TOKEN=$(kc_token player.vm.admin "openid player player-vm") || true
    [[ -n "$TOKEN" ]] || die "could not get a Keycloak token for '$KEYCLOAK_USER' (is Keycloak up at $KEYCLOAK_URL?)"
}

# TopoMojo accepts only tokens for its own audience, so it gets one from its own public client.
try_topo_token() {
    [[ -n "$TOPO_TOKEN" ]] && return 0
    TOPO_TOKEN=$(kc_token topomojo.api "openid topomojo") || true
    [[ -n "$TOPO_TOKEN" ]]
}
get_topo_token() { try_topo_token || die "could not get a TopoMojo token for '$KEYCLOAK_USER' (is Keycloak up at $KEYCLOAK_URL?)"; }

api() { # api <method> <url> [json body]; sets API_CODE and API_BODY
    local method="$1" url="$2" body="${3:-}" out
    # the bearer header goes to curl on stdin, so process listings never show the token
    local args=(-sk -m 40 -X "$method" -H @- -w $'\n%{http_code}')
    [[ -n "$body" ]] && args+=(-H 'Content-Type: application/json' -d "$body")
    out=$(printf 'Authorization: Bearer %s\n' "$TOKEN" | curl "${args[@]}" "$url" 2>/dev/null) || out=$'\n000'
    API_CODE="${out##*$'\n'}"
    API_BODY="${out%$'\n'*}"
}

api_write() {
    if [[ $DRY_RUN -eq 1 ]]; then
        printf '  dry   %s %s\n' "$1" "${2#http://}"
        API_CODE=200; API_BODY='{}'
        return 0
    fi
    api "$@"
}

# the same calls with the TopoMojo token; api reads TOKEN, and a local one shadows the Player token for this call only
topo_api() { local TOKEN="$TOPO_TOKEN"; api "$@"; }
topo_write() { local TOKEN="$TOPO_TOKEN"; api_write "$@"; }
uri() { jq -rn --arg s "$1" '$s | @uri'; }
# TopoMojo answers a missing id with HTTP 400 and an "id: ResourceNotFound" validation error, not 404
topo_missing() { [[ "$API_CODE" == 404 ]] || { [[ "$API_CODE" == 400 ]] && jq -e 'any(.errors.id[]?; . == "ResourceNotFound")' <<< "$API_BODY" >/dev/null 2>&1; }; }

# ------------------------------------------------------------
# state: what setup created, so clean removes only that
# ------------------------------------------------------------
state_get() { [[ -f "$STATE_FILE" ]] && jq -r "$@" "$STATE_FILE" 2>/dev/null || true; }   # state_get [jq args] <filter>
state_init() { mkdir -p "$(dirname "$STATE_FILE")"; [[ -f "$STATE_FILE" ]] || printf '{"vcHost":"","dsName":"","devId":"","viewId":"","vms":[],"files":[]}\n' > "$STATE_FILE"; }
state_update() { [[ $DRY_RUN -eq 1 ]] && return 0; local tmp; tmp=$(mktemp); jq "$@" "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"; }

# The state's objects live on one vCenter and datastore, under one developer's names. Acting on it against another
# (a regenerated profile, say) could delete someone else's VM or file of the same name, so refuse. setup records the
# target the first time.
check_state_target() { # check_state_target <setup|clean>
    local vc ds dev
    vc=$(state_get '.vcHost // empty'); ds=$(state_get '.dsName // empty'); dev=$(state_get '.devId // empty')
    if [[ -z "$vc" || -z "$ds" || -z "$dev" ]]; then
        # An older version wrote states without a target, or with the names every developer shared. Binding one that
        # already lists objects to the current target could aim clean at another vCenter's files or another
        # developer's objects, so only an empty state is bound.
        # clean has nothing to remove from an empty one, so it just goes on and deletes the state.
        if [[ "$(state_get '(.vms | length) + (.files | length) + ([.topomojo.workspaceId?, .topomojo.templateId?] | map(select(. != null and . != "")) | length)')" == 0 ]]; then
            [[ "$1" != setup ]] || state_update --arg v "$VC_HOST" --arg d "$DS_NAME" --arg i "$SDDC_DEV_ID" '.vcHost=$v | .dsName=$d | .devId=$i'
            return 0
        fi
        die "the state for $ENV_NAME lists objects but not the vCenter, datastore and SDDC_DEV_ID they were made with (an older version of this script made it). Clean it with that version, or remove its objects by hand and delete ${STATE_FILE#$REPO_ROOT/}"
    fi
    [[ "$vc" == "$VC_HOST" ]] || die "the state for $ENV_NAME was made on vCenter $vc, but the profile now points at $VC_HOST; refusing"
    [[ "$ds" == "$DS_NAME" ]] || die "the state for $ENV_NAME was made on datastore $ds, but the profile now uses $DS_NAME; refusing"
    [[ "$dev" == "$SDDC_DEV_ID" ]] || die "the state for $ENV_NAME was made with SDDC_DEV_ID=$dev, but it is now $SDDC_DEV_ID; refusing"
}

# preflight and status only read, so a state made with another id is a warning there; setup and clean refuse it
warn_state_dev() {
    local dev; dev=$(state_get '.devId // empty')
    [[ -z "$dev" || "$dev" == "$SDDC_DEV_ID" ]] || warn "the state for $ENV_NAME was made with SDDC_DEV_ID=$dev, but it is now $SDDC_DEV_ID; the names below are $SDDC_DEV_ID's, and setup and clean will refuse this state"
}

# ------------------------------------------------------------
# preflight
# ------------------------------------------------------------
# The sandbox location is trusted as given, so say when an override moved it away from the defaults.
check_sandbox_overrides() {
    [[ "$SDDC_POOL" == "$DEFAULT_SDDC_POOL" ]] || warn "SDDC_POOL is overridden: '$SDDC_POOL' (default '$DEFAULT_SDDC_POOL'); make sure nothing else uses it"
    [[ "$SDDC_DS_DIR" == "$DEFAULT_SDDC_DS_DIR" ]] || warn "SDDC_DS_DIR is overridden: '$SDDC_DS_DIR' (default '$DEFAULT_SDDC_DS_DIR'); make sure nothing else uses it"
    [[ "$SDDC_VM_FOLDER" == "$DEFAULT_SDDC_VM_FOLDER" ]] || warn "SDDC_VM_FOLDER is overridden: '$SDDC_VM_FOLDER' (default '$DEFAULT_SDDC_VM_FOLDER'); make sure nothing else uses it"
    return 0
}

check_selected_profile() {
    local app prof default profiles
    [[ -f "$SETTINGS_FILE" ]] || { warn "appsettings.Development.json not found"; return; }
    # api-config.jq reads the file as the AppHost does: comments, trailing commas and keys in any case.
    # Read through files, not arguments, so a secret in the settings never reaches a process listing.
    profiles=$(jq -n --arg mode profiles --arg profile "" --arg local_file "$SETTINGS_FILE" \
        --rawfile local_text "$SETTINGS_FILE" --rawfile base_text /dev/null \
        -f "$SCRIPT_DIR/api-config.jq" 2>/dev/null) \
        || { warn "could not parse appsettings.Development.json; check its JSON"; return; }
    # The checks below read the profile's files, which only describe what runs when the AppHost loads them.
    [[ "$(jq -r '.enabled' <<< "$profiles")" == true ]] || {
        bad "ApiConfig is disabled in appsettings.Development.json (Launch.ApiConfig.Enabled is not true), so the AppHost loads no profile; select it with scripts/toggle-hypervisor.sh $ENV_NAME, then restart the AppHost"
        return; }
    default=$(jq -r '.profile' <<< "$profiles")
    for app in player-vm-api topomojo caster-api; do
        prof=$(jq -r --arg a "$app" '.apps[$a] // ""' <<< "$profiles")
        if jq -e --arg a "$app" '.disabled | index($a)' <<< "$profiles" >/dev/null; then
            warn "$app has ApiConfig.Apps.\"$app\".Enabled=false in appsettings.Development.json, so the AppHost loads no profile for it; remove that, then restart the AppHost"
        elif [[ -z "$prof" ]]; then
            [[ "$default" == "$ENV_NAME" ]] && ok "$app uses profile '$ENV_NAME' (default)" \
                || warn "$app has no per-app profile (default is '${default:-none}'); set ApiConfig.Apps.\"$app\".Profile to \"$ENV_NAME\" in appsettings.Development.json, then restart the AppHost"
        elif [[ "$prof" == "$ENV_NAME" ]]; then
            ok "$app uses profile '$ENV_NAME'"
        else
            warn "$app uses profile '$prof', not '$ENV_NAME'"
        fi
    done
}

check_player_vm_profile() {
    local f="$PROFILE_DIR/player-vm-api.conf" rw code
    [[ -f "$f" ]] || { bad "missing ${f#$REPO_ROOT/}"; return; }
    [[ "$(conf_get "$f" Vsphere__Hosts__0__Enabled)" == "true" ]] && ok "player-vm-api vSphere host 0 enabled" || bad "Vsphere__Hosts__0__Enabled is not true"
    [[ -n "$VC_HOST" ]] && ok "vCenter address: $VC_HOST" || bad "Vsphere__Hosts__0__Address is empty"
    [[ "$(conf_get "$f" Vsphere__Hosts__0__Password)" == *'<'* ]] && bad "player-vm-api password is still a placeholder"
    [[ "$(conf_get "$f" Proxmox__Enabled)" == "false" ]] && ok "Proxmox disabled (RewriteHost rewrites Proxmox tickets too)" \
        || warn "Proxmox__Enabled is not false; RewriteHost would also rewrite Proxmox console tickets"
    rw=$(conf_get "$f" RewriteHost__RewriteHostUrl)
    if [[ "$(conf_get "$f" RewriteHost__RewriteHost)" == "true" && -n "$rw" ]]; then
        code=$(http_code "https://$rw/")
        [[ "$code" == 200 ]] && ok "RewriteHost -> $rw (reachable)" || warn "RewriteHost -> $rw answered HTTP $code"
    else
        bad "RewriteHost is not configured; ESXi consoles are not reachable from dev without it"
    fi
}

# TopoMojo's network cleanup deletes every tagged network whose tag has no VM in THIS instance's tenant. On a shared
# SDDC that means production's networks unless the dev tenant is non-hex, and another developer's unless it is unique.
check_topomojo_profile() {
    local f="$PROFILE_DIR/topomojo.conf" tenant store rel hv
    [[ -f "$f" ]] || { warn "no topomojo.conf for $ENV_NAME (TopoMojo not configured)"; return; }
    # TopoMojo uses vSphere whenever Pod__Url is set and Pod__HypervisorType isn't Proxmox; Pod__Type plays no part
    hv=$(conf_get "$f" Pod__HypervisorType)
    if [[ -z "$(conf_get "$f" Pod__Url)" || "${hv,,}" == proxmox ]]; then ok "TopoMojo does not use vSphere in this profile; skipping its safety checks"; return 0; fi
    tenant=$(conf_get "$f" Core__Tenant)
    if [[ "$tenant" == "$TOPO_TENANT" ]]; then ok "TopoMojo Core__Tenant='$tenant' (derived from SDDC_DEV_ID: non-hex, and no other id gives it, so network cleanup stays off production and other developers' networks)"
    else bad "TopoMojo Core__Tenant is '${tenant:-unset}'; set Core__Tenant=$TOPO_TENANT in ${f#$REPO_ROOT/} (derived from SDDC_DEV_ID=$SDDC_DEV_ID). A hex letter lets its network cleanup delete production port groups/segments, and a tenant shared with another developer lets it delete theirs"; fi
    [[ "$(conf_get "$f" Pod__PoolPath)" == "$SDDC_POOL" ]] && ok "TopoMojo pool is the sandbox pool" \
        || bad "TopoMojo Pod__PoolPath is '$(conf_get "$f" Pod__PoolPath)', not the sandbox pool '$SDDC_POOL'"
    store=$(conf_get "$f" Pod__IsoStore)
    # setup copies the TopoMojo ISO into <SDDC_TOPO_DIR>/<public folder>, so a deeper IsoStore would not find it
    [[ "$store" == "[$DS_NAME] $SDDC_TOPO_DIR" || "$store" == "[$DS_NAME] $SDDC_TOPO_DIR/" ]] \
        || bad "Pod__IsoStore is '$store'; it must be exactly '[$DS_NAME] $SDDC_TOPO_DIR', where setup puts TopoMojo's ISO"
    for k in Pod__VmStore Pod__DiskStore Pod__IsoStore; do
        store=$(conf_get "$f" "$k"); rel=${store#"[$DS_NAME] "}
        [[ "$store" == "[$DS_NAME] "* ]] && ! has_traversal "$rel" && [[ "$rel" == "$SDDC_TOPO_DIR" || "$rel" == "$SDDC_TOPO_DIR/"* ]] \
            && ok "$k is inside the sandbox ($store)" \
            || bad "$k is '$store'; it must be '[$DS_NAME] $SDDC_TOPO_DIR' so TopoMojo's disks and ISOs stay out of production folders"
    done
    if [[ "$(conf_get "$f" Pod__IsNsxNetwork)" == "true" ]]; then
        # With NSX networking, IsNsxNetwork alone makes LoadPortGroups throw a NullReferenceException; production
        # also sets these companion keys, and TopoMojo then creates its own segments at runtime.
        [[ -n "$(conf_get "$f" Pod__Uplink)" ]] && ok "Pod__Uplink=$(conf_get "$f" Pod__Uplink)" || bad "Pod__Uplink must be set when Pod__IsNsxNetwork=true (else LoadPortGroups throws)"
        [[ -n "$(conf_get "$f" Pod__ExcludeNetworkMask)" ]] && ok "Pod__ExcludeNetworkMask is set" || warn "Pod__ExcludeNetworkMask is not set; TopoMojo may treat the SDDC's own networks as its own"
        [[ -n "$(conf_get "$f" Pod__Vlan__Reservations__0__Name)" ]] && ok "Pod__Vlan__Reservations is set" || bad "Pod__Vlan__Reservations__0__Id=0 and __Name=bridge-net are missing"
    fi
    [[ "$(conf_get "$f" Pod__Password)" == *'<'* ]] && bad "TopoMojo password is still a placeholder"
    [[ -z "$(conf_get "$f" Pod__Sddc__ApiKey)" || "$(conf_get "$f" Pod__Sddc__ApiKey)" == *'<'* ]] \
        && warn "TopoMojo NSX values (Pod__Sddc__*) are unfilled; NSX networking cannot be tested"
    # Browsers can't reach the private ESXi addresses in console tickets. With the querystring handler (TopoMojo's
    # default), TopoMojo swaps the ticket host for Core__ConsoleHost, the same proxy player-vm-api's RewriteHost uses.
    local handler proxy chost
    handler=$(conf_get "$f" Pod__TicketUrlHandler); handler=${handler:-querystring}
    proxy=$(conf_get "$PROFILE_DIR/player-vm-api.conf" RewriteHost__RewriteHostUrl)
    chost=$(conf_get "$f" Core__ConsoleHost)
    if [[ "${handler,,}" == querystring ]]; then
        if [[ -z "$chost" ]]; then bad "TopoMojo Core__ConsoleHost is unset; its consoles point at private ESXi addresses and time out (set it to ${proxy:-the console proxy})"
        elif [[ -n "$proxy" && "$chost" != "$proxy" ]]; then warn "TopoMojo Core__ConsoleHost is '$chost', player-vm-api RewriteHost uses '$proxy'"
        else ok "TopoMojo Core__ConsoleHost=$chost"; fi
    fi
    [[ "$(conf_get "$f" Core__Expirations__DryRun)" == "true" ]] && warn "Core__Expirations__DryRun is true; expirations will not really delete sandbox VMs"
    return 0
}

check_caster_profile() {
    local f="$PROFILE_DIR/caster-api.conf" srv want
    [[ -f "$f" ]] || { warn "no caster-api.conf for $ENV_NAME (Caster not configured)"; return; }
    srv=$(conf_get "$f" Terraform__EnvironmentVariables__Direct__VSPHERE_SERVER)
    want=$(conf_get "$PROFILE_DIR/player-vm-api.conf" Vsphere__Hosts__0__Address)
    [[ -n "$srv" && "$srv" == "$want" ]] && ok "Caster vSphere server matches player-vm-api: $srv" || warn "Caster VSPHERE_SERVER is '$srv', player-vm-api uses '$want'"
    [[ "$(conf_get "$f" Terraform__EnvironmentVariables__Direct__VSPHERE_PASSWORD)" == *'<'* ]] && bad "Caster vSphere password is still a placeholder"
    # Caster passes only VSPHERE_SERVER/USER/PASSWORD to Terraform. The pool is chosen inside the Design's HCL.
    warn "Caster Designs for the sandbox must look up the sandbox pool ($(basename "$SDDC_POOL")) by name (data \"vsphere_resource_pool\"); there is no env var for it"
}

check_services() {
    local entry name url code
    for entry in "Player API|$PLAYER_API/api/health/ready" "Player VM API|$VM_API/api/health/ready" "TopoMojo API|$TOPO_API/api/health/version"; do
        name="${entry%%|*}"; url="${entry#*|}"
        code=$(http_code "$url")
        [[ "$code" == 200 ]] && ok "$name is up" || warn "$name answered HTTP $code at ${url#http://localhost}"
    done
}

check_vcenter() {
    if [[ $HAVE_GOVC -eq 0 && $DRY_RUN -eq 0 ]]; then
        warn "govc is not installed; setup/clean need it (or use --dry-run and run the printed commands)"
        return
    fi
    if vc_read about >/dev/null; then ok "logged in to $VC_HOST as $VC_USER"; else
        [[ $DRY_RUN -eq 1 ]] || bad "could not log in to $VC_HOST with the profile login"; return; fi
    vc_read pool.info "$SDDC_GOVC_POOL" >/dev/null && ok "sandbox pool exists: $SDDC_POOL" || bad "sandbox pool not found: $SDDC_POOL"
    vc_read datastore.info "$DS_NAME" >/dev/null && ok "datastore exists: $DS_NAME" || bad "datastore not found: $DS_NAME"
    check_esxi_reach
}

# player-vm-api sends guest file transfers (task scripts, their output) straight to the ESXi host running the VM, so
# each host of the sandbox's cluster must answer on 443 from here, directly or through the profile's HTTPS_PROXY.
check_esxi_reach() {
    local proxy cluster=${SDDC_GOVC_POOL%%/Resources/*} h code down=() n=0
    proxy=$(conf_get "$PROFILE_DIR/player-vm-api.conf" HTTPS_PROXY)
    # .NET hands a host name to a socks5 proxy to resolve; curl does that only with socks5h
    local curl_proxy=${proxy/#socks5:\/\//socks5h://}
    while IFS= read -r h; do
        [[ -n "$h" ]] || continue
        h=${h##*/}; n=$((n + 1))
        code=$(curl -sk -o /dev/null -m 10 -w '%{http_code}' ${proxy:+--proxy "$curl_proxy"} "https://$h/" 2>/dev/null) || true
        [[ "$code" =~ ^[1-5][0-9][0-9]$ && "$code" != 000 ]] || down+=("$h")
    done < <(vc_read ls -t HostSystem "$cluster" 2>/dev/null)
    if [[ $n -eq 0 ]]; then warn "could not list the ESXi hosts of $cluster; their reachability is unchecked"
    elif [[ ${#down[@]} -eq 0 ]]; then ok "all $n ESXi host(s) answer on 443${proxy:+ through $proxy}"
    elif [[ -n "$proxy" ]]; then bad "ESXi host(s) not reachable through $proxy: ${down[*]}"
    else warn "ESXi host(s) not reachable from here: ${down[*]}; VM tasks and file transfers will fail. Set SDDC_HOST_PROXY and rerun profile"
    fi
}

cmd_preflight() {
    printf 'Preflight for %s\n' "$ENV_NAME"
    [[ -d "$PROFILE_DIR" ]] || { bad "no profile directory ${PROFILE_DIR#$REPO_ROOT/} (run scripts/configure-hypervisors.sh)"; return 1; }
    load_vcenter
    check_sandbox_overrides
    warn_state_dev
    check_selected_profile
    check_player_vm_profile
    check_topomojo_profile
    check_caster_profile
    check_vcenter
    check_services
    if [[ $FAILS -gt 0 ]]; then printf '\n%d check(s) failed.\n' "$FAILS"; return 1; fi
    printf '\nPreflight passed.\n'
}

# ------------------------------------------------------------
# profile
# ------------------------------------------------------------
# conf_set <file> <key> <value>: rewrites every active line for the key, matched as conf_get matches it, or appends
# one. Values go through the environment, so awk doesn't read escapes in them. Keeps the file's mode and owner.
conf_set() {
    local tmp
    [[ "$3" != *$'\n'* ]] || die "the value for $2 has a line break"
    tmp=$(mktemp)
    K="$2" V="$3" awk 'BEGIN { k = tolower(ENVIRON["K"]); line_out = ENVIRON["K"] "=" ENVIRON["V"] }
        { t = $0; bom = ""; if (NR == 1 && sub(/^\xef\xbb\xbf/, "", t)) bom = "\xef\xbb\xbf"
          if (t !~ /^[[:space:]]*#/ && (i = index(t, "="))) {
              key = substr(t, 1, i - 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
              if (tolower(key) == k) { print bom line_out; done = 1; next } }
          print }
        END { if (!done) print line_out }' "$1" > "$tmp" || { rm -f "$tmp"; die "could not rewrite ${1#$REPO_ROOT/}"; }
    cat "$tmp" > "$1"; rm -f "$tmp"
}

declare -A PROFILE_BACKED_UP=()
PROFILE_CHANGES=0
# profile_set <file> <key> <value> [keep]: sets a non-secret key, printing the old and new value. With keep, a value
# already there (and not a template <placeholder>) stays. The first change to a file backs it up next to it.
profile_set() {
    local f=$1 k=$2 v=$3 old rel=${1#$PROFILE_DIR/}
    old=$(conf_get "$f" "$k")
    if [[ "$old" == "$v" ]]; then ok "$rel $k=$v"; return; fi
    if [[ "${4:-}" == keep && -n "$old" && "$old" != *'<'* ]]; then ok "$rel $k=$old (kept)"; return; fi
    PROFILE_CHANGES=$((PROFILE_CHANGES + 1))
    if [[ $DRY_RUN -eq 1 ]]; then printf '  [dry-run] %s %s: %s -> %s\n' "$rel" "$k" "${old:-unset}" "$v"; return; fi
    if [[ -z "${PROFILE_BACKED_UP[$f]:-}" ]]; then
        cp -p "$f" "$f.bak-$(date +%Y%m%d-%H%M%S)" || die "could not back up ${f#$REPO_ROOT/}"
        PROFILE_BACKED_UP[$f]=1
    fi
    conf_set "$f" "$k" "$v"
    printf '  set   %s %s: %s -> %s\n' "$rel" "$k" "${old:-unset}" "$v"
}

# The SDDC's console proxy: SDDC_CONSOLE_HOST, else what the profile already has, else asked for. It isn't
# derivable, and no default is kept here.
console_host() {
    local h=${SDDC_CONSOLE_HOST:-} v
    if [[ -z "$h" ]]; then
        for v in "$(conf_get "$PROFILE_DIR/player-vm-api.conf" RewriteHost__RewriteHostUrl)" "$(conf_get "$PROFILE_DIR/topomojo.conf" Core__ConsoleHost)"; do
            [[ -n "$v" && "$v" != *'<'* ]] && { h=$v; break; }
        done
    fi
    if [[ -z "$h" ]] && is_tty; then
        read -r -p "Console proxy host for this SDDC (relays ESXi consoles; ask the team): " h || true
    fi
    [[ -n "$h" ]] || die "set SDDC_CONSOLE_HOST to this SDDC's console proxy host (the host that relays ESXi consoles)"
    [[ "$h" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?$ ]] || die "the console proxy must be a host name, with an optional :port, got '$h'"
    CONSOLE_HOST=$h
}

# The proxy player-vm-api uses to reach the ESXi hosts, which sit on the SDDC's private network: guest file transfers
# (task scripts and their output) go to the host that runs the VM, not through vCenter. SDDC_HOST_PROXY, else what the
# profile already has, else asked for; blank means none (the hosts are reachable from here). A socks5:// proxy hands
# host names to the far side to resolve, so it also works where only the far side resolves them.
host_proxy() {
    local p=${SDDC_HOST_PROXY-} asked=0
    if [[ -z "${SDDC_HOST_PROXY+x}" ]]; then
        p=$(conf_get "$PROFILE_DIR/player-vm-api.conf" HTTPS_PROXY)
        if [[ -z "$p" ]] && is_tty; then
            read -r -p "Proxy to reach this SDDC's ESXi hosts, e.g. socks5://host.docker.internal:1080 (blank for none): " p || true
            asked=1
        fi
    fi
    # .NET's socks5 already hands host names to the proxy, and it ignores a socks5h:// HTTPS_PROXY, so socks5h becomes socks5
    [[ "$p" == socks5h://* ]] && { p="socks5://${p#socks5h://}"; printf '  note  writing the proxy as %s: .NET reads socks5, which resolves names on the far side like socks5h\n' "$p"; }
    # govc and player-vm-api both use it, and socks5 and http are the schemes both read (Go has no socks4)
    [[ -z "$p" || "$p" =~ ^(socks5|http)://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?:[0-9]{1,5}/?$ ]] ||
        die "the host proxy must be socks5://host:port or http://host:port (what both govc and .NET read), got '$p'"
    [[ $asked -eq 0 || -n "$p" ]] || printf '  none  no host proxy; set SDDC_HOST_PROXY later if the ESXi hosts are not reachable from here\n'
    HOST_PROXY=$p
}

# Writes the settings preflight demands into a vSphere profile, making the profile first when it doesn't exist.
cmd_profile() {
    local pvm="$PROFILE_DIR/player-vm-api.conf" topo="$PROFILE_DIR/topomojo.conf" store k
    printf 'Profile %s for SDDC_DEV_ID=%s\n' "$ENV_NAME" "$SDDC_DEV_ID"
    if [[ ! -f "$pvm" ]]; then
        # the sddc setup asks the vSphere questions with the sandbox's defaults, then runs this command itself
        die "no profile at ${PROFILE_DIR#$REPO_ROOT/}; make it with: scripts/configure-hypervisors.sh sddc --profile $ENV_NAME"
    fi
    [[ -f "$topo" ]] || die "missing ${topo#$REPO_ROOT/}; make the profile with scripts/configure-hypervisors.sh vsphere --profile $ENV_NAME"
    warn_state_dev
    load_vcenter
    [[ -n "$DS_NAME" && "$DS_NAME" != *'<'* && "$DS_NAME" != *[\[\]]* ]] || die "Vsphere__Hosts__0__DsName in ${pvm#$REPO_ROOT/} is not a datastore name: '$DS_NAME'"
    console_host
    host_proxy
    store="[$DS_NAME] $SDDC_TOPO_DIR"
    # always set: these keep TopoMojo inside this developer's sandbox
    profile_set "$topo" Core__Tenant "$TOPO_TENANT"
    profile_set "$topo" Pod__PoolPath "$SDDC_POOL"
    for k in Pod__VmStore Pod__DiskStore Pod__IsoStore; do profile_set "$topo" "$k" "$store"; done
    # Browsers can't reach the private ESXi hosts, so both apps send consoles through the proxy. TopoMojo always names
    # the host in a vmhost query parameter, so the shared proxy reads that one, and player-vm-api must send the same.
    profile_set "$pvm" Proxmox__Enabled false
    profile_set "$pvm" RewriteHost__RewriteHost true
    profile_set "$pvm" RewriteHost__RewriteHostUrl "$CONSOLE_HOST"
    profile_set "$pvm" RewriteHost__RewriteHostQueryParam vmhost
    # .NET reads HTTPS_PROXY for every https call player-vm-api makes; local services (Keycloak) stay direct. A proxy
    # already in the profile stays unless SDDC_HOST_PROXY is set, to a new one or to empty for none.
    if [[ -n "$HOST_PROXY" ]]; then
        profile_set "$pvm" HTTPS_PROXY "$HOST_PROXY"
        profile_set "$pvm" NO_PROXY localhost,127.0.0.1 keep
    elif [[ -n "${SDDC_HOST_PROXY+x}" && -n "$(conf_get "$pvm" HTTPS_PROXY)" ]]; then
        # SDDC_HOST_PROXY set to empty clears a saved proxy; an empty HTTPS_PROXY means none to .NET and govc
        profile_set "$pvm" HTTPS_PROXY ""
    fi
    profile_set "$topo" Pod__TicketUrlHandler querystring keep
    profile_set "$topo" Core__ConsoleHost "$CONSOLE_HOST"
    # VMC's NSX networking; kept when the profile already sets them
    profile_set "$topo" Pod__IsNsxNetwork true keep
    profile_set "$topo" Pod__Uplink vmc-hostswitch keep
    profile_set "$topo" Pod__ExcludeNetworkMask vmcloud keep
    profile_set "$topo" Pod__Vlan__Reservations__0__Id 0 keep
    profile_set "$topo" Pod__Vlan__Reservations__0__Name bridge-net keep
    # TopoMojo's expiry clean-up would delete real gamespace VMs; it stays a dry run unless you turn it off
    profile_set "$topo" Core__Expirations__DryRun true keep
    if [[ $DRY_RUN -eq 1 ]]; then printf '\n%d change(s) would be made.\n' "$PROFILE_CHANGES"; return 0; fi
    printf '\n%d change(s) made' "$PROFILE_CHANGES"
    [[ $PROFILE_CHANGES -eq 0 ]] || printf '; the old files are kept as *.conf.bak-<time> in %s' "${PROFILE_DIR#$REPO_ROOT/}"
    printf '.\nRestart the AppHost if it is running, then run: SDDC_DEV_ID=%s scripts/setup-crucible-sddc.sh preflight %s\n' "$SDDC_DEV_ID" "$ENV_NAME"
}

# ------------------------------------------------------------
# images
# ------------------------------------------------------------
fetch() { # fetch <url> <dest>
    [[ -s "$2" ]] && return 0
    [[ $DRY_RUN -eq 1 ]] && { printf '  dry   download %s\n' "$1"; return 0; }
    mkdir -p "$CACHE_DIR"
    # Large images (the Debian ISO is ~3.7 GB) take a while on a slow link, so there is no total time limit: a transfer
    # gives up only after a minute below 10 kB/s. A partial .part is resumed, by a retry and by the next run.
    curl -fL --retry 3 -C - --speed-limit 10240 --speed-time 60 -o "$2.part" "$1" && mv "$2.part" "$2"
}

verify_sha256() { # verify_sha256 <file> <SHA256SUMS url> <name in sums> [download url]
    [[ $DRY_RUN -eq 1 ]] && return 0
    local want got
    want=$(curl -fsL -m 60 "$2" | awk -v n="*$3" '$2==n || $2==substr(n,2) {print $1}' | head -1)
    [[ -n "$want" ]] || die "no checksum for $3 at $2"
    got=$(sha256sum "$1" | awk '{print $1}')
    # A release URL moves to each new build, so a copy cached from an earlier run stops matching its SHA256SUMS.
    # With the download url, the stale copy is fetched again once instead of failing this run.
    if [[ "$want" != "$got" && -n "${4:-}" ]]; then
        rm -f "$1"
        warn "the cached $3 doesn't match the current checksums (likely a newer upstream build); downloading it again"
        fetch "$4" "$1" || die "could not download $3 again"
        got=$(sha256sum "$1" | awk '{print $1}')
    fi
    [[ "$want" == "$got" ]] || { rm -f "$1"; die "checksum mismatch for $3 (deleted the download)"; }
    ok "checksum verified: $3"
}

verify_pinned_sha256() { # verify_pinned_sha256 <file> <sha256>
    [[ $DRY_RUN -eq 1 ]] && return 0
    local got; got=$(sha256sum "$1" | awk '{print $1}')
    [[ "$got" == "$2" ]] || { rm -f "$1"; die "checksum mismatch for $(basename "$1") (deleted the download)"; }
    ok "checksum verified: $(basename "$1")"
}

# ------------------------------------------------------------
# sandbox build
# ------------------------------------------------------------
# govc vm.info exits 0 for a VM that does not exist (and prints nothing), so test its output, not its status.
# A failed read stops the script: treating an unreadable VM as missing would let clean drop it from the state.
vm_exists() {
    [[ $DRY_RUN -eq 1 ]] && return 1
    [[ $HAVE_GOVC -eq 1 ]] || die "govc is not installed"
    local out; out=$(govc_run vm.info "$SDDC_VM_FOLDER/$1" 2>/dev/null) || die "could not read $1 from vCenter"
    [[ -n "$out" ]]
}

vm_prop() { vc_read object.collect -s "$SDDC_VM_FOLDER/$1" "$2" || true; }   # vm_prop <vm> <property>
vm_uuid() { local u; u=$(vm_prop "$1" config.uuid); echo "${u,,}"; }

# vm.destroy also deletes every disk attached to the VM. Refuse unless each disk is in the VM's own home folder, so a
# disk attached from the topomojo folder (or anywhere else) never goes with it.
assert_disks_own() { # assert_disks_own <vm>
    [[ $DRY_RUN -eq 1 ]] && return 0
    local vmx home json disks disk
    vmx=$(vm_prop "$1" config.files.vmPathName)
    [[ "$vmx" == "["*"/"* ]] || die "could not read the home folder of $1; not destroying it"
    home="${vmx%/*}/"
    # setup's VMs live in a folder of their own at the root of the profile's datastore; anything else isn't one of them
    local rel="${home#"[$DS_NAME] "}"
    [[ "$home" == "[$DS_NAME] "* && "$rel" =~ ^[^/]+/$ && "${rel%/}" != "$SDDC_DS_DIR" ]] && ! has_traversal "${rel%/}" \
        || die "refusing to destroy $1: its home folder $home is not a root folder of its own on $DS_NAME"
    # read and parse first, so a failed read or an unexpected shape stops here instead of looking like "no disks"
    json=$(vc_read device.info -json -vm "$SDDC_VM_FOLDER/$1") || die "could not read the disks of $1; not destroying it"
    disks=$(jq -r '(.devices // .Devices) as $d
        | if ($d | type) != "array" then error("no device list") else $d[] end
        | select((.type // .Type) == "VirtualDisk")
        | (.backing.fileName // .Backing.FileName // "") | if . == "" then error("disk without a file") else . end' <<< "$json" 2>/dev/null) \
        || die "could not parse the disks of $1 (or one has no file); not destroying it"
    while IFS= read -r disk; do
        [[ -n "$disk" ]] || continue   # only the empty line of a VM with no disks
        [[ "$disk" == "$home"* && "${disk#"$home"}" != */* ]] \
            || die "refusing to destroy $1: its disk '$disk' is outside its own folder ($home); detach the disk first"
    done <<< "$disks"
}

# govc says "was not found" for a missing file; any other failure is a read error and stops the script.
ds_file_exists() { # ds_file_exists <datastore path>
    if [[ $DRY_RUN -eq 1 ]]; then printf '  dry   govc datastore.ls -ds %s %s\n' "$DS_NAME" "$1" >&2; return 1; fi
    [[ $HAVE_GOVC -eq 1 ]] || die "govc is not installed"
    local out
    out=$(govc_run datastore.ls -ds "$DS_NAME" "$1" 2>&1) && return 0
    [[ "$out" == *"was not found"* ]] && return 1
    die "could not check $1 on $DS_NAME: ${out:0:200}"
}

# The sandbox names carry the developer id, so a VM of the same name is this developer's, made from another machine
# or profile. setup uses it, but only the state that created a VM may destroy it.
warn_unowned() { # warn_unowned <vm>
    [[ $DRY_RUN -eq 1 ]] && return 0
    local mine; mine=$(state_get --arg n "$1" '.vms[] | select(.name == $n) | .uuid // empty')
    [[ -n "$mine" && "$mine" == "$(vm_uuid "$1")" ]] && return 0
    warn "$1 already exists and this state didn't create it (your other machine or profile did?); using it, but clean here won't remove it"
}

ensure_powered_on() { # ensure_powered_on <vm>
    [[ "$(vm_prop "$1" runtime.powerState)" == poweredOn ]] && return 0
    vc_write "$1" vm.power -on "$SDDC_VM_FOLDER/$1" && return 0
    bad "could not power on $1"; return 1
}

record_vm() { # record_vm <vm>: remember the VM and the UUID it was created with, keeping the entry's other fields
    [[ $DRY_RUN -eq 1 ]] && return 0
    local u; u=$(vm_uuid "$1")
    [[ -n "$u" ]] || { bad "created $1 but could not read its UUID; it is not recorded, so clean won't remove it"; return 0; }
    state_update --arg n "$1" --arg u "$u" \
        '.vms |= (if any(.[]; .name == $n) then map(if .name == $n then .uuid = $u else . end) else . + [{"name":$n,"uuid":$u}] end)'
}

# Debian live Xfce: an empty VM booting the ISO to a desktop, like TinyCore's but sized for a desktop
seed_debian() {
    local name iso ds_iso
    # an existing VM keeps the ISO it boots; checking for a newer release would upload ~3.7 GB more on every point release
    if vm_exists "$NAME_DEBIAN"; then
        warn_unowned "$NAME_DEBIAN"
        if ensure_powered_on "$NAME_DEBIAN"; then ok "$NAME_DEBIAN ready (boots to the live desktop)"; fi
        return 0
    fi
    if [[ $DRY_RUN -eq 1 ]]; then name="debian-live-<current>-amd64-xfce.iso"
    else
        name=$(curl -fsL -m 60 "$DEBIAN_LIVE_BASE/SHA256SUMS" | awk '{sub(/^\*/, "", $2); print $2}' | grep -E "$DEBIAN_LIVE_PATTERN" | head -1) || true
        [[ -n "$name" ]] || { warn "no live Xfce ISO listed at $DEBIAN_LIVE_BASE/SHA256SUMS; skipped $NAME_DEBIAN"; return 0; }
    fi
    iso="$CACHE_DIR/$name"; ds_iso="$SDDC_CASTER_DIR/iso/$name"
    fetch "$DEBIAN_LIVE_BASE/$name" "$iso" || { warn "could not download $name; skipped $NAME_DEBIAN"; return 0; }
    [[ $DRY_RUN -eq 1 || -s "$iso" ]] && verify_sha256 "$iso" "$DEBIAN_LIVE_BASE/SHA256SUMS" "$name" "$DEBIAN_LIVE_BASE/$name"
    if ! ds_file_exists "$ds_iso"; then
        vc_write "$ds_iso" datastore.upload -ds "$DS_NAME" "$iso" "$ds_iso"
        state_update --arg p "$ds_iso" '.files += [$p] | .files |= unique'
    fi
    # debian11_64Guest, not debian12: the cluster makes vmx-19 VMs, and debian12_64Guest needs vmx-20, so no host would run it.
    vc_write "$NAME_DEBIAN" vm.create -pool "$SDDC_GOVC_POOL" -ds "$DS_NAME" -folder "$SDDC_VM_FOLDER" \
        -c 2 -m 2048 -g debian11_64Guest -net "$SDDC_VM_NETWORK" -on=false -disk 1GB -iso "[$DS_NAME] $ds_iso" "$NAME_DEBIAN"
    record_vm "$NAME_DEBIAN"
    if ensure_powered_on "$NAME_DEBIAN"; then ok "$NAME_DEBIAN ready (boots to the live desktop)"; fi
}

# Ubuntu cloud image: the one seed VM with VMware Tools, so Player VM API tasks run on it with no manual step. The OVA's
# NIC is dropped before import: the sandbox network "none" is on no host, which vm.create accepts but an OVF import
# refuses, and tasks need no network. cloud-init sets the login from user-data, never expiring it: a guest operation
# can't change an expired password. The password is fixed and public, like the other dev VMs', and the VM is on no
# network.
UBUNTU_USER=ubuntu UBUNTU_PASSWORD=password
seed_ubuntu() {
    local ova="$CACHE_DIR/$UBUNTU_OVA" dir="$CACHE_DIR/ubuntu-ovf" opts="$CACHE_DIR/ubuntu-import-options.json" ovf ud
    fetch "$UBUNTU_BASE/$UBUNTU_OVA" "$ova"; [[ -s "$ova" ]] && verify_sha256 "$ova" "$UBUNTU_BASE/SHA256SUMS" "$UBUNTU_OVA" "$UBUNTU_BASE/$UBUNTU_OVA"
    if vm_exists "$NAME_UBUNTU"; then
        warn_unowned "$NAME_UBUNTU"
        if [[ "$(vm_prop "$NAME_UBUNTU" config.template)" == true ]]; then
            warn "$NAME_UBUNTU is a template from an older setup; run clean, then setup, to replace it with a running VM"
            return 0
        fi
    else
        ovf="$dir/ubuntu.ovf"
        if [[ $DRY_RUN -eq 0 ]]; then
            rm -rf "$dir"; mkdir -p "$dir"
            tar -xf "$ova" -C "$dir" || { warn "could not unpack $UBUNTU_OVA; skipped $NAME_UBUNTU"; return 0; }
            # the manifest no longer matches once the descriptor is edited, and govc checks it when present
            rm -f "$dir"/*.mf
            local -a found; mapfile -t found < <(compgen -G "$dir/*.ovf" || true)
            [[ ${#found[@]} -eq 1 ]] || { warn "$UBUNTU_OVA does not hold one OVF descriptor; skipped $NAME_UBUNTU"; return 0; }
            drop_ovf_nic "${found[0]}" > "$ovf" && rm -f "${found[0]}"
            ud=$(printf '#cloud-config\nchpasswd:\n  expire: false\n  users:\n    - {name: %s, password: %s, type: text}\n' \
                "$UBUNTU_USER" "$UBUNTU_PASSWORD" | base64 -w0)
            govc_run import.spec "$ovf" | jq --arg n "$NAME_UBUNTU" --arg ud "$ud" '.NetworkMapping = [] | .PowerOn = false
                | .MarkAsTemplate = false | .Name = $n
                | .PropertyMapping |= map(if .Key == "user-data" then .Value = $ud
                    elif .Key == "hostname" or .Key == "instance-id" then .Value = $n else . end)' > "$opts"
        fi
        if vc_write "$NAME_UBUNTU" import.ovf -options "$opts" -pool "$SDDC_GOVC_POOL" -ds "$DS_NAME" -folder "$SDDC_VM_FOLDER" -name "$NAME_UBUNTU" "$ovf"; then
            record_vm "$NAME_UBUNTU"
        else
            warn "$NAME_UBUNTU was not imported; its disk goes to an ESXi host, so check preflight's ESXi line (SDDC_HOST_PROXY); skipped"
            return 0
        fi
    fi
    if ensure_powered_on "$NAME_UBUNTU"; then ok "$NAME_UBUNTU ready (tasks log in as $UBUNTU_USER/$UBUNTU_PASSWORD about a minute after boot, once cloud-init sets it)"; fi
}

# drop_ovf_nic <ovf>: prints the descriptor without its NetworkSection and its Ethernet Item (rasd:ResourceType 10)
drop_ovf_nic() {
    awk '/<NetworkSection[ >]/ { skip = 1 } skip { if (/<\/NetworkSection>/) skip = 0; next }
         /<Item[ >]/ { buf = $0 "\n"; initem = 1; nic = 0; next }
         initem { buf = buf $0 "\n"; if (/<rasd:ResourceType>10<\/rasd:ResourceType>/) nic = 1
                  if (/<\/Item>/) { initem = 0; if (!nic) printf "%s", buf } ; next }
         { print }' "$1"
}

build_sandbox() {
    printf '\nSandbox in %s\n' "$SDDC_POOL"
    vc_write "$SDDC_DS_DIR" datastore.mkdir -ds "$DS_NAME" -p "$SDDC_DS_DIR"
    # Both sub-folders are made here, before TopoMojo first connects: on vSAN the root is one storage object, and
    # TopoMojo may not create missing parent folders itself. ISOs here share the root's space limit (vSAN default
    # ~255 GB), so keep only the seed ISOs (TinyCore, and the ~3.7 GB Debian desktop); no large ISO libraries.
    vc_write "$SDDC_CASTER_DIR" datastore.mkdir -ds "$DS_NAME" -p "$SDDC_CASTER_DIR"
    vc_write "$SDDC_CASTER_DIR/iso" datastore.mkdir -ds "$DS_NAME" -p "$SDDC_CASTER_DIR/iso"
    vc_write "$SDDC_TOPO_DIR" datastore.mkdir -ds "$DS_NAME" -p "$SDDC_TOPO_DIR"
    vc_write "$SDDC_TOPO_DIR/$TOPO_PUBLIC_ISO" datastore.mkdir -ds "$DS_NAME" -p "$SDDC_TOPO_DIR/$TOPO_PUBLIC_ISO"
    vc_read folder.info "$SDDC_VM_FOLDER" >/dev/null || vc_write "$SDDC_VM_FOLDER" folder.create "$SDDC_VM_FOLDER"
    ok "folders ready"

    # TinyCore: an empty small VM booting the ISO
    local iso="$CACHE_DIR/$TINYCORE_ISO" ds_iso="$SDDC_CASTER_DIR/iso/$TINYCORE_ISO"
    fetch "$TINYCORE_URL" "$iso"; [[ -s "$iso" ]] && verify_pinned_sha256 "$iso" "$TINYCORE_SHA256"
    # An ISO attached to a running VM is locked, so upload only when it isn't there. Record it for deletion only when
    # this run uploaded it: one already there may belong to another profile's sandbox.
    if ! ds_file_exists "$ds_iso"; then
        vc_write "$ds_iso" datastore.upload -ds "$DS_NAME" "$iso" "$ds_iso"
        state_update --arg p "$ds_iso" '.files += [$p] | .files |= unique'
    fi
    # TopoMojo boots ISOs only from its own IsoStore. This copy is left in place by clean, which never deletes under
    # the topomojo folder; a later setup finds it there and reuses it.
    local topo_iso="$SDDC_TOPO_DIR/$TOPO_PUBLIC_ISO/$TINYCORE_ISO"
    if ! ds_file_exists "$topo_iso"; then
        vc_write "$topo_iso" datastore.upload -ds "$DS_NAME" "$iso" "$topo_iso"
    fi
    if ! vm_exists "$NAME_TINYCORE"; then
        vc_write "$NAME_TINYCORE" vm.create -pool "$SDDC_GOVC_POOL" -ds "$DS_NAME" -folder "$SDDC_VM_FOLDER" \
            -c 1 -m 256 -g otherLinux64Guest -net "$SDDC_VM_NETWORK" -on=false -disk 1GB -iso "[$DS_NAME] $ds_iso" "$NAME_TINYCORE"
        record_vm "$NAME_TINYCORE"
    else
        warn_unowned "$NAME_TINYCORE"
    fi
    if ensure_powered_on "$NAME_TINYCORE"; then ok "$NAME_TINYCORE ready"; fi

    [[ "$SDDC_DEBIAN" == 0 ]] || seed_debian

    seed_ubuntu
}

# ------------------------------------------------------------
# Player registration (view, team, VMs by BIOS UUID)
# ------------------------------------------------------------
ensure_view() {
    local id
    api GET "$PLAYER_API/api/views"
    [[ "$API_CODE" == 200 ]] || die "Player API GET /api/views returned HTTP $API_CODE"
    id=$(jq -r --arg n "$VIEW_NAME" '[.[] | select(.name==$n)][0].id // empty' <<< "$API_BODY")
    if [[ -z "$id" ]]; then
        api_write POST "$PLAYER_API/api/views" "$(jq -nc --arg n "$VIEW_NAME" '{name:$n,description:"Local SDDC sandbox testing. Created by setup-crucible-sddc.sh",status:"Active",isTemplate:false,createAdminTeam:true}')"
        [[ "$API_CODE" =~ ^2 ]] || die "could not create the view (HTTP $API_CODE): ${API_BODY:0:200}"
        id=$(jq -r '.id // empty' <<< "$API_BODY"); [[ -n "$id" || $DRY_RUN -eq 1 ]] || die "view created but no id returned"
        ok "created view '$VIEW_NAME' (${id:-dry-run})"
    else
        ok "view '$VIEW_NAME' exists ($id)"
    fi
    VIEW_ID="${id:-dry-run}"
}

ensure_team() {
    local id
    [[ "$VIEW_ID" == dry-run ]] && { TEAM_ID=dry-run; return; }
    api GET "$PLAYER_API/api/views/$VIEW_ID/teams"
    [[ "$API_CODE" == 200 ]] || die "Player API teams lookup returned HTTP $API_CODE"
    id=$(jq -r '[.[] | select(.name=="Admin")][0].id // empty' <<< "$API_BODY")
    [[ -n "$id" ]] || die "view '$VIEW_NAME' has no team named 'Admin' (teams: $(jq -r '[.[].name] | if length == 0 then "none" else join(", ") end' <<< "$API_BODY")); delete or rename that view, then rerun setup"
    TEAM_ID="$id"
    ok "team 'Admin' ($TEAM_ID)"
}

register_vm() { # register_vm <name> <uuid>
    local name="$1" uuid="$2" old
    # a row an earlier VM of this name left behind would otherwise be forgotten when the new id replaces it
    old=$(state_get --arg n "$name" '.vms[] | select(.name == $n) | .registered // empty')
    if [[ -n "$old" && "$old" != "$uuid" ]]; then
        api_write DELETE "$VM_API/api/vms/$old"
        [[ "$API_CODE" =~ ^2 || "$API_CODE" == 404 ]] && ok "removed the local row of an earlier $name" \
            || { bad "could not remove the local row of an earlier $name (HTTP $API_CODE)"; return 0; }
    fi
    api GET "$VM_API/api/vms/$uuid"
    if [[ "$API_CODE" == 200 ]]; then
        ok "$name already registered"
    else
        api_write POST "$VM_API/api/vms" "$(jq -nc --arg id "$uuid" --arg n "$name" --arg t "$TEAM_ID" --arg u "$CONSOLE_UI/vm/$uuid/console" \
            '{id:$id,name:$n,url:$u,teamIds:[$t],embeddable:true}')"
        [[ "$API_CODE" =~ ^2 ]] || { bad "$name registration failed (HTTP $API_CODE): ${API_BODY:0:160}"; return 0; }
        ok "registered $name"
    fi
    # .registered holds the VM API row id. It is recorded even when the row already existed, and an entry is added if the
    # state lost the VM, so clean removes the row either way. Only setup's record_vm sets .uuid, which allows a destroy.
    state_update --arg n "$name" --arg u "$uuid" \
        '.vms |= (if any(.[]; .name == $n) then map(if .name == $n then .registered = $u else . end) else . + [{"name":$n,"registered":$u}] end)'
}

# The view's Virtual Machines app, made from Player's template and put on the Admin team. Without it Player shows the
# view with no applications. The template is the one that opens the view's VM list in the VM UI (VM_UI; not its map,
# and not another app such as the Dashboard, whose URLs also end in /views/<id>), preferring one that passes the theme.
ensure_vm_app() {
    local tid app
    if [[ "$VIEW_ID" == dry-run ]]; then
        api_write POST "$PLAYER_API/api/views/$VIEW_ID/applications"; api_write POST "$PLAYER_API/api/teams/$TEAM_ID/application-instances"
        return 0
    fi
    api GET "$PLAYER_API/api/teams/$TEAM_ID/application-instances"
    [[ "$API_CODE" == 200 ]] || { bad "could not read team Admin's applications (HTTP $API_CODE)"; return 0; }
    if jq -e --arg u "${VM_UI%/}/views/$VIEW_ID" 'any(.[]; .url != null and (.url | startswith($u)) and (.url | ltrimstr($u) | test("^([?]|$)")))' <<< "$API_BODY" >/dev/null; then
        ok "team Admin has the Virtual Machines app"; return 0
    fi
    api GET "$PLAYER_API/api/application-templates"
    [[ "$API_CODE" == 200 ]] || { bad "could not read Player's application templates (HTTP $API_CODE)"; return 0; }
    tid=$(jq -r --arg u "${VM_UI%/}/views/{viewId}" '[.[] | select(.url != null and (.url | startswith($u)) and (.url | ltrimstr($u) | test("^([?]|$)")))]
        | (map(select(.url | contains("{theme}"))) + .)[0].id // empty' <<< "$API_BODY")
    [[ -n "$tid" ]] || { warn "Player has no application template that opens a view's VMs; add a Virtual Machines app to the view by hand"; return 0; }
    api GET "$PLAYER_API/api/views/$VIEW_ID/applications"
    [[ "$API_CODE" == 200 ]] || { bad "could not read the view's applications (HTTP $API_CODE)"; return 0; }
    app=$(jq -r --arg t "$tid" '[.[] | select(.applicationTemplateId == $t)][0].id // empty' <<< "$API_BODY")
    if [[ -z "$app" ]]; then
        api_write POST "$PLAYER_API/api/views/$VIEW_ID/applications" "$(jq -nc --arg t "$tid" '{applicationTemplateId:$t}')"
        [[ "$API_CODE" =~ ^2 ]] || { bad "could not add the Virtual Machines app to the view (HTTP $API_CODE): ${API_BODY:0:160}"; return 0; }
        app=$(jq -r '.id // empty' <<< "$API_BODY")
    fi
    api_write POST "$PLAYER_API/api/teams/$TEAM_ID/application-instances" "$(jq -nc --arg a "$app" '{applicationId:$a,displayOrder:0}')"
    [[ "$API_CODE" =~ ^2 ]] || { bad "could not put the Virtual Machines app on team Admin (HTTP $API_CODE): ${API_BODY:0:160}"; return 0; }
    wrote "added the Virtual Machines app to team Admin"
}

register_player() {
    printf '\nPlayer\n'
    get_token
    ensure_view; ensure_team; ensure_vm_app
    state_update --arg v "$VIEW_ID" '.viewId=$v'
    local name uuid
    for name in "$NAME_TINYCORE" "$NAME_DEBIAN" "$NAME_UBUNTU"; do
        # Debian and Ubuntu seeding only warn when they fail, so a missing VM of theirs is no failure here
        if [[ "$name" != "$NAME_TINYCORE" ]]; then
            [[ "$name" != "$NAME_DEBIAN" || "$SDDC_DEBIAN" != 0 ]] || continue
            [[ $DRY_RUN -eq 1 ]] || vm_exists "$name" || continue
            # an Ubuntu template left by an older setup can't run or show a console; seed_ubuntu already warned
            [[ "$name" != "$NAME_UBUNTU" || $DRY_RUN -eq 1 || "$(vm_prop "$name" config.template)" != true ]] || continue
        fi
        uuid=$(vm_uuid "$name")
        if [[ -n "$uuid" ]]; then register_vm "$name" "$uuid"
        elif [[ $DRY_RUN -eq 1 ]]; then printf '  dry   register %s (BIOS UUID read from vCenter)\n' "$name"
        else bad "could not read the BIOS UUID of $name"; fi
    done
}

# ------------------------------------------------------------
# TopoMojo workspace (stock template linked into a workspace)
# ------------------------------------------------------------
# Like the VMs, each object is found by name, and recorded only when this run created it: clean removes only those.
# .topomojo.workspaceRef is the workspace in use whoever made it, for status; it never allows a delete.
TOPO_ISO="[ds] $TOPO_PUBLIC_ISO/$TINYCORE_ISO"   # [ds] is TopoMojo's shorthand for its IsoStore
ensure_topo_template() {
    local id detail
    topo_api GET "$TOPO_API/api/templates?Term=$(uri "$NAME_TOPO_TEMPLATE")"
    [[ "$API_CODE" == 200 ]] || die "TopoMojo GET /api/templates returned HTTP $API_CODE"
    # a stock template has no workspace; an unlinked clone of one keeps the name but lives in a workspace
    id=$(jq -r --arg n "$NAME_TOPO_TEMPLATE" '[.[] | select(.name == $n and (.isLinked | not) and ((.workspaceId // "") == ""))][0].id // empty' <<< "$API_BODY")
    if [[ -n "$id" ]]; then
        [[ "$(state_get '.topomojo.templateId // empty')" == "$id" ]] || warn "template $NAME_TOPO_TEMPLATE ($id) exists but this state didn't create it; using it, and clean leaves it"
        ok "template $NAME_TOPO_TEMPLATE exists ($id)"
    else
        # No Eth and no Networks: a network would need NSX segments. The Iso here is only a default; TopoMojo deploys
        # the linked copy's own Iso, which register_topomojo sets.
        detail=$(jq -nc --arg n "$NAME_TOPO_TEMPLATE" --arg iso "$TOPO_ISO" \
            '{Name:$n,Cpu:"1x1",Ram:1,Guest:"otherLinux64",Iso:$iso,Eth:[],Disks:[],AutoStart:true}')
        topo_write POST "$TOPO_API/api/template-detail" "$(jq -nc --arg n "$NAME_TOPO_TEMPLATE" --arg d "$detail" \
            '{name:$n,description:"TinyCore ISO, no disk or network. Created by setup-crucible-sddc.sh",networks:"",detail:$d}')"
        [[ "$API_CODE" =~ ^2 ]] || die "could not create the TopoMojo template (HTTP $API_CODE): ${API_BODY:0:200}"
        id=$(jq -r '.id // empty' <<< "$API_BODY"); [[ -n "$id" || $DRY_RUN -eq 1 ]] || die "template created but no id returned"
        state_update --arg t "$id" '.topomojo.templateId = $t'
        ok "created template $NAME_TOPO_TEMPLATE (${id:-dry-run})"
    fi
    TOPO_TEMPLATE_ID="${id:-dry-run}"
}

ensure_topo_workspace() {
    local id n
    topo_api GET "$TOPO_API/api/workspaces?Term=$(uri "$TOPO_WORKSPACE_NAME")"
    [[ "$API_CODE" == 200 ]] || die "TopoMojo GET /api/workspaces returned HTTP $API_CODE"
    n=$(jq --arg n "$TOPO_WORKSPACE_NAME" '[.[] | select(.name == $n)] | length' <<< "$API_BODY")
    [[ "$n" -le 1 ]] || die "$n TopoMojo workspaces are named '$TOPO_WORKSPACE_NAME'; delete or rename the extra ones, then rerun"
    id=$(jq -r --arg n "$TOPO_WORKSPACE_NAME" '[.[] | select(.name == $n)][0].id // empty' <<< "$API_BODY")
    if [[ -n "$id" ]]; then
        [[ "$(state_get '.topomojo.workspaceId // empty')" == "$id" ]] || warn "workspace '$TOPO_WORKSPACE_NAME' ($id) exists but this state didn't create it; using it, and clean leaves it"
        ok "workspace '$TOPO_WORKSPACE_NAME' exists ($id)"
    else
        topo_write POST "$TOPO_API/api/workspace" "$(jq -nc --arg n "$TOPO_WORKSPACE_NAME" \
            '{name:$n,description:"Deploys a TinyCore VM into the SDDC sandbox pool. Created by setup-crucible-sddc.sh",author:"setup-crucible-sddc.sh"}')"
        [[ "$API_CODE" =~ ^2 ]] || die "could not create the TopoMojo workspace (HTTP $API_CODE): ${API_BODY:0:200}"
        id=$(jq -r '.id // empty' <<< "$API_BODY"); [[ -n "$id" || $DRY_RUN -eq 1 ]] || die "workspace created but no id returned"
        state_update --arg w "$id" '.topomojo.workspaceId = $w'
        ok "created workspace '$TOPO_WORKSPACE_NAME' (${id:-dry-run})"
    fi
    TOPO_WORKSPACE_ID="${id:-dry-run}"
    state_update --arg w "$id" '.topomojo.workspaceRef = $w'
}

# Link the template into the workspace, then give the linked copy the ISO. TopoMojo deploys a linked template with
# its own Iso column, which a link copies from the stock template's, and a stock template made through
# /api/template-detail has none; without this the VM boots an empty CD.
register_topomojo() {
    printf '\nTopoMojo\n'
    get_topo_token
    ensure_topo_template
    ensure_topo_workspace
    local lid=""
    if [[ "$TOPO_WORKSPACE_ID" != dry-run ]]; then
        # the workspace's own templates; /api/workspace/{id}/templates is the catalog it may link from
        topo_api GET "$TOPO_API/api/workspace/$TOPO_WORKSPACE_ID"
        [[ "$API_CODE" == 200 ]] || die "TopoMojo GET /api/workspace returned HTTP $API_CODE"
        lid=$(jq -r --arg p "$TOPO_TEMPLATE_ID" '[.templates[]? | select(.parentId == $p)][0].id // empty' <<< "$API_BODY")
    fi
    if [[ -n "$lid" ]]; then
        ok "the workspace already links $NAME_TOPO_TEMPLATE"
    else
        topo_write POST "$TOPO_API/api/template" "$(jq -nc --arg t "$TOPO_TEMPLATE_ID" --arg w "$TOPO_WORKSPACE_ID" '{templateId:$t,workspaceId:$w}')"
        [[ "$API_CODE" =~ ^2 ]] || { bad "could not link $NAME_TOPO_TEMPLATE into the workspace (HTTP $API_CODE): ${API_BODY:0:160}"; return 0; }
        lid=$(jq -r '.id // empty' <<< "$API_BODY")
        ok "linked $NAME_TOPO_TEMPLATE into the workspace"
    fi
    if [[ -z "$lid" ]]; then
        [[ $DRY_RUN -eq 1 ]] && { printf '  dry   PUT %s (set the new link'"'"'s iso)\n' "${TOPO_API#http://}/api/template"; return 0; }
        bad "the link returned no template id, so its ISO was not set"; return 0
    fi
    topo_api GET "$TOPO_API/api/template/$lid"
    [[ "$API_CODE" == 200 ]] || { bad "could not read the linked template $lid (HTTP $API_CODE)"; return 0; }
    local iso; iso=$(jq -r '.iso // ""' <<< "$API_BODY")
    if [[ "$iso" == "$TOPO_ISO" ]]; then ok "the linked template boots $TINYCORE_ISO"; return 0; fi
    # an ISO someone chose in a workspace this state didn't create is theirs to keep
    if [[ -n "$iso" && "$(state_get '.topomojo.workspaceId // empty')" != "$TOPO_WORKSPACE_ID" ]]; then
        warn "the linked template boots '$iso', not $TINYCORE_ISO; this state didn't create the workspace, so it is left as it is"; return 0
    fi
    # PUT replaces every field it takes, so send the template's current values with only iso changed
    topo_write PUT "$TOPO_API/api/template" "$(jq -c --arg iso "$TOPO_ISO" '{id,name,description,networks,iso:$iso,isHidden,guestinfo,replicas,variant}' <<< "$API_BODY")"
    [[ "$API_CODE" =~ ^2 ]] || { bad "could not set the linked template's ISO (HTTP $API_CODE): ${API_BODY:0:160}"; return 0; }
    ok "the linked template boots $TINYCORE_ISO"
}

# clean_topo <kind> <id> <name> <api path>: delete one recorded TopoMojo object if it still has its name.
# Returns 0 when it is gone, 2 when it was renamed and is left in place, 1 when a read or the delete failed.
clean_topo() {
    local kind="$1" id="$2" name="$3" now
    topo_api GET "$TOPO_API$4"
    if topo_missing; then ok "TopoMojo $kind $name is already gone"; return 0; fi
    [[ "$API_CODE" == 200 ]] || { bad "could not read TopoMojo $kind $id (HTTP $API_CODE)"; return 1; }
    now=$(jq -r '.name // empty' <<< "$API_BODY")
    if [[ "$now" != "$name" ]]; then
        warn "not deleting TopoMojo $kind $id: it is named '$now', not '$name'. Dropped it from the state"; return 2
    fi
    topo_write DELETE "$TOPO_API$4"
    [[ "$API_CODE" =~ ^2 ]] || topo_missing || { bad "could not delete TopoMojo $kind $name (HTTP $API_CODE): ${API_BODY:0:160}"; return 1; }
    wrote "deleted TopoMojo $kind $name"
}

# The workspace goes first: TopoMojo refuses to delete a template that a workspace still links, and deleting the
# workspace also removes its gamespace VMs and its linked copy of the template. A TopoMojo failure keeps its ids in
# the state and lets clean go on to the VMs and files.
clean_topomojo() {
    local wid tid
    wid=$(state_get '.topomojo.workspaceId // empty'); tid=$(state_get '.topomojo.templateId // empty')
    [[ -n "$wid$tid" ]] || return 0
    try_topo_token || { bad "could not get a TopoMojo token; the TopoMojo workspace and template stay in the state for a rerun"; return 0; }
    if [[ -n "$wid" ]]; then
        local rc=0; clean_topo workspace "$wid" "$TOPO_WORKSPACE_NAME" "/api/workspace/$wid" || rc=$?
        [[ $rc -eq 1 ]] && return 0   # the workspace is still there, and still links the template
        state_update 'del(.topomojo.workspaceId, .topomojo.workspaceRef)'
        if [[ $rc -eq 2 && -n "$tid" ]]; then
            # the renamed workspace still links the template, so TopoMojo would refuse every delete
            warn "not deleting TopoMojo template $tid: the renamed workspace still links it. Dropped it from the state"
            state_update 'del(.topomojo.templateId)'; return 0
        fi
    fi
    if [[ -n "$tid" ]]; then
        local rc=0; clean_topo template "$tid" "$NAME_TOPO_TEMPLATE" "/api/template/$tid" || rc=$?
        [[ $rc -eq 1 ]] || state_update 'del(.topomojo.templateId)'
    fi
    return 0
}

# ------------------------------------------------------------
# console handshake check (RFB over the webmks ticket; handshake only, no input)
# ------------------------------------------------------------
handshake() { # handshake <uuid>
    local uuid="$1" ticket
    command -v node >/dev/null || { echo "skipped (node not installed)"; return 0; }
    api GET "$VM_API/api/vms/vsphere/$uuid"
    [[ "$API_CODE" == 200 ]] || { echo "no ticket (HTTP $API_CODE from the VM API)"; return 0; }
    ticket=$(jq -r '.ticket // empty' <<< "$API_BODY")
    [[ -n "$ticket" ]] || { echo "no ticket in response"; return 0; }
    node --input-type=module - "$ticket" <<'JS'
const ws = new WebSocket(process.argv[2], ['binary']); ws.binaryType = 'arraybuffer';
let step = 0, done = false;
const finish = (msg) => { if (done) return; done = true; console.log(msg); try { ws.close(); } catch {} setTimeout(() => process.exit(0), 100); };
ws.onmessage = (e) => {
  const b = Buffer.from(e.data); step++;
  if (step === 1) ws.send(Buffer.from('RFB 003.008\n'));
  else if (step === 2) ws.send(Buffer.from([1]));
  else if (step === 3) ws.send(Buffer.from([1]));
  else if (step === 4) { const name = b.subarray(24).toString('latin1').replace(/[^\x20-\x7e]/g, ''); finish(`console OK (server init ${b.length} bytes, VM name "${name}")`); }
};
ws.onclose = (e) => finish(`socket closed early (code ${e.code}) after ${step} frame(s)`);
ws.onerror = () => finish(`websocket error after ${step} frame(s)`);
setTimeout(() => finish(step >= 3 ? 'STALL: handshake finished but ESXi never sent the server init (try another VM or host)' : `STALL: only ${step} frame(s) received`), 10000);
JS
}

# ------------------------------------------------------------
# commands
# ------------------------------------------------------------
cmd_setup() {
    cmd_preflight || die "preflight failed; fix the FAIL lines above first"
    [[ $DRY_RUN -eq 1 ]] || state_init
    [[ ! -f "$STATE_FILE" ]] || check_state_target setup
    build_sandbox
    register_player
    register_topomojo
    [[ $FAILS -eq 0 ]] || { printf '\n%d step(s) failed.\n' "$FAILS"; return 1; }
    printf '\nTopoMojo profile values for the sandbox (%s/topomojo.conf):\n' "$ENV_NAME"
    printf '  Pod__PoolPath=%s\n  Pod__VmStore=[%s] %s\n  Pod__DiskStore=[%s] %s\n  Pod__IsoStore=[%s] %s\n  Core__Tenant=%s\n' \
        "$SDDC_POOL" "$DS_NAME" "$SDDC_TOPO_DIR" "$DS_NAME" "$SDDC_TOPO_DIR" "$DS_NAME" "$SDDC_TOPO_DIR" "$TOPO_TENANT"
    printf '  Core__ConsoleHost=%s\n' "$(conf_get "$PROFILE_DIR/player-vm-api.conf" RewriteHost__RewriteHostUrl)"
    printf 'Caster Designs must reference the pool %s by name in their HCL (data "vsphere_resource_pool").\n\n' "$(basename "$SDDC_POOL")"
    [[ $DRY_RUN -eq 1 ]] || cmd_status
}

cmd_status() {
    load_vcenter; get_token
    warn_state_dev
    local view; view=$(state_get '.viewId')
    [[ -n "$view" ]] || die "no state for $ENV_NAME; run setup first"
    printf 'View "%s": %s/views/%s\n' "$VIEW_NAME" "$VM_UI" "$view"
    local ws; ws=$(state_get '.topomojo.workspaceId // .topomojo.workspaceRef // empty')
    [[ -z "$ws" ]] || printf 'TopoMojo workspace "%s": %s (use this id as a mod_topomojo activity'"'"'s workspace)\n' "$TOPO_WORKSPACE_NAME" "$ws"
    local name reg
    while IFS='|' read -r name reg; do
        [[ -n "$name" ]] || continue
        if [[ -z "$reg" ]]; then printf '  %-24s no console (template or not registered)\n' "$name"; continue; fi
        printf '  %-24s %s\n' "$name" "$(handshake "$reg")"
        printf '  %-24s %s/vm/%s/console\n' "" "$CONSOLE_UI" "$reg"
    done < <(state_get '.vms[] | "\(.name)|\(.registered // "")"')
}

is_tty() { [[ -t 0 ]]; }   # a function, so the tests can stand in for a terminal

# List what clean will remove and ask for a typed yes. --dry-run never asks; --yes skips it; no terminal means no.
confirm_clean() {
    local vms files rows topo
    vms=$(state_get '.vms[] | select((.uuid // "") != "") | "  VM            \(.name) (UUID \(.uuid))"')
    files=$(state_get --arg d "$DS_NAME" '.files[]? | "  datastore     [\($d)] \(.)"')
    rows=$(state_get '.vms[] | select((.registered // "") != "") | "  Player row    \(.name) (\(.registered))"')
    topo=$(state_get --arg w "$TOPO_WORKSPACE_NAME" --arg t "$NAME_TOPO_TEMPLATE" \
        '(.topomojo.workspaceId // empty | "  TopoMojo      workspace \($w) (\(.)) and its gamespace VMs"), (.topomojo.templateId // empty | "  TopoMojo      template \($t) (\(.))")')
    [[ -n "$vms$files$rows$topo" ]] || return 0
    printf 'clean will remove these (a VM only if its UUID and disks still check out):\n'
    [[ -z "$vms" ]] || printf '%s\n' "$vms"
    [[ -z "$files" ]] || printf '%s\n' "$files"
    [[ -z "$rows" ]] || printf '%s\n' "$rows"
    [[ -z "$topo" ]] || printf '%s\n' "$topo"
    [[ $DRY_RUN -eq 1 || $ASSUME_YES -eq 1 ]] && return 0
    is_tty || die "clean needs a typed yes; there is no terminal, so pass --yes to run it from a script. Nothing was removed"
    local answer=""
    read -r -p "Type yes to remove them: " answer || true
    [[ "$answer" == yes ]] && return 0
    echo "Nothing was removed."
    return 1
}

cmd_clean() {
    [[ -f "$STATE_FILE" ]] || { echo "nothing to clean for $ENV_NAME"; return 0; }
    # a state jq can't read would look empty, and clean would then delete it with its objects still out there
    jq -e '(.vms | type) == "array" and (.files | type) == "array" and all(.vms[]; (.name | type) == "string")' "$STATE_FILE" >/dev/null 2>&1 \
        || die "${STATE_FILE#$REPO_ROOT/} is not a valid state file; fix or delete it by hand"
    load_vcenter; get_token
    check_state_target clean
    if [[ $DRY_RUN -eq 0 ]]; then
        [[ $HAVE_GOVC -eq 1 ]] || die "govc is not installed"
        vc_read about >/dev/null || die "could not log in to $VC_HOST; nothing was removed"
    fi
    confirm_clean || return 1
    clean_topomojo
    # Each object leaves the state once it is handled, so a rerun after a failure retries only what is left.
    # Rows are '|' separated: read would merge runs of spaces and shift an empty uuid into the next field.
    local name uuid reg now path
    while IFS='|' read -r name uuid reg; do
        [[ -n "$name" ]] || continue
        if [[ -n "$reg" ]]; then
            # removes only the VM API's own row; it does not call vCenter
            api_write DELETE "$VM_API/api/vms/$reg"
            if [[ "$API_CODE" =~ ^2 || "$API_CODE" == 404 ]]; then
                wrote "removed local row for $name"
                state_update --arg n "$name" '(.vms[] | select(.name == $n)) |= del(.registered)'
            else
                bad "could not remove local row for $name (HTTP $API_CODE)"; continue
            fi
        fi
        if [[ $DRY_RUN -eq 0 ]] && ! vm_exists "$name"; then
            ok "$name is already gone"
        elif now=$(vm_uuid "$name"); [[ $DRY_RUN -eq 0 && -z "$now" ]]; then
            bad "could not read the UUID of $name; not destroying it"; continue
        elif [[ $DRY_RUN -eq 0 && ( -z "$uuid" || "$now" != "$uuid" ) ]]; then
            # not the VM setup created (or setup never knew its UUID): leave it alone and forget it
            warn "not destroying $name: its UUID is '${now:-unknown}', but setup recorded '${uuid:-none}'. Dropped it from the state; delete it by hand if it is yours"
        else
            assert_disks_own "$name"
            [[ "$(vm_prop "$name" runtime.powerState)" == poweredOff ]] || vc_write "$name" vm.power -off -force "$SDDC_VM_FOLDER/$name" || true
            if vc_write "$name" vm.destroy "$SDDC_VM_FOLDER/$name"; then wrote "destroyed $name"; else bad "could not destroy $name"; continue; fi
        fi
        state_update --arg n "$name" '.vms |= map(select(.name != $n))'
    done < <(state_get '.vms[] | "\(.name)|\(.uuid // "")|\(.registered // "")"')
    while read -r path; do
        [[ -n "$path" ]] || continue
        assert_deletable "$path"
        if [[ $DRY_RUN -eq 0 ]] && ! ds_file_exists "$path"; then
            ok "$path is already gone"
        elif vc_write "$path" datastore.rm -ds "$DS_NAME" "$path"; then
            wrote "removed $path"
        else
            bad "could not remove $path"; continue
        fi
        state_update --arg p "$path" '.files |= map(select(. != $p))'
    done < <(state_get '.files[]?')
    echo "Left in place: the Player view '$VIEW_NAME', the sandbox folders, TopoMojo's copy of the ISO, and the image cache in $CACHE_DIR."
    if [[ $FAILS -gt 0 ]]; then printf '%d step(s) failed; what is left stays in %s, so clean can be rerun.\n' "$FAILS" "${STATE_FILE#$REPO_ROOT/}"; return 1; fi
    [[ $DRY_RUN -eq 1 ]] || rm -f "$STATE_FILE"
}

main() {
    parse_args "$@"
    need_tools
    case "$CMD" in
        profile) cmd_profile ;;
        preflight) cmd_preflight ;;
        setup) cmd_setup ;;
        status) cmd_status ;;
        clean) cmd_clean ;;
        reset) cmd_clean; cmd_setup ;;
    esac
}

# run only when executed, so the tests can source the functions
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
