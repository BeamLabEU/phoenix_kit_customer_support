defmodule PhoenixKitCustomerSupport.Web.New do
  @moduledoc """
  LiveView for creating new support tickets from admin panel.

  Staff create a ticket with a title, a description and optional file
  attachments. The ticket is filed under the staff member's own account
  (there is no customer picker).
  """
  use PhoenixKitWeb, :live_view

  import PhoenixKitCustomerSupport.Web.ModuleGettext

  require Logger

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCustomerSupport
  alias PhoenixKitCustomerSupport.Ticket
  alias PhoenixKitCustomerSupport.Uploads

  # What the form holds. Everything else `Ticket.changeset/2` casts
  # (assignee, slug, status dates, metadata) is not the submitter's to set.
  @form_fields ["title", "description"]
  @max_files 5

  @impl true
  def mount(_params, _session, socket) do
    if PhoenixKitCustomerSupport.enabled?() do
      current_user = socket.assigns[:phoenix_kit_current_user]

      ticket = %Ticket{}
      changeset = Ticket.changeset(ticket, %{})

      attachments_enabled =
        Settings.get_boolean_setting("customer_support_attachments_enabled", true)

      socket =
        socket
        |> assign(:page_title, cs_gettext("New Ticket"))
        |> assign(:current_user, current_user)
        |> assign(:ticket, ticket)
        |> assign(:form, to_form(changeset))
        |> assign(:pending_file_uuids, [])
        |> assign(:pending_files, [])
        |> assign(:attachments_enabled, attachments_enabled)
        |> assign(:upload_errors, [])
        |> maybe_allow_upload(attachments_enabled)

      {:ok, socket}
    else
      {:ok,
       socket
       |> put_flash(:error, cs_gettext("Tickets module is not enabled"))
       |> push_navigate(to: Routes.path("/admin"))}
    end
  end

  defp maybe_allow_upload(socket, true) do
    allow_upload(socket, :attachments,
      accept: ~w(.jpg .jpeg .png .gif .webp .pdf .doc .docx .txt),
      max_entries: @max_files,
      max_file_size: 10_000_000,
      auto_upload: true,
      progress: &handle_upload_progress/3
    )
  end

  defp maybe_allow_upload(socket, false), do: socket

  defp handle_upload_progress(:attachments, entry, socket) do
    cond do
      not entry.done? ->
        {:noreply, socket}

      # `max_entries` counts only the entries still in the upload, and a
      # consumed one leaves it: the files already stored count here.
      length(socket.assigns.pending_file_uuids) >= @max_files ->
        {:noreply,
         socket
         |> cancel_upload(:attachments, entry.ref)
         |> assign(:upload_errors, Enum.uniq(socket.assigns.upload_errors ++ [too_many_files()]))}

      true ->
        {:noreply, consume_done_entry(socket, entry)}
    end
  end

  defp too_many_files, do: gettext("Too many files")

  defp consume_done_entry(socket, entry) do
    case Uploads.consume_entry(socket, entry, socket.assigns.current_user, "Ticket") do
      {:ok, file} ->
        socket
        |> assign(:pending_file_uuids, socket.assigns.pending_file_uuids ++ [file.uuid])
        |> assign(:pending_files, socket.assigns.pending_files ++ [file])

      {:error, name} ->
        assign(
          socket,
          :upload_errors,
          socket.assigns.upload_errors ++
            [cs_gettext("Failed to store \"%{name}\". Please try again.", name: name)]
        )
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
      |> Ticket.changeset(Map.take(params, @form_fields))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  @impl true
  def handle_event("validate", _params, socket) do
    # Handle file upload validation (when only files change)
    {:noreply, socket}
  end

  @impl true
  def handle_event("save", %{"ticket" => params}, socket) do
    current_user = socket.assigns.current_user

    # Files are already consumed via the progress callback; just clear any
    # errored entries so they don't linger in the upload UI on next render.
    socket = maybe_cancel_errored(socket)
    pending_file_uuids = Enum.take(socket.assigns.pending_file_uuids, @max_files)

    # Staff file the ticket under their own account: the form has no
    # customer field, and a crafted `user_uuid` is not taken.
    user_uuid = current_user.uuid

    params = Map.take(params, @form_fields)

    try do
      case PhoenixKitCustomerSupport.create_ticket(user_uuid, params) do
        {:ok, ticket} ->
          # Attach pending files to the newly created ticket
          Enum.each(pending_file_uuids, fn file_uuid ->
            PhoenixKitCustomerSupport.add_attachment_to_ticket(ticket.uuid, file_uuid)
          end)

          {:noreply,
           socket
           |> put_flash(:info, cs_gettext("Ticket created successfully"))
           |> push_navigate(to: Routes.path("/admin/customer-support/tickets/#{ticket.uuid}"))}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, assign(socket, :form, to_form(changeset))}
      end
    rescue
      e ->
        Logger.error("Ticket save failed: #{Exception.message(e)}")

        {:noreply,
         put_flash(socket, :error, cs_gettext("Something went wrong. Please try again."))}
    end
  end

  @impl true
  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :attachments, ref)}
  end

  @impl true
  def handle_event("remove_pending_file", %{"uuid" => file_uuid}, socket) do
    pending_file_uuids = Enum.reject(socket.assigns.pending_file_uuids, &(&1 == file_uuid))
    pending_files = Enum.reject(socket.assigns.pending_files, &(&1.uuid == file_uuid))

    {:noreply,
     socket
     |> assign(:pending_file_uuids, pending_file_uuids)
     |> assign(:pending_files, pending_files)}
  end

  defp maybe_cancel_errored(socket) do
    if socket.assigns.attachments_enabled and Map.has_key?(socket.assigns, :uploads) do
      Uploads.cancel_errored_entries(socket, :attachments)
    else
      socket
    end
  end
end
