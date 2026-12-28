defmodule PhoenixKitCustomerSupport.Web.List do
  @moduledoc """
  LiveView for displaying and managing support tickets in PhoenixKit admin panel.

  Provides comprehensive ticket management interface with filtering, searching,
  and quick actions for the support ticketing system.

  ## Features

  - **Real-time Ticket List**: Live updates of tickets
  - **Status Filtering**: By open, in_progress, resolved, closed
  - **Assignment Filtering**: By handler, unassigned
  - **Search Functionality**: Search across titles and descriptions
  - **Pagination**: Handle large volumes of tickets
  - **Quick Actions**: View, assign, change status
  - **Statistics Summary**: Key metrics (open, in_progress, resolved, closed)

  ## Route

  This LiveView is mounted at `{prefix}/admin/customer-support/tickets` and requires
  appropriate admin or SupportAgent permissions.

  ## Permissions

  Access is restricted to users with admin, owner, or SupportAgent roles.
  """

  use PhoenixKitWeb, :live_view

  import PhoenixKitCustomerSupport.Web.ModuleGettext

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCustomerSupport
  alias PhoenixKitCustomerSupport.Events
  alias PhoenixKitCustomerSupport.GuestRequests
  alias PhoenixKitCustomerSupport.UnconfirmedRequests
  alias PhoenixKitCustomerSupport.Web.ListParams
  alias PhoenixKitWeb.Actor

  @impl true
  def mount(_params, _session, socket) do
    if tickets_enabled?() do
      current_user = socket.assigns[:phoenix_kit_current_user]

      # Subscribe to ticket events for real-time updates
      Events.subscribe_to_all()

      socket =
        socket
        |> assign(:page_title, cs_gettext("Support Tickets"))
        |> assign(:current_user, current_user)
        |> assign(:tickets, [])
        |> assign(:total_count, 0)
        |> assign(:stats, PhoenixKitCustomerSupport.get_stats())
        |> assign(:unconfirmed_count, UnconfirmedRequests.count())
        |> assign(:guest_requests_enabled, GuestRequests.enabled?())
        |> assign(:loading, true)
        |> assign_filter_defaults()
        |> assign_pagination_defaults()

      {:ok, socket}
    else
      {:ok,
       socket
       |> put_flash(:error, cs_gettext("Customer support is not enabled"))
       |> push_navigate(to: Routes.path("/admin"))}
    end
  end

  @impl true
  def handle_params(params, uri, socket) do
    path = URI.parse(uri).path

    if Regex.match?(~r{/customer-support$}, path) do
      {:noreply, push_navigate(socket, to: Routes.path("/admin/customer-support/tickets"))}
    else
      socket =
        socket
        |> apply_params(params)
        |> load_tickets()

      {:noreply, assign(socket, :loading, false)}
    end
  end

  @impl true
  def handle_event("filter", params, socket) do
    filter_params = view_params(socket)

    filter_params =
      case Map.get(params, "search") do
        %{"query" => query} -> Map.put(filter_params, "search", String.trim(query || ""))
        _ -> filter_params
      end

    filter_params =
      case Map.get(params, "filters") do
        %{"status" => status} when status != "" ->
          Map.put(filter_params, "status", status)

        _ ->
          filter_params
      end

    filter_params =
      case Map.get(params, "filters") do
        %{"assigned_to" => assigned} when assigned != "" ->
          Map.put(filter_params, "assigned_to", assigned)

        _ ->
          filter_params
      end

    {:noreply, push_patch(socket, to: filter_url(filter_params))}
  end

  @impl true
  def handle_event("clear_filters", _params, socket) do
    {:noreply, push_patch(socket, to: filter_url(view_params(socket)))}
  end

  @impl true
  def handle_event("confirm_unconfirmed", %{"uuid" => uuid}, socket) do
    case UnconfirmedRequests.confirm(uuid, Actor.opts(socket)) do
      {:ok, _ticket} ->
        {:noreply,
         socket
         |> put_flash(:info, cs_gettext("Request confirmed. It is now in the ticket list."))
         |> refresh_lists()}

      {:error, _} ->
        {:noreply,
         socket
         |> put_flash(:error, cs_gettext("This request is no longer unconfirmed."))
         |> refresh_lists()}
    end
  end

  @impl true
  def handle_event("delete_unconfirmed", %{"uuid" => uuid}, socket) do
    case UnconfirmedRequests.delete(uuid, Actor.opts(socket)) do
      {:ok, _ticket} ->
        {:noreply,
         socket
         |> put_flash(:info, cs_gettext("Request deleted."))
         |> refresh_lists()}

      {:error, _} ->
        {:noreply,
         socket
         |> put_flash(:error, cs_gettext("This request is no longer unconfirmed."))
         |> refresh_lists()}
    end
  end

  @impl true
  def handle_event("change_page", %{"page" => page}, socket) do
    params = socket |> build_current_params() |> Map.put("page", ListParams.page(page))

    {:noreply, push_patch(socket, to: filter_url(params))}
  end

  defp filter_url(params) do
    base = Routes.path("/admin/customer-support/tickets")

    case URI.encode_query(params) do
      "" -> base
      qs -> "#{base}?#{qs}"
    end
  end

  @impl true
  def handle_info({:ticket_created, ticket}, socket) do
    # Prepend new ticket to list if it matches current filters
    socket =
      cond do
        # A request that was unconfirmed a moment ago (its guest opened the
        # link, or another staff member confirmed it) leaves this view.
        unconfirmed_view?(socket) ->
          refresh_lists(socket)

        ticket_matches_filters?(ticket, socket) and
            not Enum.any?(socket.assigns.tickets, &(&1.uuid == ticket.uuid)) ->
          tickets = [ticket | socket.assigns.tickets]
          total_count = socket.assigns.total_count + 1

          socket
          |> assign(:tickets, tickets)
          |> assign(:total_count, total_count)
          |> assign(:stats, PhoenixKitCustomerSupport.get_stats())
          |> assign(:unconfirmed_count, UnconfirmedRequests.count())

        true ->
          # Just update stats if ticket doesn't match current filters
          socket
          |> assign(:stats, PhoenixKitCustomerSupport.get_stats())
          |> assign(:unconfirmed_count, UnconfirmedRequests.count())
      end

    {:noreply, socket}
  end

  # An unconfirmed request deleted by another staff member.
  def handle_info({:ticket_deleted, _ticket}, socket), do: {:noreply, refresh_lists(socket)}

  # A guest filed a request or the cleanup ran: only the unconfirmed view
  # and its count are affected.
  def handle_info(:unconfirmed_changed, socket) do
    if unconfirmed_view?(socket),
      do: {:noreply, refresh_lists(socket)},
      else: {:noreply, assign(socket, :unconfirmed_count, UnconfirmedRequests.count())}
  end

  # In the unconfirmed view any change may take a row out of it (moved to an
  # account, confirmed elsewhere): reload rather than patch the row.
  def handle_info({event, _ticket}, %{assigns: %{view: "unconfirmed"}} = socket)
      when event in [:ticket_updated] do
    {:noreply, refresh_lists(socket)}
  end

  def handle_info({event, _ticket, _old, _new}, %{assigns: %{view: "unconfirmed"}} = socket)
      when event in [:ticket_status_changed, :ticket_assigned] do
    {:noreply, refresh_lists(socket)}
  end

  @impl true
  def handle_info({:ticket_updated, ticket}, socket) do
    # Update ticket in list if present
    tickets =
      Enum.map(socket.assigns.tickets, fn t ->
        if t.uuid == ticket.uuid, do: ticket, else: t
      end)

    {:noreply, assign(socket, :tickets, tickets)}
  end

  @impl true
  def handle_info({:ticket_status_changed, ticket, _old_status, _new_status}, socket) do
    # Update ticket and stats
    tickets =
      Enum.map(socket.assigns.tickets, fn t ->
        if t.uuid == ticket.uuid, do: ticket, else: t
      end)

    socket =
      socket
      |> assign(:tickets, tickets)
      |> assign(:stats, PhoenixKitCustomerSupport.get_stats())

    {:noreply, socket}
  end

  @impl true
  def handle_info({:ticket_assigned, ticket, _old_assignee, _new_assignee}, socket) do
    # Update ticket in list
    tickets =
      Enum.map(socket.assigns.tickets, fn t ->
        if t.uuid == ticket.uuid, do: ticket, else: t
      end)

    {:noreply, assign(socket, :tickets, tickets)}
  end

  @impl true
  def handle_info({:tickets_bulk_updated, _tickets, _changes}, socket) do
    # Reload tickets and stats on bulk update
    socket =
      socket
      |> load_tickets()
      |> assign(:stats, PhoenixKitCustomerSupport.get_stats())

    {:noreply, socket}
  end

  # Comments have no fields displayed in the staff list.
  def handle_info({event, _comment, _ticket}, socket)
      when event in [:comment_created, :internal_note_created], do: {:noreply, socket}

  # Private functions

  defp tickets_enabled? do
    PhoenixKitCustomerSupport.enabled?()
  end

  defp assign_filter_defaults(socket) do
    socket
    |> assign(:view, nil)
    |> assign(:status_filter, nil)
    |> assign(:assigned_to_filter, nil)
    |> assign(:search_query, nil)
  end

  defp assign_pagination_defaults(socket) do
    per_page = Settings.get_setting("customer_support_per_page", "20") |> String.to_integer()

    socket
    |> assign(:page, 1)
    |> assign(:per_page, per_page)
    |> assign(:total_pages, 1)
  end

  defp apply_params(socket, params) do
    page = ListParams.page(Map.get(params, "page"))
    status = ListParams.status(Map.get(params, "status"))
    assigned_to = ListParams.assigned_to(Map.get(params, "assigned_to"))
    search = ListParams.search(Map.get(params, "search"))
    view = if Map.get(params, "view") == "unconfirmed", do: "unconfirmed"

    socket
    |> assign(:view, view)
    |> assign(:page, page)
    |> assign(:status_filter, status)
    |> assign(:assigned_to_filter, assigned_to)
    |> assign(:search_query, search)
  end

  defp load_tickets(%{assigns: %{view: "unconfirmed"}} = socket) do
    search = socket.assigns.search_query
    total_count = UnconfirmedRequests.count(search: search)
    total_pages = max(1, ceil(total_count / socket.assigns.per_page))
    # Confirming or deleting the last row of the last page must not leave an
    # empty page behind.
    page = min(socket.assigns.page, total_pages)

    tickets =
      UnconfirmedRequests.list(page: page, per_page: socket.assigns.per_page, search: search)

    socket
    |> assign(:page, page)
    |> assign(:tickets, tickets)
    |> assign(:total_count, total_count)
    |> assign(:total_pages, total_pages)
  end

  defp load_tickets(socket) do
    opts = build_query_opts(socket)

    # Counted with the same filters as the rows, so the total and the pager
    # follow the search and the assignee filter too.
    total_count = PhoenixKitCustomerSupport.count_tickets(opts)
    total_pages = max(1, ceil(total_count / socket.assigns.per_page))
    page = min(socket.assigns.page, total_pages)
    tickets = opts |> Keyword.put(:page, page) |> PhoenixKitCustomerSupport.list_tickets()

    socket
    |> assign(:page, page)
    |> assign(:tickets, tickets)
    |> assign(:total_count, total_count)
    |> assign(:total_pages, total_pages)
  end

  defp build_query_opts(socket) do
    opts = [
      page: socket.assigns.page,
      per_page: socket.assigns.per_page,
      preload: [:user, :assigned_to]
    ]

    opts =
      case socket.assigns.status_filter do
        nil -> opts
        status -> Keyword.put(opts, :status, status)
      end

    opts =
      case socket.assigns.assigned_to_filter do
        nil ->
          opts

        "unassigned" ->
          Keyword.put(opts, :assigned_to_uuid, :unassigned)

        handler_uuid ->
          Keyword.put(opts, :assigned_to_uuid, handler_uuid)
      end

    case socket.assigns.search_query do
      nil -> opts
      "" -> opts
      search -> Keyword.put(opts, :search, search)
    end
  end

  defp build_current_params(socket) do
    params = view_params(socket)

    params =
      if socket.assigns.status_filter,
        do: Map.put(params, "status", socket.assigns.status_filter),
        else: params

    params =
      if socket.assigns.assigned_to_filter,
        do: Map.put(params, "assigned_to", socket.assigns.assigned_to_filter),
        else: params

    if socket.assigns.search_query,
      do: Map.put(params, "search", socket.assigns.search_query),
      else: params
  end

  defp unconfirmed_view?(socket), do: socket.assigns.view == "unconfirmed"

  defp view_params(socket),
    do: if(unconfirmed_view?(socket), do: %{"view" => "unconfirmed"}, else: %{})

  defp refresh_lists(socket) do
    socket
    |> load_tickets()
    |> assign(:stats, PhoenixKitCustomerSupport.get_stats())
    |> assign(:unconfirmed_count, UnconfirmedRequests.count())
  end

  defp ticket_matches_filters?(ticket, socket) do
    status_filter = socket.assigns.status_filter
    assigned_to_filter = socket.assigns.assigned_to_filter
    search_query = socket.assigns.search_query

    matches_status?(ticket, status_filter) and
      matches_assigned?(ticket, assigned_to_filter) and
      matches_search?(ticket, search_query)
  end

  defp matches_status?(_ticket, nil), do: true
  defp matches_status?(ticket, status), do: ticket.status == status

  defp matches_assigned?(_ticket, nil), do: true
  defp matches_assigned?(ticket, "unassigned"), do: is_nil(ticket.assigned_to_uuid)

  defp matches_assigned?(ticket, handler_uuid),
    do: to_string(ticket.assigned_to_uuid) == handler_uuid

  defp matches_search?(_ticket, nil), do: true
  defp matches_search?(_ticket, ""), do: true

  defp matches_search?(ticket, query) do
    query = String.downcase(query)

    String.contains?(String.downcase(ticket.title || ""), query) or
      String.contains?(String.downcase(ticket.description || ""), query)
  end
end
