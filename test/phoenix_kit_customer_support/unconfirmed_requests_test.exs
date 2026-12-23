defmodule PhoenixKitCustomerSupport.UnconfirmedRequestsTest do
  # Settings are global: not async.
  use PhoenixKitCustomerSupport.DataCase, async: false

  alias PhoenixKit.Settings
  alias PhoenixKitCustomerSupport.GuestRequests
  alias PhoenixKitCustomerSupport.Ticket
  alias PhoenixKitCustomerSupport.UnconfirmedRequests
  alias PhoenixKitCustomerSupport.Workers.UnconfirmedCleanupWorker

  setup do
    {:ok, _} = Settings.update_boolean_setting("customer_support_enabled", true)
    {:ok, _} = Settings.update_boolean_setting(GuestRequests.setting_key(), true)
    :ok
  end

  defp user do
    n = System.unique_integer([:positive])

    Repo.insert!(%PhoenixKit.Users.Auth.User{
      email: "user#{n}@example.com",
      username: "user_#{n}",
      hashed_password: "$2b$12$notarealhashjustenoughtosatisfythecolumn",
      is_active: true
    })
  end

  defp guest_request(age_days \\ 0) do
    n = System.unique_integer([:positive])

    {:ok, ticket} =
      GuestRequests.submit(%{
        "guest_name" => "Guest #{n}",
        "guest_email" => "g#{n}@example.com",
        "title" => "Help #{n}",
        "description" => "Details"
      })

    age(ticket, age_days)
  end

  defp age(ticket, 0), do: ticket

  defp age(ticket, days) do
    at = DateTime.utc_now() |> DateTime.add(-days * 86_400, :second) |> DateTime.truncate(:second)
    Repo.update_all(from(t in Ticket, where: t.uuid == ^ticket.uuid), set: [inserted_at: at])
    Repo.get!(Ticket, ticket.uuid)
  end

  defp confirmed_guest_request(age_days) do
    {:ok, ticket} = GuestRequests.verify(guest_request())
    age(ticket, age_days)
  end

  defp account_ticket(age_days) do
    {:ok, ticket} =
      PhoenixKitCustomerSupport.create_ticket(user().uuid, %{
        "title" => "Account ticket",
        "description" => "From an account"
      })

    age(ticket, age_days)
  end

  defp exists?(ticket), do: Repo.get(Ticket, ticket.uuid) != nil

  describe "listing" do
    test "lists and counts only unconfirmed guest requests, apart from the normal lists" do
      unconfirmed = guest_request()
      confirmed = confirmed_guest_request(0)
      account = account_ticket(0)

      assert [%Ticket{uuid: uuid}] = UnconfirmedRequests.list()
      assert uuid == unconfirmed.uuid
      assert UnconfirmedRequests.count() == 1

      normal = PhoenixKitCustomerSupport.list_tickets() |> Enum.map(& &1.uuid)
      assert confirmed.uuid in normal
      assert account.uuid in normal
      refute unconfirmed.uuid in normal
    end

    test "searches by guest email" do
      ticket = guest_request()
      _other = guest_request()

      assert [%Ticket{uuid: uuid}] = UnconfirmedRequests.list(search: ticket.guest_email)
      assert uuid == ticket.uuid
      assert UnconfirmedRequests.count(search: ticket.guest_email) == 1
    end
  end

  describe "confirm/2" do
    test "stamps guest_verified_at, moves it to the normal list and logs the actor" do
      staff = user()
      ticket = guest_request()

      assert {:ok, %Ticket{guest_verified_at: %DateTime{}}} =
               UnconfirmedRequests.confirm(ticket, actor_uuid: staff.uuid)

      assert UnconfirmedRequests.count() == 0
      assert ticket.uuid in Enum.map(PhoenixKitCustomerSupport.list_tickets(), & &1.uuid)

      assert Repo.one(
               from(e in PhoenixKit.Activity.Entry,
                 where:
                   e.action == "customer_support.guest_request_confirmed" and
                     e.resource_uuid == ^ticket.uuid and e.actor_uuid == ^staff.uuid,
                 select: count()
               )
             ) == 1
    end

    test "refuses a confirmed or account ticket" do
      assert {:error, :not_unconfirmed} =
               UnconfirmedRequests.confirm(confirmed_guest_request(0))

      assert {:error, :not_unconfirmed} = UnconfirmedRequests.confirm(account_ticket(0))
      assert {:error, :not_unconfirmed} = UnconfirmedRequests.confirm("not-a-uuid")
      assert {:error, :not_unconfirmed} = UnconfirmedRequests.delete(123)
    end
  end

  describe "delete/2" do
    test "deletes an unconfirmed request and logs it without personal data" do
      staff = user()
      ticket = guest_request()

      assert {:ok, _} = UnconfirmedRequests.delete(ticket.uuid, actor_uuid: staff.uuid)
      refute exists?(ticket)

      entry =
        Repo.one!(
          from(e in PhoenixKit.Activity.Entry,
            where:
              e.action == "customer_support.guest_request_deleted" and
                e.resource_uuid == ^ticket.uuid
          )
        )

      assert entry.actor_uuid == staff.uuid
      refute inspect(entry.metadata) =~ ticket.guest_email
    end

    test "never deletes a confirmed or account ticket" do
      confirmed = confirmed_guest_request(0)
      account = account_ticket(0)

      assert {:error, :not_unconfirmed} = UnconfirmedRequests.delete(confirmed)
      assert {:error, :not_unconfirmed} = UnconfirmedRequests.delete(account)
      assert exists?(confirmed)
      assert exists?(account)
    end
  end

  describe "automatic cleanup" do
    test "is off by default and deletes nothing" do
      old = guest_request(400)

      refute UnconfirmedRequests.cleanup_enabled?()
      assert UnconfirmedRequests.cleanup_days() == 90
      assert {:ok, 0} = UnconfirmedRequests.run_cleanup()
      assert :ok = perform_job(%{})
      assert exists?(old)
    end

    test "when on, deletes only unconfirmed guest requests older than the period" do
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), true)
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "60")

      old_unconfirmed = guest_request(61)
      new_unconfirmed = guest_request(59)
      old_confirmed = confirmed_guest_request(400)
      old_account = account_ticket(400)

      assert :ok = perform_job(%{})

      refute exists?(old_unconfirmed)
      assert exists?(new_unconfirmed)
      assert exists?(old_confirmed)
      assert exists?(old_account)

      # The cached setting outlives the sandbox: leave it off for other tests.
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), false)
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "90")
    end

    test "does nothing while the module is disabled" do
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), true)
      old = guest_request(400)
      {:ok, _} = Settings.update_boolean_setting("customer_support_enabled", false)

      assert {:ok, 0} = UnconfirmedRequests.run_cleanup()
      assert exists?(old)

      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), false)
    end

    test "never uses fewer than 30 days" do
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "1")
      assert UnconfirmedRequests.cleanup_days() == 30

      recent = guest_request(10)
      assert {:ok, 0} = UnconfirmedRequests.purge_older_than(1)
      assert exists?(recent)

      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "90")
    end

    test "is declared as a daily cron in the default queue" do
      assert [{"30 3 * * *", UnconfirmedCleanupWorker}] = PhoenixKitCustomerSupport.oban_crons()
      assert UnconfirmedCleanupWorker.__opts__()[:queue] == :default
    end
  end

  defp perform_job(args), do: UnconfirmedCleanupWorker.perform(%Oban.Job{args: args})
end
