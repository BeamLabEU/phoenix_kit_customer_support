# Follow-up: release 0.7.0 reviews

How each finding was resolved. Reviews: `CLAUDE_REVIEW.md` (first), `VIBE_REVIEW.md`
(second). Both reviews' fixes are in the commit that adds this file.

## First review (CLAUDE_REVIEW.md)

All rows of its **Fixed** table were resolved in the prepared change itself (the
working tree the second review looked at); the second review spot-verified the
load-bearing ones — the per-page form, the locked status transition, the draft
assigns, the list reloads on live events, the reopen rule, `keep_submitted`,
comment files in the comment's transaction, the cleanup's attachment keep-rule,
the search escaping and the catalogue split — and found them correct.

Its **Left as is** items remain deliberate decisions of the owner (retention of
requests staff touched, Reopen buttons visible while reopening is off, English
history reasons, data loaded in `mount/3`).

## Second review (VIBE_REVIEW.md)

| Finding | Resolution |
| --- | --- |
| BUG - LOW — `unassign_ticket/2`'s fast path trusted the caller's copy, so a stale "unassigned" copy silently skipped the unassign | Fixed in the same commit: the fast-path clause is gone, every call goes through `do_unassign` on the locked row; regression test "an unassign from a copy that shows no assignee still reaches the row" (fails on the old code). CHANGELOG bullet extended to name unassignment. |
| NITPICK — position gap in `attach_comment_files` when one file is gone | Left as is (ordering only, silent by design), on record in the review. |
| Gate note — `mix hex.audit` flags mint 1.12.1 (CVE-2026-155482, MEDIUM), a transitive dep via `phoenix_kit`; `mix.lock` untouched by this change | Open for the owner: decide whether the 0.7.0 release updates mint. Not changed by the reviews. |

The second review's remaining observations (patch-in-place under an active
search, catch-all `handle_info`, `get_ticket!` in the delete window, internal-note
payloads on the ticket topic, reload-on-event query load) are left as is and on
record in `VIBE_REVIEW.md`.
