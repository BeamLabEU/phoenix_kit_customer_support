defmodule PhoenixKitCustomerSupport.Web.SettingsLayoutTest do
  use PhoenixKitCustomerSupport.LiveCase, async: false

  # daisyUI's `.label` is `white-space: nowrap`: an explanation inside one stays
  # on a single line, runs out of its card and widens the whole page.

  test "the explanations beside the settings switches can wrap", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/admin/settings/customer-support")

    for event <- ~w(toggle_internal_notes toggle_attachments toggle_allow_reopen
                    toggle_anonymous_requests toggle_unconfirmed_cleanup) do
      # The label wraps, and the text beside the switch may shrink in its row.
      assert has_element?(
               view,
               "label.label.whitespace-normal input[phx-click='#{event}'] + div.min-w-0"
             ),
             event
    end
  end

  test "the caption of the cleanup period can wrap", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
    view |> element("#toggle-unconfirmed-cleanup") |> render_click()

    assert has_element?(view, "label.whitespace-normal[for='unconfirmed-cleanup-days']")
  end
end
