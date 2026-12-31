defmodule PhoenixKitCustomerSupport.Web.Components.TicketStatusBadge do
  @moduledoc """
  A ticket's status as core's `<.status_badge>`, in this module's words and
  colours: open (info), in progress (warning), resolved (success), closed
  (ghost).
  """
  use Phoenix.Component

  import PhoenixKitCustomerSupport.Web.ModuleGettext
  import PhoenixKitWeb.Components.Core.Badge, only: [status_badge: 1]

  attr :status, :string, required: true
  attr :size, :atom, default: :md, values: [:xs, :sm, :md, :lg]
  attr :wrap, :boolean, default: true
  attr :class, :string, default: ""

  @doc "The badge for a ticket's status."
  def ticket_status_badge(assigns) do
    ~H"""
    <.status_badge
      status={@status}
      label={status_label(@status)}
      color={color(@status)}
      size={@size}
      wrap={@wrap}
      class={@class}
    />
    """
  end

  @doc "A ticket status in the reader's language."
  @spec status_label(String.t()) :: String.t()
  def status_label("open"), do: cs_pgettext("ticket status", "Open")
  def status_label("in_progress"), do: cs_gettext("In Progress")
  def status_label("resolved"), do: cs_gettext("Resolved")
  def status_label("closed"), do: cs_gettext("Closed")
  def status_label(other), do: other

  defp color("open"), do: "badge-info"
  defp color("in_progress"), do: "badge-warning"
  defp color("resolved"), do: "badge-success"
  defp color(_), do: "badge-ghost"
end
