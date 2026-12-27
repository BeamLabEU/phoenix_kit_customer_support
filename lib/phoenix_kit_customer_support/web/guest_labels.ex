defmodule PhoenixKitCustomerSupport.Web.GuestLabels do
  @moduledoc false
  # Guest-request labels for the admin ticket pages, translated through
  # this module's backend (those templates otherwise use core's).
  use Gettext, backend: PhoenixKitCustomerSupport.Gettext

  def guest, do: gettext("Guest")
  def guest_no_account, do: gettext("Guest (no account)")
  def email_confirmed, do: gettext("email confirmed")
  def email_not_confirmed, do: gettext("email not confirmed")

  @doc false
  # How a guest request came to be confirmed: the guest opened the emailed
  # link, or staff confirmed it by hand (nobody proved the address). A row
  # confirmed before this was recorded gets the neutral word.
  def confirmation(%{guest_verified_at: nil}), do: email_not_confirmed()

  def confirmation(%{metadata: %{"guest_confirmed_by" => "link"}}), do: email_confirmed()

  def confirmation(%{metadata: %{"guest_confirmed_by" => "staff"}}),
    do: gettext("confirmed by staff")

  def confirmation(_ticket), do: gettext("confirmed")
end
