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

  defp account_ticket(user) do
    {:ok, ticket} =
      PhoenixKitCustomerSupport.create_ticket(user.uuid, %{
        "title" => "Account ticket #{System.unique_integer([:positive])}",
        "description" => "From an account"
      })

    ticket
  end

  # The badge's exact number (`has_element?/3`'s text filter is a substring
  # match: "1" would also accept 10 or 21).
  defp unconfirmed_count(view) do
    [_, count] =
      Regex.run(~r/>\s*(\d+)\s*</, view |> element("#unconfirmed-count") |> render())

    String.to_integer(count)
  end

  defp occurrences(html, text), do: length(String.split(html, text)) - 1

  describe "unconfirmed view" do
    test "is kept apart from the normal list and shows a count", %{conn: conn, staff: staff} do
      ticket = guest_request()
      # Neither of these counts as unconfirmed.
      {:ok, _confirmed} = GuestRequests.verify(guest_request())
      _account = account_ticket(staff)

      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets")
      assert unconfirmed_count(view) == 1
      refute render(view) =~ ticket.title

      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")
      assert has_element?(view, "#unconfirmed-notice")
      assert render(view) =~ ticket.title
      # Confirming by hand trusts an address nobody proved: the button asks.
      assert has_element?(view, "#confirm-unconfirmed-#{ticket.uuid}[data-confirm]")
      assert has_element?(view, "#delete-unconfirmed-#{ticket.uuid}[data-confirm]")
    end

    test "confirming moves it into the normal list and logs the staff member",
         %{conn: conn, staff: staff} do
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")

      view |> element("#confirm-unconfirmed-#{ticket.uuid}") |> render_click()

      assert %DateTime{} = Repo.get!(Ticket, ticket.uuid).guest_verified_at
      refute has_element?(view, "#confirm-unconfirmed-#{ticket.uuid}")
      assert unconfirmed_count(view) == 0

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

      assert unconfirmed_count(view) == 10
      assert render(view) =~ hd(rest).title

      {:ok, _} = Settings.update_setting("customer_support_per_page", "20")
    end

    test "an open details page follows a confirmation made elsewhere", %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting("customer_support_attachments_enabled", false)
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")
      assert has_element?(view, "#ticket-guest", "email not confirmed")
      # A public reply on it is not mailed, and the page says so.
      assert has_element?(view, "#unconfirmed-reply-notice")

      {:ok, _} = UnconfirmedRequests.confirm(ticket)

      # Staff confirmed it, the guest did not prove the address.
      assert has_element?(view, "#ticket-guest", "confirmed by staff")
      refute has_element?(view, "#ticket-guest", "email confirmed")
      refute has_element?(view, "#ticket-guest", "email not confirmed")
      refute has_element?(view, "#unconfirmed-reply-notice")
      {:ok, _} = Settings.update_boolean_setting("customer_support_attachments_enabled", true)
    end

    test "a guest who opens the link after staff confirmed by hand is recorded",
         %{conn: conn} do
      {:ok, ticket} = UnconfirmedRequests.confirm(guest_request())
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")
      assert has_element?(view, "#ticket-guest", "confirmed by staff")

      {:ok, verified} = GuestRequests.verify(ticket)
      assert verified.guest_verified_at == ticket.guest_verified_at
      assert has_element?(view, "#ticket-guest", "email confirmed")
    end

    test "a request whose guest opened the link reads email confirmed; an older one neutral",
         %{conn: conn} do
      {:ok, by_link} = GuestRequests.verify(guest_request())
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{by_link.uuid}")
      assert has_element?(view, "#ticket-guest", "email confirmed")

      # Confirmed before the way was recorded.
      {:ok, old} = GuestRequests.verify(guest_request())
      Repo.update_all(from(t in Ticket, where: t.uuid == ^old.uuid), set: [metadata: %{}])
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{old.uuid}")
      assert has_element?(view, "#ticket-guest", "confirmed")
      refute has_element?(view, "#ticket-guest", "email confirmed")
      refute has_element?(view, "#ticket-guest", "by staff")
    end

    test "deleting removes the request", %{conn: conn} do
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")

      view |> element("#delete-unconfirmed-#{ticket.uuid}") |> render_click()

      refute Repo.get(Ticket, ticket.uuid)
      refute has_element?(view, "#delete-unconfirmed-#{ticket.uuid}")
    end

    test "another staff member's list and badge follow a delete made elsewhere",
         %{conn: conn} do
      ticket = guest_request()
      {:ok, unconfirmed, _} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")
      {:ok, normal, _} = live(conn, "/admin/customer-support/tickets")
      assert has_element?(unconfirmed, "#delete-unconfirmed-#{ticket.uuid}")
      before = unconfirmed_count(normal)

      {:ok, _} = UnconfirmedRequests.delete(ticket)

      refute has_element?(unconfirmed, "#delete-unconfirmed-#{ticket.uuid}")
      assert unconfirmed_count(normal) == before - 1
    end

    test "a request filed meanwhile shows up in an open unconfirmed view and badge",
         %{conn: conn} do
      {:ok, unconfirmed, _} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")
      {:ok, normal, _} = live(conn, "/admin/customer-support/tickets")
      before = unconfirmed_count(normal)

      ticket = guest_request()

      assert has_element?(unconfirmed, "#delete-unconfirmed-#{ticket.uuid}")
      assert unconfirmed_count(normal) == before + 1
    end

    test "an open details page leaves for the list when the request is deleted elsewhere",
         %{conn: conn} do
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")

      {:ok, _} = UnconfirmedRequests.delete(ticket)

      {path, flash} = assert_redirect(view)
      assert path =~ ~r{/admin/customer-support/tickets$}
      assert flash["error"]
    end

    test "an open details page leaves for the list when the cleanup deletes the request",
         %{conn: conn} do
      ticket = guest_request()

      old =
        DateTime.utc_now() |> DateTime.add(-400 * 86_400, :second) |> DateTime.truncate(:second)

      Repo.update_all(from(t in Ticket, where: t.uuid == ^ticket.uuid), set: [inserted_at: old])
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")

      assert {:ok, 1} = UnconfirmedRequests.purge_older_than(90)

      {path, flash} = assert_redirect(view)
      assert path =~ ~r{/admin/customer-support/tickets$}
      assert flash["error"]
    end

    test "a status click on a request deleted unseen leaves for the list instead of crashing",
         %{conn: conn} do
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")

      # Deleted without a broadcast reaching this page.
      Repo.delete!(Repo.get!(Ticket, ticket.uuid))

      render_click(view, "change_status", %{"status" => "in_progress"})
      {path, flash} = assert_redirect(view)
      assert path =~ ~r{/admin/customer-support/tickets$}
      assert flash["error"]
    end

    test "a crafted event cannot delete or confirm anything else", %{conn: conn, staff: staff} do
      account = account_ticket(staff)
      {:ok, confirmed} = GuestRequests.verify(guest_request())
      verified_at = confirmed.guest_verified_at
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")

      for uuid <- [account.uuid, confirmed.uuid, "not-a-uuid"],
          event <- ["delete_unconfirmed", "confirm_unconfirmed"] do
        render_hook(view, event, %{"uuid" => uuid})
        assert has_element?(view, "#flash-error", "This request is no longer unconfirmed.")
      end

      assert %Ticket{guest_verified_at: nil} = Repo.get!(Ticket, account.uuid)
      assert %Ticket{guest_verified_at: ^verified_at} = Repo.get!(Ticket, confirmed.uuid)
    end

    test "searching and clearing the search stay in the view", %{conn: conn} do
      wanted = guest_request()
      other = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")

      view
      |> form("#ticket-filters", %{"search" => %{"query" => wanted.guest_email}})
      |> render_change()

      assert assert_patch(view) =~ "view=unconfirmed"
      assert has_element?(view, "#confirm-unconfirmed-#{wanted.uuid}")
      refute has_element?(view, "#confirm-unconfirmed-#{other.uuid}")

      view |> element("button[phx-click='clear_filters']") |> render_click()

      assert assert_patch(view) =~ "view=unconfirmed"
      assert has_element?(view, "#confirm-unconfirmed-#{wanted.uuid}")
      assert has_element?(view, "#confirm-unconfirmed-#{other.uuid}")
    end
  end

  describe "live updates" do
    test "the unconfirmed view drops a request its guest confirms", %{conn: conn} do
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")
      assert has_element?(view, "#confirm-unconfirmed-#{ticket.uuid}")

      {:ok, _} = GuestRequests.verify(ticket)

      refute has_element?(view, "#confirm-unconfirmed-#{ticket.uuid}")
      assert unconfirmed_count(view) == 0
    end

    test "the unconfirmed view re-reads its rows on any ticket event", %{conn: conn} do
      updated = guest_request()
      status_changed = guest_request()
      assigned = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets?view=unconfirmed")

      # Each row stops being unconfirmed behind the page's back; the event
      # that follows must take it out of the view.
      leave = fn ticket ->
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        Repo.update_all(from(t in Ticket, where: t.uuid == ^ticket.uuid),
          set: [guest_verified_at: now]
        )
      end

      leave.(updated)
      send(view.pid, {:ticket_updated, updated})
      refute has_element?(view, "#confirm-unconfirmed-#{updated.uuid}")

      leave.(status_changed)
      send(view.pid, {:ticket_status_changed, status_changed, "open", "in_progress"})
      refute has_element?(view, "#confirm-unconfirmed-#{status_changed.uuid}")

      leave.(assigned)
      send(view.pid, {:ticket_assigned, assigned, nil, nil})
      refute has_element?(view, "#confirm-unconfirmed-#{assigned.uuid}")
      assert unconfirmed_count(view) == 0
    end

    test "the normal list takes in a confirmed request once and updates the count",
         %{conn: conn} do
      ticket = guest_request()
      {:ok, view, html} = live(conn, "/admin/customer-support/tickets")
      refute html =~ ticket.title
      assert unconfirmed_count(view) == 1

      {:ok, confirmed} = UnconfirmedRequests.confirm(ticket)

      html = render(view)
      shown = occurrences(html, ticket.title)
      assert shown > 0
      assert unconfirmed_count(view) == 0

      # The same announcement again (the guest's link opened too) must not
      # list the ticket twice.
      send(view.pid, {:ticket_created, confirmed})
      assert occurrences(render(view), ticket.title) == shown
    end
  end

  describe "details" do
    test "a status change flashes the status by its label", %{conn: conn, staff: staff} do
      {:ok, _} = Settings.update_boolean_setting("customer_support_attachments_enabled", false)
      ticket = account_ticket(staff)
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")
      refute has_element?(view, "#unconfirmed-reply-notice")

      view |> element("button[phx-value-status='in_progress']") |> render_click()

      assert has_element?(view, "#flash-info", "Status updated to In Progress")
      {:ok, _} = Settings.update_boolean_setting("customer_support_attachments_enabled", true)
    end
  end

  describe "replies on an unconfirmed request" do
    test "the public reply box is closed and a sent reply is refused", %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting("customer_support_attachments_enabled", false)
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")

      assert has_element?(view, "#public-comment-form textarea[disabled]")
      assert has_element?(view, "#public-comment-form button[type='submit'][disabled]")

      # A page drawn before the form was closed still sends the event.
      render_submit(view, "add_comment", %{
        "comment" => %{"content" => "Hello", "is_internal" => "false"}
      })

      assert has_element?(view, "#flash-error")
      assert PhoenixKitCustomerSupport.list_all_comments(ticket.uuid) == []

      {:ok, _} = UnconfirmedRequests.confirm(ticket)
      refute has_element?(view, "#public-comment-form textarea[disabled]")
      {:ok, _} = Settings.update_boolean_setting("customer_support_attachments_enabled", true)
    end

    # A browser leaves a disabled field out of what it sends, so after a
    # reconnect LiveView recovers the closed reply form without its text.
    test "recovering the closed reply form keeps the page and the note draft", %{conn: conn} do
      ticket = guest_request()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")

      render_hook(view, "draft_changed", %{
        "comment" => %{"content" => "Half a note", "is_internal" => "true"}
      })

      render_hook(view, "draft_changed", %{"comment" => %{"is_internal" => "false"}})

      assert has_element?(view, "#internal-note-form textarea", "Half a note")
    end
  end

  describe "cleanup period and link lifetime" do
    setup do
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), true)
      store_period("30")
      old = Application.get_env(:phoenix_kit_customer_support, :guest_link_max_age)

      on_exit(fn ->
        if old,
          do: Application.put_env(:phoenix_kit_customer_support, :guest_link_max_age, old),
          else: Application.delete_env(:phoenix_kit_customer_support, :guest_link_max_age)
      end)

      :ok
    end

    test "a link lifetime longer than the period is named on the page", %{conn: conn} do
      Application.put_env(:phoenix_kit_customer_support, :guest_link_max_age, 60 * 86_400)
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")

      assert has_element?(view, "#unconfirmed-cleanup-link-note", "60 days")
    end

    test "no note when the period outlasts the links", %{conn: conn} do
      Application.put_env(:phoenix_kit_customer_support, :guest_link_max_age, 7 * 86_400)
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")

      refute has_element?(view, "#unconfirmed-cleanup-link-note")
    end
  end

  describe "settings after a lost connection" do
    setup do
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), true)
      store_period("90")
      :ok
    end

    test "the period form carries what it shows and names its own recovery event",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
      form = "#unconfirmed-cleanup-days-form[phx-auto-recover='recover_cleanup_days']"

      assert has_element?(view, "#{form} input[type='hidden'][name='shown'][value='90']")
    end

    test "a period nobody chose again is not written over a newer one", %{conn: conn} do
      # The page showed 90; another window has saved 365 since.
      store_period("365")

      view = reconnect(conn, %{"shown" => "90", "cleanup_days" => "90"})

      assert stored_period() == "365"
      assert has_element?(view, "#unconfirmed-cleanup-days-form option[value='365'][selected]")
      refute has_element?(view, "#flash-info")
      refute has_element?(view, "#flash-error")
    end

    test "a page from before the update, which carries no shown value, writes nothing",
         %{conn: conn} do
      store_period("365")

      view = reconnect(conn, %{"cleanup_days" => "90"})

      assert stored_period() == "365"
      refute has_element?(view, "#flash-error")
    end

    test "a period chosen while disconnected is saved, with the usual checks", %{conn: conn} do
      view = reconnect(conn, %{"shown" => "90", "cleanup_days" => "365"})

      assert stored_period() == "365"
      assert has_element?(view, "#flash-info")
      assert has_element?(view, "#unconfirmed-cleanup-days-form option[value='365'][selected]")

      view = reconnect(conn, %{"shown" => "365", "cleanup_days" => "5"})

      assert stored_period() == "365"
      assert has_element?(view, "#flash-error")
    end

    # As any choice made on a page that has been open for a while.
    test "a period chosen while disconnected replaces one saved meanwhile", %{conn: conn} do
      store_period("365")

      reconnect(conn, %{"shown" => "90", "cleanup_days" => "30"})

      assert stored_period() == "30"
    end

    # LiveView leaves a select that has the cursor as the browser holds it, but
    # does update the hidden value beside it: after the next lost connection the
    # two would differ and the old choice would be written. A new element shows
    # what the server says.
    test "a recovery that writes nothing draws the period list anew", %{conn: conn} do
      view = reconnect(conn, %{"shown" => "90", "cleanup_days" => "90"})

      assert [_, id] = Regex.run(~r/id="(unconfirmed-cleanup-days\d+)"/, render(view))
      assert has_element?(view, "label[for='#{id}']")
    end

    test "the shown value follows a saved choice, not a refused one", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
      shown = "#unconfirmed-cleanup-days-form input[name='shown']"

      view
      |> element("#unconfirmed-cleanup-days-form")
      |> render_change(%{"cleanup_days" => "180"})

      assert has_element?(view, "#{shown}[value='180']")

      view
      |> element("#unconfirmed-cleanup-days-form")
      |> render_change(%{"cleanup_days" => "5"})

      assert has_element?(view, "#{shown}[value='180']")
    end

    # Otherwise the list would go on showing the choice that was not saved, and
    # the next lost connection would write it after all.
    test "a choice that is not saved draws the lists anew", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
      assert has_element?(view, "select#unconfirmed-cleanup-days")
      assert has_element?(view, "select#per-page")

      render_hook(view, "update_cleanup_days", %{"cleanup_days" => "5"})

      assert has_element?(view, "#flash-error")
      refute has_element?(view, "select#unconfirmed-cleanup-days")
      assert has_element?(view, "select[name='cleanup_days'] option[value='90'][selected]")

      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
      render_hook(view, "update_per_page", %{"per_page" => "7"})

      assert has_element?(view, "#flash-error")
      refute has_element?(view, "select#per-page")
      assert has_element?(view, "select[name='per_page'] option[value='20'][selected]")
    end

    test "a stored value the page does not offer is not written back by itself",
         %{conn: conn} do
      for stored <- ["45", "365 days"] do
        store_period(stored)

        for params <- [
              %{"shown" => stored, "cleanup_days" => stored},
              %{"cleanup_days" => stored}
            ] do
          view = reconnect(conn, params)

          assert stored_period() == stored
          refute has_element?(view, "#flash-info")
          refute has_element?(view, "#flash-error")
        end
      end
    end
  end

  describe "settings" do
    test "a cleanup period the page does not offer is shown as the current one",
         %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), true)
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "45")

      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")

      # Showing the first offered period (30) would promise a shorter one than
      # the cleanup uses.
      assert has_element?(view, "#unconfirmed-cleanup-days option[value='45'][selected]")
      refute has_element?(view, "#unconfirmed-cleanup-days-form", "cleanup does not run")

      view
      |> form("#unconfirmed-cleanup-days-form", %{"cleanup_days" => "180"})
      |> render_change()

      assert UnconfirmedRequests.cleanup_days() == 180

      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), false)
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "90")
    end

    test "a cleanup period that is not a whole number is shown as it is, not as 90",
         %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), true)
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "365 days")

      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")

      assert has_element?(view, "#unconfirmed-cleanup-days option[value='365 days'][selected]")
      assert has_element?(view, "#unconfirmed-cleanup-days-form", "cleanup does not run")

      view
      |> form("#unconfirmed-cleanup-days-form", %{"cleanup_days" => "365"})
      |> render_change()

      refute has_element?(view, "#unconfirmed-cleanup-days-form", "cleanup does not run")

      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), false)
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "90")
    end

    test "the per-page select sits in a form, which LiveView needs to send its change",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
      view |> form("#per-page-form", %{"per_page" => "50"}) |> render_change()
      assert Settings.get_setting("customer_support_per_page") == "50"
      {:ok, _} = Settings.update_setting("customer_support_per_page", "20")
    end

    test "a per-page value the page does not offer is not stored", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")

      # "0" would divide by zero in the list, and the last is not a string.
      for value <- ["abc", "0", "-5", "7", 50] do
        render_hook(view, "update_per_page", %{"per_page" => value})
        assert Settings.get_setting("customer_support_per_page", "20") == "20"
        assert has_element?(view, "#flash-error")
      end

      render_hook(view, "update_per_page", %{"per_page" => "50"})
      assert Settings.get_setting("customer_support_per_page", "20") == "50"
      assert has_element?(view, "#flash-info")

      {:ok, _} = Settings.update_setting("customer_support_per_page", "20")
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

    test "the cleanup is off by default; turning it on offers the period",
         %{conn: conn, staff: staff} do
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
      refute has_element?(view, "#toggle-unconfirmed-cleanup[checked]")
      refute has_element?(view, "#unconfirmed-cleanup-days-form")

      view |> element("#toggle-unconfirmed-cleanup") |> render_click()
      assert UnconfirmedRequests.cleanup_enabled?()
      assert has_element?(view, "#unconfirmed-cleanup-days-form")
      assert UnconfirmedRequests.cleanup_days() == 90
      assert has_element?(view, "#unconfirmed-cleanup-days option[value='90'][selected]")

      view
      |> element("#unconfirmed-cleanup-days-form")
      |> render_change(%{"cleanup_days" => "180"})

      assert UnconfirmedRequests.cleanup_days() == 180

      # Both changes are in the settings history under the staff member's name.
      changes =
        Repo.all(
          from(e in PhoenixKit.Activity.Entry,
            where: e.action == "setting.changed" and e.actor_uuid == ^staff.uuid
          )
        )

      for key <- [
            UnconfirmedRequests.cleanup_enabled_key(),
            UnconfirmedRequests.cleanup_days_key()
          ] do
        assert Enum.any?(
                 changes,
                 &(&1.metadata["key"] == key and &1.metadata["source"] == "settings")
               ),
               "no settings-history entry by the staff member for #{key}"
      end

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

  defp store_period(value) do
    {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), value)
  end

  defp stored_period, do: Settings.get_setting(UnconfirmedRequests.cleanup_days_key())

  # What the browser does after a lost connection: the form as the old page held
  # it goes to the event the form names, on a freshly mounted page.
  defp reconnect(conn, params) do
    {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
    render_hook(view, "recover_cleanup_days", params)
    view
  end
end
