defmodule PhoenixKitCustomerSupport.UnconfirmedRequests do
  @moduledoc """
  Guest requests whose requester never opened the emailed link: what staff
  see of them, and the optional cleanup.

  An unconfirmed request is a ticket with no `user_uuid`, a `guest_email`,
  and no `guest_verified_at` — exactly the rows
  `PhoenixKitCustomerSupport.exclude_unverified_guests/1` keeps out of the
  normal ticket lists and counts. They stay out of those lists; staff see
  them on their own "Unconfirmed" view of the admin tickets page, where they
  can confirm one by hand (`confirm/2`, it becomes a normal ticket) or
  delete it (`delete/2`).

  ## Automatic cleanup (off by default)

  `customer_support_unconfirmed_cleanup_enabled` (default `false`) turns on
  a daily run of `PhoenixKitCustomerSupport.Workers.UnconfirmedCleanupWorker`,
  which deletes unconfirmed requests older than
  `customer_support_unconfirmed_cleanup_days` (default 90, never fewer
  than 30 or more than 36500). A stored value that is not a whole number, or
  one that cannot be read, stops the run. Confirmed and account tickets are
  never touched. Many sites are checked rarely, so nothing is deleted unless
  an admin switches it on.

  The cleanup takes only requests nobody worked on: one that staff
  assigned, moved out of `open`, attached a file to, or wrote a reply or
  internal note on is kept (it stays in the Unconfirmed view, where staff delete it by hand),
  so no staff work is lost to a nightly run. It also never deletes a
  request whose emailed link can still be valid: the age used is never
  shorter than `GuestRequests.link_max_age/0`.

  Deletes are permanent (the comments, status history and attachment rows
  of the ticket go with it through `ON DELETE CASCADE`): the point of
  removing an unconfirmed request is that a stranger's name and email stop
  being stored.
  """

  import Ecto.Query, warn: false

  require Logger

  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.Queries
  alias PhoenixKitCustomerSupport.Events
  alias PhoenixKitCustomerSupport.GuestRequests
  alias PhoenixKitCustomerSupport.Ticket
  alias PhoenixKitCustomerSupport.TicketAttachment
  alias PhoenixKitCustomerSupport.TicketComment

  @module_enabled_key "customer_support_enabled"
  @cleanup_enabled_key "customer_support_unconfirmed_cleanup_enabled"
  @cleanup_days_key "customer_support_unconfirmed_cleanup_days"
  @default_days 90
  @min_days 30
  # A hundred years: nothing is that old, so a larger stored number deletes no
  # more than it asks for, and the date arithmetic stays within reach.
  @max_days 36_500
  @day_choices [30, 60, 90, 180, 365]

  @doc "Settings key that turns the automatic cleanup on (default off)."
  def cleanup_enabled_key, do: @cleanup_enabled_key

  @doc "Settings key holding the cleanup age in days."
  def cleanup_days_key, do: @cleanup_days_key

  @doc "The day counts the settings page offers."
  def day_choices, do: @day_choices

  @doc "The fewest days the cleanup ever uses."
  def min_days, do: @min_days

  @doc "Whether the automatic cleanup is switched on (default `false`)."
  @spec cleanup_enabled?() :: boolean()
  def cleanup_enabled? do
    Settings.get_boolean_setting(@cleanup_enabled_key, false)
  end

  @doc """
  The cleanup age in days: the stored setting, #{@default_days} when unset or
  empty, never fewer than #{@min_days} and never more than #{@max_days}.

  It also returns #{@default_days} for a stored value that is not a whole number
  and for a setting that cannot be read. That number is for display only: the
  cleanup does not run in either case, and nothing may be deleted by it.
  """
  @spec cleanup_days() :: pos_integer()
  def cleanup_days do
    case cleanup_period() do
      {:ok, days} -> days
      _ -> @default_days
    end
  end

  @doc """
  What the stored cleanup age means: `{:ok, days}`, `{:invalid, value}` for a
  value that is not a whole number, or `:error` when it cannot be read.

  Read through the settings cache; the cleanup itself reads the database.
  """
  @spec cleanup_period() :: {:ok, pos_integer()} | {:invalid, String.t()} | :error
  def cleanup_period do
    case Settings.fetch_setting_cached(@cleanup_days_key) do
      {:ok, value} -> period(value)
      :error -> :error
    end
  end

  # No guess at anything else: "365 days" read as the default would delete
  # what it was written to keep. Strict for the same reason; core's integer
  # reader would take "30abc" or "3.5" by their leading digits.
  defp period(value) when value in [nil, ""], do: {:ok, @default_days}

  defp period(value) do
    case Integer.parse(value) do
      {days, ""} -> {:ok, days |> max(@min_days) |> min(@max_days)}
      _ -> {:invalid, value}
    end
  end

  # ── Listing ───────────────────────────────────────────────────────────

  @doc "Query for the unconfirmed guest requests (the complement of `exclude_unverified_guests/1`)."
  @spec query() :: Ecto.Query.t()
  def query do
    from(t in Ticket,
      as: :ticket,
      where: is_nil(t.user_uuid) and not is_nil(t.guest_email) and is_nil(t.guest_verified_at)
    )
  end

  @doc "How many unconfirmed guest requests there are."
  @spec count(keyword()) :: non_neg_integer()
  def count(opts \\ []) do
    query()
    |> PhoenixKitCustomerSupport.search_tickets(Keyword.get(opts, :search))
    |> repo().aggregate(:count)
  end

  @doc """
  Unconfirmed guest requests, newest first. Options: `:page` (default 1),
  `:per_page` (default 20), `:search` (title, description, guest name and
  email).
  """
  @spec list(keyword()) :: [Ticket.t()]
  def list(opts \\ []) do
    page = max(Keyword.get(opts, :page, 1), 1)
    per_page = Keyword.get(opts, :per_page, 20)

    query()
    |> PhoenixKitCustomerSupport.search_tickets(Keyword.get(opts, :search))
    # The uuid breaks ties (inserted_at has whole seconds), so paging is stable.
    |> order_by([t], desc: t.inserted_at, desc: t.uuid)
    |> limit(^per_page)
    |> offset(^((page - 1) * per_page))
    |> repo().all()
    |> repo().preload([:user, :assigned_to])
  end

  # ── Staff actions ─────────────────────────────────────────────────────

  @doc """
  Confirms an unconfirmed guest request by hand: stamps `guest_verified_at`,
  so it joins the normal ticket lists like a request whose link was opened,
  and announces it to staff. The ticket's metadata records
  `"guest_confirmed_by" => "staff"` (and the actor's uuid) beside its other
  keys, so it is told apart from a guest who proved the address. Logged with the actor (`opts` from
  `PhoenixKitWeb.Actor.opts/1`).

  `{:error, :not_unconfirmed}` when the ticket is gone, already confirmed,
  or no longer a guest's.
  """
  @spec confirm(Ticket.t() | String.t(), keyword()) ::
          {:ok, Ticket.t()} | {:error, :not_unconfirmed}
  def confirm(ticket_or_uuid, opts \\ []) do
    repo().transaction(fn ->
      case lock_unconfirmed(ticket_or_uuid) do
        nil ->
          repo().rollback(:not_unconfirmed)

        ticket ->
          now = DateTime.utc_now() |> DateTime.truncate(:second)

          # Recorded apart from a guest opening the link: nobody proved the
          # address, and the Details page says "confirmed by staff".
          metadata =
            Map.merge(ticket.metadata || %{}, %{
              "guest_confirmed_by" => "staff",
              "guest_confirmed_by_uuid" => Keyword.get(opts, :actor_uuid)
            })

          ticket
          |> Ecto.Changeset.change(guest_verified_at: now, metadata: metadata)
          |> repo().update!()
      end
    end)
    |> case do
      {:ok, ticket} ->
        ticket = repo().preload(ticket, [:user, :assigned_to])
        log(ticket, "customer_support.guest_request_confirmed", opts)
        Events.broadcast_ticket_created(ticket)
        {:ok, ticket}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Permanently deletes an unconfirmed guest request (with its comments,
  history and attachment rows). Logged with the actor; the log entry holds
  no name or email. `{:error, :not_unconfirmed}` when the ticket is gone,
  confirmed meanwhile, or no longer a guest's — a confirmed ticket is never
  deleted here.
  """
  @spec delete(Ticket.t() | String.t(), keyword()) ::
          {:ok, Ticket.t()} | {:error, :not_unconfirmed}
  def delete(ticket_or_uuid, opts \\ []) do
    repo().transaction(fn ->
      case lock_unconfirmed(ticket_or_uuid) do
        nil -> repo().rollback(:not_unconfirmed)
        ticket -> repo().delete!(ticket)
      end
    end)
    |> case do
      {:ok, ticket} ->
        log(ticket, "customer_support.guest_request_deleted", opts)
        Events.broadcast_ticket_deleted(ticket)
        {:ok, ticket}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ── Cleanup ───────────────────────────────────────────────────────────

  @doc """
  The daily cleanup: does nothing (`{:ok, 0}`) unless the module and the
  cleanup setting are on; otherwise deletes unconfirmed requests older than
  the stored age. Both switches and the age are read from the database before
  anything is deleted; a run that cannot read them, or finds an age that is
  not a whole number, deletes nothing and logs a warning.
  """
  @spec run_cleanup() :: {:ok, non_neg_integer()}
  def run_cleanup do
    if PhoenixKitCustomerSupport.enabled?() and cleanup_enabled?() do
      purge_stored_period()
    else
      {:ok, 0}
    end
  end

  # The cached switches only decide whether to look. What the run acts on comes
  # from the table: a cache that has not yet heard of a change (made on another
  # node, or by a script) would delete what a longer period keeps, or delete
  # after the cleanup was switched off.
  defp purge_stored_period do
    case read_stored_settings() do
      :off ->
        {:ok, 0}

      {:ok, days} ->
        purge_older_than(days)

      {:invalid, value} ->
        skip_cleanup("#{@cleanup_days_key} is not a whole number of days: #{inspect(value)}")

      :error ->
        skip_cleanup("the settings could not be read")
    end
  end

  # One query for the three rows, so they are read as of one moment.
  defp read_stored_settings do
    stored =
      [@module_enabled_key, @cleanup_enabled_key, @cleanup_days_key]
      |> Queries.list_settings_key_values_by_keys()
      |> Map.new()

    if stored[@module_enabled_key] == "true" and stored[@cleanup_enabled_key] == "true",
      do: period(stored[@cleanup_days_key]),
      else: :off
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end

  defp skip_cleanup(reason) do
    Logger.warning("[CustomerSupport] unconfirmed request cleanup skipped: #{reason}")
    {:ok, 0}
  end

  @doc """
  Deletes unconfirmed guest requests created more than `days` days ago
  (`days` is raised to #{@min_days} if lower, and to the guest link's
  lifetime if that is longer, so a link that still works never points at a
  deleted request). Confirmed and account tickets are never matched, and
  neither is a request staff worked on (assigned, no longer `open`, or
  with an attached file, a reply or an internal note). Returns `{:ok, count}`; a non-zero run
  is logged.
  """
  @spec purge_older_than(integer()) :: {:ok, non_neg_integer()}
  def purge_older_than(days) when is_integer(days) do
    age = max(max(days, @min_days) * 86_400, GuestRequests.link_max_age())
    days = div(age, 86_400)
    cutoff = DateTime.utc_now() |> DateTime.add(-age, :second)

    # Postgres re-checks the WHERE on a row a concurrent transaction changed,
    # so a request confirmed while this runs is not deleted.
    {count, uuids} =
      query()
      |> where([t], t.inserted_at < ^cutoff)
      |> untouched()
      |> select([t], t.uuid)
      |> repo().delete_all()

    if count > 0 do
      Logger.info("[CustomerSupport] deleted #{count} unconfirmed guest request(s)")

      PhoenixKit.Activity.log("customer_support", "customer_support.guest_requests_purged",
        mode: "auto",
        resource_type: "ticket",
        metadata: %{"count" => count, "older_than_days" => days}
      )

      Events.broadcast_tickets_purged(uuids)
    end

    {:ok, count}
  end

  # ── internals ─────────────────────────────────────────────────────────

  # Requests no staff member worked on. Comments are checked by row, not by
  # `comment_count`, so an internal note counts whatever the counter says.
  defp untouched(query) do
    where(
      query,
      [t],
      t.status == "open" and is_nil(t.assigned_to_uuid) and
        not exists(from(c in TicketComment, where: c.ticket_uuid == parent_as(:ticket).uuid)) and
        not exists(from(a in TicketAttachment, where: a.ticket_uuid == parent_as(:ticket).uuid))
    )
  end

  defp lock_unconfirmed(%Ticket{uuid: uuid}), do: lock_unconfirmed(uuid)

  defp lock_unconfirmed(uuid) when is_binary(uuid) do
    case Ecto.UUID.cast(uuid) do
      {:ok, uuid} ->
        query() |> where([t], t.uuid == ^uuid) |> lock("FOR UPDATE") |> repo().one()

      :error ->
        nil
    end
  end

  defp lock_unconfirmed(_), do: nil

  defp log(%Ticket{} = ticket, action, opts) do
    PhoenixKit.Activity.log(
      "customer_support",
      action,
      Keyword.take(opts, [:actor_uuid, :acting_user_uuid, :impersonated_by_uuid]) ++
        [resource_type: "ticket", resource_uuid: ticket.uuid]
    )
  end

  defp repo, do: PhoenixKit.RepoHelper.repo()
end
