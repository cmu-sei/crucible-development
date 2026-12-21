#!/bin/bash
# ============================================================
# Crucible Proxmox Environment Manager
# All-in-one script for Proxmox setup, management, and cleanup
# ============================================================
#
# Purpose: Create and manage test environment for Proxmox integration
#          with Player, Caster, Alloy, TopoMojo, and Moodle plugins
#
# Usage:
#   ./crucible-proxmox.sh <command> [options]
#
# Commands:
#   setup    - Full environment setup
#   reset    - Clean all resources and recreate
#   clean    - Remove all resources
#   status   - Show current state
#   fix      - Repair broken state
#
# Options:
#   -h, --proxmox-host HOST        Proxmox IP/hostname (required)
#   --keycloak-url URL             Keycloak URL (default: https://localhost:8443)
#   --keycloak-user USER           Keycloak username (default: admin)
#   --keycloak-password PASS       Keycloak password (default: admin)
#   --skip-infrastructure          Skip Proxmox setup
#   --skip-vms                     Skip VM template creation
#   --skip-topomojo                Skip TopoMojo workspaces
#   --skip-caster                  Skip Caster projects
#   --skip-player                  Skip Player views
#   --skip-alloy                   Skip Alloy events
#   --dry-run                      Show what would be done
#   --help                         Show this help message
#
# Examples:
#   ./crucible-proxmox.sh setup --proxmox-host 192.168.1.100
#   ./crucible-proxmox.sh reset -h 192.168.1.100 --skip-vms
#   ./crucible-proxmox.sh clean --proxmox-host 192.168.1.100 --dry-run
#   ./crucible-proxmox.sh status -h 192.168.1.100
#
# ============================================================

set -e

# ============================================================
# CONFIGURATION & CONSTANTS
# ============================================================

# Version
VERSION="1.0.0"

# ============================================================
# HARDCODED RESOURCE IDS
# ============================================================
# Note: TopoMojo API may ignore these and generate its own IDs
# but we'll try to pass them anyway

readonly WORKSPACE_BASIC_ID="a5a4504b-8aa6-465f-adf5-b043f3813cd5"
readonly WORKSPACE_VARIANTS_ID="af41d5dd-84b1-4672-8439-f03138c0f86e"
readonly WORKSPACE_PENALTY_ID="d1e2f3a4-b5c6-4d7e-8f90-a1b2c3d4e5f6"

# Stock Templates (only 2)
readonly TEMPLATE_TINYCORE_STOCK_ID="4ab31ef8-73c9-4dc3-be25-c9c7fb920951"
readonly TEMPLATE_ALPINE_STOCK_ID="491ffca2-67ae-46c1-acb8-dcda80dd70b8"
readonly TEMPLATE_PUPPY_STOCK_ID="5c72d3f9-84ba-4ef2-a9c3-f1e8a2b3d4c5"

# Linked Templates (in basic workspace, referencing stock templates)
readonly TEMPLATE_TINYCORE_LINKED_ID="1b40e03a-80ef-4653-a080-a0e8811c23a8"
readonly TEMPLATE_ALPINE_LINKED_ID="bebd2ca6-fa2b-4cc8-aa80-847677ee9e03"

# Workspace-Specific Template (in variants workspace, from Puppy VM 103)
readonly TEMPLATE_PUPPY_WORKSPACE_ID="75f5f11e-2b9d-4e26-9585-0fb16297ced6"

# Config file location
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DEFAULT_CONFIG_FILE="$REPO_ROOT/Crucible.AppHost/resources/proxmox/config"
LEGACY_CONFIG_FILE="$HOME/.crucible-proxmox"
CONFIG_FILE="${PROXMOX_CONFIG_FILE:-$DEFAULT_CONFIG_FILE}"

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Resource IDs (hardcoded for idempotency)
declare -A RESOURCE_IDS=(
    # Player Views
    [player_view_template]="8ab5b8c5-63f6-427b-b3f5-076ed2cfdfd2"
    [player_view_live]="3c7e9a2f-8b4d-4e1a-9f5c-2d8b6e3a7c1f"

    # Player Applications
    [vm_app_template]="18229b03-873e-4288-9c30-d4eace3bd042"
    [dashboard_app_template]="635f5bd3-624e-4ab9-ac20-fbbf20b0fd04"
    [vm_app_live]="4d8f0b3e-9c5e-4f2b-af6d-3e9c7f4b8d2a"
    [map_app_live]="5e9c1c4f-ad6f-5e3c-be7e-4fad8c5c9e3b"

    # Player VMs
    [puppy_vm]="6fac2d5e-be7c-6e4d-ce8f-5cbe9c6daf4c"
    [alpine_vm]="7cbe3e6c-cf8e-7e5e-de9c-6ccfac7ebc5d"
    [tinycore_vm]="8ccc4f7e-dc9e-8e6f-ee0c-7edccc8fcc6e"
    [desktop_vm]="8493f572-220f-45fe-a142-23f7dc3ca8d4"

    # Caster Projects
    [caster_project1]="3584598e-bebe-4ecb-9f5e-2c52a2971a68"
    [caster_project1_dir]="62bd916e-dceb-42cd-9f74-c5e219637c47"
    [caster_project1_main_tf]="f9b489fe-5bf6-4baa-8840-5e900e5b90d5"
    [caster_project1_variables_tf]="a43bc816-be98-410e-bd53-def3522f5bb5"
    [caster_project1_tfvars]="9a52310f-56e5-4ac5-b856-ceddbb653ff4"
    [caster_project1_routed_dir]="c30908cf-9d92-4085-8725-63a5f62f22d6"
    [caster_project1_routed_main_tf]="9aebc213-e9a0-4539-a74d-9f39064a2fcc"
    [caster_project1_routed_variables_tf]="724f8d35-cd4c-4117-a323-cd9b22c2573c"
    [caster_project1_routed_tfvars]="563adf72-c701-4fe7-ae6c-8eb20b77ea34"

    [caster_project2]="7fa5b814-d57b-494f-96e8-51c34471c2c1"
    [caster_project2_dir]="704808b2-b864-4997-b4c6-2d25220c5445"
    [caster_project2_main_tf]="c0574f10-73fc-474e-a64b-d358370967c8"
    [caster_project2_variables_tf]="21c1f0a6-61b4-463b-8391-a007dfe326f3"
    [caster_project2_tfvars]="20927122-097d-49f5-8696-552a0bdb413f"

    # Alloy Events
    [alloy_event_no_caster]="e8bd8940-023f-4d6e-8255-9538dc21ad4a"
    [alloy_event_with_caster]="7ecc1dca-beb9-4b4a-83d8-b5ee80248a86"
    [alloy_event_task_grading]="74257398-e6ed-46e3-881a-8d7edacfddb9"
)

# Keycloak client IDs
declare -A KEYCLOAK_CLIENTS=(
    [player]="player.vm.admin"
    [caster]="caster.ui"
    [alloy]="alloy.ui"
    [topomojo]="topomojo.ui"
    [steamfitter]="steamfitter.admin"
)

# Default service URLs (can be overridden by environment)
PLAYER_API_URL="${PLAYER_API_URL:-http://localhost:4300/api}"
VM_API_URL="${VM_API_URL:-http://localhost:4302/api}"
CASTER_API_URL="${CASTER_API_URL:-http://localhost:4309/api}"
ALLOY_API_URL="${ALLOY_API_URL:-http://localhost:4402/api}"
TOPOMOJO_API_URL="${TOPOMOJO_API_URL:-http://localhost:5000}"
STEAMFITTER_API_URL="${STEAMFITTER_API_URL:-http://localhost:4400/api}"

# Caster runs Terraform in Kubernetes; from that job, localhost is the job
# container, not the dev container running Aspire services.
TERRAFORM_CRUCIBLE_HOST="${TERRAFORM_CRUCIBLE_HOST:-host.docker.internal}"
TERRAFORM_KEYCLOAK_URL="${TERRAFORM_KEYCLOAK_URL:-https://${TERRAFORM_CRUCIBLE_HOST}:8443}"
TERRAFORM_PLAYER_API_URL="${TERRAFORM_PLAYER_API_URL:-http://${TERRAFORM_CRUCIBLE_HOST}:4300/api}"
TERRAFORM_VM_API_URL="${TERRAFORM_VM_API_URL:-http://${TERRAFORM_CRUCIBLE_HOST}:4302/api}"
TERRAFORM_CASTER_API_URL="${TERRAFORM_CASTER_API_URL:-http://${TERRAFORM_CRUCIBLE_HOST}:4309/api}"

# Proxmox defaults
PROXMOX_USER="${PROXMOX_USER:-root}"
SSH_KEY_PATH="${SSH_KEY_PATH:-$HOME/.ssh/crucible_proxmox}"
SSH_KEY_TYPE="${SSH_KEY_TYPE:-ed25519}"
TOKEN_NAME="${TOKEN_NAME:-CRUCIBLE}"
PROXMOX_NODE="${PROXMOX_NODE:-pve}"

# VM Template IDs on Proxmox
ALPINE_PROXMOX_ID="${ALPINE_PROXMOX_ID:-105}"
TINYCORE_PROXMOX_ID="${TINYCORE_PROXMOX_ID:-106}"
PUPPY_PROXMOX_ID="${PUPPY_PROXMOX_ID:-103}"
DESKTOP_PROXMOX_ID="${DESKTOP_PROXMOX_ID:-104}"
ROUTER_PROXMOX_ID="${ROUTER_PROXMOX_ID:-102}"

# Command-line arguments (set via parse_args or environment)
PROXMOX_HOST="${PROXMOX_HOST:-}"
PROXMOX_API_TOKEN="${PROXMOX_API_TOKEN:-}"
KEYCLOAK_HOST="${KEYCLOAK_HOST:-}"
KEYCLOAK_URL="${KEYCLOAK_URL:-https://localhost:8443}"
KEYCLOAK_USER="${KEYCLOAK_USER:-admin}"
KEYCLOAK_PASSWORD="${KEYCLOAK_PASSWORD:-admin}"
# Removed skip flags - setup always runs all phases
DRY_RUN=false
# Why phase 5 left out the Caster projects; later phases skip what points at them
CASTER_PROJECTS_SKIPPED_REASON=""

# ============================================================
# UTILITY FUNCTIONS
# ============================================================

# Output formatting
log_info() {
    echo -e "${BLUE}$1${NC}"
}

log_success() {
    echo -e "${GREEN}✓ $1${NC}"
}

log_warning() {
    echo -e "${YELLOW}⚠ $1${NC}"
}

log_error() {
    echo -e "${RED}✗ $1${NC}" >&2
}

log_step() {
    echo -e "${CYAN}$1${NC}"
}

print_header() {
    echo -e "${CYAN}"
    echo "╔════════════════════════════════════════════════════════════╗"
    echo "║  $1"
    echo "╚════════════════════════════════════════════════════════════╝"
    echo -e "${NC}"
}

print_section() {
    echo ""
    echo -e "${BLUE}════════════════════════════════════════════════${NC}"
    echo -e "${BLUE}$1${NC}"
    echo -e "${BLUE}════════════════════════════════════════════════${NC}"
    echo ""
}

# Load config file
load_config() {
    local candidates=("$CONFIG_FILE")

    # Keep existing developer environments working, but prefer the repo-local
    # ignored config path above.
    if [ -z "${PROXMOX_CONFIG_FILE:-}" ] && [ "$LEGACY_CONFIG_FILE" != "$CONFIG_FILE" ]; then
        candidates+=("$LEGACY_CONFIG_FILE")
    fi

    # A host given on the command line (-h) or in the environment outranks the saved one. The
    # config is sourced and contains `export PROXMOX_HOST`, so without this the saved value
    # silently replaces an explicit -h - and because mode_cleanall/mode_clean_vms call this
    # unconditionally, that means destroying VMs on whichever host was saved last.
    local requested_host="$PROXMOX_HOST"

    local config
    for config in "${candidates[@]}"; do
        if [ -f "$config" ]; then
            set +e  # Don't exit on errors during source
            source "$config" 2>/dev/null
            set -e
            if [ -n "$PROXMOX_HOST" ] || [ -n "$PROXMOX_API_TOKEN" ]; then
                CONFIG_FILE="$config"
                restore_requested_host "$requested_host"
                log_info "Loaded config from $CONFIG_FILE"
                return 0
            fi
        fi
    done

    restore_requested_host "$requested_host"
    return 1
}

# Put an explicitly requested host back after sourcing a config, and drop a token that was
# issued against a different host - it is a root@pam token on that host, so it cannot
# authenticate here and leaving it in place produces 401s instead of minting a new one.
restore_requested_host() {
    local requested_host="$1"

    [ -n "$requested_host" ] || return 0

    if [ -n "$PROXMOX_HOST" ] && [ "$PROXMOX_HOST" != "$requested_host" ]; then
        log_warning "Saved config targets $PROXMOX_HOST; using requested host $requested_host"
        if [ -n "${PROXMOX_API_TOKEN:-}" ]; then
            log_warning "Discarding the saved API token - it belongs to $PROXMOX_HOST"
            PROXMOX_API_TOKEN=""
        fi
    fi

    PROXMOX_HOST="$requested_host"
}

# Verify that this setup targets a Proxmox VE 9 host and that the local APT cache
# includes a repository package index for pve-manager. The latter catches a common
# fresh-install problem: an enterprise source is configured without credentials, so
# the installed PVE version is the only candidate and an upgrade cannot proceed.
# Hosts without an active subscription are switched to the pve-no-subscription
# repository; hosts with one are left alone so a broken enterprise setup is reported.
check_proxmox_prerequisites() {
    log_step "Checking Proxmox VE version and package repository..."

    local output
    if ! output=$(ssh -i "$SSH_KEY_PATH" -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=no \
        "$PROXMOX_USER@$PROXMOX_HOST" bash 2>&1 <<'CHECKEOF'
set -euo pipefail

pve_version="$(pveversion | sed -n 's#^pve-manager/\([^/]*\)/.*#\1#p')"
if [ -z "$pve_version" ]; then
    echo "Could not determine the installed Proxmox VE version." >&2
    exit 1
fi

pve_major="${pve_version%%.*}"
if [ "$pve_major" -lt 9 ]; then
    echo "Proxmox VE $pve_version is unsupported; this setup requires Proxmox VE 9 or later." >&2
    exit 1
fi

has_pve_candidate() {
    # Capture first: under pipefail, grep -q exiting early SIGPIPEs apt-cache
    local policy
    policy="$(apt-cache policy pve-manager)"
    grep -Eq '^[[:space:]]*[0-9]+[[:space:]]+https?://' <<<"$policy"
}

if ! has_pve_candidate; then
    if pvesubscription get 2>/dev/null | grep -Eqi '^status:[[:space:]]*active'; then
        echo "No package repository candidate for pve-manager is available in the local APT cache." >&2
        echo "This host has an active subscription; check its enterprise repository access, then run apt update." >&2
        exit 1
    fi

    echo "No Proxmox subscription found; switching to the pve-no-subscription repository."
    for sources in /etc/apt/sources.list.d/pve-enterprise.sources /etc/apt/sources.list.d/ceph.sources; do
        [ -f "$sources" ] || continue
        # Mark every stanza disabled; reversible by deleting the Enabled lines
        sed -i '/^Enabled:/d; /^Types:/a Enabled: no' "$sources"
        echo "  Disabled $sources"
    done

    codename="$(. /etc/os-release && echo "$VERSION_CODENAME")"
    if ! grep -rqs 'pve-no-subscription' /etc/apt/sources.list /etc/apt/sources.list.d/; then
        cat > /etc/apt/sources.list.d/proxmox.sources <<SOURCES
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: $codename
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
SOURCES
        echo "  Added /etc/apt/sources.list.d/proxmox.sources ($codename pve-no-subscription)"
    fi

    apt-get update -q >/dev/null || true
    if ! has_pve_candidate; then
        echo "pve-manager is still unavailable after enabling pve-no-subscription." >&2
        echo "Check that the Proxmox host can reach download.proxmox.com, then run apt update." >&2
        exit 1
    fi
fi

printf 'Proxmox VE %s is ready for Crucible provisioning.\n' "$pve_version"
CHECKEOF
    ); then
        log_error "Proxmox preflight failed."
        echo "$output" >&2
        return 1
    fi

    log_success "$output"
}

# Save config file
save_config() {
    # Load existing token if current one is empty (preserves token when skipping infrastructure setup)
    if [ -z "$PROXMOX_API_TOKEN" ]; then
        load_config >/dev/null || true
        if [ -n "$PROXMOX_API_TOKEN" ]; then
            log_info "Preserved existing API token from config"
        fi
    fi

    mkdir -p "$(dirname "$CONFIG_FILE")"

    {
        echo "# Crucible Proxmox Configuration"
        echo "# Auto-generated by crucible-proxmox.sh on $(date -Iseconds)"
        printf "export PROXMOX_HOST=%q\n" "$PROXMOX_HOST"
        printf "export PROXMOX_API_TOKEN=%q\n" "$PROXMOX_API_TOKEN"
        if [ -n "$KEYCLOAK_HOST" ]; then
            printf "export KEYCLOAK_HOST=%q\n" "$KEYCLOAK_HOST"
        fi
        printf "LAST_SETUP_DATE=%q\n" "$(date -Iseconds)"
        printf "SETUP_COMPLETE=%q\n" "true"
    } > "$CONFIG_FILE"

    chmod 600 "$CONFIG_FILE"
    log_success "Config saved to $CONFIG_FILE"
}

# Authentication - Get Keycloak token
get_keycloak_token() {
    local client_id="$1"

    local token_response=$(curl -k -s -X POST "$KEYCLOAK_URL/realms/crucible/protocol/openid-connect/token" \
        -H "Content-Type: application/x-www-form-urlencoded" \
        -d "client_id=$client_id" \
        -d "grant_type=password" \
        -d "username=$KEYCLOAK_USER" \
        -d "password=$KEYCLOAK_PASSWORD" 2>/dev/null)

    local access_token=$(echo "$token_response" | jq -r '.access_token' 2>/dev/null)

    if [ -z "$access_token" ] || [ "$access_token" = "null" ]; then
        log_error "Failed to get Keycloak token for client: $client_id"
        return 1
    fi

    echo "$access_token"
}

# Resource operations - Check if resource exists by name
resource_exists() {
    local service="$1"
    local resource_name="$2"

    case "$service" in
        player-view)
            local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[player]}")
            local response=$(curl -k -s -X GET "$PLAYER_API_URL/views" \
                -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
            echo "$response" | jq -r ".[] | select(.name == \"$resource_name\") | .id" | head -1
            ;;
        caster-project)
            local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[caster]}")
            local response=$(curl -k -s -X GET "$CASTER_API_URL/projects" \
                -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
            echo "$response" | jq -r ".[] | select(.name == \"$resource_name\") | .id" | head -1
            ;;
        alloy-event)
            local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[alloy]}")
            local response=$(curl -k -s -X GET "$ALLOY_API_URL/eventtemplates" \
                -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
            echo "$response" | jq -r ".[] | select(.name == \"$resource_name\") | .id" | head -1
            ;;
        topomojo-workspace)
            local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[topomojo]}")
            local response=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/workspaces" \
                -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
            echo "$response" | jq -r ".[] | select(.name == \"$resource_name\") | .id" | head -1
            ;;
        *)
            log_error "Unknown service: $service"
            return 1
            ;;
    esac
}

# Service health checks
check_service_health() {
    local service_name="$1"
    local api_url="$2"

    # Just check if service responds (any HTTP response)
    if curl -s -m 5 "$api_url" > /dev/null 2>&1; then
        return 0
    else
        return 1
    fi
}

wait_for_aspire_services() {
    local max_wait=120
    local waited=0

    print_section "Waiting for Aspire Services"

    log_step "Checking service health..."

    while [ $waited -lt $max_wait ]; do
        if check_service_health "Player" "$PLAYER_API_URL" && \
           check_service_health "Caster" "$CASTER_API_URL" && \
           check_service_health "Alloy" "$ALLOY_API_URL"; then
            log_success "All services are ready"
            return 0
        fi
        echo -n "."
        sleep 2
        waited=$((waited + 2))
    done

    log_error "Timeout waiting for services after ${max_wait}s"
    return 1
}

# ============================================================
# PROXMOX INFRASTRUCTURE FUNCTIONS
# ============================================================

setup_proxmox_ssh() {
    log_step "Setting up SSH key authentication..."

    # Create .ssh directory
    mkdir -p "$(dirname "$SSH_KEY_PATH")"
    chmod 700 "$(dirname "$SSH_KEY_PATH")"

    # Generate SSH key if needed
    if [ -f "$SSH_KEY_PATH" ]; then
        log_success "SSH key already exists: $SSH_KEY_PATH"
    else
        log_info "Generating SSH key..."
        ssh-keygen -t "$SSH_KEY_TYPE" -f "$SSH_KEY_PATH" -N "" -C "crucible-dev@proxmox"
        log_success "SSH key generated: $SSH_KEY_PATH"
    fi

    # Check if passwordless SSH works
    if ssh -i "$SSH_KEY_PATH" -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" exit 2>/dev/null; then
        log_success "Passwordless SSH already configured"

        # Configure SSH config for easy access from any terminal
        configure_ssh_config

        return 0
    fi

    # Install SSH key
    log_info "Installing SSH key to Proxmox host..."
    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would install SSH key"
        return 0
    fi

    if command -v ssh-copy-id &> /dev/null; then
        ssh-copy-id -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST"
        log_success "SSH key installed"

        # Configure SSH config for easy access from any terminal
        configure_ssh_config
    else
        log_error "ssh-copy-id not found. Please install SSH key manually:"
        echo "  cat ${SSH_KEY_PATH}.pub | ssh $PROXMOX_USER@$PROXMOX_HOST 'mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys'"
        return 1
    fi
}

configure_ssh_config() {
    log_step "Configuring SSH config for easy Proxmox access..."

    local ssh_config="$HOME/.ssh/config"

    # Create .ssh/config if it doesn't exist
    if [ ! -f "$ssh_config" ]; then
        touch "$ssh_config"
        chmod 600 "$ssh_config"
    fi

    # Check if Proxmox entry already exists
    if grep -q "Host.*$PROXMOX_HOST\|Host proxmox" "$ssh_config" 2>/dev/null; then
        log_success "SSH config already has Proxmox entry"
        return 0
    fi

    # Add Proxmox entry to SSH config
    cat >> "$ssh_config" << EOF

# Proxmox server (added by crucible-proxmox.sh)
Host $PROXMOX_HOST proxmox
   HostName $PROXMOX_HOST
   User root
   IdentityFile $SSH_KEY_PATH
   StrictHostKeyChecking no
EOF

    log_success "SSH config updated - you can now use: ssh proxmox"
}

# Give Proxmox the same custom CAs the dev container trusts. Behind a TLS-inspecting
# proxy (e.g. Zscaler) HTTPS downloads such as the Puppy ISO otherwise fail certificate
# verification, while plain-HTTP and uninspected hosts work, so it looks host-specific.
setup_proxmox_ca_trust() {
    local ca_dir="/usr/local/share/ca-certificates/custom"
    local remote_dir="/usr/local/share/ca-certificates/crucible"

    log_step "Installing custom CA certificates on Proxmox..."

    if ! compgen -G "$ca_dir/*.crt" >/dev/null; then
        log_info "No custom CA certificates in $ca_dir; skipping"
        return 0
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would copy $ca_dir/*.crt to $remote_dir and run update-ca-certificates"
        return 0
    fi

    if ! ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" "mkdir -p $remote_dir" ||
       ! scp -q -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$ca_dir"/*.crt "$PROXMOX_USER@$PROXMOX_HOST:$remote_dir/" ||
       ! ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" "update-ca-certificates >/dev/null"; then
        log_error "Failed to install custom CA certificates on Proxmox"
        return 1
    fi

    log_success "Custom CA certificates trusted on Proxmox"
}

# Generate the self-signed TLS cert the reverse proxy serves.
#
# Deliberately NOT /etc/pve/local/pve-ssl.pem, for two reasons:
#   1. Its SANs do not include the vmbr0 address. With Pod__TicketUrlHandler=none
#      TopoMojo hands the browser the Proxmox console URL unchanged, so the
#      browser opens wss://<vmbr0 ip>/api2/json/.../vncwebsocket directly. A
#      hostname mismatch there gives no interstitial to click -- the console just
#      reports "disconnected" with nothing in the UI to act on.
#   2. pvecm updatecerts regenerates pve-ssl.pem, so any SAN added to it is lost
#      on the next cluster cert refresh.
# Still self-signed, so the browser needs it trusted once; the point is that it is
# now trustable (import crucible-console.pem into the client's root store) instead
# of failing hostname verification no matter what the user accepts.
setup_proxmox_console_cert() {
    log_step "Setting up console TLS certificate..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would generate /etc/nginx/crucible-console.pem"
        return 0
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" "bash -s" << 'ENDSSH'
set -e

CONSOLE_CERT=/etc/nginx/crucible-console.pem
CONSOLE_KEY=/etc/nginx/crucible-console.key
HOSTNAME=$(hostname)

# Every global IPv4 on the host, so whichever address ends up in a console ticket
# URL is covered without having to know which interface it came from.
SANS="DNS:$HOSTNAME,DNS:$HOSTNAME.mshome.net,DNS:localhost,IP:127.0.0.1"
for ip in $(ip -4 -o addr show scope global | awk '{split($4, a, "/"); print a[1]}' | sort -u); do
    SANS="$SANS,IP:$ip"
done

# Regenerate when the cert is missing, expiring within 30 days, or no longer
# covers every current address -- the Hyper-V vEthernet address changes on each
# Windows reboot, so the SAN set is not stable across runs.
regenerate=1
if [ -f "$CONSOLE_CERT" ] && openssl x509 -in "$CONSOLE_CERT" -noout -checkend 2592000 >/dev/null 2>&1; then
    have=$(openssl x509 -in "$CONSOLE_CERT" -noout -ext subjectAltName 2>/dev/null || true)
    regenerate=0
    for want in $(echo "$SANS" | tr ',' ' '); do
        case "$want" in
            IP:*) probe="IP Address:${want#IP:}" ;;
            *)    probe="DNS:${want#DNS:}" ;;
        esac
        echo "$have" | grep -qF "$probe" || regenerate=1
    done
fi

if [ "$regenerate" = "0" ]; then
    echo "✓ console certificate already covers $SANS"
else
    echo "Generating console certificate for $SANS"
    mkdir -p /etc/nginx
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -keyout "$CONSOLE_KEY" -out "$CONSOLE_CERT" \
        -subj "/CN=$HOSTNAME.mshome.net" \
        -addext "subjectAltName=$SANS" 2>/dev/null
    chmod 600 "$CONSOLE_KEY"
    chmod 644 "$CONSOLE_CERT"
    # Only reload if nginx is already serving; on a first run the vhost does not
    # exist yet and setup_proxmox_nginx restarts it anyway.
    if systemctl is-active --quiet nginx; then
        nginx -t && systemctl reload nginx
    fi
    echo "✓ console certificate generated"
fi
ENDSSH

    log_success "Console TLS certificate in place"
    log_info "Trust it on the client to avoid per-browser exceptions:"
    log_info "  scp $PROXMOX_USER@$PROXMOX_HOST:/etc/nginx/crucible-console.pem ."
}

setup_proxmox_nginx() {
    log_step "Setting up nginx reverse proxy..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would setup nginx"
        return 0
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" "bash -s" << 'ENDSSH'
set -e

# Install nginx
if ! command -v nginx &> /dev/null; then
    echo "Installing nginx..."
    apt-get update -qq
    apt-get install -y nginx
else
    echo "✓ nginx already installed"
fi

systemctl enable nginx

# Get hostname
HOSTNAME=$(hostname)

# Create nginx config
cat > /etc/nginx/sites-available/proxmox-reverse-proxy << 'EOF'
upstream proxmox {
    server "$HOSTNAME";
}

server {
    listen 80 default_server;
    rewrite ^(.*) https://$host$1 permanent;
}

server {
    listen 443 ssl;
    server_name _;
    ssl_certificate /etc/nginx/crucible-console.pem;
    ssl_certificate_key /etc/nginx/crucible-console.key;
    proxy_redirect off;

    location ~ /api2/json/nodes/.+/qemu/.+/vncwebsocket.* {
        proxy_set_header Authorization "PVEAPIToken=__PROXMOX_TOKEN__";
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_pass https://localhost:8006;
        proxy_buffering off;
        client_max_body_size 0;
        proxy_connect_timeout 3600s;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        send_timeout 3600s;
    }

    location / {
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_pass https://localhost:8006;
        proxy_buffering off;
        client_max_body_size 0;
        proxy_connect_timeout 3600s;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        send_timeout 3600s;
    }
}
EOF

sed -i "s/\$HOSTNAME/$HOSTNAME/g" /etc/nginx/sites-available/proxmox-reverse-proxy

rm -f /etc/nginx/sites-enabled/default
rm -f /etc/nginx/sites-enabled/proxmox-console
ln -sf /etc/nginx/sites-available/proxmox-reverse-proxy /etc/nginx/sites-enabled/proxmox-reverse-proxy

# Create systemd override
mkdir -p /etc/systemd/system/nginx.service.d
cat > /etc/systemd/system/nginx.service.d/pve-cluster.conf << 'OVERRIDE'
[Unit]
Requires=pve-cluster.service
After=pve-cluster.service
OVERRIDE

systemctl daemon-reload
nginx -t
systemctl restart nginx

echo "✓ nginx configured"
ENDSSH

    log_success "nginx reverse proxy installed"
}

# Inject the current API token into the nginx reverse-proxy vhost.
# The vhost ships with a __PROXMOX_TOKEN__ placeholder that nginx uses to
# authenticate the VNC websocket (noVNC cannot send the token itself). This
# MUST run on every setup, not only when a new token is created -- otherwise
# a reused/existing token leaves the placeholder unsubstituted and all VM
# consoles return 401 on the websocket (while REST calls still work).
update_nginx_token() {
    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would substitute API token into nginx vhost"
        return 0
    fi

    if [ -z "$PROXMOX_API_TOKEN" ]; then
        log_error "No API token available to inject into nginx"
        return 1
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << NGINXEOF
set -e
VHOST=/etc/nginx/sites-available/proxmox-reverse-proxy
if [ ! -f "\$VHOST" ]; then
    echo "nginx vhost not found at \$VHOST"
    exit 1
fi
# Replace either the unsubstituted placeholder OR a previously-substituted
# token line, so this is safe to run repeatedly and after token rotation.
sed -i -E "s|PVEAPIToken=[^\"]*|PVEAPIToken=$PROXMOX_API_TOKEN|g" "\$VHOST"
nginx -t
systemctl reload nginx
echo "✓ nginx token updated"
NGINXEOF

    if [ $? -eq 0 ]; then
        log_success "nginx updated with API token"
    else
        log_error "Failed to update nginx with API token"
        return 1
    fi
}

setup_proxmox_token() {
    log_step "Creating Proxmox API token..."

    # Check if token already exists in config
    if [ -n "$PROXMOX_API_TOKEN" ]; then
        log_success "Using existing API token from config"
        update_nginx_token
        return 0
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create API token"
        PROXMOX_API_TOKEN="root@pam!CRUCIBLE=dry-run-token"
        return 0
    fi

    # Check if token already exists - don't regenerate if it does
    local token_exists=$(ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" \
        "pveum user token list root@pam | grep -q '$TOKEN_NAME' && echo 'yes' || echo 'no'")

    if [ "$token_exists" = "yes" ]; then
        log_info "API token already exists, keeping existing token"

        # Load token from config if not in environment
        if [ -z "$PROXMOX_API_TOKEN" ]; then
            load_config >/dev/null || true
        fi

        if [ -n "$PROXMOX_API_TOKEN" ]; then
            log_success "Using token from config file"
            update_nginx_token
            return 0
        else
            log_error "Token exists on Proxmox but secret not in config file"
            log_error "Proxmox only shows token secret once during creation"
            log_error ""
            log_error "To fix: Delete the existing token and re-run setup:"
            log_error "  ssh root@$PROXMOX_HOST 'pveum user token remove root@pam $TOKEN_NAME'"
            log_error "  ./scripts/setup-crucible-proxmox.sh setup"
            return 1
        fi
    fi

    local token_output=$(ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << TOKENEOF
set -e

echo "Creating API token..."
pveum user token add root@pam $TOKEN_NAME --privsep 0
TOKENEOF
)

    local token_value=$(echo "$token_output" | grep -E "│\s+value\s+│" | awk -F'│' '{print $3}' | grep -oE '[0-9a-f-]{36}' | head -1)

    if [ -z "$token_value" ]; then
        log_error "Failed to extract token value"
        return 1
    fi

    PROXMOX_API_TOKEN="root@pam!${TOKEN_NAME}=${token_value}"
    log_success "API token created"

    # Inject the freshly-created token into the nginx vhost
    update_nginx_token
}

setup_proxmox_nfs() {
    log_step "Setting up NFS export for ISO storage..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would setup NFS"
        return 0
    fi

    local proxmox_network="${PROXMOX_HOST%.*.*}.0.0/16"

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << NFSEOF
set -e

# Install NFS server
if ! dpkg -l | grep -q nfs-kernel-server; then
    echo "Installing NFS server..."
    apt-get update -qq
    apt-get install -y nfs-kernel-server
else
    echo "✓ NFS server already installed"
fi

# Backup existing exports
if [ -f /etc/exports ] && [ ! -f /etc/exports.backup ]; then
    cp /etc/exports /etc/exports.backup
fi

# Add ISO export
if ! grep -q "/var/lib/vz/template/iso" /etc/exports 2>/dev/null; then
    echo "/var/lib/vz/template/iso $proxmox_network(rw,sync,no_subtree_check,no_root_squash,insecure)" >> /etc/exports
    echo "✓ Added NFS export"
else
    echo "✓ NFS export already exists"
fi

chmod 777 /var/lib/vz/template/iso
exportfs -ra
systemctl enable nfs-kernel-server
systemctl restart nfs-kernel-server

echo "✓ NFS server configured"
NFSEOF

    log_success "NFS export configured"
}

setup_proxmox_oidc() {
    log_step "Configuring Proxmox OIDC authentication realm..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would configure OIDC realm"
        return 0
    fi

    # Detect Keycloak host IP (Windows Hyper-V switch IP that Proxmox can reach)
    # User can override with KEYCLOAK_HOST environment variable
    KEYCLOAK_HOST="${KEYCLOAK_HOST:-}"

    if [ -z "$KEYCLOAK_HOST" ]; then
        # For Proxmox OIDC, we need the Windows host IP (Hyper-V switch) not Docker IP.
        # On the Default Switch that is the Proxmox host's default gateway; Windows
        # picks the switch subnet at random, so ask Proxmox rather than guessing.
        KEYCLOAK_HOST=$(ssh -i "$SSH_KEY_PATH" -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=no \
            "$PROXMOX_USER@$PROXMOX_HOST" "ip -4 route show default | awk '{print \$3; exit}'" 2>/dev/null)

        if [ -z "$KEYCLOAK_HOST" ]; then
            log_warning "Could not read the Proxmox default gateway; set KEYCLOAK_HOST and re-run setup"
            return 1
        fi

        log_info "Auto-detected KEYCLOAK_HOST: $KEYCLOAK_HOST (Proxmox default gateway)"
        log_info "If this is incorrect, set KEYCLOAK_HOST environment variable before running setup"
    fi

    log_info "Using Keycloak host: $KEYCLOAK_HOST"

    # Use HTTP (8080) instead of HTTPS (8443) to avoid SSL certificate issues
    local KEYCLOAK_ISSUER="http://${KEYCLOAK_HOST}:8080/realms/crucible"
    local OIDC_CLIENT_ID="proxmox-web"
    local OIDC_CLIENT_SECRET="proxmox-oidc-secret-change-me"
    local OIDC_REALM_NAME="keycloak-crucible"

    # First, verify Keycloak is accessible from Proxmox
    log_info "Verifying Keycloak accessibility from Proxmox..."

    if ! ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" \
        "curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 ${KEYCLOAK_ISSUER}/.well-known/openid-configuration | grep -q '200'"; then
        log_warning "Keycloak not accessible at $KEYCLOAK_ISSUER"
        log_warning "Please ensure:"
        log_warning "  1. Keycloak is running (aspire run)"
        log_warning "  2. Port forwarding is configured on Windows host:"
        log_warning "     netsh interface portproxy add v4tov4 listenaddress=$KEYCLOAK_HOST listenport=8080 connectaddress=127.0.0.1 connectport=8080"
        log_warning "Skipping OIDC configuration"
        return 0
    fi

    log_success "Keycloak is accessible from Proxmox"

    # Ensure Proxmox can resolve "keycloak" hostname (if using hostname in issuer)
    log_step "Configuring Proxmox hosts file for Keycloak..."
    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash <<HOSTSEOF
set -e
# Add keycloak to /etc/hosts if using hostname
if ! grep -q "keycloak" /etc/hosts; then
    echo "$KEYCLOAK_HOST keycloak" >> /etc/hosts
    echo "✓ Added keycloak to /etc/hosts"
else
    # Update existing entry
    sed -i '/keycloak/d' /etc/hosts
    echo "$KEYCLOAK_HOST keycloak" >> /etc/hosts
    echo "✓ Updated keycloak in /etc/hosts"
fi
HOSTSEOF

    # Configure OIDC realm on Proxmox
    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash <<OIDCEOF
set -e

REALM_NAME="$OIDC_REALM_NAME"
ISSUER_URL="$KEYCLOAK_ISSUER"
CLIENT_ID="$OIDC_CLIENT_ID"
CLIENT_SECRET="$OIDC_CLIENT_SECRET"

echo "════════════════════════════════════════════════"
echo "Proxmox OIDC Configuration"
echo "════════════════════════════════════════════════"
echo "Realm Name: \$REALM_NAME"
echo "Issuer URL: \$ISSUER_URL"
echo "Client ID: \$CLIENT_ID"
echo ""

# Check if realm already exists
if pveum realm list | grep -q "^\${REALM_NAME}"; then
    echo "⚠ OIDC realm '\${REALM_NAME}' already exists"
    echo "  Removing existing realm..."
    pveum realm delete "\${REALM_NAME}" || true
fi

echo "✓ Creating OIDC realm: \${REALM_NAME}"

# Add OpenID realm
pveum realm add "\${REALM_NAME}" \\
    --type openid \\
    --issuer-url "\${ISSUER_URL}" \\
    --client-id "\${CLIENT_ID}" \\
    --client-key "\${CLIENT_SECRET}" \\
    --username-claim "preferred_username" \\
    --scopes "openid email profile" \\
    --prompt "login" \\
    --autocreate 1 \\
    --default 1

echo "✓ OIDC realm created successfully"
echo ""

# Create Proxmox groups for role mapping
echo "Creating Proxmox groups for Keycloak role mapping..."
echo ""

# Administrators group (full access)
if ! pveum group list | grep -q "^crucible-admins"; then
    pveum group add crucible-admins -comment "Crucible Administrators via Keycloak"
    echo "✓ Created group: crucible-admins"
else
    echo "  Group already exists: crucible-admins"
fi
pveum acl modify / -group crucible-admins -role Administrator

# Content Developers group (VM operator access)
if ! pveum group list | grep -q "^crucible-developers"; then
    pveum group add crucible-developers -comment "Crucible Content Developers via Keycloak"
    echo "✓ Created group: crucible-developers"
else
    echo "  Group already exists: crucible-developers"
fi
pveum acl modify / -group crucible-developers -role PVEVMAdmin

# Test/Observer group (read-only)
if ! pveum group list | grep -q "^crucible-observers"; then
    pveum group add crucible-observers -comment "Crucible Test/Observer users via Keycloak"
    echo "✓ Created group: crucible-observers"
else
    echo "  Group already exists: crucible-observers"
fi
pveum acl modify / -group crucible-observers -role PVEAuditor

echo ""
echo "✓ Proxmox groups created and ACLs configured"
echo ""

# Create group sync script
cat > /usr/local/bin/oidc-group-sync.sh << 'SYNCEOF'
#!/bin/bash
# Sync Keycloak groups to Proxmox groups
# Usage: oidc-group-sync.sh <username@keycloak-crucible> [group1,group2,...]

USER="\$1"
KEYCLOAK_GROUPS="\$2"

if [ -z "\$USER" ]; then
    echo "Usage: \$0 <username@keycloak-crucible> [Administrators,Content Developer,Test]"
    echo ""
    echo "Example:"
    echo "  \$0 admin@keycloak-crucible Administrators"
    echo "  \$0 developer@keycloak-crucible 'Content Developer'"
    echo "  \$0 observer@keycloak-crucible Test"
    exit 1
fi

# Extract username without realm
USERNAME=\${USER%@*}

echo "Syncing groups for user: \$USER"
echo ""

# Remove user from all crucible groups first
for group in crucible-admins crucible-developers crucible-observers; do
    if pveum user list | grep -q "^\$USER"; then
        # Check if user is in group
        if pveum user list | grep "^\$USER" | grep -q "\$group"; then
            echo "  Removing from: \$group"
            pveum user modify "\$USER" -delete 1 -group "\$group" 2>/dev/null || true
        fi
    fi
done

# Assign groups based on Keycloak membership
if [ -z "\$KEYCLOAK_GROUPS" ]; then
    echo ""
    echo "No groups specified. User will have default permissions."
    echo ""
    echo "To assign groups, specify them as second argument:"
    echo "  \$0 \$USER 'Administrators'"
    echo "  \$0 \$USER 'Content Developer'"
    echo "  \$0 \$USER 'Test'"
else
    if echo "\$KEYCLOAK_GROUPS" | grep -qi "Administrator"; then
        echo "✓ Adding to: crucible-admins (Administrator role)"
        pveum user modify "\$USER" -group crucible-admins
    fi

    if echo "\$KEYCLOAK_GROUPS" | grep -qi "Content Developer"; then
        echo "✓ Adding to: crucible-developers (PVEVMAdmin role)"
        pveum user modify "\$USER" -group crucible-developers
    fi

    if echo "\$KEYCLOAK_GROUPS" | grep -qi "Test"; then
        echo "✓ Adding to: crucible-observers (PVEAuditor role)"
        pveum user modify "\$USER" -group crucible-observers
    fi
fi

echo ""
echo "Group sync completed for \$USER"
echo ""
echo "Current group memberships:"
pveum user list | grep "^\$USER"
SYNCEOF

chmod +x /usr/local/bin/oidc-group-sync.sh

echo "✓ Group sync script installed: /usr/local/bin/oidc-group-sync.sh"
echo ""

# Display configuration summary
echo "════════════════════════════════════════════════"
echo "OIDC Configuration Complete"
echo "════════════════════════════════════════════════"
echo ""
echo "Configured Realms:"
pveum realm list
echo ""
echo "Proxmox Groups:"
pveum group list | grep crucible
echo ""
echo "ACL Permissions:"
pveum acl list | grep crucible
echo ""
echo "To test OIDC login:"
echo "  1. Navigate to: https://\$(hostname -I | awk '{print \$1}'):8006"
echo "  2. Select 'Keycloak Crucible Realm' from dropdown"
echo "  3. Login with Keycloak credentials (admin/admin)"
echo "  4. After first login, run group sync:"
echo "     /usr/local/bin/oidc-group-sync.sh <username@keycloak-crucible> <groups>"
echo ""
echo "Example group sync commands:"
echo "  /usr/local/bin/oidc-group-sync.sh admin@keycloak-crucible Administrators"
echo "  /usr/local/bin/oidc-group-sync.sh developer@keycloak-crucible 'Content Developer'"
echo "  /usr/local/bin/oidc-group-sync.sh observer@keycloak-crucible Test"
echo ""
echo "════════════════════════════════════════════════"

OIDCEOF

    # Verify configuration
    log_step "Verifying Proxmox OIDC configuration..."

    local verify_output=$(ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash <<VERIFYEOF
# Check realm exists
if pveum realm list | grep -q "$OIDC_REALM_NAME"; then
    echo "✓ OIDC realm exists: $OIDC_REALM_NAME"
else
    echo "✗ OIDC realm NOT found: $OIDC_REALM_NAME"
    exit 1
fi

# Check groups exist
for group in crucible-admins crucible-developers crucible-observers; do
    if pveum group list | grep -q "\$group"; then
        echo "✓ Group exists: \$group"
    else
        echo "✗ Group NOT found: \$group"
        exit 1
    fi
done

# Check keycloak hostname resolves
if grep -q "keycloak" /etc/hosts; then
    echo "✓ Keycloak in /etc/hosts: \$(grep keycloak /etc/hosts)"
else
    echo "✗ Keycloak NOT in /etc/hosts"
    exit 1
fi

# Test Keycloak accessibility
if curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 http://keycloak:8080/realms/crucible/.well-known/openid-configuration | grep -q '200'; then
    echo "✓ Keycloak accessible from Proxmox"
else
    echo "✗ Keycloak NOT accessible from Proxmox"
    exit 1
fi

echo "✓ All OIDC configuration verified"
VERIFYEOF
)

    if [ $? -eq 0 ]; then
        log_success "Proxmox OIDC configuration verified"
        echo "$verify_output" | while read line; do
            log_info "  $line"
        done
    else
        log_error "Proxmox OIDC configuration verification FAILED"
        echo "$verify_output"
        return 1
    fi

    log_info "OIDC realm: $OIDC_REALM_NAME"
    log_info "Issuer URL: $KEYCLOAK_ISSUER"
}

configure_proxmox_api_profile() {
    log_step "Preparing local Proxmox API profile..."
    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would initialize and select the local Proxmox API profile"
        return 0
    fi

    PROXMOX_HOST="$PROXMOX_HOST" PROXMOX_API_TOKEN="$PROXMOX_API_TOKEN" \
        bash "$REPO_ROOT/scripts/api-config.sh" setup-proxmox
}

# ============================================================
# VM TEMPLATE FUNCTIONS
# ============================================================

create_alpine_template() {
    log_step "Creating Alpine Linux template (ID: $ALPINE_PROXMOX_ID)..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create Alpine template"
        return 0
    fi

    # Check if VM already exists
    if ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" "qm status 105 >/dev/null 2>&1"; then
        log_info "Alpine template VM 105 already exists, skipping"
        return 0
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << 'VMEOF' || return 1
set -e

TEMPLATE_ID=105
ALPINE_VERSION="3.19"
ALPINE_CLOUD_IMAGE="nocloud_alpine-${ALPINE_VERSION}.2-x86_64-uefi-cloudinit-r0.qcow2"
ALPINE_CLOUD_URL="https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_VERSION}/releases/cloud/${ALPINE_CLOUD_IMAGE}"

# Delete existing VM/template if exists
if qm list | grep -q "^\s*${TEMPLATE_ID}"; then
    echo "Removing existing VM ${TEMPLATE_ID}..."
    qm stop ${TEMPLATE_ID} 2>/dev/null || true
    qm destroy ${TEMPLATE_ID} 2>/dev/null || true
fi

# Download cloud image if not present
IMAGE_PATH="/var/lib/vz/template/iso/${ALPINE_CLOUD_IMAGE}"
if [ ! -f "$IMAGE_PATH" ]; then
    echo "Downloading Alpine cloud image..."
    cd /var/lib/vz/template/iso
    wget -q --show-progress --progress=dot:giga "$ALPINE_CLOUD_URL" || exit 1
fi

# Enable cloud-init snippets on local storage and add Alpine guest bootstrap.
# The Proxmox agent flag only creates the virtio channel; the guest still needs
# qemu-guest-agent installed and a serial getty for browser console access.
mkdir -p /var/lib/vz/snippets
LOCAL_CONTENT="$(awk '
    $1 == "dir:" && $2 == "local" { in_local = 1; next }
    /^[^[:space:]]/ { in_local = 0 }
    in_local && $1 == "content" { print $2 }
' /etc/pve/storage.cfg)"
if [ -z "$LOCAL_CONTENT" ]; then
    LOCAL_CONTENT="backup,iso,vztmpl"
fi
if ! echo ",${LOCAL_CONTENT}," | grep -q ",snippets,"; then
    pvesm set local --content "${LOCAL_CONTENT},snippets"
fi

cat > /var/lib/vz/snippets/crucible-alpine-user-data.yaml <<'CLOUDINIT'
#cloud-config
package_update: true
packages:
  - qemu-guest-agent
ssh_pwauth: true
chpasswd:
  expire: false
  users:
    - name: root
      password: password
      type: text
runcmd:
  - [ sh, -c, "rc-update add qemu-guest-agent default || true" ]
  - [ sh, -c, "rc-service qemu-guest-agent start || service qemu-guest-agent start || true" ]
  - [ sh, -c, "sed -i '/^#*ttyS0::/d' /etc/inittab; echo 'ttyS0::respawn:/sbin/getty -L ttyS0 115200 vt100' >> /etc/inittab; kill -HUP 1 || true" ]
  - [ sh, -c, "echo 'Alpine template ready on ttyS0' > /dev/ttyS0 || true" ]
CLOUDINIT

# Create VM
qm create ${TEMPLATE_ID} \
  --name alpine-linux-template \
  --memory 512 \
  --cores 1 \
  --net0 virtio,bridge=vmbr0 \
  --ostype l26

# Import disk
qm importdisk ${TEMPLATE_ID} "$IMAGE_PATH" local-lvm
qm set ${TEMPLATE_ID} --scsi0 local-lvm:vm-${TEMPLATE_ID}-disk-0,discard=on
qm set ${TEMPLATE_ID} --bios ovmf
qm set ${TEMPLATE_ID} --efidisk0 local-lvm:0,efitype=4m,pre-enrolled-keys=0
qm set ${TEMPLATE_ID} --boot c --bootdisk scsi0
qm set ${TEMPLATE_ID} --agent enabled=1
qm set ${TEMPLATE_ID} --ide2 local-lvm:cloudinit
qm set ${TEMPLATE_ID} --cicustom user=local:snippets/crucible-alpine-user-data.yaml
qm set ${TEMPLATE_ID} --ciuser root
qm set ${TEMPLATE_ID} --cipassword password
qm set ${TEMPLATE_ID} --ipconfig0 ip=dhcp
qm set ${TEMPLATE_ID} --serial0 socket --vga serial0
qm template ${TEMPLATE_ID}

echo "✓ Alpine template created"
VMEOF

    log_success "Alpine Linux template created (ID: $ALPINE_PROXMOX_ID)"
}

create_tinycore_template() {
    log_step "Creating TinyCore Linux template (ID: $TINYCORE_PROXMOX_ID)..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create TinyCore template"
        return 0
    fi

    # Check if VM already exists
    if ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" "qm status 106 >/dev/null 2>&1"; then
        log_info "TinyCore template VM 106 already exists, skipping"
        return 0
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << 'VMEOF' || return 1
set -e

TEMPLATE_ID=106
ISO_NAME="TinyCore-current.iso"
ISO_URL="http://tinycorelinux.net/15.x/x86/release/TinyCore-current.iso"

# Download ISO if not present
ISO_PATH="/var/lib/vz/template/iso/${ISO_NAME}"
if [ ! -f "$ISO_PATH" ]; then
    echo "Downloading TinyCore ISO..."
    cd /var/lib/vz/template/iso
    wget -q --show-progress --progress=dot:giga "$ISO_URL" || exit 1
fi

# Delete existing VM if exists
if qm list | grep -q "^\s*${TEMPLATE_ID}"; then
    qm stop ${TEMPLATE_ID} 2>/dev/null || true
    qm destroy ${TEMPLATE_ID} 2>/dev/null || true
fi

# Create VM
qm create ${TEMPLATE_ID} \
  --name tinycore-linux-template \
  --memory 512 \
  --cores 1 \
  --net0 virtio,bridge=vmbr0 \
  --ostype l26

qm set ${TEMPLATE_ID} --ide2 local:iso/${ISO_NAME},media=cdrom
qm set ${TEMPLATE_ID} --boot "order=ide2"
qm template ${TEMPLATE_ID}

echo "✓ TinyCore template created"
VMEOF

    log_success "TinyCore Linux template created (ID: $TINYCORE_PROXMOX_ID)"
}

# Remote-side helpers for templates built from the Debian 13 generic cloud image:
# the image is imported to local-lvm and software is installed into it from the
# host in a chroot, so a build needs internet on the Proxmox host only, not on
# vmbr0's guests (the dev host has no DHCP or NAT there). Printed ahead of each
# template's own heredoc, which calls them on the Proxmox host.
debian_template_lib() {
    cat << 'LIBEOF'
set -e
# The ssh client's locale need not exist on the host or in the image.
export LC_ALL=C

# The generic image, not genericcloud: the cloud kernel leaves out virtio_gpu.
DEBIAN_IMAGE="debian-13-generic-amd64.qcow2"
DEBIAN_URL="https://cloud.debian.org/images/cloud/trixie/latest/${DEBIAN_IMAGE}"
IMAGE_PATH="/var/lib/vz/template/iso/${DEBIAN_IMAGE}"

fetch_debian_image() {
    if [ ! -f "$IMAGE_PATH" ]; then
        echo "Downloading Debian 13 generic image..."
        # Download beside the target so an interrupted run is not mistaken for the image.
        wget -q --show-progress --progress=dot:giga -O "${IMAGE_PATH}.part" "$DEBIAN_URL" || { rm -f "${IMAGE_PATH}.part"; exit 1; }
        mv "${IMAGE_PATH}.part" "$IMAGE_PATH"
    fi
}

# destroy_vm_if_present VMID NAME: only a VM named NAME is destroyed; any other VM at VMID stops the build.
destroy_vm_if_present() {
    if qm status "$1" >/dev/null 2>&1; then
        if ! qm config "$1" | grep -qx "name: $2"; then
            echo "VM $1 is not $2; not destroying it" >&2
            exit 1
        fi
        qm stop "$1" 2>/dev/null || true
        qm destroy "$1" --purge 1 2>/dev/null || true
    fi
}

# import_debian_disk VMID [SIZE]: the image as scsi0, grown to SIZE if given.
import_debian_disk() {
    qm importdisk "$1" "$IMAGE_PATH" local-lvm
    qm set "$1" --scsihw virtio-scsi-pci --scsi0 "local-lvm:vm-$1-disk-0,discard=on"
    if [ -n "$2" ]; then
        qm resize "$1" scsi0 "$2"
    fi
}

close_disk_chroot() {
    for m in dev/pts dev proc sys; do umount "$ROOT/$m" 2>/dev/null || true; done
    umount "$ROOT" 2>/dev/null || true
    losetup -d "$LOOP" 2>/dev/null || true
    rmdir "$ROOT" 2>/dev/null || true
    trap - EXIT
}

# open_disk_chroot VMID: mounts scsi0's root at $ROOT, grown into any resize
# (p1 is last on the disk), with the host's DNS and no service starts.
open_disk_chroot() {
    local disk
    disk="$(pvesm path "local-lvm:vm-$1-disk-0")"
    ROOT="$(mktemp -d)"
    LOOP="$(losetup -fP --show "$disk")"
    trap close_disk_chroot EXIT

    sfdisk --relocate gpt-bak-std "$LOOP"
    echo ", +" | sfdisk --no-reread -N 1 "$LOOP"
    partx -u "$LOOP"
    e2fsck -fy "${LOOP}p1" || [ $? -le 1 ]
    resize2fs "${LOOP}p1"

    mount "${LOOP}p1" "$ROOT"
    for m in dev dev/pts proc sys; do mount --bind "/$m" "$ROOT/$m"; done
    mv "$ROOT/etc/resolv.conf" "$ROOT/etc/resolv.conf.crucible"
    cp -L /etc/resolv.conf "$ROOT/etc/resolv.conf"
    # Packages must not start services inside the chroot.
    printf '#!/bin/sh\nexit 101\n' > "$ROOT/usr/sbin/policy-rc.d"
    chmod 755 "$ROOT/usr/sbin/policy-rc.d"
}

chroot_apt_install() {
    chroot "$ROOT" env DEBIAN_FRONTEND=noninteractive apt-get update
    chroot "$ROOT" env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
}

# Logins root/password, SSH host keys made on first boot (without a cloud-init
# drive nothing else makes them), and each clone its own machine-id (from its
# SMBIOS UUID). Then the chroot is closed.
finish_disk_chroot() {
    cat > "$ROOT/etc/systemd/system/crucible-ssh-hostkeys.service" <<'CONF'
[Unit]
Description=Generate missing SSH host keys
Before=ssh.service

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A

[Install]
WantedBy=multi-user.target
CONF
    chroot "$ROOT" systemctl enable crucible-ssh-hostkeys
    printf 'root:password\n' | chroot "$ROOT" chpasswd

    chroot "$ROOT" apt-get clean
    rm -f "$ROOT/usr/sbin/policy-rc.d" "$ROOT/etc/resolv.conf"
    mv "$ROOT/etc/resolv.conf.crucible" "$ROOT/etc/resolv.conf"
    rm -f "$ROOT"/etc/ssh/ssh_host_* "$ROOT/var/lib/dbus/machine-id"
    truncate -s 0 "$ROOT/etc/machine-id"
    close_disk_chroot
}
LIBEOF
}

# Debian 13 + XFCE desktop whose console can resize and share the clipboard.
# TinyCore/Alpine/Puppy run on the std VGA adapter, which cannot pass a noVNC
# resize request to the guest, and they have no clipboard agent. This template
# uses virtio-gpu (QEMU forwards SetDesktopSize to it) and QEMU's VNC clipboard
# (clipboard=vnc, served to the guest's spice-vdagent), plus the guest agent.
# Proxmox accepts clipboard=vnc with std/cirrus/vmware/virtio/qxl adapters; it
# replaces the SPICE clipboard and blocks live migration of the VM.
create_desktop_template() {
    log_step "Creating Debian desktop template (ID: $DESKTOP_PROXMOX_ID)..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create Debian 13 XFCE template (vga virtio,clipboard=vnc, agent 1, 2 GB, 2 cores)"
        return 0
    fi

    # A build that failed part-way leaves a plain VM with the template's name; only that is rebuilt (the build
    # destroys what is at the ID first). A finished template, or any other VM at the ID, is left alone.
    # "absent", or "present" and the VM's name/template lines (none for an unnamed VM); a failed check stops here rather
    # than reading as absent.
    local existing
    if ! existing=$(ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" \
        "if qm status $DESKTOP_PROXMOX_ID >/dev/null 2>&1; then echo present; qm config $DESKTOP_PROXMOX_ID | grep -E '^(name|template):' || true; else echo absent; fi") \
        || [ -z "$existing" ]; then
        log_error "Could not check VM $DESKTOP_PROXMOX_ID on $PROXMOX_HOST; not building the desktop template"
        return 1
    fi
    if [ "$existing" != "absent" ]; then
        if grep -q '^template: 1' <<< "$existing"; then
            log_info "Desktop template VM $DESKTOP_PROXMOX_ID already exists, skipping"
            return 0
        elif ! grep -qx 'name: debian-desktop-template' <<< "$existing"; then
            log_warning "VM $DESKTOP_PROXMOX_ID is not debian-desktop-template; leaving it alone and skipping the desktop template"
            return 0
        fi
        log_warning "VM $DESKTOP_PROXMOX_ID is an unfinished debian-desktop-template from a failed run; rebuilding it"
    fi

    { debian_template_lib; cat << 'VMEOF'; } | ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" \
        "TEMPLATE_ID='$DESKTOP_PROXMOX_ID' bash -s" || return 1

fetch_debian_image
destroy_vm_if_present ${TEMPLATE_ID} debian-desktop-template

qm create ${TEMPLATE_ID} \
  --name debian-desktop-template \
  --memory 2048 \
  --cores 2 \
  --net0 virtio,bridge=vmbr0 \
  --ostype l26
import_debian_disk ${TEMPLATE_ID} 8G

open_disk_chroot ${TEMPLATE_ID}
chroot_apt_install qemu-guest-agent spice-vdagent xserver-xorg-core xserver-xorg-input-libinput \
    x11-xserver-utils dbus-x11 lightdm lightdm-gtk-greeter xfce4 xfce4-terminal mousepad \
    adwaita-icon-theme fonts-dejavu-core

mkdir -p "$ROOT/etc/lightdm/lightdm.conf.d"
cat > "$ROOT/etc/lightdm/lightdm.conf.d/50-crucible-autologin.conf" <<'CONF'
[Seat:*]
autologin-user=user
autologin-user-timeout=0
autologin-session=xfce
CONF

# virtio-gpu takes the console's new size as its preferred mode and raises a DRM
# change uevent; X does not switch modes on its own, so the session applies it.
cat > "$ROOT/usr/local/bin/crucible-display-follow" <<'CONF'
#!/bin/sh
xset s off -dpms 2>/dev/null
apply() {
    out=$(xrandr --query | awk '/ connected/ {print $1; exit}')
    [ -n "$out" ] && xrandr --output "$out" --auto
}
apply
udevadm monitor --udev --subsystem-match=drm | while read -r line; do
    case "$line" in *change*) apply ;; esac
done
CONF
chmod 755 "$ROOT/usr/local/bin/crucible-display-follow"
cat > "$ROOT/etc/xdg/autostart/crucible-display-follow.desktop" <<'CONF'
[Desktop Entry]
Type=Application
Name=Follow console size
Exec=/usr/local/bin/crucible-display-follow
NoDisplay=true
CONF

# Without a cloud-init drive nothing configures the NIC, so DHCP on any en* NIC.
cat > "$ROOT/etc/systemd/network/80-crucible-dhcp.network" <<'CONF'
[Match]
Name=en*

[Network]
DHCP=yes
CONF

chroot "$ROOT" useradd -m -s /bin/bash -G sudo,audio,video -c "Crucible User" user
printf 'user:password\n' | chroot "$ROOT" chpasswd
chroot "$ROOT" systemctl set-default graphical.target
chroot "$ROOT" systemctl enable lightdm systemd-networkd
chroot "$ROOT" systemctl disable systemd-networkd-wait-online || true
finish_disk_chroot

qm set ${TEMPLATE_ID} --boot order=scsi0
qm set ${TEMPLATE_ID} --vga virtio,clipboard=vnc
# Boot messages go to the serial port too (qm terminal); the display stays virtio.
qm set ${TEMPLATE_ID} --serial0 socket
qm set ${TEMPLATE_ID} --agent enabled=1
qm template ${TEMPLATE_ID}

echo "✓ Desktop template created"
VMEOF

    log_success "Debian desktop template created (ID: $DESKTOP_PROXMOX_ID)"
}

# Debian 13 router for routed exercise topologies, with nothing to configure per
# deploy. It follows the proxmox-router-gateway module's adapter contract:
#
#   net0          WAN, renamed "wan". DHCP client only, so it stays unaddressed
#                 where nothing offers a lease (vmbr0 on the dev host). Everything
#                 leaving through it is masqueraded.
#   net1..net31   LAN N, renamed "lanN", address 10.10.N.1/24, DHCP server for
#                 10.10.N.100-199 with 10.10.N.1 as gateway and DNS.
#
# At boot, crucible-router-setup names the NICs from their Proxmox slot (net0-5
# sit at PCI 00:12-17, net6-31 behind the pci.1 bridge at 01:01-1a) and writes
# their networkd units, so one template serves any number of inside networks
# and a NIC keeps its subnet even when lower-numbered ones are missing. nftables
# forwards between the LANs and from them to the WAN; the WAN side only gets
# replies. dnsmasq forwards DNS to whatever the WAN lease supplied.
create_router_template() {
    log_step "Creating Debian router template (ID: $ROUTER_PROXMOX_ID)..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create Debian 13 router template (net0 WAN, netN = 10.10.N.1/24 + DHCP, 256 MB, 1 core)"
        return 0
    fi

    # A build that failed part-way leaves a plain VM with the template's name; only that is rebuilt (the build
    # destroys what is at the ID first). A finished template, or any other VM at the ID, is left alone.
    # "absent", or "present" and the VM's name/template lines (none for an unnamed VM); a failed check stops here rather
    # than reading as absent.
    local existing
    if ! existing=$(ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" \
        "if qm status $ROUTER_PROXMOX_ID >/dev/null 2>&1; then echo present; qm config $ROUTER_PROXMOX_ID | grep -E '^(name|template):' || true; else echo absent; fi") \
        || [ -z "$existing" ]; then
        log_error "Could not check VM $ROUTER_PROXMOX_ID on $PROXMOX_HOST; not building the router template"
        return 1
    fi
    if [ "$existing" != "absent" ]; then
        if grep -q '^template: 1' <<< "$existing"; then
            log_info "Router template VM $ROUTER_PROXMOX_ID already exists, skipping"
            return 0
        elif ! grep -qx 'name: debian-router-template' <<< "$existing"; then
            log_warning "VM $ROUTER_PROXMOX_ID is not debian-router-template; leaving it alone and skipping the router template"
            return 0
        fi
        log_warning "VM $ROUTER_PROXMOX_ID is an unfinished debian-router-template from a failed run; rebuilding it"
    fi

    { debian_template_lib; cat << 'VMEOF'; } | ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" \
        "TEMPLATE_ID='$ROUTER_PROXMOX_ID' bash -s" || return 1

fetch_debian_image
destroy_vm_if_present ${TEMPLATE_ID} debian-router-template

qm create ${TEMPLATE_ID} \
  --name debian-router-template \
  --memory 256 \
  --cores 1 \
  --net0 virtio,bridge=vmbr0 \
  --ostype l26
import_debian_disk ${TEMPLATE_ID} 3G

open_disk_chroot ${TEMPLATE_ID}
chroot_apt_install qemu-guest-agent nftables dnsmasq

cat > "$ROOT/usr/local/sbin/crucible-router-setup" <<'CONF'
#!/bin/sh
# Name each NIC for its Proxmox slot and write its networkd unit (see the
# template's notes in setup-crucible-proxmox.sh).
set -e
mkdir -p /run/systemd/network
rm -f /run/systemd/network/05-crucible-*.network
for path in /sys/class/net/*; do
    nic=${path##*/}
    [ -e "$path/device" ] || continue
    device=$(readlink -f "$path/device")
    # virtio-net hangs a virtioN device off the PCI function; the slot is its parent.
    case "${device##*/}" in virtio*) device=${device%/*} ;; esac
    slot=${device##*/}   # 0000:BB:SS.F
    bus=$(echo "$slot" | cut -d: -f2)
    dev=$(printf '%d' "0x$(echo "$slot" | cut -d: -f3 | cut -d. -f1)")
    case "$bus" in
        00) index=$((dev - 18)) ;;
        01) index=$((dev + 5)) ;;
        *) index=-1 ;;
    esac
    if [ "$index" -lt 0 ] || [ "$index" -gt 31 ]; then
        echo "crucible-router: $nic at $slot is not a Proxmox netN slot, left alone"
        continue
    fi
    if [ "$index" -eq 0 ]; then name=wan; else name=lan$index; fi
    if [ "$nic" != "$name" ]; then
        ip link set dev "$nic" down
        ip link set dev "$nic" name "$name"
    fi
    if [ "$name" = wan ]; then
        printf '[Match]\nName=wan\n\n[Network]\nDHCP=ipv4\nIPForward=ipv4\n' \
            > /run/systemd/network/05-crucible-wan.network
    else
        printf '[Match]\nName=%s\n\n[Network]\nAddress=10.10.%d.1/24\nIPForward=ipv4\nConfigureWithoutCarrier=yes\n' \
            "$name" "$index" > "/run/systemd/network/05-crucible-$name.network"
    fi
    echo "crucible-router: $nic ($slot) is $name"
done
CONF
chmod 755 "$ROOT/usr/local/sbin/crucible-router-setup"

cat > "$ROOT/etc/systemd/system/crucible-router-setup.service" <<'CONF'
[Unit]
Description=Name router NICs by Proxmox slot and address them
DefaultDependencies=no
After=systemd-udev-settle.service
Wants=systemd-udev-settle.service
Before=systemd-networkd.service nftables.service dnsmasq.service network-pre.target
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/crucible-router-setup

[Install]
WantedBy=multi-user.target
CONF

cat > "$ROOT/etc/sysctl.d/90-crucible-router.conf" <<'CONF'
net.ipv4.ip_forward = 1
CONF

cat > "$ROOT/etc/nftables.conf" <<'CONF'
#!/usr/sbin/nft -f
flush ruleset

table inet crucible_filter {
    chain forward {
        type filter hook forward priority filter; policy drop;
        ct state established,related accept
        iifname "lan*" oifname "lan*" accept
        iifname "lan*" oifname "wan" accept
    }
}

table ip crucible_nat {
    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        oifname "wan" masquerade
    }
}
CONF

# One range per possible LAN; dnsmasq serves the one matching the asking NIC's
# subnet, with that NIC's address as router and DNS server.
{
    echo "# Generated by setup-crucible-proxmox.sh: DHCP and DNS on lan1..lan31."
    echo "interface=lan*"
    echo "bind-dynamic"
    echo "dhcp-authoritative"
    echo "resolv-file=/run/systemd/resolve/resolv.conf"
    for n in $(seq 1 31); do
        echo "dhcp-range=10.10.$n.100,10.10.$n.199,255.255.255.0,12h"
    done
} > "$ROOT/etc/dnsmasq.d/crucible-router.conf"

chroot "$ROOT" systemctl enable crucible-router-setup systemd-networkd nftables dnsmasq
chroot "$ROOT" systemctl disable systemd-networkd-wait-online || true
echo crucible-router > "$ROOT/etc/hostname"
finish_disk_chroot

qm set ${TEMPLATE_ID} --boot order=scsi0
qm set ${TEMPLATE_ID} --serial0 socket
qm set ${TEMPLATE_ID} --agent enabled=1
qm template ${TEMPLATE_ID}

echo "✓ Router template created"
VMEOF

    log_success "Debian router template created (ID: $ROUTER_PROXMOX_ID)"
}

create_puppy_vm() {
    log_step "Creating Puppy Linux VM (ID: $PUPPY_PROXMOX_ID)..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create Puppy VM"
        return 0
    fi

    # Check if VM already exists
    if ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" "qm status 103 >/dev/null 2>&1"; then
        log_info "Puppy Linux VM 103 already exists, skipping"
        return 0
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << 'VMEOF' || return 1
set -e

VMID=103
ISO_NAME="fossapup64-9.5.iso"
ISO_URL="https://distro.ibiblio.org/puppylinux/puppy-fossa/fossapup64-9.5.iso"

# Download ISO if not present
ISO_PATH="/var/lib/vz/template/iso/${ISO_NAME}"
if [ ! -f "$ISO_PATH" ]; then
    echo "Downloading Puppy Linux ISO..."
    cd /var/lib/vz/template/iso
    wget -q --show-progress --progress=dot:giga "$ISO_URL" || exit 1
fi

# Delete existing VM if exists
if qm list | grep -q "^\s*${VMID}"; then
    qm stop ${VMID} 2>/dev/null || true
    qm destroy ${VMID} 2>/dev/null || true
fi

# Create VM
qm create ${VMID} \
  --name puppy-test \
  --memory 512 \
  --cores 1 \
  --net0 virtio,bridge=vmbr0 \
  --ostype l26

qm set ${VMID} --ide2 local:iso/${ISO_NAME},media=cdrom
qm set ${VMID} --boot "order=ide2"

echo "✓ Puppy VM created"
VMEOF

    log_success "Puppy Linux VM created (ID: $PUPPY_PROXMOX_ID)"
}

# TopoMojo lists an ISO named {Guid.Empty}__{name} in every workspace, and
# Caster's Infrastructure__IsoLocations can select the same prefix. Hard links,
# so the VMs keep their bare-named ISOs and no space is used. Runs even when the
# template VMs already exist, so an existing host gains the links on a re-run.
publish_stock_isos() {
    log_step "Publishing stock ISOs for TopoMojo and Caster..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would link TinyCore-current.iso and fossapup64-9.5.iso as 00000000-0000-0000-0000-000000000000__<name>"
        return 0
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << 'VMEOF' || return 1
set -e

cd /var/lib/vz/template/iso
for ISO_NAME in TinyCore-current.iso fossapup64-9.5.iso; do
    STOCK_NAME="00000000-0000-0000-0000-000000000000__${ISO_NAME}"
    if [ -f "$ISO_NAME" ] && [ ! -e "$STOCK_NAME" ]; then
        ln "$ISO_NAME" "$STOCK_NAME"
        echo "✓ local:iso/${STOCK_NAME}"
    fi
done
VMEOF

    log_success "Stock ISOs published"
}

# ============================================================
# TOPOMOJO FUNCTIONS
# ============================================================

create_topomojo_workspace_basic() {
    local workspace_name="Test Workspace"

    log_step "Creating TopoMojo workspace: $workspace_name"

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[topomojo]}")
    if [ -z "$token" ]; then
        log_error "Failed to get TopoMojo token"
        return 1
    fi

    # Check if workspace exists
    local all_workspaces=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/workspaces" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
    local existing_id=$(echo "$all_workspaces" | jq -r ".[] | select(.name == \"$workspace_name\") | .id" | head -1)

    if [ -n "$existing_id" ] && [ "$existing_id" != "null" ]; then
        log_success "TopoMojo workspace already exists: $existing_id"
        # Still create templates if they don't exist
        create_stock_templates_once "$token"
        create_topomojo_templates "$existing_id" "$token" "puppy"
        return 0
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create TopoMojo workspace"
        return 0
    fi

    # Create workspace with hardcoded ID
    local workspace_response=$(curl -k -s -X POST "$TOPOMOJO_API_URL/api/workspace" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "{
            \"id\": \"$WORKSPACE_BASIC_ID\",
            \"name\": \"$workspace_name\",
            \"description\": \"Test workspace with Proxmox-based templates\",
            \"tags\": \"test\"
        }" 2>/dev/null)

    local workspace_id=$(echo "$workspace_response" | jq -r '.id' 2>/dev/null)

    if [ -z "$workspace_id" ] || [ "$workspace_id" = "null" ]; then
        log_error "Failed to create TopoMojo workspace"
        return 1
    fi

    log_success "TopoMojo workspace created: $workspace_id"

    # Create stock templates (once, globally)
    create_stock_templates_once "$token"

    # Create workspace-specific templates (some linked, some not)
    create_topomojo_templates "$workspace_id" "$token" "puppy"

    return 0
}

create_topomojo_workspace_with_variants() {
    local workspace_name="Moodle Test Workspace - Variants"

    log_step "Creating TopoMojo workspace with variants: $workspace_name"

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[topomojo]}")
    if [ -z "$token" ]; then
        log_error "Failed to get TopoMojo token"
        return 1
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create TopoMojo workspace with variants"
        return 0
    fi

    # Check if workspace exists
    local all_workspaces=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/workspaces" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
    local existing_id=$(echo "$all_workspaces" | jq -r ".[] | select(.name == \"$workspace_name\") | .id" | head -1)

    if [ -n "$existing_id" ] && [ "$existing_id" != "null" ]; then
        log_success "TopoMojo workspace with variants already exists: $existing_id"
        workspace_id="$existing_id"
        # Continue to ensure templates are configured
        create_stock_templates_once "$token"
        create_topomojo_templates "$workspace_id" "$token" "tinycore"
        return 0
    fi

    # Create challenge spec with 3 variants
    local challenge_json='{
  "text": "# Moodle Test Challenge\n\nThis challenge has 3 variants for testing mod_topomojo random variant assignment.",
  "maxPoints": 0,
  "maxAttempts": 0,
  "transforms": [],
  "variants": [
    {
      "text": "# Variant 1: Linux Basics",
      "sections": [
        {
          "name": "Basic Commands",
          "text": "",
          "questions": [
            {
              "text": "What command lists files?",
              "answer": "ls",
              "example": "ls",
              "hint": "Two letters",
              "penalty": 0,
              "weight": 1
            },
            {
              "text": "What command shows current directory?",
              "answer": "pwd",
              "example": "pwd",
              "hint": "Three letters",
              "penalty": 0,
              "weight": 1
            }
          ]
        }
      ]
    },
    {
      "text": "# Variant 2: File Operations",
      "sections": [
        {
          "name": "File Commands",
          "text": "",
          "questions": [
            {
              "text": "What command copies files?",
              "answer": "cp",
              "example": "cp source dest",
              "hint": "Two letters",
              "penalty": 0,
              "weight": 1
            },
            {
              "text": "What command moves files?",
              "answer": "mv",
              "example": "mv source dest",
              "hint": "Two letters",
              "penalty": 0,
              "weight": 1
            }
          ]
        }
      ]
    },
    {
      "text": "# Variant 3: Directory Operations",
      "sections": [
        {
          "name": "Directory Commands",
          "text": "",
          "questions": [
            {
              "text": "What command creates directories?",
              "answer": "mkdir",
              "example": "mkdir dirname",
              "hint": "Five letters",
              "penalty": 0,
              "weight": 1
            },
            {
              "text": "What command removes directories?",
              "answer": "rmdir",
              "example": "rmdir dirname",
              "hint": "Five letters",
              "penalty": 0,
              "weight": 1
            }
          ]
        }
      ]
    }
  ]
}'

    # Create workspace WITH challenge included in initial POST
    # Note: challenge must be a JSON-encoded STRING, not an object
    log_info "Creating workspace with 3 challenge variants..."
    local challenge_string=$(echo "$challenge_json" | jq -c '.' | jq -Rs '.')
    local workspace_payload=$(jq -n \
        --arg id "$WORKSPACE_VARIANTS_ID" \
        --arg name "$workspace_name" \
        --arg desc "Test workspace with 3 variants for mod_topomojo testing" \
        --arg tags "test,moodle,variants" \
        --argjson challenge "$challenge_string" \
        '{
            id: $id,
            name: $name,
            description: $desc,
            tags: $tags,
            challenge: $challenge
        }')

    local workspace_response=$(curl -k -s -w "\nHTTP_CODE:%{http_code}" -X POST "$TOPOMOJO_API_URL/api/workspace" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "$workspace_payload" 2>&1)

    local http_code=$(echo "$workspace_response" | grep "HTTP_CODE:" | cut -d: -f2)
    local response_body=$(echo "$workspace_response" | sed '/HTTP_CODE:/d')

    workspace_id=$(echo "$response_body" | jq -r '.id' 2>/dev/null)

    if [ -z "$workspace_id" ] || [ "$workspace_id" = "null" ]; then
        local error_msg=$(echo "$response_body" | jq -r '.message // .title // .detail // .' 2>/dev/null || echo "${response_body:0:500}")
        local errors=$(echo "$response_body" | jq -r '.errors // empty' 2>/dev/null)
        if [ -n "$errors" ]; then
            error_msg="$error_msg | Errors: $errors"
        fi
        log_error "Failed to create workspace (HTTP $http_code): $error_msg"
        return 1
    fi

    # Verify challenge was created (challenge is a JSON string, so parse it)
    local challenge_str=$(echo "$response_body" | jq -r '.challenge' 2>/dev/null)
    local variant_count=$(echo "$challenge_str" | jq -r '.variants | length' 2>/dev/null)
    if [ "$variant_count" = "3" ]; then
        log_success "Workspace with $variant_count challenge variants created: $workspace_id"
    else
        log_warning "Workspace created ($workspace_id) but may not have variants (got $variant_count, challenge length: ${#challenge_str})"
    fi

    # Create stock templates (once, globally)
    create_stock_templates_once "$token"

    # Create TopoMojo templates for this workspace (Puppy for variants)
    create_topomojo_templates "$workspace_id" "$token" "tinycore"

    return 0
}

create_topomojo_workspace_penalty() {
    local workspace_name="Penalty Test Workspace"

    log_step "Creating TopoMojo penalty test workspace: $workspace_name"

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[topomojo]}")
    if [ -z "$token" ]; then
        log_error "Failed to get TopoMojo token"
        return 1
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create TopoMojo penalty test workspace"
        return 0
    fi

    # Check if workspace exists
    local all_workspaces=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/workspaces" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
    local existing_id=$(echo "$all_workspaces" | jq -r ".[] | select(.name == \"$workspace_name\") | .id" | head -1)

    if [ -n "$existing_id" ] && [ "$existing_id" != "null" ]; then
        log_success "TopoMojo penalty test workspace already exists: $existing_id"
        # Ensure the VM template is configured (mirrors the variants workspace).
        create_stock_templates_once "$token"
        create_topomojo_templates "$existing_id" "$token" "tinycore"
        return 0
    fi

    # Challenge spec: one variant, weights that SUM TO 100 (so native TopoMojo
    # scoring is meaningful - weights of 1 normalize to ~0.01 and under-score), with
    # a 0.15 penalty on Q1. Answering Q1 correctly after one wrong try scores
    # 50 * (1 - 0.15) = 42.5, so a full run totals 92.5/100 - exercising penalty
    # application, decimal (non-integer) totals, and the cumulative-penalty path.
    # A tinycore VM template is attached (below) so it behaves like a real lab.
    local challenge_json='{
  "text": "# Penalty Test Challenge\n\nSingle variant with a per-question penalty, for verifying penalty scoring and decimal totals.",
  "maxPoints": 100,
  "maxAttempts": 3,
  "transforms": [],
  "variants": [
    {
      "text": "# File Operations",
      "sections": [
        {
          "name": "File Commands",
          "text": "",
          "questions": [
            {
              "text": "What command copies files?",
              "answer": "cp",
              "example": "cp source dest",
              "hint": "Two letters",
              "penalty": 0.15,
              "weight": 50
            },
            {
              "text": "What command moves files?",
              "answer": "mv",
              "example": "mv source dest",
              "hint": "Two letters",
              "penalty": 0,
              "weight": 50
            }
          ]
        }
      ]
    }
  ]
}'

    log_info "Creating penalty test workspace (weights 50/50, Q1 penalty 0.15)..."
    local challenge_string=$(echo "$challenge_json" | jq -c '.' | jq -Rs '.')
    local workspace_payload=$(jq -n \
        --arg id "$WORKSPACE_PENALTY_ID" \
        --arg name "$workspace_name" \
        --arg desc "Single-variant workspace with a per-question penalty (no VMs) for scoring tests" \
        --arg tags "test,penalty,scoring" \
        --argjson challenge "$challenge_string" \
        '{
            id: $id,
            name: $name,
            description: $desc,
            tags: $tags,
            challenge: $challenge
        }')

    local workspace_response=$(curl -k -s -w "\nHTTP_CODE:%{http_code}" -X POST "$TOPOMOJO_API_URL/api/workspace" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "$workspace_payload" 2>&1)

    local http_code=$(echo "$workspace_response" | grep "HTTP_CODE:" | cut -d: -f2)
    local response_body=$(echo "$workspace_response" | sed '/HTTP_CODE:/d')

    local new_id=$(echo "$response_body" | jq -r '.id' 2>/dev/null)

    if [ -z "$new_id" ] || [ "$new_id" = "null" ]; then
        local error_msg=$(echo "$response_body" | jq -r '.message // .title // .detail // .' 2>/dev/null || echo "${response_body:0:500}")
        log_error "Failed to create penalty test workspace (HTTP $http_code): $error_msg"
        return 1
    fi

    # Verify the challenge round-tripped with the penalty intact (challenge is a JSON string).
    local challenge_str=$(echo "$response_body" | jq -r '.challenge' 2>/dev/null)
    local q1_penalty=$(echo "$challenge_str" | jq -r '.variants[0].sections[0].questions[0].penalty' 2>/dev/null)
    if [ "$q1_penalty" = "0.15" ]; then
        log_success "Penalty test workspace created with Q1 penalty $q1_penalty: $new_id"
    else
        log_warning "Penalty test workspace created ($new_id) but Q1 penalty is '$q1_penalty' (expected 0.15)"
    fi

    # Attach a VM template so this behaves like a real lab (mirrors the variants workspace).
    create_stock_templates_once "$token"
    create_topomojo_templates "$new_id" "$token" "tinycore"

    return 0
}

create_proxmox_workspace_templates() {
    log_step "Creating Proxmox workspace template VMs (9001, 9002, 9003)..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create Proxmox workspace templates"
        return 0
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << 'VMEOF' || return 1
set -e

# Create only what is missing: TopoMojo templates point at these VMs by name, so a
# destroy/recreate here would pull them out from under existing workspaces.

# VM 9001: TinyCore-ISO
if qm status 9001 &>/dev/null; then
    echo "✓ Workspace template VM 9001 (TinyCore-ISO) already exists"
else
    qm create 9001 \
        --name "TinyCore-ISO" \
        --memory 2048 \
        --cores 2 \
        --net0 virtio,bridge=vmbr0 \
        --scsihw virtio-scsi-pci \
        --ostype l26

    qm set 9001 --ide2 local:iso/TinyCore-current.iso,media=cdrom
    qm set 9001 --boot "order=ide2"
    qm template 9001

    echo "✓ Created workspace template VM 9001 (TinyCore-ISO)"
fi

# VM 9002: Alpine-Disk
if qm status 9002 &>/dev/null; then
    echo "✓ Workspace template VM 9002 (Alpine-Disk) already exists"
else
    qm create 9002 \
        --name "Alpine-Disk" \
        --memory 2048 \
        --cores 2 \
        --net0 virtio,bridge=vmbr0 \
        --scsihw virtio-scsi-pci \
        --ostype l26

    qm set 9002 --scsi0 local-lvm:10
    qm set 9002 --ide2 local:iso/TinyCore-current.iso,media=cdrom
    qm set 9002 --boot "order=scsi0;ide2"
    qm template 9002

    echo "✓ Created workspace template VM 9002 (Alpine-Disk)"
fi

# VM 9003: Puppy-Linux (clone from VM 103)
if qm status 9003 &>/dev/null; then
    echo "✓ Workspace template VM 9003 (Puppy-Linux) already exists"
elif qm status 103 &>/dev/null; then
    qm clone 103 9003 --name "Puppy-Linux" --full
    qm template 9003
    echo "✓ Created workspace template VM 9003 (Puppy-Linux)"
else
    echo "⚠ VM 103 (puppy-test) not found, skipping Puppy template"
fi
VMEOF

    log_success "Proxmox workspace templates created"
}

create_stock_templates_once() {
    local token="$1"

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create the TopoMojo stock templates if missing"
        return 0
    fi

    # Check if stock templates already exist
    local all_templates=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/templates?filter=stock" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")

    local tinycore_stock=$(echo "$all_templates" | jq -r '.[] | select(.name == "TinyCore-ISO-Stock") | .id' | head -1)
    local alpine_stock=$(echo "$all_templates" | jq -r '.[] | select(.name == "Alpine-Disk-Stock") | .id' | head -1)
    local puppy_stock=$(echo "$all_templates" | jq -r '.[] | select(.name == "Puppy-Linux-Stock") | .id' | head -1)

    # Create TinyCore stock template if doesn't exist
    if [ -z "$tinycore_stock" ] || [ "$tinycore_stock" = "null" ]; then
        log_step "Creating stock template: TinyCore-ISO-Stock"
        local tinycore_detail=$(jq -n \
            --arg template "TinyCore-ISO" \
            --arg iso "local:iso/TinyCore-current.iso" \
            '{
                template: $template,
                iso: $iso,
                ram: 1,
                cpu: "1x1",
                eth: [{net: "lan"}],
                disks: []
            }')

        local tinycore_response=$(curl -k -s -X POST "$TOPOMOJO_API_URL/api/template" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{
                \"id\": \"$TEMPLATE_TINYCORE_STOCK_ID\",
                \"name\": \"TinyCore-ISO-Stock\",
                \"description\": \"Stock TinyCore template (boots from ISO)\",
                \"networks\": \"lan\",
                \"detail\": $(echo "$tinycore_detail" | jq -Rs .),
                \"isPublished\": true
            }" 2>/dev/null)

        tinycore_stock=$(echo "$tinycore_response" | jq -r '.id' 2>/dev/null)
        if [ -n "$tinycore_stock" ] && [ "$tinycore_stock" != "null" ]; then
            log_success "Stock template created: TinyCore-ISO-Stock ($tinycore_stock)"
            RESOURCE_IDS[stock_tinycore]="$tinycore_stock"
        fi
    else
        log_success "Stock template exists: TinyCore-ISO-Stock ($tinycore_stock)"
        RESOURCE_IDS[stock_tinycore]="$tinycore_stock"
    fi

    # Create Alpine stock template if doesn't exist
    if [ -z "$alpine_stock" ] || [ "$alpine_stock" = "null" ]; then
        log_step "Creating stock template: Alpine-Disk-Stock"
        local alpine_detail=$(jq -n \
            --arg template "Alpine-Disk" \
            '{
                template: $template,
                ram: 2,
                cpu: "1x2",
                eth: [{net: "lan"}],
                disks: [{size: "10G"}]
            }')

        local alpine_response=$(curl -k -s -X POST "$TOPOMOJO_API_URL/api/template" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{
                \"id\": \"$TEMPLATE_ALPINE_STOCK_ID\",
                \"name\": \"Alpine-Disk-Stock\",
                \"description\": \"Stock Alpine template (with disk)\",
                \"networks\": \"lan\",
                \"detail\": $(echo "$alpine_detail" | jq -Rs .),
                \"isPublished\": true
            }" 2>/dev/null)

        alpine_stock=$(echo "$alpine_response" | jq -r '.id' 2>/dev/null)
        if [ -n "$alpine_stock" ] && [ "$alpine_stock" != "null" ]; then
            log_success "Stock template created: Alpine-Disk-Stock ($alpine_stock)"
            RESOURCE_IDS[stock_alpine]="$alpine_stock"
        fi
    else
        log_success "Stock template exists: Alpine-Disk-Stock ($alpine_stock)"
        RESOURCE_IDS[stock_alpine]="$alpine_stock"
    fi

    # Create Puppy stock template if doesn't exist
    if [ -z "$puppy_stock" ] || [ "$puppy_stock" = "null" ]; then
        log_step "Creating stock template: Puppy-Linux-Stock"
        local puppy_detail=$(jq -n \
            --arg template "Puppy-Linux" \
            --arg iso "local:iso/fossapup64-9.5.iso" \
            '{
                template: $template,
                iso: $iso,
                ram: 1,
                cpu: "1x1",
                eth: [{net: "lan"}],
                disks: []
            }')

        local puppy_response=$(curl -k -s -X POST "$TOPOMOJO_API_URL/api/template" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{
                \"id\": \"$TEMPLATE_PUPPY_STOCK_ID\",
                \"name\": \"Puppy-Linux-Stock\",
                \"description\": \"Stock Puppy Linux template (boots from ISO)\",
                \"networks\": \"lan\",
                \"detail\": $(echo "$puppy_detail" | jq -Rs .),
                \"isPublished\": true
            }" 2>/dev/null)

        puppy_stock=$(echo "$puppy_response" | jq -r '.id' 2>/dev/null)
        if [ -n "$puppy_stock" ] && [ "$puppy_stock" != "null" ]; then
            log_success "Stock template created: Puppy-Linux-Stock ($puppy_stock)"
            RESOURCE_IDS[stock_puppy]="$puppy_stock"
        fi
    else
        log_success "Stock template exists: Puppy-Linux-Stock ($puppy_stock)"
        RESOURCE_IDS[stock_puppy]="$puppy_stock"
    fi
}

create_topomojo_templates() {
    local workspace_id="$1"
    local token="$2"
    local template_type="${3:-tinycore}"  # Default to tinycore if not specified

    log_step "Creating TopoMojo templates for workspace ($template_type)..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would replace the $template_type templates in TopoMojo workspace $workspace_id"
        return 0
    fi

    # Remove ALL existing templates of the type we're about to create (idempotent)
    log_info "Checking for existing templates to ensure idempotency..."

    # Query ALL templates (not just workspace-linked) to catch orphaned templates
    local all_templates=$(curl -k -s "$TOPOMOJO_API_URL/api/templates" \
        -H "Authorization: Bearer $token" 2>/dev/null)

    # Determine which template name to look for based on type
    local target_template_name=""
    case "$template_type" in
        puppy)
            target_template_name="puppy-workspace"
            ;;
        tinycore)
            target_template_name="tinycore-workspace"
            ;;
        alpine)
            target_template_name="alpine-workspace"
            ;;
    esac

    # Check how many workspace-specific templates exist (unpublished only)
    if [ -n "$target_template_name" ]; then
        # Filter by name pattern, exclude published templates (isPublished might be missing or true)
        local existing_ids=$(echo "$all_templates" | jq -r ".[] | select(.name | test(\"^${target_template_name}(-[0-9]+)?\$\")) | select(.isPublished == false or .isPublished == null) | .id" 2>/dev/null || echo "")
        local existing_count=0
        if [ -n "$existing_ids" ]; then
            existing_count=$(echo "$existing_ids" | wc -l)
        fi

        if [ $existing_count -eq 1 ]; then
            log_success "Exactly one $target_template_name template exists, skipping creation"
            return 0
        elif [ $existing_count -gt 1 ]; then
            log_info "Found $existing_count duplicate $target_template_name templates, removing all..."
            local delete_count=0
            while IFS= read -r template_id; do
                if [ -n "$template_id" ]; then
                    log_info "Deleting duplicate: $target_template_name ($template_id)"
                    local delete_response=$(curl -k -s -w "\nHTTP_CODE:%{http_code}" -X DELETE "$TOPOMOJO_API_URL/api/template/$template_id" \
                        -H "Authorization: Bearer $token" 2>&1)
                    local delete_code=$(echo "$delete_response" | grep "HTTP_CODE:" | cut -d: -f2)
                    if [ "$delete_code" = "204" ] || [ "$delete_code" = "200" ]; then
                        delete_count=$((delete_count + 1))
                    else
                        log_warning "Failed to delete template $template_id (HTTP $delete_code)"
                    fi
                fi
            done <<< "$existing_ids"

            if [ $delete_count -gt 0 ]; then
                log_success "Deleted $delete_count duplicate template(s)"
                sleep 2
            fi
        else
            log_info "No existing $target_template_name templates found, will create new one"
        fi
    fi

    # Create workspace-specific template based on type (existing ones already deleted above)
    if [ "$template_type" = "puppy" ]; then
        # Puppy Linux template
        log_info "Creating Puppy Linux workspace template..."
            local puppy_detail=$(jq -n \
                --arg template "Puppy-Linux" \
                --arg iso "local:iso/fossapup64-9.5.iso" \
                '{
                    template: $template,
                    iso: $iso,
                    ram: 1,
                    cpu: "1x1",
                    eth: [{net: "lan"}],
                    disks: []
                }')

            # Build the request payload
            local puppy_payload=$(jq -n \
                --arg name "puppy-workspace" \
                --arg desc "Workspace-specific Puppy Linux (not linked)" \
                --arg networks "lan" \
                --arg detail "$puppy_detail" \
                --argjson published false \
                '{
                    name: $name,
                    description: $desc,
                    networks: $networks,
                    detail: $detail,
                    isPublished: $published
                }')

            local puppy_response=$(curl -k -s -w "\nHTTP_CODE:%{http_code}" -X POST "$TOPOMOJO_API_URL/api/template-detail" \
                -H "Authorization: Bearer $token" \
                -H "Content-Type: application/json" \
                -d "$puppy_payload" 2>&1)

            local http_code=$(echo "$puppy_response" | grep "HTTP_CODE:" | cut -d: -f2)
            local response_body=$(echo "$puppy_response" | sed '/HTTP_CODE:/d')
            local puppy_id=$(echo "$response_body" | jq -r '.id' 2>/dev/null)

            if [ -n "$puppy_id" ] && [ "$puppy_id" != "null" ]; then
                # Link to workspace
                local link_response=$(curl -k -s -w "\nHTTP_CODE:%{http_code}" -X POST "$TOPOMOJO_API_URL/api/template" \
                    -H "Authorization: Bearer $token" \
                    -H "Content-Type: application/json" \
                    -d "{\"templateId\": \"$puppy_id\", \"workspaceId\": \"$workspace_id\"}" 2>&1)

                local link_http_code=$(echo "$link_response" | grep "HTTP_CODE:" | cut -d: -f2)
                local link_body=$(echo "$link_response" | sed '/HTTP_CODE:/d')
                local link_id=$(echo "$link_body" | jq -r '.id' 2>/dev/null)

                if [ -n "$link_id" ] && [ "$link_id" != "null" ]; then
                    log_success "Workspace template created and linked: puppy-workspace ($link_id)"
                else
                    log_warning "Template created ($puppy_id) but link failed (HTTP $link_http_code): $(echo "$link_body" | jq -r '.message // .' 2>/dev/null)"
                fi
            else
                local error_detail=$(echo "$response_body" | jq -r '.message // .title // .detail // empty' 2>/dev/null)
                if [ -z "$error_detail" ]; then
                    error_detail="${response_body:0:500}"
                fi
                log_warning "Failed to create Puppy workspace template (HTTP $http_code): $error_detail"
            fi
    elif [ "$template_type" = "alpine" ]; then
        # Alpine template
        log_info "Creating Alpine workspace template..."
            local alpine_detail=$(jq -n \
                --arg template "Alpine-Disk" \
                '{
                    template: $template,
                    ram: 2,
                    cpu: "1x2",
                    eth: [{net: "lan"}],
                    disks: [{size: "10G"}]
                }')

            # Build the request payload
            local alpine_payload=$(jq -n \
                --arg name "alpine-workspace" \
                --arg desc "Workspace-specific Alpine (not linked)" \
                --arg networks "lan" \
                --arg detail "$alpine_detail" \
                --argjson published false \
                '{
                    name: $name,
                    description: $desc,
                    networks: $networks,
                    detail: $detail,
                    isPublished: $published
                }')

            local alpine_response=$(curl -k -s -w "\nHTTP_CODE:%{http_code}" -X POST "$TOPOMOJO_API_URL/api/template-detail" \
                -H "Authorization: Bearer $token" \
                -H "Content-Type: application/json" \
                -d "$alpine_payload" 2>&1)

            local http_code=$(echo "$alpine_response" | grep "HTTP_CODE:" | cut -d: -f2)
            local response_body=$(echo "$alpine_response" | sed '/HTTP_CODE:/d')
            local alpine_id=$(echo "$response_body" | jq -r '.id' 2>/dev/null)

            if [ -n "$alpine_id" ] && [ "$alpine_id" != "null" ]; then
                # Link to workspace
                local link_response=$(curl -k -s -w "\nHTTP_CODE:%{http_code}" -X POST "$TOPOMOJO_API_URL/api/template" \
                    -H "Authorization: Bearer $token" \
                    -H "Content-Type: application/json" \
                    -d "{\"templateId\": \"$alpine_id\", \"workspaceId\": \"$workspace_id\"}" 2>&1)

                local link_http_code=$(echo "$link_response" | grep "HTTP_CODE:" | cut -d: -f2)
                local link_body=$(echo "$link_response" | sed '/HTTP_CODE:/d')
                local link_id=$(echo "$link_body" | jq -r '.id' 2>/dev/null)

                if [ -n "$link_id" ] && [ "$link_id" != "null" ]; then
                    log_success "Workspace template created and linked: alpine-workspace ($link_id)"
                else
                    log_warning "Template created ($alpine_id) but link failed (HTTP $link_http_code): $(echo "$link_body" | jq -r '.message // .' 2>/dev/null)"
                fi
            else
                local error_detail=$(echo "$response_body" | jq -r '.message // .title // .detail // empty' 2>/dev/null)
                if [ -z "$error_detail" ]; then
                    error_detail="${response_body:0:500}"
                fi
                log_warning "Failed to create Alpine workspace template (HTTP $http_code): $error_detail"
            fi
    else
        # TinyCore template (default)
        log_info "Creating TinyCore workspace template..."
            local tinycore_detail=$(jq -n \
                --arg template "TinyCore-ISO" \
                --arg iso "local:iso/TinyCore-current.iso" \
                '{
                    template: $template,
                    iso: $iso,
                    ram: 1,
                    cpu: "1x1",
                    eth: [{net: "lan"}],
                    disks: []
                }')

            local tinycore_response=$(curl -k -s -X POST "$TOPOMOJO_API_URL/api/template-detail" \
                -H "Authorization: Bearer $token" \
                -H "Content-Type: application/json" \
                -d "{
                    \"name\": \"tinycore-workspace\",
                    \"description\": \"Workspace-specific TinyCore (not linked)\",
                    \"networks\": \"lan\",
                    \"detail\": $(echo "$tinycore_detail" | jq -Rs .),
                    \"isPublished\": false
                }" 2>/dev/null)

            local tinycore_id=$(echo "$tinycore_response" | jq -r '.id' 2>/dev/null)
            if [ -n "$tinycore_id" ] && [ "$tinycore_id" != "null" ]; then
                # Link to workspace
                local link_response=$(curl -k -s -w "\nHTTP_CODE:%{http_code}" -X POST "$TOPOMOJO_API_URL/api/template" \
                    -H "Authorization: Bearer $token" \
                    -H "Content-Type: application/json" \
                    -d "{\"templateId\": \"$tinycore_id\", \"workspaceId\": \"$workspace_id\"}" 2>&1)

                local link_http_code=$(echo "$link_response" | grep "HTTP_CODE:" | cut -d: -f2)
                local link_body=$(echo "$link_response" | sed '/HTTP_CODE:/d')
                local link_id=$(echo "$link_body" | jq -r '.id' 2>/dev/null)

                if [ -n "$link_id" ] && [ "$link_id" != "null" ]; then
                    log_success "Workspace template created and linked: tinycore-workspace ($link_id)"
                else
                    log_warning "Template created ($tinycore_id) but link failed (HTTP $link_http_code): $(echo "$link_body" | jq -r '.message // .' 2>/dev/null)"
                fi
            else
                log_warning "Failed to create TinyCore workspace template: $(echo "$tinycore_response" | jq -r '.message // .title // "Unknown error"' 2>/dev/null)"
            fi
    fi

    log_success "TopoMojo templates configured for workspace"
}

# ============================================================
# CASTER FUNCTIONS
# ============================================================
# ============================================================
# CASTER FUNCTIONS
# ============================================================

upsert_caster_file() {
    local token="$1"
    local file_id="$2"
    local directory_id="$3"
    local file_name="$4"
    local file_content="$5"

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create or update Caster file: $file_name"
        return 0
    fi

    local actual_file_id=""
    local existing_files=$(curl -k -s -X GET "$CASTER_API_URL/directories/$directory_id/files" \
        -H "Authorization: Bearer $token" 2>/dev/null)

    actual_file_id=$(echo "$existing_files" | jq -r --arg file_name "$file_name" '.[]? | select(.name == $file_name) | .id' | head -1)

    if [ -z "$actual_file_id" ] || [ "$actual_file_id" = "null" ]; then
        local existing_file=$(curl -k -s -X GET "$CASTER_API_URL/files/$file_id" \
            -H "Authorization: Bearer $token" 2>/dev/null)
        actual_file_id=$(echo "$existing_file" | jq -r '.id // empty')
    fi

    local method="POST"
    local url="$CASTER_API_URL/files"
    local success_message="Created $file_name"
    local payload_file_id="$file_id"

    if [ -n "$actual_file_id" ] && [ "$actual_file_id" != "null" ]; then
        method="PUT"
        url="$CASTER_API_URL/files/$actual_file_id"
        payload_file_id="$actual_file_id"
        success_message="Updated $file_name"

        local lock_response=$(curl -k -s -w "\n%{http_code}" -X POST "$CASTER_API_URL/files/$actual_file_id/actions/lock" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{}")
        local lock_http_code=$(echo "$lock_response" | tail -1)
        local lock_body=$(echo "$lock_response" | sed '$d')

        if [ "$lock_http_code" != "200" ]; then
            log_error "Failed to lock $file_name (HTTP $lock_http_code): $lock_body"
            return 1
        fi
    fi

    local response=$(curl -k -s -w "\n%{http_code}" -X "$method" "$url" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "{
            \"id\": \"$payload_file_id\",
            \"directoryId\": \"$directory_id\",
            \"name\": \"$file_name\",
            \"content\": $(echo "$file_content" | jq -Rs .)
        }")

    local http_code=$(echo "$response" | tail -1)
    local body=$(echo "$response" | sed '$d')

    if [ "$method" = "PUT" ]; then
        curl -k -s -X POST "$CASTER_API_URL/files/$actual_file_id/actions/unlock" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{}" > /dev/null 2>&1 || true
    fi

    if [ "$http_code" = "200" ] || [ "$http_code" = "201" ]; then
        log_success "$success_message"
        return 0
    fi

    log_error "Failed to upsert $file_name (HTTP $http_code): $body"
    return 1
}

proxmox_vm_exists() {
    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" "qm status $1 >/dev/null 2>&1"
}

create_caster_project() {
    local project_name="$1"
    local project_id="$2"
    local directory_id="$3"
    local main_tf_id="$4"
    local variables_tf_id="$5"
    local tfvars_id="$6"
    local directory_name="${7:-Basic_Topology}"
    # main.tf to write instead of the two-VM Basic Topology one
    local main_tf_content="${8:-}"

    log_step "Creating Caster project: $project_name"

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[caster]}")

    # Check if project exists
    local existing_projects=$(curl -k -s -X GET "$CASTER_API_URL/projects" \
        -H "Authorization: Bearer $token" 2>/dev/null)
    local existing_id=$(echo "$existing_projects" | jq -r ".[] | select(.name == \"$project_name\") | .id" | head -1)

    if [ -n "$existing_id" ] && [ "$existing_id" != "null" ]; then
        log_success "Caster project already exists: $existing_id"
        project_id="$existing_id"

        # Check if THE SPECIFIC directory we want exists (by ID)
        local check_dir_response=$(curl -k -s -X GET "$CASTER_API_URL/directories/$directory_id" \
            -H "Authorization: Bearer $token" 2>/dev/null)

        if echo "$check_dir_response" | jq -e '.id' > /dev/null 2>&1; then
            log_success "Directory already exists: $directory_id"
            # Don't return - check if files exist and create them if needed
            local skip_dir_creation=true
        else
            log_info "Directory does not exist, creating..."
            local skip_dir_creation=false
        fi
    fi

    # Only create project if it doesn't exist
    if [ -z "$existing_id" ] || [ "$existing_id" = "null" ]; then
        if [ "$DRY_RUN" = "true" ]; then
            log_info "[DRY RUN] Would create Caster project: $project_name"
            return 0
        fi

        # Create project
        local project_response=$(curl -k -s -X POST "$CASTER_API_URL/projects" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{
                \"id\": \"$project_id\",
                \"name\": \"$project_name\",
                \"description\": \"Test project for Proxmox VMs\"
            }" 2>/dev/null)

        if ! echo "$project_response" | jq -e '.id' > /dev/null 2>&1; then
            log_error "Failed to create Caster project"
            return 1
        fi

        # Extract the actual project ID from the response (API generates its own ID)
        project_id=$(echo "$project_response" | jq -r '.id')
        log_success "Caster project created: $project_id"

        # Get fresh token (old token doesn't have project claims yet)
        token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[caster]}")

        # Wait for DB transaction to commit
        sleep 2
    fi

    # At this point, project_id is set (either from existing or newly created)
    # Get fresh token to ensure we have project permissions
    token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[caster]}")

    if [ "$DRY_RUN" = "true" ]; then
        [ "$skip_dir_creation" != "true" ] && log_info "[DRY RUN] Would create Caster directory: $directory_name"
        log_info "[DRY RUN] Would write main.tf, variables.tf and terraform.tfvars in $directory_name"
        return 0
    fi

    # Create directory if needed
    if [ "$skip_dir_creation" != "true" ]; then
        log_info "Creating directory with projectId: $project_id"

        local directory_payload="{\"id\": \"$directory_id\", \"projectId\": \"$project_id\", \"name\": \"$directory_name\", \"terraformVersion\": \"1.5.0\"}"
        local directory_response=$(curl -k -s -X POST "$CASTER_API_URL/directories" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "$directory_payload" 2>/dev/null)

        if ! echo "$directory_response" | jq -e '.id' > /dev/null 2>&1; then
            local error_msg=$(echo "$directory_response" | jq -r '.message // .title // .error // "Unknown error"' 2>/dev/null)
            log_warning "Failed to create directory: $error_msg"
            log_warning "Response: ${directory_response:0:200}"
            return 1
        fi

        log_success "Directory created: $directory_id"
    fi

    log_info "Creating/updating Terraform files in directory..."

    # Create main.tf
    if [ -z "$main_tf_content" ]; then
    main_tf_content='terraform {
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "0.106.0"
    }
    crucible = {
      source  = "cmu-sei/crucible"
      version = "~> 2.5"
    }
  }
}

provider "proxmox" {
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token
  insecure  = var.proxmox_insecure
}

provider "crucible" {
  username       = var.crucible_username
  password       = var.crucible_password
  auth_url       = var.crucible_auth_url
  token_url      = var.crucible_token_url
  client_id      = var.crucible_client_id
  client_secret  = var.crucible_client_secret
  client_scopes  = ["player", "player-vm"]
  vm_api_url     = var.vm_api_url
  player_api_url = var.player_api_url
  caster_api_url = var.caster_api_url
}

locals {
  generated_name_suffix = substr(replace(coalesce(var.view_id, var.username), "/[^A-Za-z0-9-]/", "-"), 0, 32)

  player_vm_team_ids = [
    for team_id in [var.admin, var.admin_user] : team_id
    if team_id != null && team_id != ""
  ]
}

resource "proxmox_virtual_environment_vm" "tinycore" {
  name      = "tinycore-caster-${local.generated_name_suffix}"
  node_name = "pve"

  clone {
    vm_id = 106
  }

  cpu {
    cores = 1
  }

  memory {
    dedicated = 512
  }
}

resource "proxmox_virtual_environment_vm" "puppy" {
  name      = "puppy-caster-${local.generated_name_suffix}"
  node_name = "pve"

  clone {
    vm_id = 103
  }

  cpu {
    cores = 1
  }

  memory {
    dedicated = 1024
  }
}

# Register VMs in Player VM API
resource "crucible_player_virtual_machine" "tinycore" {
  name       = proxmox_virtual_environment_vm.tinycore.name
  team_ids   = local.player_vm_team_ids
  user_id    = var.user_id
  embeddable = true

  proxmox_vm_info {
    id   = proxmox_virtual_environment_vm.tinycore.vm_id
    node = "pve"
  }
}

resource "crucible_player_virtual_machine" "puppy" {
  name       = proxmox_virtual_environment_vm.puppy.name
  team_ids   = local.player_vm_team_ids
  user_id    = var.user_id
  embeddable = true

  proxmox_vm_info {
    id   = proxmox_virtual_environment_vm.puppy.vm_id
    node = "pve"
  }
}'
    fi

    upsert_caster_file "$token" "$main_tf_id" "$directory_id" "main.tf" "$main_tf_content"

    # Create variables.tf
    local variables_tf_content='variable "admin" {
  description = "Player Admin team ID injected by Alloy from the cloned view team named Admin."
  type        = string
  default     = null
}

variable "admin_user" {
  description = "Player team ID injected by Alloy when the cloned view team name is Admin User."
  type        = string
  default     = null
}

variable "caster_api_url" {
  description = "Caster API URL"
  type        = string
}

variable "crucible_auth_url" {
  description = "Crucible auth URL"
  type        = string
}

variable "crucible_client_id" {
  description = "Crucible OAuth client ID"
  type        = string
  default     = "player.vm.admin"
}

variable "crucible_client_secret" {
  description = "Crucible OAuth client secret"
  type        = string
  sensitive   = true
  default     = ""
}

variable "crucible_password" {
  description = "Crucible password"
  type        = string
  sensitive   = true
}

variable "crucible_token_url" {
  description = "Crucible token URL"
  type        = string
}

variable "crucible_username" {
  description = "Crucible username"
  type        = string
}

variable "exercise_id" {
  description = "Deprecated Alloy/Caster event view ID compatibility variable."
  type        = string
  default     = null
}

variable "player_api_url" {
  description = "Player API URL"
  type        = string
}

variable "proxmox_api_token" {
  description = "Proxmox API token"
  type        = string
  sensitive   = true
}

variable "proxmox_endpoint" {
  description = "Proxmox API endpoint"
  type        = string
}

variable "proxmox_insecure" {
  description = "Skip TLS verification"
  type        = bool
  default     = true
}

variable "user_id" {
  description = "Alloy event user ID."
  type        = string
  default     = null
}

variable "username" {
  description = "Alloy event username."
  type        = string
  default     = "user"
}

variable "view_id" {
  description = "Alloy event Player view ID."
  type        = string
  default     = null
}

variable "vm_api_url" {
  description = "Player VM API URL"
  type        = string
}'

    upsert_caster_file "$token" "$variables_tf_id" "$directory_id" "variables.tf" "$variables_tf_content"

    # Create terraform.tfvars
    local tfvars_content="proxmox_endpoint = \"https://${PROXMOX_HOST}:8006\"
proxmox_api_token = \"${PROXMOX_API_TOKEN}\"
proxmox_insecure = true

crucible_username = \"${KEYCLOAK_USER}\"
crucible_password = \"${KEYCLOAK_PASSWORD}\"
crucible_auth_url = \"${TERRAFORM_KEYCLOAK_URL}\"
crucible_token_url = \"${TERRAFORM_KEYCLOAK_URL}/realms/crucible/protocol/openid-connect/token\"
crucible_client_id = \"player.vm.admin\"
crucible_client_secret = \"\"
vm_api_url = \"${TERRAFORM_VM_API_URL}\"
player_api_url = \"${TERRAFORM_PLAYER_API_URL}\"
caster_api_url = \"${TERRAFORM_CASTER_API_URL}\""

    upsert_caster_file "$token" "$tfvars_id" "$directory_id" "terraform.tfvars" "$tfvars_content"

    return 0
}

create_caster_project1() {
    create_caster_project \
        "Proxmox Test" \
        "${RESOURCE_IDS[caster_project1]}" \
        "${RESOURCE_IDS[caster_project1_dir]}" \
        "${RESOURCE_IDS[caster_project1_main_tf]}" \
        "${RESOURCE_IDS[caster_project1_variables_tf]}" \
        "${RESOURCE_IDS[caster_project1_tfvars]}"
}

# Routed topology for "Proxmox Test", in a directory of its own so Basic Topology
# keeps demonstrating what it does: two SDN vnets in the crucible zone, the
# router template on vmbr0 + both vnets, the desktop template on dmz and
# TinyCore on corp. The router hands out 10.10.1.x on dmz and 10.10.2.x on
# corp and routes between them. Needs the crucible SDN zone, which phase 1
# creates (setup_proxmox_sdn_zone).
caster_routed_topology_main_tf() {
    # The templates are the ones this script builds, whatever IDs it was given.
    sed -e "s/__ROUTER_ID__/$ROUTER_PROXMOX_ID/" -e "s/__DESKTOP_ID__/$DESKTOP_PROXMOX_ID/" \
        -e "s/__TINYCORE_ID__/$TINYCORE_PROXMOX_ID/" <<'TF'
terraform {
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "0.106.0"
    }
    crucible = {
      source  = "cmu-sei/crucible"
      version = "~> 2.5"
    }
  }
}

provider "proxmox" {
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token
  insecure  = var.proxmox_insecure
}

provider "crucible" {
  username       = var.crucible_username
  password       = var.crucible_password
  auth_url       = var.crucible_auth_url
  token_url      = var.crucible_token_url
  client_id      = var.crucible_client_id
  client_secret  = var.crucible_client_secret
  client_scopes  = ["player", "player-vm"]
  vm_api_url     = var.vm_api_url
  player_api_url = var.player_api_url
  caster_api_url = var.caster_api_url
}

locals {
  generated_name_suffix = substr(replace(coalesce(var.view_id, var.username), "/[^A-Za-z0-9-]/", "-"), 0, 32)

  player_vm_team_ids = [
    for team_id in [var.admin, var.admin_user] : team_id
    if team_id != null && team_id != ""
  ]

  # Router LAN order is the addressing: the Nth segment is the router's netN,
  # so 10.10.N.0/24. Always append.
  segments = ["dmz", "corp"]

  # Vnet IDs are at most 8 characters; derive stable ones per deployment.
  vnet_ids = {
    for segment in local.segments : segment => "v${substr(sha1("${local.generated_name_suffix}/${segment}"), 0, 7)}"
  }
}

# Applies the vnets' removal on destroy; every vnet depends on it.
resource "proxmox_sdn_applier" "finalizer" {
  on_create = false
}

resource "proxmox_sdn_vnet" "segment" {
  for_each = toset(local.segments)

  id    = local.vnet_ids[each.key]
  zone  = "crucible"
  alias = "routed-${each.key}"

  depends_on = [proxmox_sdn_applier.finalizer]
}

# Makes the vnets exist on the node before any VM attaches to them.
resource "proxmox_sdn_applier" "apply" {
  on_destroy = false

  lifecycle {
    replace_triggered_by = [proxmox_sdn_vnet.segment]
  }

  depends_on = [proxmox_sdn_vnet.segment]
}

resource "proxmox_virtual_environment_vm" "router" {
  name      = "router-routed-${local.generated_name_suffix}"
  node_name = "pve"

  clone {
    vm_id = __ROUTER_ID__
  }

  cpu {
    cores = 1
  }

  memory {
    dedicated = 256
  }

  agent {
    enabled = true
  }

  # net0: WAN. net1..n: the segments in order (10.10.1.x, 10.10.2.x, ...).
  network_device {
    bridge = "vmbr0"
  }

  dynamic "network_device" {
    for_each = local.segments

    content {
      bridge = proxmox_sdn_vnet.segment[network_device.value].id
    }
  }

  depends_on = [proxmox_sdn_applier.apply]
}

resource "proxmox_virtual_environment_vm" "desktop" {
  name      = "desktop-routed-${local.generated_name_suffix}"
  node_name = "pve"

  clone {
    vm_id = __DESKTOP_ID__
  }

  cpu {
    cores = 2
  }

  memory {
    dedicated = 1024
  }

  agent {
    enabled = true
  }

  vga {
    type      = "virtio"
    clipboard = "vnc"
  }

  network_device {
    bridge = proxmox_sdn_vnet.segment["dmz"].id
  }

  depends_on = [proxmox_sdn_applier.apply]
}

resource "proxmox_virtual_environment_vm" "tinycore" {
  name      = "tinycore-routed-${local.generated_name_suffix}"
  node_name = "pve"

  clone {
    vm_id = __TINYCORE_ID__
  }

  cpu {
    cores = 1
  }

  memory {
    dedicated = 512
  }

  network_device {
    bridge = proxmox_sdn_vnet.segment["corp"].id
  }

  depends_on = [proxmox_sdn_applier.apply]
}

# Register VMs in Player VM API
resource "crucible_player_virtual_machine" "router" {
  name       = proxmox_virtual_environment_vm.router.name
  team_ids   = local.player_vm_team_ids
  user_id    = var.user_id
  embeddable = true

  proxmox_vm_info {
    id   = proxmox_virtual_environment_vm.router.vm_id
    node = "pve"
  }
}

resource "crucible_player_virtual_machine" "desktop" {
  name       = proxmox_virtual_environment_vm.desktop.name
  team_ids   = local.player_vm_team_ids
  user_id    = var.user_id
  embeddable = true

  proxmox_vm_info {
    id   = proxmox_virtual_environment_vm.desktop.vm_id
    node = "pve"
  }
}

resource "crucible_player_virtual_machine" "tinycore" {
  name       = proxmox_virtual_environment_vm.tinycore.name
  team_ids   = local.player_vm_team_ids
  user_id    = var.user_id
  embeddable = true

  proxmox_vm_info {
    id   = proxmox_virtual_environment_vm.tinycore.vm_id
    node = "pve"
  }
}
TF
}

create_caster_project1_routed() {
    create_caster_project \
        "Proxmox Test" \
        "${RESOURCE_IDS[caster_project1]}" \
        "${RESOURCE_IDS[caster_project1_routed_dir]}" \
        "${RESOURCE_IDS[caster_project1_routed_main_tf]}" \
        "${RESOURCE_IDS[caster_project1_routed_variables_tf]}" \
        "${RESOURCE_IDS[caster_project1_routed_tfvars]}" \
        "Routed_Topology" \
        "$(caster_routed_topology_main_tf)"
}

create_caster_project2() {
    create_caster_project \
        "Proxmox Test with Alloy" \
        "${RESOURCE_IDS[caster_project2]}" \
        "${RESOURCE_IDS[caster_project2_dir]}" \
        "${RESOURCE_IDS[caster_project2_main_tf]}" \
        "${RESOURCE_IDS[caster_project2_variables_tf]}" \
        "${RESOURCE_IDS[caster_project2_tfvars]}"
}

# ============================================================
# PLAYER FUNCTIONS
# ============================================================

add_team_application_instance() {
    local team_id="$1"
    local application_id="$2"
    local display_order="$3"
    local token="$4"

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would add application $application_id to team $team_id"
        return 0
    fi

    local response=$(curl -k -s -w "\n%{http_code}" -X POST \
        "$PLAYER_API_URL/teams/$team_id/application-instances" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "{
            \"applicationId\": \"$application_id\",
            \"displayOrder\": $display_order
        }")

    local http_code=$(echo "$response" | tail -1)
    local body=$(echo "$response" | sed '$d')

    if [ "$http_code" = "200" ] || [ "$http_code" = "201" ]; then
        log_success "Added application instance ($application_id) to team"
        return 0
    elif [ "$http_code" = "409" ]; then
        log_success "Application instance already exists on team: $application_id"
        return 0
    else
        log_error "Failed to add application instance '$application_id' to team (HTTP $http_code): $body"
        return 1
    fi
}

create_player_view_template() {
    local view_name="Proxmox On-Demand Template"
    local view_id="${RESOURCE_IDS[player_view_template]}"

    log_step "Creating Player view template: $view_name"

    # Check if exists
    local existing_id=$(resource_exists "player-view" "$view_name")
    if [ -n "$existing_id" ]; then
        log_success "Player view template already exists: $existing_id"
        return 0
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create Player view template"
        return 0
    fi

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[player]}")

    # Create view
    local view_response=$(curl -k -s -X POST "$PLAYER_API_URL/views" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "{
            \"id\": \"$view_id\",
            \"name\": \"$view_name\",
            \"description\": \"Template view with VMs and Dashboard\",
            \"status\": \"Active\",
            \"createAdminTeam\": true
        }" 2>/dev/null)

    if echo "$view_response" | jq -e '.id' > /dev/null 2>&1; then
        log_success "Player view template created: $view_id"

        # Get Admin team ID
        local teams=$(curl -k -s -X GET "$PLAYER_API_URL/views/$view_id/teams" \
            -H "Authorization: Bearer $token" 2>/dev/null)
        local admin_team_id=$(echo "$teams" | jq -r '.[] | select(.name == "Admin") | .id' | head -1)

        # Add VM application (Player generates its own id)
        local vm_app_response=$(curl -k -s -X POST "$PLAYER_API_URL/views/$view_id/applications" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{
                \"viewId\": \"$view_id\",
                \"applicationTemplateId\": \"ace19f19-8916-4169-84de-ad00565d8456\"
            }" 2>/dev/null)
        local vm_app_id=$(echo "$vm_app_response" | jq -r '.id // empty')

        # Add Dashboard application
        # Template a4c361cc-b43f-4c44-99a7-7e2e2b3a9f88 should be configured in Player DB with URL:
        # http://localhost:4403/templates/{eventTemplateId}/view/{viewId}?theme={theme}
        # Alloy dynamically substitutes placeholders when creating views during event launch
        local dash_app_response=$(curl -k -s -X POST "$PLAYER_API_URL/views/$view_id/applications" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{
                \"viewId\": \"$view_id\",
                \"applicationTemplateId\": \"a4c361cc-b43f-4c44-99a7-7e2e2b3a9f88\"
            }" 2>/dev/null)
        local dash_app_id=$(echo "$dash_app_response" | jq -r '.id // empty')

        # Add applications to Admin team as application instances
        if [ -n "$admin_team_id" ] && [ "$admin_team_id" != "null" ]; then
            [ -n "$vm_app_id" ] && add_team_application_instance "$admin_team_id" "$vm_app_id" "0" "$token" || log_error "VM application not created for template view (response: $vm_app_response)"
            [ -n "$dash_app_id" ] && add_team_application_instance "$admin_team_id" "$dash_app_id" "1" "$token" || log_error "Dashboard application not created for template view (response: $dash_app_response)"
        else
            log_error "No Admin team found for template view; skipping application instances"
        fi

        # Mark as template
        curl -k -s -X PUT "$PLAYER_API_URL/views/$view_id" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{
                \"id\": \"$view_id\",
                \"name\": \"$view_name\",
                \"description\": \"Template view with VMs and Dashboard\",
                \"status\": \"Active\",
                \"isTemplate\": true,
                \"defaultTeamId\": \"$admin_team_id\"
            }" > /dev/null 2>&1

        log_success "Applications added to view template"
        return 0
    else
        log_error "Failed to create Player view template"
        return 1
    fi
}

create_player_view_live() {
    local view_name="Proxmox Demo"
    local view_id="${RESOURCE_IDS[player_view_live]}"

    log_step "Creating live Player view: $view_name"

    # Check if exists
    local existing_id=$(resource_exists "player-view" "$view_name")
    if [ -n "$existing_id" ]; then
        log_success "Player view already exists: $existing_id"
        [ "$DRY_RUN" = "true" ] && return 0
        # A VM added to the script since the view was made is registered too; ones already there return 409.
        local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[player]}")
        local admin_team_id=$(curl -k -s -X GET "$PLAYER_API_URL/views/$existing_id/teams" \
            -H "Authorization: Bearer $token" 2>/dev/null | jq -r '.[] | select(.name == "Admin") | .id' | head -1)
        register_player_vms "$admin_team_id" "$token" || log_warning "Not every VM is registered in $view_name"
        return 0
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create live Player view"
        return 0
    fi

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[player]}")

    # Create view
    local view_response=$(curl -k -s -X POST "$PLAYER_API_URL/views" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "{
            \"id\": \"$view_id\",
            \"name\": \"$view_name\",
            \"description\": \"Live view with running Proxmox VMs\",
            \"status\": \"Active\"
        }" 2>/dev/null)

    if echo "$view_response" | jq -e '.id' > /dev/null 2>&1; then
        log_success "Live Player view created: $view_id"

        # Get Admin team ID
        local teams=$(curl -k -s -X GET "$PLAYER_API_URL/views/$view_id/teams" \
            -H "Authorization: Bearer $token" 2>/dev/null)
        local admin_team_id=$(echo "$teams" | jq -r '.[] | select(.name == "Admin") | .id' | head -1)

        # Add Virtual Machines application to the view (Player generates its own id)
        local vm_app_response=$(curl -k -s -X POST "$PLAYER_API_URL/views/$view_id/applications" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{
                \"viewId\": \"$view_id\",
                \"applicationTemplateId\": \"ace19f19-8916-4169-84de-ad00565d8456\"
            }" 2>/dev/null)
        local vm_app_id=$(echo "$vm_app_response" | jq -r '.id // empty')

        # Add the VM application instance to the Admin team so VMs display
        if [ -n "$vm_app_id" ] && [ -n "$admin_team_id" ] && [ "$admin_team_id" != "null" ]; then
            add_team_application_instance "$admin_team_id" "$vm_app_id" "0" "$token"
        else
            log_error "Could not create VM application for live view (response: $vm_app_response)"
        fi

        # Register VMs to the Admin team
        if register_player_vms "$admin_team_id" "$token"; then
            log_success "VMs registered to live view"
        else
            log_warning "Not every VM is registered in $view_name"
        fi
        return 0
    else
        log_error "Failed to create live Player view"
        return 1
    fi
}

register_player_vm() {
    local vm_uuid="$1"
    local vm_name="$2"
    local proxmox_id="$3"
    local admin_team_id="$4"
    local token="$5"

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would register Player VM: $vm_name (Proxmox $proxmox_id)"
        return 0
    fi

    # The template steps leave another VM at the ID alone, so it must not be registered as ours either: that would put
    # its console and power controls on the Admin team. A failed check skips the VM too.
    local actual
    actual=$(ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" \
        "qm config $proxmox_id 2>/dev/null | sed -n 's/^name: //p'" 2>/dev/null) || actual=""
    if [ "$actual" != "$vm_name" ]; then
        log_warning "Not registering $vm_name: Proxmox VM $proxmox_id is ${actual:-missing or unreadable}"
        return 1
    fi

    local response=$(curl -k -s -w "\n%{http_code}" -X POST "$VM_API_URL/vms" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "{
            \"id\": \"$vm_uuid\",
            \"name\": \"$vm_name\",
            \"teamIds\": [\"$admin_team_id\"],
            \"proxmoxVmInfo\": {
                \"id\": $proxmox_id,
                \"node\": \"$PROXMOX_NODE\"
            }
        }")

    local http_code=$(echo "$response" | tail -1)
    local body=$(echo "$response" | sed '$d')

    if [ "$http_code" = "200" ] || [ "$http_code" = "201" ]; then
        log_success "Registered VM: $vm_name (Proxmox ID $proxmox_id)"
        return 0
    # Player VM API answers an existing id with 403 "Vm already exists", not 409.
    elif [ "$http_code" = "409" ] || { [ "$http_code" = "403" ] && [ "$(echo "$body" | jq -r '.title // empty' 2>/dev/null)" = "Vm already exists" ]; }; then
        log_success "VM already registered: $vm_name"
        return 0
    else
        log_error "Failed to register VM '$vm_name' (HTTP $http_code): $body"
        return 1
    fi
}

register_player_vms() {
    local admin_team_id="$1"
    local token="$2"

    log_step "Registering VMs in Player VM API..."

    if [ -z "$admin_team_id" ] || [ "$admin_team_id" = "null" ]; then
        log_error "No Admin team ID provided; cannot register VMs"
        return 1
    fi

    local failures=0
    register_player_vm "${RESOURCE_IDS[puppy_vm]}" "puppy-test" "$PUPPY_PROXMOX_ID" "$admin_team_id" "$token" || failures=$((failures + 1))
    register_player_vm "${RESOURCE_IDS[alpine_vm]}" "alpine-linux-template" "$ALPINE_PROXMOX_ID" "$admin_team_id" "$token" || failures=$((failures + 1))
    register_player_vm "${RESOURCE_IDS[tinycore_vm]}" "tinycore-linux-template" "$TINYCORE_PROXMOX_ID" "$admin_team_id" "$token" || failures=$((failures + 1))
    # The desktop is the one test VM whose console resizes and shares the clipboard (see create_desktop_template).
    register_player_vm "${RESOURCE_IDS[desktop_vm]}" "debian-desktop-template" "$DESKTOP_PROXMOX_ID" "$admin_team_id" "$token" || failures=$((failures + 1))

    if [ "$failures" -gt 0 ]; then
        log_error "$failures VM(s) failed to register"
        return 1
    fi

    log_success "4 VMs registered"
}

# ============================================================
# ALLOY FUNCTIONS
# ============================================================

create_alloy_event_no_caster() {
    local event_name="Alloy Event (No Caster)"
    local event_id="${RESOURCE_IDS[alloy_event_no_caster]}"
    local player_view_id="${RESOURCE_IDS[player_view_template]}"

    log_step "Creating Alloy event (view only): $event_name"

    # Check if exists
    local existing_id=$(resource_exists "alloy-event" "$event_name")
    if [ -n "$existing_id" ]; then
        log_success "Alloy event already exists: $existing_id"
        return 0
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create Alloy event (no Caster)"
        return 0
    fi

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[alloy]}")

    local event_response=$(curl -k -s -X POST "$ALLOY_API_URL/eventtemplates" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "{
            \"id\": \"$event_id\",
            \"name\": \"$event_name\",
            \"description\": \"Simple event template with Player view only\",
            \"viewId\": \"$player_view_id\",
            \"durationHours\": 4,
            \"useDynamicHost\": false,
            \"isPublished\": true
        }" 2>/dev/null)

    if echo "$event_response" | jq -e '.id' > /dev/null 2>&1; then
        log_success "Alloy event created (no Caster): $event_id"
        return 0
    else
        log_error "Failed to create Alloy event"
        return 1
    fi
}

create_alloy_event_with_caster() {
    local event_name="Proxmox Test Event"
    local event_id="${RESOURCE_IDS[alloy_event_with_caster]}"
    local player_view_id="${RESOURCE_IDS[player_view_template]}"
    local caster_dir_id="${RESOURCE_IDS[caster_project2_dir]}"

    log_step "Creating Alloy event (with Caster): $event_name"

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[alloy]}")

    # Find ALL events with this name (there might be duplicates)
    local all_events=$(curl -k -s "$ALLOY_API_URL/eventtemplates" \
        -H "Authorization: Bearer $token" 2>/dev/null)
    local matching_events=$(echo "$all_events" | jq -r ".[] | select(.name == \"$event_name\") | .id + \" \" + .directoryId")

    local has_correct=false
    local ids_to_delete=""

    while IFS=' ' read -r id dir_id; do
        if [ "$dir_id" = "$caster_dir_id" ]; then
            has_correct=true
            log_success "Alloy event already exists with correct directory: $id"
        else
            ids_to_delete="$ids_to_delete $id"
        fi
    done <<< "$matching_events"

    if [ "$DRY_RUN" = "true" ]; then
        [ -n "$(echo $ids_to_delete)" ] && log_info "[DRY RUN] Would delete Alloy events with the wrong directory: $(echo $ids_to_delete)"
        [ "$has_correct" = "true" ] && log_info "[DRY RUN] Alloy event (with Caster) already exists" || log_info "[DRY RUN] Would create Alloy event (with Caster)"
        return 0
    fi

    # If we have the correct one, we're done
    if [ "$has_correct" = "true" ]; then
        # Delete any duplicates with wrong directory
        for id in $ids_to_delete; do
            if [ -n "$id" ]; then
                log_info "Deleting duplicate with wrong directory: $id"
                curl -k -s -X DELETE "$ALLOY_API_URL/eventtemplates/$id" \
                    -H "Authorization: Bearer $token" > /dev/null 2>&1
            fi
        done
        return 0
    fi

    # Delete all existing events with this name (all have wrong directory)
    for id in $ids_to_delete; do
        if [ -n "$id" ]; then
            log_info "Deleting event with wrong directory: $id"
            curl -k -s -X DELETE "$ALLOY_API_URL/eventtemplates/$id" \
                -H "Authorization: Bearer $token" > /dev/null 2>&1
        fi
    done

    # Token already fetched above
    # Try with id first (if API supports it), otherwise API will generate one
    local event_response=$(curl -k -s -X POST "$ALLOY_API_URL/eventtemplates" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "{
            \"id\": \"$event_id\",
            \"name\": \"$event_name\",
            \"description\": \"Event template linking Caster directory and Player view\",
            \"directoryId\": \"$caster_dir_id\",
            \"viewId\": \"$player_view_id\",
            \"durationHours\": 4,
            \"useDynamicHost\": false,
            \"isPublished\": true
        }" 2>/dev/null)

    # If failed, check error and maybe retry without id
    if ! echo "$event_response" | jq -e '.id' > /dev/null 2>&1; then
        log_warning "Failed with specified ID, trying without ID..."
        event_response=$(curl -k -s -X POST "$ALLOY_API_URL/eventtemplates" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "{
                \"name\": \"$event_name\",
                \"description\": \"Event template linking Caster directory and Player view\",
                \"directoryId\": \"$caster_dir_id\",
                \"viewId\": \"$player_view_id\",
                \"durationHours\": 4,
                \"useDynamicHost\": false,
                \"isPublished\": true
            }" 2>/dev/null)
    fi

    if echo "$event_response" | jq -e '.id' > /dev/null 2>&1; then
        local created_id=$(echo "$event_response" | jq -r '.id')
        log_success "Alloy event created (with Caster): $created_id"
        return 0
    else
        log_error "Failed to create Alloy event with Caster"
        log_error "Response: ${event_response:0:300}"
        return 1
    fi
}

create_alloy_event_task_grading() {
    local event_name="Moodle Task Grading Test Event"
    local event_id="${RESOURCE_IDS[alloy_event_task_grading]}"
    local player_view_id="${RESOURCE_IDS[player_view_template]}"
    local caster_dir_id="${RESOURCE_IDS[caster_project2_dir]}"

    log_step "Creating Alloy event (Steamfitter task grading): $event_name"

    local alloy_token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[alloy]}")
    local steamfitter_token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[steamfitter]}")
    local scenario_template_id=$(curl -k -s -X GET "$STEAMFITTER_API_URL/scenarioTemplates" \
        -H "Authorization: Bearer $steamfitter_token" 2>/dev/null \
        | jq -r '.[]? | select(.name == "Moodle Task Grading Test Scenario") | .id' | head -1)

    if [ -z "$scenario_template_id" ] || [ "$scenario_template_id" = "null" ]; then
        log_error "Steamfitter scenario template not found; cannot create task-grading Alloy event"
        return 1
    fi

    local existing=$(curl -k -s -X GET "$ALLOY_API_URL/eventtemplates" \
        -H "Authorization: Bearer $alloy_token" 2>/dev/null \
        | jq -r --arg name "$event_name" '.[]? | select(.name == $name) | .id' | head -1)

    local payload=$(jq -n \
        --arg id "$event_id" \
        --arg name "$event_name" \
        --arg directoryId "$caster_dir_id" \
        --arg viewId "$player_view_id" \
        --arg scenarioTemplateId "$scenario_template_id" \
        '{
            id: $id,
            name: $name,
            description: "Event template for Moodle Crucible task grading coverage.",
            directoryId: $directoryId,
            viewId: $viewId,
            scenarioTemplateId: $scenarioTemplateId,
            durationHours: 2,
            useDynamicHost: false,
            isPublished: true
        }')

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create/update Alloy task-grading event"
        return 0
    fi

    local method="POST"
    local url="$ALLOY_API_URL/eventtemplates"
    if [ -n "$existing" ] && [ "$existing" != "null" ]; then
        method="PUT"
        url="$ALLOY_API_URL/eventtemplates/$existing"
        payload=$(echo "$payload" | jq --arg id "$existing" '.id = $id')
    fi

    local response=$(curl -k -s -w "\n%{http_code}" -X "$method" "$url" \
        -H "Authorization: Bearer $alloy_token" \
        -H "Content-Type: application/json" \
        -d "$payload")
    local http_code=$(echo "$response" | tail -1)
    local body=$(echo "$response" | sed '$d')

    if [ "$http_code" = "200" ] || [ "$http_code" = "201" ]; then
        local created_id=$(echo "$body" | jq -r '.id // empty')
        log_success "Alloy task-grading event ready: ${created_id:-$existing}"
        return 0
    fi

    log_error "Failed to create/update Alloy task-grading event (HTTP $http_code): ${body:0:300}"
    return 1
}

# ============================================================
# STEAMFITTER FUNCTIONS
# ============================================================

create_steamfitter_task_if_missing() {
    local token="$1"
    local scenario_template_id="$2"
    local existing_tasks="$3"
    local task_name="$4"
    local task_description="$5"
    local expected_output="$6"
    local score="$7"
    local command_output="${8:-$expected_output}"

    local existing_id=$(echo "$existing_tasks" | jq -r --arg name "$task_name" '.[]? | select(.name == $name) | .id' | head -1)
    if [ -n "$existing_id" ] && [ "$existing_id" != "null" ]; then
        log_success "Steamfitter task already exists: $task_name"
        return 0
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create Steamfitter task: $task_name"
        return 0
    fi

    local payload=$(jq -n \
        --arg name "$task_name" \
        --arg description "$task_description" \
        --arg scenarioTemplateId "$scenario_template_id" \
        --arg expectedOutput "$expected_output" \
        --arg commandOutput "$command_output" \
        --argjson score "$score" \
        '{
            name: $name,
            description: $description,
            scenarioTemplateId: $scenarioTemplateId,
            action: "guest_process_run",
            vmMask: "",
            vmList: [],
            apiUrl: "player-vm",
            actionParameters: {
                CommandText: "sh",
                CommandArgs: ("-lc \"printf %s " + $commandOutput + "\""),
                Username: "root",
                Password: "password"
            },
            expectedOutput: $expectedOutput,
            expirationSeconds: 30,
            delaySeconds: 0,
            intervalSeconds: 0,
            iterations: 1,
            iterationTermination: "IterationCount",
            currentIteration: 0,
            triggerCondition: "Manual",
            score: $score,
            userExecutable: true,
            repeatable: true,
            executable: true
        }')

    local response=$(curl -k -s -w "\n%{http_code}" -X POST "$STEAMFITTER_API_URL/Tasks" \
        -H "Authorization: Bearer $token" \
        -H "Content-Type: application/json" \
        -d "$payload")
    local http_code=$(echo "$response" | tail -1)
    local body=$(echo "$response" | sed '$d')

    if [ "$http_code" = "200" ] || [ "$http_code" = "201" ]; then
        log_success "Created Steamfitter task: $task_name"
        return 0
    fi

    log_error "Failed to create Steamfitter task $task_name (HTTP $http_code): ${body:0:300}"
    return 1
}

create_steamfitter_grading_tasks() {
    local template_name="Moodle Task Grading Test Scenario"

    log_step "Creating default Steamfitter tasks for Moodle grading tests"

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[steamfitter]}")
    if [ -z "$token" ]; then
        log_error "Failed to get Steamfitter token"
        return 1
    fi

    local templates=$(curl -k -s -X GET "$STEAMFITTER_API_URL/scenarioTemplates" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
    local scenario_template_id=$(echo "$templates" | jq -r --arg name "$template_name" '.[]? | select(.name == $name) | .id' | head -1)

    if [ -z "$scenario_template_id" ] || [ "$scenario_template_id" = "null" ]; then
        if [ "$DRY_RUN" = "true" ]; then
            log_info "[DRY RUN] Would create Steamfitter scenario template: $template_name"
            return 0
        fi

        local template_payload=$(jq -n \
            --arg name "$template_name" \
            '{
                name: $name,
                description: "Default scenario template for Moodle Crucible task grading tests.",
                durationHours: 2,
                vmCredentials: []
            }')
        local response=$(curl -k -s -w "\n%{http_code}" -X POST "$STEAMFITTER_API_URL/scenarioTemplates" \
            -H "Authorization: Bearer $token" \
            -H "Content-Type: application/json" \
            -d "$template_payload")
        local http_code=$(echo "$response" | tail -1)
        local body=$(echo "$response" | sed '$d')

        if [ "$http_code" != "200" ] && [ "$http_code" != "201" ]; then
            log_error "Failed to create Steamfitter scenario template (HTTP $http_code): ${body:0:300}"
            return 1
        fi

        scenario_template_id=$(echo "$body" | jq -r '.id')
        log_success "Created Steamfitter scenario template: $scenario_template_id"
    else
        log_success "Steamfitter scenario template already exists: $scenario_template_id"
    fi

    local existing_tasks=$(curl -k -s -X GET "$STEAMFITTER_API_URL/scenarioTemplates/$scenario_template_id/Tasks" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")

    create_steamfitter_task_if_missing "$token" "$scenario_template_id" "$existing_tasks" \
        "Moodle grading complete" \
        "Deterministic passing task for full-credit Moodle grading checks." \
        "MOODLE_TASK_COMPLETE" \
        50 || return 1

    create_steamfitter_task_if_missing "$token" "$scenario_template_id" "$existing_tasks" \
        "Moodle grading partial" \
        "Second passing task used with incomplete result sets for partial-credit checks." \
        "MOODLE_TASK_PARTIAL" \
        25 || return 1

    create_steamfitter_task_if_missing "$token" "$scenario_template_id" "$existing_tasks" \
        "Moodle grading expected failure" \
        "Deterministic task with mismatched output for failed-result grading checks." \
        "MOODLE_TASK_EXPECTED_FAILURE" \
        25 \
        "MOODLE_TASK_ACTUAL_FAILURE" || return 1

    log_success "Steamfitter Moodle grading tasks ready"
}

# ============================================================
# MOODLE FUNCTIONS
# ============================================================

create_moodle_task_grading_lab() {
    local course_id="${MOODLE_TASK_GRADING_COURSE_ID:-2}"
    local section_num="${MOODLE_TASK_GRADING_SECTION:-1}"
    local event_template_id="${RESOURCE_IDS[alloy_event_task_grading]}"

    log_step "Creating Moodle Crucible lab for task grading tests"

    if ! docker ps --format '{{.Names}}' | grep -qx moodle52; then
        log_error "Moodle container is not running; cannot create Moodle task-grading lab"
        return 1
    fi

    local steamfitter_token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[steamfitter]}")
    local scenario_template_id=$(curl -k -s -X GET "$STEAMFITTER_API_URL/scenarioTemplates" \
        -H "Authorization: Bearer $steamfitter_token" 2>/dev/null \
        | jq -r '.[]? | select(.name == "Moodle Task Grading Test Scenario") | .id' | head -1)

    if [ -z "$scenario_template_id" ] || [ "$scenario_template_id" = "null" ]; then
        log_error "Steamfitter scenario template not found; cannot create Moodle task-grading lab"
        return 1
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create Moodle Crucible task-grading lab"
        return 0
    fi

    docker exec -i moodle52 php <<PHP
<?php
define('CLI_SCRIPT', true);
require_once('/var/www/html/config.php');
require_once(\$CFG->dirroot . '/course/modlib.php');
require_once(\$CFG->dirroot . '/course/lib.php');
require_once(\$CFG->dirroot . '/mod/crucible/lib.php');
require_once(\$CFG->dirroot . '/mod/crucible/locallib.php');

global \$DB, \$USER;
\$USER = get_admin();

\$courseid = (int)'$course_id';
\$sectionnum = (int)'$section_num';
\$eventtemplateid = '$event_template_id';
\$scenariotemplateid = '$scenario_template_id';
\$name = 'Moodle Task Grading Test Event';

\$course = \$DB->get_record('course', ['id' => \$courseid], '*', MUST_EXIST);
\$module = \$DB->get_record('modules', ['name' => 'crucible'], '*', MUST_EXIST);
\$crucible = \$DB->get_record('crucible', ['eventtemplateid' => \$eventtemplateid]);

if (\$crucible) {
    \$cm = get_coursemodule_from_instance('crucible', \$crucible->id, \$courseid, false, MUST_EXIST);
    echo "Crucible Moodle activity already exists: crucibleid={\$crucible->id} cmid={\$cm->id}\n";
} else {
    \$moduleinfo = new stdClass();
    \$moduleinfo->modulename = 'crucible';
    \$moduleinfo->modname = 'crucible';
    \$moduleinfo->module = \$module->id;
    \$moduleinfo->course = \$courseid;
    \$moduleinfo->section = \$sectionnum;
    \$moduleinfo->visible = 1;
    \$moduleinfo->visibleoncoursepage = 1;
    \$moduleinfo->name = \$name;
    \$moduleinfo->intro = '<p>Crucible Moodle task grading test lab using Steamfitter scenario template ' . \$scenariotemplateid . '.</p>';
    \$moduleinfo->introformat = FORMAT_HTML;
    \$moduleinfo->showdescription = 0;
    \$moduleinfo->eventtemplateid = \$eventtemplateid;
    \$moduleinfo->vmapp = 1;
    \$moduleinfo->clock = 1;
    \$moduleinfo->extendevent = 1;
    \$moduleinfo->allowstudentinvites = 1;
    \$moduleinfo->extendinterval = 30;
    \$moduleinfo->timeopen = 0;
    \$moduleinfo->timeclose = 0;
    \$moduleinfo->grade = 100;
    \$moduleinfo->grademethod = 1;
    \$moduleinfo->contentlicense = 'unknown';
    \$moduleinfo->showcontentlicense = 0;
    \$moduleinfo->completion = COMPLETION_TRACKING_NONE;
    \$moduleinfo->availabilityconditionsjson = json_encode(['op' => '&', 'c' => [], 'showc' => []]);
    \$moduleinfo->groupmode = 0;
    \$moduleinfo->groupingid = 0;

    \$created = add_moduleinfo(\$moduleinfo, \$course);
    \$cm = get_coursemodule_from_id('crucible', \$created->coursemodule, \$courseid, false, MUST_EXIST);
    \$crucible = \$DB->get_record('crucible', ['id' => \$cm->instance], '*', MUST_EXIST);
    echo "Created Crucible Moodle activity: crucibleid={\$crucible->id} cmid={\$cm->id}\n";
}

\$auth = setup_system();
\$tasks = \$auth ? get_scenariotemplatetasks(\$auth, \$scenariotemplateid) : null;
if (!is_array(\$tasks) || empty(\$tasks)) {
    echo "No Steamfitter tasks returned for scenario template {\$scenariotemplateid}\n";
    exit(2);
}

\$upserted = 0;
foreach (\$tasks as \$task) {
    if (empty(\$task->id)) {
        continue;
    }
    \$record = \$DB->get_record_sql(
        'SELECT * FROM {crucible_tasks} WHERE crucibleid = :crucibleid AND ' . \$DB->sql_compare_text('dispatchtaskid') . ' = ' . \$DB->sql_compare_text(':dispatchtaskid'),
        ['crucibleid' => \$crucible->id, 'dispatchtaskid' => \$task->id]
    );

    \$data = new stdClass();
    \$data->crucibleid = \$crucible->id;
    \$data->scenariotemplateid = \$scenariotemplateid;
    \$data->dispatchtaskid = \$task->id;
    \$data->name = \$task->name ?? '';
    \$data->description = \$task->description ?? '';
    \$data->visible = 1;
    \$data->gradable = 1;
    \$data->multiple = 0;
    \$data->points = isset(\$task->score) ? (int)\$task->score : 0;

    if (\$record) {
        \$data->id = \$record->id;
        \$DB->update_record('crucible_tasks', \$data);
    } else {
        \$DB->insert_record('crucible_tasks', \$data);
    }
    \$upserted++;
}

rebuild_course_cache(\$courseid, true);
echo "Upserted {\$upserted} Moodle Crucible task definition rows\n";
echo "Activity URL: http://localhost:8082/mod/crucible/view.php?id={\$cm->id}\n";
PHP
}

# ============================================================
# CLEANUP FUNCTIONS (API-ONLY)
# ============================================================

cleanup_player_resources() {
    log_step "Cleaning Player resources..."

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[player]}")
    if [ -z "$token" ]; then
        log_error "Failed to get Player token"
        return 1
    fi

    # Get all views matching pattern
    local all_views=$(curl -k -s -X GET "$PLAYER_API_URL/views" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")

    local view_ids=$(echo "$all_views" | jq -r '.[] | select(.name | startswith("Proxmox")) | .id')

    local count=0
    for view_id in $view_ids; do
        if [ -n "$view_id" ]; then
            if [ "$DRY_RUN" = "true" ]; then
                log_info "[DRY RUN] Would delete Player view: $view_id"
            else
                curl -k -s -X DELETE "$PLAYER_API_URL/views/$view_id" \
                    -H "Authorization: Bearer $token" > /dev/null
            fi
            count=$((count + 1))
        fi
    done

    # Get all VMs matching pattern
    local all_vms=$(curl -k -s -X GET "$VM_API_URL/vms" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")

    local vm_ids=$(echo "$all_vms" | jq -r '.[] | select(.name | test("puppy|alpine|tinycore")) | .id')

    for vm_id in $vm_ids; do
        if [ -n "$vm_id" ]; then
            if [ "$DRY_RUN" = "true" ]; then
                log_info "[DRY RUN] Would delete Player VM: $vm_id"
            else
                curl -k -s -X DELETE "$VM_API_URL/vms/$vm_id" \
                    -H "Authorization: Bearer $token" > /dev/null
            fi
            count=$((count + 1))
        fi
    done

    log_success "Cleaned $count Player resources"
}

cleanup_caster_resources() {
    log_step "Cleaning Caster resources..."

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[caster]}")
    if [ -z "$token" ]; then
        log_error "Failed to get Caster token"
        return 1
    fi

    local all_projects=$(curl -k -s -X GET "$CASTER_API_URL/projects" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")

    local project_ids=$(echo "$all_projects" | jq -r '.[] | select(.name | startswith("Proxmox Test")) | .id')

    local count=0
    for project_id in $project_ids; do
        if [ -n "$project_id" ]; then
            if [ "$DRY_RUN" = "true" ]; then
                log_info "[DRY RUN] Would delete Caster project: $project_id"
            else
                curl -k -s -X DELETE "$CASTER_API_URL/projects/$project_id" \
                    -H "Authorization: Bearer $token" > /dev/null
            fi
            count=$((count + 1))
        fi
    done

    log_success "Cleaned $count Caster resources"
}

cleanup_alloy_resources() {
    log_step "Cleaning Alloy resources..."

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[alloy]}")
    if [ -z "$token" ]; then
        log_error "Failed to get Alloy token"
        return 1
    fi

    local all_templates=$(curl -k -s -X GET "$ALLOY_API_URL/eventtemplates" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")

    local template_ids=$(echo "$all_templates" | jq -r '.[] | select(.name | test("Proxmox Test Event|Alloy Event")) | .id')

    local count=0
    for template_id in $template_ids; do
        if [ -n "$template_id" ]; then
            if [ "$DRY_RUN" = "true" ]; then
                log_info "[DRY RUN] Would delete Alloy event: $template_id"
            else
                curl -k -s -X DELETE "$ALLOY_API_URL/eventtemplates/$template_id" \
                    -H "Authorization: Bearer $token" > /dev/null
            fi
            count=$((count + 1))
        fi
    done

    log_success "Cleaned $count Alloy resources"
}

cleanup_topomojo_resources() {
    log_step "Cleaning TopoMojo resources..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would delete the TopoMojo test resources"
        return 0
    fi

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[topomojo]}")
    if [ -z "$token" ]; then
        log_error "Failed to get TopoMojo token"
        return 1
    fi

    # Delete all workspaces
    local all_workspaces=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/workspaces" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")

    local workspace_ids=$(echo "$all_workspaces" | jq -r '.[] | select(.name | test("Test Workspace|Moodle Test")) | .id')

    local count=0
    for workspace_id in $workspace_ids; do
        if [ -n "$workspace_id" ]; then
            curl -k -s -X DELETE "$TOPOMOJO_API_URL/api/workspace/$workspace_id" \
                -H "Authorization: Bearer $token" > /dev/null 2>&1
            count=$((count + 1))
        fi
    done

    log_info "Deleted $count workspaces"

    # Clean all templates (global and workspace-specific)
    local all_templates=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/templates" \
        -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")

    # Show what templates exist
    local all_template_names=$(echo "$all_templates" | jq -r '.[].name' 2>/dev/null)
    if [ -n "$all_template_names" ]; then
        log_info "Found templates: $(echo "$all_template_names" | tr '\n' ', ' | sed 's/,$//')"
    fi

    local template_ids=$(echo "$all_templates" | jq -r '.[] | select(.name | test("tinycore|alpine|puppy"; "i")) | .id')

    local template_count=0
    for template_id in $template_ids; do
        if [ -n "$template_id" ]; then
            local del_response=$(curl -k -s -w "\nHTTP_CODE:%{http_code}" -X DELETE "$TOPOMOJO_API_URL/api/template/$template_id" \
                -H "Authorization: Bearer $token" 2>&1)
            local del_code=$(echo "$del_response" | grep "HTTP_CODE:" | cut -d: -f2)

            if [ "$del_code" = "204" ] || [ "$del_code" = "200" ]; then
                template_count=$((template_count + 1))
            else
                log_warning "Failed to delete template $template_id (HTTP $del_code)"
            fi
        fi
    done

    log_success "Cleaned $count workspaces and $template_count templates"
}

cleanup_all() {
    print_section "Cleaning All Resources"

    cleanup_alloy_resources || log_warning "Alloy cleanup had errors"
    cleanup_player_resources || log_warning "Player cleanup had errors"
    cleanup_caster_resources || log_warning "Caster cleanup had errors"
    cleanup_topomojo_resources || log_warning "TopoMojo cleanup had errors"

    log_success "All resources cleaned"
}

# Remove Proxmox VMs. Scope:
#   managed (default) - only Crucible/TopoMojo-owned VMs: TopoMojo gamespace
#                       clones (PVE name contains "--", the "#" isolation
#                       separator, since "#" is illegal in Proxmox names) and
#                       the setup script's own base VMs, by known ID.
#   all               - every non-template VM on the host (destructive; intended
#                       only for a dedicated Crucible dev box).
cleanup_proxmox_vms() {
    local scope="${1:-managed}"
    print_section "Cleaning Proxmox VMs and Templates"

    if [ -z "$PROXMOX_HOST" ]; then
        log_error "PROXMOX_HOST not set"
        return 1
    fi

    # Base VMs/templates the setup script itself creates, by ID.
    local crucible_ids="102 103 104 105 106 9001 9002 9003 ${PUPPY_PROXMOX_ID} ${ALPINE_PROXMOX_ID} ${TINYCORE_PROXMOX_ID} ${DESKTOP_PROXMOX_ID} ${ROUTER_PROXMOX_ID}"

    if [ "$scope" = "all" ]; then
        log_step "Stopping and removing ALL non-template VMs..."
    else
        log_step "Stopping and removing Crucible/TopoMojo-managed VMs..."
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" \
        "SCOPE='$scope' CRUCIBLE_IDS='$crucible_ids' bash -s" << 'CLEANVMS'
set -e

# Decide whether a given VM is in scope for deletion.
should_delete() {
    local vmid="$1" name="$2"
    if [ "$SCOPE" = "all" ]; then return 0; fi
    # TopoMojo gamespace clone (name "<template>--<isolationTag>").
    if printf '%s' "$name" | grep -q -- '--'; then return 0; fi
    # One of the setup script's own base VMs.
    if printf ' %s ' "$CRUCIBLE_IDS" | grep -qw "$vmid"; then return 0; fi
    return 1
}

for vmid in $(qm list | tail -n +2 | awk '{print $1}'); do
    # Templates are handled by ID below; never destroy them here.
    if qm config "$vmid" | grep -q "^template: 1"; then continue; fi
    name=$(qm config "$vmid" | awk -F': ' '/^name:/ {print $2; exit}')
    if should_delete "$vmid" "$name"; then
        echo "Deleting VM $vmid ($name)..."
        qm stop "$vmid" 2>/dev/null || true
        qm destroy "$vmid" --purge 1 || true
    else
        echo "Skipping unmanaged VM $vmid ($name)"
    fi
done
CLEANVMS

    log_step "Removing Crucible VM templates (105, 106, 9001, 9002, 9003)..."
    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << 'CLEANTEMPLATES'
set -e

for vmid in 105 106 9001 9002 9003; do
    if qm status $vmid >/dev/null 2>&1; then
        echo "Removing template VM $vmid..."
        qm destroy $vmid || true
    fi
done
CLEANTEMPLATES

    log_success "Proxmox VMs and templates cleaned"
}

# ============================================================
# PHASE ORCHESTRATION
# ============================================================

# The SDN zone the Caster demo topologies create their networks (vnets) in. A zone is
# shared range infrastructure, like a vSphere distributed switch: each deployment adds
# and removes its own vnets in it, but nothing creates the zone itself. The Terraform
# names it literally ("crucible"), so this name must match.
readonly PROXMOX_SDN_ZONE="crucible"

setup_proxmox_sdn_zone() {
    log_step "Setting up SDN zone '$PROXMOX_SDN_ZONE' for exercise networks..."

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would create SDN zone '$PROXMOX_SDN_ZONE' (simple, pve IPAM) if missing"
        return 0
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << SDNEOF
set -e

# SDN writes its networks to /etc/network/interfaces.d/sdn, which only takes effect
# when the main interfaces file sources that directory (the default since PVE 8).
if ! grep -qE '^\s*source\s+/etc/network/interfaces\.d/' /etc/network/interfaces; then
    echo "source /etc/network/interfaces.d/*" >> /etc/network/interfaces
    echo "✓ /etc/network/interfaces now sources interfaces.d"
fi

if pvesh get /cluster/sdn/zones/$PROXMOX_SDN_ZONE >/dev/null 2>&1; then
    echo "✓ SDN zone $PROXMOX_SDN_ZONE already exists"
else
    pvesh create /cluster/sdn/zones --zone $PROXMOX_SDN_ZONE --type simple --ipam pve
    # Pending SDN changes do nothing until applied cluster-wide
    pvesh set /cluster/sdn
    echo "✓ Created and applied SDN zone $PROXMOX_SDN_ZONE"
fi
SDNEOF

    log_success "SDN zone '$PROXMOX_SDN_ZONE' ready"
}

phase1_proxmox_infrastructure() {

    print_section "Phase 1/9: Proxmox Infrastructure Setup"

    setup_proxmox_ca_trust || log_warning "Custom CAs not trusted on Proxmox; HTTPS downloads behind a TLS-inspecting proxy may fail"
    setup_proxmox_console_cert || return 1
    setup_proxmox_nginx || return 1
    setup_proxmox_token || return 1
    setup_proxmox_nfs || return 1
    setup_proxmox_sdn_zone || return 1
    setup_proxmox_oidc || log_warning "OIDC configuration skipped (see warnings above)"
    configure_proxmox_api_profile || return 1

    log_success "Proxmox infrastructure configured"
}

phase2_vm_templates() {

    print_section "Phase 2/9: VM Template Creation"

    create_alpine_template || log_warning "Alpine template creation failed"
    create_tinycore_template || log_warning "TinyCore template creation failed"
    create_puppy_vm || log_warning "Puppy VM creation failed"
    create_desktop_template || log_warning "Desktop template creation failed"
    create_router_template || log_warning "Router template creation failed"
    publish_stock_isos || log_warning "Stock ISO publishing failed"

    log_success "VM templates created"
}

phase3_wait_aspire() {
    print_section "Phase 3/9: Aspire Service Health Check"

    wait_for_aspire_services || {
        log_error "Services not ready. Ensure Aspire is running: aspire run"
        return 1
    }
}

phase4_topomojo_workspaces() {

    print_section "Phase 4/9: TopoMojo Workspaces"

    create_topomojo_workspace_basic || log_warning "TopoMojo basic workspace creation failed"
    create_topomojo_workspace_with_variants || log_warning "TopoMojo workspace with variants creation failed"
    create_topomojo_workspace_penalty || log_warning "TopoMojo penalty test workspace creation failed"

    # Last, because deleting a duplicate TopoMojo template above makes TopoMojo destroy
    # the Proxmox VM it points at; this restores 9001-9003 even when every workspace
    # already existed
    create_proxmox_workspace_templates || log_warning "Proxmox workspace template VM creation failed"

    log_success "TopoMojo workspaces created"
}

phase5_caster_projects() {

    print_section "Phase 5/9: Caster Projects"

    # Both projects' main.tf clone VMs 103 (Puppy) and 106 (TinyCore), so without them
    # every plan/apply fails
    local vmid
    for vmid in 103 106; do
        if ! proxmox_vm_exists "$vmid"; then
            CASTER_PROJECTS_SKIPPED_REASON="Proxmox VM $vmid not found"
            log_warning "$CASTER_PROJECTS_SKIPPED_REASON; not adding Caster projects \"Proxmox Test\" and \"Proxmox Test with Alloy\", whose Terraform clones it"
            return 0
        fi
    done

    create_caster_project1 || log_warning "Caster project 1 creation failed"
    create_caster_project2 || log_warning "Caster project 2 creation failed"

    # The routed layout clones the router and desktop templates too; without them
    # only it is left out.
    if proxmox_vm_exists "$ROUTER_PROXMOX_ID" && proxmox_vm_exists "$DESKTOP_PROXMOX_ID"; then
        create_caster_project1_routed || log_warning "Caster project 1 Routed Topology creation failed"
    else
        log_warning "Router ($ROUTER_PROXMOX_ID) or desktop ($DESKTOP_PROXMOX_ID) template not found; not adding Routed Topology to \"Proxmox Test\""
    fi

    log_success "Caster projects created"
}

phase6_player_views() {

    print_section "Phase 6/9: Player Views"

    create_player_view_template || log_warning "Player view template creation failed"
    create_player_view_live || log_warning "Player live view creation failed"

    log_success "Player views created"
}

phase7_alloy_events() {

    print_section "Phase 7/9: Alloy Events"

    create_alloy_event_no_caster || log_warning "Alloy event (no Caster) creation failed"
    if [ -n "$CASTER_PROJECTS_SKIPPED_REASON" ]; then
        log_warning "$CASTER_PROJECTS_SKIPPED_REASON; not adding Alloy event \"Alloy Event (with Caster)\", whose Caster project was not added"
    else
        create_alloy_event_with_caster || log_warning "Alloy event (with Caster) creation failed"
    fi

    log_success "Alloy events created"
}

phase8_steamfitter_tasks() {

    print_section "Phase 8/9: Steamfitter Moodle Test Tasks"

    create_steamfitter_grading_tasks || log_warning "Steamfitter Moodle grading task creation failed"
    if [ -n "$CASTER_PROJECTS_SKIPPED_REASON" ]; then
        log_warning "$CASTER_PROJECTS_SKIPPED_REASON; not adding Alloy event \"Moodle Task Grading Test Event\", whose Caster project was not added"
    else
        create_alloy_event_task_grading || log_warning "Alloy task-grading event creation failed"
    fi

    log_success "Steamfitter Moodle test tasks created"
}

phase9_moodle_task_grading_lab() {

    print_section "Phase 9/9: Moodle Task-Grading Lab"

    if [ -n "$CASTER_PROJECTS_SKIPPED_REASON" ]; then
        log_warning "$CASTER_PROJECTS_SKIPPED_REASON; not adding the Moodle task-grading lab, whose Alloy event was not added"
        return 0
    fi

    create_moodle_task_grading_lab || log_warning "Moodle task-grading lab creation failed"

    log_success "Moodle task-grading lab ready"
}

# ============================================================
# MODE HANDLERS
# ============================================================

mode_setup() {
    print_header "Crucible Proxmox Environment Setup"

    # Load config early to preserve token
    load_config || true

    # Validate PROXMOX_HOST
    if [ -z "$PROXMOX_HOST" ]; then
        log_error "PROXMOX_HOST environment variable not set"
        echo ""
        echo "Usage:"
        echo "  export PROXMOX_HOST='<proxmox-ip>'"
        echo "  $0 setup"
        exit 1
    fi

    log_info "Configuration:"
    echo "  Proxmox Host: $PROXMOX_HOST"
    echo "  Mode: setup"
    echo "  Dry Run: $DRY_RUN"
    echo ""

    # The preflight runs over SSH, so the key must be installed first
    setup_proxmox_ssh || exit 1
    check_proxmox_prerequisites || exit 1

    if [ "$DRY_RUN" = "true" ]; then
        log_warning "DRY RUN MODE - No changes will be made"
        echo ""
    fi

    # Run all phases
    phase1_proxmox_infrastructure || exit 1
    phase2_vm_templates || true  # Non-fatal
    phase3_wait_aspire || exit 1
    phase4_topomojo_workspaces || true
    phase5_caster_projects || true
    phase6_player_views || true
    phase7_alloy_events || true
    phase8_steamfitter_tasks || true
    phase9_moodle_task_grading_lab || true

    # Save config
    save_config

    print_header "Setup Complete!"

    log_success "Environment ready for Moodle plugin testing"
    echo ""

    # Count resources
    echo -e "${CYAN}Resources Created:${NC}"

    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[player]}" 2>/dev/null)
    if [ -n "$token" ]; then
        local views=$(curl -k -s -X GET "$PLAYER_API_URL/views" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local view_count=$(echo "$views" | jq -r '.[] | select(.name | startswith("Proxmox")) | .id' | wc -l)
        echo "  Player Views: $view_count"
    fi

    token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[caster]}" 2>/dev/null)
    if [ -n "$token" ]; then
        local projects=$(curl -k -s -X GET "$CASTER_API_URL/projects" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local project_count=$(echo "$projects" | jq -r '.[] | select(.name | startswith("Proxmox Test")) | .id' | wc -l)
        echo "  Caster Projects: $project_count"
    fi

    token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[alloy]}" 2>/dev/null)
    if [ -n "$token" ]; then
        local events=$(curl -k -s -X GET "$ALLOY_API_URL/eventtemplates" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local event_count=$(echo "$events" | jq -r '.[] | select(.name | test("Proxmox|Alloy Event|Moodle Task Grading")) | .id' | wc -l)
        echo "  Alloy Events: $event_count"
    fi

    token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[topomojo]}" 2>/dev/null)
    if [ -n "$token" ]; then
        local workspaces=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/workspaces" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local workspace_count=$(echo "$workspaces" | jq -r '.[] | select(.name | test("Test Workspace|Moodle Test")) | .id' | wc -l)
        echo "  TopoMojo Workspaces: $workspace_count"

        local templates=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/templates" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local template_count=$(echo "$templates" | jq -r '.[] | select(.name | test("tinycore-workspace|alpine-workspace|TinyCore-ISO-Stock|Alpine-Disk-Stock|Puppy-Linux"; "i")) | .id' | wc -l)
        echo "  TopoMojo Templates: $template_count"
    fi

    token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[steamfitter]}" 2>/dev/null)
    if [ -n "$token" ]; then
        local steamfitter_templates=$(curl -k -s -X GET "$STEAMFITTER_API_URL/scenarioTemplates" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local steamfitter_template_id=$(echo "$steamfitter_templates" | jq -r '.[] | select(.name == "Moodle Task Grading Test Scenario") | .id' | head -1)
        if [ -n "$steamfitter_template_id" ]; then
            local steamfitter_tasks=$(curl -k -s -X GET "$STEAMFITTER_API_URL/scenarioTemplates/$steamfitter_template_id/Tasks" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
            local steamfitter_task_count=$(echo "$steamfitter_tasks" | jq -r '.[] | select(.name | startswith("Moodle grading ")) | .id' | wc -l)
            echo "  Steamfitter Moodle Tasks: $steamfitter_task_count"
        fi
    fi

    local moodle_task_grading_cmid=""
    if docker ps --format '{{.Names}}' | grep -qx moodle52; then
        local moodle_lab_count=$(docker exec moodle52 php -r 'define("CLI_SCRIPT", true); require_once("/var/www/html/config.php"); global $DB; echo $DB->count_records("crucible", ["eventtemplateid" => "74257398-e6ed-46e3-881a-8d7edacfddb9"]);' 2>/dev/null || echo 0)
        moodle_task_grading_cmid=$(docker exec moodle52 php -r 'define("CLI_SCRIPT", true); require_once("/var/www/html/config.php"); global $DB; $sql = "SELECT cm.id FROM {course_modules} cm JOIN {modules} m ON m.id = cm.module JOIN {crucible} c ON c.id = cm.instance WHERE m.name = ? AND c.eventtemplateid = ? ORDER BY cm.id DESC"; echo $DB->get_field_sql($sql, ["crucible", "74257398-e6ed-46e3-881a-8d7edacfddb9"]) ?: "";' 2>/dev/null || echo "")
        echo "  Moodle Task-Grading Labs: $moodle_lab_count"
    fi

    # Count Proxmox VMs
    local vm_list=$(ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" "qm list 2>/dev/null | tail -n +2" 2>/dev/null || echo "")
    local vm_count=$(echo "$vm_list" | wc -l)
    if [ -n "$vm_list" ] && [ "$vm_count" -gt 0 ]; then
        echo "  Proxmox VMs: $vm_count"
    fi

    echo ""
    echo "Access URLs:"
    echo "  • Player UI: http://localhost:4303/views/${RESOURCE_IDS[player_view_template]}"
    echo "  • Alloy UI: http://localhost:4403/templates/${RESOURCE_IDS[alloy_event_with_caster]}"
    echo "  • Caster UI: http://localhost:4310/projects/${RESOURCE_IDS[caster_project1]}"
    echo "  • TopoMojo UI: http://localhost:4201"
    if [ -n "$moodle_task_grading_cmid" ]; then
        echo "  • Moodle Task-Grading Lab: http://localhost:8082/mod/crucible/view.php?id=$moodle_task_grading_cmid"
    fi
    echo ""

    log_info "API configuration uses the local Proxmox profile; restart Aspire to apply changes."

}

mode_reset() {
    print_header "Crucible Proxmox Environment Reset"

    log_warning "This will delete all resources and recreate them"
    read -p "Continue? (y/N) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "Reset cancelled"
        exit 0
    fi

    # Clean then setup
    mode_clean
    mode_setup
}

mode_clean() {
    print_header "Crucible Proxmox Environment Cleanup"

    log_warning "This will delete all Proxmox test resources via APIs (keeps Proxmox VMs)"
    read -p "Continue? (y/N) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "Cleanup cancelled"
        exit 0
    fi

    cleanup_all

    print_header "Cleanup Complete!"
}

mode_cleanall() {
    print_header "Crucible Proxmox Complete Cleanup"

    log_warning "This will delete ALL resources including Proxmox VMs and templates"
    read -p "Continue? (y/N) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "Cleanup cancelled"
        exit 0
    fi

    # Load config to get PROXMOX_HOST
    load_config || true

    if [ -z "$PROXMOX_HOST" ]; then
        log_error "PROXMOX_HOST not set. Cannot clean Proxmox VMs."
        exit 1
    fi

    cleanup_all
    cleanup_proxmox_vms all

    print_header "Complete Cleanup Done!"
}

mode_clean_vms() {
    print_header "Crucible Proxmox Managed-VM Cleanup"

    log_warning "This will delete Crucible/TopoMojo-managed VMs and templates (other VMs on the host are left alone)"
    read -p "Continue? (y/N) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "Cleanup cancelled"
        exit 0
    fi

    # Load config to get PROXMOX_HOST
    load_config || true

    if [ -z "$PROXMOX_HOST" ]; then
        log_error "PROXMOX_HOST not set. Cannot clean Proxmox VMs."
        exit 1
    fi

    cleanup_all
    cleanup_proxmox_vms managed

    print_header "Managed-VM Cleanup Done!"
}

mode_rebuild_alpine() {
    print_header "Crucible Proxmox Alpine Template Rebuild"

    load_config || true

    if [ -z "$PROXMOX_HOST" ]; then
        log_error "PROXMOX_HOST not set. Cannot rebuild Alpine template."
        exit 1
    fi

    log_warning "This will delete and recreate Proxmox template VM $ALPINE_PROXMOX_ID only"
    read -p "Continue? (y/N) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "Alpine template rebuild cancelled"
        exit 0
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would rebuild Alpine template VM $ALPINE_PROXMOX_ID"
        return 0
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << VMEOF
set -e
if qm status $ALPINE_PROXMOX_ID >/dev/null 2>&1; then
    qm stop $ALPINE_PROXMOX_ID --skiplock 1 2>/dev/null || true
    qm destroy $ALPINE_PROXMOX_ID --purge 1
fi
VMEOF

    create_alpine_template

    log_success "Alpine template rebuilt"
}

# rebuild_template_vm LABEL VMID CREATE_FUNCTION: delete one template VM and run
# its create function again, leaving everything else alone.
rebuild_template_vm() {
    local label="$1"
    local vmid="$2"
    local create_fn="$3"

    print_header "Crucible Proxmox ${label^} Template Rebuild"

    load_config || true

    if [ -z "$PROXMOX_HOST" ]; then
        log_error "PROXMOX_HOST not set. Cannot rebuild $label template."
        exit 1
    fi

    log_warning "This will delete and recreate Proxmox template VM $vmid only"
    read -p "Continue? (y/N) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        log_info "${label^} template rebuild cancelled"
        exit 0
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_info "[DRY RUN] Would rebuild $label template VM $vmid"
        return 0
    fi

    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" bash << VMEOF
set -e
if qm status $vmid >/dev/null 2>&1; then
    qm stop $vmid --skiplock 1 2>/dev/null || true
    qm destroy $vmid --purge 1
fi
VMEOF

    "$create_fn"

    log_success "${label^} template rebuilt"
}

mode_rebuild_desktop() {
    rebuild_template_vm "desktop" "$DESKTOP_PROXMOX_ID" create_desktop_template
}

mode_rebuild_router() {
    rebuild_template_vm "router" "$ROUTER_PROXMOX_ID" create_router_template
}

mode_status() {
    print_header "Crucible Proxmox Environment Status"

    # Load config
    if ! load_config; then
        log_warning "No saved configuration found"
    fi

    if [ -z "$PROXMOX_HOST" ]; then
        log_error "PROXMOX_HOST not set. Run 'setup' first or export PROXMOX_HOST."
        exit 1
    fi

    echo -e "${CYAN}Proxmox Infrastructure:${NC}"
    echo -n "  Host: $PROXMOX_HOST "
    if ssh -i "$SSH_KEY_PATH" -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" exit 2>/dev/null; then
        log_success "(reachable)"

        # Count VMs on Proxmox
        local vm_list=$(ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no "$PROXMOX_USER@$PROXMOX_HOST" "qm list 2>/dev/null | tail -n +2" 2>/dev/null || echo "")
        local vm_count=$(echo "$vm_list" | wc -l)
        if [ -n "$vm_list" ] && [ "$vm_count" -gt 0 ]; then
            echo "  Proxmox VMs: $vm_count"
            # Show our test VMs specifically
            local test_vms=$(echo "$vm_list" | grep -E "103|105|106" | awk '{print "    VM " $1 ": " $2 " (" $3 ")"}')
            if [ -n "$test_vms" ]; then
                echo "$test_vms"
            fi
        fi
    else
        log_error "(unreachable)"
    fi

    echo ""
    echo -e "${CYAN}Aspire Services:${NC}"

    echo -n "  Player API: "
    if check_service_health "Player" "$PLAYER_API_URL" "/player/ping"; then
        log_success "Healthy"
    else
        log_error "Unavailable"
    fi

    echo -n "  Caster API: "
    if check_service_health "Caster" "$CASTER_API_URL" "/ping"; then
        log_success "Healthy"
    else
        log_error "Unavailable"
    fi

    echo -n "  Alloy API: "
    if check_service_health "Alloy" "$ALLOY_API_URL" "/ping"; then
        log_success "Healthy"
    else
        log_error "Unavailable"
    fi

    echo -n "  TopoMojo API: "
    if check_service_health "TopoMojo" "$TOPOMOJO_API_URL" "/api/doc"; then
        log_success "Healthy"
    else
        log_error "Unavailable"
    fi

    echo ""
    echo -e "${CYAN}Resources:${NC}"

    # Count Player views
    local token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[player]}" 2>/dev/null || echo "")
    if [ -n "$token" ]; then
        local views=$(curl -k -s -X GET "$PLAYER_API_URL/views" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local view_count=$(echo "$views" | jq -r '.[] | select(.name | startswith("Proxmox")) | .id' | wc -l)
        echo "  Player Views: $view_count"
    fi

    # Count Caster projects
    token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[caster]}" 2>/dev/null || echo "")
    if [ -n "$token" ]; then
        local projects=$(curl -k -s -X GET "$CASTER_API_URL/projects" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local project_count=$(echo "$projects" | jq -r '.[] | select(.name | startswith("Proxmox Test")) | .id' | wc -l)
        echo "  Caster Projects: $project_count"
    fi

    # Count Alloy events
    token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[alloy]}" 2>/dev/null || echo "")
    if [ -n "$token" ]; then
        local events=$(curl -k -s -X GET "$ALLOY_API_URL/eventtemplates" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local event_count=$(echo "$events" | jq -r '.[] | select(.name | test("Proxmox|Alloy Event")) | .id' | wc -l)
        echo "  Alloy Events: $event_count"
    fi

    # Count TopoMojo workspaces
    token=$(get_keycloak_token "${KEYCLOAK_CLIENTS[topomojo]}" 2>/dev/null || echo "")
    if [ -n "$token" ]; then
        local workspaces=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/workspaces" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local workspace_count=$(echo "$workspaces" | jq -r '.[] | select(.name | test("Test Workspace|Moodle Test")) | .id' | wc -l)
        echo "  TopoMojo Workspaces: $workspace_count"

        # Count templates
        local templates=$(curl -k -s -X GET "$TOPOMOJO_API_URL/api/templates" -H "Authorization: Bearer $token" 2>/dev/null || echo "[]")
        local template_count=$(echo "$templates" | jq -r '.[] | select(.name | test("tinycore-workspace|alpine-workspace|TinyCore-ISO-Stock|Alpine-Disk-Stock|Puppy-Linux"; "i")) | .id' | wc -l)
        echo "  TopoMojo Templates: $template_count"
    fi

    echo ""
}

mode_fix() {
    print_header "Crucible Proxmox Environment Repair"

    # TODO: Implement fix mode
    log_info "Fix mode not yet implemented"
}

show_usage() {
    cat << EOF
Crucible Proxmox Environment Manager v${VERSION}

Usage: $0 <command> [options]

Commands:
  setup     - Create complete Proxmox test environment
  reset     - Clean all resources and recreate
  clean     - Remove TopoMojo/Player/Caster/Alloy resources (keeps Proxmox VMs)
  clean-vms - Remove API resources + only Crucible/TopoMojo-managed Proxmox VMs
  cleanall  - Remove ALL resources including every non-template Proxmox VM
  rebuild-alpine - Recreate only the Alpine Proxmox template VM
  rebuild-desktop - Recreate only the Debian XFCE desktop template VM (console resize + VNC clipboard)
  rebuild-router - Recreate only the Debian router template VM (net0 WAN, netN = 10.10.N.1/24 with DHCP)
  status    - Show current environment state
  fix       - Repair broken state
  help      - Show this help message

Environment Variables:
  PROXMOX_HOST          - Proxmox IP/hostname (required)

Examples:
  # Full setup
  export PROXMOX_HOST='192.168.1.100'
  $0 setup

  # Check current status
  $0 status

  # Reset environment (clean + setup)
  $0 reset

  # Clean all resources
  $0 clean
EOF
}

parse_args() {
    # First argument is the command, skip it
    local cmd="$1"
    shift

    # Parse remaining arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--proxmox-host)
                PROXMOX_HOST="$2"
                shift 2
                ;;
            --keycloak-url)
                KEYCLOAK_URL="$2"
                shift 2
                ;;
            --keycloak-user)
                KEYCLOAK_USER="$2"
                shift 2
                ;;
            --keycloak-password)
                KEYCLOAK_PASSWORD="$2"
                shift 2
                ;;
            --dry-run)
                DRY_RUN=true
                shift
                ;;
            --help)
                show_usage
                exit 0
                ;;
            *)
                log_error "Unknown option: $1"
                show_usage
                exit 1
                ;;
        esac
    done

    # PROXMOX_HOST may already be set from the environment; load the saved config only when
    # neither the command line nor the environment supplied one. load_config now preserves an
    # explicit host anyway, so this is just avoiding the log line.
    if [ -z "$PROXMOX_HOST" ]; then
        load_config >/dev/null || true
    fi
}

# ============================================================
# MAIN ENTRY POINT
# ============================================================

main() {
    # Check for command
    if [ $# -eq 0 ]; then
        show_usage
        exit 1
    fi

    local command="$1"

    # Parse command-line arguments
    parse_args "$@"

    # Try to load config if PROXMOX_HOST not set
    if [ "$command" != "help" ] && [ -z "$PROXMOX_HOST" ]; then
        load_config || true
    fi

    # Validate PROXMOX_HOST for commands that need it
    if [ "$command" != "help" ] && [ -z "$PROXMOX_HOST" ]; then
        log_error "PROXMOX_HOST is required. Use -h or --proxmox-host option or run setup first."
        echo ""
        show_usage
        exit 1
    fi

    # Handle commands
    case "$command" in
        setup)
            mode_setup
            ;;
        reset)
            mode_reset
            ;;
        clean)
            mode_clean
            ;;
        clean-vms)
            mode_clean_vms
            ;;
        cleanall)
            mode_cleanall
            ;;
        rebuild-alpine)
            mode_rebuild_alpine
            ;;
        rebuild-desktop)
            mode_rebuild_desktop
            ;;
        rebuild-router)
            mode_rebuild_router
            ;;
        status)
            mode_status
            ;;
        fix)
            mode_fix
            ;;
        help|--help|-h)
            show_usage
            ;;
        version|--version|-v)
            echo "Crucible Proxmox Manager v${VERSION}"
            ;;
        *)
            log_error "Unknown command: $1"
            echo ""
            show_usage
            exit 1
            ;;
    esac
}

# Run main
main "$@"
