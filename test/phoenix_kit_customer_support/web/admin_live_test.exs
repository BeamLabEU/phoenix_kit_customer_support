defmodule PhoenixKitCustomerSupport.Web.AdminLiveTest do
  use PhoenixKitCustomerSupport.LiveCase, async: false

  import Ecto.Query

  alias PhoenixKit.Settings
  alias PhoenixKitCustomerSupport.GuestRequests
  alias PhoenixKitCustomerSupport.Ticket
  alias PhoenixKitCustomerSupport.UnconfirmedRequests

  setup %{conn: conn} do
    {:ok, _} = Settings.update_boolean_setting("customer_support_enabled", true)
    {:ok, _} = Settings.update_boolean_setting(GuestRequests.setting_key(), true)

    n = System.unique_integer([:positive])

    staff =
      Repo.insert!(%PhoenixKit.Users.Auth.User{
        email: "staff#{n}@example.com",
        username: "staff_#{n}",
        hashed_password: "$2b$12$notarealhashjustenoughtosatisfythecolumn",
        is_active: true
      })

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"test_user_uuid" => staff.uuid}), staff: staff}
  end

  defp guest_request do
    n = System.unique_integer([:positive])

    {:ok, ticket} =
      GuestRequests.submit(%{
        "guest_name" => "Guest #{n}",
        "guest_email" => "g#{n}@example.com",
        "title" => "Unconfirmed #{n}",
        "description" => "Details"
      })

    ticket
  end

  describe "unconfirmed view" do
    test "is kept apart from the normal list and shows a count", %{conn: conn} do
      ticket = guest_request()

      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets")
      assert has_element?(view, "#unconfirmed-count", "1")
      refute render(view) =~ ticket.title

      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")
      assert has_element?(view, "#unconfirmed-notice")
      assert render(view) =~ ticket.title
      assert has_element?(view, "#confirm-unconfirmed-#{ticket.uuid}")
      assert has_element?(view, "#delete-unconfirmed-#{ticket.uuid}[data-confirm]")
    end

    test "confirming moves it into the normal list and logs the staff member",
         %{conn: conn, staff: staff} do
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")

      view |> element("#confirm-unconfirmed-#{ticket.uuid}") |> render_click()

      assert %DateTime{} = Repo.get!(Ticket, ticket.uuid).guest_verified_at
      refute has_element?(view, "#confirm-unconfirmed-#{ticket.uuid}")
      assert has_element?(view, "#unconfirmed-count", "0")

      assert Repo.exists?(
               from(e in PhoenixKit.Activity.Entry,
                 where:
                   e.action == "customer_support.guest_request_confirmed" and
                     e.actor_uuid == ^staff.uuid and e.resource_uuid == ^ticket.uuid
               )
             )

      {:ok, _view, html} = live(conn, "/admin/customer-support/tickets")
      assert html =~ ticket.title
    end

    test "deleting the only row of the last page falls back to the page before",
         %{conn: conn} do
      {:ok, _} = Settings.update_setting("customer_support_per_page", "10")
      [last | rest] = for _ <- 1..11, do: guest_request()

      # Newest first: the oldest one is alone on page 2.
      yesterday =
        DateTime.utc_now() |> DateTime.add(-86_400, :second) |> DateTime.truncate(:second)

      Repo.update_all(from(t in Ticket, where: t.uuid == ^last.uuid),
        set: [inserted_at: yesterday]
      )

      {:ok, view, _html} =
        live(conn, "/admin/customer-support/tickets?view=unconfirmed&page=2")

      view |> element("#delete-unconfirmed-#{last.uuid}") |> render_click()

      assert has_element?(view, "#unconfirmed-count", "10")
      assert render(view) =~ hd(rest).title

      {:ok, _} = Settings.update_setting("customer_support_per_page", "20")
    end

    test "an open details page follows a confirmation made elsewhere", %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting("customer_support_attachments_enabled", false)
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")
      assert has_element?(view, "#ticket-guest", "email not confirmed")

      {:ok, _} = UnconfirmedRequests.confirm(ticket)

      assert has_element?(view, "#ticket-guest", "email confirmed")
      refute has_element?(view, "#ticket-guest", "email not confirmed")
      {:ok, _} = Settings.update_boolean_setting("customer_support_attachments_enabled", true)
    end

    test "deleting removes the request", %{conn: conn} do
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")

      view |> element("#delete-unconfirmed-#{ticket.uuid}") |> render_click()

      refute Repo.get(Ticket, ticket.uuid)
      refute has_element?(view, "#delete-unconfirmed-#{ticket.uuid}")
    end
  end

  describe "settings" do
    test "a per-page value the page does not offer is not stored", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
      render_hook(view, "update_per_page", %{"per_page" => "abc"})
      assert Settings.get_setting("customer_support_per_page", "20") == "20"
      assert has_element?(view, "#flash-error")
    end

    test "the anonymous-requests toggle flashes a whole translated sentence", %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting(GuestRequests.setting_key(), false)
      {:ok, view, html} = live(conn, "/admin/settings/customer-support")
      assert html =~ "Allow requests without an account"

      view |> element("#toggle-anonymous-requests") |> render_click()
      assert has_element?(view, "#flash-info", "Requests without an account turned on")

      view |> element("#toggle-anonymous-requests") |> render_click()
      assert has_element?(view, "#flash-info", "Requests without an account turned off")
    end

    test "the cleanup is off by default; turning it on offers the period", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
      refute has_element?(view, "#toggle-unconfirmed-cleanup[checked]")
      refute has_element?(view, "#unconfirmed-cleanup-days-form")

      view |> element("#toggle-unconfirmed-cleanup") |> render_click()
      assert UnconfirmedRequests.cleanup_enabled?()
      assert has_element?(view, "#unconfirmed-cleanup-days-form")

      view
      |> element("#unconfirmed-cleanup-days-form")
      |> render_change(%{"cleanup_days" => "180"})

      assert UnconfirmedRequests.cleanup_days() == 180

      # Refused: not one of the offered periods.
      view
      |> element("#unconfirmed-cleanup-days-form")
      |> render_change(%{"cleanup_days" => "5"})

      assert UnconfirmedRequests.cleanup_days() == 180

      # A crafted non-string value is refused without crashing the page.
      render_hook(view, "update_cleanup_days", %{"cleanup_days" => 5})
      assert UnconfirmedRequests.cleanup_days() == 180

      # The cached settings outlive the sandbox: leave them at their defaults.
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), false)
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "90")
    end
  end
end
