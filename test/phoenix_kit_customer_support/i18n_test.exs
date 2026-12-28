defmodule PhoenixKitCustomerSupport.I18nTest do
  @moduledoc """
  Smoke test for the per-module i18n wiring.

  Confirms that:
    * Every tab registered by `PhoenixKitCustomerSupport.admin_tabs/0`,
      `settings_tabs/0`, and `user_dashboard_tabs/0` carries
      `gettext_backend: PhoenixKitCustomerSupport.Gettext`.
    * Locale switching on the module's own backend produces translated
      labels for at least one well-known msgid (regression guard for
      the `priv/gettext/<locale>/LC_MESSAGES/default.po` shipping with
      the package).
    * Falls back to the raw msgid for an unknown locale.
  """

  use ExUnit.Case, async: false

  alias PhoenixKit.Dashboard.Tab
  alias PhoenixKitCustomerSupport
  alias PhoenixKitCustomerSupport.Gettext, as: CustomerSupportGettext

  setup do
    original = Gettext.get_locale(CustomerSupportGettext)
    on_exit(fn -> Gettext.put_locale(CustomerSupportGettext, original) end)
    :ok
  end

  describe "tab wiring" do
    test "every tab from every callback carries the module's own gettext backend" do
      tabs =
        PhoenixKitCustomerSupport.admin_tabs() ++
          PhoenixKitCustomerSupport.settings_tabs() ++
          PhoenixKitCustomerSupport.user_dashboard_tabs()

      # Sanity: catch a regression where a callback silently returns []
      # (which would make the for-loop a no-op and pass vacuously).
      assert length(tabs) >= 4,
             "expected at least 4 tabs across admin/settings/user_dashboard callbacks, got #{length(tabs)}"

      for tab <- tabs do
        assert tab.gettext_backend == CustomerSupportGettext,
               "Tab #{inspect(tab.id)} is missing or wrong gettext_backend " <>
                 "(got #{inspect(tab.gettext_backend)})"

        assert tab.gettext_domain == "default"
      end
    end
  end

  describe "the shipped catalogues" do
    test "ru and et translate every message, none of them fuzzy" do
      for locale <- ["ru", "et"] do
        po =
          Expo.PO.parse_file!(
            Application.app_dir(
              :phoenix_kit_customer_support,
              "priv/gettext/#{locale}/LC_MESSAGES/default.po"
            )
          )

        for message <- po.messages do
          texts =
            case message.msgstr do
              %{} = plurals -> Map.values(plurals)
              text -> [text]
            end

          assert Enum.all?(texts, &(IO.iodata_to_binary(&1) != "")),
                 "#{locale}: #{inspect(message.msgid)} is not translated"

          refute Expo.Message.has_flag?(message, "fuzzy"),
                 "#{locale}: #{inspect(message.msgid)} is fuzzy"
        end
      end
    end
  end

  describe "the Open status" do
    test "ru reads the status singular and the list heading plural" do
      Gettext.put_locale(CustomerSupportGettext, "ru")

      assert Gettext.pgettext(CustomerSupportGettext, "ticket status", "Open") == "Открыт"
      assert Gettext.gettext(CustomerSupportGettext, "Open") == "Открытые"
    end

    test "et has the status translated too" do
      Gettext.put_locale(CustomerSupportGettext, "et")
      assert Gettext.pgettext(CustomerSupportGettext, "ticket status", "Open") == "Avatud"
    end
  end

  describe "Tab.localized_label/1 against the module's catalogue" do
    test "ru locale resolves the parent 'Customer Support' tab to 'Поддержка клиентов'" do
      Gettext.put_locale(CustomerSupportGettext, "ru")

      parent =
        Enum.find(PhoenixKitCustomerSupport.admin_tabs(), &(&1.id == :admin_customer_support))

      assert Tab.localized_label(parent) == "Поддержка клиентов"
    end

    test "et locale resolves the parent 'Customer Support' tab to 'Klienditugi'" do
      Gettext.put_locale(CustomerSupportGettext, "et")

      parent =
        Enum.find(PhoenixKitCustomerSupport.admin_tabs(), &(&1.id == :admin_customer_support))

      assert Tab.localized_label(parent) == "Klienditugi"
    end

    test "unknown locale falls back to the raw msgid" do
      Gettext.put_locale(CustomerSupportGettext, "zz")

      parent =
        Enum.find(PhoenixKitCustomerSupport.admin_tabs(), &(&1.id == :admin_customer_support))

      assert Tab.localized_label(parent) == parent.label
    end
  end
end
