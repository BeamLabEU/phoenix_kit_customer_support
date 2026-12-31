# PR #15: Read the migration version through core's ModuleChain

- Author: mdon
- State when reviewed: open (`5abf6d6`, based on `050ae18`)
- Reviewer: Claude
- Date: 2026-12-31

## Verdict

The code is right. **Do not merge yet**: it needs a core release that does not
exist. When that release is out, findings 1 to 3 belong in this PR before the merge.
Nothing is fixed here, because the PR is unmerged and `main` has none of this code.

## What was checked

- `ModuleChain` was read at core `main` (`bac482e70`; it came with core #1162,
  `088fd8d27`). It keeps the `pkcs_schema:` marker and reads every marker as the old
  reader did: absent, unmarked, foreign and unparsable are all `0`. No installed
  site reads a different version.
- Prefix rules are unchanged: `prefix!/1` calls the same
  `Helpers.validate_prefix!/1` the old wrapper called.
- The new raise is safe for core's callers. `Migrations.Modules.describe/2` turns a
  raising coordinator into `:error`, `pending/1` does not list it, and
  `Migrations.Repair` reads it as `:unknown`. The first two were also run (finding 2).
- `up/1` and `down/1` still re-read the version inside the migration, and there it
  still raises.
- Not run: a role with no privilege on the table, because the test database user
  cannot create roles. By reading, `pg_class` is not filtered by privilege and
  `information_schema.tables` is.

| Run | Compile, warnings as errors | Tests |
|---|---|---|
| PR on its own lock (core 3.14.1) | fails | 57 run, 20 failures, 235 excluded |
| PR on core `main`, `needs_unreleased_core` included, plus the 3 tests of finding 2 | passes | 295 run, 0 failures |

Format and `credo --strict` pass on core `main`. Dialyzer was not run on the PR.

## Findings

### 1. BUG - HIGH: on any released core this breaks the build and the chain (open)

`PhoenixKit.Migrations.ModuleChain` is not in core 3.14.1, the newest release, and
the requirement still admits 3.14.1. On that core:

- `mix compile --warnings-as-errors` fails, so `mix precommit` does too.
- The test helper builds the tables with `up_statements/0`, which raises
  `UndefinedFunctionError`. The helper reports that as "Could not connect to test
  database" and excludes every integration test.
- On a host, `migrated_version_runtime/1` raises the same error. Core reports the
  chain as unreadable and writes no migration, so V2 (guest requests) never runs on
  a site that does not have it yet.

The description says to merge after the core release and raise the floor then, but
nothing enforces it and GitHub shows the PR as mergeable. Core `main` still says
`3.14.1`, so the floor has to be the next version, not that one. It is named in:

- `mix.exs` (the requirement and its comment) and `mix.lock`
- `test/core_pin_conformance_test.exs` (moduledoc, `@floor`, `@must_admit`,
  `@must_reject`, the failure message)
- `README.md` (the requirement line) and `AGENTS.md` (the CSP section)

### 2. IMPROVEMENT - MEDIUM: the one behaviour change has no test (open)

The PR exists so that an unreadable catalog raises instead of reading `0`. The new
test file covers only the answers that did not change, and passes against the old
reader too. Putting `rescue _ -> 0` back would pass every test.

These tests pass on the PR and fail against the old reader. They belong in
`migrations_version_test.exs`:

```elixir
defmodule FailingRepo do
  def query(_sql, _params, _opts),
    do: {:error, %DBConnection.ConnectionError{message: "down"}}
end

defp use_failing_repo do
  repo = Application.get_env(:phoenix_kit, :repo)
  Application.put_env(:phoenix_kit, :repo, FailingRepo)
  on_exit(fn -> Application.put_env(:phoenix_kit, :repo, repo) end)
end

test "an unreadable catalog raises instead of reading 0" do
  use_failing_repo()

  assert_raise PhoenixKit.Migrations.ModuleChain.UnreadableError, fn ->
    Chain.migrated_version_runtime()
  end
end

test "core reports an unreadable chain as an error and does not migrate it" do
  use_failing_repo()
  entries = PhoenixKit.Migrations.Modules.list(prefix: "public")

  assert %{status: :error} = Enum.find(entries, &(&1.migration_module == Chain))

  refute Enum.any?(
           PhoenixKit.Migrations.Modules.pending(entries),
           &(&1.migration_module == Chain)
         )
end
```

The third test run did the same with a real failed query: inside a transaction
already aborted by `SELECT 1/0`, the read raises too.

### 3. IMPROVEMENT - MEDIUM: `needs_unreleased_core` does not do what it says (open)

The tag skips 10 tests on a released core, but everything that touches the chain
needs `ModuleChain`, starting with the test helper (finding 1). Once the floor is
raised, the tag only hides 10 tests that would pass. Remove the tag, the exclusion
and its comment together with the floor change.

### 4. NITPICK: the description overstates the old risk for this module (no change needed)

It says a wrong `0` leads to a migration "whose rollback drops the tables". That is
true of some modules, but `down/1` here never drops a table, for any target. Here a
wrong `0` cost a redundant migration file and, at most, a replay of guarded
statements. The docs in the code do not repeat the claim.
