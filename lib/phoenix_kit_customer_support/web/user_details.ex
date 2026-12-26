defmodule PhoenixKitCustomerSupport.Web.UserDetails do
  @moduledoc """
  LiveView for displaying ticket details to the ticket owner.

  Users can view their own tickets, see public comments (not internal notes),
  and add new comments with optional attachments.

  Security:
  - Users can only view their own tickets (user_uuid check)
  - Internal notes (is_internal: true) are hidden from users
  - Users cannot change ticket status
  - A closed ticket takes no more comments (as on the guest page)
  """
  use PhoenixKitWeb, :live_view

  import PhoenixKitCustomerSupport.Web.CommentAttachments
  import PhoenixKitCustomerSupport.Web.ModuleGettext

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCustomerSupport
  alias PhoenixKitCustomerSupport.Ticket
  alias PhoenixKitCustomerSupport.Uploads

  @max_comment_files 3

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if PhoenixKitCustomerSupport.enabled?() do
      current_user = socket.assigns[:phoenix_kit_current_user]

      case PhoenixKitCustomerSupport.get_ticket(id, preload: [:user, :assigned_to]) do
        nil ->
          {:ok,
           socket
           |> put_flash(:error, gettext("Ticket not found"))
           |> push_navigate(to: Routes.path("/dashboard/customer-support/tickets"))}

        ticket ->
          # Security: Verify user owns this ticket
          if ticket.user_uuid != current_user.uuid do
            {:ok,
             socket
             |> put_flash(:error, gettext("Access denied"))
             |> push_navigate(to: Routes.path("/dashboard/customer-support/tickets"))}
          else
            attachments_enabled =
              Settings.get_boolean_setting("customer_support_attachments_enabled", true)

            socket =
              socket
              |> assign(:page_title, ticket.title)
              |> assign(:ticket, ticket)
              |> assign(:current_user, current_user)
              |> assign(:comment_content, "")
              |> assign(:attachments_enabled, attachments_enabled)
              |> assign(:pending_comment_file_uuids, [])
              |> assign(:pending_comment_files, [])
              |> assign(:upload_errors, [])
              |> load_public_comments()
              |> load_attachments()
              |> maybe_allow_comment_upload(attachments_enabled)

            {:ok, socket}
          end
      end
    else
      {:ok,
       socket
       |> put_flash(:error, gettext("Tickets module is not enabled"))
       |> push_navigate(to: Routes.path("/dashboard"))}
    end
  end

  defp maybe_allow_comment_upload(socket, true) do
    allow_upload(socket, :comment_attachments,
      accept: ~w(.jpg .jpeg .png .gif .webp .pdf .doc .docx .txt),
      max_entries: @max_comment_files,
      max_file_size: 10_000_000,
      auto_upload: true,
      progress: &handle_comment_upload_progress/3
    )
  end

  defp maybe_allow_comment_upload(socket, false), do: socket

  defp handle_comment_upload_progress(:comment_attachments, entry, socket) do
    cond do
      not entry.done? ->
        {:noreply, socket}

      # `max_entries` counts only the entries still in the upload, and a
      # consumed one leaves it: the files already stored count here.
      length(socket.assigns.pending_comment_file_uuids) >= @max_comment_files ->
        {:noreply,
         socket
         |> cancel_upload(:comment_attachments, entry.ref)
         |> assign(
           :upload_errors,
           Enum.uniq(socket.assigns.upload_errors ++ [gettext("Too many files")])
         )}

      true ->
        {:noreply, consume_done_comment_entry(socket, entry)}
    end
  end

  defp consume_done_comment_entry(socket, entry) do
    case Uploads.consume_entry(socket, entry, socket.assigns.current_user, "Comment") do
      {:ok, file} ->
        socket
        |> assign(
          :pending_comment_file_uuids,
          socket.assigns.pending_comment_file_uuids ++ [file.uuid]
        )
        |> assign(:pending_comment_files, socket.assigns.pending_comment_files ++ [file])

      {:error, name} ->
        assign(
          socket,
          :upload_errors,
          socket.assigns.upload_errors ++
            [gettext("Failed to store \"%{name}\". Please try again.", name: name)]
        )
    end
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_event("add_comment", %{"comment" => params}, socket) do
    ticket = socket.assigns.ticket
    current_user = socket.assigns.current_user
    content = Map.get(params, "content", "") |> String.trim()

    # Read fresh: the page is not told when staff close the ticket.
    fresh = PhoenixKitCustomerSupport.get_ticket(ticket.uuid)

    cond do
      is_nil(fresh) or fresh.user_uuid != current_user.uuid ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Ticket not found"))
         |> push_navigate(to: Routes.path("/dashboard/customer-support/tickets"))}

      not Ticket.can_comment?(fresh) ->
        {:noreply,
         socket
         |> put_flash(:error, closed_message())
         |> reload_ticket()}

      content == "" ->
        {:noreply, put_flash(socket, :error, gettext("Comment cannot be empty"))}

      true ->
        create_comment(socket, ticket, current_user, content)
    end
  end

  @impl true
  def handle_event("validate", _params, socket) do
    # Handle file upload validation
    {:noreply, socket}
  end

  @impl true
  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :comment_attachments, ref)}
  end

  @impl true
  def handle_event("remove_pending_comment_file", %{"uuid" => file_uuid}, socket) do
    pending_file_uuids =
      Enum.reject(socket.assigns.pending_comment_file_uuids, &(&1 == file_uuid))

    pending_files = Enum.reject(socket.assigns.pending_comment_files, &(&1.uuid == file_uuid))

    {:noreply,
     socket
     |> assign(:pending_comment_file_uuids, pending_file_uuids)
     |> assign(:pending_comment_files, pending_files)}
  end

  # Private functions

  defp load_public_comments(socket) do
    ticket = socket.assigns.ticket
    # Only load public comments - exclude internal notes
    comments =
      PhoenixKitCustomerSupport.list_public_comments(ticket.uuid,
        preload: [:user, attachments: :file]
      )

    assign(socket, :comments, comments)
  end

  defp load_attachments(socket) do
    ticket = socket.assigns.ticket
    attachments = PhoenixKitCustomerSupport.list_ticket_attachments(ticket.uuid, preload: [:file])
    assign(socket, :attachments, attachments)
  end

  defp create_comment(socket, ticket, current_user, content) do
    # Files are already consumed via the progress callback; clear errored
    # entries so they don't linger in the upload UI on next render.
    socket = maybe_cancel_errored(socket)

    pending_file_uuids =
      Enum.take(socket.assigns.pending_comment_file_uuids, @max_comment_files)

    # Users can only add public comments (is_internal is always false)
    case PhoenixKitCustomerSupport.create_comment(ticket.uuid, current_user.uuid, %{
           content: content
         }) do
      {:ok, comment} ->
        # Attach any pending files to the comment
        Enum.each(pending_file_uuids, fn file_uuid ->
          PhoenixKitCustomerSupport.add_attachment_to_comment(comment.uuid, file_uuid)
        end)

        {:noreply,
         socket
         |> put_flash(:info, gettext("Comment added"))
         |> assign(:comment_content, "")
         |> assign(:pending_comment_file_uuids, [])
         |> assign(:pending_comment_files, [])
         |> reload_ticket()
         |> load_public_comments()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to add comment"))}
    end
  end

  defp closed_message, do: cs_gettext("This ticket is closed and no longer takes replies.")

  defp reload_ticket(socket) do
    ticket =
      PhoenixKitCustomerSupport.get_ticket!(socket.assigns.ticket.uuid,
        preload: [:user, :assigned_to]
      )

    assign(socket, :ticket, ticket)
  end

  defp maybe_cancel_errored(socket) do
    if socket.assigns.attachments_enabled and Map.has_key?(socket.assigns, :uploads) do
      Uploads.cancel_errored_entries(socket, :comment_attachments)
    else
      socket
    end
  end
end
