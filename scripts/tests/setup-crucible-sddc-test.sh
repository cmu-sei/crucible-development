#!/usr/bin/env bash
# Tests for setup-crucible-sddc.sh's safety guards, state binding and clean, against a fake govc. No vCenter needed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/scripts/setup-crucible-sddc.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PASSES=0

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; PASSES=$((PASSES + 1)); }

# --- fake govc: answers from files in $FAKE, logs every call to $FAKE/log
FAKE="$WORK/fake"; mkdir -p "$FAKE/bin"
cat > "$FAKE/bin/govc" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE/log"
cmd=$1; shift
last=${*: -1}; name=${last##*/}
case "$cmd" in
    about|datastore.mkdir|folder.info|folder.create|datastore.upload|vm.power|vm.markastemplate) exit 0 ;;
    vm.info) [[ -n "${FAKE_VMINFO_FAIL:-}" ]] && exit 1; [[ -f "$FAKE/vm-$name" ]] && echo "Name: $name"; exit 0 ;;
    object.collect) vm=${2##*/}; [[ -f "$FAKE/$vm.$3" ]] && cat "$FAKE/$vm.$3"; exit 0 ;;
    device.info) cat "$FAKE/$name.devices" 2>/dev/null || echo '{"devices":[]}'; exit 0 ;;
    vm.create) touch "$FAKE/vm-$name"; echo "4230AAAA-0000-0000-0000-00000000000$((RANDOM % 9))" > "$FAKE/$name.config.uuid"; exit 0 ;;
    vm.destroy) exit "${FAKE_DESTROY_RC:-0}" ;;
    datastore.rm) exit "${FAKE_RM_RC:-0}" ;;
    datastore.ls) exit "${FAKE_LS_RC:-1}" ;;
    import.spec) echo '{}' ;;
    import.ova) exit 1 ;;
    *) echo "fake govc: unexpected $cmd" >&2; exit 2 ;;
esac
EOF
chmod +x "$FAKE/bin/govc"
export FAKE PATH="$FAKE/bin:$PATH"

# --- a profile the script can load
PROFILE="$WORK/profile"; mkdir -p "$PROFILE"
printf 'Vsphere__Hosts__0__Address=vc1\nVsphere__Hosts__0__DsName=ds\nVsphere__Hosts__0__Username=u\nVsphere__Hosts__0__Password=p\n' > "$PROFILE/player-vm-api.conf"

# run <body>: source the script in a subshell with test settings, then run the body. Prints output; returns its status.
run() {
    ( SDDC_POOL="${POOL:-DC/Cl/Pool}"
      # shellcheck source=/dev/null
      source "$SCRIPT"
      ENV_NAME=t; PROFILE_DIR="$PROFILE"; STATE_FILE="$WORK/state.json"; VIEW_NAME=v; CACHE_DIR="$WORK/cache"
      get_token() { :; }; api_write() { API_CODE=204; API_BODY='{}'; }
      load_vcenter
      eval "$1" ) 2>&1
}

topo() { # topo <extra lines>: write a vSphere topomojo.conf that passes, plus overrides
    printf 'Pod__Url=https://vc1/sdk\nCore__Tenant=mojotst\nPod__PoolPath=DC/Cl/Pool\nPod__VmStore=[ds] crucible-dev/topomojo\nPod__DiskStore=[ds] crucible-dev/topomojo\nPod__IsoStore=[ds] crucible-dev/topomojo\nCore__ConsoleHost=proxy\n%s\n' "$1" > "$PROFILE/topomojo.conf"
}

state() { # state <json>
    printf '%s\n' "$1" > "$WORK/state.json"
}

vm() { # vm <name> <uuid> <home-uuid-folder> [disk path]
    touch "$FAKE/vm-$1"; echo "$2" > "$FAKE/$1.config.uuid"; echo poweredOff > "$FAKE/$1.runtime.powerState"
    echo "[ds] $3/$1.vmx" > "$FAKE/$1.config.files.vmPathName"
    printf '{"devices":[{"type":"VirtualCdrom","backing":{"fileName":"[ds] crucible-dev/caster/iso/x.iso"}},{"type":"VirtualDisk","backing":{"fileName":"%s"}}]}\n' "${4:-[ds] $3/$1.vmdk}" > "$FAKE/$1.devices"
}

reset_fake() { rm -f "$FAKE"/vm-* "$FAKE"/*.config.* "$FAKE"/*.runtime.* "$FAKE"/*.devices "$FAKE/log" "$WORK/state.json"; touch "$FAKE/log"; }

# ---------------------------------------------------------------- guards
for p in crucible-dev/caster/../topomojo/base.vmdk crucible-dev/topomojo/base.vmdk crucible-dev/other.iso crucible-dev/caster/./x crucible-dev//caster/x; do
    out=$(run "assert_deletable '$p'; echo ALLOWED") || true
    [[ "$out" != *ALLOWED* ]] || fail "assert_deletable allowed $p"
done
out=$(run "assert_deletable crucible-dev/caster/iso/x.iso; echo ALLOWED"); [[ "$out" == *ALLOWED* ]] || fail "assert_deletable refused a caster file: $out"
out=$(run "assert_sandbox crucible-dev/caster/../../prod; echo ALLOWED") || true; [[ "$out" != *ALLOWED* ]] || fail "assert_sandbox allowed traversal"
out=$(run "assert_sandbox prod-folder; echo ALLOWED") || true; [[ "$out" != *ALLOWED* ]] || fail "assert_sandbox allowed a path outside the sandbox"
pass "write and delete guards refuse traversal, topomojo and outside paths"

out=$(POOL=Data/Clus/My-Pool run 'echo "$SDDC_GOVC_POOL"'); [[ "$out" == /Data/host/Clus/Resources/My-Pool ]] || fail "govc pool not derived: $out"
pass "the govc pool path is derived from SDDC_POOL"

# ---------------------------------------------------------------- TopoMojo preflight
topo ""
out=$(run 'check_topomojo_profile; echo "rc=$? fails=$FAILS"'); [[ "$out" == *"rc=0 fails=0"* ]] || fail "valid profile without Expirations DryRun: $out"
pass "TopoMojo checks return success when Core__Expirations__DryRun is unset"

for bad_line in 'Pod__DiskStore=[ds] crucible-dev/topomojo/../../prod' 'Pod__IsoStore=[other] crucible-dev/topomojo' 'Core__Tenant=mad' 'Core__Tenant=Mojo' 'Pod__PoolPath=DC/Cl/Other'; do
    key=${bad_line%%=*}; topo ""; grep -v "^$key=" "$PROFILE/topomojo.conf" > "$WORK/t" && { cat "$WORK/t"; echo "$bad_line"; } > "$PROFILE/topomojo.conf"
    out=$(run 'check_topomojo_profile; echo "fails=$FAILS"'); [[ "$out" != *"fails=0"* ]] || fail "accepted $bad_line"
done
pass "TopoMojo checks refuse traversal, another datastore, hex or uppercase tenants and another pool"

printf 'Pod__Url=https://vc1/sdk\nPod__HypervisorType=Vsphere\n' > "$PROFILE/topomojo.conf"
out=$(run 'check_topomojo_profile; echo "fails=$FAILS"'); [[ "$out" != *"fails=0"* ]] || fail "skipped checks for a vSphere profile without Pod__Type: $out"
printf 'Pod__Url=https://pve:8006\nPod__HypervisorType=Proxmox\n' > "$PROFILE/topomojo.conf"
out=$(run 'check_topomojo_profile; echo "fails=$FAILS"'); [[ "$out" == *"fails=0"* ]] || fail "Proxmox profile was checked: $out"
pass "TopoMojo checks follow Pod__Url and Pod__HypervisorType, not Pod__Type"

# ---------------------------------------------------------------- setup records only what it made
reset_fake; mkdir -p "$WORK/cache"; echo iso > "$WORK/cache/TinyCore-15.0.iso"
FAKE_LS_RC=0 run 'state_init; check_state_target setup; verify_pinned_sha256() { :; }; fetch() { :; }; build_sandbox' > /dev/null || true
[[ "$(jq -c .files "$WORK/state.json")" == '[]' ]] || fail "an ISO already on the datastore was recorded for deletion"
jq -e '.vcHost=="vc1" and .dsName=="ds"' "$WORK/state.json" > /dev/null || fail "setup did not record the vCenter and datastore"
jq -e '.vms[] | select(.name=="crucible-test-tinycore") | .uuid | startswith("4230aaaa")' "$WORK/state.json" > /dev/null || fail "setup did not record the new VM's UUID"
pass "setup records the target and new VM UUIDs, and not an ISO it didn't upload"

reset_fake
FAKE_LS_RC=1 run 'state_init; check_state_target setup; verify_pinned_sha256() { :; }; fetch() { :; }; build_sandbox' > /dev/null || true
[[ "$(jq -c .files "$WORK/state.json")" == '["crucible-dev/caster/iso/TinyCore-15.0.iso"]' ]] || fail "an uploaded ISO was not recorded"
pass "setup records an ISO it uploaded"

# ---------------------------------------------------------------- clean
S='{"vcHost":"vc1","dsName":"ds","viewId":"x","vms":[{"name":"crucible-test-a","uuid":"u1"}],"files":["crucible-dev/caster/iso/x.iso"]}'

reset_fake; state "$S"; vm crucible-test-a u1 home1
run cmd_clean > "$WORK/out" || fail "clean failed: $(cat "$WORK/out")"
grep -q '^vm.destroy .*/crucible-test-a$' "$FAKE/log" || fail "the VM was not destroyed"
grep -q '^datastore.rm -ds ds crucible-dev/caster/iso/x.iso$' "$FAKE/log" || fail "the recorded file was not removed"
[[ ! -f "$WORK/state.json" ]] || fail "state kept after a clean run"
pass "clean destroys recorded VMs, removes recorded files and drops the state"

reset_fake; state "$S"; vm crucible-test-a u2 home1
if run cmd_clean > "$WORK/out"; then fail "clean succeeded with a changed UUID"; fi
! grep -q '^vm.destroy' "$FAKE/log" || fail "destroyed a VM whose UUID changed"
[[ -f "$WORK/state.json" ]] || fail "state dropped after a refused destroy"
pass "clean leaves a VM alone, and keeps the state, when its UUID changed"

reset_fake; state "$S"; vm crucible-test-a u1 home1 "[ds] topo-ns/crucible-dev/topomojo/base.vmdk"
if run cmd_clean > "$WORK/out"; then fail "clean succeeded with a foreign disk attached"; fi
! grep -q '^vm.destroy' "$FAKE/log" || fail "destroyed a VM with a disk outside its folder"
pass "clean refuses to destroy a VM with a disk outside its own folder"

reset_fake; state "${S/\"vc1\"/\"vc-other\"}"; vm crucible-test-a u1 home1
if run cmd_clean > "$WORK/out"; then fail "clean ran against another vCenter"; fi
! grep -qE '^(vm.destroy|datastore.rm)' "$FAKE/log" || fail "clean touched objects on another vCenter"
reset_fake; state '{"viewId":"x","vms":[{"name":"crucible-test-a","uuid":"u1"}],"files":[]}'; vm crucible-test-a u1 home1
if run cmd_clean > "$WORK/out"; then fail "clean ran on a state with no recorded target"; fi
pass "clean refuses a state made on another vCenter, or with no recorded target"

reset_fake; state "$S"; vm crucible-test-a u1 home1
if FAKE_DESTROY_RC=1 run cmd_clean > "$WORK/out"; then fail "clean succeeded although destroy failed"; fi
[[ -f "$WORK/state.json" ]] || fail "state dropped after a failed destroy"
reset_fake; state "$S"; vm crucible-test-a u1 home1
if FAKE_RM_RC=1 run cmd_clean > "$WORK/out"; then fail "clean succeeded although rm failed"; fi
[[ -f "$WORK/state.json" ]] || fail "state dropped after a failed rm"
reset_fake; state "$S"; vm crucible-test-a u1 home1
if FAKE_VMINFO_FAIL=1 run cmd_clean > "$WORK/out"; then fail "clean succeeded although vCenter could not be read"; fi
[[ -f "$WORK/state.json" ]] || fail "state dropped after a failed read"
pass "clean keeps the state and fails when a destroy, a remove or a read fails"

# ---------------------------------------------------------------- dry run
reset_fake; vm crucible-test-a u1 home1
out=$(run 'DRY_RUN=1; echo "uuid=[$(vm_uuid crucible-test-a 2>/dev/null)]"'); [[ "$out" == *"uuid=[]"* ]] || fail "dry-run vm_uuid captured text: $out"
pass "dry-run reads return nothing to callers"

printf '\n%d checks passed\n' "$PASSES"
