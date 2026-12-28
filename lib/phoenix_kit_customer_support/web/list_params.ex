defmodule PhoenixKitCustomerSupport.Web.ListParams do
  @moduledoc false
  # Reads what the ticket lists are built from: their URL and event params,
  # and the stored page size. The params are the visitor's to type and the
  # setting can hold anything, so nothing here raises: an unusable value falls
  # back to "no filter" / page 1 / the default size. (A page past the last one
  # is the list's to clamp: it knows the count.)

  alias PhoenixKit.Settings
  alias PhoenixKitCustomerSupport.Ticket

  @default_per_page 20
  # The largest size the settings page offers.
  @max_per_page 100

  @doc """
  Rows on a ticket list page, from the `customer_support_per_page` setting:
  #{@default_per_page} when it is unset, not a number, zero or negative, and never more
  than #{@max_per_page}.
  """
  def per_page do
    case Settings.get_integer_setting("customer_support_per_page", @default_per_page) do
      size when size > 0 -> min(size, @max_per_page)
      _ -> @default_per_page
    end
  end

  @doc "A page number of 1 or more; 1 for anything that is not one."
  def page(value) when is_integer(value), do: max(value, 1)

  def page(value) when is_binary(value) do
    case Integer.parse(value) do
      {page, ""} -> max(page, 1)
      _ -> 1
    end
  end

  def page(_), do: 1

  @doc "A known ticket status, or nil."
  def status(value) when is_binary(value), do: if(value in Ticket.statuses(), do: value)
  def status(_), do: nil

  @doc ~s(The assignee filter: "unassigned", a user UUID, or nil.)
  def assigned_to("unassigned"), do: "unassigned"

  def assigned_to(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  def assigned_to(_), do: nil

  @doc """
  A trimmed search string, or nil when blank. NUL bytes are dropped:
  PostgreSQL refuses them in text.
  """
  def search(value) when is_binary(value) do
    case value |> String.replace(<<0>>, "") |> String.trim() do
      "" -> nil
      search -> search
    end
  end

  def search(_), do: nil
end
