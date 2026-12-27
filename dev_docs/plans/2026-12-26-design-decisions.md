# Design decisions (2026-12-26)

Leftovers from the earlier review rounds of PR #11, settled with the external AI panel.
Panel: codex (GPT-6.3-Astra), grok (Grok 4.7), vibe (Mistral Large 4), kimi (K3.1 Pro; first run stopped partway, see the PR), agy (Gemini 4 Neon; first run refused a tool permission, retried). Each seat gave a verdict per item on a brief with file:line context; decisions below follow the arguments, not the vote count. Items marked **Max** are not built: they are data-model, hard-to-undo or visible security/policy calls.

| # | Question | Decision | Why |
|---|---|---|---|
| CS1 | Edit form bypasses the workflow | **Status removed from Edit** (and its param allow-list); assignee goes through `assign_ticket/3` with a logged unassign | Status changes keep one workflow-honouring path (Details). All agreed. |
| CS2 | Account customer can comment on a closed ticket | Refused like the guest page, checked on the current row inside the write | Both customer surfaces agree; codex: stale-page race. |
| CS3 | Turning off guest intake cuts existing guest tickets | Setting gates **new submissions only**; existing requests keep replies, links and resend; help text says so | Switching intake off should not strand open conversations. codex flagged as policy; built because it is reversible and narrows nothing. |
| CS4 | "On behalf of a user" with no picker | Subtitle reworded, dead `user_uuid` path / unreachable branch removed | A picker needs authorisation/notification design; not requested. |
| CS5 | Cleanup keeps unconfirmed requests staff touched | **No change**. Flagged to **Max** as a privacy/retention policy he may want to confirm | Keeps staff work; documented in the UI. All seats flagged it as the owner's call. |
| CS6 | Staff Confirm looks like the guest proving the address | Provenance in the existing `metadata` jsonb ("Confirmed by staff"), neutral label for old rows, hint on Confirm | No migration; staff can tell trust from proof. |
| CS7 | Delete/purge/submit broadcast nothing | Events for delete and an aggregate "unconfirmed changed" for purge/submit; Details survives a deleted row | Stale badges and a StaleEntryError crash. |
| CS8 | Fresh link near cleanup age | **No change** (no extra text either: no natural place for it) | codex: anonymous resends must not extend retention of unverified personal data (grok preferred a link_sent_at; outweighed). |
| CS9 | Replies before confirm never mailed | **No change** (existing notice) | Staff confirm is trust, not proof; auto-mailing history widens disclosure (codex). |
| CS10 | Russian "Open" uses the plural list word | Singular status gets its own context | Translation only. |
