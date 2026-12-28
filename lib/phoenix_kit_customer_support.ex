defmodule PhoenixKitCustomerSupport do
  @moduledoc """
  Context for managing support tickets, comments, and attachments.

  Provides complete API for the customer support ticketing system including
  CRUD operations, status workflow, comment threading with internal notes,
  file attachments, and audit trail.

  ## Features

  - **Ticket Management**: Create, update, delete tickets
  - **Status Workflow**: open → in_progress → resolved → closed
  - **Assignment**: Assign tickets to support staff
  - **Comment System**: Public comments and internal notes
  - **File Attachments**: Multiple files per ticket/comment
  - **Audit Trail**: Complete status change history

  ## Status Flow

  - `open` - New ticket, awaiting assignment or response
  - `in_progress` - Being worked on by support staff
  - `resolved` - Issue resolved, awaiting confirmation
  - `closed` - Ticket closed (resolved or abandoned)

  ## Examples

      # Create a ticket
      {:ok, ticket} = PhoenixKitCustomerSupport.create_ticket(user_uuid, %{
        title: "Cannot login",
        description: "I get an error when trying to login..."
      })

      # Assign to support staff
      {:ok, ticket} = PhoenixKitCustomerSupport.assign_ticket(ticket, staff_user_uuid, current_user)

      # Start working on it
      {:ok, ticket} = PhoenixKitCustomerSupport.start_progress(ticket, current_user)

      # Add a public comment
      {:ok, comment} = PhoenixKitCustomerSupport.create_comment(ticket.uuid, staff_user_uuid, %{
        content: "We're looking into this issue."
      })

      # Add an internal note (hidden from customer)
      {:ok, note} = PhoenixKitCustomerSupport.create_internal_note(ticket.uuid, staff_user_uuid, %{
        content: "Customer seems frustrated. Need to escalate."
      })

      # Resolve the ticket
      {:ok, ticket} = PhoenixKitCustomerSupport.resolve_ticket(ticket, current_user, "Fixed in v2.0.1")
  """

  use PhoenixKit.Module
  use Gettext, backend: PhoenixKitCustomerSupport.Gettext

  import Ecto.Query, warn: false

  alias PhoenixKit.Dashboard.Tab

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Date, as: UtilsDate

  alias PhoenixKitCustomerSupport.{
    Events,
    GuestRequests,
    Ticket,
    TicketAttachment,
    TicketComment,
    TicketStatusHistory
  }

  # ============================================================================
  # Module Status
  # ============================================================================

  @impl PhoenixKit.Module
  @doc """
  Checks if the Customer Support module is enabled.

  ## Examples

      iex> enabled?()
      false
  """
  def enabled? do
    Settings.get_boolean_setting("customer_support_enabled", false)
  rescue
    _ -> false
  end

  @impl PhoenixKit.Module
  @doc """
  Enables the Customer Support module.

  ## Examples

      iex> enable_system()
      {:ok, %Setting{}}
  """
  def enable_system do
    result =
      Settings.update_boolean_setting_with_module(
        "customer_support_enabled",
        true,
        "customer_support"
      )

    refresh_dashboard_tabs()
    result
  end

  @impl PhoenixKit.Module
  @doc """
  Disables the Customer Support module.

  ## Examples

      iex> disable_system()
      {:ok, %Setting{}}
  """
  def disable_system do
    result =
      Settings.update_boolean_setting_with_module(
        "customer_support_enabled",
        false,
        "customer_support"
      )

    refresh_dashboard_tabs()
    result
  end

  defp refresh_dashboard_tabs do
    if PhoenixKit.Dashboard.Registry.initialized?() do
      PhoenixKit.Dashboard.Registry.load_defaults()
    end
  end

  @impl PhoenixKit.Module
  @doc """
  Gets the current Customer Support module configuration and stats.

  ## Examples

      iex> get_config()
      %{enabled: false, total_tickets: 0, open_tickets: 0, ...}
  """
  def get_config do
    %{
      enabled: enabled?(),
      total_tickets: count_all_tickets(),
      open_tickets: count_tickets_by_status("open"),
      in_progress_tickets: count_tickets_by_status("in_progress"),
      resolved_tickets: count_tickets_by_status("resolved"),
      closed_tickets: count_tickets_by_status("closed"),
      internal_notes_enabled:
        Settings.get_boolean_setting("customer_support_internal_notes_enabled", true),
      attachments_enabled:
        Settings.get_boolean_setting("customer_support_attachments_enabled", true),
      allow_reopen: Settings.get_boolean_setting("customer_support_allow_reopen", true),
      allow_anonymous_requests:
        Settings.get_boolean_setting("customer_support_allow_anonymous_requests", false)
    }
  end

  @doc "Returns stats for the module card on the admin Modules page."
  def module_stats do
    config = get_config()

    [
      %{label: gettext("Total"), value: config[:total_tickets] || 0},
      %{label: gettext("Open"), value: config[:open_tickets] || 0},
      %{label: gettext("In Progress"), value: config[:in_progress_tickets] || 0}
    ]
  end

  defp count_all_tickets do
    Ticket |> exclude_unverified_guests() |> repo().aggregate(:count, :uuid)
  rescue
    _ -> 0
  end

  defp count_tickets_by_status(status) do
    from(t in Ticket, where: t.status == ^status)
    |> exclude_unverified_guests()
    |> repo().aggregate(:count)
  rescue
    _ -> 0
  end

  # ============================================================================
  # Module Behaviour Callbacks
  # ============================================================================

  @impl PhoenixKit.Module
  def module_key, do: "customer_support"

  @impl PhoenixKit.Module
  def module_name, do: "Customer Support"

  @impl PhoenixKit.Module
  def version, do: "0.7.0"

  @impl PhoenixKit.Module
  def route_module, do: PhoenixKitCustomerSupport.Routes

  # Declares this module's own migration chain — V1 adopts the 4 ticket
  # tables' current core-created shape; its one real change is relaxing
  # `phoenix_kit_ticket_status_history.changed_by_uuid` to nullable.
  @impl PhoenixKit.Module
  def migration_module, do: PhoenixKitCustomerSupport.Migrations

  @doc """
  The places in this module's tables that point at a stored file; see
  `PhoenixKitCustomerSupport.FileReferences`.
  """
  @impl PhoenixKit.Module
  def file_references, do: PhoenixKitCustomerSupport.FileReferences.pairs()

  @doc """
  The manifest of this module's tables, for `mix phoenix_kit.repair` and
  `mix phoenix_kit.doctor`; see `PhoenixKitCustomerSupport.ExpectedSchema`.
  """
  @impl PhoenixKit.Module
  def expected_schema, do: PhoenixKitCustomerSupport.ExpectedSchema

  @impl PhoenixKit.Module
  def css_sources, do: [:phoenix_kit_customer_support]

  # The daily cleanup of unconfirmed guest requests. Declared so `mix
  # phoenix_kit.install` / `update` write it into the host's crontab; it runs
  # in core's `default` queue and deletes nothing unless an admin turns the
  # cleanup on (`PhoenixKitCustomerSupport.UnconfirmedRequests`).
  @impl PhoenixKit.Module
  def oban_crons,
    do: [{"30 3 * * *", PhoenixKitCustomerSupport.Workers.UnconfirmedCleanupWorker}]

  @impl PhoenixKit.Module
  def permission_metadata do
    %{
      key: "customer_support",
      label: "Customer Support",
      icon: "hero-lifebuoy",
      description: "Support ticket management and customer communication"
    }
  end

  @impl PhoenixKit.Module
  def admin_tabs do
    [
      Tab.new!(
        id: :admin_customer_support,
        label: "Customer Support",
        icon: "hero-lifebuoy",
        path: "customer-support",
        priority: 620,
        level: :admin,
        permission: "customer_support",
        match: :prefix,
        group: :admin_modules,
        subtab_display: :when_active,
        highlight_with_subtabs: false,
        gettext_backend: PhoenixKitCustomerSupport.Gettext
      ),
      Tab.new!(
        id: :admin_customer_support_tickets,
        label: "Tickets",
        icon: "hero-ticket",
        path: "customer-support/tickets",
        priority: 621,
        level: :admin,
        permission: "customer_support",
        parent: :admin_customer_support,
        match: :prefix,
        gettext_backend: PhoenixKitCustomerSupport.Gettext
      )
    ]
  end

  @impl PhoenixKit.Module
  def settings_tabs do
    [
      Tab.new!(
        id: :admin_settings_customer_support,
        label: "Customer Support",
        icon: "hero-lifebuoy",
        path: "customer-support",
        priority: 923,
        level: :admin,
        parent: :admin_settings,
        permission: "customer_support",
        gettext_backend: PhoenixKitCustomerSupport.Gettext
      )
    ]
  end

  @impl PhoenixKit.Module
  def user_dashboard_tabs do
    [
      Tab.new!(
        id: :dashboard_customer_support_tickets,
        label: "My Tickets",
        icon: "hero-ticket",
        path: "customer-support/tickets",
        priority: 800,
        match: :prefix,
        group: :account,
        gettext_backend: PhoenixKitCustomerSupport.Gettext
      )
    ]
  end

  # ============================================================================
  # Ticket CRUD Operations
  # ============================================================================

  @doc """
  Creates a new ticket.

  ## Parameters

  - `user_uuid` - Customer who created the ticket
  - `attrs` - Ticket attributes (title, description)

  ## Examples

      iex> create_ticket(user_uuid, %{title: "Bug report", description: "Something is wrong"})
      {:ok, %Ticket{}}

      iex> create_ticket(user_uuid, %{title: ""})
      {:error, %Ecto.Changeset{}}
  """
  def create_ticket(user_uuid, attrs) when is_binary(user_uuid) do
    create_ticket_with_uuid(user_uuid, attrs)
  end

  defp create_ticket_with_uuid(user_uuid, attrs) do
    attrs =
      attrs
      |> ensure_string_keys()
      |> Map.put("user_uuid", user_uuid)
      |> Map.put("status", "open")

    commit_and_broadcast(fn ->
      with {:ok, ticket} <- %Ticket{} |> Ticket.changeset(attrs) |> repo().insert() do
        create_status_history(ticket.uuid, user_uuid, nil, "open", nil)
        # Preloaded like the staff list's rows: the List page prepends the
        # broadcast ticket and reads `ticket.user` / `ticket.assigned_to`.
        loaded = repo().preload(ticket, [:user, :assigned_to])
        {:ok, ticket, [fn -> Events.broadcast_ticket_created(loaded) end]}
      end
    end)
  end

  @doc """
  Updates an existing ticket.

  ## Parameters

  - `ticket` - Ticket struct to update
  - `attrs` - Attributes to update

  ## Examples

      iex> update_ticket(ticket, %{title: "Updated Title"})
      {:ok, %Ticket{}}
  """
  def update_ticket(%Ticket{} = ticket, attrs) do
    with {:ok, updated_ticket} <- write_ticket(ticket, attrs) do
      Events.broadcast_ticket_updated(updated_ticket)
      {:ok, updated_ticket}
    end
  end

  # The write without the broadcast, for callers inside a transaction.
  # Changing `assigned_to_uuid` makes Ecto reset a loaded `assigned_to` to
  # NotLoaded, and the pages that receive the broadcast read `ticket.user` /
  # `ticket.assigned_to`: reload both.
  defp write_ticket(ticket, attrs) do
    with {:ok, updated} <- ticket |> Ticket.changeset(attrs) |> repo().update() do
      {:ok, repo().preload(updated, [:user, :assigned_to], force: true)}
    end
  end

  # Runs `fun` in a transaction and sends its broadcasts only once that has
  # committed: a subscriber re-reads the database on them, so one sent earlier
  # shows it the old rows, and one from a write that is then rolled back shows
  # it a change that never happened. `fun` returns `{:ok, result, broadcasts}`
  # (zero-arity functions) or `{:error, reason}`.
  defp commit_and_broadcast(fun) do
    repo().transaction(fn ->
      case fun.() do
        {:ok, result, broadcasts} -> {result, broadcasts}
        {:error, reason} -> repo().rollback(reason)
      end
    end)
    |> case do
      {:ok, {result, broadcasts}} ->
        Enum.each(broadcasts, & &1.())
        {:ok, result}

      error ->
        error
    end
  end

  @doc """
  Deletes a ticket and all related data.

  ## Parameters

  - `ticket` - Ticket struct to delete

  ## Examples

      iex> delete_ticket(ticket)
      {:ok, %Ticket{}}
  """
  def delete_ticket(%Ticket{} = ticket) do
    case repo().delete(ticket) do
      {:ok, deleted} ->
        Events.broadcast_ticket_deleted(deleted)
        {:ok, deleted}

      error ->
        error
    end
  end

  @doc """
  Gets a single ticket by ID with optional preloads.

  Raises `Ecto.NoResultsError` if ticket not found.

  ## Parameters

  - `id` - Ticket ID (UUIDv7)
  - `opts` - Options
    - `:preload` - List of associations to preload

  ## Examples

      iex> get_ticket!("018e3c4a-...")
      %Ticket{}

      iex> get_ticket!("018e3c4a-...", preload: [:user, :assigned_to, :comments])
      %Ticket{user: %User{}, assigned_to: %User{}, comments: [...]}
  """
  def get_ticket!(id, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [])

    Ticket
    |> repo().get!(id)
    |> repo().preload(preloads)
  end

  @doc """
  Gets a single ticket by ID. Returns nil if not found.
  """
  def get_ticket(id, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [])

    case repo().get(Ticket, id) do
      nil -> nil
      ticket -> repo().preload(ticket, preloads)
    end
  end

  @doc """
  Gets a single ticket by slug.

  ## Parameters

  - `slug` - Ticket slug
  - `opts` - Options
    - `:preload` - List of associations to preload

  ## Examples

      iex> get_ticket_by_slug("cannot-login-to-my-account")
      %Ticket{}
  """
  def get_ticket_by_slug(slug, opts \\ []) when is_binary(slug) do
    preloads = Keyword.get(opts, :preload, [])

    Ticket
    |> where([t], t.slug == ^slug)
    |> repo().one()
    |> case do
      nil -> nil
      ticket -> repo().preload(ticket, preloads)
    end
  end

  @doc """
  Lists tickets with optional filtering and pagination.

  ## Parameters

  - `opts` - Options
    - `:user_uuid` - Filter by customer (ticket creator)
    - `:assigned_to_uuid` - Filter by assigned handler; `:unassigned` for
      tickets nobody is assigned to (`nil` means "no filter")
    - `:status` - Filter by status (open/in_progress/resolved/closed)
    - `:search` - Search in title and description
    - `:page` - Page number (default: 1)
    - `:per_page` - Items per page (default: 20)
    - `:preload` - Associations to preload
    - `:include_unverified_guests` - also return guest requests whose email
      was never verified (hidden by default, see
      `PhoenixKitCustomerSupport.GuestRequests`)

  ## Examples

      iex> list_tickets()
      [%Ticket{}, ...]

      iex> list_tickets(status: "open", assigned_to_uuid: :unassigned)
      [%Ticket{}, ...]
  """
  def list_tickets(opts \\ []) do
    preloads = Keyword.get(opts, :preload, [])
    page = Keyword.get(opts, :page, 1)
    per_page = Keyword.get(opts, :per_page, 20)

    opts
    |> filtered_tickets_query()
    # `inserted_at` has second precision: the uuid breaks ties, so tickets
    # created in the same second keep one order from page to page.
    |> order_by([t], desc: t.inserted_at, desc: t.uuid)
    |> paginate(page, per_page)
    |> repo().all()
    |> repo().preload(preloads)
  end

  @doc """
  Counts the tickets `list_tickets/1` would return over all pages: the same
  `:user_uuid`, `:assigned_to_uuid`, `:status`, `:search` and
  `:include_unverified_guests` filters; paging and preload options are ignored.

  ## Examples

      iex> count_tickets(status: "open", search: "refund")
      3
  """
  def count_tickets(opts \\ []) do
    opts
    |> filtered_tickets_query()
    |> repo().aggregate(:count, :uuid)
  end

  defp filtered_tickets_query(opts) do
    Ticket
    |> maybe_filter_by_user(Keyword.get(opts, :user_uuid))
    |> maybe_filter_by_assigned_to(Keyword.get(opts, :assigned_to_uuid))
    |> maybe_filter_by_status(Keyword.get(opts, :status))
    |> search_tickets(Keyword.get(opts, :search))
    |> then(fn query ->
      if Keyword.get(opts, :include_unverified_guests, false),
        do: query,
        else: exclude_unverified_guests(query)
    end)
  end

  @doc """
  Lists unassigned tickets (where assigned_to_uuid is nil).
  """
  def list_unassigned_tickets(opts \\ []) do
    list_tickets(Keyword.put(opts, :assigned_to_uuid, :unassigned))
  end

  @doc """
  Lists tickets assigned to a specific handler.
  """
  def list_tickets_assigned_to(handler_uuid, opts \\ []) when is_binary(handler_uuid) do
    list_tickets(Keyword.put(opts, :assigned_to_uuid, handler_uuid))
  end

  @doc """
  Lists tickets created by a specific user.
  """
  def list_user_tickets(user_uuid, opts \\ []) when is_binary(user_uuid) do
    list_tickets(Keyword.put(opts, :user_uuid, user_uuid))
  end

  # ============================================================================
  # Status Transitions
  # ============================================================================

  @doc """
  Assigns a ticket to a support staff member.

  If the ticket is open, it will be moved to in_progress.

  ## Parameters

  - `ticket` - Ticket to assign
  - `handler_uuid` - UUID of the support staff
  - `changed_by` - User making the change

  ## Examples

      iex> assign_ticket(ticket, handler_uuid, current_user)
      {:ok, %Ticket{assigned_to_uuid: handler_uuid}}
  """
  def assign_ticket(%Ticket{} = ticket, handler_uuid, changed_by)
      when is_binary(handler_uuid) do
    commit_and_broadcast(fn -> do_assign(ticket, handler_uuid, changed_by) end)
  end

  # Decided on the row as it is now: the caller's copy may be from before
  # another staff member closed or reassigned the ticket.
  defp do_assign(ticket, handler_uuid, changed_by) do
    current = lock_current(ticket)
    old_assignee_uuid = current.assigned_to_uuid

    # An open ticket moves to in_progress. The history row encodes that as
    # from→to; otherwise from == to, which the template renders as a pure
    # assignment event.
    new_status = if current.status == "open", do: "in_progress", else: current.status

    if old_assignee_uuid == handler_uuid and new_status == current.status,
      do: assignee_unchanged(current),
      else: write_assignment(current, handler_uuid, new_status, changed_by)
  end

  defp write_assignment(current, handler_uuid, new_status, changed_by) do
    old_assignee_uuid = current.assigned_to_uuid

    with {:ok, updated} <-
           write_ticket(current, %{assigned_to_uuid: handler_uuid, status: new_status}) do
      create_status_history(
        current.uuid,
        get_user_uuid(changed_by),
        current.status,
        new_status,
        "Assigned to #{describe_user(handler_uuid)}"
      )

      {:ok, updated,
       [
         fn -> Events.broadcast_ticket_updated(updated) end,
         fn -> Events.broadcast_ticket_assigned(updated, old_assignee_uuid, handler_uuid) end
       ]}
    end
  end

  # Another staff member already made the same change: no second history row.
  # Still announced as updated, for the title an edit may have written.
  defp assignee_unchanged(current) do
    ticket = repo().preload(current, [:user, :assigned_to])
    {:ok, ticket, [fn -> Events.broadcast_ticket_updated(ticket) end]}
  end

  # A row that is gone falls back to the caller's copy, whose update then
  # raises `Ecto.StaleEntryError` like any other write to a deleted ticket.
  defp lock_current(%Ticket{uuid: uuid} = ticket) do
    repo().one(from(t in Ticket, where: t.uuid == ^uuid, lock: "FOR UPDATE")) || ticket
  end

  @doc """
  The staff Edit form's save: updates the title and description and applies
  an assignee change in one transaction, so a refused assignment leaves
  nothing half-saved. `assignee` is the selected uuid, `""` for
  Unassigned, or `nil` to leave the assignee alone; an unchanged assignee
  writes no history. The assignee goes through `assign_ticket/3` /
  `unassign_ticket/2`, so the change is recorded in the status history. The
  status is never taken from here (`attrs` other than title and
  description are ignored).
  """
  def edit_ticket(%Ticket{} = ticket, attrs, assignee, changed_by) do
    content = attrs |> ensure_string_keys() |> Map.take(["title", "description"])

    commit_and_broadcast(fn ->
      with {:ok, updated} <- write_ticket(ticket, content) do
        case change_assignee(updated, assignee, changed_by) do
          :unchanged -> {:ok, updated, [fn -> Events.broadcast_ticket_updated(updated) end]}
          result -> result
        end
      end
    end)
  end

  # Compared with the assignee the form was opened with: a form that left it
  # alone does not undo a reassignment made meanwhile.
  defp change_assignee(ticket, "", actor) when not is_nil(ticket.assigned_to_uuid),
    do: do_unassign(ticket, actor)

  defp change_assignee(ticket, uuid, actor)
       when is_binary(uuid) and uuid != "" and uuid != ticket.assigned_to_uuid,
       do: do_assign(ticket, uuid, actor)

  defp change_assignee(_ticket, _assignee, _actor), do: :unchanged

  @doc """
  Removes a ticket's assignee, recorded in the status history like an
  assignment (`from == to`, note "Unassigned") and broadcast as
  `{:ticket_assigned, ticket, old_assignee_uuid, nil}`. The status is left
  as it is. Decided on the row as it is now, like an assignment: a caller's
  copy that already shows no assignee does not skip the lock, so a ticket
  assigned meanwhile is still unassigned. A ticket that is unassigned now
  is returned unchanged (announced as updated, as a repeated assignment is).
  """
  def unassign_ticket(%Ticket{} = ticket, changed_by) do
    commit_and_broadcast(fn -> do_unassign(ticket, changed_by) end)
  end

  defp do_unassign(ticket, changed_by) do
    current = lock_current(ticket)

    if is_nil(current.assigned_to_uuid),
      do: assignee_unchanged(current),
      else: clear_assignee(current, changed_by)
  end

  defp clear_assignee(current, changed_by) do
    with {:ok, updated} <- write_ticket(current, %{assigned_to_uuid: nil}) do
      create_status_history(
        current.uuid,
        get_user_uuid(changed_by),
        current.status,
        current.status,
        "Unassigned"
      )

      {:ok, updated,
       [
         fn -> Events.broadcast_ticket_updated(updated) end,
         fn -> Events.broadcast_ticket_assigned(updated, current.assigned_to_uuid, nil) end
       ]}
    end
  end

  defp describe_user(user_uuid) when is_binary(user_uuid) do
    case repo().get(PhoenixKit.Users.Auth.User, user_uuid) do
      %{email: email} -> email
      _ -> user_uuid
    end
  end

  @doc """
  Moves ticket to in_progress status.

  ## Parameters

  - `ticket` - Ticket to update
  - `changed_by` - User making the change

  ## Examples

      iex> start_progress(ticket, current_user)
      {:ok, %Ticket{status: "in_progress"}}
  """
  def start_progress(%Ticket{} = ticket, changed_by) do
    transition_status(ticket, "in_progress", changed_by)
  end

  @doc """
  Resolves a ticket.

  ## Parameters

  - `ticket` - Ticket to resolve
  - `changed_by` - User making the change
  - `reason` - Optional resolution reason

  ## Examples

      iex> resolve_ticket(ticket, current_user, "Fixed in version 2.0.1")
      {:ok, %Ticket{status: "resolved"}}
  """
  def resolve_ticket(%Ticket{} = ticket, changed_by, reason \\ nil) do
    transition_status(ticket, "resolved", changed_by, reason)
  end

  @doc """
  Closes a ticket.

  ## Parameters

  - `ticket` - Ticket to close
  - `changed_by` - User making the change
  - `reason` - Optional close reason

  ## Examples

      iex> close_ticket(ticket, current_user, "No response from customer")
      {:ok, %Ticket{status: "closed"}}
  """
  def close_ticket(%Ticket{} = ticket, changed_by, reason \\ nil) do
    transition_status(ticket, "closed", changed_by, reason)
  end

  @doc """
  Reopens a closed or resolved ticket, or returns an in-progress one to open.

  Reopening a closed or resolved ticket answers `{:error, :reopen_not_allowed}`
  while the `customer_support_allow_reopen` setting is off.

  ## Parameters

  - `ticket` - Ticket to reopen
  - `changed_by` - User making the change
  - `reason` - Optional reopen reason

  ## Examples

      iex> reopen_ticket(ticket, current_user, "Issue still occurring")
      {:ok, %Ticket{status: "open"}}
  """
  def reopen_ticket(%Ticket{} = ticket, changed_by, reason \\ nil) do
    transition_status(ticket, "open", changed_by, reason)
  end

  # Decided on the row as it is now, like an assignment: the caller's copy may
  # be from before another staff member changed the status.
  defp transition_status(%Ticket{} = ticket, new_status, changed_by, reason \\ nil) do
    commit_and_broadcast(fn ->
      current = lock_current(ticket)
      old_status = current.status

      with :ok <- check_transition(old_status, new_status),
           {:ok, updated} <- write_ticket(current, status_attrs(new_status)) do
        create_status_history(
          current.uuid,
          get_user_uuid(changed_by),
          old_status,
          new_status,
          reason
        )

        {:ok, updated,
         [fn -> Events.broadcast_ticket_status_changed(updated, old_status, new_status) end]}
      end
    end)
  end

  defp check_transition(old_status, new_status) do
    cond do
      not Ticket.valid_transition?(old_status, new_status) ->
        {:error, :invalid_transition}

      reopening?(old_status, new_status) and not reopen_allowed?() ->
        {:error, :reopen_not_allowed}

      true ->
        :ok
    end
  end

  # Returning an in-progress ticket to open is not a reopening.
  defp reopening?(old_status, new_status),
    do: new_status == "open" and old_status in ["resolved", "closed"]

  defp reopen_allowed?, do: Settings.get_boolean_setting("customer_support_allow_reopen", true)

  defp status_attrs("resolved"), do: %{status: "resolved", resolved_at: UtilsDate.utc_now()}
  defp status_attrs("closed"), do: %{status: "closed", closed_at: UtilsDate.utc_now()}
  defp status_attrs("open"), do: %{status: "open", resolved_at: nil, closed_at: nil}
  defp status_attrs(status), do: %{status: status}

  defp create_status_history(ticket_uuid, changed_by_uuid, from_status, to_status, reason) do
    %TicketStatusHistory{}
    |> TicketStatusHistory.changeset(%{
      ticket_uuid: ticket_uuid,
      changed_by_uuid: changed_by_uuid,
      from_status: from_status,
      to_status: to_status,
      reason: reason
    })
    |> repo().insert()
  end

  # ============================================================================
  # Comments
  # ============================================================================

  @doc """
  Creates a public comment on a ticket.

  ## Parameters

  - `ticket_uuid` - ID of the ticket
  - `user_uuid` - ID of the commenter
  - `attrs` - Comment attributes (content, optional parent_id)
  - `opts` - `as_customer: true` for the ticket's own customer: under the
    ticket's row lock, refuses with `{:error, :closed}` on a closed ticket
    and `{:error, :not_found}` when the ticket is gone or not theirs;
    `file_uuids: [...]` attaches stored files in the same transaction, so a
    page that reloads on the broadcast already sees them (a file deleted
    meanwhile is left out)

  ## Examples

      iex> create_comment(ticket.uuid, user_uuid, %{content: "Thanks for looking into this!"})
      {:ok, %TicketComment{}}
  """
  def create_comment(ticket_uuid, user_uuid, attrs, opts \\ []) when is_binary(user_uuid) do
    attrs =
      attrs
      |> ensure_string_keys()
      |> Map.put("ticket_uuid", ticket_uuid)
      |> Map.put("user_uuid", user_uuid)
      |> Map.put("is_internal", false)

    attrs = maybe_calculate_depth(attrs)

    repo().transaction(fn ->
      if Keyword.get(opts, :as_customer, false),
        do: check_customer_can_comment!(ticket_uuid, user_uuid)

      case %TicketComment{}
           |> TicketComment.changeset(attrs)
           |> repo().insert() do
        {:ok, comment} ->
          increment_comment_count(ticket_uuid)
          attach_comment_files(comment, Keyword.get(opts, :file_uuids, []))
          ticket = repo().get(Ticket, ticket_uuid)
          {comment, ticket}

        {:error, changeset} ->
          repo().rollback(changeset)
      end
    end)
    |> case do
      {:ok, {comment, ticket}} ->
        Events.broadcast_comment_created(comment, ticket)

        # A staff (or account) reply on a guest request mails the guest a
        # fresh link: they have no account to be notified through.
        if ticket && Ticket.guest?(ticket), do: GuestRequests.notify_reply(ticket, comment)
        {:ok, comment}

      error ->
        error
    end
  end

  # The savepoint keeps one refused row (its file is gone) from aborting the
  # comment's transaction.
  defp attach_comment_files(comment, file_uuids) do
    file_uuids
    |> Enum.uniq()
    |> Enum.with_index(1)
    |> Enum.each(fn {file_uuid, position} ->
      %TicketAttachment{}
      |> TicketAttachment.changeset(%{
        comment_uuid: comment.uuid,
        file_uuid: file_uuid,
        position: position
      })
      |> repo().insert(mode: :savepoint)
    end)
  end

  # Under the ticket's row lock, so a close committed by staff while the
  # customer's page was open is seen (the guest path re-reads the same way).
  defp check_customer_can_comment!(ticket_uuid, user_uuid) do
    case repo().one(from(t in Ticket, where: t.uuid == ^ticket_uuid, lock: "FOR UPDATE")) do
      %Ticket{user_uuid: ^user_uuid} = ticket ->
        unless Ticket.can_comment?(ticket), do: repo().rollback(:closed)

      _ ->
        repo().rollback(:not_found)
    end
  end

  @doc """
  Creates an internal note on a ticket (visible only to support staff).

  ## Parameters

  - `ticket_uuid` - ID of the ticket
  - `user_uuid` - ID of the staff member
  - `attrs` - Note attributes (content)

  ## Examples

      iex> create_internal_note(ticket.uuid, staff_uuid, %{content: "Customer seems frustrated"})
      {:ok, %TicketComment{is_internal: true}}
  """
  def create_internal_note(ticket_uuid, user_uuid, attrs) when is_binary(user_uuid) do
    attrs =
      attrs
      |> ensure_string_keys()
      |> Map.put("ticket_uuid", ticket_uuid)
      |> Map.put("user_uuid", user_uuid)
      |> Map.put("is_internal", true)

    attrs = maybe_calculate_depth(attrs)

    %TicketComment{}
    |> TicketComment.changeset(attrs)
    |> repo().insert()
    |> case do
      {:ok, comment} ->
        ticket = repo().get(Ticket, ticket_uuid)
        Events.broadcast_internal_note_created(comment, ticket)
        {:ok, comment}

      error ->
        error
    end
  end

  @doc """
  Updates a comment.
  """
  def update_comment(%TicketComment{} = comment, attrs) do
    comment
    |> TicketComment.changeset(attrs)
    |> repo().update()
  end

  @doc """
  Deletes a comment.
  """
  def delete_comment(%TicketComment{} = comment) do
    repo().transaction(fn ->
      case repo().delete(comment) do
        {:ok, deleted} ->
          unless comment.is_internal do
            decrement_comment_count(comment.ticket_uuid)
          end

          deleted

        {:error, changeset} ->
          repo().rollback(changeset)
      end
    end)
  end

  @doc """
  Gets a comment by ID.
  """
  def get_comment!(id, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [])

    TicketComment
    |> repo().get!(id)
    |> repo().preload(preloads)
  end

  @doc """
  Gets a comment of the given ticket. Returns nil when there is no such
  comment, when it belongs to another ticket, or when the id is not a UUID.
  """
  def get_ticket_comment(ticket_uuid, comment_uuid) do
    with {:ok, ticket_uuid} <- Ecto.UUID.cast(ticket_uuid),
         {:ok, comment_uuid} <- Ecto.UUID.cast(comment_uuid) do
      repo().get_by(TicketComment, uuid: comment_uuid, ticket_uuid: ticket_uuid)
    else
      _ -> nil
    end
  end

  @doc """
  Lists public comments for a ticket (excludes internal notes).
  """
  def list_public_comments(ticket_uuid, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [:user])

    from(c in TicketComment,
      where: c.ticket_uuid == ^ticket_uuid and c.is_internal == false,
      order_by: [asc: c.inserted_at]
    )
    |> repo().all()
    |> repo().preload(preloads)
  end

  @doc """
  Lists all comments for a ticket (includes internal notes). For staff use only.
  """
  def list_all_comments(ticket_uuid, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [:user])

    from(c in TicketComment,
      where: c.ticket_uuid == ^ticket_uuid,
      order_by: [asc: c.inserted_at]
    )
    |> repo().all()
    |> repo().preload(preloads)
  end

  @doc """
  Lists only internal notes for a ticket.
  """
  def list_internal_notes(ticket_uuid, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [:user])

    from(c in TicketComment,
      where: c.ticket_uuid == ^ticket_uuid and c.is_internal == true,
      order_by: [asc: c.inserted_at]
    )
    |> repo().all()
    |> repo().preload(preloads)
  end

  defp maybe_calculate_depth(attrs) do
    parent_uuid = Map.get(attrs, "parent_uuid") || Map.get(attrs, :parent_uuid)

    if parent_uuid do
      parent = repo().get!(TicketComment, parent_uuid)
      Map.put(attrs, "depth", parent.depth + 1)
    else
      Map.put(attrs, "depth", 0)
    end
  end

  defp increment_comment_count(ticket_uuid) do
    from(t in Ticket, where: t.uuid == ^ticket_uuid)
    |> repo().update_all(inc: [comment_count: 1])
  end

  defp decrement_comment_count(ticket_uuid) do
    from(t in Ticket, where: t.uuid == ^ticket_uuid)
    |> repo().update_all(inc: [comment_count: -1])
  end

  defp ensure_string_keys(map) when is_map(map) do
    Map.new(map, fn
      {k, v} when is_atom(k) -> {Atom.to_string(k), v}
      {k, v} -> {k, v}
    end)
  end

  # ============================================================================
  # Attachments
  # ============================================================================

  @doc """
  Attaches a file to a ticket.

  ## Parameters

  - `ticket_uuid` - ID of the ticket
  - `file_uuid` - UUID of the uploaded file
  - `opts` - Options
    - `:position` - Display order (default: auto-calculated)
    - `:caption` - Optional caption

  ## Examples

      iex> add_attachment_to_ticket(ticket.uuid, file.uuid, caption: "Error screenshot")
      {:ok, %TicketAttachment{}}
  """
  def add_attachment_to_ticket(ticket_uuid, file_uuid, opts \\ []) do
    position = Keyword.get(opts, :position) || next_ticket_attachment_position(ticket_uuid)
    caption = Keyword.get(opts, :caption)

    %TicketAttachment{}
    |> TicketAttachment.changeset(%{
      ticket_uuid: ticket_uuid,
      file_uuid: file_uuid,
      position: position,
      caption: caption
    })
    |> repo().insert()
  end

  @doc """
  Attaches a file to a comment.
  """
  def add_attachment_to_comment(comment_uuid, file_uuid, opts \\ []) do
    position = Keyword.get(opts, :position) || next_comment_attachment_position(comment_uuid)
    caption = Keyword.get(opts, :caption)

    %TicketAttachment{}
    |> TicketAttachment.changeset(%{
      comment_uuid: comment_uuid,
      file_uuid: file_uuid,
      position: position,
      caption: caption
    })
    |> repo().insert()
  end

  @doc """
  Removes an attachment. Returns `{:error, :not_found}` when it is already
  gone or the id is not a UUID.

  ## Options

    * `:ticket_uuid` - remove it only if it is attached to this ticket
      (directly, not through a comment)
  """
  def remove_attachment(attachment_uuid, opts \\ []) do
    with {:ok, uuid} <- Ecto.UUID.cast(attachment_uuid),
         %TicketAttachment{} = attachment <- repo().get(TicketAttachment, uuid),
         true <- attachment_of_ticket?(attachment, Keyword.get(opts, :ticket_uuid)) do
      repo().delete(attachment)
    else
      _ -> {:error, :not_found}
    end
  end

  defp attachment_of_ticket?(_attachment, nil), do: true
  defp attachment_of_ticket?(attachment, ticket_uuid), do: attachment.ticket_uuid == ticket_uuid

  @doc """
  Lists attachments for a ticket.
  """
  def list_ticket_attachments(ticket_uuid, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [:file])

    from(a in TicketAttachment,
      where: a.ticket_uuid == ^ticket_uuid and is_nil(a.comment_uuid),
      order_by: [asc: a.position]
    )
    |> repo().all()
    |> repo().preload(preloads)
  end

  @doc """
  Lists attachments for a comment.
  """
  def list_comment_attachments(comment_uuid, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [:file])

    from(a in TicketAttachment,
      where: a.comment_uuid == ^comment_uuid,
      order_by: [asc: a.position]
    )
    |> repo().all()
    |> repo().preload(preloads)
  end

  defp next_ticket_attachment_position(ticket_uuid) do
    from(a in TicketAttachment,
      where: a.ticket_uuid == ^ticket_uuid and is_nil(a.comment_uuid),
      select: coalesce(max(a.position), 0)
    )
    |> repo().one()
    |> Kernel.+(1)
  end

  defp next_comment_attachment_position(comment_uuid) do
    from(a in TicketAttachment,
      where: a.comment_uuid == ^comment_uuid,
      select: coalesce(max(a.position), 0)
    )
    |> repo().one()
    |> Kernel.+(1)
  end

  # ============================================================================
  # Status History
  # ============================================================================

  @doc """
  Gets the status history for a ticket.
  """
  def get_status_history(ticket_uuid, opts \\ []) do
    preloads = Keyword.get(opts, :preload, [:changed_by])

    from(h in TicketStatusHistory,
      where: h.ticket_uuid == ^ticket_uuid,
      order_by: [asc: h.inserted_at]
    )
    |> repo().all()
    |> repo().preload(preloads)
  end

  # ============================================================================
  # Statistics
  # ============================================================================

  @doc """
  Gets ticket statistics.
  """
  def get_stats do
    %{
      total: count_all_tickets(),
      open: count_tickets_by_status("open"),
      in_progress: count_tickets_by_status("in_progress"),
      resolved: count_tickets_by_status("resolved"),
      closed: count_tickets_by_status("closed"),
      unassigned: count_unassigned_tickets()
    }
  end

  defp count_unassigned_tickets do
    from(t in Ticket, where: is_nil(t.assigned_to_uuid) and t.status in ["open", "in_progress"])
    |> exclude_unverified_guests()
    |> repo().aggregate(:count)
  rescue
    _ -> 0
  end

  # ============================================================================
  # Private Helpers
  # ============================================================================

  @doc false
  # A guest request stays out of staff lists and counts until its requester
  # opened the emailed link (`GuestRequests.verify/1`): an open guest form
  # otherwise lets anyone fill the queue with unverifiable addresses.
  def exclude_unverified_guests(query) do
    # Only a ticket that is still a guest's: one moved to an account
    # (`user_uuid` set) shows like any account ticket.
    where(
      query,
      [t],
      not is_nil(t.user_uuid) or is_nil(t.guest_email) or not is_nil(t.guest_verified_at)
    )
  end

  defp maybe_filter_by_user(query, nil), do: query

  defp maybe_filter_by_user(query, user_uuid) when is_binary(user_uuid) do
    where(query, [t], t.user_uuid == ^user_uuid)
  end

  defp maybe_filter_by_assigned_to(query, nil), do: query

  defp maybe_filter_by_assigned_to(query, :unassigned) do
    where(query, [t], is_nil(t.assigned_to_uuid))
  end

  defp maybe_filter_by_assigned_to(query, assigned_to_uuid) when is_binary(assigned_to_uuid) do
    where(query, [t], t.assigned_to_uuid == ^assigned_to_uuid)
  end

  defp maybe_filter_by_status(query, nil), do: query

  defp maybe_filter_by_status(query, status) when is_binary(status) do
    where(query, [t], t.status == ^status)
  end

  defp maybe_filter_by_status(query, statuses) when is_list(statuses) do
    where(query, [t], t.status in ^statuses)
  end

  @doc false
  # Shared with `UnconfirmedRequests`, so both lists search alike.
  def search_tickets(query, search) when search in [nil, ""], do: query

  def search_tickets(query, search) do
    # `%` and `_` are searched for as typed (an address often has a `_`).
    search_pattern = "%" <> String.replace(search, ["\\", "%", "_"], &("\\" <> &1)) <> "%"

    # A guest request has no user to search by: match its name and email.
    where(
      query,
      [t],
      ilike(t.title, ^search_pattern) or ilike(t.description, ^search_pattern) or
        ilike(t.guest_email, ^search_pattern) or ilike(t.guest_name, ^search_pattern)
    )
  end

  defp paginate(query, page, per_page) do
    offset = (page - 1) * per_page

    query
    |> limit(^per_page)
    |> offset(^offset)
  end

  defp get_user_uuid(%{uuid: uuid}), do: uuid
  defp get_user_uuid(uuid) when is_binary(uuid), do: uuid
  defp get_user_uuid(_), do: nil

  defp repo do
    PhoenixKit.RepoHelper.repo()
  end
end
