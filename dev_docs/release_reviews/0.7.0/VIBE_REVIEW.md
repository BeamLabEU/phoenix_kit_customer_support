# Vibe review: release 0.7.0 (second review)

Scope: the prepared 0.7.0 change — the working tree on top of `19afedc` (version
bump, CHANGELOG, README, the first review's fixes, translations, tests), reviewed
2026-12-28 after `CLAUDE_REVIEW.md`. My fixes are in the commit that adds this
file.

## Verdict

Ready. The prepared version holds up: I found one low-severity bug (fixed, with a
regression test) and no others. The first review's fixes are correct and complete
where I could verify them statically and at runtime. Nothing is published or
tagged.

## Fixed

| Severity | Finding | Fix |
| --- | --- | --- |
| BUG - LOW | **`unassign_ticket/2` trusted the caller's copy.** Its fast path (`%Ticket{assigned_to_uuid: nil}`) returned `{:ok, ticket}` without locking, so a copy that predates an assignment silently skipped the unassign while the row was assigned. Every other write path in this release decides on the locked row (`do_assign`, `do_unassign`, `transition_status`), and `assign_ticket/3` has no such fast path. No caller inside this module hits it (Edit goes through `edit_ticket/4` → `change_assignee` → `do_unassign`); it is public-API semantics. | The fast-path clause is gone; every call goes through `do_unassign`, which no-ops on the current row via `assignee_unchanged` (the same broadcast a repeated assignment already emits). Regression test: "an unassign from a copy that shows no assignee still reaches the row" — it fails on the old code (`Repo.get!` still shows the assignee) and passes now. |

## Verified (no findings)

- **i18n is complete and correctly split.** I looked up every gettext-family call
  in `lib/` at runtime — 369 call sites, 234 unique (backend, context, msgid) — on
  both backends in `ru` and `et`: zero fall back to the English msgid. The
  core/module split follows one consistent rule: core's catalogue owns the words
  it translates correctly ("Closed" reads identically in both catalogues),
  this module's owns the rest, and the "Open" status goes through
  `cs_pgettext("ticket status", …)` because core's "Open" is the verb. Leaving
  "Closed" on core's `gettext` is the convention working, not an oversight.
  `mix gettext.extract --check-up-to-date` passes.
- **Search escaping is right.** The single-pass `String.replace` escapes `\`,
  then `%` and `_`; PostgreSQL's `ILIKE` default escape is the backslash, so
  `\%` becomes literal-backslash + literal-percent. Covered by the new test.
- **The cleanup's new attachment keep-rule has no loophole.** Guests cannot file
  with attachments (`guest_new.ex` has no upload), and a file attached to a
  comment implies a comment row, which already keeps the request — so the check
  only ever catches files staff attached to the ticket directly, which is the
  case the first review fixed.
- **Patch-in-place handlers cannot crash on unloaded associations.** Every
  broadcast ticket that a page assigns into `@ticket` comes preloaded
  (`write_ticket` preloads `[:user, :assigned_to]` with `force: true`;
  `verify`/`confirm`/`assignee_unchanged` preload too). `create_comment`'s
  broadcast ticket is not preloaded, but its handlers take only `comment_count`.
- **`keep_submitted` (Edit) works as intended**: phoenix_ecto's `input_value`
  falls back to `form.params` when the field is not in `changes`, which is
  exactly what the merged params provide.
- **Broadcasts fire after commit and never on rollback**
  (`commit_and_broadcast`), and the guest and customer pages never render
  internal notes (`list_comments` / `list_public_comments` filter
  `is_internal == false`).
- **The 10,000-character description claim in the CHANGELOG holds**: Ecto's cast
  skips values identical to the stored one, so `validate_length` only sees a
  changed description and a longer stored one still saves.

## Left as is (on record)

- **NITPICK** — `attach_comment_files` numbers positions over the de-duplicated
  list before inserting; a refused insert (its file is gone) leaves a position
  gap. Ordering only, silent by design.
- The staff list patches a `:ticket_updated` row in place even under an active
  search, so an edited title that no longer matches keeps its row until the next
  reload. Deliberate tradeoff (no query per edit broadcast); same behavior class
  as before this release.
- The catch-all `handle_info(_message)` in the four list/details LiveViews
  swallows unmatched messages silently; any future event must be added
  explicitly.
- `details.ex`'s status/assign success paths re-fetch with `get_ticket!`
  (`Ecto.NoResultsError` is not rescued; only `Ecto.StaleEntryError` is) in the
  narrow delete-between-update-and-get window. Pre-existing.
- Internal-note payloads are broadcast on the ticket topic, which guest pages
  subscribe to; the guest LiveView ignores the payload and never renders it, but
  the content transits the guest's mailbox. Pre-existing `events.ex` design
  (that file is unchanged in this diff).
- **Gate note for the owner**: `mix hex.audit` now flags **mint 1.12.1**
  (CVE-2026-155482, MEDIUM, unbounded content-length CPU cost), a transitive
  dependency via `phoenix_kit`. `mix.lock` is untouched by this change and the
  first review's audit passed, so the advisory was published after it. Every
  other precommit step passes (below). Updating mint is a dependency decision
  for the release, not something this review changed.

## Verification

- Tests: 229, 0 failures (228 at the prepared baseline, plus the one new
  regression test). The new test was run against the old fast path and fails
  there, so it guards the fix.
- `mix compile --force --warnings-as-errors`, `mix deps.unlock --check-unused`,
  `mix format --check-formatted`, `mix credo --strict` (676 mods/funs, no
  issues), `mix dialyzer` and `mix gettext.extract --check-up-to-date` pass.
- `mix hex.audit` fails on the mint advisory above — pre-existing, see the note.
- The i18n runtime check (script kept out of the repo) compared every call site
  against both backends in `ru` and `et`; a bogus-msgid control confirms the
  check discriminates.
- Not checked in a real browser; the LiveView client behavior behind the draft
  assigns (focused inputs are not overwritten mid-typing) is reasoned from
  LiveView's client contract, as in the first review.
