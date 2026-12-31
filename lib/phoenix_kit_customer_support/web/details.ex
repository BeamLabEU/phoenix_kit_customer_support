defmodule PhoenixKitCustomerSupport.Web.Details do
  @moduledoc """
  LiveView for displaying ticket details with comments and status management.

  Provides comprehensive ticket detail view including:
  - Full ticket information
  - Status change buttons
  - Public comment thread
  - Internal notes section (for staff)
  - Attachment gallery
  - Status history timeline
  """

  use PhoenixKitWeb, :live_view

  import PhoenixKitCustomerSupport.Web.CommentAttachments
  import PhoenixKitCustomerSupport.Web.Components.TicketStatusBadge
  import PhoenixKitCustomerSupport.Web.ModuleGettext

  require Logger

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitCustomerSupport
  alias PhoenixKitCustomerSupport.Events

  @impl true
  def mount(%{"id" => ticket_uuid}, _session, socket) do
    if PhoenixKitCustomerSupport.enabled?() do
      current_user = socket.assigns[:phoenix_kit_current_user]

      case PhoenixKitCustomerSupport.get_ticket(ticket_uuid, preload: [:user, :assigned_to]) do
        nil ->
          {:ok,
           socket
           |> put_flash(:error, cs_gettext("Ticket not found"))
           |> push_navigate(to: Routes.path("/admin/customer-support/tickets"))}

        ticket ->
          # Subscribe to events for this specific ticket
          if connected?(socket), do: Events.subscribe_to_ticket(ticket.uuid)

          socket =
            socket
            |> assign(:page_title, cs_gettext("Ticket: %{title}", title: ticket.title))
            |> assign(:ticket, ticket)
            |> assign(:current_user, current_user)
            |> assign(:can_view_internal, true)
            |> assign(
              :internal_notes_enabled,
              Settings.get_boolean_setting("customer_support_internal_notes_enabled", true)
            )
            |> assign(:comment_draft, "")
            |> assign(:note_draft, "")
            |> assign(:show_internal_form, false)
            |> assign(:show_media_selector, false)
            |> assign(
              :attachments_enabled,
              Settings.get_boolean_setting("customer_support_attachments_enabled", true)
            )
            |> load_comments()
            |> load_attachments()
            |> load_status_history()

          {:ok, socket}
      end
    else
      {:ok,
       socket
       |> put_flash(:error, cs_gettext("Customer support is not enabled"))
       |> push_navigate(to: Routes.path("/admin"))}
    end
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, socket}
  end

  # The typed text is kept here: a render caused by anything else (another
  # staff member's change, a status click) would otherwise empty the field.
  @impl true
  def handle_event("draft_changed", %{"comment" => %{"content" => content} = params}, socket)
      when is_binary(content) do
    draft = if params["is_internal"] == "true", do: :note_draft, else: :comment_draft
    {:noreply, assign(socket, draft, content)}
  end

  # A disabled field is not sent: after a reconnect the closed reply form is
  # recovered without its text.
  def handle_event("draft_changed", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_event("add_comment", %{"comment" => params}, socket) do
    ticket = socket.assigns.ticket
    current_user = socket.assigns.current_user
    content = Map.get(params, "content", "") |> String.trim()
    is_internal = Map.get(params, "is_internal", "false") == "true"

    cond do
      content == "" ->
        {:noreply, put_flash(socket, :error, cs_gettext("Comment cannot be empty"))}

      # A public reply could not be emailed to a sender who never confirmed:
      # the form is disabled, and a stale page is refused here too.
      not is_internal and unconfirmed_guest?(ticket) ->
        {:noreply,
         put_flash(
           socket,
           :error,
           cs_gettext(
             "Confirm the request before replying: the sender has not confirmed their email."
           )
         )}

      true ->
        save_comment(socket, ticket, current_user, content, is_internal)
    end
  end

  @impl true
  def handle_event("toggle_internal_form", _params, socket) do
    {:noreply, assign(socket, :show_internal_form, !socket.assigns.show_internal_form)}
  end

  @impl true
  def handle_event("change_status", %{"status" => new_status}, socket) do
    ticket = socket.assigns.ticket
    current_user = socket.assigns.current_user

    result =
      case new_status do
        "in_progress" -> PhoenixKitCustomerSupport.start_progress(ticket, current_user)
        "resolved" -> PhoenixKitCustomerSupport.resolve_ticket(ticket, current_user)
        "closed" -> PhoenixKitCustomerSupport.close_ticket(ticket, current_user)
        "open" -> PhoenixKitCustomerSupport.reopen_ticket(ticket, current_user)
        _ -> {:error, :invalid_status}
      end

    case result do
      {:ok, updated_ticket} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           cs_gettext("Status updated to %{status}", status: status_label(new_status))
         )
         |> assign(
           :ticket,
           PhoenixKitCustomerSupport.get_ticket!(updated_ticket.uuid,
             preload: [:user, :assigned_to]
           )
         )
         |> load_status_history()}

      {:error, :invalid_transition} ->
        # The page was behind: show what the ticket is now.
        {:noreply,
         socket
         |> put_flash(:error, cs_gettext("Invalid status transition"))
         |> reload_ticket()
         |> load_status_history()}

      {:error, :reopen_not_allowed} ->
        {:noreply, put_flash(socket, :error, cs_gettext("Reopening tickets is not allowed"))}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, cs_gettext("Failed to update status"))}
    end
  rescue
    Ecto.StaleEntryError -> {:noreply, ticket_gone(socket)}
  end

  @impl true
  def handle_event("assign_to_me", _params, socket) do
    ticket = socket.assigns.ticket
    current_user = socket.assigns.current_user

    case PhoenixKitCustomerSupport.assign_ticket(ticket, current_user.uuid, current_user) do
      {:ok, updated_ticket} ->
        {:noreply,
         socket
         |> put_flash(:info, cs_gettext("Ticket assigned to you"))
         |> assign(
           :ticket,
           PhoenixKitCustomerSupport.get_ticket!(updated_ticket.uuid,
             preload: [:user, :assigned_to]
           )
         )
         |> load_status_history()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, cs_gettext("Failed to assign ticket"))}
    end
  rescue
    Ecto.StaleEntryError -> {:noreply, ticket_gone(socket)}
  end

  @impl true
  def handle_event("delete_comment", %{"uuid" => comment_uuid}, socket) do
    # Looked up within this ticket: a row another staff member already
    # deleted, or an id from another ticket, is "not found", not a crash.
    case PhoenixKitCustomerSupport.get_ticket_comment(socket.assigns.ticket.uuid, comment_uuid) do
      nil ->
        {:noreply, put_flash(socket, :error, cs_gettext("Comment not found"))}

      comment ->
        case PhoenixKitCustomerSupport.delete_comment(comment) do
          {:ok, _} ->
            {:noreply,
             socket
             |> put_flash(:info, cs_gettext("Comment deleted"))
             |> reload_ticket()
             |> load_comments()}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, cs_gettext("Failed to delete comment"))}
        end
    end
  end

  @impl true
  def handle_event("open_media_selector", _params, socket) do
    {:noreply, assign(socket, :show_media_selector, true)}
  end

  @impl true
  def handle_event("close_media_selector", _params, socket) do
    {:noreply, assign(socket, :show_media_selector, false)}
  end

  @impl true
  def handle_event("remove_attachment", %{"uuid" => attachment_uuid}, socket) do
    case PhoenixKitCustomerSupport.remove_attachment(attachment_uuid,
           ticket_uuid: socket.assigns.ticket.uuid
         ) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, cs_gettext("Attachment removed"))
         |> load_attachments()}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> put_flash(:error, cs_gettext("Attachment not found"))
         |> load_attachments()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, cs_gettext("Failed to remove attachment"))}
    end
  end

  @impl true
  def handle_info({:media_selected, file_uuids}, socket) do
    ticket = socket.assigns.ticket

    # The selector opens with the attached files ticked and returns the whole
    # selection: attach only what is new (read fresh, another staff member
    # may have attached some meanwhile).
    attached =
      ticket.uuid
      |> PhoenixKitCustomerSupport.list_ticket_attachments(preload: [])
      |> MapSet.new(& &1.file_uuid)

    new_file_uuids = file_uuids |> Enum.uniq() |> Enum.reject(&MapSet.member?(attached, &1))

    Enum.each(new_file_uuids, fn file_uuid ->
      PhoenixKitCustomerSupport.add_attachment_to_ticket(ticket.uuid, file_uuid)
    end)

    {:noreply,
     socket
     |> assign(:show_media_selector, false)
     |> put_flash(
       :info,
       cs_ngettext("%{count} file attached", "%{count} files attached", length(new_file_uuids))
     )
     |> load_attachments()}
  end

  # Sent on this ticket's topic when a guest request is confirmed (by its
  # guest's link or by staff from the Unconfirmed view) while it is open here.
  @impl true
  def handle_info({event, ticket}, socket) when event in [:ticket_created, :ticket_updated] do
    # Only update if it's the same ticket
    if ticket.uuid == socket.assigns.ticket.uuid do
      {:noreply, assign(socket, :ticket, ticket)}
    else
      {:noreply, socket}
    end
  end

  # Deleted by another staff member (an unconfirmed guest request).
  @impl true
  def handle_info({:ticket_deleted, ticket}, socket) do
    if ticket.uuid == socket.assigns.ticket.uuid,
      do: {:noreply, ticket_gone(socket)},
      else: {:noreply, socket}
  end

  @impl true
  def handle_info({:ticket_status_changed, ticket, _old_status, _new_status}, socket) do
    if ticket.uuid == socket.assigns.ticket.uuid do
      socket =
        socket
        |> assign(:ticket, ticket)
        |> load_status_history()

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:ticket_assigned, ticket, _old_assignee, _new_assignee}, socket) do
    if ticket.uuid == socket.assigns.ticket.uuid do
      socket =
        socket
        |> assign(:ticket, ticket)
        |> load_status_history()

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:comment_created, _comment, ticket}, socket) do
    if ticket.uuid == socket.assigns.ticket.uuid do
      # The broadcast ticket carries no preloads: take only the count.
      current = %{socket.assigns.ticket | comment_count: ticket.comment_count}
      {:noreply, socket |> assign(:ticket, current) |> load_comments()}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:internal_note_created, _comment, ticket}, socket) do
    # Only update if user can view internal notes
    if ticket.uuid == socket.assigns.ticket.uuid and socket.assigns.can_view_internal do
      {:noreply, load_comments(socket)}
    else
      {:noreply, socket}
    end
  end

  # Any other ticket event has nothing to show here.
  def handle_info(_message, socket), do: {:noreply, socket}

  # Private functions

  defp ticket_gone(socket) do
    socket
    |> put_flash(:error, cs_gettext("This ticket has been deleted."))
    |> push_navigate(to: Routes.path("/admin/customer-support/tickets"))
  end

  # The status as staff read it (the stored key is English and lower-case).
  defp status_label("open"), do: cs_pgettext("ticket status", "Open")
  defp status_label("in_progress"), do: cs_gettext("In Progress")
  defp status_label("resolved"), do: cs_gettext("Resolved")
  defp status_label("closed"), do: cs_gettext("Closed")
  defp status_label(other), do: other

  defp save_comment(socket, ticket, current_user, content, is_internal) do
    result =
      if is_internal do
        PhoenixKitCustomerSupport.create_internal_note(ticket.uuid, current_user.uuid, %{
          content: content
        })
      else
        PhoenixKitCustomerSupport.create_comment(ticket.uuid, current_user.uuid, %{
          content: content
        })
      end

    case result do
      {:ok, _comment} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           if(is_internal,
             do: cs_gettext("Internal note added"),
             else: cs_gettext("Comment added")
           )
         )
         |> assign(if(is_internal, do: :note_draft, else: :comment_draft), "")
         |> reload_ticket()
         |> load_comments()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, cs_gettext("Failed to add comment"))}
    end
  end

  # A guest request whose sender never opened the emailed link: a public
  # reply on it is not mailed (`GuestRequests.notify_reply/2`).
  defp unconfirmed_guest?(ticket) do
    is_nil(ticket.user_uuid) and not is_nil(ticket.guest_email) and
      is_nil(ticket.guest_verified_at)
  end

  defp load_comments(socket) do
    ticket = socket.assigns.ticket

    comments =
      if socket.assigns.can_view_internal do
        PhoenixKitCustomerSupport.list_all_comments(ticket.uuid,
          preload: [:user, attachments: :file]
        )
      else
        PhoenixKitCustomerSupport.list_public_comments(ticket.uuid,
          preload: [:user, attachments: :file]
        )
      end

    public_comments = Enum.filter(comments, &(!&1.is_internal))
    internal_notes = Enum.filter(comments, & &1.is_internal)

    socket
    |> assign(:public_comments, public_comments)
    |> assign(:internal_notes, internal_notes)
  end

  defp load_attachments(socket) do
    ticket = socket.assigns.ticket
    attachments = PhoenixKitCustomerSupport.list_ticket_attachments(ticket.uuid, preload: [:file])
    assign(socket, :attachments, attachments)
  end

  defp load_status_history(socket) do
    ticket = socket.assigns.ticket
    history = PhoenixKitCustomerSupport.get_status_history(ticket.uuid, preload: [:changed_by])
    assign(socket, :status_history, history)
  end

  defp reload_ticket(socket) do
    case PhoenixKitCustomerSupport.get_ticket(socket.assigns.ticket.uuid,
           preload: [:user, :assigned_to]
         ) do
      nil -> ticket_gone(socket)
      ticket -> assign(socket, :ticket, ticket)
    end
  end
end
