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

  def ticket_status_badge(assigns) do
    ~H"""
    <.status_badge
      status={@status}
      label={label(@status)}
      color={color(@status)}
      size={@size}
      wrap={@wrap}
      class={@class}
    />
    """
  end

  defp label("open"), do: cs_pgettext("ticket status", "Open")
  defp label("in_progress"), do: cs_gettext("In Progress")
  defp label("resolved"), do: cs_gettext("Resolved")
  defp label("closed"), do: cs_gettext("Closed")
  defp label(other), do: other

  defp color("open"), do: "badge-info"
  defp color("in_progress"), do: "badge-warning"
  defp color("resolved"), do: "badge-success"
  defp color(_), do: "badge-ghost"
end
