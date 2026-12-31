# Claude review: PR #16, use core's shared pieces

Author: mdon. Open when reviewed (2026-12-31), head `059ac3a`, based on `main` at `050ae18`. It folds in PR #15 (closed).

## Verdict

Good to merge with the fixes below, which are in the commit that adds this file. Core 3.15.0 was published today with everything the PR needs (`Migrations.ModuleChain`, `Utils.Date.strftime/3`, `stat_card variant="plain"`), so what blocked PR #15 is gone.

## Fixed

- **BUG - HIGH: the requirement still admitted core 3.14.1**, on which the PR neither compiles cleanly nor can run its migration chain (PR #15, finding 1). The floor is now `>= 3.15.0 and < 4.0.0` in `mix.exs`, the lock, the pin test, `README.md` and `AGENTS.md`.
- **BUG - MEDIUM: customer pages mixed two languages in a date.** The PR translated the month but kept the format, so "January 15, 2026 at 10:00" kept its "at" and its English word order in every language. All dates were also in UTC, whatever the reader's zone. Every date on the ticket pages, staff and customer, now goes through core 3.15's `Utils.Date.for_viewer/3`. **Visible change:** dates follow the reader's time zone and the site's date and time format, instead of a fixed "Jan 15, 2026".
- **IMPROVEMENT - MEDIUM: the one behaviour change had no test** (PR #15, finding 2). Two tests now pin it: an unreadable catalog raises, and core reports that chain as an error and does not migrate it.
- **IMPROVEMENT - MEDIUM: `needs_unreleased_core` hid 10 tests** that pass on the new floor (PR #15, finding 3). The tag and its exclusion are gone.
- **IMPROVEMENT - MEDIUM: the customer's pager lost the number of pages.** It used to say "Page X of Y". Both pagers now use `ends`, so the first and the last page are always shown, the current one carries `aria-current`, and the row fits a phone.
- **NITPICK: the customer's empty list lost its card** and sat on the bare page. It uses `variant="card"`.
- **NITPICK: the status labels were still written out in `details.ex` and `guest_ticket.ex`.** Both use the new component's `status_label/1`.

## What was checked

- **The chain reads every marker as before.** An absent table and an unmarked, foreign or unparsable comment all read `0`; `pkcs_schema:N` reads `N`. Prefix rules are core's in both versions.
- **Statuses:** all four keep their words. "Closed" is now a ghost badge, as the PR says.
- **Settings tiles** translate through this module's catalogue, so they lose nothing.
- **Translations:** 214 strings before and after the fixes, none fuzzy.

Verification is in `dev_docs/reviews/2026-12-31-core-3.15/CLAUDE_REVIEW.md`.
