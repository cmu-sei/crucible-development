# Crucible Development

This meta-repository contains the dev container and `Crucible.AppHost`. App repos live under `/mnt/data/crucible/`. Read the target repo’s `AGENTS.md` if present.

If a skill is missing in a worktree, read `/workspaces/crucible-development/.agents/skills/<skill>/SKILL.md` from the main checkout.

## App changes

Check [the design specs](design-specs/README.md) and follow any that apply.

Before editing Angular code, use the `angular-developer` skill and pass the target `angular.json` path from Angular MCP's `list_projects` to `get_best_practices`. Ensure guidance matches the project's Angular version.

## Aspire

Use the `aspire` skill for AppHost changes, resource management, and runtime diagnostics. Inspect the relevant resources before and after changes. For new Crucible services or Moodle plugins, also follow `crucible-add-service`.

## Playwright

For browser investigations, get the running app’s URL from Aspire. For end-to-end tests, work in `/mnt/data/crucible/crucible-tests/` and read its `AGENTS.md` and `README.md` for shared stack and test instructions.
