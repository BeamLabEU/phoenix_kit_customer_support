defmodule PhoenixKitCustomerSupport.MigrationsVersionTest do
  @moduledoc """
  How the chain reads its installed version, through core's
  `PhoenixKit.Migrations.ModuleChain`: a missing table, each marker form, and a
  table without a marker. These are the answers the module's own reader gave
  before it moved to core, so an installed site reads the same version. The one
  answer that changed: a catalog that cannot be read raises, where it was 0.
  """
  use PhoenixKitCustomerSupport.DataCase, async: false

  alias PhoenixKit.Migrations.ModuleChain
  alias PhoenixKit.Migrations.Modules
  alias PhoenixKitCustomerSupport.Migrations, as: Chain
  alias PhoenixKitCustomerSupport.Test.Repo, as: VersionRepo

  @moduletag :integration

  @prefix "pk_mc_version_test"
  @table "phoenix_kit_tickets"

  defmodule FailingRepo do
    @moduledoc false
    def query(_sql, _params, _opts),
      do: {:error, %DBConnection.ConnectionError{message: "down"}}
  end

  setup do
    VersionRepo.query!("CREATE SCHEMA #{@prefix}")
    :ok
  end

  defp create_version_table(comment) do
    VersionRepo.query!("CREATE TABLE #{@prefix}.#{@table} (id integer)")

    if comment do
      VersionRepo.query!("COMMENT ON TABLE #{@prefix}.#{@table} IS '#{comment}'")
    end
  end

  test "a schema without the version table reads 0" do
    assert Chain.migrated_version_runtime(prefix: @prefix) == 0
    assert Chain.migrated_version_runtime(%{prefix: @prefix}) == 0
  end

  for {comment, expected} <- [
        {nil, 0},
        {"pkcs_schema:2", 2},
        {"pkcs_schema:0", 0},
        {"pkcs_schema:-1", 0},
        {"pkcs_schema:2 ", 0},
        {"2", 0},
        {"not a version", 0}
      ] do
    test "a version table commented #{inspect(comment)} reads #{expected}" do
      create_version_table(unquote(comment))
      assert Chain.migrated_version_runtime(prefix: @prefix) == unquote(expected)
    end
  end

  test "the test database's own install reads the current version" do
    assert Chain.migrated_version_runtime() == Chain.current_version()
  end

  test "an invalid prefix raises instead of reading 0" do
    assert_raise ArgumentError, fn -> Chain.migrated_version_runtime(prefix: "bad prefix") end
  end

  test "an unreadable catalog raises instead of reading 0" do
    use_failing_repo()

    assert_raise ModuleChain.UnreadableError, fn -> Chain.migrated_version_runtime() end
  end

  test "core reports an unreadable chain as an error and does not migrate it" do
    use_failing_repo()
    entries = Modules.list(prefix: "public")

    assert %{status: :error} = Enum.find(entries, &(&1.migration_module == Chain))
    refute Enum.any?(Modules.pending(entries), &(&1.migration_module == Chain))
  end

  defp use_failing_repo do
    repo = Application.fetch_env!(:phoenix_kit, :repo)
    Application.put_env(:phoenix_kit, :repo, FailingRepo)
    on_exit(fn -> Application.put_env(:phoenix_kit, :repo, repo) end)
  end
end
