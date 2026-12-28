# Claude review: release 0.7.0

Scope: everything since `v0.6.0` (`181c1db`..`19afedc`), reviewed 2026-12-28. The fixes below are in the change that adds this file.

## Verdict

Ready for a second review. No open bug is known that should hold the release. Version, changelog and README are updated; nothing is published or tagged.

## Fixed

| Severity | Finding | Fix |
| --- | --- | --- |
| BUG - HIGH | **"Tickets per page" could not be changed.** The select had its own `phx-change` outside a form; LiveView's client throws "form events require the input to be inside a form". Server-side tests did not see it. Older than this release. | The select sits in `#per-page-form`. |
| BUG - MEDIUM | **Status changes trusted the page's copy** (on record in the PR #11 review). A stale page could move a closed ticket and write a false history row. | `transition_status/4` locks and reads the current row, like assignments. A refused click reloads the page's ticket. |
| BUG - MEDIUM | **Typed replies were lost.** The reply textareas were rendered empty, so any patch (upload progress, a live event, a status click) emptied an unfocused one. | The draft is kept in an assign on the staff, customer and guest pages. |
| BUG - MEDIUM | **Customer pages and both new-ticket forms stayed in English.** Most of their strings went through core's catalogue, which does not have them; core's "Open" is the verb ("Открыть"). Edit used literals. | They use this module's catalogue, with ru and et translations. |
| BUG - MEDIUM | **The staff list went stale on live events.** After an assignment the Open / In Progress cards kept the old counts; a row stayed under a filter it no longer matched; a new ticket was put on top of page 2, and a guest request matching the search by email was not added. | Those events reload the current page of rows, on My Tickets too. |
| BUG - MEDIUM | **"Return to Open" was refused with reopening off**, though an in-progress ticket is not being reopened. Older than this release. | The setting applies to resolved and closed tickets only. |
| BUG - LOW | **A refused Edit put the old assignee back in the select**, so the next save silently dropped the choice; a refused assignee showed no error. | The form keeps what was submitted and shows the error. |
| BUG - LOW | **Staff could see a new comment without its files.** The files were attached after the broadcast. | `create_comment/4` takes `file_uuids:` and attaches them in the same transaction. |
| BUG - LOW | **The cleanup deleted a request staff had attached a file to**, though requests staff worked on are to be kept. | An attached file counts as staff work. |
| BUG - LOW | `%` and `_` in a search were wildcards. | Escaped, in one shared query for both lists. |
| IMPROVEMENT - MEDIUM | The customer's ticket page did not follow live updates. | It does, and checks ownership again each time. Internal notes are ignored. |
| IMPROVEMENT - MEDIUM | A guest's proof of address after a confirmation by hand was not recorded. | `GuestRequests.verify/1` records it. |
| NITPICK | Repeating an assignment another staff member had just made wrote a second history row; pages subscribed to PubSub in the static render; a blank search counted as a filter; the comment count on the open ticket page was stale. | Fixed. |

## Left as is

- **Unconfirmed requests staff touched are never cleaned up.** A retention decision for the owner (CS5 in `dev_docs/plans/2026-12-26-design-decisions.md`).
- **The Reopen buttons show while reopening is off**; the click answers "Reopening tickets is not allowed".
- **History reasons are stored in English** ("Assigned to …", "Unassigned").
- **The staff pages load data in `mount/3`**, so it is read twice per visit. Older than this release.

## Worth a second look

- `create_comment/4` with `file_uuids:`: a file that no longer exists is left out silently (insert in a savepoint), as before.
- Every open staff list now runs its list and count queries on each new ticket, status change and assignment.

## Verification

- Tests: 228, 0 failures (210 before, 18 new), run in three partitions on separate databases.
- The changed test files were also run against `lib/` and `priv/` of `19afedc`: 17 tests fail there, 16 of the new ones and the extended cleanup test. The other two new tests guard what already held (the field empties after sending, the catalogues are complete).
- `mix precommit` (warnings as errors, unused locks, format, `credo --strict`, dialyzer), `mix hex.audit` and `mix gettext.extract --check-up-to-date` pass.
- Not checked in a real browser. The per-page and lost-draft findings come from reading LiveView's client code and the templates.
