defmodule Bonfire.Common.Config do
  @moduledoc "Helpers to get app/extension OTP config, or to override a config key. Basically a wrapper of `Application.get_env/3` and `Application.put_env/3`."

  use Bonfire.Common.ConfigSettingsRegistration
  import Bonfire.Common.Extend
  import Untangle
  alias Bonfire.Common.E
  # alias Bonfire.Common.Utils
  alias Bonfire.Common.Extend
  alias Bonfire.Common.Enums

  def top_level_otp_app do
    Application.get_env(:bonfire_common, :otp_app, :bonfire_common)
  end

  @doc "The top-level app's main module (eg. `Bonfire.Application`), or nil if not configured."
  def app_module do
    Application.get_env(:bonfire_common, :app_module)
  end

  defmodule Error do
    defexception [:message]
  end

  defmacro compilation_error(error) do
    quote do
      raise(Error, message: unquote(error))
    end
  end

  defdelegate module_enabled?(module), to: Extend

  @doc """
  Raises an error if the specified Bonfire extension is not configured.

  This function checks whether the configuration for a given Bonfire extension exists. If the configuration is missing, it raises a compilation error with a message indicating how to set up the configuration file.

  ## Examples

      iex> require_extension_config!(:some_extension)
      ** (Bonfire.Common.Config.Error) You have not configured the `some_extension` Bonfire extension, please `cp ./deps/some_extension/config/some_extension.exs ./config/some_extension.exs` in your Bonfire app repository and then customise the copied config as necessary

  """
  def require_extension_config!(extension) do
    if !has_extension_config?(extension) and not skip_require_config?() do
      compilation_error(
        "You have not configured the `#{extension}` Bonfire extension, please `cp ./deps/#{extension}/config/#{extension}.exs ./config/#{extension}.exs` in your Bonfire app repository and then customise the copied config as necessary"
      )
    end
  end

  # `mix bonfire.install.copy_configs` compiles the app to run, but an extension's missing config would raise here first (chicken-and-egg, and each dep compiles in its own subprocess, past the reach of a process-dict flag). An OS env var crosses that subprocess boundary, letting the copy_configs task bootstrap before the real configs exist.
  defp skip_require_config?,
    do: System.get_env("BONFIRE_SKIP_REQUIRE_CONFIG") in ~w(1 true yes)

  @doc """
  Retrieves a configuration value for a key, optionally from a specific OTP app or extension.

  This function can handle single keys or nested key trees and returns the configuration value associated with the key(s). It falls back to a default value if the key is not found.

  ## Examples

      iex> get(:test_key, "default")
      "test_value"

      iex> get([:nested, :key], "default", :bonfire)
      "default"

      iex> get(:missing_key, "default")
      "default"

  """
  Bonfire.Common.ConfigSettingsRegistration.def_registered_macro(
    :get,
    :__get__,
    :config,
    {:keys, :default, :app},
    __MODULE__
  )

  @doc """
  Declares a setting where it is read with `get/3`: the declaration first, then exactly `get/3`'s arguments, and the call reads the value exactly as `get/3` does. For a setting read from the app config (eg. an instance setting shown to guests), declared as `Bonfire.Common.Settings.declare_and_get/4` explains; a declared key is a setting whatever macro reads it.
  """
  Bonfire.Common.ConfigSettingsRegistration.def_declared_macro(
    :declare_and_get,
    :__get__,
    :config,
    {:keys, :default, :app},
    __MODULE__
  )

  def __get__(key_or_keys, default \\ nil, opts_or_otp_app \\ nil)

  # if no extension is specified, use the top-level Bonfire app, or infer from keys
  def __get__(keys_tree, default, opts) when is_list(opts) or is_map(opts) do
    if opts[:type] == :secret do
      {otp_app, keys} =
        case opts[:otp_app] do
          nil -> keys_tree(keys_tree) |> List.pop_at(0)
          otp_app -> {otp_app, List.wrap(keys_tree)}
        end

      Bonfire.Common.Secret.get_instance(keys, default, otp_app, opts)
    else
      __get__(keys_tree, default, opts[:otp_app])
    end
  end

  def __get__(keys_tree, default, _otp_app = nil) do
    {otp_app, keys_tree} = keys_tree(keys_tree) |> List.pop_at(0)

    # debug(keys_tree, "Get config for app #{otp_app}")

    __get__(keys_tree, default, otp_app)
  end

  if Application.compile_env(:bonfire, :env) == :test do
    # NOTE: enables using `ProcessTree` in test env, eg. `Process.put([:bonfire_common, :my_key], :value)`
    def __get__(keys, default, otp_app) when is_atom(otp_app) and is_list(keys) do
      case get_for_process([otp_app] ++ keys, :not_set) do
        :not_set -> get_config(keys, default, otp_app)
        val -> val
      end
    end

    def __get__(key, default, otp_app) when is_atom(otp_app) do
      case get_for_process([otp_app, key], :not_set) do
        :not_set -> get_config(key, default, otp_app)
        val -> val
      end
    end
  else
    def __get__(keys, default, otp_app) when is_atom(otp_app),
      do: get_config(keys, default, otp_app)
  end

  @doc """
  Retrieves the configuration value for a key and raises an error if the value is not found.

  ## Examples

      iex> get!(:test_key)
      "test_value"

      iex> get!(:missing_key, :bonfire_common)
      ** (Bonfire.Common.Config.Error) Missing configuration value: :missing_key with opts: :bonfire_common

  """
  Bonfire.Common.ConfigSettingsRegistration.def_registered_macro(
    :get!,
    :__get__!,
    :config,
    {:keys, :app, :default},
    __MODULE__
  )

  def __get__!(key, opts \\ [], _nothing \\ nil) do
    case __get__(key, nil, opts) do
      nil ->
        compilation_error(
          "Missing configuration value: #{inspect(key, pretty: true)} with opts: #{inspect(opts, pretty: true)}"
        )

      any ->
        any
    end
  end

  @doc """
  Retrieves a configuration value for a specific Bonfire extension or OTP app key.

  This function attempts to get the configuration value for the given key from the specified extension or OTP app. If the key is not found, it falls back to checking the top-level Bonfire app configuration.

  ## Examples

      iex> get_ext(:bonfire_common, :test_key, "default")
      "test_value"

      iex> get_ext(:my_extension, :missing_key, "default")
      "default"

  """
  Bonfire.Common.ConfigSettingsRegistration.def_registered_macro(
    :get_ext,
    :__get_ext__,
    :config,
    {:app, :keys, :default},
    __MODULE__
  )

  def __get_ext__(module_or_otp_app, key, default \\ nil) do
    otp_app = maybe_extension_loaded(module_or_otp_app)
    top_level_otp_app = top_level_otp_app()
    ret = __get__(key, default, otp_app)

    if default == ret and otp_app != top_level_otp_app do
      # fallback to checking for the same config in top-level Bonfire app
      __get__(key, nil, top_level_otp_app) || default
    else
      ret
    end
  end

  @doc """
  Retrieves the configuration value for a specific Bonfire extension or OTP app key and raises an error if the value is not found.

  This function attempts to get the configuration value for the given key from the specified extension or OTP app. If the key is not present or the value is nil, it raises a compilation error.

  ## Examples

      iex> get_ext!(:bonfire_common, :test_key)
      "test_value"

      iex> get_ext!(:my_extension, :missing_key)
      ** (Bonfire.Common.Config.Error) Missing configuration value: [:my_extension, :missing_key]

  """
  Bonfire.Common.ConfigSettingsRegistration.def_registered_macro(
    :get_ext!,
    :__get_ext__!,
    :config,
    {:app, :keys, :default},
    __MODULE__
  )

  def __get_ext__!(module_or_otp_app, key, _default \\ nil) do
    case get_ext(module_or_otp_app, key, nil) do
      nil ->
        compilation_error(
          "Missing configuration value: #{inspect([module_or_otp_app, key], pretty: true)}"
        )

      any ->
        any
    end
  end

  def get_for_process(keys, default \\ nil) do
    # debug(keys, "Get process tree")
    ProcessTree.get(keys, default: default)
  end

  @doc false
  # the plain read of the app env: no process tree, no settings, no secrets
  def get_config(keys_or_key, default, otp_app)

  def get_config([key], default, otp_app), do: get_config(key, default, otp_app)

  def get_config([parent_key | keys], default, otp_app) do
    # debug("get [#{inspect parent_key}, #{inspect keys}] from #{otp_app} or default to #{inspect default}")
    case otp_app
         |> Application.get_env(parent_key)
         |> get_in(keys) do
      nil ->
        default

      any ->
        any
    end
  end

  # a stored `nil` is unset, as for a nested key above (`Application.get_env/3` would return it)
  def get_config(key, default, otp_app) do
    case Application.get_env(otp_app, key) do
      nil -> default
      any -> any
    end
  end

  @doc """
  Retrieves all configuration keys and values for a specific Bonfire extension or OTP app.

  ## Examples

      > get_all(:my_extension)
      [key1: "value1", key2: "value2"]

      > get_all(:another_extension)
      []

  """

  def get_all(module_or_otp_app) do
    otp_app = maybe_extension_loaded(module_or_otp_app)
    Application.get_all_env(otp_app)
  end

  @doc """
  Retrieves all configuration keys and values for a specific Bonfire extension or OTP app and raises an error if no configuration is found.

  ## Examples

      iex> config = get_all!(:bonfire_common)
      iex> is_list(config) and config !=[]
      true

      iex> get_all!(:non_existent_extension)
      ** (Bonfire.Common.Config.Error) Empty configuration for extension: non_existent_extension

  """

  def get_all!(module_or_otp_app) do
    case get_all(module_or_otp_app) do
      nil ->
        compilation_error(
          "Missing configuration for extension: #{maybe_extension_loaded(module_or_otp_app)}"
        )

      [] ->
        compilation_error(
          "Empty configuration for extension: #{maybe_extension_loaded(module_or_otp_app)}"
        )

      any ->
        any
    end
  end

  @doc """
  Sets the configuration value for a key tree.

  ## Examples

      iex> put_tree([bonfire_common: [my_test_key: "test_value"]])
      :ok
      iex> get(:my_test_key, nil, :bonfire_common)
      "test_value"

      > put_tree({:bonfire_common, {Bonfire.Common.Config, %{my_test_key: true}}})
      :ok
      > get([Bonfire.Common.Config, :my_test_key])
      true

  """
  def put_tree(tree, opts \\ [])

  def put_tree(tree, opts) when is_list(tree) or is_map(tree) do
    Enum.each(tree, &put_tree(&1, opts))
  end

  def put_tree({otp_app, tree}, opts) when is_atom(otp_app) and (is_list(tree) or is_map(tree)) do
    Enum.each(tree, fn {k, v} -> do_put_tree([k], v, otp_app, opts) end)
  end

  def put_tree(other, _opts) do
    error(other, "Nothing to put")
  end

  @doc """
  Sets the configuration value for a key or key tree in a specific OTP app or extension.

  This function allows you to set the configuration value for the specified key(s) in the given OTP app or extension. It supports nested configurations.

  ## Examples

      iex> put(:test_key, "test_value")
      :ok
      iex> get(:test_key)
      "test_value"

      iex> put([:test_nested, :key], "value", :bonfire_common)
      :ok
      iex> get([:test_nested, :key], nil, :bonfire_common)
      "value"

      iex> put([Bonfire.Common.Config, :test_key], true)
      :ok
      iex> get([Bonfire.Common.Config, :test_key])
      true

  """
  def put(key, value, otp_app \\ nil)

  def put(keys, value, nil) do
    {otp_app, keys_tree} = keys_tree(keys) |> List.pop_at(0)
    # |> debug("otp_app and keys_tree")

    put(keys_tree, value, otp_app)
  end

  def put([key], value, otp_app), do: put(key, value, otp_app)

  def put([parent_key | keys], value, otp_app) do
    # handle nested config
    value =
      __get__(parent_key, [], otp_app)
      # |> debug("get existing")
      |> put_in(keys_with_fallback(keys), value)

    put_env(otp_app, parent_key, value)
  end

  def put(key, value, otp_app) when is_map(value) do
    # deep merge maps with existing config to avoid overwriting compile-time defaults
    existing = Application.get_env(otp_app, key)

    if is_map(existing) or (is_list(existing) and Keyword.keyword?(existing)),
      do: put_env(otp_app, key, Enums.deep_merge(existing, value, replace_lists: true)),
      else: put_env(otp_app, key, value)
  end

  def put(key, value, otp_app) do
    put_env(otp_app, key, value)
  end

  defp do_put_tree(parent_keys, tree, otp_app, opts) when is_list(tree) do
    # NOTE: `Keyword.keyword?([])` is `true`, so an empty list would otherwise be treated as a
    # keyword subtree and iterated over — writing nothing and silently leaving any previous value
    # in place. An empty list is a leaf value (e.g. clearing a list-valued setting), so `put` it.
    if tree != [] and Keyword.keyword?(tree) do
      Enum.each(tree, fn
        {k, v} -> do_put_tree(parent_keys ++ [k], v, otp_app, opts)
      end)
    else
      put(parent_keys, tree, otp_app)
    end
  end

  defp do_put_tree(parent_keys, tree, otp_app, opts) when is_map(tree) do
    if !opts[:already_prepared] do
      tree
      |> Enums.input_to_atoms(
        discard_unknown_keys: true,
        also_discard_unknown_nested_keys: false
      )
      |> Enums.maybe_to_keyword_list(false, false)
    else
      # Convert maps to keyword lists so they get iterated leaf-by-leaf
      # and merged into existing config, preserving keyword list structure of compile-time defaults.
      # Not forced: a map that can't be a keyword list (string keys without existing atoms,
      # e.g. custom theme palettes keyed by colour name) is kept whole and `put` as-is below,
      # instead of having those entries silently discarded.
      Enums.maybe_to_keyword_list(tree, false, false)
    end
    |> debug("map to put")
    |> case do
      # keep passing opts down so `already_prepared` isn't lost mid-descent
      tree when is_list(tree) -> do_put_tree(parent_keys, tree, otp_app, opts)
      tree -> put(parent_keys, tree, otp_app)
    end
  end

  defp do_put_tree(k, v, otp_app, _opts) do
    # debug(v, inspect k)
    put(k, v, otp_app)
  end

  @doc false
  def put_env(otp_app, key, value) do
    # debug(value, "#{inspect otp_app}: #{inspect key}")
    Application.put_env(otp_app, key, value, persistent: true)
  end

  @doc false
  # puts `value` at `[parent | keys]` of the app env, as nested maps (any key, not only atoms), creating the missing levels. Read it back with `get_config/3`. A level that holds something else than a map is replaced by one.
  def put_nested(otp_app, [parent | keys], value) do
    put_env(otp_app, parent, do_put_nested(get_config(parent, nil, otp_app), keys, value))
  end

  defp do_put_nested(_existing, [], value), do: value

  defp do_put_nested(%{} = map, [key | rest], value) when not is_struct(map),
    do: Map.put(map, key, do_put_nested(Map.get(map, key), rest, value))

  defp do_put_nested(_other, [key | rest], value),
    do: %{key => do_put_nested(nil, rest, value)}

  @doc false
  # the counterpart of `put_nested/3`: removes what is at `[parent | keys]`, and the levels left empty above it
  def delete_nested(otp_app, [parent]),
    do: Application.delete_env(otp_app, parent, persistent: true)

  def delete_nested(otp_app, [parent | keys]) do
    case do_delete_nested(get_config(parent, nil, otp_app), keys) do
      empty when empty == %{} -> Application.delete_env(otp_app, parent, persistent: true)
      tree -> put_env(otp_app, parent, tree)
    end
  end

  defp do_delete_nested(%{} = map, [key]) when not is_struct(map), do: Map.delete(map, key)

  defp do_delete_nested(%{} = map, [key | rest]) when not is_struct(map) do
    case Map.fetch(map, key) do
      {:ok, child} ->
        case do_delete_nested(child, rest) do
          empty when empty == %{} -> Map.delete(map, key)
          updated -> Map.put(map, key, updated)
        end

      :error ->
        map
    end
  end

  defp do_delete_nested(other, _keys), do: other

  defp keys_with_fallback(keys) when is_list(keys) do
    # see https://code.krister.ee/elixir-put_in-deep-empty-map-array/
    access_nil = fn key ->
      fn
        :get, data, next ->
          next.(E.ed(data, key, []))

        :get_and_update, data, next ->
          data = config_level(data)

          value =
            case List.keyfind(data, key, 0) do
              {_, value} -> value
              nil -> []
            end

          case next.(value) do
            {get, update} -> {get, List.keystore(data, key, 0, {key, update})}
            :pop -> {value, List.keydelete(data, key, 0)}
          end
      end
    end

    Enum.map(keys, fn k -> access_nil.(k) end)
  end

  # a config level as `{key, value}` pairs. It can be stored as a map, or with string keys (instance settings saved or loaded while a key's atom didn't exist yet, eg. a custom widget's id): each string key becomes its atom when there is one, else stays a string, and a key stored both ways ends up once
  defp config_level(nil), do: []

  defp config_level(data) when is_map(data) or is_list(data) do
    if Keyword.keyword?(data) do
      data
    else
      Enum.reduce(data, [], fn
        {key, value}, acc ->
          key = existing_atom_or_string(key)
          List.keystore(acc, key, 0, {key, value})

        _, acc ->
          acc
      end)
    end
  end

  defp config_level(_), do: []

  defp existing_atom_or_string(key) when is_binary(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> key
  end

  defp existing_atom_or_string(key), do: key

  @doc """
  Deletes the configuration value for a key in a specific OTP app or extension.

  This function removes the configuration value for the given key from the specified OTP app or extension.

  ## Examples

      iex> delete(:key)
      :ok

      iex> delete([:nested, :key], :my_app)
      :ok

  """
  def delete(key, otp_app \\ top_level_otp_app())

  def delete([key], otp_app), do: delete(key, otp_app)

  def delete([parent_key | keys], otp_app) do
    {_, parent} =
      __get__(parent_key, [], otp_app)
      |> get_and_update_in(keys, fn _ -> :pop end)

    put_env(otp_app, parent_key, parent)
  end

  def delete(key, otp_app) do
    Application.delete_env(otp_app, key, persistent: true)
  end

  @doc """
  Constructs a key path for configuration settings, which always starts with an app or extension name. It starts with the main OTP app or extension and includes additional keys as specified.

      > keys_tree([:bonfire_me, Bonfire.Me.Users])
      [:bonfire_me, Bonfire.Me.Users]

      > keys_tree(Bonfire.Me.Users)
      [:bonfire_me, Bonfire.Me.Users]

      > keys_tree(:bonfire_me)
      [:bonfire_me]

      > keys_tree(:random_atom)
      [:bonfire_common, :random_atom]

      >keys_tree([:random_atom, :sub_key])
      [:bonfire_common, :random_atom, :sub_key]
  """
  def keys_tree(keys) when is_list(keys) do
    maybe_module_or_otp_app = List.first(keys)

    otp_app = maybe_extension_loaded!(maybe_module_or_otp_app) || top_level_otp_app()

    if maybe_module_or_otp_app != otp_app do
      # add the module name to the key tree
      [otp_app] ++ keys
    else
      keys
    end
  end

  def keys_tree({maybe_module_or_otp_app, tree}) do
    otp_app =
      maybe_extension_loaded!(maybe_module_or_otp_app) ||
        debug(
          top_level_otp_app(),
          "otp_app for #{inspect(maybe_module_or_otp_app)}"
        )

    if maybe_module_or_otp_app != otp_app do
      # add the module name to the key tree
      {otp_app, Map.new([{maybe_module_or_otp_app, tree}])}
    else
      {maybe_module_or_otp_app, tree}
    end
  end

  def keys_tree(key), do: keys_tree([key])

  # some aliases to specific config keys for convienience

  @doc """
  Retrieves the Ecto repository module for the application.

  This function first attempts to fetch the Ecto repository module from the `:ecto_repo_module` key in the process dictionary. If not found, it retrieves the value from the application configuration, and defaults to `Bonfire.Common.Repo` if not configured.

  ## Examples

      iex> repo()
      Bonfire.Common.Repo
  """

  if Application.compile_env(:bonfire, :env) in [:test, :dev] do
    def repo,
      do: ProcessTree.get(:ecto_repo_module) || migration_runner_repo() || default_repo_module()

    # When running inside an Ecto migration, use the repo from the migration runner
    # so that migrations for TestInstanceRepo use the correct repo.
    defp migration_runner_repo do
      case ProcessTree.get(:ecto_migration) do
        %{runner: _} -> Ecto.Migration.Runner.repo()
        _ -> nil
      end
    end
  else
    # `repo()` is called on every query path, and a `ProcessTree` MISS walks the whole process
    # ancestry via cross-process `Process.info` — so in prod (the pdict swap serves
    # TestInstanceRepo / dance tests) resolve statically from config.
    def repo, do: default_repo_module()
  end

  defp default_repo_module(read_only? \\ repo_read_only?()) do
    module =
      if read_only? do
        Bonfire.Common.ReadOnlyRepo
      else
        __get__(:repo_module, Bonfire.Common.Repo)
      end

    Process.put(:ecto_repo_module, module)

    module
  end

  def repo_read_only? do
    # WIP: still need to add config on ReadOnlyRepo
    __get__(:repo_read_only, false)
  end

  def repo_read_only_put!(_, enable? \\ true)

  def repo_read_only_put!(:process, enable?) do
    Process.put(:repo_read_only, enable?)
    default_repo_module(enable?)
  end

  def repo_read_only_put!(:global, enable?) do
    put(:repo_read_only, enable?)
    repo_read_only_put!(:process, enable?)
  end

  @doc """
  Retrieves the Phoenix endpoint module for the application.

  This function first attempts to fetch the Phoenix endpoint module from the `:phoenix_endpoint_module` key in the process dictionary. If not found, it retrieves the value from the application configuration, defaulting to `Bonfire.Web.Endpoint` if not configured.

  ## Examples

      iex> endpoint_module()
      Bonfire.Web.Endpoint

  """
  if Application.compile_env(:bonfire, :env) in [:test, :dev] do
    def endpoint_module,
      do:
        ProcessTree.get(:phoenix_endpoint_module) ||
          __get__(:endpoint_module, Bonfire.Web.Endpoint)
  else
    # same rationale as `repo/0`: no ProcessTree ancestor walks in prod
    def endpoint_module, do: __get__(:endpoint_module, Bonfire.Web.Endpoint)
  end

  @doc """
  Retrieves the environment configuration for the application.

  This function returns the value of the `:env` configuration key for the application.

  ## Examples

      iex> env()
      :test
  """
  def env, do: __get__(:env)
end

# finally, check that bonfire_common is configured, required so that this module can function
Bonfire.Common.Config.require_extension_config!(:bonfire_common)
