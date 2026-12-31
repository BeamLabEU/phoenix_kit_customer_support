# Claude review: merged code against core 3.15.0

Date: 2026-12-31. Covers `main` at `f9d0645` (PRs #9 to #14, already reviewed one by one) read against the 3.15.0 changelog, plus PR #16, merged with it (its own review is in `dev_docs/pull_requests/2026/16-core-shared-components/`). The fixes are in the commit that adds this file.

## Fixed

- **BUG - MEDIUM: the daily cleanup job could cancel a host's other cron jobs (PR #11).** `UnconfirmedCleanupWorker` left the states of its unique check to Oban, whose default now includes `suspended`. A host with an Oban schema older than version 14 has no such state: the insert fails, and cron rolls back every job due in that minute (03:30). It happens whether or not the cleanup is switched on. Core 3.15.0 fixed the same thing in its own workers. The states are now written out, and the new assertion fails without the fix.
- **IMPROVEMENT - MEDIUM: the CSP guard contradicted `AGENTS.md` (PR #9).** The guide says to call `PhoenixKitWeb.CSP.nonce/1` directly, while the test failed on any direct call, because core's module was then newer than the floor. That test is removed, and the others accept the direct call.
- **NITPICK: `Routes.csp_session/0` still checked whether core has `PhoenixKitWeb.CSP`.** Every core at or above the floor does.

## What was checked

- No new core migration in 3.15.0 (latest stays V243), and none touches this module's tables.
- The module declares no notification types or channels, so the notification changes in 3.15.0 need nothing here.
- No `Code.ensure_loaded?` / `function_exported?` check of core is left in `lib/`.

## Not fixed (on record)

- A host that ran an older core needs `mix phoenix_kit.update` to bring its Oban schema up to date. Core reports that itself.

## Verification

- Full suite on core 3.15.0 from Hex: 295 tests, 0 failures, in three partitions on separate databases, integration tests included.
- The parts of `mix precommit` were run one by one: compile with warnings as errors, unused lock entries, `hex.audit`, format, `credo --strict` and dialyzer all pass.
- The failing insert itself was not reproduced on an old Oban schema; the cause is as core documents it in `PhoenixKit.ObanSchema`.
- The pages were not opened in a browser.
