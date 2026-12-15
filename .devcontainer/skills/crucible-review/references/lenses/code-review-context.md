## Also check, for Crucible

- **Alignment with the task:** parts of the task that are missing, or behavior the task didn't ask for.
- **Security-sensitive areas:** anything that widens access, weakens validation, skips an authorization check, or logs sensitive data. Pay particular attention to authorization, authentication, Keycloak realm changes, secrets and configuration.
- **Crucible design specs:** if `/workspaces/crucible-development/design-specs` has a spec for the area, check the change against it.

Points you'd only mention to the author as optional or a follow-up are findings too: the author decides, and only findings reach them.

## Look beyond the diff

The diff alone doesn't show whether the change is right for the app. Read and search the wider repository as context for the diff, to check that what the diff does is valid in the app as a whole. Before you report, work through each of these:

- **Other users of what changed.** For everything the change deletes, renames, moves, or changes the behavior of (data rows, files, settings, API routes and payloads, messages, events, documented claims), search the repository for every other place that reads, references, copies, or depends on it, and check each one still works. Consumers often live in other Crucible repos, checked out side by side under `/mnt/data/crucible` (a UI that calls this API, another API that shares its contracts, helm-charts values, crucible-tests): search those too. Data copied from one record to another (links, clones, imports) counts.
- **Existing code for the same job.** Look for helpers, checks, or endpoints that already handle part of this problem (usage checks, validators, settings readers, retry or timeout wrappers), and whether the change reuses them or skips the safeguard they provide.
- **Environment assumptions.** List what the change assumes about where it runs: installed tools and their versions, versions of other Crucible apps or Moodle, file and link states, permissions, network access, time limits. Check each assumption holds there, and what happens when it doesn't.
- **Failure modes.** For every external call the change adds or changes (network, process, file system, database), check that a failure or a hang is bounded by a timeout and fails closed: an error, a missing file, or an unreadable setting must never be treated as permission to proceed, unless the code says it is deliberately best-effort.
- **Existing deployments.** Check what happens to an existing install, database, or user upgrading to this change, and to one that has data this change didn't create.

Each finding is about the diff: a defect in what it adds or changes, or something it breaks, bypasses or wrongly relies on elsewhere. A problem in code the change neither touches nor depends on is outside this review, even as a follow-up.

## Test changes

Tests are the evidence that the change works, so review them as closely as the code. Read every test file the change touches, including fixtures and snapshots, and compare each one with its version at the base.

- **Existing tests that were modified, skipped or deleted.** For each one, state what it checked before and what it checks now. A changed expected value, a loosened or removed assertion, a narrowed input, a new skip, a raised timeout or a deleted test is legitimate only when the task asks for that behavior to change. When the task doesn't, report the code behavior the old test would have caught as `important` (at least `major` in the final schema), never a nit, and name the test change that hides it.
- **Regenerated fixtures and snapshots.** Check each changed value against the task and the code's documented behavior, not against the new output.
- **New tests.** Each must fail when the behavior it names breaks. Report a new test that mocks or patches the code under test, asserts only that a value is truthy, not None, or didn't raise, or compares against a value taken from the code under test.
