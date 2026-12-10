if Code.ensure_loaded?(Bonfire.UI.Common) do
  defmodule Bonfire.Common.ConfigSettingsRegistryTest do
    # not async: `setup_all` swaps the global registry for one built from these modules, which any other test writing settings at the same time would read
    use ExUnit.Case, async: false

    # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies, so without it this also runs in the federation job catch-all
    @moduletag :backend
    import Untangle
    use Bonfire.Common.Utils

    alias Bonfire.Common.ConfigSettingsRegistry
    alias Bonfire.Common.Config

    # Define test modules using actual registration mechanism
    defmodule TestConfigModule do
      use Bonfire.Common.Config

      # Define config keys with different patterns

      Config.get(:js_config, %{})

      def testing do
        Config.get(:untangle, nil)

        Config.get([:bonfire_common, :max_user_images_file_size], 5)

        Config.get([:instance, :allowed_post_formats], [
          "text/plain",
          "text/markdown",
          "text/html"
        ])

        Config.get([__MODULE__, :can_reboost_after], false)

        Config.get([:bonfire_common, :test_product_default], 10 * 1024 * 1024)
      end

      def testing_product(factor) do
        Config.get([:bonfire_common, :test_product_of_variable], factor * 2)
      end
    end

    defmodule AnotherTestConfigModule do
      use Bonfire.Common.Config

      # Define config keys, including a duplicate of 'untangle' to test merging
      def testing do
        Config.get(:untangle, nil)

        Config.get(:thread_default_max_depth, 3)
      end
    end

    defmodule TestSettingsModule do
      use Bonfire.Common.Settings
      use Bonfire.Common.Localise
      import TestConfigModule
      import Bonfire.Common.Utils
      import Bonfire.UI.Common
      alias Bonfire.Common.DatesTimes

      def testing do
        scope = nil
        socket = nil

        # Define settings keys with different options
        Settings.get([Bonfire.UI.Common.LogoLive, :only_logo], false,
          context: %{__context__: nil},
          scope: scope
        )

        Settings.get([:ui, :date_time_format], :relative,
          context: assigns(socket),
          name: l("Date format"),
          description: l("How to display the date/time of activities"),
          type: :select,
          options: Keyword.merge([relative: l("Relative")], DatesTimes.available_formats())
        )

        Settings.get([:ui, :theme, :instance_theme], "dark", current_user(%{}))
      end
    end

    defmodule TestVariableKeyModule do
      use Bonfire.Common.Settings

      @settings_key :attr_keyed_setting
      @settings_path [:ui, :attr_path]

      # reads settings at keys only known at runtime, next to reads at literal and module-attribute keys
      def testing(keys) do
        Settings.get([:ui, :literal_key_beside_variable], 1)
        Settings.get([@settings_key, :modularity], 1)
        Settings.get(@settings_path ++ [:dismissed], 1)

        keys |> Settings.get([], scope: :instance)
      end
    end

    defmodule TestRuntimeScopeModule do
      use Bonfire.Common.Settings

      # reads whose scope is only known at runtime: from an argument, and from a capture's argument
      def testing(mode, scope) do
        Settings.get([:ui, :scope_from_variable], 1,
          scope: if(mode == :settings, do: :user, else: :instance)
        )

        scope |> then(&Settings.get([:ui, :scope_from_capture], 1, scope: &1))
      end
    end

    setup_all do
      # rebuild from these modules even when an earlier test already built the registry from the whole app (any `Settings.set` does, to know which keys are secret), and put the whole app's back after
      ConfigSettingsRegistry.populate(test_modules())
      on_exit(fn -> ConfigSettingsRegistry.populate() end)
      :ok
    end

    describe "registration mechanism" do
      test "config modules should have bonfire_config_keys function" do
        assert function_exported?(TestConfigModule, :__bonfire_config_keys__, 0)
        assert function_exported?(AnotherTestConfigModule, :__bonfire_config_keys__, 0)
        assert function_exported?(TestSettingsModule, :__bonfire_config_keys__, 0)
        assert TestConfigModule.__bonfire_config_keys__() != []
      end

      test "config registration should store correct type, keys and defaults" do
        config_keys =
          TestConfigModule.__bonfire_config_keys__()
          |> debug("keys")

        # Verify all are registered as config type
        assert Enum.all?(config_keys, fn entry -> entry.type == :config end)

        # Find specific keys and verify their values

        assert files_key =
                 Enum.find(config_keys, fn entry ->
                   entry.keys == [:bonfire_common, :max_user_images_file_size]
                 end)

        assert files_key.default == 5

        assert formats_key =
                 Enum.find(config_keys, fn entry ->
                   entry.keys == [:instance, :allowed_post_formats]
                 end)

        assert formats_key.default == ["text/plain", "text/markdown", "text/html"]
      end

      @tag :todo
      test "config registration should support config apply at compile-time" do
        config_keys =
          TestConfigModule.__bonfire_config_keys__()
          |> debug("keys")

        assert verbs_key = Enum.find(config_keys, fn entry -> entry.keys == :js_config end)
        assert verbs_key.default == nil
      end

      test "settings registration should store correct type, keys, defaults and opts" do
        settings_keys =
          TestSettingsModule.__bonfire_config_keys__()
          |> debug("keys")

        # Verify all are registered as settings type
        assert Enum.all?(settings_keys, fn entry -> entry.type == :settings end)

        # Check specific settings key
        assert date_format_key =
                 Enum.find(settings_keys, fn entry ->
                   entry.keys == [:ui, :date_time_format]
                 end)

        assert date_format_key.default == :relative
        assert {:l, _, ["Date format"]} = Keyword.get(date_format_key.opts, :name)
        assert Keyword.get(date_format_key.opts, :type) == :select

        # Check options AST is preserved
        assert options = Keyword.get(date_format_key.opts, :options)
        assert is_tuple(options)
      end
    end

    describe "registry initialization" do
      test "cached_data builds the registry" do
        # Get the cached data
        data = ConfigSettingsRegistry.cached_data()

        # so an empty registry fails
        assert Map.has_key?(data.config, [:bonfire_common, :max_user_images_file_size])
        assert Map.has_key?(data.settings, Config.keys_tree([:ui, :date_time_format]))
      end
    end

    describe "config keys" do
      test "config_keys returns all config keys used at runtime" do
        config_keys =
          ConfigSettingsRegistry.config()
          |> debug("keys")

        assert is_map(config_keys)
        # keys are normalised as reads resolve them, otp_app first
        assert Map.has_key?(config_keys, [:bonfire_common, :max_user_images_file_size])
        assert Map.has_key?(config_keys, Config.keys_tree([:instance, :allowed_post_formats]))
        assert Map.has_key?(config_keys, Config.keys_tree([TestConfigModule, :can_reboost_after]))
        assert Map.has_key?(config_keys, Config.keys_tree(:untangle))
        assert Map.has_key?(config_keys, Config.keys_tree(:thread_default_max_depth))
      end

      # as `http.ex` writes its body size limit
      test "a default written as a product is recorded as its value" do
        assert %{default: 10_485_760} =
                 ConfigSettingsRegistry.config()[[:bonfire_common, :test_product_default]]
      end

      test "a product that can't be worked out at compile time is shown as code, not as a list of its operands" do
        assert %{default: {:*, _, _}} =
                 ConfigSettingsRegistry.config()[[:bonfire_common, :test_product_of_variable]]
      end

      @tag :todo
      test "config_keys returns all config keys used at compile-time" do
        config_keys =
          ConfigSettingsRegistry.config()
          |> debug("keys")

        assert is_map(config_keys)
        assert Map.has_key?(config_keys, :js_config)
      end

      test "verbs key has merged data from two modules" do
        config_keys =
          ConfigSettingsRegistry.config()
          |> debug("keys")

        assert verbs_data = config_keys[Config.keys_tree(:untangle)]

        assert length(verbs_data.locations) == 2

        module_names = Enum.map(verbs_data.locations, & &1.module)
        assert TestConfigModule in module_names
        assert AnotherTestConfigModule in module_names
      end

      test "format_registry returns formatted registry data" do
        formatted =
          ConfigSettingsRegistry.format_registry()
          |> debug("formatted")

        assert is_list(formatted.config)
        assert is_list(formatted.settings)

        # a known key from `test_modules/0`, not whichever entry comes first
        assert %{default: 5, locations: [location]} =
                 Enum.find(
                   formatted.config,
                   &(&1.keys == [:bonfire_common, :max_user_images_file_size])
                 )

        assert %{default: 5} = location
        assert location.module == inspect(TestConfigModule)
      end
    end

    describe "settings keys" do
      test "settings_keys returns all settings keys" do
        settings_keys =
          ConfigSettingsRegistry.settings()
          |> debug("keys")

        assert is_map(settings_keys)
        # assert Map.has_key?(settings_keys, [Bonfire.UI.Common.LogoLive, :only_logo])
        assert Map.has_key?(settings_keys, Config.keys_tree([:ui, :date_time_format]))
        assert Map.has_key?(settings_keys, Config.keys_tree([:ui, :theme, :instance_theme]))
      end

      test "a read at a variable key is not registered, one at a literal key is" do
        settings_keys = ConfigSettingsRegistry.settings()

        # the registry keeps keys with the otp_app first (`Config.keys_tree/1`), as reads resolve them
        assert Map.has_key?(settings_keys, Config.keys_tree([:ui, :literal_key_beside_variable]))

        # reads keyed by module attributes are registered under their expanded keys
        assert Map.has_key?(settings_keys, Config.keys_tree([:attr_keyed_setting, :modularity]))
        assert Map.has_key?(settings_keys, Config.keys_tree([:ui, :attr_path, :dismissed]))

        # only those reads are registered for the module, not the one at a variable key
        assert TestVariableKeyModule.__bonfire_config_keys__()
               |> Enum.map(& &1.keys)
               |> Enum.sort() ==
                 Enum.sort([
                   [:ui, :literal_key_beside_variable],
                   [:attr_keyed_setting, :modularity],
                   [:ui, :attr_path, :dismissed]
                 ])

        # no registered key holds unevaluated AST
        refute Enum.any?(Map.keys(settings_keys), fn keys ->
                 keys |> List.wrap() |> Enum.any?(&is_tuple/1)
               end)
      end

      test "a read whose scope is only known at runtime is registered, without trying to evaluate the scope" do
        {_, diagnostics} =
          Code.with_diagnostics(fn -> ConfigSettingsRegistry.populate(test_modules()) end)

        settings_keys = ConfigSettingsRegistry.settings()
        assert Map.has_key?(settings_keys, Config.keys_tree([:ui, :scope_from_variable]))
        assert Map.has_key?(settings_keys, Config.keys_tree([:ui, :scope_from_capture]))

        assert [] == Enum.filter(diagnostics, &(&1.message =~ "undefined variable"))
      end

      test "settings keys contain the right metadata" do
        settings_keys =
          ConfigSettingsRegistry.settings()
          |> debug("keys")

        assert date_format = settings_keys[Config.keys_tree([:ui, :date_time_format])]

        # Check default is evaluated
        assert date_format.default == :relative
        # these used to come back as unevaluated `{:l, _, [text]}` AST, but only because
        # `process_ast/2` crashed on them: it called `localise_dynamic/1` with no module, which
        # resolved the domain to the atom `:bonfire` and blew `Gettext.dpgettext/5`'s `is_domain/1`
        # guard, and the surrounding `try` swallowed it. With the domain now taken from
        # `env.module`, the branch does what its comment always said and returns the string
        assert "Date format" = Keyword.get(date_format.opts, :name)

        assert Keyword.get(date_format.opts, :type) == :select

        # Check options are preserved + evaluated
        assert options = Keyword.get(date_format.opts, :options)
        assert is_list(options)
        assert "Relative" = Keyword.get(options, :relative)
        assert Keyword.get(options, :long) == "Long"
      end
    end

    # not async, as it reads and writes the global registry's `persistent_term` search index
    describe "search" do
      test "translates the registry's docs once per language, and keeps them" do
        # the index is kept per Gettext locale and fallback languages
        locale = search_key()
        assert is_list(ConfigSettingsRegistry.search("zzqx", :user))

        assert {stamp, %{user: _, account: _, instance: _} = index} =
                 :persistent_term.get(locale)

        assert stamp == ConfigSettingsRegistry.cached_data().stamp

        ConfigSettingsRegistry.search("zzqx", :user)

        assert :erts_debug.same(
                 index,
                 elem(:persistent_term.get(locale), 1)
               ),
               "a second search reads the kept index"

        Bonfire.Common.Localise.put_locale("fr")
        other = search_key()
        assert other != locale, "control: the language changed"

        ConfigSettingsRegistry.search("zzqx", :user)
        assert {^stamp, _} = :persistent_term.get(other)
      end
    end

    defp search_key,
      do:
        {ConfigSettingsRegistry, :search, Gettext.get_locale(Bonfire.Common.Localise.Gettext),
         Process.get(Bonfire.Common.Localise.Gettext.Fallback.extras_key())}

    # Function to expose test modules to the mock
    def test_modules do
      [
        {
          :test_app,
          [
            TestConfigModule,
            AnotherTestConfigModule,
            TestSettingsModule,
            TestVariableKeyModule,
            TestRuntimeScopeModule
          ]
        }
      ]
    end
  end
end
