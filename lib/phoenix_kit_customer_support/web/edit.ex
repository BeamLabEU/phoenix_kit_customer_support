defmodule PhoenixKitCustomerSupport.Web.Edit do
  @moduledoc """
  LiveView for editing a support ticket's title, description and assignee.

  Status changes are made on the Details page, where they go through the
  ticket workflow (allowed transitions, status history, resolved/closed
  dates, the reopen setting). An assignee change goes through
  `PhoenixKitCustomerSupport.assign_ticket/3` /
  `PhoenixKitCustomerSupport.unassign_ticket/2`, so it is recorded in the
  history too.
  """

  use PhoenixKitWeb, :live_view

  import PhoenixKitCustomerSupport.Web.ModuleGettext

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCustomerSupport
  alias PhoenixKitCustomerSupport.Ticket

  @impl true
  def mount(params, _session, socket) do
    if PhoenixKitCustomerSupport.enabled?() do
      current_user = socket.assigns[:phoenix_kit_current_user]
      socket = load_ticket(socket, params, current_user)
      {:ok, socket}
    else
      {:ok,
       socket
       |> put_flash(:error, "Tickets module is not enabled")
       |> push_navigate(to: Routes.path("/admin"))}
    end
  end

  defp load_ticket(socket, %{"id" => id}, current_user) do
    case PhoenixKitCustomerSupport.get_ticket(id, preload: [:user, :assigned_to]) do
      nil ->
        socket
        |> put_flash(:error, "Ticket not found")
        |> push_navigate(to: Routes.path("/admin/customer-support/tickets"))

      ticket ->
        changeset = Ticket.changeset(ticket, %{})

        socket
        |> assign(:page_title, "Edit Ticket")
        |> assign(:ticket, ticket)
        |> assign(:changeset, changeset)
        |> assign(:form, to_form(changeset))
        |> assign(:current_user, current_user)
        |> assign(:staff_users, staff_options(ticket))
        |> assign(:action, :edit)
    end
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_event("validate", %{"ticket" => params}, socket) do
    changeset =
      socket.assigns.ticket
      |> Ticket.changeset(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  @impl true
  def handle_event("save", %{"ticket" => params}, socket) do
    save_ticket(socket, socket.assigns.action, params)
  end

  defp save_ticket(socket, :edit, params) do
    # Only what the form holds; the changeset also casts the customer, the
    # slug, the status, the status dates and metadata.
    content = Map.take(params, ["title", "description"])
    ticket = socket.assigns.ticket

    with {:ok, updated} <- PhoenixKitCustomerSupport.update_ticket(ticket, content),
         {:ok, updated} <-
           change_assignee(updated, Map.get(params, "assigned_to_uuid"), socket.assigns.current_user) do
      {:noreply,
       socket
       |> put_flash(:info, "Ticket updated successfully")
       |> push_navigate(to: Routes.path("/admin/customer-support/tickets/#{updated.uuid}"))}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Something went wrong. Please try again.")}
    end
  rescue
    e ->
      require Logger
      Logger.error("Ticket save failed: #{Exception.message(e)}")
      {:noreply, put_flash(socket, :error, "Something went wrong. Please try again.")}
  end

  # A field the form did not send leaves the assignee alone.
  defp change_assignee(ticket, nil, _actor), do: {:ok, ticket}

  defp change_assignee(%Ticket{assigned_to_uuid: nil} = ticket, "", _actor), do: {:ok, ticket}

  defp change_assignee(ticket, "", actor),
    do: PhoenixKitCustomerSupport.unassign_ticket(ticket, actor)

  defp change_assignee(%Ticket{assigned_to_uuid: uuid} = ticket, uuid, _actor), do: {:ok, ticket}

  defp change_assignee(ticket, uuid, actor) when is_binary(uuid),
    do: PhoenixKitCustomerSupport.assign_ticket(ticket, uuid, actor)

  defp change_assignee(ticket, _other, _actor), do: {:ok, ticket}

  # The current assignee is always an option: someone the staff query misses
  # (a custom role, an account beyond its page) would otherwise be dropped
  # from the select, and saving the form would unassign the ticket.
  defp staff_options(%Ticket{assigned_to: %{uuid: uuid} = assignee}) do
    staff = list_support_staff()
    if Enum.any?(staff, &(&1.uuid == uuid)), do: staff, else: [assignee | staff]
  end

  defp staff_options(_ticket), do: list_support_staff()

  defp list_support_staff do
    # Get users who can handle tickets (for assignment)
    %{users: users} = Auth.list_users_paginated(page: 1, page_size: 1000)

    Enum.filter(users, fn user ->
      Roles.user_has_role_owner?(user) or
        Roles.user_has_role_admin?(user) or
        Roles.user_has_role?(user, "SupportAgent")
    end)
  rescue
    _ -> []
  end
end
