defmodule PhoenixKitCustomerSupport.Web.UserList do
  @moduledoc """
  LiveView for displaying user's support tickets.

  Users can view only their own tickets with status filtering and pagination.
  This is the user-facing ticket portal, separate from admin ticket management.
  """
  use PhoenixKitWeb, :live_view

  import PhoenixKitCustomerSupport.Web.ModuleGettext

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCustomerSupport
  alias PhoenixKitCustomerSupport.Events
  alias PhoenixKitCustomerSupport.Web.ListParams

  @impl true
  def mount(_params, _session, socket) do
    if PhoenixKitCustomerSupport.enabled?() do
      current_user = socket.assigns[:phoenix_kit_current_user]

      # Subscribe to user's ticket events for real-time updates
      if connected?(socket), do: Events.subscribe_to_user_tickets(current_user.uuid)

      socket =
        socket
        |> assign(:page_title, cs_gettext("My Tickets"))
        |> assign(:current_user, current_user)
        |> assign(:tickets, [])
        |> assign(:total_count, 0)
        |> assign(:loading, true)
        |> assign_filter_defaults()
        |> assign_pagination_defaults()

      {:ok, socket}
    else
      {:ok,
       socket
       |> put_flash(:error, cs_gettext("Tickets module is not enabled"))
       |> push_navigate(to: Routes.path("/dashboard"))}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      socket
      |> apply_params(params)
      |> load_user_tickets()

    {:noreply, assign(socket, :loading, false)}
  end

  @impl true
  def handle_event("filter", params, socket) do
    filter_params = %{}

    filter_params =
      case Map.get(params, "filters") do
        %{"status" => status} when status != "" ->
          Map.put(filter_params, "status", status)

        _ ->
          filter_params
      end

    {:noreply, push_patch(socket, to: list_url(filter_params))}
  end

  @impl true
  def handle_event("clear_filters", _params, socket) do
    {:noreply, push_patch(socket, to: Routes.path("/dashboard/customer-support/tickets"))}
  end

  @impl true
  def handle_event("change_page", %{"page" => page}, socket) do
    params = socket |> build_current_params() |> Map.put("page", ListParams.page(page))

    {:noreply, push_patch(socket, to: list_url(params))}
  end

  # The filter and the page travel in the query string (`Routes.path/2`'s
  # second argument is options such as `:locale`, not query params).
  defp list_url(params) do
    base = Routes.path("/dashboard/customer-support/tickets")

    case URI.encode_query(params) do
      "" -> base
      qs -> "#{base}?#{qs}"
    end
  end

  # Private functions

  defp assign_filter_defaults(socket) do
    assign(socket, :status_filter, nil)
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

    socket
    |> assign(:page, page)
    |> assign(:status_filter, status)
  end

  defp load_user_tickets(socket) do
    user_uuid = socket.assigns.current_user.uuid
    opts = build_query_opts(socket, user_uuid)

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

  defp build_query_opts(socket, user_uuid) do
    opts = [
      page: socket.assigns.page,
      per_page: socket.assigns.per_page,
      user_uuid: user_uuid,
      preload: [:assigned_to]
    ]

    case socket.assigns.status_filter do
      nil -> opts
      status -> Keyword.put(opts, :status, status)
    end
  end

  defp build_current_params(socket) do
    params = %{}

    if socket.assigns.status_filter,
      do: Map.put(params, "status", socket.assigns.status_filter),
      else: params
  end

  # A change that can add, drop or move rows, or change the count, reloads the
  # page of rows.
  @impl true
  def handle_info({event, _ticket}, socket) when event in [:ticket_created, :ticket_deleted],
    do: {:noreply, load_user_tickets(socket)}

  def handle_info({event, _ticket, _old, _new}, socket)
      when event in [:ticket_status_changed, :ticket_assigned],
      do: {:noreply, load_user_tickets(socket)}

  def handle_info({:tickets_bulk_updated, _tickets, _changes}, socket),
    do: {:noreply, load_user_tickets(socket)}

  def handle_info({:ticket_updated, ticket}, socket) do
    # Update ticket in list if present
    tickets =
      Enum.map(socket.assigns.tickets, fn t ->
        if t.uuid == ticket.uuid, do: ticket, else: t
      end)

    {:noreply, assign(socket, :tickets, tickets)}
  end

  # A public comment on one of this customer's tickets: only its count shows
  # in the list. The broadcast ticket carries no preloads, so the row is
  # patched rather than replaced.
  def handle_info({:comment_created, _comment, ticket}, socket) do
    tickets =
      Enum.map(socket.assigns.tickets, fn
        %{uuid: uuid} = t when is_map(ticket) and uuid == ticket.uuid ->
          %{t | comment_count: ticket.comment_count}

        t ->
          t
      end)

    {:noreply, assign(socket, :tickets, tickets)}
  end

  # Anything else sent to the customer's topic has nothing to show here.
  def handle_info(_message, socket), do: {:noreply, socket}
end
