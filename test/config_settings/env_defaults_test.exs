defmodule Bonfire.Common.EnvDefaultsTest do
  @moduledoc """
  A declared key read with `default_from_env: "VAR"` has the variable as the layer below the instance's stored settings: `Bonfire.Common.Settings.LoadInstanceConfig` writes it into the app config at boot, cast to the declared `type:`, where the config files and the runtime config set nothing for the key. Secrets are left out (they are read from the variable where they are used), and so are keys that are not declared.

  Built from the modules below only, with the whole app's registry put back after.
  """
  use Bonfire.Common.DataCase, async: false

  alias Bonfire.Common.Config
  alias Bonfire.Common.ConfigSettingsRegistry
  alias Bonfire.Common.Settings
  alias Bonfire.Common.Settings.LoadInstanceConfig
  require Bonfire.Common.Settings
  require Bonfire.Common.Config

  @int_var "ENV_DEFAULTS_TEST_INT"
  @text_var "ENV_DEFAULTS_TEST_TEXT"
  @secret_var "ENV_DEFAULTS_TEST_SECRET"
  @wild_var "ENV_DEFAULTS_TEST_WILD"
  @undeclared_var "ENV_DEFAULTS_TEST_UNDECLARED"

  @int [:bonfire_common, :env_defaults_probe, :int]
  @text [:bonfire_common, :env_defaults_probe, :text]
  @secret [:bonfire_common, :env_defaults_probe, :secret]
  @wild [:bonfire_common, :env_defaults_probe, :wild, :*]
  @undeclared [:bonfire_common, :env_defaults_probe, :undeclared]

  @vars [@int_var, @text_var, @secret_var, @wild_var, @undeclared_var]

  defmodule Reader do
    use Bonfire.Common.Settings

    def int,
      do:
        Settings.declare_and_get(
          [name: "Probe integer", type: :integer, min: 1, scopes: [:instance]],
          [:bonfire_common, :env_defaults_probe, :int],
          7,
          default_from_env: "ENV_DEFAULTS_TEST_INT"
        )

    def text,
      do:
        Settings.declare_and_get(
          [name: "Probe text", type: :string, scopes: [:instance]],
          [:bonfire_common, :env_defaults_probe, :text],
          "code default",
          default_from_env: "ENV_DEFAULTS_TEST_TEXT"
        )

    def secret,
      do:
        Settings.declare_and_get(
          [name: "Probe secret", type: :string, scopes: [:instance]],
          [:bonfire_common, :env_defaults_probe, :secret],
          nil,
          type: :secret,
          default_from_env: "ENV_DEFAULTS_TEST_SECRET"
        )

    def undeclared,
      do:
        Settings.get(
          [:bonfire_common, :env_defaults_probe, :undeclared],
          nil,
          default_from_env: "ENV_DEFAULTS_TEST_UNDECLARED"
        )

    def wild,
      do:
        Settings.declare_and_get(
          [name: "Probe pattern", type: :string, scopes: [:instance]],
          [:bonfire_common, :env_defaults_probe, :wild, :*],
          nil,
          default_from_env: "ENV_DEFAULTS_TEST_WILD"
        )
  end

  setup do
    original = ConfigSettingsRegistry.cached_data()

    :persistent_term.put(
      ConfigSettingsRegistry,
      ConfigSettingsRegistry.prepare_data_for_cache([{:test_app, [Reader]}])
    )

    on_exit(fn ->
      :persistent_term.put(ConfigSettingsRegistry, original)
      Enum.each(@vars, &System.delete_env/1)
      Config.delete([:env_defaults_probe], :bonfire_common)

      for {key, _} <- Application.get_all_env(:bonfire_settings_baseline),
          do: Application.delete_env(:bonfire_settings_baseline, key)
    end)

    Enum.each(@vars, &System.delete_env/1)
    :ok
  end

  describe "ConfigSettingsRegistry.env_defaults/0" do
    test "lists the declared keys that name a variable, without secrets and patterns" do
      defaults = ConfigSettingsRegistry.env_defaults()

      assert {@int, @int_var} in defaults
      assert {@text, @text_var} in defaults

      # controls: each of these names a variable too, and is left out for its own reason
      assert ConfigSettingsRegistry.secret?(@secret)
      refute Enum.any?(defaults, fn {keys, _var} -> keys == @secret end)
      refute Enum.any?(defaults, fn {keys, _var} -> keys == @wild end)
      refute Enum.any?(defaults, fn {keys, _var} -> keys == @undeclared end)
    end
  end

  defp put_instance(keys, value),
    do: Settings.put(keys, value, scope: :instance, skip_boundary_check: true)

  defp delete_instance(keys),
    do: Settings.delete(keys, scope: :instance, skip_boundary_check: true)

  defp row_default(keys) do
    {_, declaration, _} =
      ConfigSettingsRegistry.in_app(:test_app, :instance, skip_boundary_check: true)
      |> Enum.find(fn {row_keys, _, _} -> row_keys == keys end)

    declaration[:default]
  end

  describe "the default a settings row shows" do
    test "is what Config holds from boot, not the variable read again" do
      # no variable at boot: the code's default
      assert 7 == row_default(@int)

      System.put_env(@int_var, "13")
      assert 7 == row_default(@int)

      LoadInstanceConfig.load_config()
      assert 13 == row_default(@int)

      System.put_env(@int_var, "21")
      assert 13 == row_default(@int)
    end

    test "is the layer below the instance's own value" do
      System.put_env(@int_var, "13")
      LoadInstanceConfig.load_config()

      assert {:ok, _} = put_instance(@int, 40)
      assert 40 == Config.get(@int)
      assert 13 == row_default(@int)
    end
  end

  describe "LoadInstanceConfig.load_config/0 at boot" do
    test "the variable is in Config, cast to the declared type, with nothing stored" do
      System.put_env(@int_var, "13")
      System.put_env(@text_var, "from the environment")

      refute Config.get(@int)
      refute Config.get(@text)

      LoadInstanceConfig.load_config()

      assert 13 == Config.get(@int)
      assert "from the environment" == Config.get(@text)
    end

    test "the variable is in Config when settings are stored too, which keep their own keys" do
      assert {:ok, _} = put_instance(@text, "stored by the instance")
      Config.delete([:env_defaults_probe, :int], :bonfire_common)
      System.put_env(@int_var, "13")
      System.put_env(@text_var, "from the environment")

      LoadInstanceConfig.load_config()

      assert 13 == Config.get(@int)
      assert "stored by the instance" == Config.get(@text)
    end

    test "a value the config files or the runtime config set is kept" do
      Config.put(@int, 5)
      System.put_env(@int_var, "13")

      LoadInstanceConfig.load_config()

      assert 5 == Config.get(@int)
    end

    test "a variable that is unset, blank, or can't be cast writes nothing" do
      LoadInstanceConfig.load_config()
      refute Config.get(@int)

      System.put_env(@int_var, "  ")
      LoadInstanceConfig.load_config()
      refute Config.get(@int)

      System.put_env(@int_var, "lots")
      LoadInstanceConfig.load_config()
      refute Config.get(@int)

      # below the declared minimum
      System.put_env(@int_var, "0")
      LoadInstanceConfig.load_config()
      refute Config.get(@int)
    end

    test "an instance setting beats it, and removing the setting puts the variable back" do
      System.put_env(@text_var, "from the environment")
      LoadInstanceConfig.load_config()
      assert "from the environment" == Config.get(@text)

      assert {:ok, _} = put_instance(@text, "stored by the instance")
      assert "stored by the instance" == Config.get(@text)

      assert {:ok, _} = delete_instance(@text)
      assert "from the environment" == Config.get(@text)
    end

    test "VAR_FILE is read when VAR is not set" do
      path =
        Path.join(System.tmp_dir!(), "env_defaults_test_#{System.unique_integer([:positive])}")

      File.write!(path, "from the file\n")
      on_exit(fn -> File.rm(path) end)
      System.put_env(@text_var <> "_FILE", path)
      on_exit(fn -> System.delete_env(@text_var <> "_FILE") end)

      LoadInstanceConfig.load_config()

      assert "from the file" == Config.get(@text)
    end

    test "a secret's variable, a pattern's and an undeclared key's are not written" do
      System.put_env(@secret_var, "sk_live_must_not_reach_the_config")
      System.put_env(@wild_var, "pattern")
      System.put_env(@undeclared_var, "undeclared")
      # control: a declared key's variable is written in the same run
      System.put_env(@text_var, "from the environment")

      LoadInstanceConfig.load_config()

      assert "from the environment" == Config.get(@text)
      refute Config.get(@secret)
      refute Config.get(@undeclared)
      refute Config.get([:bonfire_common, :env_defaults_probe, :wild])
    end
  end
end
