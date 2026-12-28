# Claude review: PR #5, Add PhoenixKit.SchemaPrefix for runtime named-schema (--prefix) support

Author: mdon. Merged 2026-07-13 as `63833e9`. Reviewed 2026-12-28 against the current code, not only the original diff.

## Verdict

No defects found; nothing changed.

- All four table-backed schemas (`Ticket`, `TicketComment`, `TicketAttachment`, `TicketStatusHistory`) `use PhoenixKit.SchemaPrefix` directly after `use Ecto.Schema`. No table-backed schema has been added since without it.
- The core floor the PR raised for `SchemaPrefix` has long been overtaken (`>= 3.14.1` today).

## On record, not changed

- **NITPICK: the orphan-file check still depends on `search_path` on a prefixed install.** `FileReferences` (added after this PR, moved verbatim from core) names `phoenix_kit_ticket_attachments` in a raw SQL fragment, which `SchemaPrefix` cannot reach. Core's own checks for module tables are written the same way. When the table is not on the `search_path`, core lets the query raise, so no file in use is ever deleted; the orphan check just does not work there. A fix belongs in core, for every module at once.
- **NITPICK: the conformance test is textual.** `schema_prefix_conformance_test.exs` looks for `schema "phoenix_kit` in the source, so a schema whose table name came from a module attribute would pass unseen. No schema here does that.
