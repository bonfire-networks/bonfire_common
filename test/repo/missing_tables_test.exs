defmodule Bonfire.Common.Repo.MissingTablesTest do
  @moduledoc "Finding the schemas whose table is missing from the database, and disabling them with their linked modules."
  use Bonfire.Common.DataCase, async: false
  @moduletag :backend

  alias Bonfire.Common.Repo.MissingTables

  defmodule MissingTableSchema do
    use Ecto.Schema

    @primary_key {:id, :binary_id, autogenerate: true}
    schema "bonfire_test_no_such_table" do
      field(:name, :string)
    end
  end

  alias Bonfire.Common.Config
  require Config
  import Bonfire.Common.Extend, only: [module_enabled?: 1]

  test "modules_to_disable/1 includes the schema and the context that names it, and disables nothing" do
    modules = MissingTables.modules_to_disable([Bonfire.Data.Identity.User])

    assert Bonfire.Data.Identity.User in modules
    assert Bonfire.Me.Users in modules
    assert module_enabled?(Bonfire.Me.Users)
  end

  defp clean_up_after_run do
    on_exit(fn ->
      [otp_app | keys] = Config.keys_tree([MissingTableSchema, :modularity])
      Config.delete(keys, otp_app)
      MissingTables.record_missing([])
    end)
  end

  test "run/1 reports a missing table with err (raises in test env), naming the table" do
    clean_up_after_run()

    assert_raise RuntimeError, ~r/bonfire_test_no_such_table/, fn ->
      MissingTables.run([MissingTableSchema])
    end

    # the module is disabled and the set recorded even though the report raised
    refute module_enabled?(MissingTableSchema)
    assert MissingTables.missing_schemas() == [MissingTableSchema]
  end

  test "run/2 disables the missing schema and records it in the missing set" do
    clean_up_after_run()

    assert MissingTables.missing_schemas() == []

    MissingTables.run([Bonfire.Data.Identity.User, MissingTableSchema], skip_err: true)

    refute module_enabled?(MissingTableSchema)
    assert module_enabled?(Bonfire.Data.Identity.User)
    assert MissingTables.missing_schemas() == [MissingTableSchema]
  end

  defmodule OtherMissingTableSchema do
    use Ecto.Schema

    @primary_key {:id, :binary_id, autogenerate: true}
    schema "bonfire_test_no_such_table_either" do
      field(:name, :string)
    end
  end

  defp clean_up_other do
    on_exit(fn ->
      [otp_app | keys] = Config.keys_tree([OtherMissingTableSchema, :modularity])
      Config.delete(keys, otp_app)
    end)
  end

  test "run/2 disables and records every missing schema, then raises once naming all the tables" do
    clean_up_after_run()
    clean_up_other()

    error =
      assert_raise RuntimeError, fn ->
        MissingTables.run([MissingTableSchema, OtherMissingTableSchema])
      end

    assert error.message =~ "bonfire_test_no_such_table"
    assert error.message =~ "bonfire_test_no_such_table_either"

    refute module_enabled?(MissingTableSchema)
    refute module_enabled?(OtherMissingTableSchema)

    assert Enum.sort(MissingTables.missing_schemas()) ==
             Enum.sort([MissingTableSchema, OtherMissingTableSchema])
  end

  test "run/2 skips a schema already disabled by config: not recorded, no report" do
    clean_up_after_run()

    [otp_app | keys] = Config.keys_tree([MissingTableSchema, :modularity])
    Process.put([otp_app | keys], :disabled)

    assert :ok = MissingTables.run([MissingTableSchema])
    assert MissingTables.missing_schemas() == []
  end

  test "run/2 reports a schema listed in expected_missing with info: disabled and recorded, no raise" do
    clean_up_after_run()

    Process.put([:bonfire_common, MissingTables, :expected_missing], [MissingTableSchema])
    on_exit(fn -> Process.delete([:bonfire_common, MissingTables, :expected_missing]) end)

    MissingTables.run([MissingTableSchema])

    refute module_enabled?(MissingTableSchema)
    assert MissingTables.missing_schemas() == [MissingTableSchema]
  end

  defp clean_up_extension do
    on_exit(fn ->
      [otp_app | keys] = Config.keys_tree([:bonfire_test_extension, :modularity])
      Config.delete(keys, otp_app)
    end)
  end

  test "run/2 disables an extension whose required schema is missing, and names it in the report" do
    clean_up_after_run()
    clean_up_extension()

    Process.put([:bonfire_common, MissingTables, :required_schemas],
      bonfire_test_extension: [MissingTableSchema]
    )

    assert_raise RuntimeError, ~r/:bonfire_test_extension/, fn ->
      MissingTables.run([MissingTableSchema])
    end

    assert Config.get([:bonfire_test_extension, :modularity]) == :disabled
  end

  test "run/2 leaves an extension on when the missing schema is not one it requires" do
    clean_up_after_run()
    clean_up_other()
    clean_up_extension()

    Process.put([:bonfire_common, MissingTables, :required_schemas],
      bonfire_test_extension: [MissingTableSchema]
    )

    MissingTables.run([OtherMissingTableSchema], skip_err: true)

    refute module_enabled?(OtherMissingTableSchema)
    assert Config.get([:bonfire_test_extension, :modularity]) == nil
  end

  test "missing/1 returns only the schemas whose table does not exist" do
    assert MissingTables.missing([Bonfire.Data.Identity.User, MissingTableSchema]) == [
             MissingTableSchema
           ]
  end
end
