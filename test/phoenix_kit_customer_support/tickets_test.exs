defmodule PhoenixKitCustomerSupport.TicketsTest do
  use PhoenixKitCustomerSupport.DataCase, async: false

  import PhoenixKitCustomerSupport.Test.FileFixture

  alias PhoenixKitCustomerSupport.Events
  alias PhoenixKitCustomerSupport.Ticket
  alias PhoenixKitCustomerSupport.TicketAttachment

  defp user_fixture do
    n = System.unique_integer([:positive])

    Repo.insert!(%PhoenixKit.Users.Auth.User{
      email: "user#{n}@example.com",
      username: "user_#{n}",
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

  describe "create_ticket/2" do
    test "takes the atom-keyed attrs its documentation shows" do
      user = user_fixture()

      assert {:ok, %Ticket{title: "Bug report", status: "open"}} =
               PhoenixKitCustomerSupport.create_ticket(user.uuid, %{
                 title: "Bug report",
                 description: "Something is wrong"
               })
    end

    test "bounds the description, and only when it changes" do
      user = user_fixture()

      assert {:error, changeset} =
               PhoenixKitCustomerSupport.create_ticket(user.uuid, %{
                 "title" => "Long",
                 "description" => String.duplicate("a", 10_001)
               })

      assert %{description: [_]} = errors_on(changeset)

      # A longer description stored before the limit does not block staff.
      ticket = ticket_fixture(user)

      Repo.update_all(from(t in Ticket, where: t.uuid == ^ticket.uuid),
        set: [description: String.duplicate("a", 10_001)]
      )

      assert {:ok, %Ticket{status: "in_progress"}} =
               Ticket |> Repo.get!(ticket.uuid) |> PhoenixKitCustomerSupport.start_progress(user)
    end
  end

  describe "a ticket whose customer account was deleted" do
    test "can still be worked on" do
      user = user_fixture()
      staff = user_fixture()
      ticket = ticket_fixture(user)

      # What the foreign key (ON DELETE SET NULL) leaves behind.
      Repo.update_all(from(t in Ticket, where: t.uuid == ^ticket.uuid), set: [user_uuid: nil])
      orphan = Repo.get!(Ticket, ticket.uuid)
      refute Ticket.guest?(orphan)

      assert {:ok, assigned} =
               PhoenixKitCustomerSupport.assign_ticket(orphan, staff.uuid, staff)

      assert {:ok, resolved} = PhoenixKitCustomerSupport.resolve_ticket(assigned, staff)

      assert {:ok, %Ticket{status: "closed"}} =
               PhoenixKitCustomerSupport.close_ticket(resolved, staff)

      assert {:ok, %Ticket{title: "Renamed"}} =
               PhoenixKitCustomerSupport.update_ticket(orphan, %{"title" => "Renamed"})
    end

    test "a new ticket still needs its user" do
      changeset = Ticket.changeset(%Ticket{}, %{"title" => "T", "description" => "D"})
      assert %{user_uuid: [_]} = errors_on(changeset)
    end
  end

  describe "assigning" do
    test "returns and broadcasts the ticket with its user and new assignee loaded" do
      user = user_fixture()
      staff = user_fixture()
      # As the details page holds it: both associations loaded, no assignee.
      ticket =
        PhoenixKitCustomerSupport.get_ticket!(ticket_fixture(user).uuid,
          preload: [:user, :assigned_to]
        )

      Events.subscribe_to_all()

      assert {:ok, updated} = PhoenixKitCustomerSupport.assign_ticket(ticket, staff.uuid, staff)
      assert updated.assigned_to.uuid == staff.uuid
      assert updated.user.uuid == user.uuid

      assert_receive {:ticket_updated, broadcast}
      assert broadcast.assigned_to.email == staff.email
      assert_receive {:ticket_assigned, assigned, nil, _new}
      assert assigned.assigned_to.email == staff.email
    end

    test "clearing the assignee leaves no stale assignee on the returned ticket" do
      user = user_fixture()
      staff = user_fixture()

      {:ok, ticket} =
        PhoenixKitCustomerSupport.assign_ticket(ticket_fixture(user), staff.uuid, staff)

      assert {:ok, updated} =
               PhoenixKitCustomerSupport.update_ticket(ticket, %{"assigned_to_uuid" => ""})

      assert updated.assigned_to == nil
    end
  end

  describe "broadcasts and concurrent changes" do
    test "an edit whose assignment is refused broadcasts nothing" do
      ticket = ticket_fixture(user_fixture())
      Events.subscribe_to_ticket(ticket.uuid)

      assert {:error, %Ecto.Changeset{}} =
               PhoenixKitCustomerSupport.edit_ticket(
                 ticket,
                 %{"title" => "Never saved"},
                 Ecto.UUID.generate(),
                 user_fixture()
               )

      refute_receive {:ticket_updated, _}, 50
      refute_receive {:ticket_assigned, _, _, _}, 10
    end

    test "a broadcast goes out only after its transaction committed" do
      staff = user_fixture()
      ticket = ticket_fixture(user_fixture())
      parent = self()
      handler = "commit-order-#{System.unique_integer([:positive])}"
      Events.subscribe_to_ticket(ticket.uuid)

      # Runs in this process on every query: had the broadcast been sent before
      # the history row was written, the message would already be waiting.
      :telemetry.attach(
        handler,
        Repo.config()
        |> Keyword.get(:telemetry_prefix, [:phoenix_kit_customer_support, :test, :repo])
        |> Kernel.++([:query]),
        fn _event, _measurements, meta, _config ->
          if self() == parent and
               meta.query =~ ~s(INSERT INTO "phoenix_kit_ticket_status_history") do
            {:messages, messages} = Process.info(parent, :messages)
            send(parent, {:sent_before_history, messages})
          end
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      {:ok, _} = PhoenixKitCustomerSupport.assign_ticket(ticket, staff.uuid, staff)

      assert_received {:sent_before_history, []}
      assert_received {:ticket_updated, _}
      assert_received {:ticket_assigned, _, nil, _}
    end

    test "assigning from a stale copy does not reopen a ticket closed meanwhile" do
      staff = user_fixture()
      stale = ticket_fixture(user_fixture())
      {:ok, resolved} = PhoenixKitCustomerSupport.resolve_ticket(stale, staff)
      {:ok, _closed} = PhoenixKitCustomerSupport.close_ticket(resolved, staff)

      assert {:ok, %Ticket{status: "closed"} = assigned} =
               PhoenixKitCustomerSupport.edit_ticket(stale, %{}, staff.uuid, staff)

      assert assigned.assigned_to_uuid == staff.uuid
      assert Repo.get!(Ticket, stale.uuid).status == "closed"
    end

    test "a status change broadcasts the ticket with its user and assignee loaded" do
      user = user_fixture()
      ticket = Repo.get!(Ticket, ticket_fixture(user).uuid)
      Events.subscribe_to_ticket(ticket.uuid)

      {:ok, _} = PhoenixKitCustomerSupport.start_progress(ticket, user)

      assert_received {:ticket_status_changed, sent, "open", "in_progress"}
      assert sent.user.uuid == user.uuid
      assert sent.assigned_to == nil
    end
  end

  describe "changes decided on the current row" do
    test "a status change from a stale copy is checked against the ticket as it is" do
      staff = user_fixture()
      stale = ticket_fixture(user_fixture())
      {:ok, _} = PhoenixKitCustomerSupport.close_ticket(stale, staff)

      assert {:error, :invalid_transition} =
               PhoenixKitCustomerSupport.start_progress(stale, staff)

      current = Repo.get!(Ticket, stale.uuid)
      assert current.status == "closed"
      assert current.closed_at
      assert length(PhoenixKitCustomerSupport.get_status_history(stale.uuid)) == 2
    end

    test "repeating another staff member's assignment or unassignment writes no history" do
      staff = user_fixture()
      stale = ticket_fixture(user_fixture())
      {:ok, assigned} = PhoenixKitCustomerSupport.assign_ticket(stale, staff.uuid, staff)
      {:ok, again} = PhoenixKitCustomerSupport.assign_ticket(stale, staff.uuid, staff)
      assert again.assigned_to.uuid == staff.uuid

      {:ok, _} = PhoenixKitCustomerSupport.unassign_ticket(assigned, staff)
      {:ok, unassigned} = PhoenixKitCustomerSupport.unassign_ticket(assigned, staff)
      assert unassigned.assigned_to_uuid == nil

      reasons =
        stale.uuid |> PhoenixKitCustomerSupport.get_status_history() |> Enum.map(& &1.reason)

      assert Enum.sort(reasons) == Enum.sort([nil, "Assigned to #{staff.email}", "Unassigned"])
    end

    test "an unassign from a copy that shows no assignee still reaches the row" do
      staff = user_fixture()
      stale = ticket_fixture(user_fixture())
      {:ok, _} = PhoenixKitCustomerSupport.assign_ticket(stale, staff.uuid, staff)

      # The caller's copy predates the assignment and shows no assignee.
      assert stale.assigned_to_uuid == nil

      assert {:ok, %Ticket{assigned_to_uuid: nil}} =
               PhoenixKitCustomerSupport.unassign_ticket(stale, staff)

      assert Repo.get!(Ticket, stale.uuid).assigned_to_uuid == nil
    end

    test "with reopening off, in progress still returns to open; closed does not" do
      staff = user_fixture()

      {:ok, _} =
        PhoenixKit.Settings.update_boolean_setting("customer_support_allow_reopen", false)

      {:ok, started} =
        PhoenixKitCustomerSupport.start_progress(ticket_fixture(user_fixture()), staff)

      assert {:ok, %Ticket{status: "open"} = open} =
               PhoenixKitCustomerSupport.reopen_ticket(started, staff)

      {:ok, closed} = PhoenixKitCustomerSupport.close_ticket(open, staff)

      assert {:error, :reopen_not_allowed} =
               PhoenixKitCustomerSupport.reopen_ticket(closed, staff)

      {:ok, _} = PhoenixKit.Settings.update_boolean_setting("customer_support_allow_reopen", true)
    end
  end

  describe "search" do
    test "takes % and _ as typed" do
      user = user_fixture()
      ticket_fixture(user, %{"title" => "a_b at 50% off"})
      ticket_fixture(user, %{"title" => "axb at 500 off"})

      for search <- ["a_b", "50%"] do
        assert [%Ticket{title: "a_b at 50% off"}] =
                 PhoenixKitCustomerSupport.list_tickets(user_uuid: user.uuid, search: search)
      end

      assert PhoenixKitCustomerSupport.count_tickets(user_uuid: user.uuid, search: "\\") == 0
    end
  end

  describe "create_comment/4 with files" do
    test "attaches them in the comment's transaction and leaves out a missing one" do
      user = user_fixture()
      ticket = ticket_fixture(user)
      [a, b] = [file_fixture(user), file_fixture(user)]

      assert {:ok, comment} =
               PhoenixKitCustomerSupport.create_comment(ticket.uuid, user.uuid, %{content: "x"},
                 as_customer: true,
                 file_uuids: [a.uuid, Ecto.UUID.generate(), b.uuid]
               )

      attached = PhoenixKitCustomerSupport.list_comment_attachments(comment.uuid)
      assert Enum.map(attached, & &1.file_uuid) == [a.uuid, b.uuid]
      assert Repo.get!(Ticket, ticket.uuid).comment_count == 1
    end
  end

  describe "a reference to a missing row" do
    test "comes back as a changeset error on every table, not a raise" do
      user = user_fixture()
      ticket = ticket_fixture(user)
      gone = Ecto.UUID.generate()

      assert {:error, changeset} =
               PhoenixKitCustomerSupport.create_ticket(gone, %{title: "T", description: "D"})

      assert %{user_uuid: [_]} = errors_on(changeset)

      assert {:error, changeset} = PhoenixKitCustomerSupport.assign_ticket(ticket, gone, user)
      assert %{assigned_to_uuid: [_]} = errors_on(changeset)

      assert {:error, changeset} =
               PhoenixKitCustomerSupport.create_comment(gone, user.uuid, %{content: "Hi"})

      assert %{ticket_uuid: [_]} = errors_on(changeset)

      assert {:error, changeset} =
               PhoenixKitCustomerSupport.add_attachment_to_ticket(ticket.uuid, gone)

      assert %{file_uuid: [_]} = errors_on(changeset)
    end

    test "the declared constraint names are the database's" do
      alias PhoenixKitCustomerSupport.{TicketComment, TicketStatusHistory}

      %{rows: rows} =
        Repo.query!("""
        SELECT conname FROM pg_constraint
        WHERE contype = 'f' AND conrelid::regclass::text LIKE '%phoenix_kit_ticket%'
        """)

      existing = MapSet.new(rows, &hd/1)

      for schema <- [Ticket, TicketComment, TicketAttachment, TicketStatusHistory],
          %{type: :foreign_key, constraint: name} <-
            schema.changeset(struct(schema), %{}).constraints do
        assert to_string(name) in existing, "#{inspect(schema)} declares unknown #{name}"
      end
    end
  end

  describe "create_comment/4 as the customer" do
    test "refuses a closed ticket and someone else's ticket; staff are unaffected" do
      owner = user_fixture()
      ticket = ticket_fixture(owner)

      assert {:ok, _} =
               PhoenixKitCustomerSupport.create_comment(ticket.uuid, owner.uuid, %{content: "a"},
                 as_customer: true
               )

      assert {:error, :not_found} =
               PhoenixKitCustomerSupport.create_comment(
                 ticket.uuid,
                 user_fixture().uuid,
                 %{content: "b"},
                 as_customer: true
               )

      {:ok, _} = PhoenixKitCustomerSupport.close_ticket(ticket, owner)

      assert {:error, :closed} =
               PhoenixKitCustomerSupport.create_comment(ticket.uuid, owner.uuid, %{content: "c"},
                 as_customer: true
               )

      # A staff comment on a closed ticket is still allowed.
      assert {:ok, _} =
               PhoenixKitCustomerSupport.create_comment(ticket.uuid, user_fixture().uuid, %{
                 content: "d"
               })

      assert ticket.uuid |> PhoenixKitCustomerSupport.list_public_comments() |> length() == 2
    end
  end

  describe "the unassigned filter" do
    test "leaves assigned tickets out" do
      user = user_fixture()
      staff = user_fixture()
      free = ticket_fixture(user)

      {:ok, taken} =
        PhoenixKitCustomerSupport.assign_ticket(ticket_fixture(user), staff.uuid, staff)

      for listed <- [
            PhoenixKitCustomerSupport.list_unassigned_tickets(user_uuid: user.uuid),
            PhoenixKitCustomerSupport.list_tickets(
              user_uuid: user.uuid,
              assigned_to_uuid: :unassigned
            )
          ] do
        uuids = Enum.map(listed, & &1.uuid)
        assert free.uuid in uuids
        refute taken.uuid in uuids
      end

      # nil stays "no filter".
      assert length(PhoenixKitCustomerSupport.list_tickets(user_uuid: user.uuid)) == 2
    end
  end

  describe "count_tickets/1" do
    test "counts what list_tickets/1 returns over all pages, with the same filters" do
      user = user_fixture()
      staff = user_fixture()
      for _ <- 1..3, do: ticket_fixture(user)
      refund = ticket_fixture(user, %{"title" => "Refund please"})
      {:ok, _} = PhoenixKitCustomerSupport.assign_ticket(refund, staff.uuid, staff)

      assert PhoenixKitCustomerSupport.count_tickets(user_uuid: user.uuid) == 4
      # Paging and preload options are ignored.
      assert PhoenixKitCustomerSupport.count_tickets(
               user_uuid: user.uuid,
               page: 2,
               per_page: 1,
               preload: [:user]
             ) == 4

      assert PhoenixKitCustomerSupport.count_tickets(user_uuid: user.uuid, search: "refund") == 1
      assert PhoenixKitCustomerSupport.count_tickets(user_uuid: user.uuid, status: "open") == 3

      assert PhoenixKitCustomerSupport.count_tickets(
               user_uuid: user.uuid,
               assigned_to_uuid: staff.uuid
             ) == 1

      assert PhoenixKitCustomerSupport.count_tickets(
               user_uuid: user.uuid,
               assigned_to_uuid: :unassigned
             ) == 3
    end
  end

  describe "rows that are already gone" do
    test "remove_attachment/2 answers not found instead of raising" do
      assert {:error, :not_found} =
               PhoenixKitCustomerSupport.remove_attachment(Ecto.UUID.generate())

      assert {:error, :not_found} = PhoenixKitCustomerSupport.remove_attachment("not-a-uuid")
    end

    test "remove_attachment/2 with :ticket_uuid leaves another ticket's attachment alone" do
      user = user_fixture()
      ticket = ticket_fixture(user)
      other = ticket_fixture(user)

      {:ok, %TicketAttachment{} = attachment} =
        PhoenixKitCustomerSupport.add_attachment_to_ticket(ticket.uuid, file_fixture(user).uuid)

      assert {:error, :not_found} =
               PhoenixKitCustomerSupport.remove_attachment(attachment.uuid,
                 ticket_uuid: other.uuid
               )

      assert {:ok, _} =
               PhoenixKitCustomerSupport.remove_attachment(attachment.uuid,
                 ticket_uuid: ticket.uuid
               )
    end

    test "get_ticket_comment/2 finds a comment only within its ticket" do
      user = user_fixture()
      ticket = ticket_fixture(user)
      other = ticket_fixture(user)

      {:ok, comment} =
        PhoenixKitCustomerSupport.create_comment(ticket.uuid, user.uuid, %{content: "Hello"})

      assert PhoenixKitCustomerSupport.get_ticket_comment(ticket.uuid, comment.uuid).uuid ==
               comment.uuid

      assert PhoenixKitCustomerSupport.get_ticket_comment(other.uuid, comment.uuid) == nil

      assert PhoenixKitCustomerSupport.get_ticket_comment(ticket.uuid, Ecto.UUID.generate()) ==
               nil

      assert PhoenixKitCustomerSupport.get_ticket_comment(ticket.uuid, "not-a-uuid") == nil
    end
  end

  defp errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, _opts} -> message end)
  end
end
