defmodule Bonfire.Common.SecretSettingsTest do
  @moduledoc """
  `Settings.get(keys, default, default_from_env: "VAR")` takes the environment variable as the baseline, below anything stored and above the code default. `type: :secret` adds that a key is stored encrypted, whatever writes it, and that a read with it returns a `Bonfire.Common.Secret` with where it came from.

  The registry knows a key is secret from a read site in app code, which this file cannot add, so the tests that need a secret key plant it in the registry's cached data (and put the original back). The registry built from real read sites is checked in `bonfire_payments_stripe`, which declares the Stripe keys.
  """
  use Bonfire.Common.DataCase, async: false

  alias Bonfire.Common.Config
  alias Bonfire.Common.ConfigSettingsRegistry
  alias Bonfire.Common.Secret
  alias Bonfire.Common.Settings
  alias Bonfire.Common.Settings.LoadInstanceConfig
  require Bonfire.Common.Settings
  require Bonfire.Common.Config

  doctest Bonfire.Common.Secret, only: [encrypted?: 1], import: true

  @env "SECRET_SETTINGS_TEST_VAR"
  @plain_key [:bonfire_common, :env_probe]
  @secret_key [:bonfire_common, :secret_probe, :key]
  @secret_opts [type: :secret, default_from_env: @env]
  @value "sk_live_the_value_that_must_not_be_stored"

  setup do
    # built now if no test has needed it yet
    original = ConfigSettingsRegistry.cached_data()

    :persistent_term.put(
      ConfigSettingsRegistry,
      Map.update(original, :secrets, %{}, &Map.put(&1, @secret_key, @secret_opts))
    )

    on_exit(fn ->
      :persistent_term.put(ConfigSettingsRegistry, original)
      System.delete_env(@env)
      System.delete_env(@env <> "_FILE")
      Config.delete([:env_probe], :bonfire_common)
      Config.delete([:secret_probe], :bonfire_common)

      for {key, _} <- Application.get_all_env(:bonfire_settings_baseline),
          do: Application.delete_env(:bonfire_settings_baseline, key)
    end)

    System.delete_env(@env)
    :ok
  end

  defp put_instance(keys, value),
    do: Settings.put(keys, value, scope: :instance, skip_boundary_check: true)

  defp delete_instance(keys),
    do: Settings.delete(keys, scope: :instance, skip_boundary_check: true)

  defp stored_json do
    Bonfire.Common.Repo.get(Bonfire.Data.Identity.Settings, Settings.instance_scope()).json
  end

  defmodule PlainReader do
    use Bonfire.Common.Settings

    def value,
      do:
        Settings.declare_and_get(
          [name: "Probe text", type: :string, scopes: [:instance]],
          [:bonfire_common, :env_probe],
          "code default",
          default_from_env: "SECRET_SETTINGS_TEST_VAR"
        )
  end

  # a declared key's variable is put in Config when the instance's settings are loaded at boot (see `Bonfire.Common.Settings.LoadInstanceConfig`), and is not read again
  describe "default_from_env of a declared key" do
    setup do
      :persistent_term.put(
        ConfigSettingsRegistry,
        ConfigSettingsRegistry.prepare_data_for_cache([{:test_app, [PlainReader]}])
      )

      :ok
    end

    test "a non-secret with only the env var set returns it after boot, as the string it is" do
      refute Settings.get(@plain_key, nil)

      # a variable set after boot is not read
      System.put_env(@env, "from the environment")
      refute Settings.get(@plain_key, nil)

      LoadInstanceConfig.load_config()
      assert "from the environment" == Settings.get(@plain_key, nil)
      assert "from the environment" == Settings.get(@plain_key, "code default")
    end

    test "a stored instance value beats it" do
      System.put_env(@env, "from the environment")
      LoadInstanceConfig.load_config()
      assert {:ok, _} = put_instance(@plain_key, "stored by the instance")

      assert "stored by the instance" == Settings.get(@plain_key, nil)
    end

    test "the code default applies when neither is set" do
      LoadInstanceConfig.load_config()
      assert "code default" == Settings.get(@plain_key, "code default")
    end

    test "VAR_FILE is read when VAR is not set" do
      path =
        Path.join(System.tmp_dir!(), "secret_settings_test_#{System.unique_integer([:positive])}")

      File.write!(path, "from the file\n")
      on_exit(fn -> File.rm(path) end)
      System.put_env(@env <> "_FILE", path)

      LoadInstanceConfig.load_config()
      assert "from the file" == Settings.get(@plain_key, nil)
    end
  end

  describe "a key declared secret" do
    test "is stored encrypted, get/3 returns the stored ciphertext, and get/3 with type: :secret a Secret" do
      assert {:ok, _} = put_instance(@secret_key, @value)

      # not in the stored JSON
      refute Jason.encode!(stored_json()) =~ @value

      # a read without the type gets what is stored: the encrypted text, never the plain value
      stored = Settings.get(@secret_key, nil, scope: :instance)
      assert is_binary(stored)
      refute stored =~ @value
      assert {:ok, _} = Base.decode64(stored)

      secret = Settings.get(@secret_key, nil, [scope: :instance] ++ @secret_opts)
      assert %Secret{} = secret
      assert @value == Secret.reveal(secret)
      assert :instance == Secret.source(secret)
      assert "**redacted**" == inspect(secret)
      refute inspect(secret, structs: false) =~ @value
    end

    test "the encrypted value is also what reaches the app config" do
      assert {:ok, _} = put_instance(@secret_key, @value)

      in_config = Config.get(@secret_key)
      assert is_binary(in_config)
      refute in_config =~ @value
      assert in_config == Settings.get(@secret_key, nil, scope: :instance)
    end

    test "set/2 and put/3 both encrypt it" do
      assert {:ok, _} =
               Settings.set(%{bonfire_common: %{secret_probe: %{key: @value}}},
                 scope: :instance,
                 skip_boundary_check: true
               )

      refute Jason.encode!(stored_json()) =~ @value
      assert @value == Settings.get(@secret_key, nil, @secret_opts) |> Secret.reveal()
    end

    test "a value that is the name of an atom that exists is stored encrypted too, as the text it is" do
      assert {:ok, _} = put_instance(@secret_key, "stored")

      refute Jason.encode!(stored_json()) =~ "stored\""
      assert "stored" == Settings.get(@secret_key, nil, @secret_opts) |> Secret.reveal()

      # control: for a key that isn't secret, `put/3` turns such a text into the atom
      assert {:ok, _} = put_instance(@plain_key, "stored")
      assert :stored == Settings.get(@plain_key, nil, scope: :instance)
    end

    test "the layers: the environment variable, then the stored value over it, and removing it falls back" do
      # nothing set anywhere: the default
      assert "none" == Settings.get(@secret_key, "none", @secret_opts)

      System.put_env(@env, "from_the_environment")
      from_env = Settings.get(@secret_key, nil, @secret_opts)
      assert "from_the_environment" == Secret.reveal(from_env)
      assert {:default_from_env, @env} == Secret.source(from_env)

      assert {:ok, _} = put_instance(@secret_key, @value)
      stored = Settings.get(@secret_key, nil, @secret_opts)
      assert @value == Secret.reveal(stored)
      assert :instance == Secret.source(stored)

      assert {:ok, _} = delete_instance(@secret_key)
      back = Settings.get(@secret_key, nil, @secret_opts)
      assert "from_the_environment" == Secret.reveal(back)
      assert {:default_from_env, @env} == Secret.source(back)
    end

    test "a user's own value is read before the instance's, and says it is their own" do
      user = Bonfire.Me.Fake.fake_user!()
      assert {:ok, _} = put_instance(@secret_key, "the_instances")

      assert {:ok, %{__context__: %{current_user: user}}} =
               Settings.put(@secret_key, @value, current_user: user, scope: :user)

      own = Settings.get(@secret_key, nil, [current_user: user] ++ @secret_opts)
      assert @value == Secret.reveal(own)
      assert :user == Secret.source(own)

      # without the user, the instance's
      assert "the_instances" == Settings.get(@secret_key, nil, @secret_opts) |> Secret.reveal()
    end

    test "a blank value keeps what is stored, so a form's empty secret field changes nothing" do
      assert {:ok, _} = put_instance(@secret_key, @value)
      before = Settings.get(@secret_key, nil, scope: :instance)

      put_instance(@secret_key, "")
      put_instance(@secret_key, "   ")

      assert before == Settings.get(@secret_key, nil, scope: :instance)
      assert @value == Settings.get(@secret_key, nil, @secret_opts) |> Secret.reveal()
    end

    test "a stored value that cannot be decrypted is skipped, and the layer below applies" do
      Application.put_env(:bonfire_common, :secret_probe, key: "from_the_config")
      assert {:ok, _} = put_instance(@secret_key, @value)

      # the vault's key changed: a ciphertext tagged by a key the vault no longer has
      {:ok, foreign} =
        Cloak.Ciphers.AES.GCM.encrypt(@value,
          tag: "BF1:00000000",
          key: :crypto.strong_rand_bytes(32),
          iv_length: 12
        )

      Config.put(@secret_key, Base.encode64(foreign))

      read = Settings.get(@secret_key, nil, @secret_opts)
      assert "from_the_config" == Secret.reveal(read)
      assert {:default_from_env, @env} == Secret.source(read)
    end

    # a key stored before it was read as a secret, eg. an API key a settings field saved as text
    test "a stored value in plain text is used as it is, and saving it again encrypts it" do
      assert {:ok, _} = put_instance(@secret_key, @value)
      Config.put(@secret_key, "plain-text-api-key")

      read = Settings.get(@secret_key, nil, @secret_opts)
      assert "plain-text-api-key" == Secret.reveal(read)
      assert :instance == Secret.source(read)

      assert {:ok, _} = put_instance(@secret_key, "plain-text-api-key")
      refute Jason.encode!(stored_json()) =~ "plain-text-api-key"

      assert "plain-text-api-key" ==
               Settings.get(@secret_key, nil, @secret_opts) |> Secret.reveal()
    end

    test "an undeclared key is stored as before" do
      assert {:ok, _} = put_instance(@plain_key, "plain value")

      assert "plain value" == Settings.get(@plain_key, nil, scope: :instance)
      assert Jason.encode!(stored_json()) =~ "plain value"
    end
  end

  describe "Config.get/3 with type: :secret" do
    test "reads the layers as Settings.get/3 does, for the instance's layers" do
      # nothing set anywhere: the default
      assert "none" == Config.get(@secret_key, "none", @secret_opts)

      System.put_env(@env, "from_the_environment")
      from_env = Config.get(@secret_key, nil, @secret_opts)
      assert %Secret{} = from_env
      assert "from_the_environment" == Secret.reveal(from_env)
      assert {:default_from_env, @env} == Secret.source(from_env)

      # the instance's value overwrote the key in the config, as ciphertext: a read gets it opened
      assert {:ok, _} = put_instance(@secret_key, @value)
      stored = Config.get(@secret_key, nil, @secret_opts)
      assert %Secret{} = stored
      assert @value == Secret.reveal(stored)
      assert :instance == Secret.source(stored)

      assert {:ok, _} = delete_instance(@secret_key)
      back = Config.get(@secret_key, nil, @secret_opts)
      assert "from_the_environment" == Secret.reveal(back)
      assert {:default_from_env, @env} == Secret.source(back)
    end

    test "a plain value of the config files is the layer below" do
      Application.put_env(:bonfire_common, :secret_probe, key: "from_the_config")

      read = Config.get(@secret_key, nil, type: :secret)
      assert "from_the_config" == Secret.reveal(read)
      assert :config == Secret.source(read)
    end
  end

  defmodule SecretReader do
    use Bonfire.Common.Settings

    def api_key,
      do: Settings.get([:bonfire_common, :secret_registry_probe, :api_key], nil, type: :secret)
  end

  # a read site in app code (`Bonfire.Common.Media`), to tell a registry built from the app from an empty one
  @app_read_site [Bonfire.UI.Common.AvatarLive, :hide_avatars]

  describe "the registry" do
    test "builds from every read site of the app, including an alias that starts with __MODULE__" do
      assert %{module: "__MODULE__.PostgresApplier"} =
               Bonfire.Common.Extend.prettify_ast(
                 {:__aliases__, [], [{:__MODULE__, [], nil}, :PostgresApplier]}
               )

      # a known app read site, so an empty registry fails
      ConfigSettingsRegistry.populate()
      assert %{secrets: secrets} = ConfigSettingsRegistry.cached_data()
      assert is_map(secrets)
      assert Map.has_key?(ConfigSettingsRegistry.settings(), Config.keys_tree(@app_read_site))

      # a read site with `type: :secret` makes its key a secret (the setup puts the original registry back)
      ConfigSettingsRegistry.populate([{:test_app, [SecretReader]}])

      assert ConfigSettingsRegistry.secret?(
               Config.keys_tree([:bonfire_common, :secret_registry_probe, :api_key])
             )
    end

    test "is built on first use, so a secret written before anything built it is still encrypted" do
      :persistent_term.erase(ConfigSettingsRegistry)

      # control: nothing is built until it is used
      assert :not_built == :persistent_term.get(ConfigSettingsRegistry, :not_built)

      assert is_map(ConfigSettingsRegistry.secrets())

      # the first use built it from the app's read sites
      assert Map.has_key?(ConfigSettingsRegistry.settings(), Config.keys_tree(@app_read_site))
    end
  end
end
