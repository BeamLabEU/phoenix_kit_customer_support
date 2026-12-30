defmodule PhoenixKitCustomerSupport.Web.Settings do
  @moduledoc """
  LiveView for configuring the Tickets module settings.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitCustomerSupport.Gettext

  alias PhoenixKit.Settings
  alias PhoenixKitCustomerSupport
  alias PhoenixKitCustomerSupport.UnconfirmedRequests
  alias PhoenixKitCustomerSupport.Web.ListParams
  alias PhoenixKitWeb.Actor

  @per_page_choices ~w(10 20 50 100)

  @impl true
  def mount(_params, _session, socket) do
    current_user = socket.assigns[:phoenix_kit_current_user]

    socket =
      socket
      |> assign(:page_title, gettext("Customer Support Settings"))
      |> assign(:current_user, current_user)
      |> assign(:redraw, nil)
      |> assign(:link_max_days, link_max_days())
      |> load_settings()

    {:ok, socket}
  end

  # How long a guest's confirmation link lasts, in whole days. The cleanup
  # never deletes a request whose link may still be opened, so a longer link
  # lifetime outlasts a shorter period chosen on the page.
  defp link_max_days do
    div(PhoenixKitCustomerSupport.GuestRequests.link_max_age() + 86_399, 86_400)
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_event("toggle_internal_notes", _params, socket) do
    toggle_boolean_setting(
      socket,
      "customer_support_internal_notes_enabled",
      :internal_notes_enabled,
      &internal_notes_message/1
    )
  end

  @impl true
  def handle_event("toggle_attachments", _params, socket) do
    toggle_boolean_setting(
      socket,
      "customer_support_attachments_enabled",
      :attachments_enabled,
      &attachments_message/1
    )
  end

  @impl true
  def handle_event("toggle_allow_reopen", _params, socket) do
    toggle_boolean_setting(
      socket,
      "customer_support_allow_reopen",
      :allow_reopen,
      &allow_reopen_message/1
    )
  end

  @impl true
  def handle_event("toggle_anonymous_requests", _params, socket) do
    toggle_boolean_setting(
      socket,
      "customer_support_allow_anonymous_requests",
      :allow_anonymous_requests,
      &anonymous_requests_message/1
    )
  end

  @impl true
  def handle_event("toggle_unconfirmed_cleanup", _params, socket) do
    toggle_boolean_setting(
      socket,
      UnconfirmedRequests.cleanup_enabled_key(),
      :unconfirmed_cleanup_enabled,
      &unconfirmed_cleanup_message/1
    )
  end

  @impl true
  def handle_event("update_cleanup_days", %{"cleanup_days" => value}, socket)
      when is_binary(value) do
    with {days, ""} <- Integer.parse(value),
         true <- days in UnconfirmedRequests.day_choices(),
         {:ok, _} <-
           Settings.update_setting(
             UnconfirmedRequests.cleanup_days_key(),
             value,
             history_opts(socket)
           ) do
      {:noreply,
       socket
       |> put_flash(:info, gettext("Cleanup period updated"))
       |> assign(:unconfirmed_cleanup_days, days)}
    else
      _ -> {:noreply, refuse_choice(socket)}
    end
  end

  @impl true
  def handle_event("update_per_page", %{"per_page" => value}, socket)
      when value in @per_page_choices do
    case Settings.update_setting("customer_support_per_page", value, history_opts(socket)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Tickets per page updated"))
         |> assign(:per_page, String.to_integer(value))}

      {:error, _} ->
        {:noreply, refuse_choice(socket)}
    end
  end

  # Anything else (a crafted event) changes nothing: this page stores only
  # the values it offers.
  def handle_event(event, _params, socket)
      when event in ["update_per_page", "update_cleanup_days"] do
    {:noreply, refuse_choice(socket)}
  end

  # After a reconnect the browser sends each form back as it held it, with
  # `shown`, the value the page had put there. Only a different value was chosen
  # by the person (while disconnected) and goes to the usual handler. An equal
  # one was merely on screen and may be older than what is stored by now; with no
  # `shown` (a page opened before this) there is no telling, so nothing is
  # written either.
  #
  # Where nothing is written the lists get new ids, so that they are drawn anew:
  # LiveView leaves a select that has the cursor as the browser holds it, while
  # `shown` beside it moves on, and the next reconnect would take that difference
  # for a choice.
  def handle_event("recover_per_page", %{"per_page" => value, "shown" => shown} = params, socket)
      when value != shown do
    handle_event("update_per_page", params, socket)
  end

  def handle_event(
        "recover_cleanup_days",
        %{"cleanup_days" => value, "shown" => shown} = params,
        socket
      )
      when value != shown do
    handle_event("update_cleanup_days", params, socket)
  end

  def handle_event(event, _params, socket)
      when event in ["recover_per_page", "recover_cleanup_days"] do
    {:noreply, redraw_lists(socket)}
  end

  # The browser still shows the choice that was not saved, and would send it
  # again after a reconnect: draw the lists anew, with what is stored.
  defp refuse_choice(socket) do
    socket
    |> put_flash(:error, gettext("Failed to update setting"))
    |> redraw_lists()
  end

  defp redraw_lists(socket), do: assign(socket, :redraw, System.unique_integer([:positive]))

  defp toggle_boolean_setting(socket, key, assign_key, message) do
    current_value = Map.get(socket.assigns, assign_key)
    new_value = !current_value

    case Settings.update_setting(key, to_string(new_value), history_opts(socket)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, message.(new_value))
         |> assign(assign_key, new_value)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Failed to update setting"))}
    end
  end

  # Who changed the setting, for core's settings history: without it the
  # entry reads as a `system` change by nobody.
  defp history_opts(socket), do: [actor_uuid: Actor.uuid(socket), source: "settings"]

  defp per_page_options(current),
    do: with_current(Enum.map(@per_page_choices, &String.to_integer/1), current)

  defp cleanup_day_options(current),
    do: with_current(UnconfirmedRequests.day_choices(), current)

  # The days in effect, or the stored value itself (a string) when the cleanup
  # cannot run on it.
  defp shown_cleanup_days do
    case UnconfirmedRequests.cleanup_period() do
      {:invalid, value} -> value
      _ -> UnconfirmedRequests.cleanup_days()
    end
  end

  # The offered values, plus the one in use when it is another (set outside
  # this page): a select has to show what is really in effect.
  defp with_current(choices, current), do: [current | choices] |> Enum.uniq() |> Enum.sort()

  # One whole sentence per state, so each translates as a unit.
  defp internal_notes_message(true), do: gettext("Internal notes turned on")
  defp internal_notes_message(false), do: gettext("Internal notes turned off")
  defp attachments_message(true), do: gettext("Attachments turned on")
  defp attachments_message(false), do: gettext("Attachments turned off")
  defp allow_reopen_message(true), do: gettext("Reopening tickets turned on")
  defp allow_reopen_message(false), do: gettext("Reopening tickets turned off")
  defp anonymous_requests_message(true), do: gettext("Requests without an account turned on")
  defp anonymous_requests_message(false), do: gettext("Requests without an account turned off")

  defp unconfirmed_cleanup_message(true),
    do: gettext("Automatic cleanup of unconfirmed requests turned on")

  defp unconfirmed_cleanup_message(false),
    do: gettext("Automatic cleanup of unconfirmed requests turned off")

  defp load_settings(socket) do
    socket
    |> assign(:enabled, PhoenixKitCustomerSupport.enabled?())
    |> assign(:per_page, ListParams.per_page())
    |> assign(
      :internal_notes_enabled,
      Settings.get_boolean_setting("customer_support_internal_notes_enabled", true)
    )
    |> assign(
      :attachments_enabled,
      Settings.get_boolean_setting("customer_support_attachments_enabled", true)
    )
    |> assign(:allow_reopen, Settings.get_boolean_setting("customer_support_allow_reopen", true))
    |> assign(
      :allow_anonymous_requests,
      Settings.get_boolean_setting("customer_support_allow_anonymous_requests", false)
    )
    |> assign(:unconfirmed_cleanup_enabled, UnconfirmedRequests.cleanup_enabled?())
    |> assign(:unconfirmed_cleanup_days, shown_cleanup_days())
    |> assign(:stats, PhoenixKitCustomerSupport.get_stats())
  end
end
