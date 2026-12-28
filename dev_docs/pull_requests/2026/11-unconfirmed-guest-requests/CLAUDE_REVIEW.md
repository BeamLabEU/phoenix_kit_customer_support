# Claude review: PR #11, Unconfirmed view, opt-in cleanup, ticket form/list/customer page fixes

Author: mdon. Open when reviewed (2026-12-28), head `6c1fca4`, read merged with `main` at `728a166` (core 3.14.1; the merge is clean). The fixes below are in the commit that adds this file.

## Verdict

Good to merge with the fixes below. The parts that delete data hold up: the cleanup is off by default, matches only unconfirmed guest rows nobody worked on, never undercuts the guest link's lifetime, and confirm/delete re-check the row under a lock.

## Fixed

| Severity | Finding | Fix |
| --- | --- | --- |
| BUG - HIGH | **Assigning from a stale page could reopen a closed ticket.** `assign_ticket/3` moved the ticket to `in_progress` based on the caller's copy. The Edit page does not follow live updates, so choosing an assignee there on a ticket closed in the meantime set it back to `in_progress`, with `closed_at` still set and a false `open → in_progress` history row. | Assign and unassign read the current row under its lock and decide from that. An assignee the form left alone is still left alone. |
| BUG - MEDIUM | **Foreign key errors raised instead of returning a changeset.** All 11 `foreign_key_constraint/2` declarations in the four schemas assumed Ecto's default names; the database uses others (`fk_tickets_assigned_to_uuid`, `…_ticket_id_fkey`). A refused assignment, or a comment on a ticket deleted meanwhile (which this PR makes possible), raised `Ecto.ConstraintError`. The PR's "a refused assignment saves nothing" test passed only through the page's `rescue`. Older than the PR. | The real names are declared, and a test compares every declared name with the database. |
| BUG - MEDIUM | **Broadcasts went out before the commit.** Create, assign, unassign, edit and status changes broadcast inside the transaction. Pages re-read history and counts on those events and could load the old rows; an Edit whose assignment was refused still announced the new title. | `commit_and_broadcast/1` sends them after the commit, and none on rollback. |
| BUG - MEDIUM | **Some URL params still crashed the lists.** A very large `?page=` overflowed the SQL offset, and a NUL byte in `?search=` was refused by PostgreSQL. | The page is clamped to the last one in all lists (which also avoids an empty page past the end); NUL bytes are dropped from the search. |
| BUG - LOW | **A status change could broadcast a ticket without its user and assignee**, crashing open staff pages when the caller had not preloaded them. The PR fixed this for updates only. | Status changes reload both too. |
| BUG - LOW | **Over-long fields showed a raw `%{count}`** on Edit and the customer's New Ticket form, now also reachable through the new description limit. | Both use `translate_error/1`. |
| NITPICK | **The staff list's status badges used the plural "Open"** in Russian and Estonian; the singular the PR added was used only on the details and guest pages. | The badges use the singular. |
| NITPICK | **My Tickets kept the row of a deleted ticket** until reloaded. | It reloads on `:ticket_deleted`. |

## Not fixed (on record)

- **A guest who opens the link after staff confirmed by hand still reads "confirmed by staff".** `GuestRequests.verify/1` returns early on a confirmed ticket, so the later proof of the address is not recorded. The label errs on the cautious side.
- **The Edit page is still mostly English.** Its labels and flashes are literals; the PR translated the list and details pages.
- **A new ticket is added to the top of whichever page is open**, page 2 included, until the next reload. Older than the PR.
- **Status changes still start from the page's copy.** Two staff members acting at the same moment can both pass the transition check. The details page follows live updates, so the window is small.
- **The customer's ticket page does not follow live updates**; a late comment on a closed ticket is refused correctly, but the page only learns of it then.
- **Unconfirmed requests staff touched are never cleaned up.** The PR leaves this privacy/retention decision to the owner (CS5 in its design notes).

## Verification

- Tests: 210, 0 failures (202 before, 8 new), run in three partitions on separate databases.
- The new tests were also run against the PR without these fixes: all 8 fail there.
- Compile with warnings as errors, `deps.unlock --check-unused`, `hex.audit`, format, `credo --strict` and dialyzer all passed.
