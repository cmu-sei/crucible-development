# Local API configuration profiles

This opt-in feature configures the hypervisor settings for `topomojo`,
`player-vm-api`, and `caster-api`. The AppHost retains its existing API defaults,
database wiring, endpoints, authentication, and resource dependencies.

## Guided setup

From the repository root:

```bash
./scripts/configure-hypervisors.sh
# Or go straight to a backend:
./scripts/configure-hypervisors.sh proxmox
./scripts/configure-hypervisors.sh vsphere --profile lab-a
```

The menu offers configure, select, disable, and quit. Setup asks once for the
connection details and fills all three app templates, then selects the profile.
Proxmox asks for host, port, token, VM/disk storage, and ISO storage. vSphere asks
for host, username, password, datastore, and pool path. Enter hostnames or IPs without
a URL scheme or path. The Proxmox port defaults to `443`, matching the reverse proxy
installed by the provisioning script; use `8006` when connecting directly to PVE.
Pool paths may omit a resource pool or include nested pools.
Proxmox and vSphere are the only starting templates. Local profile names are arbitrary;
customize the generated files for other environments as described below.

Passwords and tokens are hidden during entry. Proxmox defaults come from the current
`PROXMOX_HOST` / `PROXMOX_API_TOKEN` environment, then the saved shell configuration:
`PROXMOX_CONFIG_FILE` if specified, otherwise `Crucible.AppHost/resources/proxmox/config`
or `~/.crucible-proxmox`. These are the same files used by the provisioning script.

If files already exist, setup offers **keep** (default), **regenerate**, or **cancel**.
Keeping selects them without edits. Regenerating asks for connection details again,
saves private timestamped `.bak` copies, and replaces the matching files from templates.
Cancellation leaves the files and selection unchanged.
Advanced settings are edited directly in the local `.conf` files; there is no separate
saved-answer file. Regeneration replaces those manual edits, so keep the files to retain
them or recover the edits from the backups.

Guided setup requires a terminal. Switching existing profiles, manual initialization,
and the provisioning script's automatic profile preparation also work without one.

## Manual initialization and selection

```bash
./scripts/configure-hypervisors.sh list
./scripts/configure-hypervisors.sh init proxmox
./scripts/configure-hypervisors.sh init vsphere --profile lab-a
```

The initializer copies `templates/<template>/*.conf.template` into
`local/<profile>/*.conf`. Existing files are preserved. New directories use mode
`0700` and files use `0600`. It does not select the profile or change launch settings.
Only the templates and this guide belong in Git: the entire `local/` directory is
ignored, including temporary files and backups. Do not force-add local profiles.

Edit the local files and replace `<placeholders>`, then select:

```bash
./scripts/toggle-hypervisor.sh lab-a
```

Selection updates the ignored AppHost `appsettings.Development.json`. It requires
and validates files for enabled supported apps selected by the base/local launch
settings and current launch environment, rejecting unfilled template placeholders.
Disabled or unlaunched apps are skipped.
AppHost validates again against
the actual apps launched, including settings supplied later by tasks or user secrets.
Changing the shared profile clears per-app profile overrides, but preserves their
disable flags. Run the toggle before adding per-app overrides.

Switching an existing profile does not prompt or rewrite its files.
`toggle-hypervisor.sh` without arguments opens the guided menu. Selecting `proxmox`
or `vsphere` before that profile exists opens setup for that backend.

Restart Aspire after editing files or selection. There is no live reload.
The scripts do not restart running services. Script updates preserve settings values,
but rewrite the JSON formatting and remove comments.

## Global and per-app settings

File configuration is disabled unless `Launch.ApiConfig.Enabled` is `true`.
Supported apps inherit the shared profile, including apps registered but left
stopped (for example by `Launch.AddAllApplications`), so starting one by hand from the
dashboard uses the profile too:

```json
{
  "Launch": {
    "ApiConfig": {
      "Enabled": true,
      "Profile": "proxmox",
      "Apps": {
        "player-vm-api": { "Profile": "hybrid" },
        "caster-api": { "Enabled": false }
      }
    }
  }
}
```

Create and customize the local `hybrid` profile before using that override; see below.
Player VM and Caster can use both backends. TopoMojo requires a single backend.

```bash
./scripts/toggle-hypervisor.sh remove
```

This sets the global switch to `false`, retaining local files. Global disable wins
over per-app settings. Disabled or unregistered apps do not read profile files, and an
app registered but left stopped skips a profile that has no file for it; only a selected
app requires its file. Disabling profile delivery does **not** disable the apps or their backends:
their own configuration and AppHost defaults apply again.

Environment variables and user secrets can override AppHost launch settings.
For example, `Launch__ApiConfig__Enabled=false` globally disables delivery and
`Launch__ApiConfig__Apps__caster-api__Enabled=false` disables it for Caster.

## Adapting profiles for other environments

Templates are starting points, not a catalog of environments. Keep general defaults
in the apps and add only environment-specific overrides to local `.conf` files.
The wizard selects the profile when it finishes; complete any manual changes before
restarting Aspire. Choose **keep** on subsequent setup runs to retain those changes.

### VMC

Start with vSphere and give the profile a meaningful name:

```bash
./scripts/configure-hypervisors.sh vsphere --profile vmc
```

Enter your VMC host, credentials, datastore, and pool path. Example values are
`cloudadmin@vmc.local`, `WorkloadDatastore`, and
`SDDC-Datacenter/Cluster-1/Compute-ResourcePool`; use the values for your environment.
Then edit these entries in `local/vmc/` to use the datastore API for ISO uploads:

| File | Setting | Value |
|------|---------|-------|
| `topomojo.conf` | `Pod__TicketUrlHandler` | `none` |
| `topomojo.conf` | `FileUpload__UseDatastoreApi` | `true` |
| `topomojo.conf` | `FileUpload__IsoRoot` | `/mnt/vmc-iso` |
| `player-vm-api.conf` | `Vsphere__IsoUploadViaApi` | `true` |
| `player-vm-api.conf` | `Vsphere__IsoRoot` | `/mnt/vmc-iso` |

Use ISO paths appropriate to your environment. Caster needs no additional VMC-specific
changes beyond the connection and storage values entered during setup.

### Shared SDDC sandbox

On an SDDC that production also uses, keep dev work in one resource pool and one
datastore folder. `scripts/setup-crucible-sddc.sh` checks a vSphere profile for that and
builds a sandbox for each developer. Set `SDDC_DEV_ID` to your initials, or any 2-4
lowercase letters; every name the script uses on the SDDC carries it, so developers sharing an SDDC
don't share a sandbox. When it isn't set, the script reads it from the profile's state file.

Make the profile with the `sddc` guided setup:

```bash
./scripts/configure-hypervisors.sh sddc --profile <profile>
```

It asks for your id, then the vSphere questions, with the sandbox pool and
`WorkloadDatastore` as defaults. Enter your own vCenter login. Then it runs
`setup-crucible-sddc.sh profile`, which writes the settings in the table below and the
console proxy, and selects the profile. The console proxy is the host that relays ESXi
consoles. Ask the team for it, and set it in `SDDC_CONSOLE_HOST` to skip the prompt. To
fix an existing profile, run `SDDC_DEV_ID=abc ./scripts/setup-crucible-sddc.sh profile <profile>`.
It prints each change, backs up each file it changes as `<file>.bak-<time>`, and keeps
NSX values that are already set. Restart the AppHost after either one.

Player VM API sends guest file transfers, such as task scripts and their output, straight
to the ESXi host that runs the VM. On an SDDC those hosts are on a private network, so
from a laptop they can only be reached through a proxy, such as a SOCKS tunnel. The
profile command asks for that proxy (blank for none), or takes it from `SDDC_HOST_PROXY`,
for example `socks5://host.docker.internal:1080`. Use `socks5://` or `http://`, the schemes
both govc and Player VM API read. It writes `HTTPS_PROXY`, plus
`NO_PROXY=localhost,127.0.0.1` when `NO_PROXY` isn't set, into `player-vm-api.conf`.
Add any other host Player VM API must reach directly, such as a Proxmox host, to
`NO_PROXY`. Preflight checks that every ESXi host in the sandbox cluster answers on 443.

```bash
export SDDC_DEV_ID=abc
./scripts/setup-crucible-sddc.sh profile <profile>     # writes the sandbox settings into an existing profile
./scripts/setup-crucible-sddc.sh preflight <profile>   # checks only
./scripts/setup-crucible-sddc.sh setup <profile>       # folders, seed VMs, Player view, TopoMojo workspace
./scripts/setup-crucible-sddc.sh status <profile>      # console handshake per VM
./scripts/setup-crucible-sddc.sh clean <profile>       # lists what setup made, asks, removes it
```

Add `--dry-run` to print every vCenter and API write instead of making it. `clean` and
`reset` list what they will remove and ask you to type `yes`. `--yes` skips the question
for scripts; without a terminal they refuse unless it is given.

With `SDDC_DEV_ID=abc` the sandbox is:

| Object | Default |
|--------|---------|
| Resource pool (`SDDC_POOL`) | `SDDC-Datacenter/Cluster-1/CMU-Testing`, shared by all developers |
| Datastore folder (`SDDC_DS_DIR`) | `crucible-dev-abc` |
| VM folder (`SDDC_VM_FOLDER`) | `/SDDC-Datacenter/vm/Workloads/crucible-dev-abc` |
| VMs and TopoMojo template | `crucible-test-abc-*` |
| TopoMojo tenant (`Core__Tenant`) | `mojozgzhzi` |

Pick an id no other developer on the SDDC uses; the script can't see other developers'
ids, so check with the team. Different ids always give different tenants.

You can override `SDDC_POOL`, `SDDC_DS_DIR` and `SDDC_VM_FOLDER`, and preflight warns
when you do. `SDDC_DS_DIR` and `SDDC_VM_FOLDER` must still have your own
`crucible-dev-<id>` folder in their path, no other `crucible-dev*` folder, and no `.` or `..`.

Setup needs `govc`. The script's guards have tests that use a fake `govc`:
`scripts/tests/setup-crucible-sddc-test.sh`.

Preflight fails unless `topomojo.conf` keeps TopoMojo inside the sandbox:

| Setting | Value |
|---------|-------|
| `Core__Tenant` | `mojo` plus your initials, with each hex letter `a`-`f` written as `zg`-`zl` and `z` as `zz` (`abc` gives `mojozgzhzi`, `tim` gives `mojotim`); setup prints it. TopoMojo's network clean-up deletes every tagged network with no VM in its own tenant. A tenant with a hex letter reaches production's networks, and a tenant shared with another developer reaches theirs. |
| `Pod__PoolPath` | The sandbox pool |
| `Pod__VmStore`, `Pod__DiskStore`, `Pod__IsoStore` | `[<datastore>] <SDDC_DS_DIR>/topomojo` |
| `Core__ConsoleHost` | With the default `querystring` ticket handler: the console proxy, the same host as `RewriteHost__RewriteHostUrl` in `player-vm-api.conf`. Without it, TopoMojo consoles point at private ESXi addresses and time out. |

`clean` deletes files only under `<SDDC_DS_DIR>/caster`, never under
`<SDDC_DS_DIR>/topomojo`, which TopoMojo manages. It refuses a state file made on another
vCenter, datastore or `SDDC_DEV_ID`, and destroys a VM only when its UUID matches the one setup recorded
and all its disks are in its own folder.

Setup also adds a TopoMojo workspace, `crucible-test-<id> SDDC lab (<profile>)`, that links a
stock template, `crucible-test-<id>-tinycore-topomojo-<profile>`, and a Player view,
`SDDC Console Test (<id>, <profile>)`, with a Virtual Machines app on its Admin team. The template boots the TinyCore ISO with
no disk and no network, so launching the workspace deploys one VM into the sandbox pool
without needing TopoMojo's NSX settings. Use the workspace id that `status` prints for a
Moodle `mod_topomojo` activity. Setup copies the ISO into TopoMojo's public ISO folder,
`<SDDC_DS_DIR>/topomojo/00000000-0000-0000-0000-000000000000`, and `clean` leaves that
copy. `clean` deletes the workspace, with its gamespace VMs, and then the template, but only
the ones this machine's setup created and only while they keep their names.

The seed VMs, all in the Player view:

| VM | For |
|----|-----|
| `crucible-test-<id>-tinycore` | quick console and deploy tests |
| `crucible-test-<id>-debian` | a Debian 13 live Xfce desktop, for console mouse and display tests (`SDDC_DEBIAN=0` skips it) |
| `crucible-test-<id>-ubuntu` | the Ubuntu 24.04 cloud image with VMware Tools, for Player VM API tasks: guest commands and file transfers log in as `ubuntu` / `password` about a minute after boot |

Ubuntu has no network, and its disk is streamed to an ESXi host, so it needs the same host
access as file transfers (see the proxy above); without it, setup warns and skips it.

Two machines that use the same `SDDC_DEV_ID` share that developer's sandbox. Only the
machine whose setup created a VM can remove it; setup on the other uses it and warns.

On vSAN each VM's home folder is a separate folder at the datastore root, named after
the VM; deleting the VM removes it. Keep large ISO libraries out of the sandbox folder,
which shares one vSAN object's space limit.

### Hybrid (Player VM and Caster)

Generate two local profiles as references:

```bash
./scripts/configure-hypervisors.sh proxmox --profile hybrid
./scripts/configure-hypervisors.sh vsphere --profile vsphere
```

In `local/hybrid/player-vm-api.conf`, keep the Proxmox settings, replace
`Vsphere__Hosts__0__Enabled=false` with the `Vsphere__...` entries from
`local/vsphere/player-vm-api.conf`, including `Vsphere__Hosts__0__Enabled=true`.

In `local/hybrid/caster-api.conf`, keep the Proxmox entries and add the
`SeedData__EnvironmentSets__0__...` and `Infrastructure__Connections__0__...` lines from `local/vsphere/caster-api.conf`,
renumbering the copied lines from `SeedData__EnvironmentSets__0__` to
`SeedData__EnvironmentSets__1__` and from `Infrastructure__Connections__0__` to
`Infrastructure__Connections__1__`, so Caster seeds both a "Proxmox" and a "vSphere"
Environment Set and lists both hypervisors' inventory.
For VMC, apply the upload adjustments above to the hybrid Player VM file.

The generated `local/hybrid/topomojo.conf` still uses Proxmox only. To use vSphere
for TopoMojo and both backends for Player VM and Caster, select `vsphere`, then set
`Launch.ApiConfig.Apps["player-vm-api"].Profile` and
`Launch.ApiConfig.Apps["caster-api"].Profile` to `hybrid` in local AppHost settings.
Set per-app overrides **after** running the toggle, since switching clears them.

## File syntax and precedence

Files use literal environment keys in the app's native configuration schema:

```text
# Full-line comments are allowed.
Proxmox__Enabled=true
Proxmox__Host=pve.example.test
Proxmox__Port=8006
Proxmox__Token=user@realm!token-id=token-secret
```

Blank lines are ignored. Entries split at the **first** `=`; leading/trailing
whitespace on keys and values is trimmed. Empty values are allowed. Do not add shell
quotes, `export`, escapes, variable expansion, or inline comments: they are not
interpreted. For example, `$password`, `!` and additional `=` characters are literal.
Quoted values retain their quotes. Multiline values are unsupported.
Malformed or duplicate keys (including differently cased duplicates) fail validation.
Diagnostics identify files and line numbers without printing values.

Profiles contain one complete file per app; no base/profile/local layering is applied.
Profile names use letters, digits, hyphens and underscores, starting with a letter or digit.
An enabled app with a missing selected file fails startup; templates are never loaded
automatically and there is no fallback to a different profile.

- **Player VM and Caster:** AppHost injects entries as environment variables. These
  override matching `appsettings.json`, environment-specific appsettings, and default
  development user-secret values. App command-line arguments can still override them.
- **TopoMojo:** AppHost sets `APPSETTINGS_PATH` to the selected absolute path.
  TopoMojo loads it after its own `.conf` files, overriding matching keys.
  AppHost does not copy or rewrite files in the TopoMojo repository.

Unspecified keys still come from existing app configuration. A profile does not
replace a whole section or array. Proxmox-only Player VM templates disable vSphere
host index `0`; explicitly disable any other locally configured indices as well.
Caster templates give no provider variables to every run; see Caster and Environment
Sets below. They do not prevent Terraform projects from supplying their own
credentials/configuration.
Templates use development certificate defaults; review those for your environment.
Keep dynamic database/endpoints and existing authentication settings out of these profiles.

## Caster and Environment Sets

Caster's profile does not hand hypervisor credentials to every Terraform run. It configures one
infrastructure connection (`Infrastructure__Connections__0__...`, named `proxmox` or `vsphere`)
and seeds an Environment Set ("Proxmox" or "vSphere") through `SeedData__EnvironmentSets__...`
whose entries read that connection's settings (its endpoint, insecure flag and credential) into
the provider's variables when each run starts. The vSphere set's cluster, resource pool and
datastore are plain values, as they aren't connection settings.

- Assign the set to the projects (or project groups) that should deploy to the hypervisor, with
  **Assign** under **Administration > Environment Sets**, or in a project's **Environment**
  dialog. Seeded sets are not assigned to any project, and a project without the set has no
  provider variables.
- The set is created only if no set has its name. Later edits to the seed lines do not change an
  existing set: delete it in Caster and restart Aspire to seed it again. The connection's settings
  are read at each run, so a changed token or password needs only a restart.
- Profiles generated before Environment Sets used `Terraform__EnvironmentVariables__Direct__...`
  lines, which still work but give the credentials to every project. Regenerate the profile to
  switch.

See `docs/EnvironmentSets.md` in caster.api for the rules and the security model.

## Caster inventory

Caster's profile also configures an inventory connection (`Infrastructure__Connections__0__...`),
which lists the hypervisor's VM templates, ISOs, networks, storage and hosts on
**Administration > Connections** (`ViewInfrastructure`) and in the **Inventory** panel of each
project it is assigned to. Assign it with **Assign** on that page, or in a project's
**Environment** dialog. The connection reuses the profile's credentials but is never passed to
Terraform runs. The ISO list reads `<iso-storage>` on Proxmox and TopoMojo's
`[<datastore>] topomojo` folder on vSphere, and the vSphere connection reads only the datacenter
named first in the pool path. Profiles generated before the inventory have no connection: add
the lines from the template, or regenerate. See `docs/Inventory.md` in caster.api for the other settings.

## Proxmox provisioning

`setup-crucible-proxmox.sh setup` passes its discovered host and token into the same
guided profile setup when run in a terminal. Accept the supplied defaults to use them.
Existing files offer the same keep/regenerate/cancel choice.

Without a terminal, provisioning fills missing Proxmox files and preserves existing
ones, reporting that host/token differences need manual reconciliation. Unfilled
placeholders stop setup before selection. To replace an existing profile, run
`configure-hypervisors.sh proxmox` interactively and choose regenerate.
Neither path rewrites TopoMojo's own development `.conf`.

These profiles configure the three APIs; they do not configure Moodle dashboard links.

## Adding app settings

Prefer app defaults: most new settings require no change here. When development needs
a fixed override, add its native `KEY=value` to the relevant templates. The setup script
copies those lines unchanged. Add a placeholder and a prompt in `scripts/api-config.sh`
only for settings users commonly need to choose; reuse an existing placeholder when
another app needs the same answer. Keep uncommon settings as manual file edits.

AppHost only delivers the files, so adding profile settings does not require AppHost
code changes. Existing profiles are not automatically changed when templates change:
edit them directly or regenerate with a backup.

### Wiring another app

`WithApiConfig` injects the selected file's entries as environment variables by default.
For an app that loads a config file itself, explicitly name the environment variable
through which it accepts that path:

```csharp
api.WithApiConfig(builder.AppHostDirectory, options.ApiConfig,
    configPathEnvironmentVariable: "APPSETTINGS_PATH");
```

This passes only the resolved absolute path, not the individual entries. TopoMojo uses
this option so the selected profile loads after its own `.conf` files. Other apps may
use a different environment variable name. Disabled configuration remains a no-op.

The resolver accepts any app name containing letters, digits, hyphens, or underscores,
starting with a letter or digit, and requires `local/<profile>/<resource-name>.conf`.
There is no app allowlist in the C# helper. Setup still targets the three wired APIs;
to include another app in guided generation and selection checks, add its templates
and launch-name mapping in `scripts/api-config.jq`.

## Validation

```bash
dotnet test tests/Crucible.AppHost.Config.Tests/Crucible.AppHost.Config.Tests.csproj
bash scripts/tests/api-config-smoke.sh
```

These tests use temporary profiles and dummy values, without connecting to hypervisors.
Runtime validation additionally requires starting Aspire with your own completed profiles.
