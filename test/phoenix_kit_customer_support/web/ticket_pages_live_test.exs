defmodule PhoenixKitCustomerSupport.Web.TicketPagesLiveTest do
  use PhoenixKitCustomerSupport.LiveCase, async: false

  import PhoenixKitCustomerSupport.Test.FileFixture

  alias PhoenixKit.Settings
  alias PhoenixKitCustomerSupport.Events
  alias PhoenixKitCustomerSupport.Ticket

  setup %{conn: conn} do
    {:ok, _} = Settings.update_boolean_setting("customer_support_enabled", true)
    {:ok, _} = Settings.update_setting("customer_support_per_page", "20")

    # Signed in as this user: staff on the admin pages, the customer on the
    # dashboard ones.
    me = user_fixture()

    {:ok, conn: Plug.Test.init_test_session(conn, %{"test_user_uuid" => me.uuid}), me: me}
  end

  defp user_fixture do
    n = System.unique_integer([:positive])

    Repo.insert!(%PhoenixKit.Users.Auth.User{
      email: "person#{n}@example.com",
      username: "person_#{n}",
      hashed_password: "$2b$12$notarealhashjustenoughtosatisfythecolumn",
      is_active: true
    })
  end

  defp ticket_fixture(user, attrs \\ %{}) do
    {:ok, ticket} =
      PhoenixKitCustomerSupport.create_ticket(
        user.uuid,
        Map.merge(
          %{
            "title" => "Ticket #{System.unique_integer([:positive])}",
            "description" => "Something is wrong"
          },
          attrs
        )
      )

    ticket
  end

  # The rows written after creation (creation's own "open" row has no reason).
  defp history(ticket) do
    import Ecto.Query

    Repo.all(
      from(h in PhoenixKitCustomerSupport.TicketStatusHistory,
        where: h.ticket_uuid == ^ticket.uuid and not is_nil(h.reason),
        order_by: [asc: h.inserted_at]
      )
    )
  end

  defp occurrences(html, text), do: length(String.split(html, text)) - 1

  describe "admin details" do
    test "Assign to me keeps the page alive and shows the new assignee", %{conn: conn, me: me} do
      ticket = ticket_fixture(user_fixture())
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")

      view |> element("button[phx-click=assign_to_me]") |> render_click()

      # The page also receives its own broadcast; render once more after it.
      html = render(view)
      assert html =~ me.email
      assert has_element?(view, "#flash-info")
      assert Repo.get!(Ticket, ticket.uuid).assigned_to_uuid == me.uuid
    end

    test "the staff list survives another staff member's assignment", %{conn: conn, me: me} do
      ticket = ticket_fixture(user_fixture())
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets")

      loaded = PhoenixKitCustomerSupport.get_ticket!(ticket.uuid, preload: [:user, :assigned_to])
      {:ok, _} = PhoenixKitCustomerSupport.assign_ticket(loaded, me.uuid, me)

      assert render(view) =~ me.email
    end

    test "Add Files attaches only the files that are not attached yet", %{conn: conn, me: me} do
      ticket = ticket_fixture(me)
      [a, b, c] = for name <- ~w(a.txt b.txt c.txt), do: file_fixture(me, name)
      {:ok, _} = PhoenixKitCustomerSupport.add_attachment_to_ticket(ticket.uuid, a.uuid)
      {:ok, _} = PhoenixKitCustomerSupport.add_attachment_to_ticket(ticket.uuid, b.uuid)

      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")

      # The selector returns its whole selection, the attached files included.
      send(view.pid, {:media_selected, [a.uuid, b.uuid, c.uuid]})
      html = render(view)

      attached = PhoenixKitCustomerSupport.list_ticket_attachments(ticket.uuid)
      assert Enum.map(attached, & &1.file_uuid) == [a.uuid, b.uuid, c.uuid]
      assert view |> element("#flash-info") |> render() =~ "1 file attached"
      assert occurrences(html, "a.txt") == 1
    end

    test "deleting a comment that is already gone, or another ticket's, says so",
         %{conn: conn, me: me} do
      ticket = ticket_fixture(me)
      other = ticket_fixture(me)

      {:ok, foreign} =
        PhoenixKitCustomerSupport.create_comment(other.uuid, me.uuid, %{content: "Elsewhere"})

      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")

      render_click(view, "delete_comment", %{"uuid" => Ecto.UUID.generate()})
      assert has_element?(view, "#flash-error")

      render_click(view, "delete_comment", %{"uuid" => foreign.uuid})
      assert has_element?(view, "#flash-error")
      assert PhoenixKitCustomerSupport.get_ticket_comment(other.uuid, foreign.uuid)

      render_click(view, "remove_attachment", %{"uuid" => Ecto.UUID.generate()})
      assert has_element?(view, "#flash-error")
    end

    test "a comment's attached files are shown to staff and to the customer",
         %{conn: conn, me: me} do
      ticket = ticket_fixture(me)

      {:ok, comment} =
        PhoenixKitCustomerSupport.create_comment(ticket.uuid, me.uuid, %{content: "See file"})

      file = file_fixture(me, "screenshot-of-the-error.txt")
      {:ok, _} = PhoenixKitCustomerSupport.add_attachment_to_comment(comment.uuid, file.uuid)

      for path <- [
            "/admin/customer-support/tickets/#{ticket.uuid}",
            "/dashboard/customer-support/tickets/#{ticket.uuid}"
          ] do
        {:ok, view, _html} = live(conn, path)

        assert view
               |> element("[data-comment-attachments='#{comment.uuid}']")
               |> render() =~ "screenshot-of-the-error.txt"
      end
    end
  end

  describe "admin list" do
    test "the Unassigned filter leaves assigned tickets out", %{conn: conn, me: me} do
      free = ticket_fixture(user_fixture())
      {:ok, taken} = PhoenixKitCustomerSupport.assign_ticket(ticket_fixture(me), me.uuid, me)

      {:ok, _view, html} = live(conn, "/admin/customer-support/tickets?assigned_to=unassigned")

      assert html =~ free.title
      refute html =~ taken.title
    end

    test "the total and the pager follow the search", %{conn: conn, me: me} do
      {:ok, _} = Settings.update_setting("customer_support_per_page", "10")
      for _ <- 1..11, do: ticket_fixture(me)
      needle = ticket_fixture(me, %{"title" => "Zebra crossing"})

      {:ok, view, html} = live(conn, "/admin/customer-support/tickets?search=zebra")

      assert html =~ needle.title
      assert html =~ "1 ticket"
      refute html =~ "12 tickets"
      # One page of results: nothing to page through.
      refute has_element?(view, "[phx-click=change_page]")
    end

    test "unusable URL params fall back instead of crashing", %{conn: conn, me: me} do
      ticket = ticket_fixture(me)

      for query <- ["page=abc", "assigned_to=foo", "status[x]=y", "status=nope", "search[a]=b"] do
        {:ok, _view, html} = live(conn, "/admin/customer-support/tickets?#{query}")
        assert html =~ ticket.title
      end
    end
  end

  describe "live updates of the lists" do
    test "a ticket another staff member takes leaves the Unassigned filter; the cards follow",
         %{conn: conn, me: me} do
      ticket = ticket_fixture(user_fixture())
      {:ok, view, html} = live(conn, "/admin/customer-support/tickets?assigned_to=unassigned")
      assert html =~ ticket.title

      {:ok, _} = PhoenixKitCustomerSupport.assign_ticket(ticket, me.uuid, me)
      refute render(view) =~ ticket.title
    end

    test "a ticket that changes status leaves the status filter", %{conn: conn, me: me} do
      ticket = ticket_fixture(me)
      {:ok, staff, _} = live(conn, "/admin/customer-support/tickets?status=open")
      {:ok, mine, _} = live(conn, "/dashboard/customer-support/tickets?status=open")
      assert render(staff) =~ ticket.title
      assert render(mine) =~ ticket.title

      {:ok, _} = PhoenixKitCustomerSupport.resolve_ticket(ticket, me)
      refute render(staff) =~ ticket.title
      refute render(mine) =~ ticket.title
    end

    test "a new ticket is not put on top of a later page", %{conn: conn, me: me} do
      {:ok, _} = Settings.update_setting("customer_support_per_page", "10")
      for _ <- 1..11, do: ticket_fixture(me)
      {:ok, staff, _} = live(conn, "/admin/customer-support/tickets?page=2")
      {:ok, mine, _} = live(conn, "/dashboard/customer-support/tickets?page=2")

      new = ticket_fixture(me, %{"title" => "Brand new one"})
      refute render(staff) =~ new.title
      refute render(mine) =~ new.title

      {:ok, _} = Settings.update_setting("customer_support_per_page", "20")
    end

    test "a blank search is no search" do
      alias PhoenixKitCustomerSupport.Web.ListParams
      assert ListParams.search("  ") == nil
      assert ListParams.search(" refund ") == "refund"
    end
  end

  describe "the customer's ticket page" do
    test "follows staff replies and status changes and keeps the typed text",
         %{conn: conn, me: me} do
      ticket = ticket_fixture(me)
      staff = user_fixture()
      {:ok, view, _} = live(conn, "/dashboard/customer-support/tickets/#{ticket.uuid}")

      view
      |> element("#add-comment-form")
      |> render_change(%{"comment" => %{"content" => "Half-written"}})

      {:ok, _} =
        PhoenixKitCustomerSupport.create_internal_note(ticket.uuid, staff.uuid, %{
          content: "Between us"
        })

      {:ok, _} =
        PhoenixKitCustomerSupport.create_comment(ticket.uuid, staff.uuid, %{content: "On it"})

      html = render(view)
      assert html =~ "On it"
      refute html =~ "Between us"
      assert view |> element("#add-comment-form textarea") |> render() =~ "Half-written"

      {:ok, _} = PhoenixKitCustomerSupport.close_ticket(ticket, staff)
      assert has_element?(view, "#ticket-closed-note")
    end

    test "sending a comment empties the field", %{conn: conn, me: me} do
      ticket = ticket_fixture(me)
      {:ok, view, _} = live(conn, "/dashboard/customer-support/tickets/#{ticket.uuid}")
      form = element(view, "#add-comment-form")
      render_change(form, %{"comment" => %{"content" => "Sent text"}})
      render_submit(form, %{"comment" => %{"content" => "Sent text"}})

      refute view |> element("#add-comment-form textarea") |> render() =~ "Sent text"
      assert render(view) =~ "Sent text"
    end

    test "leaves when the ticket is deleted or no longer theirs", %{conn: conn, me: me} do
      for change <- [
            &PhoenixKitCustomerSupport.delete_ticket/1,
            &PhoenixKitCustomerSupport.update_ticket(&1, %{"user_uuid" => user_fixture().uuid})
          ] do
        ticket = ticket_fixture(me)
        {:ok, view, _} = live(conn, "/dashboard/customer-support/tickets/#{ticket.uuid}")
        {:ok, _} = change.(ticket)
        assert_redirect(view, "/dashboard/customer-support/tickets")
      end
    end

    test "reads in the visitor's language, the status as an adjective", %{conn: conn, me: me} do
      backend = PhoenixKitCustomerSupport.Gettext
      original = Gettext.get_locale(backend)
      on_exit(fn -> Gettext.put_locale(backend, original) end)
      Gettext.put_locale(backend, "ru")
      ticket = ticket_fixture(me)

      # The static render runs in this process, so it sees the locale set here.
      for path <- ["", "/#{ticket.uuid}"] do
        html =
          conn |> get("/dashboard/customer-support/tickets#{path}") |> html_response(200)

        assert html =~ ~r/>\s*Открыт\s*</
      end

      html = conn |> get("/dashboard/customer-support/tickets/new") |> html_response(200)
      assert html =~ "Создать новый тикет"
    end
  end

  describe "staff drafts" do
    test "a half-written reply and note survive a change made elsewhere",
         %{conn: conn, me: me} do
      ticket = ticket_fixture(user_fixture())
      {:ok, view, _} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}")

      for {id, internal, text} <- [
            {"#public-comment-form", "false", "My reply"},
            {"#internal-note-form", "true", "My note"}
          ] do
        view
        |> element(id)
        |> render_change(%{"comment" => %{"content" => text, "is_internal" => internal}})
      end

      {:ok, _} = PhoenixKitCustomerSupport.start_progress(ticket, me)
      assert view |> element("#public-comment-form textarea") |> render() =~ "My reply"
      assert view |> element("#internal-note-form textarea") |> render() =~ "My note"
    end
  end

  describe "extreme URL params" do
    test "a page past the end shows the last page; a NUL in the search is dropped",
         %{conn: conn, me: me} do
      ticket = ticket_fixture(me)
      huge = String.duplicate("9", 30)

      for path <- [
            "/admin/customer-support/tickets?page=#{huge}",
            "/admin/customer-support/tickets?view=unconfirmed&page=#{huge}",
            "/admin/customer-support/tickets?search=%00#{URI.encode(ticket.title)}",
            "/dashboard/customer-support/tickets?page=#{huge}"
          ] do
        {:ok, _view, html} = live(conn, path)
        if not String.contains?(path, "unconfirmed"), do: assert(html =~ ticket.title)
      end
    end
  end

  describe "form errors" do
    test "a too-long title names the limit instead of a raw placeholder",
         %{conn: conn, me: me} do
      ticket = ticket_fixture(me)
      params = %{"ticket" => %{"title" => String.duplicate("a", 256), "description" => "Body"}}

      for path <- [
            "/admin/customer-support/tickets/#{ticket.uuid}/edit",
            "/dashboard/customer-support/tickets/new"
          ] do
        {:ok, view, _html} = live(conn, path)
        html = view |> element("form[phx-submit=save]") |> render_change(params)
        assert html =~ "255"
        refute html =~ "%{count}"
      end
    end
  end

  describe "dates" do
    # 22:30 UTC on the 14th is already the 15th in Tallinn.
    test "are in the reader's time zone and the site's format", %{conn: conn, me: me} do
      {:ok, _} = Settings.update_setting("time_zone", "Europe/Tallinn")
      {:ok, _} = Settings.update_setting("date_format", "d.m.Y")
      {:ok, _} = Settings.update_setting("time_format", "H:i")

      ticket = ticket_fixture(me)

      {:ok, _comment} =
        PhoenixKitCustomerSupport.create_comment(ticket.uuid, me.uuid, %{content: "A reply"})

      at = ~U[2026-01-14 22:30:00Z]
      Repo.update_all(Ticket, set: [inserted_at: at])
      Repo.update_all(PhoenixKitCustomerSupport.TicketComment, set: [inserted_at: at])

      for path <- ["/admin/customer-support/tickets", "/dashboard/customer-support/tickets"] do
        {:ok, _view, list} = live(conn, path)
        assert list =~ "15.01.2026"

        {:ok, _view, details} = live(conn, "#{path}/#{ticket.uuid}")
        # The ticket's own time and the comment's.
        assert occurrences(details, "15.01.2026 00:30") >= 2
        refute details =~ "22:30"
      end
    end
  end

  describe "My Tickets" do
    test "the pager reaches the first and the last page from any page", %{conn: conn, me: me} do
      {:ok, _} = Settings.update_setting("customer_support_per_page", "1")
      for _ <- 1..9, do: ticket_fixture(me)

      for path <- ["/admin/customer-support/tickets", "/dashboard/customer-support/tickets"] do
        {:ok, view, _html} = live(conn, path <> "?page=5")

        for page <- [1, 9] do
          assert has_element?(view, "button[phx-value-page='#{page}']", "#{page}")
        end

        assert has_element?(view, "button[phx-value-page='5'][aria-current=page]")
      end
    end

    test "pages through more tickets than fit on one page", %{conn: conn, me: me} do
      {:ok, _} = Settings.update_setting("customer_support_per_page", "10")
      titles = for n <- 1..25, do: ticket_fixture(me, %{"title" => "Paged no. #{n} end"}).title

      {:ok, view, html} = live(conn, "/dashboard/customer-support/tickets")
      assert html =~ "25 tickets"

      # Core's pager has both a "2" button and "Next" pointing at page 2.
      view |> element("button[phx-value-page='2']", ~r/^\s*2\s*$/) |> render_click()
      assert_patch(view, "/dashboard/customer-support/tickets?page=2")
      page_2 = render(view)

      {:ok, _view, page_3} = live(conn, "/dashboard/customer-support/tickets?page=3")

      # Every ticket is on exactly one page: 10, 10 and 5.
      shown = for page <- [html, page_2, page_3], do: Enum.filter(titles, &(page =~ &1))
      assert Enum.map(shown, &length/1) == [10, 10, 5]
      assert shown |> List.flatten() |> Enum.sort() == Enum.sort(titles)
    end

    test "the status filter narrows the list", %{conn: conn, me: me} do
      open = ticket_fixture(me)
      {:ok, closed} = PhoenixKitCustomerSupport.close_ticket(ticket_fixture(me), me)

      {:ok, view, _html} = live(conn, "/dashboard/customer-support/tickets")

      html =
        view
        |> element("form[phx-change=filter]")
        |> render_change(%{"filters" => %{"status" => "closed"}})

      assert_patch(view, "/dashboard/customer-support/tickets?status=closed")

      assert html =~ closed.title
      refute html =~ open.title
    end

    test "a new public comment updates the row's count without crashing",
         %{conn: conn, me: me} do
      ticket = ticket_fixture(me)
      {:ok, view, _html} = live(conn, "/dashboard/customer-support/tickets")

      {:ok, _} =
        PhoenixKitCustomerSupport.create_comment(ticket.uuid, user_fixture().uuid, %{
          content: "We are on it"
        })

      assert render(view) =~ ~r/1\s+comment\b/

      # Whatever else lands on the customer's topic is ignored.
      Events.broadcast_internal_note_created(%{}, %{ticket | user_uuid: me.uuid})
      send(view.pid, :something_else)
      assert render(view) =~ ticket.title
    end

    test "a closed ticket offers no comment form", %{conn: conn, me: me} do
      {:ok, ticket} = PhoenixKitCustomerSupport.close_ticket(ticket_fixture(me), me)
      {:ok, view, _html} = live(conn, "/dashboard/customer-support/tickets/#{ticket.uuid}")

      refute has_element?(view, "#add-comment-form")
      assert has_element?(view, "#ticket-closed-note")
      # It cannot be reopened from here: the note points to a new ticket.
      assert has_element?(view, "#ticket-closed-note #ticket-closed-new-ticket")
    end

    test "a comment sent after staff closed the ticket is refused", %{conn: conn, me: me} do
      ticket = ticket_fixture(me)
      {:ok, view, _html} = live(conn, "/dashboard/customer-support/tickets/#{ticket.uuid}")

      # Closed while the page was open, and the page has not heard of it yet.
      ticket |> Ecto.Changeset.change(status: "closed") |> Repo.update!()

      view
      |> element("#add-comment-form")
      |> render_submit(%{"comment" => %{"content" => "One more thing"}})

      assert has_element?(view, "#flash-error")
      assert PhoenixKitCustomerSupport.list_public_comments(ticket.uuid) == []
      assert has_element?(view, "#ticket-closed-note")
    end

    test "an unusable page param falls back to the first page", %{conn: conn, me: me} do
      ticket = ticket_fixture(me)
      {:ok, _view, html} = live(conn, "/dashboard/customer-support/tickets?page=abc&status[x]=y")
      assert html =~ ticket.title
    end
  end

  describe "new ticket forms" do
    test "the customer's form stores only the title and the description",
         %{conn: conn, me: me} do
      someone = user_fixture()
      {:ok, view, _html} = live(conn, "/dashboard/customer-support/tickets/new")

      render_submit(view, "save", %{
        "ticket" => %{
          "title" => "Crafted",
          "description" => "With staff-only fields",
          "assigned_to_uuid" => someone.uuid,
          "slug" => "billing",
          "closed_at" => "2020-01-01T00:00:00Z",
          "resolved_at" => "2020-01-01T00:00:00Z",
          "metadata" => %{"vip" => "true"}
        }
      })

      [ticket] = PhoenixKitCustomerSupport.list_tickets(user_uuid: me.uuid)
      assert ticket.title == "Crafted"
      assert ticket.assigned_to_uuid == nil
      assert ticket.slug == "crafted"
      assert ticket.closed_at == nil
      assert ticket.resolved_at == nil
      assert ticket.metadata in [nil, %{}]
    end

    test "the staff form has no Priority field and stores only its own fields",
         %{conn: conn, me: me} do
      {:ok, view, html} = live(conn, "/admin/customer-support/tickets/new")
      refute html =~ "ticket[priority]"

      render_submit(view, "save", %{
        "ticket" => %{
          "title" => "From staff",
          "description" => "Filed by hand",
          "slug" => "chosen",
          "closed_at" => "2020-01-01T00:00:00Z"
        }
      })

      [ticket] = PhoenixKitCustomerSupport.list_tickets(user_uuid: me.uuid)
      assert ticket.slug == "from-staff"
      assert ticket.closed_at == nil
    end

    test "the staff form files the ticket under the staff member, not a crafted user",
         %{conn: conn, me: me} do
      someone = user_fixture()
      {:ok, view, html} = live(conn, "/admin/customer-support/tickets/new")
      refute html =~ "on behalf of"

      render_submit(view, "save", %{
        "ticket" => %{"title" => "For someone", "description" => "x", "user_uuid" => someone.uuid}
      })

      assert [%{title: "For someone"}] =
               PhoenixKitCustomerSupport.list_tickets(user_uuid: me.uuid)

      assert PhoenixKitCustomerSupport.list_tickets(user_uuid: someone.uuid) == []
    end
  end

  describe "edit" do
    test "an assignee outside the staff list stays selected and survives a save",
         %{conn: conn} do
      # No Owner/Admin/SupportAgent role: not among the staff options.
      assignee = user_fixture()

      {:ok, ticket} =
        PhoenixKitCustomerSupport.assign_ticket(
          ticket_fixture(user_fixture()),
          assignee.uuid,
          assignee
        )

      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}/edit")

      assert has_element?(
               view,
               "select[name='ticket[assigned_to_uuid]'] option[value='#{assignee.uuid}'][selected]"
             )

      # What the browser submits for the untouched form.
      view
      |> form("form[phx-submit=save]", %{"ticket" => %{"title" => "Fixed typo"}})
      |> render_submit()

      saved = Repo.get!(Ticket, ticket.uuid)
      assert saved.title == "Fixed typo"
      assert saved.assigned_to_uuid == assignee.uuid
    end

    test "the form has no Status select and a crafted status is ignored", %{conn: conn} do
      ticket = ticket_fixture(user_fixture())
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}/edit")

      refute has_element?(view, "select[name='ticket[status]']")

      view
      |> element("form[phx-submit=save]")
      |> render_submit(%{
        "ticket" => %{"title" => "Same", "description" => "Body", "status" => "closed"}
      })

      saved = Repo.get!(Ticket, ticket.uuid)
      assert saved.title == "Same"
      assert saved.status == "open"
      assert saved.closed_at == nil
    end

    test "a new assignee goes through assign_ticket and is recorded in the history",
         %{conn: conn, me: me} do
      ticket = ticket_fixture(user_fixture())
      assignee = user_fixture()
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}/edit")

      view
      |> element("form[phx-submit=save]")
      |> render_submit(%{
        "ticket" => %{
          "title" => ticket.title,
          "description" => "Body",
          "assigned_to_uuid" => assignee.uuid
        }
      })

      saved = Repo.get!(Ticket, ticket.uuid)
      assert saved.assigned_to_uuid == assignee.uuid
      # As on the Details page: an open ticket moves to in progress.
      assert saved.status == "in_progress"

      assert [entry] = history(ticket)
      assert entry.reason == "Assigned to #{assignee.email}"
      assert entry.changed_by_uuid == me.uuid
    end

    test "a refused save keeps what was submitted and says why", %{conn: conn} do
      ticket = ticket_fixture(user_fixture())
      current = user_fixture()
      {:ok, ticket} = PhoenixKitCustomerSupport.assign_ticket(ticket, current.uuid, current)
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}/edit")
      form = element(view, "#edit-ticket-form")
      option = "option[value='#{current.uuid}'][selected]"

      # Unassigned was chosen, the title refused: the choice must not flip back.
      render_submit(form, %{
        "ticket" => %{
          "title" => String.duplicate("a", 256),
          "description" => "Body",
          "assigned_to_uuid" => ""
        }
      })

      refute has_element?(view, option)

      html =
        render_submit(form, %{
          "ticket" => %{
            "title" => "Retitled",
            "description" => "Body",
            "assigned_to_uuid" => Ecto.UUID.generate()
          }
        })

      assert html =~ "does not exist"
      assert has_element?(view, "input[name='ticket[title]'][value='Retitled']")
    end

    test "a refused assignment saves nothing", %{conn: conn} do
      ticket = ticket_fixture(user_fixture())
      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}/edit")

      view
      |> element("form[phx-submit=save]")
      |> render_submit(%{
        "ticket" => %{
          "title" => "Retitled",
          "description" => "Body",
          "assigned_to_uuid" => Ecto.UUID.generate()
        }
      })

      saved = Repo.get!(Ticket, ticket.uuid)
      assert saved.title == ticket.title
      assert saved.assigned_to_uuid == nil
      assert history(ticket) == []
    end

    test "choosing Unassigned removes the assignee and records it", %{conn: conn, me: me} do
      assignee = user_fixture()

      {:ok, ticket} =
        PhoenixKitCustomerSupport.assign_ticket(ticket_fixture(user_fixture()), assignee.uuid, me)

      {:ok, view, _html} = live(conn, "/admin/customer-support/tickets/#{ticket.uuid}/edit")

      view
      |> element("form[phx-submit=save]")
      |> render_submit(%{
        "ticket" => %{"title" => ticket.title, "description" => "Body", "assigned_to_uuid" => ""}
      })

      saved = Repo.get!(Ticket, ticket.uuid)
      assert saved.assigned_to_uuid == nil
      assert saved.status == "in_progress"
      assert Enum.any?(history(ticket), &(&1.reason == "Unassigned"))
    end
  end
end
