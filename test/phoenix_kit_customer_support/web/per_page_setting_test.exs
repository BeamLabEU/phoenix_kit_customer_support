defmodule PhoenixKitCustomerSupport.Web.PerPageSettingTest do
  use PhoenixKitCustomerSupport.LiveCase, async: false

  import Ecto.Query

  alias PhoenixKit.Settings

  @key "customer_support_per_page"

  # One more than the largest page the settings page offers, so a page of
  # every size under test is told apart from "everything".
  @tickets 101

  # {what is stored, rows a page then holds}
  @unusable [
    {"", 20},
    {"abc", 20},
    {"0", 20},
    {"-5", 20},
    {"99999999999999999999", 100}
  ]

  # Read as before: a usable number is used as it is.
  @usable [{"10", 10}, {"20", 20}, {"25", 25}, {"50", 50}, {"100", 100}]

  setup %{conn: conn} do
    {:ok, _} = Settings.update_boolean_setting("customer_support_enabled", true)

    n = System.unique_integer([:positive])

    me =
      Repo.insert!(%PhoenixKit.Users.Auth.User{
        email: "person#{n}@example.com",
        username: "person_#{n}",
        hashed_password: "$2b$12$notarealhashjustenoughtosatisfythecolumn",
        is_active: true
      })

    {:ok, conn: Plug.Test.init_test_session(conn, %{"test_user_uuid" => me.uuid}), me: me}
  end

  # Written past the settings API, which the value can also bypass in a host
  # (SQL, a seed, a restored dump) and which would not keep an empty string.
  defp store(value) do
    {:ok, _} = Settings.update_setting(@key, "20")

    {1, _} =
      Repo.update_all(from(s in PhoenixKit.Settings.Setting, where: s.key == @key),
        set: [value: value]
      )
  end

  defp tickets(user) do
    for n <- 1..@tickets do
      title = "Row #{n} end"

      {:ok, _} =
        PhoenixKitCustomerSupport.create_ticket(user.uuid, %{
          "title" => title,
          "description" => "Body"
        })

      title
    end
  end

  defp rows_shown(html, titles), do: Enum.count(titles, &String.contains?(html, &1))

  for {name, path} <- [
        {"the staff ticket list", "/admin/customer-support/tickets"},
        {"My Tickets", "/dashboard/customer-support/tickets"}
      ] do
    describe name do
      test "keeps the stored page size when it is usable", %{conn: conn, me: me} do
        titles = tickets(me)

        for {stored, rows} <- @usable do
          store(stored)
          {:ok, _view, html} = live(conn, unquote(path))
          assert rows_shown(html, titles) == rows, "stored #{inspect(stored)}"
        end
      end

      for {stored, rows} <- @unusable do
        test "shows #{rows} rows when #{inspect(stored)} is stored", %{conn: conn, me: me} do
          titles = tickets(me)
          store(unquote(stored))

          {:ok, _view, html} = live(conn, unquote(path))

          assert rows_shown(html, titles) == unquote(rows)
        end
      end

      test "shows the first page for a page number below 1", %{conn: conn, me: me} do
        titles = tickets(me)
        store("10")
        {:ok, _view, first} = live(conn, unquote(path))
        first_page = Enum.filter(titles, &String.contains?(first, &1))

        for page <- ["", "0", "-5"] do
          {:ok, _view, html} = live(conn, "#{unquote(path)}?page=#{page}")

          assert Enum.filter(titles, &String.contains?(html, &1)) == first_page,
                 "page=#{inspect(page)}"
        end
      end
    end
  end

  describe "the settings page" do
    for {stored, rows} <- @usable ++ @unusable do
      test "selects #{rows} when #{inspect(stored)} is stored", %{conn: conn} do
        store(unquote(stored))

        {:ok, view, _html} = live(conn, "/admin/settings/customer-support")

        # A size the page does not offer by itself (25) is listed too: the
        # browser would otherwise show the first option as the current one,
        # and choosing that one would send nothing.
        assert has_element?(
                 view,
                 "select[name='per_page'] option[value='#{unquote(rows)}'][selected]"
               )
      end
    end

    # A browser sends `phx-change` for a control only from inside a form
    # ("form events require the input to be inside a form"), so the test goes
    # through the form, not through the select.
    test "saves the chosen size through its form", %{conn: conn} do
      store("abc")
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")

      view
      |> form("#per-page-form", %{"per_page" => "50"})
      |> render_change()

      assert Settings.get_setting(@key) == "50"
      assert has_element?(view, "#flash-info")
      assert has_element?(view, "select[name='per_page'] option[value='50'][selected]")
    end

    test "carries the size it shows and names its own recovery event", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
      form = "#per-page-form[phx-auto-recover='recover_per_page']"

      assert has_element?(view, "#{form} input[type='hidden'][name='shown'][value='20']")
    end

    # After a lost connection the browser sends the form back as it held it.
    test "does not write a size nobody chose again over a newer one", %{conn: conn} do
      store("50")

      for params <- [%{"shown" => "20", "per_page" => "20"}, %{"per_page" => "20"}] do
        {:ok, view, _html} = live(conn, "/admin/settings/customer-support")
        render_hook(view, "recover_per_page", params)

        assert Settings.get_setting(@key) == "50"
        refute has_element?(view, "#flash-info")
        refute has_element?(view, "#flash-error")
      end
    end

    test "draws the size list anew after a recovery that writes nothing", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")

      render_hook(view, "recover_per_page", %{"shown" => "20", "per_page" => "20"})

      assert [_, id] = Regex.run(~r/id="(per-page\d+)"/, render(view))
      assert has_element?(view, "label[for='#{id}']")
    end

    test "saves a size chosen while disconnected", %{conn: conn} do
      store("20")
      {:ok, view, _html} = live(conn, "/admin/settings/customer-support")

      render_hook(view, "recover_per_page", %{"shown" => "20", "per_page" => "50"})

      assert Settings.get_setting(@key) == "50"
      assert has_element?(view, "#flash-info")
    end
  end

  test "a site that never chose a size gets 20 rows", %{conn: conn, me: me} do
    titles = tickets(me)

    {:ok, _view, html} = live(conn, "/admin/customer-support/tickets")

    assert rows_shown(html, titles) == 20
  end
end
