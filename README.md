# crucible-development

Development Environment for [Crucible](https://github.com/cmu-sei/crucible) - a cybersecurity training and simulation platform developed by Carnegie Mellon University's Software Engineering Institute (SEI).

## Table of Contents

- [Getting Started](#getting-started)
  - [Setting up Docker](#setting-up-docker)
  - [Custom Certificates](#custom-certificates)
- [Using the Dev Container](#using-the-dev-container)
  - [Opening the Workspace](#opening-the-workspace)
  - [Launch Profiles](#launch-profiles)
  - [Default Credentials](#default-credentials)
  - [Keycloak Realm](#keycloak-realm)
- [Claude Code](#claude-code)
- [Codex CLI](#codex-cli)
- [Angular tooling for coding agents](#angular-tooling-for-coding-agents)
- [Agent PRs and Reviews](#agent-prs-and-reviews)
- [Playwright Testing](#playwright-testing)
- [GitHub CLI](#github-cli)
- [Jira CLI](#jira-cli)
- [Memory Optimization](#memory-optimization)
  - [Intelephense PHP Extension](#intelephense-php-extension)
  - [UI Development vs Production Mode](#ui-development-vs-production-mode)
- [Shared UI Settings](#shared-ui-settings)
- [Database Seeding and Backup](#database-seeding-and-backup)
- [Caster Module Sources](#caster-module-sources)
- [Moodle Configuration](#moodle-configuration)
- [Local Configuration Files](#local-configuration-files)
- [Library Development](#library-development)
  - [.NET Libraries (crucible-common-dotnet)](#net-libraries-crucible-common-dotnet)
  - [Angular Libraries (Crucible.Common.Ui)](#angular-libraries-cruciblecommonui)
- [Hypervisor Configuration](#hypervisor-configuration)
- [Proxmox OIDC Authentication](#proxmox-oidc-authentication)
  - [Setup](#proxmox-oidc-setup)
  - [Login Flow](#proxmox-oidc-login-flow)
  - [Role-Based Access Control](#proxmox-oidc-rbac)
- [Devcontainer CI](#devcontainer-ci)

## Getting Started

`crucible-development` is a [Development-Containers](https://containers.dev/)-based solution that uses [Aspire](https://aspire.dev) to orchestrate the various components of Crucible, along with supporting resources like an identity provider (Keycloak), a Postgres database server, and Moodle.

> If your environment is already set up, skip to [Using the Dev Container](#using-the-dev-container).

### Setting up Docker

To use any dev container, you'll need to run Docker on your machine. [Docker Desktop](https://www.docker.com/) is a great way to get started.

#### Setting memory and storage limits

If you're on a Windows machine, Docker's consumption of your host machine's memory and storage may be managed by [WSL2](https://learn.microsoft.com/en-us/windows/wsl/about). These will automatically scale to a percentage of your system's available resources, so you typically don't need to do any additional configuration.

**If you're on Mac/Linux using Docker Desktop**, you'll need to manually adjust these limits. In Docker Desktop, go to Settings -> Resources. We recommend the following minimums:

- Memory Limit: 16GB
- Disk Usage Limit: 120GB

This will vary based on usage. Running all applications simultaneously may require more memory. See [Memory Optimization](#memory-optimization) for tips.

### Custom Certificates

For details on how to add root CA certificates, see the [Custom Certs Docs](.devcontainer/certs/README.md).

#### Development Certificates

The Aspire project uses `dotnet dev-certs` to generate development certificates. Additional development certificates, including a CA, are generated at container build time via the `postcreate.sh` script for testing helm deployments in minikube. These certificates are git ignored and placed in the `.devcontainer/dev-certs` directory.

## Using the Dev Container

This repo is designed exclusively for use within the dev container. The scripts and Aspire orchestration assume dev container paths and configurations and will not work outside of it.

### Opening the Workspace

To see all Crucible repositories in the VS Code file explorer, you need to open the workspace file:

1. Click on `crucible-dev.code-workspace` in the VS Code file explorer
2. Click the **"Open Workspace"** button that appears in the bottom-right corner

Alternatively, use **File > Open Workspace from File** and select `crucible-dev.code-workspace`.

You can confirm you're in the workspace when the VS Code title bar shows **"crucible-dev (Workspace)"**. Without this, the `/mnt/data/crucible` directory (containing all cloned repositories) won't appear in the file explorer. This can be done before or after opening the repo inside the dev container.

### Launch Profiles

Several VS Code launch profiles are pre-configured for different development scenarios. Each one starts the AppHost through the Aspire VS Code extension with the matching `.env/<profile>.env` file, attaching the debugger to the AppHost and the .NET services it launches. To use them:

1. Click the **Run and Debug** icon in the left panel (or press `Ctrl+Shift+D`)
2. Use the dropdown at the top to select a profile
3. Press **F5** (or the green play button) to launch

Each profile runs a different subset of services depending on what you're working on. Some examples:

- **Default** - Launches most services (resource-intensive)
- **Player**, **Blueprint**, **Caster**, **Steamfitter**, etc. - Focused on a single application
- **RangerAI** - Runs Chronicle (UI on port 4320, API on 5285) and Mission Control (UI on 4330, API on 5280). Rebuild an existing dev container for the .NET 11 SDK and Aspire 17.
- **RangerAI + Keycloak** - Sign in to either UI through the `crucible` realm. Use `admin` / `admin` for Mission Control administration. Mission Control publishes to Chronicle with its own service account. Both profiles use each app’s default SQLite database and start the shared PostgreSQL and Keycloak resources. Both also run [GraySpace](https://github.com/cmu-sei/grayspace) in its simulated mode, which needs no Proxmox (UI on port 3000, API on 8010, Prometheus on 9090, simulated router metrics on 9342). With **RangerAI + Keycloak**, GraySpace signs in through the `crucible` realm too, and a user's realm roles give their GraySpace role: `admin` / `admin` is an admin, `contentdev` a builder, and `user1` a user. With **RangerAI**, GraySpace has its own sign-in: `admin`, `builder` or `user`, with the password `grayspace-dev`.
- **Exercise**, **TTX** - Multi-app profiles for specific workflows
- **Moodle**, **Moodle Debug** - Moodle development, with **Moodle Debug** also attaching the PHP Xdebug listener
- **All Apps (Stopped)** - Registers all applications and leaves unselected apps stopped. Choose Angular dev or static hosting with `DefaultUiMode`.

Pressing F5 without changing the dropdown launches the Default profile (or your previously selected profile). Be aware that the Default profile launches many applications and uses significant system resources.

### Default Credentials

The default admin user credentials are:

- **Username:** `admin`
- **Password:** `admin`

### Keycloak Realm

`Crucible.AppHost/resources/crucible-realm.json` is the shared definition of the `crucible` realm. On every launch the `keycloak-config` resource ([keycloak-config-cli](https://github.com/adorsys/keycloak-config-cli)) applies it to the running Keycloak. On a fresh database, Keycloak's own import first creates the realm and the seed users with their fixed IDs, which only that import can do; `keycloak-config` then fills in everything else. APIs that need the realm wait for it to finish.

- **Unchanged file:** the import is skipped, so the launch stays fast and the live realm is left alone.
- **Changed file:** everything the file defines is applied, overwriting manual edits to those same clients, users, roles and settings. Seeded users' passwords are reset to the file's values.
- **Manual additions survive:** clients, users, roles and groups you add in the admin console are never deleted. Only things that were once in the file and were later removed from it are deleted.

To change the shared realm, edit the file and commit it; every environment picks up the change on its next launch.

The file holds only what Crucible adds or changes: its clients, client scopes, roles, groups, seed users and non-default realm settings. Keycloak's built-ins (authentication flows, the `account`/`admin-cli`/`realm-management` clients, default roles, keys) are left to Keycloak, so they stay current across Keycloak upgrades. When editing:

- Don't paste in a full realm export. Copy only the entries you changed, and leave out `id` fields, except on seed users. A user's ID becomes the `sub` claim that the apps store users by, so seed users keep fixed IDs to stay the same user in every environment and in shared database dumps.
- A client's `defaultClientScopes` replaces the client's whole list, so keep `basic` in it. Without `basic`, Keycloak 25 and later leave the `sub` claim out of that client's tokens.
- User attributes such as `organization` work because the file's `userProfile` sets `unmanagedAttributePolicy` to `ADMIN_EDIT`: admins (and so this import) can set any attribute, and users can't see or change them in the account console. Without a user profile, Keycloak 24 and later drop attributes it doesn't know about. The rest of `userProfile` is a copy of Keycloak's default profile, because Keycloak replaces the whole profile rather than merging a partial one. After a Keycloak upgrade, refresh it: create a throwaway realm, copy its profile from **Realm settings → User profile → JSON editor** into `userProfile`, set `unmanagedAttributePolicy` back to `ADMIN_EDIT`, and delete the throwaway realm.

The realm turns HSTS off (`strictTransportSecurity` is `max-age=0` in `browserSecurityHeaders`). HSTS is per host name, not per port, so once Safari or WebKit visits Keycloak at `https://localhost:8443` with it on, the browser upgrades every `http://localhost:*` app URL to HTTPS and fails with a TLS error, because the dev apps serve plain HTTP. `max-age=0` also clears an entry a browser already stored, the next time it loads a `crucible` realm page, such as `https://localhost:8443/realms/crucible/account`, over HTTPS. Keycloak's `master` realm, where the admin console at `/admin` lives, still sends HSTS, so avoid opening `https://localhost:8443/admin` in Safari, or load `https://localhost:8443/realms/crucible/account` afterwards to clear it.

#### Moving admin-console changes into the file

1. In the Keycloak admin console, export what you changed: **Realm settings → Action → Partial export** for clients, groups and roles, or a single client's **Action → Export**.
2. Strip the Keycloak defaults out of the export with keycloak-config-cli's normalizer. It writes the result to `out/` next to the export:

   ```bash
   cd /path/to/export-folder
   docker run --rm --user "$(id -u)" -v "$PWD:/work" adorsys/keycloak-config-cli:6.5.1-26.5.5 \
     --run.operation=NORMALIZE --normalization.output-format=JSON \
     --normalization.fallback-version=26.0.5 \
     --normalization.files.input-locations=/work/realm-export.json \
     --normalization.files.output-directory=/work/out
   ```

3. Copy only the entries you changed from `out/` into `crucible-realm.json`, following the rules above.

The normalizer's output still includes Keycloak's built-in clients (`account`, `realm-management` and so on); don't copy those. It ignores users and components, so seed-user changes are written by hand. It has no baseline for newer Keycloak versions, hence `fallback-version=26.0.5`. The baseline cuts both ways: it may keep a few settings whose defaults changed since then, and it drops values that match the baseline even where Keycloak now creates something different (it once dropped `post.logout.redirect.uris`, `directAccessGrantsEnabled` and `frontchannelLogout`). Compare a client's normalized output against the client in the admin console before relying on an omission. Ignore its warnings about master-realm clients and roles.

### Persistent Caches

To speed up container rebuilds, several caches are stored in named Docker volumes and persist across rebuilds:

- `crucible-dev-nuget` — NuGet package cache (`~/.nuget/packages`)
- `crucible-dev-playwright` — Playwright browser binaries (`~/.cache/ms-playwright`, which links to `~/.data/playwright`)
- `crucible-dev-npm` — npm cache (`~/.npm`)
- `crucible-dev-codex` — Codex sessions, history, configuration, and auth (`~/.codex`, which links to `~/.data/codex`)

If one of these caches becomes corrupted or you need a fully clean rebuild, remove the volume(s) before rebuilding the dev container:

```bash
docker volume rm crucible-dev-nuget crucible-dev-playwright crucible-dev-npm crucible-dev-codex
```

## Claude Code

The dev container includes [Claude Code](https://docs.anthropic.com/en/docs/claude-code), Anthropic's CLI for Claude, configured to use AWS Bedrock.  There are two setup methods that can be used to authenticate to AWS.  Select the one that fits your use case.

### Setup option 1 - credential authentication

1. Copy the example credentials file:
   ```bash
   cp .devcontainer/.aws/credentials.example .devcontainer/.aws/credentials
   ```

2. Edit `.devcontainer/.aws/credentials` and add your AWS credentials:
   ```ini
   [default]
   aws_access_key_id = <AWS Access Key for Bedrock>
   aws_secret_access_key = <AWS Secret Key for Bedrock>
   ```

3. Build or rebuild the dev container

The credentials file is mounted to `/home/vscode/.aws/credentials` inside the container and is excluded from git via `.devcontainer/.gitignore`.

### Setup option 2 - sso login authentication

1. Copy the example config file:
   ```bash
   cp .devcontainer/.aws/config.example .devcontainer/.aws/config
   ```

2. Edit `.devcontainer/.aws/config` and add your AWS account information:
   ```ini
   [sso-session crucible-sso]
   sso_start_url = https://<YOUR-ORG>.awsapps.com/start
   sso_region = <your-region>
   sso_registration_scopes = sso:account:access

   [profile default]
   sso_session = crucible-sso
   sso_account_id = <your-account-id>
   sso_role_name = <your-role>
   region = <your-region>
   output = json
   ```

3. Build or rebuild the dev container
4. Run the aws-sso-login.sh script
   ```bash
   scripts/aws-sso-login.sh
   ```

The config file is mounted to `/home/vscode/.aws/config` inside the container and is excluded from git via `.devcontainer/.gitignore`.

### Usage

Once the container is running with valid credentials, run `claude` in the terminal to start Claude Code.

## Codex CLI

The dev container installs the [Codex CLI](https://developers.openai.com/codex) with the [cmu-sei `codex` dev container feature](https://github.com/cmu-sei/devcontainer-features/tree/main/src/codex) and configures it to use AWS Bedrock by default.

Repo-managed Codex defaults live in `.devcontainer/codex/config.toml` and are mounted read-only at `/etc/codex/config.toml` inside the container. Because this is a bind mount, updates to the repo config are picked up after `git pull` and container restart.

Repo-level agent instructions live in `AGENTS.md`, which both Codex CLI and Claude Code (2.1.277 or later) read natively; there is no `CLAUDE.md`. Claude Code-specific configuration (shared settings, skill symlinks, and the Claude Code-only `update-docs` and `create-releases` skills) stays in `.claude/`, which is the only project directory Claude Code reads for those. Other skills authored in this repo live in `.agents/skills`, so every agent sees them (see `scripts/restore-skills.sh`).

Personal Codex overrides belong in `/home/vscode/.codex/config.toml`. This file is not checked in and is stored in the `crucible-dev-codex` Docker volume, along with Codex sessions, history, and auth. Do not edit `/etc/codex/config.toml` inside the container; it is repo-managed.

The default Codex config, `.devcontainer/codex/config.toml`, selects GPT-6.2 Sol (`us.openai.gpt-6.2-sol`) through the `amazon-bedrock-runtime` provider, which calls Bedrock Runtime in the container's `AWS_REGION`.

AWS authentication uses the same `/home/vscode/.aws` mount described in [Claude Code](#claude-code), `AWS_BEARER_TOKEN_BEDROCK`, or the standard AWS SDK credential chain. Codex updates automatically on container start via `codex update`.

Once the container is running with valid Bedrock credentials, run `codex` in the terminal to start Codex CLI.

## Angular tooling for coding agents

Start Claude Code or Codex in `/workspaces/crucible-development` to use this repo's instructions, the [Angular developer skill](https://github.com/angular/skills), and [Angular CLI MCP](https://angular.dev/ai/mcp) together. The server runs `ng mcp --read-only` from `/mnt/data/crucible` so it can discover the app repos. Aspire manages the dev servers.

From the trusted workspace root, check registration with `claude mcp get angular-cli` or `codex mcp list`. Claude may ask you to approve the project server. To verify discovery, ask the agent to call `list_projects` and pass the returned `angular.json` path for an installed app to `get_best_practices`. Compare the result with the app's `node_modules/@angular/core/resources/best-practices.md` when present.

The container installs the latest global Angular CLI. This setup was tested with CLI 22.3.0. Older releases can return generic guidance even for installed apps. If discovery fails or the guide looks wrong, check `ng version` from the workspace root and rebuild an outdated container. Clients that restrict MCP roots to this repo can also hide the app repos.

If the app lacks dependencies or its Angular release ships no guide, the CLI can silently return its own guide. Check the Angular major in the app's lockfile and use `search_documentation` with that version.

## Agent PRs and Reviews

When you ask Claude Code or Codex to open a PR, it has the change reviewed independently first, then opens the PR with a release-notes description and a `risk:low`, `risk:medium` or `risk:high` label. A high-risk PR also gets a `risk-reason:` label saying why: `auth`, `data` (migrations and other irreversible data changes), `realm` (Keycloak), or `score` when the category ratings alone made it high. You can also ask an agent for a review on its own, of a branch, your uncommitted changes, or anyone's PR.

Before the review, and again before opening the PR, the agent looks for an open PR that already makes the change. If there is one, it tells you instead of opening another.

Agents can't open a PR that skipped the review, or one for a commit that already has an open PR. To open one anyway, run `gh pr create` yourself in a terminal.

Each review runs in its own session, so it isn't anchored on the author's reasoning, and Medium and High also get a reviewer from the other vendor's model:

```mermaid
flowchart LR
    ask["Ask for a PR"] --> prep["Build, test,<br/>simplify"] --> risk{"Risk"}
    risk -->|Low| low["Claude high"]
    risk -->|Medium| med["Claude high<br/>+ Codex"]
    risk -->|High| high["Claude xhigh<br/>+ Codex"]
    low & med & high --> fix["Fix or decline;<br/>re-check test changes,<br/>and at Medium/High<br/>all but minor fixes"] --> gate{"Gate"}
    gate -->|done| pr["Draft PR<br/>+ risk label"]
    gate -->|missing| blocked["Blocked"]
```

The Claude reviewer runs `/code-review` at the level shown. Reviewers check the change against the task, and look beyond the diff for context: whether the change still works with other code that uses what changed, existing safeguards, environment assumptions, failure modes, and existing deployments. Findings stay about what the change does, not problems elsewhere in the app. They also check that no existing test was weakened, skipped or deleted to hide a defect, and that new tests can fail. The PR description lists the existing tests the branch changed (the first 50, with a count of the rest).

Before fixing findings, the agent prints its plan for each one. It asks you first about any fix that would add a new mechanism, change files the branch hadn't touched, or change how the code behaved before the branch.

To re-review an existing PR that isn't from a fork, give the agent its number or URL. It reviews the PR's own base and head on a temporary branch, and updates the Risk & Review section and label only if you ask.

The details live in the skills in [`.devcontainer/skills`](.devcontainer/skills): `crucible-pr`, `crucible-review` and `crucible-merge-risk`.

To improve the reviewers, ask an agent to look back at recent PRs (30 days by default) with the `improve-crucible-prs` skill. It finds defects that people caught after a PR opened, proposes one reviewer change aimed at the most common kind, and replays past PRs through the reviewers before and after the change. Each replay runs in a sandbox that holds only the PR as it was first reviewed, and grading is blind. It reports whether the change caught more without adding noise, and leaves applying it to you.

## Playwright Testing

The dev container includes [Playwright](https://playwright.dev/) for end-to-end testing of Crucible applications. Dependencies (Node.js packages and Chromium browser) are installed automatically during container creation.

The test suite lives in `/mnt/data/crucible/crucible-tests/` and covers all 11 Crucible applications. Each app has a test plan and organized spec files. See the [crucible-tests README](https://github.com/cmu-sei/crucible-tests) for full documentation.

### VS Code Playwright Extension

The [Playwright Test for VS Code](https://marketplace.visualstudio.com/items?itemName=ms-playwright.playwright) extension is pre-installed and configured to use the Crucible test suite. Open the **Testing** panel in VS Code to browse, run, and debug tests visually.

### Playwright Test Agents

The Playwright test agents are defined in the
[`crucible-tests`](https://github.com/cmu-sei/crucible-tests) repository.
Start the coding agent from that repository when planning, generating, or
healing tests; its README documents the available agents and their use.

### Running Tests from the Terminal

Start the Crucible services first (via a VS Code launch profile or `aspire run`), then:

```bash
cd /mnt/data/crucible/libraries/crucible-tests

# Run tests for a specific application
./run-tests.sh topomojo
./run-tests.sh blueprint
./run-tests.sh player

# Run all tests
./run-tests.sh all

# Smoke tests (login/home) for a specific app or all apps
./run-tests.sh quick --app cite
./run-tests.sh quick

# Interactive UI mode
./run-tests.sh ui gameboard

# Headed mode (see browser)
./run-tests.sh headed caster

# Filter tests by pattern
./run-tests.sh alloy --filter login

# Skip health checks
./run-tests.sh topomojo --no-check

# View test report
./run-tests.sh report
```

The script automatically checks that Keycloak and the target application are reachable before running tests. Use `--no-check` to skip these checks.

### Headed Browser Support

Headed mode (visible browser windows) works differently depending on your platform:

**Windows/WSL** -- Headed browsers render natively to your Windows desktop via WSLg. No additional setup is required. The Playwright MCP server, `--headed` tests, and VS Code's Playwright extension all display browser windows on your host automatically.

**Mac** -- There is no native display server, so a VNC-based virtual display is used. Start it on demand:

```bash
playwright-desktop start   # Start VNC/noVNC on display :1
playwright-desktop status  # Check if services are running
playwright-desktop stop    # Stop VNC services
```

After starting, view the desktop at <http://localhost:6080> (password: `crucible`). Headed browsers (including the Playwright MCP server) will render to this virtual display. The desktop comes from the [cmu-sei `playwright` dev container feature](https://github.com/cmu-sei/devcontainer-features/tree/main/src/playwright), which also installs the browsers' system packages, `playwright-cli`, and trust for local CAs in Chromium.

VNC services are **not** started automatically to conserve resources. They are only needed when running headed/UI mode tests or using the Playwright MCP server in headed mode.

### Configuring Service URLs

All service URLs used by the test suite are defined in a single file:

```
/mnt/data/crucible/crucible-tests/.env
```

Edit this file to change ports or hostnames for your environment. The `.env` file is loaded by both the shell scripts (`run-tests.sh`, `setup.sh`) and the Playwright TypeScript configuration. If the file is missing, all URLs fall back to their default `localhost` values.
## GitHub CLI

The dev container includes the [GitHub CLI](https://cli.github.com/) (`gh`). The GitHub CLI's authentication is reused by the GitHub MCP server for agentic development.

### Authentication

GitHub CLI authentication is **persisted across container rebuilds** using a bind mount. Credentials stored via `gh auth login` are saved and automatically available inside the container after a rebuild.

To authenticate for the first time:

```bash
gh auth login
```

Follow the prompts to authenticate via browser or token.

### Recommended: Use a Fine-Grained Personal Access Token

We strongly recommend authenticating with a **fine-grained personal access token (PAT)** rather than a full OAuth login. Fine-grained PATs let you limit exactly what `gh` can do on your behalf.

**To create a fine-grained PAT:**

1. Go to **GitHub → Settings → Developer settings → Personal access tokens → Fine-grained tokens**
2. Click **Generate new token**
3. Set an expiration date
4. Under **Repository access**, select only the repositories relevant to your work
5. Under **Permissions**, grant only what you need — a reasonable read-heavy baseline:

| Permission | Access |
|---|---|
| Contents | Read-only |
| Issues | Read and write |
| Pull requests | Read and write |
| Metadata | Read-only (required) |
| Actions | Read-only |
| Secrets | None |
| Administration | None |

6. Click **Generate token**, copy it, then run:

```bash
gh auth login --with-token <<< "your_token_here"
```

> Avoid granting `Administration`, `Secrets`, or `Members` permissions — these allow destructive or sensitive operations that are unlikely to be needed during normal development.

### Claude Code Restrictions

To prevent accidental or unintended destructive actions, Claude Code has been configured to **deny** the following `gh` commands in `.claude/settings.json`:

**Raw API access**
- `gh api` — bypasses all CLI safeguards; denied entirely

**Delete operations**
- `gh alias delete`, `gh cache delete`, `gh codespace delete`
- `gh extension remove`, `gh gist delete`, `gh gpg-key delete`
- `gh issue delete`, `gh label delete`
- `gh project delete`, `gh project field-delete`, `gh project item-delete`, `gh project item-archive`
- `gh release delete`, `gh release delete-asset`
- `gh repo delete`, `gh repo deploy-key delete`
- `gh run delete`, `gh secret delete`, `gh ssh-key delete`, `gh variable delete`

**Repository state changes**
- `gh repo archive`, `gh repo unarchive`
- `gh repo rename`, `gh repo transfer`
- `gh repo visibility` — prevents accidentally making a private repo public

**Operational disruption**
- `gh run cancel` — halts CI runs
- `gh workflow disable` — disables automation
- `gh issue transfer` — moves issues to other repos
- `gh codespace rebuild` — destroys current codespace state

**Credential operations**
- `gh auth logout` — removes stored credentials
- `gh config clear-cache` — wipes cached auth data

Claude will be blocked from running any of the above and will need to ask you to run them manually if they are genuinely required.

## Jira CLI

The dev container includes [jira-cli](https://github.com/ankitpokhrel/jira-cli) (`jira`). Its configuration and API token live in the `crucible-dev-jira` volume (`~/.config/.jira`), so they survive container rebuilds. The token is never read from the host.

One-time setup inside the container:

```bash
scripts/jira-login.sh
```

It prompts for your Jira API token without echoing it, saves it to the volume, and runs `jira init` to set your server and project. Any arguments go to `jira init`. Plain `jira init` won't work on its own: it never asks for the token, and the container has no keyring to store one in. Run it again to change the token or the server; pressing Enter at the prompt keeps the saved token.

New shells export the token as `JIRA_API_TOKEN`. In the shell you ran the script from, run `exec zsh`; then `jira me` confirms the login. To remove the stored config and token, run `docker volume rm crucible-dev-jira` from the host while the dev container is stopped.



## Memory Optimization

The Crucible development environment includes 30+ microservices and can be memory-intensive. Several optimizations are configured to reduce memory usage:

### Intelephense PHP Extension

The Intelephense PHP language server is **disabled by default** (configured in `.devcontainer/devcontainer.json`) to save approximately 337MB of memory. See [Moodle PHP IntelliSense](#moodle-php-intellisense) for instructions on enabling it when working on PHP code.

### UI Development vs Production Mode

The Crucible AppHost supports running Angular UIs in two modes to optimize memory usage during development:

**Dev Mode**: Full `ng serve` with hot reload (~1.5GB per UI)
- Use for your primary development app
- Instant code changes without rebuild
- Full debugging capabilities

**Production Mode**: Lightweight production build server (~90MB per UI)
- Use for supporting apps during integration testing
- Saves ~1.4GB per UI compared to dev mode
- Requires manual rebuild when code changes

#### Configuration

The configuration system uses a two-tier approach:

**1. Primary App Selection (`.env/*.env` files - committed to git)**

Task-specific `.env` files define which app is the primary development focus using boolean flags:

```bash
# .env/blueprint.env - Blueprint development task
Launch__Blueprint=true   # Dev mode with hot reload (~1.5GB)

# .env/player.env - Player development task
Launch__Player=true      # Dev mode with hot reload (~1.5GB)

# .env/ttx.env - Multi-app development task
Launch__Player=true
Launch__Steamfitter=true
Launch__Cite=true
Launch__Gallery=true
Launch__Blueprint=true
```

**Boolean flag behavior:**
- `true` = Launch in **dev mode** (ng serve with hot reload)
- `false` or omitted = App is **off** (not launched)

**2. Supporting Apps (`.env/*.env` or `appsettings.Development.json` - local overrides)**

Add supporting apps in production or dev mode using `appsettings.Development.json` (git-ignored):

```json
{
  "Launch": {
    "Prod": ["Gallery", "Cite", "Lrsql", "PGAdmin"],
    "Dev": ["Steamfitter"]
  }
}
```

Or directly in `.env` files for team-shared configurations:
```bash
# All team members working on this task need these supporting apps
Launch__Blueprint=true    # Primary dev app
Launch__Gallery=true      # Supporting dev app
Launch__Cite=true         # Supporting dev app
```

**Configuration Precedence (highest to lowest):**
1. Boolean flag in `.env` file = `true` → **Dev mode**
2. App name in `Dev` array → **Dev mode**
3. App name in `Prod` array → **Production mode**
4. Otherwise → **Off**

**Manual startup with dev mode:**

The **All Apps (Stopped)** profile uses [.env/all-stopped.env](.env/all-stopped.env)
to register all applications. No individual app flags are needed. Choose Angular
hosting in your local `Crucible.AppHost/appsettings.Development.json`:

```json
{
  "Launch": {
    "DefaultUiMode": "dev"
  }
}
```

`AddAllApplications` registers unselected apps and leaves them stopped.
`DefaultUiMode` chooses dev or prod hosting for those registered UIs. TopoMojo
Launchpoint follows it only when TopoMojo is also unselected; with TopoMojo
selected, an unselected Launchpoint starts with it and uses static hosting.
It is an enum setting: use `dev` for Angular dev servers
with hot reload, or `prod` for static hosting (the default). Restart the AppHost
after changing it. Explicit app flags and `Dev`/`Prod`
selections take precedence over this fallback and retain their normal automatic
startup behavior. Postgres, Keycloak, and realm configuration start automatically.

Start apps as needed in the Aspire dashboard. Angular npm installers run
automatically, and the UIs wait for installation to complete when manually
started. Helpers such as Minikube for Caster still require manual startup.

**Memory Savings:**

Running 5 UIs in production mode instead of dev mode saves approximately **6-8GB** of memory, allowing you to run comprehensive integration tests while actively developing on a single primary application.

**Example Workflow:**

1. Select your task in VS Code's launch picker (e.g., "Blueprint Task")
2. The `.env/blueprint.env` file launches Blueprint in dev mode
3. Add supporting apps to your local `appsettings.Development.json`:
   ```json
   {
     "Launch": {
       "Prod": ["Player", "Gallery"],  // Prod mode for testing
       "Dev": []                        // Additional dev mode apps
     }
   }
   ```
4. Restart the task to apply changes

**Moodle Integration:**

Moodle automatically configures itself based on which Crucible services are running:
- The Crucible block only shows links to services that are currently running
- URLs are only configured for enabled services
- This prevents timeouts and slow page loads when services aren't available

#### Supported Applications

**Angular UIs** (support dev/prod modes):
- Player (player-ui, player-vm-ui, player-vm-console-ui)
- Caster (caster-ui)
- Alloy (alloy-ui)
- TopoMojo (topomojo-ui)
- Steamfitter (steamfitter-ui)
- CITE (cite-ui)
- Gallery (gallery-ui)
- Blueprint (blueprint-ui)
- Gameboard (gameboard-ui)
- RangerAI (chronicle-ui and mission-control-ui)

**Containers** (support prod mode only via boolean flags or Prod array):
- Moodle (with optional Xdebug - see Moodle Configuration below)
- Lrsql (Learning Record Store for xAPI)
- Misp (threat intelligence platform)
- PGAdmin (database administration; always listed in the dashboard, starts on demand unless enabled)
- Docs (MkDocs documentation server)

## Shared UI Settings

All Angular UIs (except Gameboard and TopoMojo) support a three-file settings merge chain:

1. **`settings.json`** — App defaults (checked into each UI repo)
2. **`settings.shared.json`** — Shared overrides applied to all UIs (your local file)
3. **`settings.env.json`** — Aspire-injected per-app settings (generated at startup)

Settings are merged in order, with later files overriding earlier ones.

### How it works

The checked-in template at `Crucible.AppHost/resources/ui/settings.shared.json.template` is copied to `settings.shared.json` on first run. This local copy is git-ignored and symlinked into each UI's `src/assets/config/` directory. Edits are picked up immediately by `ng serve` — hard-refresh the browser (`Ctrl+Shift+R`) to see changes without restarting Aspire.

## Database Seeding and Backup

These examples use `blueprint` as the database name. Replace with the appropriate database name for your use case.

### Setup

1. Create a `db-dumps` folder under the project root:
   ```bash
   mkdir -p db-dumps
   ```
2. Copy your `.dump` file into the `db-dumps` folder

### Seed/Restore a Database

1. Drop the existing database using PGAdmin
2. Create a new empty database with the same name using PGAdmin
3. Copy the dump file into the container and restore it:
   ```bash
   docker cp db-dumps/blueprint.dump crucible-postgres:/tmp/blueprint.dump
   docker exec -it crucible-postgres /bin/bash
   /usr/lib/postgresql/17/bin/psql --username=postgres blueprint < /tmp/blueprint.dump
   exit
   ```

### Backup/Dump a Database

```bash
docker exec -it crucible-postgres /bin/bash
pg_dump -U postgres blueprint > /tmp/blueprint.dump
exit
docker cp crucible-postgres:/tmp/blueprint.dump db-dumps/blueprint.dump
```

## Caster Module Sources

Caster can use a dev Gitea at `http://localhost:3010` (user `crucible-admin`, password `admin`) as its module source. It is off by default; turn it on with `Launch__Gitea=true` in your `.env` file (for example alongside `Launch__Caster=true` in `.env/caster.env`), or by adding `"Gitea"` to `Prod` (or `Dev`) in `appsettings.Development.json`. It starts with Caster and stops when the AppHost stops; the `crucible-dev-gitea` volume keeps the repository between runs. The `gitea-seed` resource pushes the branches and tags of the local module catalog at `/mnt/data/crucible/crucible-terraform-modules` into the public `crucible/crucible-terraform-modules` repository, and caster-api lists modules from it as source 0. Re-run `gitea-seed` from the dashboard after tagging a new catalog version.

Job pods reach Gitea as `host.minikube.internal`. caster-api runs in the dev container, where that name doesn't resolve, so the AppHost rewrites it to `localhost` for caster-api through `GIT_CONFIG_*` environment variables. If a job pod can't resolve `host.minikube.internal`, delete and start minikube again (`delete-minikube`, then `minikube`, from the dashboard).

### Using a Private Catalog Repository

To work on the catalog from your own git server (for example an internal Bitbucket), add it to the top-level `repos` array of `scripts/repos.local.json` (see [Adding Private/Internal Repositories](#adding-privateinternal-repositories)). Don't put it in the `moodle` group, which bind mounts every entry into Moodle as a plugin.

```json
"repos": [
  { "name": "crucible-terraform-modules", "url": "https://git.example.com/scm/your-project/crucible-terraform-modules.git" }
]
```

It clones to `/mnt/data/crucible/crucible-terraform-modules`, and `gitea-seed` mirrors it into Gitea. Caster reads it from Gitea, not from your server.

## Moodle Configuration

Moodle will be configured using files located in `scripts/` and `resources/moodle/`.
When starting for the first time, Moodle will make a copy of some core files that will
be copied into mounts on the dev container's file system so that they are accessible for
debugging with xdebug. These files will be mounted alongside our repos under the folder
`/mnt/data/crucible/moodle/moodle-core-52/`. The xAPI logstore plugin will also be configured
automatically as will one default Moodle course with no activities within it.

### Moodle Tasks

The following Moodle task configurations are available:

- **`.env/moodle.env`** - Moodle 5.2 without Xdebug (faster, for general development/testing)
- **`.env/moodle-xdebug.env`** - Moodle with Xdebug enabled (for PHP debugging)
- **`.env/catapult.env`** - Moodle + the ADL CATAPULT cmi5 player + LRS, for cmi5/xAPI content (launches Moodle, Catapult, and Lrsql together)
- **`.env/moodle52.env`** - the same Moodle 5.2 instance as `moodle.env`
- **`.env/moodle53.env`** - Moodle 5.3 test instance, side by side with 5.2 (see below)

Use the appropriate task based on whether you need to debug PHP code. Xdebug has significant performance overhead, so only enable it when actively debugging.

### Testing a New Moodle Version

Moodle versions run side by side rather than upgrading in place, because booting a newer
Moodle against an older instance's database runs irreversible upgrade migrations - after
that, the older version will not start against it. Each instance therefore gets its own
container name, port, database, and `moodle-core` mount:

| | Moodle 5.2 | Moodle 5.3 |
| --- | --- | --- |
| Launch task | `.env/moodle.env` or `.env/moodle52.env` | `.env/moodle53.env` |
| URL | http://localhost:8082 | http://localhost:8083 |
| Container | `moodle52` | `moodle53` |
| Database | `moodle52` | `moodle53` |
| Core mount | `/mnt/data/crucible/moodle/moodle-core-52/` | `/mnt/data/crucible/moodle/moodle-core-53/` |
| Container web root | `/var/www/html/public` | `/var/www/html/public` |

5.2 is the default and what production runs until it reaches end of support; 5.3 is the next
LTS. Moodle 5.0 is no longer run here.

Every instance shares the same Dockerfile (`resources/moodle/Dockerfile.MoodleCustom`); the
base image comes from the `MOODLE_BASE_IMAGE` build arg. The plugins mounted from
`repos.json` are shared, but marketplace plugin versions are pinned per instance in
`AppHost.cs` since those downloads are branch-specific.

The base image's PHP version moves with the Moodle branch - 5.2 ships PHP 8.3, 5.3
ships 8.4 - and Alpine names both the Xdebug package and the `conf.d` directory after it
(`php83-pecl-xdebug`, `/etc/php83/conf.d`). The Dockerfile resolves that from the image's
own `php` rather than hardcoding a version, because the hardcoded form fails silently:
installing `php83-pecl-xdebug` onto a PHP 8.4 image pulls in a second runtime and drops the
ini where the running PHP never reads it, so the build succeeds and Xdebug is simply absent.

Moodle 5.1 moved everything web-accessible under `public/`, so on 5.1+ the core directories
and every plugin live one level deeper in the container (`admin/cli` stays outside the web
root in both layouts). Each `MoodleInstance` declares its `WebRoot`, and the resource
scripts (`pre_configure.sh`, `015-copy-plugins.sh`, the Dockerfile, `xdebug_filter.php`)
detect the layout at build/boot time, so one image definition serves every version. The host
side of the `moodle-core` mounts stays flat regardless of version. The base image re-points
nginx at `public/` itself on boot.

The `moodle-core` folders are seeded from the image only when they are empty, and `pre_configure.sh`
records which image it seeded each one from in a `.crucible-image` file. When an instance's
`BaseImage` changes, the next boot copies each folder that was seeded from another image (or before
the marker existed) to `<mount root>/.previous/<folder>-from-<old image>` and seeds it again, so a
new image never runs on the previous image's core code, `lib/db/upgrade.php` included. Edits you made
in those folders are in the copy. If `.previous` is not writable, the folder is left as it is and the
container log says so. `tests/moodle-core-mounts.sh` checks this against a throwaway container.

To add another version, add a `MoodleInstance` entry in `AddMoodle` with an unused port,
a new database name, a new mount root, and the web root that version uses, plus a
`Launch__<Name>` flag in `LaunchOptions`. New instances are left out of
`AddAllApplications` so they only build when asked for. The port also needs an
`.env/<name>.env` task, `.vscode/launch.json` profiles, a mount root in
`scripts/add-moodle-mounts.sh`, a `forwardPorts` entry in `.devcontainer/devcontainer.json`,
the `moodle-client` redirect URI and web origin in `resources/crucible-realm.json`, and the
CORS origins the Alloy and TopoMojo APIs allow in `AppHost.cs`.

The Moodle containers use `ContainerLifetime.Persistent`, and Aspire reuses an existing
container rather than recreating it when its bind mounts change. After changing mount paths
(a web root, a mount root), delete the container in the dashboard so it comes back with the
new mounts - otherwise it keeps running with the old ones and fails in confusing ways, such
as an empty mount shadowing core files.

### Dynamic Crucible Integration

Moodle automatically configures the Crucible block based on which services are running:

- Only enabled services have their API URLs configured
- Disabled services have empty URLs (prevents connection timeouts)
- The block only displays links to running services
- This is configured dynamically via environment variables passed from AppHost.cs

This ensures fast dashboard loading regardless of which services are running in your current task.

### OAUTH

Moodle will be configured for oauth automatically. The oauth admin user has an email
address set and the Moodle client has a hard-coded secret.

After Moodle starts for the first time, login using the oauth admin user account and
it will than have an account on Moodle. Make the oauth admin account a site admin by
either logging in as local admin and using the Site Administration menu, or, simply
restart the Moodle container via the Aspire dashboard and when the container restarts,
the oauth admin user will be added to the list of site admins. Please note that every
time the container restarts the list of site admins will be reset to the local admin
and the oauth admin account. When the oauth admin account has been made a site admin,
login with it and navigate to the oauth server settings under Site Administration,
Server, and connect the system account. This will enable our plugins to communicate with
the various Crucible applications.

### Crucible Plugin

To configure Moodle to work with Crucible, oauth must be configured on Moodle, the service
account must be connected, and the user must be logged an with oauth.

### TopoMojo Plugin

To configure Moodle to work with TopoMojo, login to TopoMojo, generate an API key, and
add that API key to the Moodle crucible plugin's configuration in the Moodle UI or in the
script `post_configure.sh`.

### Developing New Moodle Plugins

Moodle plugins are stored in a hierarchical directory structure that mirrors the Moodle container layout:

```
/mnt/data/crucible/moodle/
  ├── mod/topomojo/          # mod_topomojo plugin
  ├── mod/crucible/          # mod_crucible plugin
  ├── admin/tool/lptmanager/ # tool_lptmanager plugin
  ├── blocks/crucible/       # block_crucible plugin
  └── moodle-core-52/        # Core Moodle files (theme, lib, etc.)
```

To add new Moodle plugin repositories, add them to `scripts/repos.json` or `scripts/repos.local.json`. The clone script automatically maps plugin names to the correct hierarchical paths. **Everything else is automatic:**

- **Clone script** creates hierarchical directory structure
- **AppHost.cs** dynamically reads repos.json + repos.local.json and creates bind mounts
- **xdebug_filter.php** is auto-generated during devcontainer setup
- **launch.json** uses a general pathMapping that covers all plugins automatically

**No manual configuration needed!** Just add the plugin to repos.json or repos.local.json and rebuild.

#### Adding Private/Internal Repositories

For private repositories (internal Git servers, private GitHub repos, or third-party plugins that shouldn't be committed to this public repo), use the **local repository configuration** pattern:

1. Create `scripts/repos.local.json` from the example template:
   ```bash
   cp scripts/repos.local.json.example scripts/repos.local.json
   ```

2. Add your private repositories to `scripts/repos.local.json`:
   ```json
   {
     "groups": [
       {
         "name": "moodle",
         "repos": [
           {
             "name": "logstore_xapi",
             "url": "https://github.com/xAPI-vle/moodle-logstore_xapi"
           },
           {
             "name": "prototype_plugin",
             "url": "https://git.internal.example.com/moodle/prototype_plugin.git"
           }
         ]
       }
     ]
   }
   ```

3. Run the clone script:
   ```bash
   ./scripts/clone-repos.sh
   ```

The `repos.local.json` file is git-ignored, so your private repository URLs remain private. The clone script automatically merges this with the public `repos.json` configuration.

**Supported URL formats:**
- HTTPS: `https://github.com/org/repo.git`
- SSH: `git@github.com:org/repo.git`
- Internal Git server: `https://git.internal.example.com/project/repo.git`
- Personal access tokens: `https://token@github.com/org/repo.git`

#### Creating a Private Mirror for Custom Development

If you need to customize a public plugin (like `logstore_xapi`) that can't be forked privately on GitHub, create a private mirror on your internal Git server:

**Initial Setup:**

1. **Clone the upstream repository:**
   ```bash
   cd /tmp
   git clone https://github.com/xAPI-vle/moodle-logstore_xapi.git
   cd moodle-logstore_xapi
   ```

2. **Create an empty private repo on your internal Git server** (via web UI)
   - Repository name: `moodle-logstore_xapi`
   - Do NOT initialize with README/gitignore

3. **Configure remotes:**
   ```bash
   # Rename GitHub remote to upstream
   git remote rename origin upstream

   # Add your internal Git server as origin
   git remote add origin ssh://git@git.internal.example.com/youruser/moodle-logstore_xapi.git

   # Verify remotes
   git remote -v
   # Should show:
   #   origin    ssh://git@git.internal.example.com/... (your internal Git server)
   #   upstream  https://github.com/xAPI-vle/... (original GitHub)
   ```

4. **Push to your private repository:**
   ```bash
   # Rename master to main (modern convention)
   git branch -m master main

   # Push all branches and tags
   git push -u origin main
   git push origin --all
   git push origin --tags
   ```

5. **Update `repos.local.json`** to use your internal Git server URL:
   ```json
   {
     "groups": [{
       "name": "moodle",
       "repos": [{
         "name": "logstore_xapi",
         "url": "ssh://git@git.internal.example.com/youruser/moodle-logstore_xapi.git"
       }]
     }]
   }
   ```

6. **Clone into development environment:**
   ```bash
   cd /workspaces/crucible-development
   ./scripts/clone-repos.sh
   ```

**Daily Workflow:**

```bash
cd /mnt/data/crucible/moodle/admin/tool/log/store/xapi

# Create feature branch for custom work
git checkout -b feature/branch-name

# Make your changes
# ... edit files ...

# Commit and push to your internal repository
git add .
git commit -m "commit message"
git push -u origin feature/branch-name

# Merge to main when ready
git checkout main
git merge feature/branch-name
git push origin main
```

**Syncing with Upstream (pull latest from GitHub):**

```bash
# Fetch latest from upstream GitHub
git fetch upstream

# Switch to your main branch
git checkout main

# Merge upstream changes
git merge upstream/master
# Note: Many GitHub repos still use 'master' (not 'main')

# Resolve any conflicts with your customizations

# Push updated main to your internal repository
git push origin main

# Update your feature branch
git checkout feature/branch-name
git rebase main  # or: git merge main
```

**Quick Commands:**

```bash
# See what's new on upstream before merging
git fetch upstream
git log main..upstream/master --oneline

# Pull and merge in one step
git checkout main
git pull upstream master
git push origin main
```

#### Automatic Xdebug Configuration

The xdebug filter configuration is automatically generated from `repos.json` and `repos.local.json`:

- **Template:** `Crucible.AppHost/resources/moodle/xdebug_filter.php.template` (checked into git, core paths only)
- **Generated file:** `Crucible.AppHost/resources/moodle/xdebug_filter.php` (git-ignored, includes all plugins)
- **Generated by:** `scripts/generate-xdebug-filter.sh` (runs during devcontainer postcreate)
- **When to regenerate:** Run `./scripts/generate-xdebug-filter.sh` manually if you add/remove plugins after container creation

The generated file is **git-ignored** to prevent accidentally committing private plugin paths from `repos.local.json`. The Dockerfile uses the generated file if it exists, or falls back to the template.

The script automatically maps Moodle plugin naming conventions to their container paths:
- `mod_*` → `/var/www/html/mod/*`
- `tool_*` → `/var/www/html/admin/tool/*`
- `logstore_*` → `/var/www/html/admin/tool/log/store/*`
- `block_*` → `/var/www/html/blocks/*`
- And all other standard Moodle plugin types

#### Hierarchical Directory Structure Benefits

With the hierarchical directory structure, `launch.json` uses **simplified pathMappings**:

```json
{
  // Specific paths for moodle-core (must come first)
  "/var/www/html/public/theme": "/mnt/data/crucible/moodle/moodle-core-52/theme",
  "/var/www/html/public/lib": "/mnt/data/crucible/moodle/moodle-core-52/lib",
  "/var/www/html/admin/cli": "/mnt/data/crucible/moodle/moodle-core-52/admin/cli",
  "/var/www/html/public/ai/provider": "/mnt/data/crucible/moodle/moodle-core-52/ai/provider",
  "/var/www/html/public/ai/classes": "/mnt/data/crucible/moodle/moodle-core-52/ai/classes",

  // General catch-all for ALL plugins
  "/var/www/html/public": "/mnt/data/crucible/moodle"
}
```

This means you **no longer need to update `launch.json`** when adding new plugins! The general pathMapping automatically covers all plugins because the host and container directory structures now match. Only moodle-core paths need specific mappings.

**Fully automatic workflow:**
1. Add plugin to `repos.json` or `repos.local.json`
2. Run `./scripts/clone-repos.sh` (or rebuild devcontainer)
3. Rebuild/restart containers

Everything else (bind mounts, xdebug filter, path mappings) is handled automatically!

#### Migrating from Flat to Hierarchical Structure

If you have an existing development environment with the old flat structure (`mod_topomojo`, `tool_lptmanager`, etc.), use the migration script:

```bash
./scripts/migrate-moodle-hierarchical.sh
```

This script will:
1. Remove old flat plugin directories (mod_*, tool_*, etc.)
2. Preserve the new hierarchical structure and moodle-core
3. Display the resulting directory structure

After migration:
- Rebuild your devcontainer or restart Docker containers to pick up the new bind mounts
- All xdebug path mappings will work automatically

**Manual migration alternative:**
```bash
# Clone new structure
./scripts/clone-repos.sh

# Remove old flat directories
./scripts/migrate-moodle-hierarchical.sh
```

### Testing Moodle Plugins

Moodle plugins are checked two independent ways, and a plugin repo's CI runs both. See the
[Moodle testing guide](https://moodledev.io/docs/5.1/guides/testing).

| | What it checks | Where the tool lives | How to run it |
|---|---|---|---|
| **PHPUnit** | Behaviour. Does the code do the right thing? | `vendor/bin/phpunit` inside the Moodle container | `./scripts/moodle-phpunit.sh mod_topomojo` |
| **phpcs + moodle-cs** | Style and docblocks. Does the code look like Moodle code? | `moodle-plugin-ci phpcs`, the same command CI runs, from the dev container | `./scripts/moodle-lint.sh mod/topomojo` |

Neither substitutes for the other. A plugin can pass every test and still fail CI on 1800
sniff violations, and vice versa.

#### Where each tool is installed

**`moodlehq/moodle-cs`** (the coding standard) is installed in the **dev container**, by
`.devcontainer/postcreate.sh`:

```bash
composer global require moodlehq/moodle-cs
```

The package vendor is `moodlehq`, not `moodle`; `moodle/moodle-cs` does not exist. Its
composer plugin registers phpcs `installed_paths` on install, so `--standard=moodle`
resolves with no further configuration. `phpcs` and `phpcbf` land in
`~/.config/composer/vendor/bin`, and `postcreate.sh` symlinks both into `/usr/local/bin`; see the
comment there for why neither `devcontainer.json` env block can set `PATH` instead. Both the
global install and the composer download cache are named volumes, so they survive rebuilds.

**`moodlehq/moodle-plugin-ci`** is not part of the dev container image. Each plugin repo's
GitHub Actions workflow installs it per-job, and `scripts/moodle-lint.sh` installs its own copy
under `/mnt/data/crucible/.moodle-ci/ci-lint` on first use. Two things shape that:

- It cannot be installed with `composer global require`, because it depends on
  `moodlehq/moodle-local_ci`, which is not on packagist. The only supported install is
  `composer create-project moodlehq/moodle-plugin-ci <dir> ^4`.
- Its `phpcs` command enumerates every PHP file under the plugin. Several plugins carry a
  gitignored `vendor/` and `node_modules/` from local composer and npm runs — mod_topomojo's
  alone adds 995 files — which produces an argv large enough that `proc_open` refuses to
  spawn phpcs at all. CI never sees this, because a fresh checkout has neither directory.

`scripts/moodle-lint.sh` sidesteps that by linting only the files git tracks, which is
exactly the set CI sees. It copies them into a Moodle tree (`/mnt/data/crucible/.moodle-ci/moodle`)
and runs `moodle-plugin-ci phpcs` itself, with the newest moodle-cs, as CI does. Plain `phpcs`
on the plugin directory is not enough: several sniffs only work inside a Moodle tree (lang file
ordering, the file docblock position, PHPUnit coverage tags), and the moodle-cs in the dev
container's composer global is older than the one CI installs, so a plugin can be clean there
and still fail CI. `./scripts/moodle-lint.sh --update-ci` refreshes the local `moodle-plugin-ci`.

**PHPUnit** ships as a dev dependency of Moodle itself, so it lives in the **Moodle
container**, not the dev container. It needs a full Moodle install, a generated
`phpunit.xml` and a live database, none of which exist on the dev container side.

#### Running PHPUnit

The Moodle container needs one-time provisioning per rebuild. This is not done at container
startup on purpose: it installs ~70 composer dev packages and builds a second complete
Moodle install under the `phpu_` table prefix, which takes minutes and would be paid on
every F5.

```bash
# Once per container rebuild
./scripts/moodle-phpunit.sh --init

# Run one plugin's suite
./scripts/moodle-phpunit.sh mod_topomojo

# With the flags CI fails the build on. A local pass without these is not evidence
# of a green build: "OK, but there were issues!" exits 0 locally and 1 in CI.
./scripts/moodle-phpunit.sh mod_topomojo --strict

# After adding a new test file or a new plugin, phpunit.xml has to be regenerated
./scripts/moodle-phpunit.sh --rebuild-config

# Against the Moodle 5.3 container (the default is 5.2), or pass anything through to phpunit
./scripts/moodle-phpunit.sh -c moodle53 mod_topomojo
./scripts/moodle-phpunit.sh mod_topomojo -- --filter test_topomojo_supports
```

Plugin source under `/mnt/data/crucible/moodle` is bind-mounted into the container, so tests
run against your working tree with no copy or restart step. Edit, then re-run.

Three things to know:

- **A `version.php` bump invalidates the provisioned environment.** Every run then stops with
  `Moodle PHPUnit environment was initialised for different version` before a single test
  runs. Re-run `--init`. The bump is usually not yours: on the cmu-sei plugin repos, opening a
  PR against `main` makes CI's `version-check` job commit an increment and push it back onto
  your branch. Pulling that commit into the bind-mounted working tree is what breaks the next
  run, so expect it right after you open a PR and then sync the branch.
- **Always select tests by testsuite, not by path.** The script passes
  `--testsuite mod_topomojo_testsuite`. Pointing phpunit at `mod/topomojo/tests` instead
  selects nothing, prints `No tests executed!`, and exits **0** — a silent false pass.
- **The test database is shared per container.** Two people or two agent sessions running
  PHPUnit against the same container at the same time will corrupt each other's `phpu_`
  tables. Use a different container, or wait.

#### Running the coding standard

```bash
# Report violations
./scripts/moodle-lint.sh mod/topomojo

# Apply every auto-fixable violation via phpcbf
./scripts/moodle-lint.sh mod/topomojo --fix

# Tally violations by sniff
./scripts/moodle-lint.sh mod/topomojo --summary
```

The path is absolute, or relative to `/mnt/data/crucible/moodle`. `--summary` gives a
per-sniff tally, which is the useful view when burning down a large backlog — most of the
volume is usually a handful of sniffs, and `--fix` clears the bulk of it. Only errors fail
CI; warnings are listed but leave the exit code at 0.

### Adding Additional Official Plugins for Moodle

To add additional plugins, add them to the `PLUGINS` environment variable in `AppHost.cs`.

### Moodle PHP IntelliSense

The Intelephense PHP language server is disabled by default to save approximately 337MB of memory. When working on Moodle/PHP code, you'll want to enable it for code completion, go-to-definition, and other IntelliSense features.

**To enable Intelephense:**
1. Open Extensions panel (`Ctrl+Shift+X`)
2. Search for "Intelephense"
3. Click the gear icon and select **"Enable (Workspace)"**
4. Reload VS Code window: `Ctrl+Shift+P` → "Reload Window"

**To disable when done:** Follow the same steps but select "Disable (Workspace)" to free up memory.

### Moodle PHP Debugging with xdebug

Two Moodle tasks are available for different debugging needs:

**Normal Moodle Task** (`.env/moodle.env`):
- Xdebug is **off** by default
- Use for general development and testing
- Faster startup and better performance

**Moodle with Xdebug Task** (`.env/moodle-xdebug.env`):
- Xdebug is **enabled** (`XDEBUG_MODE=debug`)
- Use when you need to set breakpoints and debug PHP code
- Requires VS Code debugger listener to be running

**To debug Moodle PHP code:**
1. Select the "Moodle with Xdebug" task in VS Code
2. Start the "Listen for Xdebug" debugger in VS Code (F5 or Run panel)
3. Set breakpoints in your PHP code
4. Access Moodle in the browser - breakpoints will be hit

**Important:** PHP on the Moodle container will pause execution if Xdebug is enabled but the VS Code debugger listener is not running. Always start the "Listen for Xdebug" debugger before accessing Moodle when using the Xdebug task.

**Xdebug Filter:** An xdebug filter (`xdebug_filter.php`) is automatically generated from your plugin configuration to limit the scope of code analyzed by Xdebug. This improves performance by only debugging your custom plugins and core Moodle paths, not third-party dependencies.

To make additional paths available for debugging, add the paths to `Dockerfile.MoodleCustom`,
`add-moodle-mounts.sh`, `AppHost.cs`, `pre_configure.sh` and `launch.json`.

### Moodle UI Debug Display

The standard Moodle debugging level and display via the UI can be set under the normal Site
Administration, Development, menu. The install process for this container installs the plugin
`tool_userdebug` which allows site admins to easily toggle debug display via an icon added
to the header just to the left of the user avatar in the upper right corner of the screen.
This is the preferred method to enable display of debug messages inside of the browser.

## Local Configuration Files

Some configuration files are git-ignored for local customization:

- **`scripts/repos.local.json`** - Private/override repositories (see [Adding Private/Internal Repositories](#adding-privateinternal-repositories))
- **`.claude/settings.local.json`** - Per-developer Claude Code settings (`.claude/settings.json` is the shared team config)
- **`/home/vscode/.codex/config.toml`** - Per-developer Codex settings (`.devcontainer/codex/config.toml` is the shared dev container default)
- **`.devcontainer/hooks/*.sh`** - Personal scripts run on every container start, such as installing extra VS Code extensions (see the [hooks README](.devcontainer/hooks/README.md))

## Library Development

### .NET Libraries (crucible-common-dotnet)

The crucible-common-dotnet shared library is cloned into the `/mnt/data/crucible/libraries` directory. By default, APIs that use these libraries pull the published packages from NuGet. When developing or debugging these libraries, it is convenient to point the APIs to the local copy of the library. Developers can use the `scripts/toggle-local-library.sh` script to easily toggle between the default published NuGet packages and local Project References.

#### Usage

```bash
# Enable local library debugging (uses local EntityEvents source)
./scripts/toggle-local-library.sh on

# Disable local library debugging (uses NuGet packages)
./scripts/toggle-local-library.sh off

# Check current status
./scripts/toggle-local-library.sh status

# Toggle current state
./scripts/toggle-local-library.sh
```

A Directory.Build.props file is mounted to `/mnt/data`. This file defines a variable `<UseLocalEntityEvents>false</UseLocalEntityEvents>`. If you want to use the local version of the Crucible.Common.EntityEvents library, copy this file to `/mnt/data/crucible` and set `<UseLocalEntityEvents>true</UseLocalEntityEvents>`. This will tell MSBuild to use a local project reference instead of the NuGet package and this file will not get checked into git. The script automates this process for you.

This pattern should be extended to the other libraries in crucible-common-dotnet as necessary in the future.

### Angular Libraries (Crucible.Common.Ui)

The `@cmusei/crucible-common` Angular library is cloned into `/mnt/data/crucible/libraries/Crucible.Common.Ui`. By default, Angular UIs install the published package from npm. To develop the library locally and have UIs use your local changes with live rebuilds, enable the `LinkCommonUI` launch option.

#### Configuration

Set `LinkCommonUI` to `true` in `appsettings.Development.json` (git-ignored):

```json
{
  "Launch": {
    "LinkCommonUI": true
  }
}
```

Or in a `.env` file:

```bash
Launch__LinkCommonUI=true
```

#### What it does

When `LinkCommonUI` is enabled, the AppHost:

1. **Builds and watches** the common library — runs `ng build crucible-common --watch`, which does an initial build then rebuilds automatically when source files change
2. **Creates an npm link** — once the initial build completes, creates a global npm link to the built library
3. **Links each UI** — each Angular UI runs `npm link @cmusei/crucible-common` to use the local build instead of the published npm package
4. **Uses `--configuration localNPM`** — UIs are started with an Angular configuration that resolves the library from the local npm link

The AppHost uses a health check to ensure UIs don't start until the library is fully built and linked, preventing race conditions during startup.

#### Workflow

1. Enable `LinkCommonUI` in your configuration
2. Start the Aspire application (F5 or `aspire run`)
3. Edit files in `/mnt/data/crucible/libraries/Crucible.Common.Ui`
4. The watch process rebuilds the library automatically
5. UIs using `ng serve` pick up the changes via the npm link

## Hypervisor Configuration

TopoMojo, Player VM API, and Caster can opt into local API configuration profiles.
Application settings and credentials live in ignored files under
`Crucible.AppHost/resources/api/config/local/`; only templates are committed.
AppHost keeps resource dependencies, endpoints, and database wiring in code.

```bash
# Guided menu: configure, select, or disable a profile
./scripts/configure-hypervisors.sh

# Go straight to setup for a backend
./scripts/configure-hypervisors.sh proxmox
./scripts/configure-hypervisors.sh vsphere --profile lab-a

# Switch to an existing profile without prompting or rewriting its files
./scripts/toggle-hypervisor.sh lab-a

# Disable file configuration globally; local files are retained
./scripts/toggle-hypervisor.sh remove
```

Setup asks once for connection details and fills the TopoMojo, Player VM, and Caster
templates. Passwords and tokens are hidden during entry. Proxmox setup reuses saved
credentials when available. Existing profiles offer **keep**, **regenerate**, or
**cancel**; regeneration backs up the old files alongside them.
Edit the resulting `.conf` files for advanced settings.
Only Proxmox and vSphere starting templates are provided. Use any local profile name
and customize the generated files for other environments.

Restart Aspire after changing selection or file contents. File configuration is disabled
by default. Disabling it restores the apps' own configuration and AppHost defaults;
it does not disable the apps.

For manual setup, `configure-hypervisors.sh init TEMPLATE [--profile NAME]` copies
templates without selecting them or overwriting existing files. Replace their
placeholders before selecting the profile. Use `list` to see available templates.
The toggle clears per-app profile overrides and preserves per-app disable flags.
Running it without arguments opens the same guided menu.

Use `Launch.ApiConfig` in your local AppHost settings to select profiles per app:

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

Player VM and Caster support hybrid profiles; TopoMojo selects one backend.
Create custom profiles before referencing them. For VMC and hybrid customization, syntax, precedence,
per-app overrides, Proxmox provisioning, and testing, see the
[API profile guide](Crucible.AppHost/resources/api/config/README.md).

## Proxmox OIDC Authentication

Configure Proxmox to authenticate users via Keycloak OIDC, enabling unified SSO across Crucible services and Proxmox with role-based access control.

### Proxmox OIDC Setup

#### Prerequisites (Windows Host)

Run once to configure port forwarding for Keycloak:

```powershell
# From Windows PowerShell (as Administrator)
.\scripts\setup-keycloak-portforward.ps1
```

This configures:
- Port forwarding: `172.29.16.1:8080` → `127.0.0.1:8080`
- Firewall rules for ports 8080 and 8443
- Windows hosts entry: `172.29.16.1 keycloak`

#### Proxmox Configuration

Configure Proxmox infrastructure and OIDC:

```bash
export PROXMOX_HOST='172.29.24.139'
export KEYCLOAK_HOST='172.29.16.1'  # Optional, auto-detected
./scripts/crucible-proxmox.sh setup
```

This creates:
- OIDC realm `keycloak-crucible` in Proxmox
- Three role-based Proxmox groups
- VM templates (Alpine, TinyCore, Puppy, a Debian 13 Xfce desktop, and a Debian 13 router)
- Player VMs for Puppy, Alpine, TinyCore and the desktop, on the Admin team
- TopoMojo, Caster, Player, Alloy resources

### Proxmox OIDC Login Flow

1. Navigate to: `https://172.29.24.139:8006`
2. Select **"Keycloak Crucible Realm"** from realm dropdown
3. Click Login → redirects to `http://keycloak:8080`
4. Login with Keycloak credentials (`admin`/`admin`)
5. Redirected back to Proxmox

#### Assign Groups After First Login

```bash
ssh -i ~/.ssh/crucible_proxmox root@172.29.24.139

# Assign Administrator role
/usr/local/bin/oidc-group-sync.sh admin@keycloak-crucible Administrators

# Assign VM Operator role
/usr/local/bin/oidc-group-sync.sh developer@keycloak-crucible "Content Developer"

# Assign Read-only role
/usr/local/bin/oidc-group-sync.sh observer@keycloak-crucible Test
```

Log out and back in for permissions to take effect.

### Proxmox OIDC RBAC

Three Proxmox groups are created with role-based permissions:

| Keycloak Role | Proxmox Group | Proxmox Role | Access Level |
|---------------|---------------|--------------|--------------|
| **Administrators** | crucible-admins | Administrator | Full datacenter access |
| **Content Developer** | crucible-developers | PVEVMAdmin | VM operator (create/manage VMs) |
| **Test** | crucible-observers | PVEAuditor | Read-only |

**Emergency Access:** `root@pam` login remains available as fallback if OIDC fails.

## Devcontainer CI

A GitHub Actions workflow (`.github/workflows/devcontainer-ci.yml`) builds the dev container on every pull request and on pushes to `main` (amd64 and arm64) using the [`devcontainers/ci`](https://github.com/devcontainers/ci) action, then runs `.devcontainer/ci-verify-tools.sh` inside it to confirm the core developer tools are installed and the docker-in-docker daemon starts and runs a container with a published port. Repo cloning is skipped in CI via `CRUCIBLE_CI_SKIP_CLONE=1`. Builds on `main` are cached to GHCR so PR runs are faster.
