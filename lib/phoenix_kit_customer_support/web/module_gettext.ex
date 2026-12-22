defmodule PhoenixKitCustomerSupport.Web.ModuleGettext do
  @moduledoc false
  # The admin ticket pages translate through core's backend (`use
  # PhoenixKitWeb, :live_view` imports core's `gettext/1`), which already
  # holds the generic words ("Status", "Actions", "Details" …). Strings only
  # this module uses live in its own catalogue: `cs_gettext/1,2` and
  # `cs_ngettext/3,4` reach `PhoenixKitCustomerSupport.Gettext` from those
  # templates and stay visible to `mix gettext.extract`.

  defmacro cs_gettext(msgid, bindings \\ Macro.escape(%{})) do
    quote do
      require Gettext.Macros

      Gettext.Macros.gettext_with_backend(
        PhoenixKitCustomerSupport.Gettext,
        unquote(msgid),
        unquote(bindings)
      )
    end
  end

  defmacro cs_ngettext(msgid, msgid_plural, n, bindings \\ Macro.escape(%{})) do
    quote do
      require Gettext.Macros

      Gettext.Macros.ngettext_with_backend(
        PhoenixKitCustomerSupport.Gettext,
        unquote(msgid),
        unquote(msgid_plural),
        unquote(n),
        unquote(bindings)
      )
    end
  end
end
