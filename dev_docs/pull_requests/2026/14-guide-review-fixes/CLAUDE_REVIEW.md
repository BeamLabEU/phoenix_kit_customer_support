# Claude review: PR #14, fix guide review findings

Author: mdon. Open when reviewed (2026-12-30), head `42e967e`, based on `main` at `f631d05`.

## Verdict

Good to merge with the fixes below, which are in the commit that adds this file.

## Fixed

- **BUG - MEDIUM: a reconnect crashed the page of an unconfirmed request.** The PR disables the public reply textarea, and browsers leave disabled fields out of form data. After a lost connection LiveView recovers `#public-comment-form` by sending `draft_changed` with only `comment[is_internal]=false`. The handler required `content`, so it raised `FunctionClauseError`, and the crash also took an internal note being typed on the same page. `draft_changed` without text is now ignored. The new test fails with that error on the PR head. The recovery payload was read from the LiveView 1.2.18 client source, not observed in a browser.
- **IMPROVEMENT - MEDIUM: the README described the old behaviour.** It said a public reply on an unconfirmed request is not emailed; now none can be written. It also names the link lifetime rule the settings page now shows.
- **NITPICK: "Internal Notes" on the settings page was still in title case**, next to the two labels the PR changed. Now "Internal notes".
- **NITPICK: the Russian link-lifetime note was ungrammatical** ("как минимум столько, пока"). Reworded in all three plural forms.

## What was checked

- **The refusal follows the ticket.** Both ways to confirm (the guest's link, staff in the Unconfirmed view) broadcast on the ticket's topic, so an open page unlocks by itself.
- **The link-lifetime note matches the cleanup.** `purge_older_than/1` uses the longer of the period and `link_max_age/0`. The page rounds a part day up, and shows no note when the stored period is not a number.
- **No "Closed" label is left on core's gettext.** The remaining `gettext("Closed")`, in `guest_ticket.ex`, already uses this module's backend.
- **The closed note's link** goes to the customer's own new-ticket page.
- **Translations:** no fuzzy entries; the new strings are filled in en, et and ru.

## Not fixed (on record)

- **NITPICK: the refusal is in the LiveView, not in `create_comment/4`.** A host calling that function directly can still write a reply on an unconfirmed request that is not emailed. Refusing there would change the public API.
- Replies written before this change on requests that are still unconfirmed are not emailed on confirmation, as the PR says.

## Verification

- Full suite with the fixes: 282 tests, 0 failures, in four partitions on separate databases, integration tests included.
- `mix precommit` passed.
- The pages were not opened in a browser.
