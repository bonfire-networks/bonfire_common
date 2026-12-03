defmodule Bonfire.Common.SettingsDeclaredSecretTest do
  @moduledoc """
  A key is a secret when any of its read sites says `type: :secret`, even when another read site declares it (`declare_and_get/4`) without saying so: the declaring site wins for metadata, not for secrecy (decision B1). Checked through a registry built from read sites, not one planted in the cache.
  """
  use Bonfire.Common.DataCase, async: false

  alias Bonfire.Common.ConfigSettingsRegistry
  alias Bonfire.Common.Settings

  @key [:bonfire_common, :declared_secret_probe, :api_key]
  @value "sk_live_declared_elsewhere_must_not_be_stored"

  defmodule Reader do
    use Bonfire.Common.Settings

    def api_key,
      do: Settings.get([:bonfire_common, :declared_secret_probe, :api_key], nil, type: :secret)
  end

  defmodule Declarer do
    use Bonfire.Common.Settings

    def api_key,
      do:
        Settings.declare_and_get(
          [name: "Probe API key", type: :string, scopes: [:instance]],
          [:bonfire_common, :declared_secret_probe, :api_key],
          nil
        )
  end

  setup do
    # built from these modules only, and the whole app's put back after
    ConfigSettingsRegistry.populate([{:test_app, [Reader, Declarer]}])

    on_exit(fn ->
      ConfigSettingsRegistry.populate()
      Bonfire.Common.Config.delete([:declared_secret_probe], :bonfire_common)

      for {key, _} <- Application.get_all_env(:bonfire_settings_baseline),
          do: Application.delete_env(:bonfire_settings_baseline, key)
    end)

    :ok
  end

  test "the key is declared at one site and secret because of another" do
    assert ConfigSettingsRegistry.secret?(@key)
    assert [_ | _] = ConfigSettingsRegistry.declaration(@key)
  end

  test "a write of it is checked by the declaration and stored encrypted" do
    assert {:ok, _} = Settings.put(@key, @value, scope: :instance, skip_boundary_check: true)

    stored =
      Bonfire.Common.Repo.get(Bonfire.Data.Identity.Settings, Settings.instance_scope()).json

    refute Jason.encode!(stored) =~ @value

    assert {:error, message} = Settings.put(@key, @value, scope: :user)
    assert message =~ "Probe API key"
  end
end
