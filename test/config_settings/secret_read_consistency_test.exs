defmodule Bonfire.Common.SecretReadConsistencyTest do
  @moduledoc """
  A secret is read with `type: :secret` at every read site: a read without it gets the stored ciphertext. A module that reads one key both ways fails to compile. Across modules the registry's build reports it (`:secret_read_without_type`), which makes `mix bonfire.settings.gaps --strict` fail, as a compile error can only see one module.
  """
  # not async, as one test puts a registry in the global `persistent_term`
  use ExUnit.Case, async: false
  @moduletag :backend

  alias Bonfire.Common.ConfigSettingsRegistry

  defp compile!(name, body) do
    Code.compile_string("""
    defmodule #{name} do
      use Bonfire.Common.Settings
      use Bonfire.Common.Config

      #{body}
    end
    """)
  after
    # exists, as the code above was parsed
    module = String.to_existing_atom("Elixir." <> name)
    :code.purge(module)
    :code.delete(module)
  end

  describe "within one module" do
    test "a key read with and without type: :secret does not compile" do
      assert_raise CompileError, ~r/secret/, fn ->
        compile!("Bonfire.Common.SecretReadConsistencyTest.Mixed", """
        def with_type, do: Settings.get([:bonfire_common, :consistency_probe, :a], nil, type: :secret)
        def without_type, do: Settings.get([:bonfire_common, :consistency_probe, :a], nil)
        """)
      end
    end

    test "in the other order too, and for a Config read" do
      assert_raise CompileError, ~r/secret/, fn ->
        compile!("Bonfire.Common.SecretReadConsistencyTest.MixedReversed", """
        def without_type, do: Config.get([:bonfire_common, :consistency_probe, :b], nil)
        def with_type, do: Config.get([:bonfire_common, :consistency_probe, :b], nil, type: :secret)
        """)
      end
    end

    test "controls: the same type at every read, or different keys, compile" do
      assert [_ | _] =
               compile!("Bonfire.Common.SecretReadConsistencyTest.AllSecret", """
               def one, do: Settings.get([:bonfire_common, :consistency_probe, :c], nil, type: :secret)
               def two, do: Settings.get([:bonfire_common, :consistency_probe, :c], nil, type: :secret, scope: :instance)
               """)

      assert [_ | _] =
               compile!("Bonfire.Common.SecretReadConsistencyTest.NoneSecret", """
               def one, do: Settings.get([:bonfire_common, :consistency_probe, :d], nil)
               def two, do: Settings.get([:bonfire_common, :consistency_probe, :d], nil, scope: :instance)
               """)

      assert [_ | _] =
               compile!("Bonfire.Common.SecretReadConsistencyTest.DifferentKeys", """
               def one, do: Settings.get([:bonfire_common, :consistency_probe, :e], nil, type: :secret)
               def two, do: Settings.get([:bonfire_common, :consistency_probe, :f], nil)
               """)
    end
  end

  describe "across modules" do
    defmodule Secret do
      use Bonfire.Common.Settings

      def key,
        do: Settings.get([:bonfire_common, :consistency_probe, :g], nil, type: :secret)
    end

    defmodule Plain do
      use Bonfire.Common.Settings

      def key, do: Settings.get([:bonfire_common, :consistency_probe, :g], nil)
    end

    defmodule Other do
      use Bonfire.Common.Settings

      def key, do: Settings.get([:bonfire_common, :consistency_probe, :h], nil)
    end

    test "the registry's build reports a read without the type, and it is a strict warning" do
      data = ConfigSettingsRegistry.prepare_data_for_cache([{:test_app, [Secret, Plain, Other]}])

      assert [%{keys: [:bonfire_common, :consistency_probe, :g], at: at}] =
               Enum.filter(data.warnings, &(&1.kind == :secret_read_without_type))

      assert [%{module: Plain}] = at

      # `mix bonfire.settings.gaps --strict` fails on it
      original = ConfigSettingsRegistry.cached_data()
      :persistent_term.put(ConfigSettingsRegistry, data)
      on_exit(fn -> :persistent_term.put(ConfigSettingsRegistry, original) end)

      assert Enum.any?(
               ConfigSettingsRegistry.strict_warnings(),
               &(&1.kind == :secret_read_without_type)
             )
    end

    test "control: modules that all read the key with the type are not reported" do
      data = ConfigSettingsRegistry.prepare_data_for_cache([{:test_app, [Secret]}])

      assert [] == Enum.filter(data.warnings, &(&1.kind == :secret_read_without_type))
    end
  end
end
