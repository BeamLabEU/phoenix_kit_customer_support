# Claude review: PR #12, cleanup periods that could delete too early, unusable page sizes

Author: timujinne. Open when reviewed (2026-12-28), head `905b28a`, read and tested merged with `main` at `b080f25` (core 3.14.1; the merge is clean). The fix below is in the commit that adds this file.

## Verdict

Good to merge with the fix below. The cleanup now acts only on what the database holds at that moment, and every doubtful case (switched off, unreadable, not a whole number) deletes nothing. The core functions it relies on (`fetch_setting_cached/1`, `get_integer_setting/2`, `Queries.list_settings_key_values_by_keys/1`) are all in 3.14.1, the module's floor.

## Fixed

| Severity | Finding | Fix |
| --- | --- | --- |
| BUG - MEDIUM | **A choice the server did not save could be saved later.** When storing a period or a page size failed, the page only showed "Failed to update setting". No assign of the form changed, so the list went on showing the unsaved choice while `shown` held the stored one. The next lost connection took that difference for a new choice and wrote it: a shorter cleanup period could take effect after the page had said it was not saved. | Both lists are drawn anew after a failure too, with the stored value. A test covers both forms and fails without the fix. |

## Not fixed (on record)

- **NITPICK: a zero or negative stored period means 30 days**, the shortest one, not "never". Only settable outside the page, documented, and the same as in 0.7.0.
- **NITPICK: when the period cannot be read, the settings page shows 90 days without saying so.** The cleanup itself skips the run, and the page writes nothing by itself.
- **NITPICK: the 36500-day cap is in the settings reader, not in `purge_older_than/1`.** A direct caller passing an enormous number still reaches the date arithmetic. The only caller in this package passes a capped value.
- **A skipped run is not retried.** `run_cleanup/0` returns `{:ok, 0}`, so Oban waits for the next daily run. Right for a cleanup: a late deletion does no harm.

## Verification

- Tests on the merged tree: 276, 0 failures (275 before the fix, 1 new), run in two partitions on separate databases.
- `mix precommit` passed: compile with warnings as errors, `deps.unlock --check-unused`, `hex.audit`, format, `credo --strict` and dialyzer.
- The recovery path was checked by reading LiveView's client code; no browser was used in this review.
