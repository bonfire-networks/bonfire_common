defmodule Bonfire.Common.Settings.LoadInstanceConfig do
  @moduledoc """
  Loads instance Settings (see `Bonfire.Common.Settings`) from DB into OTP config / application env (see `Bonfire.Common.Config`)

  While this module is a GenServer, it is only responsible for querying the settings, putting them in Config, and then exits with :ignore having done so.
  """
  use GenServer, restart: :transient
  require Logger
  alias Bonfire.Common.Enums
  alias Bonfire.Common.Extend
  alias Bonfire.Common.Config
  alias Bonfire.Common.ConfigSettingsRegistry
  alias Bonfire.Common.Settings

  @spec start_link(ignored :: term) :: GenServer.on_start()
  @doc "Populates the global cache with table data via introspection."
  def start_link(_), do: GenServer.start_link(__MODULE__, [])

  # GenServer callback

  @doc false
  def init(_) do
    if Code.ensure_loaded?(:telemetry),
      do: :telemetry.span([:settings, :load_config], %{}, &load_config/0),
      else: load_config()

    :ignore
  end

  def load_config() do
    # before the stored settings are looked at, so an instance with nothing stored gets them too, and before `Baseline.snapshot/1` takes what the layers below hold
    put_env_defaults()

    settings =
      Settings.load_instance_settings()
      |> drop_empty_maps()
      |> Enums.maybe_to_keyword_list(true, false)

    if settings do
      Logger.info("Loading instance Settings from DB into the app's Config")

      # what the config files and the environment set is kept before the stored settings overwrite it, so removing a stored setting puts it back
      Bonfire.Common.Settings.Baseline.snapshot(settings)

      put = Config.put_tree(settings, already_prepared: true)

      # generate an updated reverse router based on extensions that are enabled/disabled
      Extend.generate_reverse_router!()

      # boot re-assert for instance performance tuning: snapshot the boot baseline (pg_settings
      # etc.) and re-apply the admin's saved intent on top — the durable copy is the Settings
      # just loaded; the projections (ALTER SYSTEM, Logger level, app env) must be rebuilt each
      # boot (on recipe deploys the DB entrypoint even regenerates postgresql.auto.conf).
      # No-op when nothing deviates from the baseline; must never block/fail the boot.
      reassert_instance_tuning()

      {put, Map.new(settings)}
    else
      Logger.info("No instance Settings to load into Config")
      {:ok, %{skip: "No settings to load"}}
    end
  end

  # The environment variable a declared key is read with (`default_from_env:`, see `Bonfire.Common.ConfigSettingsRegistry.env_defaults/0`) is the layer below the stored settings: put in Config, cast to the declared type, where the config files and the runtime config set nothing. A variable that is unset, blank or can't be cast writes nothing. It reads the registry that the `Bonfire.Common.ConfigSettingsRegistry` child builds just before this one starts, and builds it on first use if that child failed.
  defp put_env_defaults do
    for {[otp_app | keys], var} <- ConfigSettingsRegistry.env_defaults(),
        keys != [],
        is_nil(Config.get_config(keys, nil, otp_app)),
        {:ok, value} <- [env_value([otp_app | keys], var)] do
      Config.put(keys, value, otp_app)
    end

    :ok
  end

  defp env_value(keys, var) do
    with value when is_binary(value) <- Bonfire.Common.EnvSecrets.env_or_file(var),
         value = String.trim(value),
         true <- value != "" do
      declaration = ConfigSettingsRegistry.declaration(keys)

      case is_list(declaration) and declaration[:type] do
        type when type in [false, nil] ->
          {:ok, value}

        type ->
          case Bonfire.Common.Settings.ValueType.cast(type, value, declaration) do
            {:ok, cast} -> {:ok, cast}
            _ -> :error
          end
      end
    else
      _ -> :error
    end
  end

  @doc """
  Removes empty maps, at any depth, from stored settings: an empty map is a module or group with nothing saved, and put into Config it would replace that key's whole config, defaults included. Other empty values (`""`, `[]`) are kept, as someone may have saved them.

      iex> drop_empty_maps(%{bonfire_common: %{Some.Module => %{}, other: %{a: ""}}})
      %{bonfire_common: %{other: %{a: ""}}}

      iex> drop_empty_maps(%{app: %{list: []}})
      %{app: %{list: []}}

      iex> drop_empty_maps([bonfire_common: %{Some.Module => %{}}, other_app: [key: 1]])
      [other_app: [key: 1]]
  """
  def drop_empty_maps(%{} = map) when not is_struct(map) do
    map
    |> Enum.map(fn {k, v} -> {k, drop_empty_maps(v)} end)
    |> Enum.reject(fn {_k, v} -> v == %{} end)
    |> Map.new()
  end

  def drop_empty_maps([{_, _} | _] = keyword) do
    if Keyword.keyword?(keyword),
      do:
        keyword
        |> Enum.map(fn {k, v} -> {k, drop_empty_maps(v)} end)
        |> Enum.reject(fn {_k, v} -> v == %{} end),
      else: keyword
  end

  def drop_empty_maps(other), do: other

  defp reassert_instance_tuning do
    Bonfire.Common.Utils.maybe_apply(
      Bonfire.Common.Settings.Calm.InstanceTuning,
      :apply_current,
      [],
      fallback_return: nil
    )
  rescue
    e -> Logger.warning("Could not re-assert instance tuning at boot: #{inspect(e)}")
  end
end
