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
       |> put_flash(:error, cs_gettext("Customer support is not enabled"))
       |> push_navigate(to: Routes.path("/admin"))}
    end
  end

  defp load_ticket(socket, %{"id" => id}, current_user) do
    case PhoenixKitCustomerSupport.get_ticket(id, preload: [:user, :assigned_to]) do
      nil ->
        socket
        |> put_flash(:error, cs_gettext("Ticket not found"))
        |> push_navigate(to: Routes.path("/admin/customer-support/tickets"))

      ticket ->
        changeset = Ticket.changeset(ticket, %{})

        socket
        |> assign(:page_title, cs_gettext("Edit Ticket"))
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
    # Only the title, the description and the assignee are taken (the
    # changeset also casts the customer, the slug, the status, the status
    # dates and metadata); all in one transaction.
    case PhoenixKitCustomerSupport.edit_ticket(
           socket.assigns.ticket,
           params,
           Map.get(params, "assigned_to_uuid"),
           socket.assigns.current_user
         ) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> put_flash(:info, cs_gettext("Ticket updated successfully"))
         |> push_navigate(to: Routes.path("/admin/customer-support/tickets/#{updated.uuid}"))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(keep_submitted(changeset, params)))}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, cs_gettext("Something went wrong. Please try again."))}
    end
  rescue
    e ->
      require Logger
      Logger.error("Ticket save failed: #{Exception.message(e)}")
      {:noreply, put_flash(socket, :error, cs_gettext("Something went wrong. Please try again."))}
  end

  # The refused changeset holds only the part of the form it was built from;
  # the fields show the rest as submitted, not as stored.
  defp keep_submitted(changeset, params) do
    submitted = Map.take(params, ["title", "description", "assigned_to_uuid"])
    %{changeset | params: Map.merge(changeset.params || %{}, submitted)}
  end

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
