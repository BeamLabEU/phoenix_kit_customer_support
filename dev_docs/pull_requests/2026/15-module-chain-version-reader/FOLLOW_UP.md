# Follow-up: PR #15

PR #15 was closed and folded into PR #16. Resolved there on 2026-12-31, with core 3.15.0 released:

| Finding | Result |
|---|---|
| 1. Breaks on any released core | Fixed: the floor is 3.15.0 |
| 2. The behaviour change has no test | Fixed: two tests in `migrations_version_test.exs` |
| 3. `needs_unreleased_core` | Fixed: tag and exclusion removed |
| 4. The description overstates the old risk | No change needed |
