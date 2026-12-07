defmodule Bonfire.Common.Settings do
  @moduledoc """
  Helpers to get app/extension settings, or to override a config key.

  This module provides functionality for fetching and updating application and extension settings. The process for fetching settings follows a bottom-up system of overrides:

  1. **User-specific settings:**
    If `opts` contains `current_user`, settings are fetched from the user's settings.

  2. **Account-specific settings:**
    If no settings are found for the user and `opts` contains `current_account`, settings are fetched from the account's settings.

  3. **Instance-specific settings:**
     NOTE: Changes to instance settings are stored both in the database and the OTP app config/application environment, and are loaded from the DB into OTP config at app startup by `Bonfire.Common.Settings.LoadInstanceConfig`.

  4. **Default OTP config:**
    If no settings are found at the user or account level, instance settings are loaded from OTP application configuration via `Bonfire.Common.Config`.

  5. **Default value:**
    If no settings are found in the previous steps, the provided `default` value is returned.

  """

  import Bonfire.Common.Utils
  use Arrows
  Bonfire.Common.Utils.__common_utils__()
  Bonfire.Common.Utils.__localise__()
  use Bonfire.Common.ConfigSettingsRegistration
  use Bonfire.Common.Repo
  # import Bonfire.Me.Integration
  alias Bonfire.Common.Extend
  alias Bonfire.Common.ConfigSettingsRegistry
  alias Bonfire.Common.Secret
  alias Bonfire.Common.Settings.ValueType
  use Bonfire.Common.Config

  @missing_user_hint "You should pass a current_user and/or current_account (with settings assoc preloaded) in `opts` depending on what scope of Settings you want for OTP app"

  # Disabled: load hooks are declared by modules implementing `Bonfire.Common.SettingsHookModule` now, not accumulated here at compile time (this module cannot name the extensions that own the settings).
  # Accumulate hook paths at compile time
  # Module.register_attribute(__MODULE__, :hook_paths, accumulate: true)

  @doc """
  Get settings value for a config key (optionally from a specific OTP app or Bonfire extension)
  These two calls have the same result (i.e. specifying a module as the first key will add the OTP app of that module as the first key):
  `get([:bonfire_me, Bonfire.Me.Users])`
  `get(Bonfire.Me.Users)`

  Same with these two (i.e. not specifying a module or app as the first key will default to the main OTP app):
  `get([:random_atom, :sub_key])`
  `get([:bonfire, :random_atom, :sub_key])`

  Retrieves the setting value for a given config key or nested key path.

  As explained above, this function checks settings in the following order:
  1. **User settings** (if `opts` contains `current_user`).
  2. **Account settings** (if `opts` contains `current_account` and no user settings are found).
  3. **Instance settings**.
  4. **OTP application config (includes compile time and runtime config)**.
  5. **Default value** (if no settings are found).

  ## Examples

      iex> get(:test_key)
      "test_value"

      iex> get([:non_existing_extension, :sub_key])
      nil

      iex> get(:non_existing_key, "default")
      "default"

      > get(:otp_app)
      :bonfire

      > get([:bonfire_common, :otp_app])
      :bonfire

      iex> get([Bonfire.Common.Localise.Cldr, :gettext])
      Bonfire.Common.Localise.Gettext

      > get([:bonfire_common, Bonfire.Common.Localise.Cldr, :gettext])
      Bonfire.Common.Localise.Gettext

  ## Options
    * `:otp_app` - Optionally specifies the OTP application for which to fetch settings. If none is specified, it will look at the (first) key and check if it references a known OTP application (i.e. an extension) or a module, in which case it will fetch settings from that application. Otherwise it will look in the configured top-level OTP app (see `Config.top_level_otp_app/0`).
    * `:scope` - Optionally defines the scope for settings retrieval (e.g., `:user`, `:account`, or `:instance`).
    * `:default_from_env` - The name of an environment variable (`VAR_FILE` works too) that is the baseline: used when nothing is stored or configured for the key, in place of the `default`. It comes back as the string it is (no casting yet, see the TODO at `env_default/2`).
    * `:track_overrides` - `true` makes `Bonfire.Common.Settings.Baseline` record that the instance overrides the key even when no config file or environment variable set it below (`Baseline.overridden?/2` is then exact for the key; `type: :secret` implies it). Cost: one entry in the baseline store for each such key the instance has stored.
    * `:type` - `:secret` marks the key as a secret, wherever it is read or written: `set/2` and `put/3` encrypt its value with `Bonfire.Common.Vault` (the read-site registry knows the key, see `Bonfire.Common.ConfigSettingsRegistry.secrets/0`), a read of it without `type: :secret` gets the stored ciphertext, and a read with `type: :secret` returns a `Bonfire.Common.Secret` (opened with `Secret.reveal/1` where it is used) holding the most specific value, with where it came from in `Secret.source/1`: the current user's own (`:user`), the instance's stored one (`:instance`), or the layers below: the plain value in the app config, from the config files or the runtime config (`{:default_from_env, var}` when the read names the variable, else `:config`), then the variable itself (`{:default_from_env, var}`). The instance's stored value overwrites the config key in the app config (as ciphertext), and removing it puts the layer below back (see `Bonfire.Common.Settings.Baseline`).
  """
  Bonfire.Common.ConfigSettingsRegistration.def_registered_macro(
    :get,
    :__get__,
    :settings,
    {:keys, :default, :opts},
    __MODULE__
  )

  @doc """
  Declares a setting where it is read: the first argument is the declaration, then exactly `get/3`'s arguments, and the call reads the value exactly as `get/3` does (the declaration exists only at compile time, in `Bonfire.Common.ConfigSettingsRegistry`).

      Settings.declare_and_get(
        [category: :appearance, name: l("Accent"), scopes: [:user, :instance],
         type: {:enum, ~w(blue ember moss plum ink)}],
        [:ui, :theme, :accent], nil, context
      )

  One read site per key declares it; the other reads stay `get/3`. The declaration is metadata (`name:`, `description:`, `category:`, `group:`, `keywords:`) plus two rules that `set/2`, `put/3` and `put_raw/3` apply to every write of the key:

    * `type:` - the value type, which a write is cast to and checked against (see `Bonfire.Common.Settings.ValueType`), with `min:` and `max:` where the type takes them. A literal type that isn't one is a compile error. Not to be confused with the read option `type: :secret`, which stays an option of the read.
    * `scopes:` - the scopes the key may be stored at (eg. `[:instance]`, or `[:user, :instance]` for a member setting whose instance value is the default); a write at another scope is refused. `:user` also allows the account scope.

  A write that breaks either rule is refused whole, with an `{:error, message}` naming each key. The module must `use Bonfire.Common.Settings`, or this is a compile error.
  """
  Bonfire.Common.ConfigSettingsRegistration.def_declared_macro(
    :declare_and_get,
    :__get__,
    :settings,
    {:keys, :default, :opts},
    __MODULE__
  )

  @doc """
  Declares a setting that has no static read site (keys built at runtime), with the same declaration as `declare_and_get/4`. Call it in the module body. A `:*` segment stands for any one segment, so one declaration covers eg. every homepage widget: `declare_key([Bonfire.UI.Social.HomeLive, :include, :*], type: :boolean, scopes: [:user, :instance])`. A `:*` can't be the first segment (the first one decides the OTP app). A key declared exactly wins over a wildcard.
  """
  defmacro declare_key(keys, declaration) do
    Bonfire.Common.ConfigSettingsRegistration.register_declaration_only(
      :settings,
      keys,
      declaration,
      __CALLER__
    )
  end

  @doc """
  Declares a settings category, the placement that declarations name with `category:`: `declare_settings_category(:identity, name: l("Identity"), description: l("..."))`. Call it in the module body. `parent:` names the category it sits under (`declare_settings_category(:thread_sorting, name: l("Sorting"), parent: :discussions)`), which makes the categories a tree (`Bonfire.Common.ConfigSettingsRegistry.category_tree/0`); a category with no `parent:` is a root. A category that declarations name but nobody declares gets a label made from its name (see `Bonfire.Common.ConfigSettingsRegistry.category/1`).
  """
  defmacro declare_settings_category(slug, declaration) do
    Bonfire.Common.ConfigSettingsRegistration.register_declaration_only(
      :category,
      [slug],
      declaration,
      __CALLER__
    )
  end

  @doc """
  Declares who may open an instance settings tab (`/settings/instance/<slug>`) that is not a settings category, eg. a management page: `declare_instance_tab(:flags, access: [edit: :mediate])`, with `access:` as a key's (`edit:` and `read:` verbs). Call it in the body of the module that renders the tab, in the extension that owns it. `Bonfire.UI.Me.InstanceSettings.access/2` reads it (through `Bonfire.Common.ConfigSettingsRegistry.instance_tab_access/1`); a tab nobody declared opens with `[edit: :configure]`.
  """
  defmacro declare_instance_tab(slug, declaration) do
    Bonfire.Common.ConfigSettingsRegistration.register_declaration_only(
      :instance_tab,
      [slug],
      declaration,
      __CALLER__
    )
  end

  def __get__(key, default \\ nil, opts \\ [])

  def __get__(keys, default, opts) when is_list(keys) do
    opts = Utils.to_options(opts)

    {otp_app, keys_tree} =
      case opts[:otp_app] do
        nil ->
          Config.keys_tree(keys)
          |> List.pop_at(0)

        otp_app ->
          {otp_app, keys}
      end

    # info(keys_tree, "Get settings in #{inspect(otp_app)} for", trace_skip: 1)

    if opts[:type] == :secret,
      do: get_secret(keys_tree, default, otp_app, opts),
      else: get_settings(keys_tree, env_default(opts, default), otp_app, opts)
  end

  def __get__(key, default, opts) do
    __get__([key], default, opts)
  end

  # With the option `default_from_env: "VAR"`, the environment variable (read with `Bonfire.Common.EnvSecrets.env_or_file/1`, so `VAR_FILE` works too) is the baseline: what the read gives when nothing is stored or configured for the key, in place of the code's default. The value is the string the variable holds.
  # TODO: cast it to the setting's type once the settings overhaul's `type:` declares one (an integer, a boolean)
  defp env_default(opts, default) do
    with var when is_binary(var) <- opts[:default_from_env],
         value when is_binary(value) <- Bonfire.Common.EnvSecrets.env_or_file(var),
         true <- String.trim(value) != "" do
      value
    else
      _ -> default
    end
  end

  # A read with `type: :secret`: the most specific value set, as a `Bonfire.Common.Secret` that says where it came from (`Secret.source/1`), or the default when none is. The layers, most specific first: the current user's own (`:user`), the instance's stored value (`:instance`), then the layers the app config holds below it, which are read from the config key itself (the config files, then the environment as `config/runtime.exs` fills it: `{:default_from_env, var}` when the read names the variable, else `:config`), then `default_from_env:` itself (the variable, whose `_FILE` variant is read too, for a key the runtime config does not fill). A stored value is the vault's ciphertext (see `encrypt_secrets/1`); one that cannot be decrypted (the vault's key changed) is logged and skipped, so the layer below applies.
  # The user's layer is asked only with a `current_user` in the options; `scope: :instance` skips it.
  defp get_secret(keys, default, otp_app, opts) do
    own =
      if opts[:scope] != :instance and not is_nil(current_user(opts)),
        do:
          stored_secret(
            keys,
            otp_app,
            [current_user: current_user(opts), one_scope_only: true],
            :user
          )

    own ||
      case instance_secret(keys, otp_app, opts) do
        {:ok, secret} -> secret
        # the instance cleared it: the layers below are not asked
        :cleared -> default
        :none -> secret_default(opts) || default
      end
  end

  # The app config holds one value for the key, the top layer's: the instance's ciphertext when the key is overridden (`Baseline.overridden?/2`), else a plain value of the config files or the environment.
  defp instance_secret(keys, otp_app, opts) do
    stored = get_settings(keys, nil, otp_app, scope: :instance)

    if Bonfire.Common.Settings.Baseline.overridden?(otp_app, keys) do
      case stored do
        text when is_binary(text) and text != "" ->
          case Secret.decrypt(text, :instance) do
            {:ok, secret} ->
              {:ok, secret}

            {:error, _} ->
              error(
                keys,
                "a stored secret setting could not be decrypted, so the layer below is used"
              )

              below_secret(Bonfire.Common.Settings.Baseline.get(otp_app, keys), opts)
          end

        _ ->
          :cleared
      end
    else
      below_secret({:ok, stored}, opts)
    end
  end

  defp below_secret({:ok, value}, opts) when is_binary(value) do
    if String.trim(value) != "",
      do:
        {:ok,
         Secret.new(
           value,
           if(var = opts[:default_from_env], do: {:default_from_env, var}, else: :config)
         )},
      else: :none
  end

  defp below_secret(_nothing, _opts), do: :none

  defp stored_secret(keys, otp_app, opts, source) do
    case get_settings(keys, nil, otp_app, opts) do
      stored when is_binary(stored) and stored != "" ->
        case Secret.decrypt(stored, source) do
          {:ok, secret} ->
            secret

          {:error, _} ->
            error(
              keys,
              "a stored secret setting could not be decrypted, so the next layer is used"
            )

            nil
        end

      _ ->
        nil
    end
  end

  defp secret_default(opts) do
    with var when is_binary(var) <- opts[:default_from_env],
         value when is_binary(value) <- Bonfire.Common.EnvSecrets.env_or_file(var),
         true <- String.trim(value) != "" do
      Secret.new(value, {:default_from_env, var})
    else
      _ -> nil
    end
  end

  if Config.env() == :test do
    # NOTE: enables using `ProcessTree` in test env, eg. `Process.put([:bonfire_common, :my_key], :value)`
    defp get_settings(keys, default, otp_app, opts) when is_list(keys) do
      case get_for_process([otp_app] ++ keys, :not_set) do
        :not_set -> do_get_settings(keys, default, otp_app, opts)
        val -> val
      end
    end

    defp get_settings(key, default, otp_app, opts) do
      case get_for_process([otp_app, key], :not_set) do
        :not_set -> do_get_settings(key, default, otp_app, opts)
        val -> val
      end
    end
  else
    defp get_settings(keys, default, otp_app, opts),
      do: do_get_settings(keys, default, otp_app, opts)
  end

  def get_for_process(keys, default \\ nil), do: ProcessTree.get(keys, default: default)

  @default_process_override_namespaces [
    :bonfire_common,
    :bonfire,
    :activity_pub,
    :bonfire_federate_activitypub,
    :bonfire_social
  ]

  @doc """
  Clears process-dictionary config/settings overrides (the `Process.put/2` entries that back
  `ProcessTree`-based overrides in test/runtime), so a stale process-scoped value can't bleed into
  later work via process inheritance (e.g. an override set in a `setup_all` process that test
  processes inherit as an ancestor).

  Deletes only the bare `:federating` key and list keys whose head atom is in `namespaces` (default:
  known Bonfire/AP namespaces) — leaving ExUnit/DBConnection/Sandbox and `$ancestors`/`$callers`
  keys untouched. Pass a custom `namespaces` list to extend the set.
  """
  def reset_process_overrides(namespaces \\ @default_process_override_namespaces) do
    Process.get()
    |> Enum.each(fn
      {:federating, _} ->
        Process.delete(:federating)

      {[head | _] = key, _} when is_atom(head) ->
        if head in namespaces, do: Process.delete(key)

      _ ->
        :ok
    end)

    :ok
  end

  defp do_get_settings(keys, default, otp_app, opts) do
    case get_for_ext(otp_app, opts) do
      [] ->
        default

      nil ->
        default

      result ->
        if keys != [] do
          do_get_in(result, keys, default)
          # |> debug()
        else
          maybe_fallback(result, default)
        end
    end
  end

  @doc """
  Retrieves the setting value for a given config key like in `get/3`, but raises an exception if the key is not found, ensuring that the setting must be present.

  ## Examples

      iex> get!(:test_key)
      "test_value"

      iex> get!(:non_existing_key)
      ** (RuntimeError) Missing setting or configuration value: :non_existing_key

  """
  Bonfire.Common.ConfigSettingsRegistration.def_registered_macro(
    :get!,
    :__get__!,
    :config,
    {:keys, :opts, :default},
    __MODULE__
  )

  def __get__!(key, opts \\ [], _default \\ nil) do
    case get(key, nil, opts) do
      nil ->
        raise "Missing setting or configuration value: #{inspect(key, pretty: true)}"

      value ->
        value
    end
  end

  @doc """
  Retrieves a value from nested data structures using a list of keys.

  This function supports various data types and handles errors gracefully:
  - For keyword lists, it uses Elixir's built-in `get_in/2` function
  - For maps and lists, it uses a custom traversal function `ed/3`
  - Falls back to the provided default value when the key path doesn't exist

  ## Examples

      iex> do_get_in([foo: [bar: "value"]], [:foo, :bar], "default")
      "value"

      iex> do_get_in(%{foo: %{bar: "value"}}, [:foo, :bar], "default")
      "value"

      iex> do_get_in([foo: %{bar: "value"}], [:foo, :bar], "default")
      "value"

      iex> do_get_in(%{foo: [bar: "value"]}, [:foo, :bar], "default")
      "value"

      iex> do_get_in([foo: [bar: "value"]], [:foo, :missing], "default")
      "default"

      iex> do_get_in(%{foo: %{bar: "value"}}, [:foo, :missing], "default")
      "default"

      iex> do_get_in("invalid", [:foo], "default")
      "default"

  """
  def do_get_in(result, keys_tree, default) when is_list(keys_tree) do
    # debug(keys_tree, "lookup settings", trace_skip: 2)

    if is_list(result) and Keyword.keyword?(result) do
      # Enums.get_in_access_keys(result, keys_tree, :not_set)
      get_in(result, keys_tree)
      |> maybe_fallback(default)

      # |> debug("settings for #{inspect(keys_tree)}", trace_skip: 2)
    else
      if is_map(result) or is_list(result) do
        lookup =
          if is_list(result) and Enum.all?(result, &match?({_, _}, &1)),
            do: Map.new(result),
            else: result

        ed(lookup, keys_tree, nil)
        |> maybe_fallback(default)

        # |> debug("settings for #{inspect(keys_tree)}", trace_skip: 2)
      else
        error(result, "Settings are in an invalid structure and can't be used", trace_skip: 2)
        default
      end
    end
  rescue
    error in ArgumentError ->
      error(error, "get_in failed, try with `ed`", trace_skip: 2)

      ed(result, keys_tree, nil)
      |> maybe_fallback(default)

    error in FunctionClauseError ->
      error(error, "get_in failed, try with `ed`", trace_skip: 2)

      ed(result, keys_tree, nil)
      |> maybe_fallback(default)
  end

  def do_get_in(_result, keys_tree, default) do
    error(keys_tree, "Invalid keys_tree, cannot lookup the setting")
    default
  end

  defp maybe_fallback(val, fallback, fallback_value \\ nil)
  defp maybe_fallback(fallback_value, fallback, fallback_value), do: fallback
  defp maybe_fallback("", fallback, _), do: fallback
  defp maybe_fallback(val, _, _), do: val

  defp the_otp_app(module_or_otp_app),
    do: Extend.maybe_extension_loaded!(module_or_otp_app) || Config.top_level_otp_app()

  defp get_for_ext(module_or_otp_app, opts) do
    if e(opts, :one_scope_only, false) do
      the_otp_app(module_or_otp_app)
      |> fetch_one_scope(opts)
    else
      get_merged_ext(module_or_otp_app, opts)
    end
  end

  # Get all config keys/values for a Bonfire extension or OTP app
  defp get_merged_ext(module_or_otp_app, opts) do
    the_otp_app(module_or_otp_app)
    |> fetch_all_scopes(opts)
    |> deep_merge_reduce()

    # |> debug("domino-merged settings for #{inspect(otp_app)}")
  end

  # defp get_merged_ext!(module_or_otp_app, opts \\ []) do
  #   case get_merged_ext(module_or_otp_app, opts) do
  #     nil ->
  #       raise "Missing settings or configuration for extension: #{inspect(module_or_otp_app, pretty: true)}"
  #       []

  #     value ->
  #       value
  #   end
  # end

  # @doc "Fetch all config & settings, both from Mix.Config and DB. Order matters! current_user > current_account > instance > Config"
  defp fetch_all_scopes(otp_app, opts) do
    # debug(opts, "opts")
    current_user = current_user(opts)
    current_user_id = id(current_user) || current_user_id(opts)
    current_account = current_account(opts)
    current_account_id = id(current_account) || current_account_id(opts)
    scope = e(opts, :scope, nil) || if is_atom(opts), do: opts
    scope_id = if scope != :instance, do: id(scope)
    # debug(current_user, "current_user")
    # debug(current_account, "current_account")

    no_struct? =
      scope != :instance and not is_map(current_user) and not is_map(current_account) and
        not is_map(scope)

    unloaded_settings? =
      (is_struct(current_user) and Map.has_key?(current_user, :settings) and
         not Ecto.assoc_loaded?(current_user.settings)) or
        (is_struct(current_account) and Map.has_key?(current_account, :settings) and
           not Ecto.assoc_loaded?(current_account.settings))

    cond do
      # a signed-in user the settings can't be read for: only its id (or its settings not loaded) was passed
      unloaded_settings? or (no_struct? and (current_user_id || current_account_id)) ->
        notice(otp_app, @missing_user_hint, trace_limit: 7)

      # no user, account or id at all (a guest, a background job): nothing is missing, there are just no personal settings to read
      no_struct? ->
        debug(otp_app, @missing_user_hint)

      true ->
        :ok
    end

    #  |> debug()
    ([
       Config.get_all(otp_app)
     ] ++
       [
         if(current_account,
           do:
             maybe_fetch(current_account, opts)
             |> settings_data_for_app(otp_app)
         )
       ] ++
       [
         if(current_user,
           do:
             maybe_fetch(current_user, opts)
             |> settings_data_for_app(otp_app)
           #  |> debug()
         )
         #  |> debug()
       ] ++
       if(is_map(scope) and scope_id != current_user_id and scope_id != current_account_id,
         do: [
           maybe_fetch(scope, opts)
           |> settings_data_for_app(otp_app)
         ],
         else: []
       ))
    # |> debug()
    |> filter_empty([])

    # |> debug("list of different configs and settings for #{inspect(otp_app)}")
  end

  defp fetch_one_scope(otp_app, opts) do
    # debug(opts, "opts")
    # a scope named as text (eg. "user" or "instance" from a settings form) is that scope, as it is for a write (`resolve_scope/2`), not an id
    scope = maybe_to_atom(e(opts, :scope, nil))

    cond do
      scope == :instance ->
        instance_scope_settings(otp_app, opts)

      is_map(scope) ->
        maybe_fetch(scope, opts)
        |> settings_data_for_app(otp_app)

      # an ID as scope: fetched with `preload: true`, else `maybe_fetch/2` flags the caller
      is_binary(scope) ->
        maybe_fetch(scope, opts)
        |> settings_data_for_app(otp_app)

      true ->
        fetch_one_user_or_account_scope(otp_app, opts)
    end
  end

  defp fetch_one_user_or_account_scope(otp_app, opts) do
    case current_user(opts) do
      nil ->
        # the account is only looked up when there is no user
        case current_account(opts) do
          nil ->
            case current_user_id(opts) || current_account_id(opts) do
              nil ->
                debug(otp_app, "No user or account provided in opts, using instance settings")
                instance_scope_settings(otp_app, opts)

              id ->
                # with `preload: true` their settings can still be fetched by id, at the cost of one more query
                if e(opts, :preload, nil) do
                  maybe_fetch(id, opts) |> settings_data_for_app(otp_app)
                else
                  # flags the caller (raises in test): it should pass the user or account with its settings
                  err(otp_app, @missing_user_hint)

                  instance_scope_settings(otp_app, opts)
                end
            end

          current_account ->
            debug("Fetching settings for current account")

            maybe_fetch(current_account, opts)
            |> settings_data_for_app(otp_app)
        end

      current_user ->
        debug("Fetching settings for current user")

        maybe_fetch(current_user, opts)
        |> settings_data_for_app(otp_app)
    end

    # |> debug("config/settings for #{inspect(otp_app)}")
  end

  if Config.env() == :test do
    # In dance test context (TestInstanceRepo active), read instance settings from DB so
    # that two separate-DB instances have independent federation modes.
    # For regular tests (primary repo), fall back to Config.get_all so that Config.put
    # in tests is visible to Settings.get (same behaviour as production).
    defp instance_scope_settings(otp_app, opts) do
      if repo() == Bonfire.Common.TestInstanceRepo do
        scope_id = instance_scope()

        result =
          maybe_fetch(scope_id, [preload: true] ++ opts)
          |> settings_data_for_app(otp_app)

        debug(
          "instance_scope_settings: repo=#{inspect(repo())}, scope_id=#{inspect(scope_id)}, result_keys=#{inspect(is_map(result) and Map.keys(result))}"
        )

        result
      else
        Config.get_all(otp_app)
      end
    end

    # In dance test context: skip writing to Application config to avoid bleeding one
    # instance's settings into the other via shared Application config.
    # In regular tests: write normally so Settings.put is visible to Settings.get.
    defp save_instance_settings_to_app_config(new_data, opts) do
      if repo() != Bonfire.Common.TestInstanceRepo do
        do_save_instance_settings_to_app_config(new_data, opts)
      end
    end
  else
    defp instance_scope_settings(otp_app, _opts), do: Config.get_all(otp_app)

    defp save_instance_settings_to_app_config(new_data, opts),
      do: do_save_instance_settings_to_app_config(new_data, opts)
  end

  defp do_save_instance_settings_to_app_config(new_data, opts) do
    if delete_key = opts[:delete_key] do
      Config.delete(delete_key, opts[:otp_app])
      # the layers below (config files, then the environment) apply again, with no restart
      Bonfire.Common.Settings.Baseline.restore(opts[:otp_app], delete_key)
    else
      # Config never re-runs load hooks on read, so what goes in is the hooked copy (the database keeps the raw data)
      hooked = Bonfire.Common.SettingsHookModule.apply_hooks(new_data)
      # what the stored settings are about to overwrite is kept, so removing one can put it back
      Bonfire.Common.Settings.Baseline.snapshot(hooked, opts[:stored_before])

      hooked
      |> Config.put_tree(already_prepared: true)
      |> debug("put in config")
    end
  end

  # the stored data as written, without load hooks: this is what gets merged and persisted by `upsert`
  defp settings_data(%{json: %{} = json_data} = _settings) when json_data != %{} do
    json_data
  end

  defp settings_data(_) do
    []
  end

  # only the hooks of the app being read run (a read for any other app costs a table lookup), so an unrelated `Settings.get` no longer pays for them
  defp settings_data_for_app(settings, otp_app) do
    settings_data(settings)
    |> Bonfire.Common.SettingsHookModule.apply_hooks(otp_app)
    |> e(otp_app, nil)
  end

  # not including this line in fetch_all_scopes because load_instance_settings preloads it into Config
  # [load_instance_settings() |> e(otp_app, nil) ] # should already be loaded in Config

  def load_instance_settings() do
    maybe_fetch(instance_scope(), preload: true)
    |> settings_data()
    # runs once, as the settings go into Config, which never re-runs hooks on read
    |> Bonfire.Common.SettingsHookModule.apply_hooks()
  end

  # defp maybe_fetch(scope, opts)

  defp maybe_fetch({_scope, scoped} = _scope_tuple, opts) do
    maybe_fetch(scoped, opts)
  end

  defp maybe_fetch(scope_id, opts) when is_binary(scope_id) do
    cond do
      e(opts, :preload, nil) ->
        do_fetch(scope_id)

      # reached from `maybe_fetch/2` with a scope object whose settings aren't loaded: `maybe_warn_not_fetched/2` reports that, the caller didn't pass an ID
      e(opts, :recursing, nil) ->
        nil

      true ->
        # flags the caller (raises in test): it passed an ID as scope
        err(
          scope_id,
          "cannot lookup Settings since an ID was provided as scope instead of an object with Settings preloaded"
        )

        nil
    end
  end

  defp maybe_fetch(scope, opts) when is_map(scope) do
    case id(scope) do
      nil ->
        # if is_map(scope) or Keyword.keyword?(scope) do
        #   scope
        # else

        error(
          scope,
          "no ID for scope"
        )

        nil

      # end

      scope_id ->
        settings =
          case scope do
            # with `preload: true` a nil fetch means the object has no settings stored yet (eg. a new user), not that the caller forgot to load them
            %{settings: %Ecto.Association.NotLoaded{}} ->
              maybe_fetch(scope_id, opts ++ [recursing: true]) ||
                maybe_warn_not_fetched(scope, opts[:recursing] || opts[:preload])

            %{settings: settings} ->
              settings

            _ ->
              maybe_fetch(scope_id, opts ++ [recursing: true]) ||
                maybe_warn_not_fetched(scope, opts[:recursing] || opts[:preload])
          end

        # Logs nothing. This used to pipe the settings into `info/2`, which printed the user's whole settings struct on every `Settings.get`: where the log level is `info` that costs more the more the user has stored (eg. a long list of keywords), many times per page.
        # |> info("settings maybe_fetched for #{scope_id}")
        # info(scope_id, "settings maybe_fetched for")

        settings
    end
  end

  defp maybe_fetch(scope, _opts) do
    warn(scope, "invalid scope")
    nil
  end

  # flags the caller (raises in test): it should pass the scope object with its settings loaded, or `preload: true`
  defp maybe_warn_not_fetched(scope, nil) do
    err(
      Types.object_type(scope),
      "cannot lookup Settings since they aren't preloaded in scoped object"
    )

    nil
  end

  defp maybe_warn_not_fetched(_, _), do: nil

  defp do_fetch(id) do
    query_filter(Bonfire.Data.Identity.Settings, %{id: id})
    # |> proload([:pointer]) # workaround for error "attempting to cast or change association `pointer` from `Bonfire.Data.Identity.Settings` that was not loaded. Please preload your associations before manipulating them through changesets"
    |> repo().maybe_one()
  end

  @doc """
  Sets a value for a specific key or list of nested keys.

  This function updates the configuration with the provided value. You can specify a single key or a list of nested keys.

  ## Examples

      # when no scope or current_user are passed in opts:
      > put(:some_key, "new_value")
      {:error, "You need to be authenticated to change settings."}

      # when the scope is :instance but an admin isn't passed as current_user in opts:
      > put(:some_key, "new_value", scope: :instance)
      ** (Bonfire.Fail) You do not have permission to change instance settings. Please contact an admin.

      > {:ok, %Bonfire.Data.Identity.Settings{}} = put(:some_key, "new_value", skip_boundary_check: true, scope: :instance)

      > {:ok, %Bonfire.Data.Identity.Settings{}} = put([:top_key, :sub_key], "new_value", skip_boundary_check: true, scope: "instance")

  ## Options
    * `:otp_app` - Specifies the OTP application for which to set settings. If not specified, it decides where to put it using the same logic as `get/3`.
    * `:scope` - Defines the scope for settings (e.g., `:user`, `:account`, or `:instance`). An object (such as a group) or its id needs a `current_user` that can `:configure` it, or `skip_boundary_check: true`.
    * `:replace` - `true` to replace what is stored at `keys` rather than merge into it. Without it the value is deep-merged, and a stored map (eg. links kept as a name → address object, the config's own shape) wins over a new list. Meant for a list value (eg. a list of maps), which replaces the old one in the app config too; a map or keyword list value is replaced where it's stored, but still merges into the app config until the next restart.

  Note: `"__data_type__"` is reserved by `JsonSerde`, so a map key with that name in the value is dropped before storing.
  """
  def put(keys, value, opts \\ [])

  def put(keys, value, opts) when is_list(keys) do
    # `opts` may be a user, a socket or a scope rather than options: normalised before it's read
    opts = to_options(opts)
    opts = if opts[:replace], do: replace_opts(keys, opts), else: opts

    # keys = Config.keys_tree(keys) # Note: doing this in set/2 instead
    # |> debug("Putting settings for")
    Enums.map_put_in(keys, drop_data_type_markers(value))
    |> debug("map_put_in")
    |> input_to_atoms_keeping_declared()
    |> debug("send to hooks")
    # |> maybe_to_keyword_list(true)
    # |> debug("maybe_to_keyword_list")
    |> set_with_hooks(opts)
  end

  def put(key, value, opts), do: put([key], value, opts)

  # `replace: true`: where the old value sits in the stored data, as `delete/2` finds it (always under the app `Config.keys_tree/1` gives, which is where it's stored)
  defp replace_opts(keys, opts) do
    [otp_app | key_tree] = Config.keys_tree(keys)

    opts
    |> Keyword.put(:replace_key, key_tree)
    |> Keyword.put(:otp_app, otp_app)
  end

  # `replace: true` (see `put/3`): the old value at that key goes first, so the new one replaces it whatever its shape
  defp drop_replaced(existing_data, opts) do
    existing_data =
      case opts[:replace_key] do
        keys when is_list(keys) -> drop_at(existing_data, [opts[:otp_app] | keys])
        _ -> existing_data
      end

    # declared keys whose type replaces rather than merges (a list), otp_app first (`check_declared/2`)
    Enum.reduce(opts[:replace_keys] || [], existing_data, &drop_at(&2, &1))
  end

  # removes the value at `keys`, walking only maps and keyword lists: where the path doesn't go on (a missing key, a string, another list), the data is left as it is and the merge overwrites it
  defp drop_at(%{} = data, [key]), do: Map.delete(data, key)

  defp drop_at(%{} = data, [key | rest]) do
    case Map.fetch(data, key) do
      {:ok, value} -> Map.put(data, key, drop_at(value, rest))
      :error -> data
    end
  end

  defp drop_at([{_, _} | _] = data, [key]) when is_atom(key) do
    if Keyword.keyword?(data), do: Keyword.delete(data, key), else: data
  end

  defp drop_at([{_, _} | _] = data, [key | rest]) when is_atom(key) do
    if Keyword.keyword?(data) and Keyword.has_key?(data, key),
      do: Keyword.update!(data, key, &drop_at(&1, rest)),
      else: data
  end

  defp drop_at(data, _keys), do: data

  @doc "..."
  def put_raw(keys, value, opts \\ [])

  def put_raw(keys, value, opts) when is_list(keys) do
    # keys = Config.keys_tree(keys) # Note: doing this in set/2 instead
    keys
    |> debug("Putting settings for")
    |> Enums.map_put_in(value)
    |> drop_form_keys(true)
    |> debug("send to hooks")
    # |> maybe_to_keyword_list(true)
    # |> debug("maybe_to_keyword_list")
    |> set_with_hooks(to_options(opts))
  end

  def put_raw(key, value, opts), do: put_raw([key], value, opts)

  # keys that Phoenix forms add and that are never settings (`put/3` and `set/2` drop them through `input_to_atoms`): `_csrf_token` at every level, `_persistent_id` at the top
  defp drop_form_keys(%{} = map, _top?) when is_struct(map), do: map

  defp drop_form_keys(%{} = map, top?) do
    drop =
      if top?,
        do: ["_csrf_token", "_persistent_id", :_csrf_token, :_persistent_id],
        else: ["_csrf_token", :_csrf_token]

    map
    |> Map.drop(drop)
    |> Map.new(fn {key, value} -> {key, drop_form_keys(value, false)} end)
  end

  defp drop_form_keys(list, _top?) when is_list(list),
    do: Enum.map(list, &drop_form_keys(&1, false))

  defp drop_form_keys(other, _top?), do: other

  def delete(key_tree, opts \\ [])

  def delete(key_tree, opts) when is_list(key_tree) do
    # TODO: optimise since this also runs in do_set
    [otp_app | key_tree] = Config.keys_tree(key_tree)

    opts =
      to_options(opts)
      # FIXME: won't work if provided keys don't match what is stored (atom / non-atom)
      |> Keyword.put(:delete_key, key_tree)
      |> Keyword.put(:otp_app, otp_app)

    # TODO: handle with and without otp_app as first key

    Enums.map_put_in([otp_app] ++ key_tree, nil)
    |> debug("to_delete")
    |> set_with_hooks(opts)
  end

  def delete(key, opts), do: delete([key], opts)

  @doc """
  Sets multiple settings at once.

  This function accepts a map or keyword list of settings to be updated. It determines the appropriate scope and updates the settings accordingly.

  Note: `"__data_type__"` is reserved by `JsonSerde` to mark atoms, tuples and structs in stored settings. A map key with that name in the given settings (as `put/3` and `set/2` take from the client) is dropped before storing.

  ## Examples

      > {:ok, %Bonfire.Data.Identity.Settings{}} = set(%{some_key: "value", another_key: "another_value"}, skip_boundary_check: true, scope: :instance)

      > {:ok, %Bonfire.Data.Identity.Settings{}} = set([some_key: "value", another_key: "another_value"], skip_boundary_check: true, scope: "instance")

  ## Options
    * `:otp_app` - Specifies the OTP application for which to set settings.
    * `:scope` - Defines the scope for settings (e.g., `:user`, `:account`, or `:instance`).
  """

  def set(attrs, opts \\ [])

  def set(attrs, opts) when is_map(attrs) do
    attrs
    |> drop_data_type_markers()
    |> input_to_atoms_keeping_declared()
    |> debug("send to hooks")
    |> set_with_hooks(to_options(opts))
  end

  def set(settings, opts) when is_list(settings) do
    # TODO: optimise (do not convert to map and then back)
    Enum.into(settings, %{})
    |> debug("send to hooks")
    |> set_with_hooks(to_options(opts))
  end

  # `"__data_type__"` is JsonSerde's own marker, so a client-sent key with that name is dropped
  defp drop_data_type_markers(%{} = map) when not is_struct(map) do
    map
    |> Map.drop(["__data_type__"])
    |> Map.new(fn {k, v} -> {k, drop_data_type_markers(v)} end)
  end

  defp drop_data_type_markers(list) when is_list(list),
    do: Enum.map(list, &drop_data_type_markers/1)

  defp drop_data_type_markers(other), do: other

  @doc """
  Resets settings for the instance scope.

  This function deletes the settings associated with the whole instance and returns the result.

  ## Examples

      > reset_instance()
      {:ok, %Bonfire.Data.Identity.Settings{id: "some_id"}}
  """
  def reset_instance() do
    with {:ok, set} <-
           repo().delete(struct(Bonfire.Data.Identity.Settings, id: id(instance_scope())), []) do
      # also put_env to cache it in Elixir's Config?
      # Config.put([])

      {:ok, set}
    end
  end

  @doc """
  Resets all settings.

  This function deletes all settings from the database, including instance-specific settings and user-specific settings for all users. Please be careful!

  ## Examples

      > reset_all()
      {:ok, %{}}
  """
  def reset_all() do
    reset_instance()
    repo().delete_many(Bonfire.Data.Identity.Settings)
  end

  # The write hooks of `Bonfire.Common.SettingsHookModule` follow every write at instance scope, whichever clause below handled it (a write can carry keys of several), so they run here, once, after it.
  #
  # Every write (`put`, `put_raw`, `set`, `delete`, the settings forms) comes through here, so this is where declared keys are cast and checked and secrets encrypted: before any write hook below runs its side effects, so that a refused write changes nothing. The write hooks see the values cast but not encrypted, as before.
  defp set_with_hooks(attrs, opts) do
    # only `check_declared/2` may say every key's access was checked, which `check_scope/2` needs at instance scope: a caller's own `:access_checked` is dropped
    opts = Keyword.delete(opts, :access_checked)

    with {:ok, attrs, replace_keys, access_checked?} <- check_declared(attrs, opts),
         {:ok, encrypted} <- encrypt_secrets(attrs) do
      # nothing else sets `:replace_keys`
      opts = if replace_keys != [], do: Keyword.put(opts, :replace_keys, replace_keys), else: opts
      opts = if access_checked?, do: Keyword.put(opts, :access_checked, true), else: opts

      result = do_set_with_hooks(encrypted, opts)

      with {:ok, _} <- result,
           :instance <- maybe_to_atom(opts[:scope] || e(attrs, :scope, nil)) do
        Bonfire.Common.SettingsHookModule.apply_set_hooks(attrs)
      end

      result
    end
  end

  # Walks the settings of a write (a map, with maps or keyword lists nested in it, as `set/2` and `put_raw/3` keep them), and for each path that `match` finds something for (given the path with the otp_app first, see `key_prefix/1`), replaces its value with `step`'s. `step.(found, value, path_as_written, keys, acc)` returns `{:ok, value, acc}`, `{:drop, acc}` to leave the key out, or an error that stops the walk. The other values, and top-level entries that aren't settings (`:scope`), are kept as they are. Returns `{:ok, tree, acc}` or the error.
  defp walk_settings(%{} = attrs, acc, match, step) when not is_struct(attrs) do
    walk_entries(attrs, acc, fn
      key, value, acc when is_atom(key) and key not in [nil, :scope] ->
        walk_node(value, [key], key_prefix(key), acc, match, step)

      _key, value, acc ->
        {:ok, value, acc}
    end)
  end

  defp walk_settings(attrs, acc, _match, _step), do: {:ok, attrs, acc}

  defp walk_node(value, path, prefix, acc, match, step) do
    keys = prefix ++ path

    if found = match.(keys) do
      step.(found, value, path, keys, acc)
    else
      if settings_tree?(value),
        do:
          walk_entries(value, acc, fn key, sub, acc ->
            walk_node(sub, path ++ [key], prefix, acc, match, step)
          end),
        else: {:ok, value, acc}
    end
  end

  defp settings_tree?(%{} = map), do: not is_struct(map)
  defp settings_tree?([_ | _] = list), do: Keyword.keyword?(list)
  defp settings_tree?(_), do: false

  # a map stays a map and a keyword list a keyword list
  defp walk_entries(tree, acc, step) do
    tree
    |> Enum.reduce_while({:ok, [], acc}, fn {key, value}, {:ok, entries, acc} ->
      case step.(key, value, acc) do
        {:ok, value, acc} -> {:cont, {:ok, [{key, value} | entries], acc}}
        {:drop, acc} -> {:cont, {:ok, entries, acc}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, entries, acc} when is_map(tree) -> {:ok, Map.new(entries), acc}
      {:ok, entries, acc} -> {:ok, Enum.reverse(entries), acc}
      error -> error
    end
  end

  # `set/2` and `put/3` turn the keys of the client's input into atoms (those that exist) and its values into booleans, integers and atoms. The value of a declared key is kept as it came instead, since its declared type casts it (`check_declared/2`): "007" stays a text where the type says so, and an enum value stays as declared.
  defp input_to_atoms_keeping_declared(data) do
    atom_opts = [
      discard_unknown_keys: true,
      values: true,
      values_to_integers: true,
      also_discard_unknown_nested_keys: false
    ]

    converted = input_to_atoms(data, atom_opts)

    if is_map(converted) and ConfigSettingsRegistry.any_declared?() do
      # the same keys, with the values as they came
      raw =
        input_to_atoms(data, Keyword.merge(atom_opts, values: false, values_to_integers: false))

      {:ok, kept, _} =
        walk_settings(converted, nil, &ConfigSettingsRegistry.declaration/1, fn _,
                                                                                _,
                                                                                path,
                                                                                _,
                                                                                acc ->
          {:ok, raw_at(raw, path), acc}
        end)

      kept
    else
      converted
    end
  end

  defp raw_at(raw, path), do: Enum.reduce(path, raw, &if(is_map(&2), do: Map.get(&2, &1)))

  # what `Config.keys_tree/1` puts before a key path that starts with `key` (the otp_app, if `key` is not one), so that a path as written is matched with the registry's keys (otp_app first)
  defp key_prefix(key) when is_atom(key) do
    case Config.keys_tree([key]) do
      [app, ^key] -> [app]
      _ -> []
    end
  rescue
    _ -> []
  end

  # Casts the value of each declared key in the write to its declared `type:`, and checks the scope it's written at against its `scopes:` (see `declare_and_get/4`). One refused value refuses the whole write, with a message naming each refused key. Also returns the keys whose type replaces what is stored rather than merging into it (a list), for `do_upsert/4`.
  #
  # At instance scope (without `skip_boundary_check`) it also checks access key by key: a declared key needs its `access:` `edit:` verb, `:configure` when it declares none, and any undeclared key in the write needs `:configure`. A declared key refused is an error naming it; a write with an undeclared key refused is left unmarked, so `check_scope/2` refuses it as before. The last element says whether every key passed, the only way `check_scope/2` lets an instance write through.
  defp check_declared(%{} = attrs, opts) do
    kind = scope_kind(attrs, opts)
    access_opts = access_opts(kind, opts)
    match = declaration_match()

    {:ok, checked, {errors, replace_keys, granted}} =
      walk_settings(attrs, {[], [], %{}}, match, fn
        declaration, value, _path, keys, {errors, replace, granted} ->
          {value, new_errors, new_replace, granted} =
            check_declared_value(declaration, value, keys, kind, access_opts, granted)

          {:ok, value, {new_errors ++ errors, new_replace ++ replace, granted}}
      end)

    case errors do
      [] ->
        {:ok, checked, replace_keys, access_checked?(attrs, match, access_opts, granted)}

      _ ->
        {:error,
         errors
         |> Enum.reverse()
         |> Enum.map_join("; ", fn {keys, declaration, reason} ->
           "#{ConfigSettingsRegistry.localise(declaration)[:name] || inspect(keys)}: #{reason}"
         end)}
    end
  end

  # not a map of settings: nothing to walk, so an instance write needs `:configure`
  defp check_declared(attrs, opts) do
    access_opts = access_opts(scope_kind(%{}, opts), opts)
    {:ok, attrs, [], not is_nil(access_opts) and instance_granted?(access_opts, :configure)}
  end

  # the write's opts when its access is checked key by key (an instance write without `skip_boundary_check`), `nil` otherwise
  defp access_opts(:instance, opts), do: if(e(opts, :skip_boundary_check, nil) != true, do: opts)
  defp access_opts(_kind, _opts), do: nil

  # how a key path finds its declaration; with none declared, every key is undeclared
  defp declaration_match do
    if ConfigSettingsRegistry.any_declared?(),
      do: &ConfigSettingsRegistry.declaration/1,
      else: fn _ -> nil end
  end

  defp check_declared_value(declaration, value, keys, kind, access_opts, granted) do
    case access_refused(declaration, keys, access_opts, granted) do
      {[], granted} ->
        {value, errors, replace} = check_value(declaration, value, keys, kind)
        {value, errors, replace, granted}

      {refused, granted} ->
        {value, refused, [], granted}
    end
  end

  # whether a write whose declared keys all passed may also go through for its undeclared values: they need `:configure`
  defp access_checked?(_attrs, _match, nil, _granted), do: false

  defp access_checked?(attrs, match, access_opts, granted),
    do:
      not undeclared_settings?(attrs, match) or
        elem(granted?(access_opts, :configure, granted), 0)

  # `scopes:` is a list: `scope:` or a single atom is a compile error where written literally, and a registry warning (`:invalid_declaration`) where only evaluation shows it
  defp check_value(declaration, value, keys, kind) do
    scopes = declaration[:scopes]
    type = declaration[:type]

    cond do
      # a removal is never refused
      is_nil(value) ->
        {value, [], []}

      is_list(scopes) and not scope_allowed?(scopes, kind) ->
        {value, [{keys, declaration, l("can't be set here")}], []}

      is_nil(type) ->
        {value, [], []}

      true ->
        case ValueType.cast(type, value, declaration) do
          {:ok, cast} ->
            {cast, [], if(ValueType.replaces?(type), do: [keys], else: [])}

          {:error, reason} ->
            {value, [{keys, declaration, reason}], []}
        end
    end
  end

  # a declared key the write's user may not change at instance scope (`access_opts` is `nil` when access isn't checked), with the answers asked so far: checked before `check_value/4`, whose removals are never refused, since removing a value changes it too
  defp access_refused(_declaration, _keys, nil, granted), do: {[], granted}

  defp access_refused(declaration, keys, access_opts, granted) do
    case granted?(access_opts, edit_verbs(declaration), granted) do
      {true, granted} ->
        {[], granted}

      {false, granted} ->
        {[{keys, declaration, l("needs a permission you don't have to change")}], granted}
    end
  end

  # asks `instance_granted?/2` once per distinct verbs in a write, since each ask may load the account's admin flag (`ensure_admin_check: true`)
  defp granted?(access_opts, verbs, granted) do
    case Map.fetch(granted, verbs) do
      {:ok, answer} ->
        {answer, granted}

      :error ->
        answer = instance_granted?(access_opts, verbs)
        {answer, Map.put(granted, verbs, answer)}
    end
  end

  # the verbs a declaration asks to change its key at instance scope: its `access:` `edit:`, or `:configure`, as instance settings were checked before keys declared their own
  defp edit_verbs(declaration) do
    case declaration[:access] do
      access when is_list(access) -> Keyword.get(access, :edit, :configure)
      _ -> :configure
    end
  end

  @doc "Whether the user or account of `context` (a socket, assigns or opts) holds `verbs` on the instance permission list (an instance admin holds them all): the check a declared key's `access:` verbs are asked with, on a write and where settings are listed (`Bonfire.Common.ConfigSettingsRegistry.search/3`). `false`, `nil` or `[]` grant nothing, as in `Bonfire.UI.Me.InstanceSettings`."
  def instance_granted?(context, verbs),
    do: instance_granted?(current_account_or_id(context), current_user(context), verbs)

  defp instance_granted?(_account, _user, verbs) when verbs in [nil, false, []], do: false
  defp instance_granted?(nil, nil, _verbs), do: false

  defp instance_granted?(account, user, verbs) do
    maybe_apply(
      Bonfire.Boundaries,
      :can?,
      [
        [current_account: account, current_user: user],
        verbs,
        :instance,
        [ensure_admin_check: true]
      ],
      fallback_return: false
    ) == true
  end

  @declared_marker {__MODULE__, :declared_setting}

  # whether a write holds a value that no declaration covers (as `match` finds them), an empty map or list or a key that isn't an atom included: such a value is only checked against `:configure`
  defp undeclared_settings?(attrs, match) do
    {:ok, marked, _} =
      walk_settings(attrs, nil, match, fn _, _, _, _, acc -> {:ok, @declared_marker, acc} end)

    marked
    |> Enum.reject(fn {key, _} -> key == :scope end)
    |> Enum.any?(fn {key, value} -> not is_atom(key) or is_nil(key) or not all_marked?(value) end)
  end

  defp all_marked?(@declared_marker), do: true

  defp all_marked?(tree) when (is_map(tree) and not is_struct(tree)) or is_list(tree) do
    tree != [] and tree != %{} and
      (is_map(tree) or Keyword.keyword?(tree)) and
      Enum.all?(tree, fn {_key, value} -> all_marked?(value) end)
  end

  defp all_marked?(_undeclared), do: false

  @doc """
  Whether a declaration's `scopes:` let the key be stored at the kind of scope `kind` (`:user`, `:account`, `:instance`), the rule writes are checked with and settings pages list keys by (`Bonfire.Common.ConfigSettingsRegistry.in_category/3`). An account is the owner of its users, so a setting declared for `:user` may be set for the account too. `nil` (a write with no scope to decide, no user nor account) is allowed: `check_scope/2` refuses it anyway.
  """
  def scope_allowed?(_scopes, nil), do: true
  def scope_allowed?(scopes, :account), do: :account in scopes or :user in scopes
  def scope_allowed?(scopes, kind), do: kind in scopes

  # which kind of scope a write goes to, as `check_scope/2` decides it (`resolve_scope/2`), without its permission checks, which run after
  defp scope_kind(attrs, opts) do
    case resolve_scope(e(attrs, :scope, nil) || e(opts, :scope, nil), opts) do
      {kind, _target, _own?} -> kind
      _ -> nil
    end
  end

  # TODO: find a better, more pluggable way to add hooks to settings
  defp do_set_with_hooks(
         %{Bonfire.Me.Users => %{undiscoverable: true}} = attrs,
         opts
       ) do
    current_user = current_user_required!(opts)

    # TODO: move this code somewhere else

    maybe_apply(Bonfire.Search, :maybe_unindex, [current_user])
    |> debug("deleetd?")

    maybe_apply(
      Bonfire.Boundaries.Controlleds,
      :remove_acls,
      [current_user, :everyone_may_see_read, [skip_boundary_check: true]],
      fallback_return: nil
    )

    maybe_apply(
      Bonfire.Boundaries.Controlleds,
      :add_acls,
      [current_user, :everyone_may_read, [skip_boundary_check: true]],
      fallback_return: nil
    )

    result = do_set(attrs, opts)
    maybe_reset_caches(attrs)
    purge_circle_members_embed()
    result
  end

  defp do_set_with_hooks(
         %{Bonfire.Me.Users => %{undiscoverable: _}} = attrs,
         opts
       ) do
    current_user = current_user_required!(opts)

    maybe_apply(
      Bonfire.Boundaries.Controlleds,
      :remove_acls,
      [current_user, :everyone_may_read, [skip_boundary_check: true]],
      fallback_return: nil
    )

    maybe_apply(
      Bonfire.Boundaries.Controlleds,
      :add_acls,
      [current_user, :everyone_may_see_read, [skip_boundary_check: true]],
      fallback_return: nil
    )

    result = do_set(attrs, opts)
    maybe_reset_caches(attrs)
    purge_circle_members_embed()
    result
  end

  # defp set_with_hooks(%{activity_pub: %{mrf_keyword: mrf_keyword}} = attrs, opts) do
  #   result =
  #     do_set(
  #       %{
  #         activity_pub: %{
  #           mrf_keyword:
  #             Bonfire.Boundaries.BlockKeywords.settings_set_hook_process(mrf_keyword)
  #         }
  #       },
  #       opts
  #     )

  #   maybe_reset_caches(attrs)
  #   result
  # end

  # defp set_with_hooks(%{bonfire_boundaries: %{filter_keywords: filter_keywords}} = attrs, opts) do
  #   result =
  #     do_set(
  #       %{
  #         bonfire_boundaries: %{
  #           filter_keywords:
  #             Bonfire.Boundaries.BlockKeywords.settings_set_hook_process(filter_keywords)
  #         }
  #       },
  #       opts
  #     )

  #   maybe_reset_caches(attrs)
  #   result
  # end

  # #1638: when the Oban federation-throughput preset/overrides change, apply the new
  # limits live (no restart) via Oban.scale_queue — after persisting (do_set updates Config,
  # which `apply_current` reads).
  defp do_set_with_hooks(%{Bonfire.Common.ObanPresets => _} = attrs, opts) do
    result = do_set(attrs, opts)
    maybe_apply(Bonfire.Common.ObanPresets, :apply_current, [])
    maybe_reset_caches(attrs)
    result
  end

  # instance performance tuning: after the preset/toggles/knobs change, apply the diff live
  # (whitelisted ALTER SYSTEM + pg_reload_conf — see Settings.Calm.InstanceTuning)
  defp do_set_with_hooks(%{Bonfire.Common.Settings.Calm.InstanceTuning => _} = attrs, opts) do
    result = do_set(attrs, opts)
    maybe_apply(Bonfire.Common.Settings.Calm.InstanceTuning, :apply_current, [])
    maybe_reset_caches(attrs)
    result
  end

  # a user's language also fills their account's, if it has none
  defp do_set_with_hooks(
         %{Bonfire.Common.Localise.Cldr => %{default_locale: locale}} = attrs,
         opts
       ) do
    result = do_set(attrs, opts)

    with {:ok, _} <- result do
      maybe_put_account_language(locale, check_scope(e(attrs, :scope, nil), opts), opts)
    end

    maybe_reset_caches(attrs)
    result
  end

  defp do_set_with_hooks(attrs, opts) do
    result = do_set(attrs, opts)
    maybe_reset_caches(attrs)
    result
  end

  # So the account-only pages (eg. the user picker after login) match the language the account's people use. Written once: an account that has a language keeps it, whoever changes theirs later. "Of its own" reads the account scope alone, as the merged read falls back to the instance default and cannot tell unset from set.
  defp maybe_put_account_language(locale, {:current_user, _user}, opts) when not is_nil(locale) do
    with %{} = account <- current_account(opts),
         nil <-
           get([Bonfire.Common.Localise.Cldr, :default_locale], nil,
             current_account: account,
             one_scope_only: true
           ) do
      put([Bonfire.Common.Localise.Cldr, :default_locale], locale,
        current_account: account,
        scope: :account
      )
    else
      _ -> :skip
    end
  end

  defp maybe_put_account_language(_locale, _scope, _opts), do: :skip

  # whether someone is discoverable decides whether guests see them in a circle's members, so the saved copies of that widget's embed go
  defp purge_circle_members_embed,
    do:
      maybe_apply(Bonfire.UI.Common.Widgets, :bust_embed, [:circle_members], fallback_return: nil)

  defp maybe_reset_caches(attrs) when is_map(attrs) do
    Enum.each(attrs, fn
      {module_or_ext, %{modularity: value}} ->
        Extend.reset_modularity_cache(module_or_ext, value)

      {_key, nested} when is_map(nested) ->
        maybe_reset_caches(nested)

      _ ->
        :skip
    end)
  end

  defp maybe_reset_caches(_), do: :skip

  # the values come here checked and with secrets encrypted (`set_with_hooks/2`)
  defp do_set(attrs, opts) when is_map(attrs) do
    attrs
    |> maybe_to_keyword_list(true)
    |> do_set(opts)
  end

  defp do_set(settings, opts) when is_list(settings) do
    if scope = check_scope(e(settings, :scope, nil), opts) do
      settings
      |> Keyword.drop([:scope])
      |> Enum.map(&Config.keys_tree/1)
      |> debug("keyword list to set for #{inspect(scope)}")
      |> set_for(scope, ..., opts)

      # TODO: if setting a key to `nil` we could remove it instead
    else
      {:error, l("You need to be authenticated to change settings.")}
    end
  end

  # Encrypts the value of each key declared secret (`get(keys, default, type: :secret)` at any read site, known from the registry, which is built on first use if it is not yet) with the vault, base64 in the JSON. A blank value is dropped, so a form's empty secret field keeps what is stored; `nil` is left alone, as that is how a key is removed. Keys are matched as the registry has them, otp_app first, however the write spells them (`walk_settings/4`).
  defp encrypt_secrets(attrs) do
    case ConfigSettingsRegistry.secrets() do
      secrets when map_size(secrets) == 0 ->
        {:ok, attrs}

      secrets ->
        with {:ok, encrypted, _} <-
               walk_settings(attrs, nil, &Map.has_key?(secrets, &1), fn _, value, _, _, acc ->
                 case encrypt_secret(value) do
                   {:ok, value} -> {:ok, value, acc}
                   :drop -> {:drop, acc}
                   error -> error
                 end
               end),
             do: {:ok, encrypted}
    end
  end

  defp encrypt_secret(nil), do: {:ok, nil}

  defp encrypt_secret(value) do
    case secret_plain(value) do
      "" ->
        :drop

      plain when is_binary(plain) ->
        case Secret.encrypt(plain) do
          {:ok, encrypted} -> {:ok, encrypted}
          {:error, _} -> {:error, l("A secret cannot be stored: there is no encryption key.")}
        end

      _ ->
        {:ok, value}
    end
  end

  # a number-like value was converted to an integer on its way in
  defp secret_plain(%Secret{} = secret), do: secret |> Secret.reveal() |> String.trim()
  defp secret_plain(value) when is_binary(value), do: String.trim(value)
  defp secret_plain(value) when is_integer(value), do: Integer.to_string(value)
  # a text that is the name of an atom that exists (`"stored"`) was converted to it on its way in
  defp secret_plain(value) when is_atom(value) and not is_nil(value), do: Atom.to_string(value)
  defp secret_plain(_), do: nil

  @doc """
  Whether `context` (a socket, assigns, opts, a user or an account) may configure the instance: its account is an instance admin, or its user holds `:configure` on the instance permission list, as a custom instance role can (`can?(_, :configure, :instance)`). It is the check for pages and actions that change the whole instance, and the one instance-scope writes use for keys that declare no `access:` of their own (`check_declared/2`). An account alone, with no user, can only pass as an admin.

  Preloads the account's admin flag first: the current-user query doesn't load it, and an unloaded flag reads as "not an admin" (see `Bonfire.UI.Me.Plugs.AdminRequired`).
  """
  def can_configure_instance?(context) do
    account =
      case current_account(context) do
        %{} = account -> repo().maybe_preload(account, :instance_admin)
        _ -> nil
      end

    # asked with the user too, so the instance permission list counts and not only the admin flag (decision B of `team-docs/plans/instance-configure-check.md`)
    instance_granted?(account, current_user(context), :configure)
  end

  def check_scope(scope \\ nil, opts) do
    case resolve_scope(scope || e(opts, :scope, nil), opts) do
      {:instance, _, _} ->
        # access is checked key by key, before the write gets here (`check_declared/2`): a declared key by its `access:` `edit:` verb, any other by `:configure`. `set_with_hooks/2` marks a write that passed with `:access_checked` (a caller's own is dropped), and anything else is refused, so a write that skipped those checks fails closed
        checked_or_skip =
          e(opts, :skip_boundary_check, nil) || e(opts, :access_checked, nil)

        if checked_or_skip == true,
          do: {:instance, instance_scope()},
          else:
            fail(
              {:unauthorized,
               l("to change instance settings.") <> " " <> l("Please contact an admin.")}
            )

      {:account, account, true} ->
        {:current_account, account}

      {:account, account, false} ->
        authorize_object_scope(account, {:current_account, account}, opts)

      {:user, user, true} ->
        {:current_user, user}

      {:user, user, false} ->
        authorize_object_scope(user, {:current_user, user}, opts)

      {:object, object, _} ->
        authorize_object_scope(object, object, opts)

      # a plain map can only come from the client, never a valid scope
      :invalid ->
        fail({:unauthorized, l("to change these settings.")})

      nil ->
        nil
    end
    |> debug("computed scope to set")
  end

  # What a write's scope (an atom or its text, an account, user or other object, or an id) names, before any permission check: `{kind, target, own?}` (`own?` when it's the current user's or account's own), `:invalid`, or `nil` when there's nothing to write for (no scope, no user, no account). Shared by `check_scope/2` and `scope_kind/2`, so the checks on declared keys go by the same scope as the write.
  defp resolve_scope(scope, opts) do
    current_user = current_user(opts)
    current_account = current_account_or_id(opts)

    case maybe_to_atom(scope) |> debug("scope specified to set") do
      :instance ->
        {:instance, nil, false}

      :account ->
        {:account, current_account, true}

      :user ->
        {:user, current_user, true}

      %schema{} = account when schema == Bonfire.Data.Identity.Account ->
        {:account, account, id(account) == id(current_account)}

      %schema{} = user when schema == Bonfire.Data.Identity.User ->
        {:user, user, id(user) == id(current_user)}

      %_{} = object ->
        {:object, object, false}

      object when is_map(object) ->
        :invalid

      id when is_binary(id) ->
        cond do
          not Types.is_uid?(id) -> default_scope(current_user, current_account)
          id == id(current_user) -> {:user, current_user, true}
          id == id(current_account) -> {:account, current_account, true}
          true -> {:object, id, false}
        end

      _ ->
        default_scope(current_user, current_account)
    end
  end

  defp default_scope(current_user, current_account) do
    cond do
      current_user -> {:user, current_user, true}
      current_account -> {:account, current_account, true}
      true -> nil
    end
  end

  # An object (or its id) other than the current user or account as the scope needs a current user with permission to configure it, or an explicit `skip_boundary_check: true` from server-side code. Having no user is not enough, since a guest has none.
  defp authorize_object_scope(object, scope, opts) do
    current_user = current_user(opts)

    if e(opts, :skip_boundary_check, nil) ||
         (current_user &&
            maybe_apply(Bonfire.Boundaries, :can?, [current_user, :configure, object],
              fallback_return: false
            ) == true) do
      scope
    else
      fail({:unauthorized, l("to change these settings.")})
    end
  end

  defp fail(reason) do
    if fail_module = Extend.maybe_module(Bonfire.Fail),
      do: raise(fail_module, reason),
      else: raise(inspect(reason))
  end

  defp set_for({:current_user, scoped} = _scope_tuple, settings, opts) do
    fetch_or_empty(scoped, opts)
    # |> debug
    |> upsert(settings, uid(scoped), opts)
    ~> {:ok,
     %{
       __context__: %{current_user: map_put_settings(scoped, ...)}
     }}
  end

  defp set_for({:current_account, scoped} = _scope_tuple, settings, opts) do
    fetch_or_empty(scoped, opts)
    # |> debug
    |> upsert(settings, uid(scoped), opts)
    ~> {:ok,
     %{
       __context__: %{current_account: map_put_settings(scoped, ...)}
       # TODO: assign this within current_user ?
     }}
  end

  defp set_for({:instance, scoped} = _scope_tuple, settings, opts) do
    current = fetch_or_empty(scoped, opts) |> debug("set_for instance fetch_or_empty")

    with {:ok, %{json: new_data} = set} <-
           current
           |> upsert(settings, uid(scoped), Keyword.put(opts, :scope, :instance))
           |> debug("set_for instance upsert result") do
      # what the instance stored before this write tells `Baseline` which keys it already overrode
      save_instance_settings_to_app_config(
        new_data,
        Keyword.put(opts, :stored_before, e(current, :json, nil))
      )

      {:ok, set}
    end
  end

  defp set_for({_, scope}, settings, opts) do
    set_for(scope, settings, opts)
  end

  defp set_for(scoped, settings, opts) do
    fetch_or_empty(scoped, opts)
    |> upsert(settings, uid!(scoped), opts)
  end

  defp map_put_settings(object, {:ok, settings}),
    do: map_put_settings(object, settings)

  defp map_put_settings(object, settings),
    do: Map.put(object, :settings, settings)

  defp fetch_or_empty(scoped, opts) do
    maybe_fetch(scoped, opts ++ [preload: true]) ||
      struct(Bonfire.Data.Identity.Settings)
  end

  defp upsert(
         %schema{json: existing_data} = settings,
         new_data,
         _,
         opts
       )
       when (schema == Bonfire.Data.Identity.Settings and is_list(existing_data)) or
              is_map(existing_data) do
    # new_data
    # |> debug("new settings")

    # Disabled: the existing data was passed through `prepare_from_json/1`, which ran the load hooks, and the merged result was persisted. A hook's output (eg. a compiled keyword pattern, a node-local reference) cannot be encoded as JSON, so saving any setting raised for a user whose stored data had a hooked path. What is persisted is what was written.
    # existing_data
    # |> prepare_from_json()
    # |> debug("upsert existing_data prepared")
    existing_data
    |> do_upsert(
      settings,
      ...,
      new_data,
      opts
    )
  end

  defp upsert(
         %schema{id: id} = settings,
         new_data,
         _,
         _opts
       )
       when schema == Bonfire.Data.Identity.Settings and is_binary(id) do
    do_update(settings, new_data)
  end

  defp upsert(%{settings: _} = parent, new_data, _, opts) do
    parent
    |> repo().maybe_preload(:settings)
    |> e(:settings, struct(Bonfire.Data.Identity.Settings))
    |> upsert(new_data, uid(parent), opts)
  end

  defp upsert(%schema{} = settings, new_data, scope_id, _opts)
       when schema == Bonfire.Data.Identity.Settings do
    %{id: uid!(scope_id), json: prepare_for_json(new_data)}
    # |> debug()
    |> Bonfire.Data.Identity.Settings.changeset(settings, ...)
    # |> debug()
    |> repo().insert()
  rescue
    e in Ecto.ConstraintError ->
      warn(e, "ConstraintError - will next attempt to update instead")

      case do_fetch(uid!(scope_id)) |> info("fetched") do
        nil ->
          # nothing stored to update: the constraint was not a duplicate but the scope itself missing
          error(e, "Could not save settings for a scope that is not stored")

        existing ->
          do_update(existing, new_data)
      end
  end

  defp do_upsert(
         settings,
         existing_data,
         new_data,
         opts
       ) do
    if keys = opts[:delete_key] do
      {_, new_data} =
        existing_data
        |> pop_in([opts[:otp_app]] ++ keys)
        |> debug("settings with deletion to set")

      do_update(settings, new_data)
    else
      existing_data
      # |> debug("existing_data")
      |> drop_replaced(opts)
      |> deep_merge(new_data, replace_lists: true)
      |> strip_empty_string_values(opts[:scope] == :instance)
      |> debug("do_upsert merged settings")
      |> do_update(settings, ...)
    end
  end

  # For instance scope: convert "" to nil (preserve key, override compile-time defaults)
  defp strip_empty_string_values(data, true = _nil_mode)
       when is_map(data) and not is_struct(data) do
    data
    |> Enum.map(fn
      {k, ""} -> {k, nil}
      {k, v} -> {k, strip_empty_string_values(v, true)}
    end)
    |> Enum.into(%{})
  end

  # For user/account scope: remove "" keys (let cascade work)
  defp strip_empty_string_values(data, _nil_mode) when is_map(data) and not is_struct(data) do
    data
    |> Enum.reject(fn {_k, v} -> v == "" end)
    |> Enum.map(fn {k, v} -> {k, strip_empty_string_values(v, false)} end)
    |> Enum.into(%{})
  end

  defp strip_empty_string_values(data, nil_mode) when is_list(data) do
    if Keyword.keyword?(data) do
      if nil_mode do
        data
        |> Enum.map(fn
          {k, ""} -> {k, nil}
          {k, v} -> {k, strip_empty_string_values(v, true)}
        end)
      else
        data
        |> Enum.reject(fn {_k, v} -> v == "" end)
        |> Enum.map(fn {k, v} -> {k, strip_empty_string_values(v, false)} end)
      end
    else
      data
    end
  end

  defp strip_empty_string_values(data, _nil_mode), do: data

  defp do_update(
         %schema{} = settings,
         new_data
       )
       when schema == Bonfire.Data.Identity.Settings do
    Bonfire.Data.Identity.Settings.changeset(settings, %{
      new_data: new_data,
      json: prepare_for_json(new_data)
    })
    |> debug("do_update changeset")
    |> repo().update()
    |> debug("do_update result")
  end

  defp prepare_for_json(settings) do
    with {:ok, for_json} <-
           settings
           |> Map.new() do
      #  |> JsonSerde.Serializer.serialize() do
      for_json
    end
  end

  # Disabled: load hooks are declared by modules implementing `Bonfire.Common.SettingsHookModule` and run by `SettingsHookModule.apply_hooks/2`, on reads only and per otp_app. The code below ran the one hard-coded hook (`BlockKeywords.settings_load_hook_process/1`, which this module cannot name without depending on the extension) over the whole stored data, on every `Settings.get`, and on the data `upsert` persisted.
  # defp prepare_from_json(settings) do
  #   settings
  #   # |> JsonSerde.Deserializer.deserialize(..., ...)
  #   # ~> debug("deserialized")
  #   # ~> input_to_atoms(
  #   #   discard_unknown_keys: true,
  #   #   values: false,
  #   #   also_discard_unknown_nested_keys: false
  #   # )
  #   # |> debug("to_atoms")
  #   |> apply_loaded_hooks()
  # end
  #
  # @doc """
  # Applies registered hooks to settings after loading from DB.
  # Only iterates over paths that have hooks defined (compiled at build time).
  # """
  # defp apply_loaded_hooks(settings) when is_map(settings) do
  #   all_hook_paths()
  #   |> debug("applying hooks")
  #   |> Enum.reduce(settings, fn path, acc ->
  #     case get_in(acc, path) do
  #       nil -> acc
  #       value -> put_in(acc, path, loaded_setting_hook(path, value))
  #     end
  #   end)
  # end
  #
  # defp apply_loaded_hooks(settings), do: settings
  #
  # # Hook definitions - each one registers its path at compile time
  # @hook_paths [:activity_pub, :mrf_keyword]
  # defp loaded_setting_hook([:activity_pub, :mrf_keyword], value)
  #      when is_list(value) or is_map(value) do
  #   Bonfire.Boundaries.BlockKeywords.settings_load_hook_process(value)
  # end
  #
  # # @hook_paths [:bonfire_boundaries, :filter_keywords]
  # # defp loaded_setting_hook([:bonfire_boundaries, :filter_keywords], value) when is_list(value) do
  # #   Bonfire.Boundaries.BlockKeywords.settings_load_hook_process(value)
  # # end
  #
  # # Fallback for unmatched paths (shouldn't normally be called since we only iterate registered paths)
  # defp loaded_setting_hook(_path, value), do: value
  #
  # # Returns all registered hook paths (generated at compile time)
  # defp all_hook_paths, do: @hook_paths

  def instance_scope,
    do:
      maybe_apply(Bonfire.Boundaries.Circles, :get_id, :local, fallback_return: nil) ||
        "3SERSFR0MY0VR10CA11NSTANCE"
end
