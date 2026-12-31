defmodule PhoenixKitCustomerSupport.UnconfirmedRequestsTest do
  # Settings are global: not async.
  use PhoenixKitCustomerSupport.DataCase, async: false

  import PhoenixKitCustomerSupport.Test.FileFixture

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

  # The settings cache, which the suite does not start.
  defp start_settings_cache do
    start_supervised!(%{id: :registry, start: {PhoenixKit.Cache.Registry, :start_link, []}})

    start_supervised!(%{
      id: :cache,
      start: {PhoenixKit.Cache, :start_link, [[name: :settings]]}
    })
  end

  # Straight to the row, which must be there: nothing tells the cache, so it
  # keeps what it holds.
  defp store_behind_the_cache(key, value) do
    {1, _} =
      Repo.update_all(from(s in PhoenixKit.Settings.Setting, where: s.key == ^key),
        set: [value: value]
      )
  end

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

    test "pages requests created in the same second in one stable order" do
      uuids = for _ <- 1..5, do: guest_request().uuid
      at = DateTime.utc_now() |> DateTime.truncate(:second)
      Repo.update_all(from(t in Ticket, where: t.uuid in ^uuids), set: [inserted_at: at])

      paged =
        Enum.flat_map(1..3, fn page ->
          UnconfirmedRequests.list(page: page, per_page: 2) |> Enum.map(& &1.uuid)
        end)

      # Exact order (uuid descending), so it cannot pass by luck of heap order.
      assert paged == Enum.sort(uuids, :desc)
    end
  end

  describe "confirm/2" do
    test "stamps guest_verified_at, moves it to the normal list and logs the actor" do
      staff = user()
      ticket = guest_request()

      assert {:ok, %Ticket{guest_verified_at: %DateTime{}}} =
               UnconfirmedRequests.confirm(ticket, actor_uuid: staff.uuid)

      # Recorded as a staff confirmation, beside the keys already there.
      metadata = Repo.get!(Ticket, ticket.uuid).metadata
      assert metadata["guest_confirmed_by"] == "staff"
      assert metadata["guest_confirmed_by_uuid"] == staff.uuid
      assert metadata["guest_locale"] == ticket.metadata["guest_locale"]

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

      dump = inspect(Map.from_struct(entry), limit: :infinity, printable_limit: :infinity)
      refute dump =~ ticket.guest_email
      refute dump =~ ticket.guest_name
      refute dump =~ ticket.title
    end

    test "announces the delete to staff pages" do
      ticket = guest_request()
      PhoenixKitCustomerSupport.Events.subscribe_to_all()

      {:ok, _} = UnconfirmedRequests.delete(ticket)

      assert_receive {:ticket_deleted, %Ticket{uuid: uuid}} when uuid == ticket.uuid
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

      assert [%{mode: "auto", metadata: %{"count" => 1, "older_than_days" => 60}}] =
               Repo.all(
                 from(e in PhoenixKit.Activity.Entry,
                   where: e.action == "customer_support.guest_requests_purged"
                 )
               )

      # The cached setting outlives the sandbox: leave it off for other tests.
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), false)
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "90")
    end

    test "a run that deletes something tells staff pages once; an empty run says nothing" do
      PhoenixKitCustomerSupport.Events.subscribe_to_all()
      _old = guest_request(400)
      _other = guest_request(400)
      # The two submissions announced themselves.
      assert_receive :unconfirmed_changed
      assert_receive :unconfirmed_changed

      assert {:ok, 2} = UnconfirmedRequests.purge_older_than(90)
      assert_receive :unconfirmed_changed
      refute_receive :unconfirmed_changed, 50

      assert {:ok, 0} = UnconfirmedRequests.purge_older_than(90)
      refute_receive :unconfirmed_changed, 50
    end

    test "keeps an old unconfirmed request that staff worked on" do
      staff = user()
      untouched = guest_request(400)
      assigned = guest_request(400)
      in_progress = guest_request(400)
      noted = guest_request(400)
      replied = guest_request(400)
      with_file = guest_request(400)

      {:ok, _} =
        PhoenixKitCustomerSupport.add_attachment_to_ticket(
          with_file.uuid,
          file_fixture(staff).uuid
        )

      Repo.update_all(from(t in Ticket, where: t.uuid == ^assigned.uuid),
        set: [assigned_to_uuid: staff.uuid]
      )

      Repo.update_all(from(t in Ticket, where: t.uuid == ^in_progress.uuid),
        set: [status: "in_progress"]
      )

      {:ok, _} =
        PhoenixKitCustomerSupport.create_internal_note(noted.uuid, staff.uuid, %{content: "note"})

      {:ok, _} =
        PhoenixKitCustomerSupport.create_comment(replied.uuid, staff.uuid, %{content: "reply"})

      assert {:ok, 1} = UnconfirmedRequests.purge_older_than(60)

      refute exists?(untouched)
      assert exists?(assigned)
      assert exists?(in_progress)
      assert exists?(noted)
      assert exists?(replied)
      assert exists?(with_file)
    end

    test "never deletes a request whose emailed link can still be valid" do
      Application.put_env(:phoenix_kit_customer_support, :guest_link_max_age, 100 * 86_400)

      on_exit(fn ->
        Application.delete_env(:phoenix_kit_customer_support, :guest_link_max_age)
      end)

      link_still_valid = guest_request(61)
      link_expired = guest_request(101)

      assert {:ok, 1} = UnconfirmedRequests.purge_older_than(60)

      assert exists?(link_still_valid)
      refute exists?(link_expired)

      assert [%{metadata: %{"older_than_days" => 100}}] =
               Repo.all(
                 from(e in PhoenixKit.Activity.Entry,
                   where: e.action == "customer_support.guest_requests_purged"
                 )
               )
    end

    test "no stored period, or an empty one, means 90 days" do
      assert UnconfirmedRequests.cleanup_days() == 90

      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "60")
      store_behind_the_cache(UnconfirmedRequests.cleanup_days_key(), "")
      assert UnconfirmedRequests.cleanup_days() == 90
    end

    test "a stored period that is not a whole number deletes nothing" do
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), true)
      old = guest_request(400)

      for value <- ["365 days", "3.5", "30abc", "abc"] do
        {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), value)

        log =
          ExUnit.CaptureLog.capture_log(fn ->
            assert {:ok, 0} = UnconfirmedRequests.run_cleanup()
          end)

        assert exists?(old), "stored #{inspect(value)}"
        assert log =~ "cleanup skipped"
        assert UnconfirmedRequests.cleanup_period() == {:invalid, value}
        # Still a number for whoever only shows it.
        assert UnconfirmedRequests.cleanup_days() == 90
      end

      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "90")
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), false)
    end

    test "a stored period too large to compute with is capped" do
      {:ok, _} =
        Settings.update_setting(
          UnconfirmedRequests.cleanup_days_key(),
          "100000000000000000000"
        )

      old = guest_request(400)

      days = UnconfirmedRequests.cleanup_days()
      assert days == 36_500

      # Only after the assert: with the stored number itself the date
      # arithmetic of the purge does not come back.
      assert {:ok, 0} = UnconfirmedRequests.purge_older_than(days)
      assert exists?(old)

      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "90")
    end

    test "the run reads the period from the database, not from a cache that lags behind" do
      start_settings_cache()
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), true)
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "30")
      kept = guest_request(100)
      assert UnconfirmedRequests.cleanup_days() == 30

      # A longer period set on another node, or by a script.
      store_behind_the_cache(UnconfirmedRequests.cleanup_days_key(), "365")
      assert UnconfirmedRequests.cleanup_days() == 30

      assert {:ok, 0} = UnconfirmedRequests.run_cleanup()
      assert exists?(kept)
    end

    for key <- [
          "customer_support_enabled",
          "customer_support_unconfirmed_cleanup_enabled"
        ] do
      test "a run does nothing when #{key} is off in the database and on in the cache" do
        start_settings_cache()

        {:ok, _} =
          Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), true)

        old = guest_request(400)
        assert PhoenixKitCustomerSupport.enabled?()
        assert UnconfirmedRequests.cleanup_enabled?()

        # Switched off on another node, or by a script.
        store_behind_the_cache(unquote(key), "false")
        assert PhoenixKitCustomerSupport.enabled?()
        assert UnconfirmedRequests.cleanup_enabled?()

        assert {:ok, 0} = UnconfirmedRequests.run_cleanup()
        assert exists?(old)
      end
    end

    test "a stored period that cannot be read skips the run instead of assuming 90 days" do
      # With the cache the two switches can be read while the period cannot.
      start_settings_cache()
      {:ok, _} = Settings.update_boolean_setting(UnconfirmedRequests.cleanup_enabled_key(), true)
      {:ok, _} = Settings.update_setting(UnconfirmedRequests.cleanup_days_key(), "365")
      kept = guest_request(100)

      assert PhoenixKitCustomerSupport.enabled?()
      assert UnconfirmedRequests.cleanup_enabled?()
      # Rolled back with the test's transaction.
      Repo.query!("ALTER TABLE phoenix_kit_settings RENAME TO phoenix_kit_settings_away")

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:ok, 0} = UnconfirmedRequests.run_cleanup()
        end)

      assert exists?(kept)
      assert log =~ "cleanup skipped"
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

      # An Oban schema older than version 14 has no `suspended` state: a unique
      # check that names it fails the insert, and that minute's cron with it.
      states = UnconfirmedCleanupWorker.new(%{}).changes.unique.states
      refute Enum.any?(states, &(to_string(&1) == "suspended"))

      assert Enum.sort(Enum.map(states, &to_string/1)) ==
               ~w(available completed executing retryable scheduled)
    end
  end

  defp perform_job(args), do: UnconfirmedCleanupWorker.perform(%Oban.Job{args: args})
end
