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
[[ -z "${HTTPS_PROXY:-}" ]] || printf '%s proxy=%s no=%s\n' "$1" "$HTTPS_PROXY" "${NO_PROXY:-}" >> "$FAKE/proxy.log"
cmd=$1; shift
last=${*: -1}; name=${last##*/}
case "$cmd" in
    about|datastore.mkdir|folder.info|folder.create|vm.power|vm.markastemplate) exit 0 ;;
    vm.info) [[ -n "${FAKE_VMINFO_FAIL:-}" ]] && exit 1; [[ -f "$FAKE/vm-$name" ]] && echo "Name: $name"; exit 0 ;;
    object.collect) vm=${2##*/}; [[ -n "${FAKE_UUID_FAIL:-}" && $3 == config.uuid ]] && exit 1
        [[ -f "$FAKE/$vm.$3" ]] && cat "$FAKE/$vm.$3"; exit 0 ;;
    device.info) [[ -n "${FAKE_DEVINFO_FAIL:-}" ]] && exit 1; [[ -n "${FAKE_DEVINFO_BAD:-}" ]] && { echo '{}'; exit 0; }
        cat "$FAKE/$name.devices" 2>/dev/null || echo '{"devices":[]}'; exit 0 ;;
    vm.create) touch "$FAKE/vm-$name"; echo "4230AAAA-0000-0000-0000-00000000000$((RANDOM % 9))" > "$FAKE/$name.config.uuid"; exit 0 ;;
    vm.destroy) rc=${FAKE_DESTROY_RC:-0}; [[ $rc == 0 ]] && rm -f "$FAKE/vm-$name"; exit "$rc" ;;
    # datastore files live under $FAKE/ds/<path>
    datastore.upload) mkdir -p "$(dirname "$FAKE/ds/$4")"; touch "$FAKE/ds/$4"; exit 0 ;;
    datastore.rm) rc=${FAKE_RM_RC:-0}; [[ $rc == 0 ]] && rm -f "$FAKE/ds/$3"; exit "$rc" ;;
    datastore.ls) [[ -n "${FAKE_LS_ERR:-}" ]] && { echo "govc: connection refused" >&2; exit 1; }
        [[ -e "$FAKE/ds/$3" ]] && { echo "${3##*/}"; exit 0; }; echo "govc: file [ds] $3 was not found" >&2; exit 1 ;;
    import.spec) cp "$1" "$FAKE/imported.ovf" 2>/dev/null
        echo '{"NetworkMapping":[{"Name":"VM Network","Network":""}],"PropertyMapping":[{"Key":"instance-id","Value":"id-ovf"},{"Key":"hostname","Value":"ubuntuguest"},{"Key":"user-data","Value":""},{"Key":"password","Value":""}],"PowerOn":true}' ;;
    import.ovf) [[ -n "${FAKE_IMPORT_FAIL:-}" ]] && exit 1
        n=""; p=""; for a in "$@"; do [[ "$p" == -name ]] && n=$a; p=$a; done
        touch "$FAKE/vm-$n"; echo "4230BBBB-0000-0000-0000-000000000001" > "$FAKE/$n.config.uuid"; exit 0 ;;
    *) echo "fake govc: unexpected $cmd" >&2; exit 2 ;;
esac
EOF
chmod +x "$FAKE/bin/govc"
export FAKE PATH="$FAKE/bin:$PATH"

# --- a profile the script can load
PROFILE="$WORK/profile"; mkdir -p "$PROFILE"
printf 'Vsphere__Hosts__0__Address=vc1\nVsphere__Hosts__0__DsName=ds\nVsphere__Hosts__0__Username=u\nVsphere__Hosts__0__Password=s3cret-pw\n' > "$PROFILE/player-vm-api.conf"

# run <body>: source the script in a subshell with test settings, then run the body. Prints output; returns its status.
run() {
    ( SDDC_POOL="${POOL:-DC/Cl/Pool}"; SDDC_DEV_ID="${DEV-xyz}"; SDDC_DEBIAN="${DEBIAN:-0}"   # Debian's tests turn it on
      # shellcheck source=/dev/null
      source "$SCRIPT"
      ENV_NAME=t; PROFILE_DIR="$PROFILE"; STATE_FILE="$WORK/state.json"; VIEW_NAME=v; CACHE_DIR="$WORK/cache"
      [[ -z "$SDDC_DEV_ID" ]] || set_sandbox_names
      ASSUME_YES=${YES:-1}   # the clean tests answer yes; the prompt tests set YES=0
      get_token() { :; }; get_topo_token() { :; }; try_topo_token() { :; }; TOPO_WORKSPACE_NAME=w; api_write() { printf 'api %s %s\n' "$1" "$2" >> "$FAKE/log"; API_CODE=204; API_BODY='{}'; }
      [[ -n "${NO_LOAD:-}" ]] || load_vcenter
      eval "$1" ) 2>&1
}

topo() { # topo <extra lines>: write a vSphere topomojo.conf that passes, plus overrides
    printf 'Pod__Url=https://vc1/sdk\nCore__Tenant=mojoxyzz\nPod__PoolPath=DC/Cl/Pool\nPod__VmStore=[ds] crucible-dev-xyz/topomojo\nPod__DiskStore=[ds] crucible-dev-xyz/topomojo\nPod__IsoStore=[ds] crucible-dev-xyz/topomojo\nCore__ConsoleHost=proxy\n%s\n' "$1" > "$PROFILE/topomojo.conf"
}

state() { # state <json>
    printf '%s\n' "$1" > "$WORK/state.json"
}

vm() { # vm <name> <uuid> <home-uuid-folder> [disk path]
    touch "$FAKE/vm-$1"; echo "$2" > "$FAKE/$1.config.uuid"; echo poweredOff > "$FAKE/$1.runtime.powerState"
    echo "[ds] $3/$1.vmx" > "$FAKE/$1.config.files.vmPathName"
    printf '{"devices":[{"type":"VirtualCdrom","backing":{"fileName":"[ds] crucible-dev-xyz/caster/iso/x.iso"}},{"type":"VirtualDisk","backing":{"fileName":"%s"}}]}\n' "${4:-[ds] $3/$1.vmdk}" > "$FAKE/$1.devices"
}

reset_fake() { rm -rf "$FAKE"/vm-* "$FAKE"/*.config.* "$FAKE"/*.runtime.* "$FAKE"/*.devices "$FAKE/log" "$FAKE/ds" "$WORK/state.json"; touch "$FAKE/log"; }
ds_file() { mkdir -p "$(dirname "$FAKE/ds/$1")"; touch "$FAKE/ds/$1"; }

# ---------------------------------------------------------------- guards
for p in crucible-dev-xyz/caster/../topomojo/base.vmdk 'crucible-dev-xyz/caster/..\topomojo\base.vmdk' crucible-dev-xyz/topomojo/base.vmdk crucible-dev-xyz/other.iso crucible-dev-xyz/caster/./x crucible-dev-xyz//caster/x ''; do
    out=$(run "assert_deletable '$p'; echo ALLOWED") || true
    [[ "$out" != *ALLOWED* ]] || fail "assert_deletable allowed $p"
done
out=$(run "assert_deletable crucible-dev-xyz/caster/iso/x.iso; echo ALLOWED"); [[ "$out" == *ALLOWED* ]] || fail "assert_deletable refused a caster file: $out"
out=$(run "assert_sandbox crucible-dev-xyz/caster/../../prod; echo ALLOWED") || true; [[ "$out" != *ALLOWED* ]] || fail "assert_sandbox allowed traversal"
out=$(run "assert_sandbox prod-folder; echo ALLOWED") || true; [[ "$out" != *ALLOWED* ]] || fail "assert_sandbox allowed a path outside the sandbox"
pass "write and delete guards refuse traversal (/ or \), empty, topomojo and outside paths"

out=$(POOL=Data/Clus/My-Pool run 'echo "$SDDC_GOVC_POOL"'); [[ "$out" == /Data/host/Clus/Resources/My-Pool ]] || fail "govc pool not derived: $out"
pass "the govc pool path is derived from SDDC_POOL"

# ---------------------------------------------------------------- TopoMojo preflight
topo ""
out=$(run 'check_topomojo_profile; echo "rc=$? fails=$FAILS"'); [[ "$out" == *"rc=0 fails=0"* ]] || fail "valid profile without Expirations DryRun: $out"
pass "TopoMojo checks return success when Core__Expirations__DryRun is unset"

for bad_line in 'Pod__DiskStore=[ds] crucible-dev-xyz/topomojo/../../prod' 'Pod__VmStore=[ds] crucible-dev-xyz/topomojo/..\..\prod' 'Pod__IsoStore=[other] crucible-dev-xyz/topomojo' 'Core__Tenant=mad' 'Core__Tenant=Mojo' 'Core__Tenant=mojotst' 'Core__Tenant=mojogim' 'Pod__PoolPath=DC/Cl/Other'; do
    key=${bad_line%%=*}; topo ""; grep -v "^$key=" "$PROFILE/topomojo.conf" > "$WORK/t" && { cat "$WORK/t"; echo "$bad_line"; } > "$PROFILE/topomojo.conf"
    out=$(run 'check_topomojo_profile; echo "fails=$FAILS"'); [[ "$out" != *"fails=0"* ]] || fail "accepted $bad_line"
done
pass "TopoMojo checks refuse traversal, another datastore, hex, uppercase, shared or another developer's tenant, and another pool"

printf 'Pod__Url=https://vc1/sdk\nPod__HypervisorType=Vsphere\n' > "$PROFILE/topomojo.conf"
out=$(run 'check_topomojo_profile; echo "fails=$FAILS"'); [[ "$out" != *"fails=0"* ]] || fail "skipped checks for a vSphere profile without Pod__Type: $out"
printf 'Pod__Url=https://pve:8006\nPod__HypervisorType=Proxmox\n' > "$PROFILE/topomojo.conf"
out=$(run 'check_topomojo_profile; echo "fails=$FAILS"'); [[ "$out" == *"fails=0"* ]] || fail "Proxmox profile was checked: $out"
printf ' pod__url = https://vc1/sdk\nPod__HypervisorType = Vsphere\n# Core__Tenant=mojoxyzz\n' > "$PROFILE/topomojo.conf"
out=$(run 'check_topomojo_profile; echo "fails=$FAILS"'); [[ "$out" != *"fails=0"* ]] || fail "spaced or lowercase keys skipped the checks, or a comment counted: $out"
pass "TopoMojo checks follow Pod__Url and Pod__HypervisorType (keys trimmed, any case), not Pod__Type"

cp "$PROFILE/player-vm-api.conf" "$WORK/pv"; { printf '\xef\xbb\xbf'; cat "$WORK/pv"; } > "$PROFILE/player-vm-api.conf"
out=$(run 'echo "host=$VC_HOST"'); cp "$WORK/pv" "$PROFILE/player-vm-api.conf"
[[ "$out" == *"host=vc1"* ]] || fail "a UTF-8 BOM hid the first key: $out"
pass "profile files with a UTF-8 BOM read like the AppHost reads them"

# ---------------------------------------------------------------- setup records only what it made
reset_fake; mkdir -p "$WORK/cache"; echo iso > "$WORK/cache/TinyCore-15.0.iso"; ds_file crucible-dev-xyz/caster/iso/TinyCore-15.0.iso
run 'state_init; check_state_target setup; verify_pinned_sha256() { :; }; fetch() { :; }; build_sandbox' > /dev/null || true
[[ "$(jq -c .files "$WORK/state.json")" == '[]' ]] || fail "an ISO already on the datastore was recorded for deletion"
jq -e '.vcHost=="vc1" and .dsName=="ds"' "$WORK/state.json" > /dev/null || fail "setup did not record the vCenter and datastore"
jq -e '.vms[] | select(.name=="crucible-test-xyz-tinycore") | .uuid | startswith("4230aaaa")' "$WORK/state.json" > /dev/null || fail "setup did not record the new VM's UUID"
pass "setup records the target and new VM UUIDs, and not an ISO it didn't upload"

reset_fake
run 'state_init; check_state_target setup; verify_pinned_sha256() { :; }; fetch() { :; }; build_sandbox' > /dev/null || true
[[ "$(jq -c .files "$WORK/state.json")" == '["crucible-dev-xyz/caster/iso/TinyCore-15.0.iso"]' ]] || fail "an uploaded ISO was not recorded"
pass "setup records an ISO it uploaded"

reset_fake; ds_file crucible-dev-xyz/caster/iso/TinyCore-15.0.iso
if FAKE_LS_ERR=1 run 'state_init; check_state_target setup; verify_pinned_sha256() { :; }; fetch() { :; }; build_sandbox' > "$WORK/out"; then fail "setup went on after a datastore read error"; fi
! grep -q '^datastore.upload' "$FAKE/log" || fail "setup uploaded over an ISO it could not check"
[[ "$(jq -c .files "$WORK/state.json")" == '[]' ]] || fail "setup recorded an ISO it could not check"
pass "setup stops, without uploading or recording, when it can't check for the ISO"

reset_fake; state '{"vcHost":"vc1","dsName":"ds","devId":"xyz","viewId":"x","vms":[{"name":"crucible-test-xyz-a","registered":"old"}],"files":[]}'; vm crucible-test-xyz-a new home1
run 'record_vm crucible-test-xyz-a; api() { API_CODE=404; }; TEAM_ID=t; register_vm crucible-test-xyz-a new' > /dev/null
grep -q '^api DELETE .*/api/vms/old$' "$FAKE/log" || fail "the earlier VM's row was not removed"
jq -e '.vms == [{"name":"crucible-test-xyz-a","registered":"new","uuid":"new"}]' "$WORK/state.json" > /dev/null || fail "record_vm or register_vm lost a field: $(cat "$WORK/state.json")"
pass "a recreated VM keeps its entry's fields, and the earlier VM's row is removed"

reset_fake; state '{"viewId":"x","vms":[{"name":"crucible-test-xyz-a","uuid":"u1"}],"files":[]}'
if run 'check_state_target setup' > "$WORK/out"; then fail "setup bound an old state that lists objects"; fi
jq -e 'has("vcHost") | not' "$WORK/state.json" > /dev/null || fail "an old state was stamped with the current target"
pass "setup won't bind an old state that already lists objects to the current target"

reset_fake; state '{"vcHost":"vc1","dsName":"ds","devId":"xyz","viewId":"x","vms":[],"files":[]}'
run 'api() { API_CODE=200; API_BODY="{}"; }; register_vm crucible-test-xyz-a abc' > /dev/null
jq -e '.vms == [{"name":"crucible-test-xyz-a","registered":"abc"}]' "$WORK/state.json" > /dev/null || fail "an existing registration was not recorded: $(cat "$WORK/state.json")"
pass "a registration that already existed is recorded even when the state lost the VM"

reset_fake; state '{"vcHost":"vc1","dsName":"ds","devId":"xyz","viewId":"x","vms":[{"name":"crucible-test-xyz-a","uuid":"u1"}],"files":[]}'; vm crucible-test-xyz-a u2 home1
out=$(run 'warn_unowned crucible-test-xyz-a'); [[ "$out" == *"didn't create it"* ]] || fail "no warning for a same-name VM with another UUID: $out"
vm crucible-test-xyz-a u1 home1; out=$(run 'warn_unowned crucible-test-xyz-a'); [[ -z "$out" ]] || fail "warned about this state's own VM: $out"
pass "setup warns about a same-name VM it didn't create, and not about its own"

# ---------------------------------------------------------------- clean
S='{"vcHost":"vc1","dsName":"ds","devId":"xyz","viewId":"x","vms":[{"name":"crucible-test-xyz-a","uuid":"u1"}],"files":["crucible-dev-xyz/caster/iso/x.iso"]}'

reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1; ds_file crucible-dev-xyz/caster/iso/x.iso
run cmd_clean > "$WORK/out" || fail "clean failed: $(cat "$WORK/out")"
grep -q '^vm.destroy .*/crucible-test-xyz-a$' "$FAKE/log" || fail "the VM was not destroyed"
grep -q '^datastore.rm -ds ds crucible-dev-xyz/caster/iso/x.iso$' "$FAKE/log" || fail "the recorded file was not removed"
[[ ! -f "$WORK/state.json" ]] || fail "state kept after a clean run"
pass "clean destroys recorded VMs, removes recorded files and drops the state"

reset_fake; state "$S"; vm crucible-test-xyz-a u2 home1; ds_file crucible-dev-xyz/caster/iso/x.iso
run cmd_clean > "$WORK/out" || fail "clean failed on a changed UUID: $(cat "$WORK/out")"
! grep -q '^vm.destroy' "$FAKE/log" || fail "destroyed a VM whose UUID changed"
grep -q "not destroying crucible-test-xyz-a" "$WORK/out" || fail "no warning for a changed UUID"
reset_fake; state '{"vcHost":"vc1","dsName":"ds","devId":"xyz","viewId":"x","vms":[{"name":"crucible-test-xyz-a"}],"files":[]}'; vm crucible-test-xyz-a u1 home1
run cmd_clean > "$WORK/out" || fail "clean failed on an entry with no UUID"
! grep -q '^vm.destroy' "$FAKE/log" || fail "destroyed a VM setup never recorded a UUID for"
reset_fake; state '{"vcHost":"vc1","dsName":"ds","devId":"xyz","viewId":"x","vms":[{"name":"crucible-test-xyz-a","registered":"u1"}],"files":[]}'; vm crucible-test-xyz-a u1 home1
run cmd_clean > "$WORK/out" || fail "clean failed on a registered-only entry: $(cat "$WORK/out")"
! grep -q '^vm.destroy' "$FAKE/log" || fail "destroyed a VM this state only registered (empty uuid field shifted)"
grep -q '^api DELETE .*/api/vms/u1$' "$FAKE/log" || fail "the registered row was not removed"
pass "clean leaves a VM alone, and forgets it, when its UUID changed or was never recorded"

reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1
if FAKE_UUID_FAIL=1 run cmd_clean > "$WORK/out"; then fail "clean succeeded although the UUID could not be read"; fi
! grep -q '^vm.destroy' "$FAKE/log" || fail "destroyed a VM whose UUID could not be read"
jq -e '.vms | length == 1' "$WORK/state.json" > /dev/null || fail "dropped a VM whose UUID could not be read"
pass "clean keeps a VM, and fails, when its UUID can't be read"

reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1 "[ds] topo-ns/crucible-dev-xyz/topomojo/base.vmdk"
if run cmd_clean > "$WORK/out"; then fail "clean succeeded with a foreign disk attached"; fi
! grep -q '^vm.destroy' "$FAKE/log" || fail "destroyed a VM with a disk outside its folder"
for mode in FAKE_DEVINFO_FAIL FAKE_DEVINFO_BAD; do
    reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1 "[ds] topo-ns/crucible-dev-xyz/topomojo/base.vmdk"
    if (export "$mode=1"; run cmd_clean > "$WORK/out"); then fail "clean succeeded with $mode"; fi
    ! grep -q '^vm.destroy' "$FAKE/log" || fail "destroyed a VM whose disks could not be read ($mode)"
done
reset_fake; state "$S"; vm crucible-test-xyz-a u1 crucible-dev-xyz/topomojo/home1 "[ds] crucible-dev-xyz/topomojo/home1/crucible-test-xyz-a.vmdk"
if run cmd_clean > "$WORK/out"; then fail "clean destroyed a VM whose home is in the topomojo folder"; fi
! grep -q '^vm.destroy' "$FAKE/log" || fail "destroyed a VM whose home is under crucible-dev-xyz/topomojo"
reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1
printf '{"devices":[{"type":"VirtualDisk","backing":{}}]}\n' > "$FAKE/crucible-test-xyz-a.devices"
if run cmd_clean > "$WORK/out"; then fail "clean destroyed a VM with a disk that has no file"; fi
! grep -q '^vm.destroy' "$FAKE/log" || fail "destroyed a VM with a disk that has no file"
pass "clean refuses to destroy a VM with a disk outside its own folder, whose disks can't be read, or whose home isn't its own root folder"

reset_fake; state "${S/\"vc1\"/\"vc-other\"}"; vm crucible-test-xyz-a u1 home1
if run cmd_clean > "$WORK/out"; then fail "clean ran against another vCenter"; fi
! grep -qE '^(vm.destroy|datastore.rm)' "$FAKE/log" || fail "clean touched objects on another vCenter"
reset_fake; state '{"viewId":"x","vms":[{"name":"crucible-test-xyz-a","uuid":"u1"}],"files":[]}'; vm crucible-test-xyz-a u1 home1
if run cmd_clean > "$WORK/out"; then fail "clean ran on a state with no recorded target"; fi
reset_fake; state '{"vcHost":"vc1","dsName":"ds","devId":"xyz","vms":{"crucible-test-xyz-a":{}},"files":[]}'; vm crucible-test-xyz-a u1 home1
if run cmd_clean > "$WORK/out"; then fail "clean ran on a malformed state"; fi
[[ -f "$WORK/state.json" ]] || fail "deleted a malformed state"
pass "clean refuses a state made on another vCenter, with no recorded target, or malformed"

reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1
if FAKE_DESTROY_RC=1 run cmd_clean > "$WORK/out"; then fail "clean succeeded although destroy failed"; fi
[[ -f "$WORK/state.json" ]] || fail "state dropped after a failed destroy"
reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1; ds_file crucible-dev-xyz/caster/iso/x.iso
if FAKE_RM_RC=1 run cmd_clean > "$WORK/out"; then fail "clean succeeded although rm failed"; fi
[[ -f "$WORK/state.json" ]] || fail "state dropped after a failed rm"
reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1; ds_file crucible-dev-xyz/caster/iso/x.iso
if FAKE_LS_ERR=1 run cmd_clean > "$WORK/out"; then fail "clean succeeded although the datastore could not be read"; fi
jq -e '.files | length == 1' "$WORK/state.json" > /dev/null || fail "dropped a file it could not check"
reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1
if FAKE_VMINFO_FAIL=1 run cmd_clean > "$WORK/out"; then fail "clean succeeded although vCenter could not be read"; fi
[[ -f "$WORK/state.json" ]] || fail "state dropped after a failed read"
pass "clean keeps the state and fails when a destroy, a remove or a read fails"

reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1; ds_file crucible-dev-xyz/caster/iso/x.iso
if FAKE_DESTROY_RC=1 run cmd_clean > "$WORK/out"; then fail "first clean should fail"; fi
jq -e '.files == [] and (.vms | length == 1)' "$WORK/state.json" > /dev/null || fail "after a partial clean the state should list only the VM: $(cat "$WORK/state.json")"
run cmd_clean > "$WORK/out" || fail "the retry failed: $(cat "$WORK/out")"
[[ ! -f "$WORK/state.json" ]] || fail "state kept after a successful retry"
pass "a clean rerun after a partial failure retries only what is left"

# ---------------------------------------------------------------- confirmation
reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1; ds_file crucible-dev-xyz/caster/iso/x.iso
if YES=0 run 'is_tty() { true; }; cmd_clean' <<< "no" > "$WORK/out"; then fail "clean went on after the answer no"; fi
grep -q "crucible-test-xyz-a" "$WORK/out" && grep -q "crucible-dev-xyz/caster/iso/x.iso" "$WORK/out" || fail "clean did not list what it would remove: $(cat "$WORK/out")"
! grep -qE '^(vm.destroy|datastore.rm|api DELETE)' "$FAKE/log" || fail "something was removed after the answer no"
[[ "$(cat "$WORK/state.json")" == "$S" ]] || fail "the state changed after the answer no"
pass "clean lists what it will remove, and removes nothing unless the answer is yes"

reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1; ds_file crucible-dev-xyz/caster/iso/x.iso
YES=0 run 'is_tty() { true; }; cmd_clean' <<< "yes" > "$WORK/out" || fail "clean failed after the answer yes: $(cat "$WORK/out")"
grep -q '^vm.destroy' "$FAKE/log" || fail "the answer yes did not proceed"
pass "the answer yes proceeds"

reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1; ds_file crucible-dev-xyz/caster/iso/x.iso
if YES=0 run 'is_tty() { false; }; cmd_clean' < /dev/null > "$WORK/out"; then fail "clean ran without a terminal or --yes"; fi
grep -q -- "--yes" "$WORK/out" || fail "the refusal does not mention --yes"
! grep -qE '^(vm.destroy|datastore.rm|api DELETE)' "$FAKE/log" || fail "something was removed without a terminal or --yes"
YES=1 run 'is_tty() { false; }; cmd_clean' < /dev/null > "$WORK/out" || fail "--yes did not proceed without a terminal: $(cat "$WORK/out")"
grep -q '^vm.destroy' "$FAKE/log" || fail "--yes did not destroy the VM"
reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1
YES=0 run 'is_tty() { false; }; DRY_RUN=1; cmd_clean' < /dev/null > "$WORK/out" || fail "--dry-run asked or refused: $(cat "$WORK/out")"
pass "without a terminal clean refuses unless --yes; --dry-run never asks"

reset_fake; state "$S"; vm crucible-test-xyz-a u1 home1; ds_file crucible-dev-xyz/caster/iso/x.iso
run 'DRY_RUN=1; api_write() { printf "  dry   %s %s\n" "$1" "$2"; API_CODE=200; API_BODY="{}"; }; cmd_clean' > "$WORK/out" || fail "clean --dry-run failed: $(cat "$WORK/out")"
grep -q 'dry   govc vm.destroy' "$WORK/out" && grep -q 'dry   govc datastore.rm' "$WORK/out" || fail "clean --dry-run did not list its writes: $(cat "$WORK/out")"
! grep -qE 'ok +(destroyed|removed)' "$WORK/out" || fail "clean --dry-run reported a removal it did not make: $(cat "$WORK/out")"
pass "clean --dry-run lists its writes and doesn't report them as done"

mkdir -p "$WORK/repo/Crucible.AppHost/resources/api/config/local/t"
out=$(YES=0 run 'REPO_ROOT="$WORK/repo"; parse_args clean t --yes; echo "yes=$ASSUME_YES"'); [[ "$out" == *"yes=1"* ]] || fail "--yes was not parsed: $out"
out=$(YES=0 run 'REPO_ROOT="$WORK/repo"; parse_args clean t; echo "yes=$ASSUME_YES"'); [[ "$out" == *"yes=0"* ]] || fail "yes was assumed without --yes: $out"

# ---------------------------------------------------------------- write arguments match the checked object
out=$(run 'vc_write crucible-test-xyz-a vm.destroy /Other/vm/crucible-test-xyz-a; echo RAN') || true
[[ "$out" != *RAN* ]] || fail "vc_write ran with a path outside the sandbox folder for a safe label"
out=$(run 'vc_write crucible-dev-xyz/caster/iso/x.iso datastore.rm -ds ds crucible-dev-xyz/topomojo/base.vmdk; echo RAN') || true
[[ "$out" != *RAN* ]] || fail "vc_write ran a datastore.rm whose path differs from its label"
out=$(run 'vc_write crucible-test-xyz-a vm.create -pool /DC/host/Cl/Resources/Prod -folder "$SDDC_VM_FOLDER" crucible-test-xyz-a; echo RAN') || true
[[ "$out" != *RAN* ]] || fail "vc_write ran with another pool"
for call in 'crucible-dev-xyz/caster/iso/x.iso datastore.rm -ds prodDatastore crucible-dev-xyz/caster/iso/x.iso' \
            'crucible-test-xyz-a vm.create -pool=/prod/pool -folder "$SDDC_VM_FOLDER" crucible-test-xyz-a' \
            'crucible-dev-xyz/caster/iso/x.iso datastore.rm -ds=prodDatastore crucible-dev-xyz/caster/iso/x.iso' \
            'crucible-dev-xyz/caster/iso/x.iso datastore.rm --ds prodDatastore crucible-dev-xyz/caster/iso/x.iso' \
            'crucible-test-xyz-a vm.create --pool /prod/pool crucible-test-xyz-a' \
            'crucible-dev-xyz/caster/iso/x.iso datastore.rm crucible-dev-xyz/caster/iso/x.iso'; do
    out=$(run "DRY_RUN=1; vc_write $call; echo RAN") || true
    [[ "$out" != *RAN* ]] || fail "vc_write allowed: $call"
done
out=$(run 'DRY_RUN=1; vc_write crucible-test-xyz-a vm.power -on "$SDDC_VM_FOLDER/crucible-test-xyz-a" && echo RAN'); [[ "$out" == *RAN* ]] || fail "vc_write refused a matching call: $out"
mkdir -p "$WORK/envbin"; rm -f "$FAKE/env" "$FAKE/argv"
# the recording govc saves the GOVC_* names it sees, and its own and its parent's command lines; a recording env
# catches a password handed to env, which exec's govc and so leaves no trace in /proc
printf '#!/bin/bash\nprintf "%%s " "$@" >> "$FAKE/argv"\nexec /usr/bin/env "$@"\n' > "$WORK/envbin/env"; chmod +x "$WORK/envbin/env"
printf '#!/usr/bin/env bash\nenv | grep -E "^GOVC_" | cut -d= -f1 | sort > "$FAKE/env"\ntr "\\\\0" " " < /proc/$$/cmdline >> "$FAKE/argv"; tr "\\\\0" " " < /proc/$PPID/cmdline >> "$FAKE/argv"\n' > "$WORK/envbin/govc"; chmod +x "$WORK/envbin/govc"
PATH="$WORK/envbin:$PATH" GOVC_DATASTORE=prodDatastore GOVC_DATASTORE_CLUSTER=prodPod GOVC_RESOURCE_POOL=/prod/pool GOVC_FOLDER=/prod GOVC_NETWORK=prod run 'govc_run about' > /dev/null
[[ "$(tr '\n' ' ' < "$FAKE/env")" == "GOVC_INSECURE GOVC_PASSWORD GOVC_URL GOVC_USERNAME " ]] || fail "govc saw other GOVC_* variables: $(tr '\n' ' ' < "$FAKE/env")"
! grep -q s3cret-pw "$FAKE/argv" || fail "the vCenter password is on a command line"
pass "vc_write refuses when its govc arguments aren't the object it checked, and govc ignores environment defaults"

# the recording curl saves its command line and stdin, and answers like Keycloak and the APIs do
printf '#!/usr/bin/env bash\ntr "\\\\0" " " < /proc/$$/cmdline >> "$FAKE/argv"; cat >> "$FAKE/stdin"\nprintf "{\\"access_token\\":\\"t\\"}"; [[ " $* " == *" -w "* ]] && printf "\\n200"; exit 0\n' > "$WORK/envbin/curl"; chmod +x "$WORK/envbin/curl"
rm -f "$FAKE/argv" "$FAKE/stdin"
out=$(PATH="$WORK/envbin:$PATH" run 'KEYCLOAK_USER=dev+sddc@example.org; KEYCLOAK_PASSWORD=kc-s3cret-pw; kc_token topomojo.api openid; TOKEN=bearer-s3cret; api GET http://api/x; echo "code=$API_CODE"')
[[ "$out" == *t*"code=200"* ]] || fail "kc_token or api lost curl's answer: $out"
! grep -qE 'kc-s3cret-pw|bearer-s3cret' "$FAKE/argv" || fail "a Keycloak password or bearer token is on a command line: $(cat "$FAKE/argv")"
grep -q kc-s3cret-pw "$FAKE/stdin" && grep -q 'Authorization: Bearer bearer-s3cret' "$FAKE/stdin" || fail "curl didn't get the password and token on stdin"
grep -q -- '--data-urlencode username=dev+sddc@example.org' "$FAKE/argv" && ! grep -qE -- '(^| )-d (username|client_id|scope)=' "$FAKE/argv" \
    || fail "the Keycloak form fields are not all URL-encoded: $(cat "$FAKE/argv")"
pass "the Keycloak password and bearer tokens reach curl on stdin, never a command line, and every form field is URL-encoded"

teams='[{"id":"b","name":"Blue"},{"id":"r","name":"Red"}]'
out=$(run "VIEW_ID=v1; api() { API_CODE=200; API_BODY='$teams'; }; ensure_team; echo TEAM=\$TEAM_ID") || true
[[ "$out" != *TEAM=* && "$out" == *"no team named 'Admin' (teams: Blue, Red)"* ]] || fail "ensure_team used a team other than Admin: $out"
out=$(run "VIEW_ID=v1; api() { API_CODE=200; API_BODY='[{\"id\":\"b\",\"name\":\"Blue\"},{\"id\":\"a\",\"name\":\"Admin\"}]'; }; ensure_team; echo TEAM=\$TEAM_ID")
[[ "$out" == *TEAM=a* ]] || fail "ensure_team didn't pick the Admin team: $out"
pass "VMs register only to the view's Admin team"

printf '{ /* note */ "launch": {"apiconfig": {"enabled": true, "Profile": "t", "Apps": {"TopoMojo": {"profile": "other"},},},}, }\n' > "$WORK/settings.json"
out=$(run 'SETTINGS_FILE="$WORK/settings.json"; check_selected_profile')
[[ "$out" == *"player-vm-api uses profile 't' (default)"* && "$out" == *"topomojo uses profile 'other'"* && "$out" == *"caster-api uses profile 't' (default)"* ]] \
    || fail "preflight misread JSONC settings with keys in another case: $out"
printf '{ "Launch": \n' > "$WORK/settings.json"
out=$(run 'SETTINGS_FILE="$WORK/settings.json"; check_selected_profile')
[[ "$out" == *"could not parse appsettings.Development.json"* && "$out" != *"no per-app profile"* ]] || fail "preflight gave profile advice for unreadable settings: $out"
pass "preflight reads the AppHost settings as the AppHost does: comments, trailing commas, keys in any case"

for s in '{"Launch": {"ApiConfig": {"Profile": "t"}}}' '{"Launch": {"ApiConfig": {"Enabled": false, "Profile": "t"}}}'; do
    printf '%s\n' "$s" > "$WORK/settings.json"
    out=$(run 'SETTINGS_FILE="$WORK/settings.json"; check_selected_profile; echo "fails=$FAILS"')
    [[ "$out" == *"ApiConfig is disabled"* && "$out" == *"fails=1"* && "$out" != *"uses profile"* ]] || fail "preflight passed a profile the AppHost won't load ($s): $out"
done
printf '{"Launch": {"ApiConfig": {"Enabled": "True", "Profile": "t", "Apps": {"topomojo": {"Enabled": "False", "Profile": "t"}}}}}\n' > "$WORK/settings.json"
out=$(run 'SETTINGS_FILE="$WORK/settings.json"; check_selected_profile')
[[ "$out" == *"topomojo has ApiConfig.Apps.\"topomojo\".Enabled=false"* && "$out" != *"topomojo uses profile"* && "$out" == *"player-vm-api uses profile 't' (default)"* ]] \
    || fail "preflight said an app with Enabled=false uses the profile: $out"
pass "preflight fails when ApiConfig is disabled and warns for an app whose ApiConfig is disabled"

out=$(SDDC_DS_DIR=other/crucible-dev-xyz run 'check_sandbox_overrides; echo "fails=$FAILS"'); [[ "$out" == *"SDDC_DS_DIR is overridden"* && "$out" == *"fails=0"* ]] || fail "no warning for an overridden SDDC_DS_DIR: $out"
out=$(POOL=SDDC-Datacenter/Cluster-1/CMU-Testing run 'check_sandbox_overrides'); [[ -z "$out" ]] || fail "warned with the defaults: $out"
pass "preflight warns when the sandbox location is overridden"

# ---------------------------------------------------------------- TopoMojo workspace
# fake TopoMojo: GETs answer from $FAKE/topo-<path with / ? = as _>; a missing one answers like TopoMojo does (400,
# id ResourceNotFound). Writes are logged with their body and answer with an id.
TOPO_FAKE='api() { local f="$FAKE/topo-$(sed "s#^$TOPO_API/##; s#[/?=]#_#g" <<< "$2")"; printf "api %s %s\n" "$1" "${2#$TOPO_API}" >> "$FAKE/log"
           if [[ -f "$f" ]]; then API_CODE=200; API_BODY=$(cat "$f"); else API_CODE=400; API_BODY="{\"errors\":{\"id\":[\"ResourceNotFound\"]}}"; fi; }
           api_write() { printf "api %s %s %s\n" "$1" "${2#$TOPO_API}" "${3:-}" >> "$FAKE/log"; API_CODE=${FAKE_WRITE_CODE:-200}; API_BODY="{\"id\":\"new-$(basename "$2")\"}"; }'
topo_get() { printf '%s\n' "$2" > "$FAKE/topo-$1"; }   # topo_get <path with _> <json>
reset_topo() { reset_fake; rm -f "$FAKE"/topo-*; }
ISO='[ds] 00000000-0000-0000-0000-000000000000/TinyCore-15.0.iso'
LINKED='{"id":"new-template","name":"crucible-test-xyz-tinycore-topomojo-t-123","description":"d","networks":"","iso":null,"isHidden":false,"guestinfo":null,"replicas":0,"variant":0}'

reset_topo; state '{"vcHost":"vc1","dsName":"ds","devId":"xyz","viewId":"x","vms":[],"files":[]}'
topo_get "api_templates_Term_crucible-test-xyz-tinycore-topomojo-t" '[{"id":"other","name":"crucible-test-xyz-tinycore-topomojo-t","isLinked":false,"workspaceId":"someone"}]'
topo_get "api_workspaces_Term_w" '[]'
topo_get "api_workspace_new-workspace" '{"id":"new-workspace","templates":[]}'
topo_get "api_template_new-template" "$LINKED"
run "$TOPO_FAKE; register_topomojo" > "$WORK/out" || fail "register_topomojo failed: $(cat "$WORK/out")"
grep -q '^api POST /api/template-detail .*"networks":""' "$FAKE/log" || fail "the template was not created without a network: $(cat "$FAKE/log")"
grep -q '^api POST /api/workspace ' "$FAKE/log" || fail "the workspace was not created"
grep -q '^api POST /api/template {"templateId":"new-template-detail","workspaceId":"new-workspace"}' "$FAKE/log" || fail "the template was not linked into the new workspace: $(cat "$FAKE/log")"
put=$(grep '^api PUT /api/template ' "$FAKE/log" | sed 's#^api PUT /api/template ##' || true)
jq -e --arg iso "$ISO" '. == {"id":"new-template","name":"crucible-test-xyz-tinycore-topomojo-t-123","description":"d","networks":"","iso":$iso,"isHidden":false,"guestinfo":null,"replicas":0,"variant":0}' <<< "$put" > /dev/null \
    || fail "the linked template's ISO was not set, keeping its other fields: $put"
jq -e '.topomojo == {"templateId":"new-template-detail","workspaceId":"new-workspace","workspaceRef":"new-workspace"}' "$WORK/state.json" > /dev/null || fail "the new TopoMojo ids were not recorded: $(cat "$WORK/state.json")"
pass "setup creates a network-less template and a workspace, links them, sets the linked copy's ISO, and records both (an unlinked clone isn't adopted)"

reset_topo; state '{"vcHost":"vc1","dsName":"ds","devId":"xyz","viewId":"x","vms":[],"files":[]}'
topo_get "api_templates_Term_crucible-test-xyz-tinycore-topomojo-t" '[{"id":"t1","name":"crucible-test-xyz-tinycore-topomojo-t","isLinked":false,"workspaceId":null}]'
topo_get "api_workspaces_Term_w" '[{"id":"w1","name":"w"}]'
topo_get "api_workspace_w1" '{"id":"w1","templates":[{"id":"l1","parentId":"t1"}]}'
topo_get "api_template_l1" "$(jq -c --arg iso "$ISO" '.id="l1" | .iso=$iso' <<< "$LINKED")"
run "$TOPO_FAKE; register_topomojo" > "$WORK/out" || fail "register_topomojo failed on existing objects: $(cat "$WORK/out")"
! grep -qE '^api (POST|PUT)' "$FAKE/log" || fail "created, linked or changed something that already existed: $(cat "$FAKE/log")"
jq -e '.topomojo == {"workspaceRef":"w1"}' "$WORK/state.json" > /dev/null || fail "recorded TopoMojo objects this run didn't create: $(cat "$WORK/state.json")"
grep -q "this state didn't create it" "$WORK/out" || fail "no warning for TopoMojo objects the state didn't create"
out=$(run 'get_token() { :; }; api() { API_CODE=404; }; cmd_status' 2>&1); [[ "$out" == *'"w": w1'* ]] || fail "status did not print a reused workspace's id: $out"
topo_get "api_template_l1" "$(jq -c '.id="l1"' <<< "$LINKED")"; rm -f "$FAKE/log"
run "$TOPO_FAKE; register_topomojo" > "$WORK/out" || fail "register_topomojo failed: $(cat "$WORK/out")"
grep -q '^api PUT /api/template .*"id":"l1"' "$FAKE/log" || fail "an existing link with no ISO was not given one: $(cat "$FAKE/log")"
pass "setup reuses an existing template, workspace and link without recording them, status still prints the workspace, and a link with no ISO gets one"

topo_get "api_workspaces_Term_w" '[{"id":"w1","name":"w"},{"id":"w2","name":"w"}]'
if run "$TOPO_FAKE; register_topomojo" > "$WORK/out"; then fail "setup picked one of two same-name workspaces"; fi
pass "setup stops when two workspaces have its workspace's name"

topo_get "api_workspaces_Term_w" '[{"id":"w1","name":"w"}]'; topo_get "api_template_l1" "$(jq -c '.id="l1" | .iso="[ds] other.iso"' <<< "$LINKED")"; rm -f "$FAKE/log"
run "$TOPO_FAKE; register_topomojo" > "$WORK/out" || fail "register_topomojo failed: $(cat "$WORK/out")"
! grep -q '^api PUT' "$FAKE/log" || fail "changed an ISO someone chose in a workspace this state didn't create"
grep -q "left as it is" "$WORK/out" || fail "no warning for a chosen ISO it left alone"
pass "setup leaves an ISO someone chose in a reused workspace, and says so"

topo_get "api_template_l1" "$(jq -c --arg iso "$ISO" '.id="l1" | .iso=$iso' <<< "$LINKED")"
out=$(run "$TOPO_FAKE; DRY_RUN=1; api_write() { printf '  dry   %s %s\n' \"\$1\" \"\$2\"; API_CODE=200; API_BODY='{}'; }; register_topomojo")
[[ "$out" != *"dry   PUT"* ]] || fail "setup --dry-run listed an ISO change a real run wouldn't make: $out"
pass "setup --dry-run lists no ISO change when the link already boots TinyCore"

T='{"vcHost":"vc1","dsName":"ds","devId":"xyz","viewId":"x","vms":[],"files":[],"topomojo":{"templateId":"t1","workspaceId":"w1","workspaceRef":"w1"}}'
reset_topo; state "$T"; topo_get api_workspace_w1 '{"id":"w1","name":"w"}'; topo_get api_template_t1 '{"id":"t1","name":"crucible-test-xyz-tinycore-topomojo-t"}'
run "$TOPO_FAKE; cmd_clean" > "$WORK/out" || fail "clean failed: $(cat "$WORK/out")"
[[ "$(grep -E '^api DELETE' "$FAKE/log" | tr '\n' ' ')" == "api DELETE /api/workspace/w1  api DELETE /api/template/t1  " ]] || fail "clean did not delete the workspace, then the template: $(cat "$FAKE/log")"
[[ ! -f "$WORK/state.json" ]] || fail "state kept after a clean TopoMojo run"
pass "clean deletes the recorded workspace before the recorded template"

reset_topo; state "$T"; topo_get api_workspace_w1 '{"id":"w1","name":"someone else"}'; topo_get api_template_t1 '{"id":"t1","name":"crucible-test-xyz-tinycore-topomojo-t"}'
run "$TOPO_FAKE; cmd_clean" > "$WORK/out" || fail "clean failed on a renamed workspace: $(cat "$WORK/out")"
! grep -q '^api DELETE /api/workspace/w1' "$FAKE/log" || fail "deleted a workspace that no longer has its name"
grep -q "not deleting TopoMojo workspace w1" "$WORK/out" || fail "no warning for a renamed workspace"
! grep -q '^api DELETE /api/template/t1' "$FAKE/log" || fail "tried the template while the renamed workspace still links it"
jq -e 'has("topomojo") | not' "$WORK/state.json" 2>/dev/null > /dev/null || [[ ! -f "$WORK/state.json" ]] || fail "kept TopoMojo ids after a renamed workspace: $(cat "$WORK/state.json")"
pass "clean leaves a renamed workspace and the template it links alone, and forgets both"

reset_topo; state "$T"; topo_get api_workspace_w1 '{"id":"w1","name":"w"}'; topo_get api_template_t1 '{"id":"t1","name":"crucible-test-xyz-tinycore-topomojo-t"}'
if FAKE_WRITE_CODE=500 run "$TOPO_FAKE; cmd_clean" > "$WORK/out"; then fail "clean succeeded although TopoMojo refused the deletes"; fi
jq -e '.topomojo.templateId == "t1" and .topomojo.workspaceId == "w1"' "$WORK/state.json" > /dev/null || fail "dropped TopoMojo ids it could not delete: $(cat "$WORK/state.json")"
! grep -q '^api DELETE /api/template/t1' "$FAKE/log" || fail "tried the template after the workspace delete failed"
reset_topo; state "$T"
run "$TOPO_FAKE; cmd_clean" > "$WORK/out" || fail "clean failed when the TopoMojo objects were already gone (400 ResourceNotFound): $(cat "$WORK/out")"
! grep -q '^api DELETE' "$FAKE/log" || fail "sent a delete for objects that are already gone"
pass "clean keeps TopoMojo ids it could not delete, skips the template while the workspace remains, and passes over ones TopoMojo reports missing"

reset_topo; state '{"vcHost":"vc1","dsName":"ds","devId":"xyz","viewId":"x","vms":[{"name":"crucible-test-xyz-a","uuid":"u1"}],"files":[],"topomojo":{"templateId":"t1","workspaceId":"w1"}}'; vm crucible-test-xyz-a u1 home1
if run "$TOPO_FAKE; try_topo_token() { false; }; cmd_clean" > "$WORK/out"; then fail "clean succeeded without a TopoMojo token"; fi
grep -q '^vm.destroy .*/crucible-test-xyz-a$' "$FAKE/log" || fail "a TopoMojo token failure stopped the VM clean-up: $(cat "$WORK/out")"
jq -e '.topomojo.templateId == "t1" and .topomojo.workspaceId == "w1"' "$WORK/state.json" > /dev/null || fail "dropped TopoMojo ids after a token failure"
pass "a TopoMojo token failure keeps its ids and still cleans the VMs"

reset_topo; state "$T"; vm crucible-test-xyz-a u1 home1
out=$(YES=0 run "$TOPO_FAKE; is_tty() { true; }; cmd_clean" <<< "no") || true
[[ "$out" == *"workspace w (w1)"* && "$out" == *"template crucible-test-xyz-tinycore-topomojo-t (t1)"* ]] || fail "clean did not list the TopoMojo objects: $out"
! grep -q '^api DELETE' "$FAKE/log" || fail "deleted TopoMojo objects after the answer no"
pass "clean lists the TopoMojo workspace and template before asking"

reset_topo; mkdir -p "$WORK/cache"; echo iso > "$WORK/cache/TinyCore-15.0.iso"
run 'state_init; check_state_target setup; verify_pinned_sha256() { :; }; fetch() { :; }; build_sandbox' > /dev/null || true
grep -q '^datastore.upload -ds ds .*/TinyCore-15.0.iso crucible-dev-xyz/topomojo/00000000-0000-0000-0000-000000000000/TinyCore-15.0.iso$' "$FAKE/log" || fail "the ISO was not copied into TopoMojo's public ISO folder: $(cat "$FAKE/log")"
jq -e '.files | all(startswith("crucible-dev-xyz/caster/"))' "$WORK/state.json" > /dev/null || fail "recorded TopoMojo's ISO copy for deletion"
pass "setup copies the ISO into TopoMojo's public ISO folder and doesn't record it for deletion"

topo ""; grep -v '^Pod__IsoStore=' "$PROFILE/topomojo.conf" > "$WORK/t"; { cat "$WORK/t"; echo 'Pod__IsoStore=[ds] crucible-dev-xyz/topomojo/iso'; } > "$PROFILE/topomojo.conf"
out=$(run 'check_topomojo_profile; echo "fails=$FAILS"'); [[ "$out" != *"fails=0"* ]] || fail "accepted an IsoStore below the topomojo folder: $out"
pass "preflight refuses an IsoStore other than the topomojo folder, where setup puts the ISO"

# ---------------------------------------------------------------- dry run
reset_fake; vm crucible-test-xyz-a u1 home1
out=$(run 'DRY_RUN=1; echo "uuid=[$(vm_uuid crucible-test-xyz-a 2>/dev/null)]"'); [[ "$out" == *"uuid=[]"* ]] || fail "dry-run vm_uuid captured text: $out"
pass "dry-run reads return nothing to callers"

state "${S/\"vc1\"/\"vc-other\"}"
if run 'DRY_RUN=1; [[ ! -f "$STATE_FILE" ]] || check_state_target setup' > "$WORK/out"; then fail "setup --dry-run ignored a state made on another vCenter"; fi
pass "setup --dry-run also refuses a state made on another vCenter"

# ---------------------------------------------------------------- per-developer sandbox
out=$(run 'echo "$SDDC_DS_DIR|$SDDC_VM_FOLDER|$NAME_TINYCORE|$NAME_TOPO_TEMPLATE|$TOPO_TENANT"')
[[ "$out" == "crucible-dev-xyz|/SDDC-Datacenter/vm/Workloads/crucible-dev-xyz|crucible-test-xyz-tinycore|crucible-test-xyz-tinycore-topomojo-t|mojoxyzz" ]] || fail "names not derived from SDDC_DEV_ID: $out"
out=$(run 'ENV_NAME=u; set_sandbox_names; echo "$NAME_TOPO_TEMPLATE"'); [[ "$out" == crucible-test-xyz-tinycore-topomojo-u ]] || fail "the TopoMojo template is shared between profiles: $out"
out=$(DEV=abc run 'echo "$TOPO_TENANT"'); [[ "$out" == mojozgzhzi ]] || fail "hex letters in the id were not escaped out of the tenant: $out"
pass "the sandbox folders, VM names and TopoMojo tenant are derived from SDDC_DEV_ID, with no hex letter in the tenant, and the TopoMojo template is per profile"

# every 2-letter id, plus ids that a plain shift or a careless escape would merge, must give distinct, non-hex tenants
{ for a in {a..z}; do for b in {a..z}; do echo "$a$b"; done; done; printf '%s\n' abc ghi zgh azg zzz zgzg gzg; } > "$WORK/ids"
tenants=$(run 'while read -r i; do SDDC_DEV_ID=$i SDDC_DS_DIR= SDDC_VM_FOLDER=; set_sandbox_names; echo "$TOPO_TENANT"; done < "$WORK/ids"')
[[ -z "$(sort <<< "$tenants" | uniq -d)" ]] || fail "two ids gave one tenant: $(sort <<< "$tenants" | uniq -d | head -3)"
[[ "$(wc -l <<< "$tenants")" -eq "$(sort -u "$WORK/ids" | wc -l)" ]] || fail "not one tenant per id: $(head -3 <<< "$tenants")"
! grep -q '[0-9a-f]' <<< "$tenants" || fail "a tenant has a hex letter: $(grep '[0-9a-f]' <<< "$tenants" | head -3)"
pass "different SDDC_DEV_IDs always give different TopoMojo tenants, none with a hex letter"

for o in "SDDC_DS_DIR=crucible-dev-tim" "SDDC_DS_DIR=crucible-dev" "SDDC_DS_DIR=other-dir" "SDDC_DS_DIR=crucible-dev-tim/crucible-dev-xyz" \
         "SDDC_DS_DIR=Crucible-Dev-Tim/crucible-dev-xyz" "SDDC_VM_FOLDER=/DC/vm/crucible-dev-tim" "SDDC_VM_FOLDER=/DC/vm/Workloads" \
         "SDDC_VM_FOLDER=/DC/vm/crucible-dev-xyz/../Production" "SDDC_DS_DIR=crucible-dev-xyz/.." "SDDC_DS_DIR=crucible-dev-xyz//x" \
         "SDDC_DS_DIR=crucible-dev-xyz/" "SDDC_VM_FOLDER=/DC/vm/crucible-dev-xyz/"; do
    out=$(export "$o"; run 'echo NAMED') || true
    [[ "$out" != *NAMED* && ( "$out" == *crucible-dev-xyz* || "$out" == *"plain path"* ) ]] || fail "accepted the override $o: $out"
done
out=$(SDDC_VM_FOLDER=/DC/vm/crucible-dev-xyz/ run 'echo NAMED') || true; [[ "$out" == *"trailing slash"* ]] || fail "a trailing slash was not named as the problem: $out"
out=$(SDDC_DS_DIR=sub/crucible-dev-xyz SDDC_VM_FOLDER=/DC/vm/crucible-dev-xyz run 'assert_deletable sub/crucible-dev-xyz/caster/x.iso && echo OK'); [[ "$out" == *OK* ]] || fail "refused an override that keeps xyz's folder: $out"
pass "SDDC_DS_DIR and SDDC_VM_FOLDER overrides must keep the developer's own folder and can't point at another's"

for id in "" ARW a abcde ar1 'a-b'; do
    out=$(DEV="$id" run 'set_sandbox_names; echo NAMED') || true
    [[ "$out" != *NAMED* && "$out" == *SDDC_DEV_ID* ]] || fail "accepted SDDC_DEV_ID='$id': $out"
done
pass "SDDC_DEV_ID is required and must be 2-4 lowercase letters"

for p in crucible-test-tim-tinycore crucible-test-tinycore crucible-dev-tim/caster/x.iso /SDDC-Datacenter/vm/Workloads/crucible-dev-tim; do
    out=$(run "assert_sandbox '$p'; echo ALLOWED") || true; [[ "$out" != *ALLOWED* ]] || fail "assert_sandbox allowed $p, which isn't xyz's"
done
out=$(run 'assert_sandbox crucible-test-xyz-tinycore && assert_sandbox crucible-dev-xyz/caster && echo ALLOWED'); [[ "$out" == *ALLOWED* ]] || fail "assert_sandbox refused xyz's own objects: $out"
pass "the write guard refuses another developer's names and the old shared ones"

reset_fake; state "${S/\"devId\":\"xyz\"/\"devId\":\"tim\"}"; vm crucible-test-xyz-a u1 home1
if run cmd_clean > "$WORK/out"; then fail "clean ran on a state made with another SDDC_DEV_ID"; fi
grep -q "SDDC_DEV_ID=tim" "$WORK/out" || fail "no reason given for another SDDC_DEV_ID: $(cat "$WORK/out")"
! grep -qE '^(vm.destroy|datastore.rm)' "$FAKE/log" || fail "clean touched objects of a state made with another SDDC_DEV_ID"
reset_fake; state '{"vcHost":"vc1","dsName":"ds","viewId":"x","vms":[],"files":[],"topomojo":{"workspaceId":"w1"}}'
if run 'check_state_target setup' > "$WORK/out"; then fail "setup bound a pre-SDDC_DEV_ID state that records a TopoMojo workspace"; fi
reset_fake; state '{"vcHost":"vc1","dsName":"ds","viewId":"x","vms":[],"files":[]}'
run 'check_state_target setup' > "$WORK/out" || fail "setup refused an empty pre-SDDC_DEV_ID state: $(cat "$WORK/out")"
jq -e '.devId == "xyz"' "$WORK/state.json" > /dev/null || fail "setup did not record SDDC_DEV_ID: $(cat "$WORK/state.json")"
reset_fake; state '{"vcHost":"vc1","dsName":"ds","viewId":"x","vms":[],"files":[]}'
run cmd_clean > "$WORK/out" || fail "clean refused an empty pre-SDDC_DEV_ID state: $(cat "$WORK/out")"
[[ ! -f "$WORK/state.json" ]] || fail "clean left an empty pre-SDDC_DEV_ID state behind"
pass "a state is bound to the SDDC_DEV_ID that made it, and one from before SDDC_DEV_ID is bound only when empty"

mkdir -p "$WORK/repo/Crucible.AppHost/resources/api/config/local/t" "$WORK/repo/scripts/sddc"
printf '{"devId":"tim"}\n' > "$WORK/repo/scripts/sddc/.state-t.json"
out=$(DEV= run 'REPO_ROOT="$WORK/repo"; SCRIPT_DIR="$WORK/repo/scripts"; parse_args status t; echo "id=$SDDC_DEV_ID $NAME_TINYCORE"')
[[ "$out" == *"id=tim crucible-test-tim-tinycore"* ]] || fail "status did not take SDDC_DEV_ID from the state: $out"
mkdir -p "$WORK/repo/Crucible.AppHost/resources/api/config/local/u"
out=$(DEV= run 'REPO_ROOT="$WORK/repo"; SCRIPT_DIR="$WORK/repo/scripts"; parse_args preflight u; echo PARSED') || true
[[ "$out" != *PARSED* && "$out" == *"set SDDC_DEV_ID"* ]] || fail "ran without SDDC_DEV_ID or a state to read it from: $out"
pass "without SDDC_DEV_ID the id comes from the state, and with neither the script stops"

out=$(run 'REPO_ROOT="$WORK/repo"; SCRIPT_DIR="$WORK/repo/scripts"; parse_args status u; echo "$VIEW_NAME|$TOPO_WORKSPACE_NAME"')
[[ "$out" == *"SDDC Console Test (xyz, u)|crucible-test-xyz SDDC lab (u)"* ]] || fail "the Player view and TopoMojo workspace names don't carry the id: $out"
reset_fake; state "${S/\"devId\":\"xyz\"/\"devId\":\"tim\"}"
out=$(run 'warn_state_dev'); [[ "$out" == *"SDDC_DEV_ID=tim"* ]] || fail "no warning for a state made with another id: $out"
reset_fake; state "$S"; out=$(run 'warn_state_dev'); [[ -z "$out" ]] || fail "warned for a state made with this id: $out"
topo ""; sed -i "s/^Core__Tenant=.*/Core__Tenant=mojotst/" "$PROFILE/topomojo.conf"; out=$(run 'check_topomojo_profile' || true); [[ "$out" == *"set Core__Tenant=mojoxyzz"* ]] || fail "the tenant failure doesn't give the line to set: $out"
topo ""
pass "the view and workspace names carry the id, status and preflight warn about a state made with another id, and a wrong tenant names the fix"

# ---------------------------------------------------------------- Debian desktop
DEB=debian-live-13.8.0-amd64-xfce.iso
deb_sums() { printf '%s  debian-live-13.8.0-amd64-lxqt.iso\n%s *%s\n%s  %s.contents\n' aaa "$(printf deb | sha256sum | awk '{print $1}')" "$DEB" bbb "$DEB"; }
reset_fake
out=$(DEBIAN=1 run 'state_init; check_state_target setup; curl() { deb_sums; }; fetch() { printf deb > "$2"; }; seed_debian') || fail "seeding Debian failed: $out"
grep -qE "^datastore.upload .* crucible-dev-xyz/caster/iso/$DEB$" "$FAKE/log" || fail "the Xfce ISO named in SHA256SUMS was not uploaded to the sandbox: $(cat "$FAKE/log")"
grep -qE "^vm.create .*-c 2 -m 2048 -g debian11_64Guest .*\[ds\] crucible-dev-xyz/caster/iso/$DEB crucible-test-xyz-debian$" "$FAKE/log" || fail "the Debian VM was not made in the sandbox from that ISO: $(cat "$FAKE/log")"
jq -e --arg p "crucible-dev-xyz/caster/iso/$DEB" '(.files | index($p)) and any(.vms[]; .name == "crucible-test-xyz-debian" and .uuid)' "$WORK/state.json" >/dev/null || fail "the Debian ISO and VM were not recorded for clean: $(cat "$WORK/state.json")"
reset_fake
out=$(DEBIAN=1 run 'state_init; check_state_target setup; curl() { printf "aaa  debian-live-13.8.0-amd64-lxqt.iso\n"; }; seed_debian; echo DONE') || fail "a missing Debian ISO stopped setup: $out"
[[ "$out" == *DONE* && "$out" == *"skipped crucible-test-xyz-debian"* ]] && ! grep -q '^vm.create' "$FAKE/log" || fail "with no Xfce ISO listed, Debian was not skipped with a warning: $out"
reset_fake; mkdir -p "$WORK/cache"; echo iso > "$WORK/cache/TinyCore-15.0.iso"
out=$(run 'state_init; check_state_target setup; verify_pinned_sha256() { :; }; fetch() { :; }; seed_debian() { echo SEEDED; }; build_sandbox' || true)
[[ "$out" != *SEEDED* ]] || fail "SDDC_DEBIAN=0 still seeded Debian"
reset_fake; touch "$FAKE/vm-crucible-test-xyz-debian"
out=$(DEBIAN=1 run 'state_init; check_state_target setup; curl() { echo CURL; }; fetch() { echo FETCH; }; seed_debian') || fail "an existing Debian VM failed seeding: $out"
[[ "$out" != *CURL* && "$out" != *FETCH* && "$out" == *"crucible-test-xyz-debian ready"* ]] && ! grep -qE '^(datastore.upload|vm.create)' "$FAKE/log" ||
    fail "an existing Debian VM still looked up, downloaded or uploaded an ISO: $out $(cat "$FAKE/log")"
out=$(run "curl() { printf '%s\n' \"\$*\"; }; fetch http://x/big.iso '$WORK/cache/big.iso'")  || true
[[ "$out" == *"-C -"* && "$out" == *"--speed-limit"* && "$out" != *" -m "* ]] || fail "downloads are not resumable, or still have a total time limit: $out"
pass "setup seeds a Debian live Xfce VM from the ISO SHA256SUMS names, leaves an existing VM's ISO alone, resumes downloads, records it for clean, skips it with a warning when none is listed, and SDDC_DEBIAN=0 skips it"

# ---------------------------------------------------------------- Ubuntu
# a small OVF like the cloud image's: a network section, a disk Item and an Ethernet Item
ovf_sample() { printf '%s\n' '<Envelope>' '  <NetworkSection>' '    <Network ovf:name="VM Network"/>' '  </NetworkSection>' \
    '  <VirtualHardwareSection ovf:transport="iso">' '      <Item>' '        <rasd:ResourceType>17</rasd:ResourceType>' '      </Item>' \
    '      <Item ovf:required="false">' '        <rasd:Connection>VM Network</rasd:Connection>' '        <rasd:ResourceType>10</rasd:ResourceType>' \
    '      </Item>' '  </VirtualHardwareSection>' '</Envelope>'; }
ovf_sample > "$WORK/s.ovf"
out=$(run "drop_ovf_nic '$WORK/s.ovf'")
[[ "$out" != *NetworkSection* && "$out" != *"ResourceType>10<"* && "$out" == *"ResourceType>17<"* && "$out" == *"</VirtualHardwareSection>"* ]] ||
    fail "drop_ovf_nic did not drop only the network section and the Ethernet Item: $out"
pass "the OVF loses its network section and Ethernet Item, and keeps every other Item"

# a cached OVA holding that descriptor, a manifest and a disk
ubuntu_ova() { mkdir -p "$WORK/ova" "$WORK/cache"; ovf_sample > "$WORK/ova/u.ovf"; echo sums > "$WORK/ova/u.mf"; echo disk > "$WORK/ova/u.vmdk"
    tar -cf "$WORK/cache/ubuntu-24.04-server-cloudimg-amd64.ova" -C "$WORK/ova" u.ovf u.mf u.vmdk; }
reset_fake; ubuntu_ova; rm -f "$FAKE/proxy.log"
printf 'HTTPS_PROXY=socks5://gw.example:1080\nNO_PROXY=localhost\n' >> "$PROFILE/player-vm-api.conf"
out=$(run 'state_init; check_state_target setup; verify_sha256() { :; }; seed_ubuntu') || fail "seeding Ubuntu failed: $out"
opts="$WORK/cache/ubuntu-import-options.json"
jq -e '.NetworkMapping == [] and .PowerOn == false and .MarkAsTemplate == false and .Name == "crucible-test-xyz-ubuntu"
    and (.PropertyMapping[] | select(.Key == "hostname") | .Value) == "crucible-test-xyz-ubuntu"' "$opts" >/dev/null || fail "the import options are wrong: $(cat "$opts")"
ud=$(jq -r '.PropertyMapping[] | select(.Key == "user-data") | .Value' "$opts" | base64 -d)
[[ "$ud" == "#cloud-config"* && "$ud" == *"expire: false"* && "$ud" == *"{name: ubuntu, password: password, type: text}"* ]] || fail "the cloud-init user-data does not set a lasting login: $ud"
grep -q NetworkSection "$FAKE/imported.ovf" && fail "the imported OVF still has its network"
[[ ! -e "$WORK/cache/ubuntu-ovf/u.mf" && ! -e "$WORK/cache/ubuntu-ovf/u.ovf" && -e "$WORK/cache/ubuntu-ovf/u.vmdk" ]] || fail "the manifest or the original descriptor was kept: $(ls "$WORK/cache/ubuntu-ovf")"
grep -qE "^import.ovf -options $opts -pool /DC/host/Cl/Resources/Pool -ds ds -folder /SDDC-Datacenter/vm/Workloads/crucible-dev-xyz -name crucible-test-xyz-ubuntu $WORK/cache/ubuntu-ovf/ubuntu.ovf$" "$FAKE/log" ||
    fail "Ubuntu was not imported into the sandbox: $(cat "$FAKE/log")"
grep -q '^vm.power -on /SDDC-Datacenter/vm/Workloads/crucible-dev-xyz/crucible-test-xyz-ubuntu' "$FAKE/log" || fail "Ubuntu was not powered on: $(cat "$FAKE/log")"
grep -q 'markastemplate' "$FAKE/log" && fail "Ubuntu was still marked as a template"
jq -e 'any(.vms[]; .name == "crucible-test-xyz-ubuntu" and .uuid)' "$WORK/state.json" >/dev/null || fail "Ubuntu was not recorded for clean: $(cat "$WORK/state.json")"
grep -q '^import.ovf proxy=socks5://gw.example:1080 no=localhost$' "$FAKE/proxy.log" || fail "the disk import did not go through the profile's proxy: $(cat "$FAKE/proxy.log" 2>/dev/null)"
sed -i '/PROXY=/d' "$PROFILE/player-vm-api.conf"
pass "setup imports Ubuntu without its NIC, with a cloud-init login that doesn't expire, through the profile's proxy, powers it on and records it"

reset_fake; ubuntu_ova
out=$(FAKE_IMPORT_FAIL=1 run 'state_init; check_state_target setup; verify_sha256() { :; }; seed_ubuntu; echo DONE') || true
[[ "$out" == *DONE* && "$out" == *"crucible-test-xyz-ubuntu was not imported"*SDDC_HOST_PROXY* ]] && ! grep -q '^vm.power' "$FAKE/log" ||
    fail "a failed Ubuntu import did not warn and skip: $out"
reset_fake; ubuntu_ova; touch "$FAKE/vm-crucible-test-xyz-ubuntu"; echo true > "$FAKE/crucible-test-xyz-ubuntu.config.template"
out=$(run 'state_init; check_state_target setup; verify_sha256() { :; }; seed_ubuntu; echo DONE') || true
[[ "$out" == *DONE* && "$out" == *"is a template from an older setup"* ]] && ! grep -qE '^(import.ovf|vm.power)' "$FAKE/log" ||
    fail "an old Ubuntu template was not left alone with a warning: $out"
rm -f "$FAKE/crucible-test-xyz-ubuntu.config.template"
reset_fake; mkdir -p "$WORK/ova"; rm -f "$WORK/ova"/*; echo disk > "$WORK/ova/u.vmdk"; tar -cf "$WORK/cache/ubuntu-24.04-server-cloudimg-amd64.ova" -C "$WORK/ova" u.vmdk
out=$(run 'state_init; check_state_target setup; verify_sha256() { :; }; seed_ubuntu; echo DONE') || true
[[ "$out" == *DONE* && "$out" == *"does not hold one OVF descriptor"* ]] && ! grep -q '^import.ovf' "$FAKE/log" || fail "an OVA without a descriptor did not warn and skip: $out"
reset_fake; for v in tinycore ubuntu; do touch "$FAKE/vm-crucible-test-xyz-$v"; echo "4230CCCC-0000-0000-0000-00000000000${#v}" > "$FAKE/crucible-test-xyz-$v.config.uuid"; done
echo true > "$FAKE/crucible-test-xyz-ubuntu.config.template"
out=$(run 'state_init; get_token() { :; }; ensure_view() { VIEW_ID=v; }; ensure_team() { :; }; ensure_vm_app() { :; }; register_vm() { echo "REG $1"; }; register_player')
[[ "$out" == *"REG crucible-test-xyz-tinycore"* && "$out" != *"REG crucible-test-xyz-ubuntu"* ]] || fail "an old Ubuntu template was registered in Player: $out"
rm -f "$FAKE/crucible-test-xyz-ubuntu.config.template"
pass "a failed Ubuntu import or an OVA without a descriptor only warns, and a template left by an older setup is neither powered on nor registered"

reset_fake; for v in tinycore ubuntu; do touch "$FAKE/vm-crucible-test-xyz-$v"; echo "4230CCCC-0000-0000-0000-00000000000${#v}" > "$FAKE/crucible-test-xyz-$v.config.uuid"; done
out=$(run 'state_init; get_token() { :; }; ensure_view() { VIEW_ID=v; }; ensure_team() { :; }; ensure_vm_app() { :; }; register_vm() { echo "REG $1 $2"; }; register_player')
[[ "$out" == *"REG crucible-test-xyz-tinycore "* && "$out" == *"REG crucible-test-xyz-ubuntu 4230cccc-"* && "$out" != *debian* ]] ||
    fail "Player registration did not take Ubuntu, or took a Debian VM that isn't there: $out"
pass "Player registers the Ubuntu VM with TinyCore, and skips seed VMs that don't exist"

# ---------------------------------------------------------------- Player VM app
# vm_app <team instances json> <view apps json>: run ensure_vm_app against canned Player answers; writes go to the log
vm_app() {
    reset_fake
    INST="$1" APPS="$2" run '
        VIEW_ID=v1; TEAM_ID=t1; PLAYER_API=http://p; VM_UI=http://vm
        api() { API_CODE=200; case "$2" in
            */teams/t1/application-instances) API_BODY=$INST ;;
            */application-templates) API_BODY='"'"'[{"id":"dash","name":"Dashboard","url":"http://dash/views/{viewId}"},{"id":"map","name":"Map","url":"http://vm/views/{viewId}/map?{theme}"},{"id":"plain","name":"Virtual Machines","url":"http://vm/views/{viewId}"},{"id":"themed","name":"Virtual Machines","url":"http://vm/views/{viewId}?{theme}"}]'"'"' ;;
            */views/v1/applications) API_BODY=$APPS ;;
            *) API_CODE=404; API_BODY="" ;; esac; }
        api_write() { printf "api %s %s %s\n" "$1" "$2" "${3:-}" >> "$FAKE/log"; API_CODE=201; API_BODY='"'"'{"id":"new-app"}'"'"'; }
        ensure_vm_app'
}
out=$(vm_app '[]' '[]')
grep -qF 'api POST http://p/api/views/v1/applications {"applicationTemplateId":"themed"}' "$FAKE/log" || fail "the VM app was not made from the themed VM template: $(cat "$FAKE/log")"
grep -qF 'api POST http://p/api/teams/t1/application-instances {"applicationId":"new-app","displayOrder":0}' "$FAKE/log" || fail "the new VM app was not put on team Admin: $(cat "$FAKE/log")"
out=$(vm_app '[]' '[{"id":"have","applicationTemplateId":"themed"}]')
! grep -q 'views/v1/applications' "$FAKE/log" && grep -qF '{"applicationId":"have","displayOrder":0}' "$FAKE/log" || fail "an existing VM app was made again or not reused: $(cat "$FAKE/log")"
out=$(vm_app '[{"url":"http://vm/views/v1/map"}]' '[]')
grep -qF '{"applicationTemplateId":"themed"}' "$FAKE/log" || fail "a Map app on the team was taken for the VM app: $(cat "$FAKE/log")"
out=$(vm_app '[{"url":"http://dash/views/v1"}]' '[]')
grep -qF '{"applicationTemplateId":"themed"}' "$FAKE/log" || fail "a Dashboard app on the team was taken for the VM app: $(cat "$FAKE/log")"
out=$(vm_app '[{"url":"http://vm/views/v1?{theme}"}]' '[]')
[[ ! -s "$FAKE/log" && "$out" == *"has the Virtual Machines app"* ]] || fail "a team that has the VM app got another: $out $(cat "$FAKE/log")"
pass "setup puts a Virtual Machines app (the themed VM UI template, not the map or the Dashboard) on team Admin, reuses one the view has, and adds nothing when the team has it"

# ---------------------------------------------------------------- downloads
want=$(printf new | sha256sum | awk '{print $1}')
printf old > "$WORK/x.ova"
out=$(run "curl() { printf '%s *x.ova\n' $want; }; fetch() { printf new > \"\$2\"; echo FETCHED; }; verify_sha256 '$WORK/x.ova' sums x.ova dl && echo VERIFIED") || fail "a stale cached download was not fetched again: $out"
[[ "$out" == *FETCHED*VERIFIED* && "$(cat "$WORK/x.ova")" == new ]] || fail "a stale cached download was not replaced: $out"
printf old > "$WORK/x.ova"
out=$(run "curl() { printf '%s *x.ova\n' $want; }; fetch() { printf bad > \"\$2\"; }; verify_sha256 '$WORK/x.ova' sums x.ova dl && echo VERIFIED") || true
[[ "$out" != *VERIFIED* && "$out" == *"checksum mismatch"* && ! -e "$WORK/x.ova" ]] || fail "a download that still mismatches was kept: $out"
pass "a cached download that no longer matches its checksums is fetched again once, and a second mismatch still fails"

# ---------------------------------------------------------------- profile
# a profile as the vSphere guided setup leaves it, plus a stale tenant, a kept uplink and a case-variant key
profile_files() {
    printf '\xef\xbb\xbfVsphere__Hosts__0__Address=vc1\nVsphere__Hosts__0__DsName=ds\nVsphere__Hosts__0__Username=u\nVsphere__Hosts__0__Password=s3cret-pw\nVsphere__Hosts__0__Enabled=true\nProxmox__Enabled=false\n' > "$PROFILE/player-vm-api.conf"
    printf 'Pod__Url=https://vc1/sdk\nPod__Password=t0po-pw\ncore__tenant=mojotst\nPod__PoolPath=DC/Cluster\nPod__VmStore=[ds] topomojo\nPod__DiskStore=[ds] topomojo\nPod__IsoStore=[ds] topomojo\n# Core__ConsoleHost=<console-proxy-host>\nPod__Uplink=my-uplink\n' > "$PROFILE/topomojo.conf"
    chmod 600 "$PROFILE/topomojo.conf"
    rm -f "$PROFILE"/*.bak-*
}
profile_files
before=$(cat "$PROFILE/topomojo.conf" "$PROFILE/player-vm-api.conf")
out=$(SDDC_CONSOLE_HOST=proxy.example run 'DRY_RUN=1; cmd_profile') || fail "profile --dry-run failed: $out"
[[ "$before" == "$(cat "$PROFILE/topomojo.conf" "$PROFILE/player-vm-api.conf")" ]] || fail "profile --dry-run changed the profile"
[[ "$out" == *"Core__Tenant: mojotst -> mojoxyzz"* ]] || fail "profile --dry-run did not show the tenant change: $out"
ls "$PROFILE"/*.bak-* >/dev/null 2>&1 && fail "profile --dry-run made a backup"
out=$(SDDC_CONSOLE_HOST=proxy.example run 'cmd_profile') || fail "profile failed: $out"
[[ "$out" != *s3cret-pw* && "$out" != *t0po-pw* ]] || fail "profile printed a password: $out"
c="$PROFILE/topomojo.conf"; p="$PROFILE/player-vm-api.conf"
for kv in Core__Tenant=mojoxyzz Pod__PoolPath=DC/Cl/Pool 'Pod__VmStore=[ds] crucible-dev-xyz/topomojo' 'Pod__DiskStore=[ds] crucible-dev-xyz/topomojo' \
          'Pod__IsoStore=[ds] crucible-dev-xyz/topomojo' Core__ConsoleHost=proxy.example Pod__Uplink=my-uplink Pod__IsNsxNetwork=true \
          Pod__Vlan__Reservations__0__Name=bridge-net Core__Expirations__DryRun=true Pod__Password=t0po-pw; do
    grep -qxF "$kv" "$c" || fail "topomojo.conf lacks $kv: $(cat "$c")"
done
for kv in RewriteHost__RewriteHost=true RewriteHost__RewriteHostUrl=proxy.example RewriteHost__RewriteHostQueryParam=vmhost Vsphere__Hosts__0__Password=s3cret-pw; do
    grep -qxF "$kv" "$p" || fail "player-vm-api.conf lacks $kv: $(cat "$p")"
done
[[ $(grep -ci '^core__tenant=' "$c") == 1 ]] || fail "the tenant is set on more than one line: $(cat "$c")"
grep -qxF '# Core__ConsoleHost=<console-proxy-host>' "$c" || fail "profile rewrote a comment"
[[ $(head -c3 "$p" | od -An -tx1 | tr -d ' ') == efbbbf ]] || fail "profile dropped the BOM of player-vm-api.conf"
[[ $(stat -c %a "$c") == 600 ]] || fail "profile changed the mode of topomojo.conf"
[[ $(ls "$PROFILE"/topomojo.conf.bak-* | wc -l) == 1 ]] || fail "topomojo.conf was not backed up once"
grep -qx 'core__tenant=mojotst' "$PROFILE"/topomojo.conf.bak-* || fail "the backup is not the old file"
out=$(run 'check_topomojo_profile; check_player_vm_profile' || true)
[[ "$out" != *FAIL* ]] || fail "preflight's profile checks fail after profile: $out"
rm -f "$PROFILE"/*.bak-*
out=$(run 'cmd_profile') || fail "a second profile run failed: $out"
[[ "$out" == *"0 change(s) made."* ]] && ! ls "$PROFILE"/*.bak-* >/dev/null 2>&1 || fail "a second profile run changed something: $out"
pass "profile writes the sandbox and console settings preflight checks, keeps set NSX values, comments, BOM, mode and passwords, backs up once, and dry-run writes nothing"

profile_files; sed -i '/RewriteHost/d' "$PROFILE/player-vm-api.conf"
out=$(SDDC_CONSOLE_HOST= run 'is_tty() { false; }; cmd_profile; echo DONE') || true
[[ "$out" != *DONE* && "$out" == *"set SDDC_CONSOLE_HOST"* ]] || fail "profile ran without a console proxy: $out"
out=$(SDDC_CONSOLE_HOST='proxy.example/x' run 'cmd_profile; echo DONE') || true
[[ "$out" != *DONE* ]] || fail "profile took a console proxy that is not a host: $out"
rm -f "$PROFILE/player-vm-api.conf"
out=$(NO_LOAD=1 run 'is_tty() { false; }; cmd_profile; echo DONE') || true
[[ "$out" != *DONE* && "$out" == *"configure-hypervisors.sh sddc --profile t"* ]] || fail "profile without a profile and a terminal did not point at the guided setup: $out"
printf 'Vsphere__Hosts__0__Address=vc1\nVsphere__Hosts__0__DsName=ds\nVsphere__Hosts__0__Username=u\nVsphere__Hosts__0__Password=s3cret-pw\n' > "$PROFILE/player-vm-api.conf"
topo ""
pass "profile refuses without a console proxy host, with a bad one, and without a profile when it can't run the guided setup"

# ---------------------------------------------------------------- ESXi host proxy
profile_files
out=$(SDDC_CONSOLE_HOST=proxy.example SDDC_HOST_PROXY=socks5://gw.example:1080 run 'cmd_profile') || fail "profile with a host proxy failed: $out"
grep -qxF HTTPS_PROXY=socks5://gw.example:1080 "$PROFILE/player-vm-api.conf" && grep -qxF NO_PROXY=localhost,127.0.0.1 "$PROFILE/player-vm-api.conf" ||
    fail "profile did not write the host proxy: $(cat "$PROFILE/player-vm-api.conf")"
grep -q PROXY "$PROFILE/topomojo.conf" && fail "profile put the host proxy in topomojo.conf"
sed -i 's/^NO_PROXY=.*/NO_PROXY=localhost,10.0.0.9/' "$PROFILE/player-vm-api.conf"
out=$(SDDC_HOST_PROXY=socks5://gw2.example:1080 run 'cmd_profile') || fail "a second profile with a host proxy failed: $out"
grep -qxF HTTPS_PROXY=socks5://gw2.example:1080 "$PROFILE/player-vm-api.conf" && grep -qxF NO_PROXY=localhost,10.0.0.9 "$PROFILE/player-vm-api.conf" ||
    fail "a new proxy was not set, or a set NO_PROXY was not kept: $(cat "$PROFILE/player-vm-api.conf")"
out=$(run 'cmd_profile') || fail "profile with the proxy only in the profile failed: $out"
grep -qxF HTTPS_PROXY=socks5://gw2.example:1080 "$PROFILE/player-vm-api.conf" || fail "profile dropped the profile's proxy when SDDC_HOST_PROXY is unset"
out=$(SDDC_HOST_PROXY='gw.example:1080' run 'cmd_profile; echo DONE') || true
[[ "$out" != *DONE* && "$out" == *"socks5://host:port or http://host:port"* ]] || fail "profile took a host proxy without a scheme: $out"
out=$(SDDC_HOST_PROXY='' run 'cmd_profile') || fail "profile clearing the host proxy failed: $out"
grep -qx 'HTTPS_PROXY=' "$PROFILE/player-vm-api.conf" || fail "SDDC_HOST_PROXY='' did not clear the saved proxy: $(cat "$PROFILE/player-vm-api.conf")"
out=$(SDDC_HOST_PROXY=socks5h://gw3.example:1080 run 'cmd_profile') || fail "profile with a socks5h proxy failed: $out"
grep -qxF HTTPS_PROXY=socks5://gw3.example:1080 "$PROFILE/player-vm-api.conf" || fail "a socks5h proxy was not written as socks5, which .NET reads: $(cat "$PROFILE/player-vm-api.conf")"
out=$(SDDC_HOST_PROXY=https://gw.example:443 run 'cmd_profile; echo DONE') || true
[[ "$out" != *DONE* ]] || fail "profile took an https:// proxy, which .NET does not read: $out"
out=$(SDDC_HOST_PROXY=socks4a://gw.example:1080 run 'cmd_profile; echo DONE') || true
[[ "$out" != *DONE* ]] || fail "profile took a socks4a:// proxy, which govc does not read: $out"
profile_files
out=$(SDDC_CONSOLE_HOST=proxy.example run 'cmd_profile') || fail "profile without a host proxy failed: $out"
grep -q PROXY "$PROFILE/player-vm-api.conf" && fail "profile wrote a proxy no one gave: $(cat "$PROFILE/player-vm-api.conf")"
pass "profile writes an optional ESXi host proxy to player-vm-api.conf only, keeps a set NO_PROXY and the profile's proxy, clears it when given empty, writes socks5h as socks5, and refuses schemes .NET ignores"

hosts_stub='vc_read() { [[ "$1 $2 $3 $4" == "ls -t HostSystem /DC/host/Cl" ]] && printf "/DC/host/Cl/esx1\n/DC/host/Cl/esx2\n"; }'
out=$(run "$hosts_stub"'; curl() { printf "%s\n" "$*" >> "$FAKE/log"; printf 200; }; FAILS=0; check_esxi_reach; echo "fails=$FAILS"')
[[ "$out" == *"all 2 ESXi host(s) answer on 443"* && "$out" != *through* && "$out" == *fails=0* ]] || fail "reachable hosts were not reported ok: $out"
profile_files; printf 'HTTPS_PROXY=socks5://gw.example:1080\n' >> "$PROFILE/player-vm-api.conf"; : > "$FAKE/log"
out=$(run "$hosts_stub"'; curl() { printf "%s\n" "$*" >> "$FAKE/log"; [[ "$*" == *esx2* ]] && printf 000 || printf 200; }; FAILS=0; check_esxi_reach; echo "fails=$FAILS"')
[[ "$out" == *"FAIL  ESXi host(s) not reachable through socks5://gw.example:1080: esx2"* && "$out" == *fails=1* ]] || fail "a host down through the proxy did not fail preflight: $out"
grep -q -- '--proxy socks5h://gw.example:1080 https://esx1/' "$FAKE/log" || fail "the check did not go through the proxy, resolving names on its far side: $(cat "$FAKE/log")"
profile_files
out=$(run "$hosts_stub"'; curl() { printf 000; }; FAILS=0; check_esxi_reach; echo "fails=$FAILS"')
[[ "$out" == *"warn  ESXi host(s) not reachable from here: esx1 esx2"*"SDDC_HOST_PROXY"* && "$out" == *fails=0* ]] || fail "unreachable hosts without a proxy did not warn: $out"
pass "preflight checks every ESXi host of the sandbox cluster on 443, through the profile's proxy (failing) or directly (warning)"

mkdir -p "$WORK/repo2/scripts"
out=$(run 'REPO_ROOT="$WORK/repo2"; SCRIPT_DIR="$WORK/repo2/scripts"; parse_args profile newenv; echo PARSED') || true
[[ "$out" == *PARSED* ]] || fail "profile refused an env with no profile directory yet: $out"
pass "profile parses for an env whose profile does not exist yet"

printf '\n%d checks passed\n' "$PASSES"
