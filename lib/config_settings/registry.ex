# SPDX-License-Identifier: AGPL-3.0-only
defmodule Bonfire.Common.ConfigSettingsRegistry do
  @moduledoc """
  Registry for configuration and settings keys: every read site of `Bonfire.Common.Config` and `Bonfire.Common.Settings`, and every declaration (`declare_and_get/4`, `Settings.declare_key/2`, `Settings.declare_settings_category/2`), collected at compile time and put together here, one entry per key.

  Keys are normalised with `Bonfire.Common.Config.keys_tree/1` (otp_app first), as reads and writes resolve them, so `[:ui, :theme, :accent]` and `[:bonfire, :ui, :theme, :accent]` are one entry. A key is a setting (rather than config) when it is declared or read with `Settings.get`, whichever macro reads it elsewhere.

  Built at boot (a child in `Bonfire.Application`), or on first use when it isn't (mix tasks, a failed boot build, see `cached_data/0`), and kept in a `:persistent_term`. Declaration strings (`l("...")`) are kept untranslated, and translated when read (`declared/0`, `locate/1`, `categories/0`, `format_registry/0`), so they come back in the reader's language rather than in that of whoever built the registry.
  """
  use GenServer, restart: :transient
  use Untangle
  require Bonfire.Common.Utils
  Bonfire.Common.Utils.__common_utils__()
  Bonfire.Common.Utils.__localise__()

  alias Bonfire.Common.Extend
  alias Bonfire.Common.ModuleAnalyzer
  alias Bonfire.Common.Settings.ValueType

  @localised_keys [:name, :description, :keywords]

  # the warnings that make `mix bonfire.settings.gaps --strict` fail: a declaration that is duplicated, conflicts with an opt-out, or can't be enforced (invalid, an unknown type, a leading `:*`, a duplicate category); an undeclared key is listed, not a failure, and so is default drift
  @strict_warnings [
    :duplicate_declaration,
    :declared_and_hidden,
    :invalid_declaration,
    :unknown_type,
    :wildcard_first_segment,
    :duplicate_category
  ]

  @doc """
  Prepare data structure for the cache.
  """
  def prepare_data_for_cache(modules_to_scan \\ ModuleAnalyzer.app_modules_to_scan()) do
    {category_entries, key_entries} =
      find_registered_keys(modules_to_scan)
      |> Enum.split_with(&(&1[:type] == :category))

    entries =
      key_entries
      |> pre_evaluate_keys()
      |> Enum.group_by(fn {key, _} -> key end, fn {_, entry} -> entry end)
      |> Map.new(fn {key, entries} -> {key, build_entry(key, entries)} end)

    # every declaration of a key is needed only for the warnings, so the cached entries keep the one in force
    {settings, config} =
      entries
      |> Enum.map(fn {key, entry} -> {key, Map.delete(entry, :declarations)} end)
      |> Enum.split_with(fn {_, entry} -> entry.kind == :settings end)

    %{
      config: Map.new(config),
      settings: Map.new(settings),
      secrets: secrets_from(entries),
      tracked: tracked_from(entries),
      declared: declared_from(entries),
      categories: categories_from(category_entries),
      warnings: warnings_from(entries, category_entries)
    }
  end

  # The keys read with `track_overrides: true` at any of their read sites, by key, each with the options of its read sites (as for `secrets_from/1`).
  defp tracked_from(entries), do: with_option_at_any_site(entries, :track_overrides, true)

  # The keys read with `type: :secret` at any of their read sites (otp_app first, as `Bonfire.Common.Config.keys_tree/1` gives it), each with the options of its read sites. Worked out from every read site, not from merged options (where the last one merged would win), so that asking whether a key is a secret (on every `Settings.set`) is one lookup and one read site is enough.
  defp secrets_from(entries), do: with_option_at_any_site(entries, :type, :secret)

  defp with_option_at_any_site(entries, option, value) do
    for {keys, %{locations: locations, opts: opts}} <- entries,
        is_list(keys),
        Enum.any?(locations, &(opt(&1.opts, option) == value)),
        into: %{} do
      {keys, opts}
    end
  end

  # declared keys, split into exact keys and patterns with a `:*` segment, for `declaration/1`
  defp declared_from(entries) do
    for {keys, %{declared: [_ | _] = declared}} <- entries,
        is_list(keys),
        reduce: %{exact: %{}, wildcards: []} do
      acc ->
        if :* in keys,
          do: %{acc | wildcards: [{keys, declared} | acc.wildcards]},
          else: %{acc | exact: Map.put(acc.exact, keys, declared)}
    end
  end

  defp categories_from(category_entries) do
    category_entries
    |> Enum.flat_map(fn entry ->
      case {evaluate(entry.keys, entry.env), evaluate_declaration(entry.declaration, entry.env)} do
        {[slug], declaration} when is_atom(slug) and is_list(declaration) ->
          [{slug, declaration}]

        _ ->
          []
      end
    end)
    |> Map.new()
  end

  defp opt(opts, key) when is_list(opts), do: if(Keyword.keyword?(opts), do: opts[key])
  defp opt(%{} = opts, key), do: Map.get(opts, key)
  defp opt(_, _), do: nil

  # Evaluate each entry's keys (and the otp_app a `Config.get` names) once, and normalise them as the read resolves them, returning `{key, entry}` tuples to group by key.
  defp pre_evaluate_keys(entries) do
    Enum.map(entries, fn entry ->
      written = evaluate(entry.keys, entry[:env])

      # a `Settings.get` reads under the `otp_app:` of its options when it names one (`Settings.__get__/3`)
      app = evaluate(entry[:app] || opt(entry[:opts], :otp_app), entry[:env])
      {normalise_key(written, app), Map.put(entry, :written_keys, written)}
    end)
  end

  defp evaluate(ast, nil), do: ast
  defp evaluate(ast, env), do: evaluate_ast(ast, env: env)

  # as `Bonfire.Common.Config.__get__/3` resolves the key: under the otp_app the read names, else through `keys_tree/1`; a key that isn't plain atoms and strings (eg. code that could not be evaluated) is kept as it is
  defp normalise_key(keys, app) when is_list(app), do: normalise_key(keys, opt(app, :otp_app))

  defp normalise_key(keys, app) when is_atom(app) and not is_nil(app) and app != false do
    keys = List.wrap(keys)
    if plain_key?(keys), do: if(List.first(keys) == app, do: keys, else: [app | keys]), else: keys
  end

  defp normalise_key(keys, _app) when is_list(keys) do
    if plain_key?(keys) and is_atom(hd(keys)),
      do: Bonfire.Common.Config.keys_tree(keys),
      else: keys
  rescue
    _ -> keys
  end

  defp normalise_key(key, app) when is_atom(key) and not is_nil(key),
    do: normalise_key([key], app)

  defp normalise_key(other, _app), do: other

  defp plain_key?([_ | _] = keys), do: Enum.all?(keys, &(is_atom(&1) or is_binary(&1)))
  defp plain_key?(_), do: false

  # One entry per key: its read sites (with their evaluated defaults and options), the declaration if any, and whether it's a setting.
  defp build_entry(keys, entries) do
    locations =
      entries
      |> Enum.reject(&(&1[:read_site] == false))
      |> Enum.map(&location/1)

    declarations =
      entries
      |> Enum.filter(&Map.has_key?(&1, :declaration))
      |> Enum.map(fn entry ->
        %{
          declaration: evaluate_declaration(entry.declaration, entry.env),
          written_keys: entry.written_keys,
          at: at(entry.env)
        }
      end)

    unique_defaults =
      locations
      |> Enum.map(& &1[:default])
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    declared =
      case declarations do
        [%{declaration: declaration} | _] when is_list(declaration) -> declaration
        _ -> nil
      end

    %{
      keys: keys,
      locations: locations,
      # Only set default if all read sites have the same default (a `nil` default is ignored)
      default: if(length(unique_defaults) == 1, do: List.first(unique_defaults)),
      defaults: unique_defaults,
      # the options of all read sites merged, for display only: secrets and tracked keys are worked out from each read site (`with_option_at_any_site/3`), and the declaration is kept apart in `declared`
      opts: locations |> Enum.map(& &1[:opts]) |> Bonfire.Common.Enums.deep_merge_reduce(),
      kind:
        if(declarations != [] or Enum.any?(entries, &(&1[:type] == :settings)),
          do: :settings,
          else: :config
        ),
      declared: declared,
      declared_at: if(declared, do: hd(declarations).at),
      declarations: declarations,
      hidden: Enum.any?(locations, &(opt(&1.opts, :declare) == false))
    }
  end

  defp location(entry) do
    env = entry[:env]

    %{
      module: env.module,
      file: env.file,
      line: env.line,
      function: env.function,
      default: evaluate(entry[:default], env),
      opts: evaluate(entry[:opts], env)
    }
  end

  # where an env or a read site's location is
  defp at(env_or_location), do: Map.take(env_or_location, [:module, :file, :line])

  # `l("...")` in a declaration stays the untranslated text, and the declaring module is kept in `declared_in:` for its gettext domain (`localise/1` translates when read); the rest is evaluated as for read options
  defp evaluate_declaration(nil, _env), do: nil

  defp evaluate_declaration(ast, env) do
    case evaluate_ast(ast, env: env, defer_l10n: true) do
      declaration when is_list(declaration) ->
        if Keyword.keyword?(declaration),
          do: Keyword.put(declaration, :declared_in, env.module),
          else: {:invalid, declaration}

      other ->
        {:invalid, other}
    end
  end

  defp warnings_from(entries, category_entries) do
    key_warnings =
      Enum.flat_map(entries, fn {keys, entry} ->
        declaration_warnings(keys, entry) ++ drift_warnings(keys, entry)
      end)

    category_warnings =
      category_entries
      |> Enum.group_by(&evaluate(&1.keys, &1.env))
      |> Enum.filter(fn {_slug, entries} -> length(entries) > 1 end)
      |> Enum.map(fn {slug, entries} ->
        %{kind: :duplicate_category, keys: slug, at: Enum.map(entries, &at(&1.env))}
      end)

    key_warnings ++ category_warnings
  end

  defp declaration_warnings(_keys, %{declarations: []}), do: []

  defp declaration_warnings(keys, %{declarations: declarations} = entry) do
    at = Enum.map(declarations, & &1.at)

    [
      if(length(declarations) > 1, do: %{kind: :duplicate_declaration, keys: keys, at: at}),
      if(entry.hidden, do: %{kind: :declared_and_hidden, keys: keys, at: at}),
      if(
        Enum.any?(declarations, &match?({:invalid, _}, &1.declaration)) or
          invalid_scopes?(entry.declared),
        do: %{kind: :invalid_declaration, keys: keys, at: at}
      ),
      if(
        is_list(entry.declared) and Keyword.has_key?(entry.declared, :type) and
          not ValueType.known?(entry.declared[:type]),
        do: %{kind: :unknown_type, keys: keys, at: at, type: entry.declared[:type]}
      ),
      if(Enum.any?(declarations, &match?([:* | _], &1.written_keys)),
        do: %{kind: :wildcard_first_segment, keys: keys, at: at}
      )
    ]
    |> Enum.reject(&is_nil/1)
  end

  # plan v2's single `scope:`, or `scopes:` that isn't a list, when only evaluation shows it (a literal one is a compile error)
  defp invalid_scopes?(declared) when is_list(declared),
    do: Keyword.has_key?(declared, :scope) or not is_list(declared[:scopes] || [])

  defp invalid_scopes?(_), do: false

  # different defaults at the read sites of a declared key (an undeclared key's are shown in the registry page instead)
  defp drift_warnings(keys, %{declared: [_ | _], defaults: [_, _ | _] = defaults, locations: locs}),
       do: [%{kind: :default_drift, keys: keys, defaults: defaults, at: Enum.map(locs, &at/1)}]

  defp drift_warnings(_keys, _entry), do: []

  @doc """
  Find all registered keys from modules.
  """
  defp find_registered_keys(modules \\ ModuleAnalyzer.app_modules_to_scan()) do
    # Filter for modules that called get
    modules_with_keys =
      ModuleAnalyzer.filter_modules(
        modules || ModuleAnalyzer.app_modules_to_scan(),
        fn module ->
          Code.ensure_loaded?(module) &&
            function_exported?(module, :__bonfire_config_keys__, 0)
        end
      )

    # Collect all registered keys
    Enum.flat_map(modules_with_keys, fn {_app, k_modules} ->
      Enum.flat_map(k_modules, fn module ->
        try do
          module.__bonfire_config_keys__()
        rescue
          e ->
            error(e)
            []
        end
      end)
    end)
  end

  # GenServer callbacks

  @spec start_link(ignored :: term) :: GenServer.on_start()
  def start_link(_), do: GenServer.start_link(__MODULE__, [])

  def init(_) do
    populate()
    :ignore
  rescue
    # a failed build mustn't stop boot: `cached_data/0` builds it on first use instead
    e ->
      error(e, "Could not build the config/settings registry at boot")
      :ignore
  end

  @doc "Access the cached data, or re-populate if not available"
  def cached_data do
    # list the modules only on a miss (`populate/0`): a default argument would list them on every read
    case :persistent_term.get(__MODULE__, :not_built) do
      :not_built -> populate()
      data -> data
    end
  end

  @doc "Rebuild the config/settings registry"
  def populate(modules_to_scan \\ ModuleAnalyzer.app_modules_to_scan()) do
    ModuleAnalyzer.populate_registry(__MODULE__, fn -> prepare_data_for_cache(modules_to_scan) end)
  end

  # API functions

  @doc "Get all configuration keys and their metadata"
  def config do
    cached_data().config
  end

  @doc "Get all settings keys and their metadata"
  def settings do
    cached_data().settings
  end

  @doc """
  The settings keys declared secret at a read site (`Settings.get(keys, default, type: :secret, ...)`), as a map of key, with the otp_app first, to the options of the read sites. Read from the cached registry, which is built at boot, or on first use if it is not yet, so a `Settings.set` can never run before the registry knows what is secret.
  """
  def secrets do
    Map.get(cached_data(), :secrets, %{})
  end

  @doc "Whether the key (with the otp_app first) is declared secret."
  def secret?(keys) when is_list(keys), do: Map.has_key?(secrets(), keys)

  @doc """
  Whether `Bonfire.Common.Settings.Baseline` records that the instance overrides the key (with the otp_app first) even when no lower layer holds a value: it is declared with `track_overrides: true` at a read site, or is a secret (which implies it).
  """
  def tracked?(keys) when is_list(keys),
    do: Map.has_key?(Map.get(cached_data(), :tracked, %{}), keys) or secret?(keys)

  @doc """
  The declaration of a key (with the otp_app first, as `Bonfire.Common.Config.keys_tree/1` gives it), untranslated, or `nil`: the exact key's, else that of a pattern with `:*` segments that matches it (a `:*` matches any one segment, an atom or a string). Used on every write of a declared key, so it reads only the cached lookup.
  """
  def declaration(keys) when is_list(keys) do
    %{exact: exact, wildcards: wildcards} = declared_lookup()

    Map.get(exact, keys) ||
      Enum.find_value(wildcards, fn {pattern, declaration} ->
        if wildcard_match?(pattern, keys), do: declaration
      end)
  end

  def declaration(_), do: nil

  @doc "Whether any key is declared, so a write can skip looking for declared keys when none is."
  def any_declared? do
    %{exact: exact, wildcards: wildcards} = declared_lookup()
    map_size(exact) > 0 or wildcards != []
  end

  defp declared_lookup, do: Map.get(cached_data(), :declared, %{exact: %{}, wildcards: []})

  defp wildcard_match?([:* | pattern], [_ | keys]), do: wildcard_match?(pattern, keys)
  defp wildcard_match?([same | pattern], [same | keys]), do: wildcard_match?(pattern, keys)
  defp wildcard_match?([], []), do: true
  defp wildcard_match?(_, _), do: false

  @doc "The declared keys (settings and config), each with its entry, the declaration translated."
  def declared do
    all_entries()
    |> Enum.filter(fn {_keys, entry} -> is_list(entry[:declared]) end)
    |> Map.new(fn {keys, entry} -> {keys, localise_entry(entry)} end)
  end

  @doc "The keys nobody declares, other than those a read site opts out with `declare: false`: the gaps (`mix bonfire.settings.gaps`)."
  def undeclared do
    all_entries()
    |> Enum.reject(fn {_keys, entry} -> is_list(entry[:declared]) or entry[:hidden] end)
    |> Map.new()
  end

  @doc "The keys a read site opts out with `declare: false` (internal, not a setting)."
  def hidden do
    all_entries()
    |> Enum.filter(fn {_keys, entry} -> entry[:hidden] end)
    |> Map.new()
  end

  @doc "The entry of a key (normalised with `Bonfire.Common.Config.keys_tree/1`): where it is declared and read, with its declaration translated, or `nil`."
  def locate(keys) do
    keys = normalise_key(keys, nil)
    if entry = Map.get(all_entries(), keys), do: localise_entry(entry)
  end

  defp all_entries, do: Map.merge(config(), settings())

  @doc """
  What the registry found wrong when it was built: each a map with `kind:` (`:duplicate_declaration`, `:declared_and_hidden`, `:invalid_declaration`, `:unknown_type`, `:wildcard_first_segment`, `:duplicate_category`, `:default_drift`), the `keys:` and where (`at:`). Stored with the registry and counted, not logged.
  """
  def warnings, do: Map.get(cached_data(), :warnings, [])

  @doc "The warnings that make `mix bonfire.settings.gaps --strict` fail: every kind but `:default_drift`, ie. a declaration that is duplicated, conflicts with a `declare: false` opt-out, or can't be enforced."
  def strict_warnings, do: Enum.filter(warnings(), &(&1.kind in @strict_warnings))

  @doc "The declared settings categories, by name, translated."
  def categories do
    cached_data()
    |> Map.get(:categories, %{})
    |> Map.new(fn {slug, declaration} -> {slug, localise(declaration)} end)
  end

  @doc "A category's declaration, translated: the declared one, or for a category only named by declarations, a `name:` made from it."
  def category(slug) when is_atom(slug) do
    Map.get(categories(), slug) ||
      [name: slug |> to_string() |> String.replace("_", " ") |> String.capitalize()]
  end

  @doc """
  Translates a declaration's display strings (`name:`, `description:`, `keywords:`), kept untranslated in the registry, with `Bonfire.Common.Localise.Gettext.Helpers.localise_tree/3` and the gettext domain of the module that declared them (`declared_in:`).
  """
  def localise(declaration) when is_list(declaration) do
    if Keyword.keyword?(declaration),
      do:
        declaration
        |> Bonfire.Common.Localise.Gettext.Helpers.localise_tree(
          declaration[:declared_in],
          @localised_keys
        )
        |> localise_labels(),
      else: declaration
  end

  def localise(other), do: other

  # `labels:` texts sit under enum values, not key names, so `localise_tree/3` doesn't reach them
  defp localise_labels(declaration) do
    case declaration[:labels] do
      %{} = labels ->
        Keyword.put(
          declaration,
          :labels,
          Map.new(labels, fn {value, text} ->
            {value,
             Bonfire.Common.Localise.Gettext.Helpers.localise_dynamic(
               text,
               declaration[:declared_in]
             )}
          end)
        )

      _ ->
        declaration
    end
  end

  @doc """
  The declared settings of a category that may be stored at `scope` (`:user`, `:account` or `:instance`, as `Bonfire.Common.Settings.scope_allowed?/2` decides), for a settings page to render: `{keys, declaration}` pairs, the declaration translated, sorted by `name:` (the code-fallback order, until a stored order exists). Keys with a `:*` segment are left out: they have no single value to show.

  `entries` defaults to the registry's settings; a test passes its own (`prepare_data_for_cache/1`'s `settings`).
  """
  def in_category(slug, scope, entries \\ nil) when is_atom(slug) do
    (entries || settings())
    |> Enum.flat_map(fn {keys, entry} ->
      declaration = entry[:declared]

      if is_list(declaration) and declaration[:category] == slug and :* not in keys and
           is_list(declaration[:scopes]) and
           Bonfire.Common.Settings.scope_allowed?(declaration[:scopes], scope),
         do: [{keys, localise(declaration)}],
         else: []
    end)
    |> Enum.sort_by(fn {_keys, declaration} -> to_string(declaration[:name]) end)
  end

  defp localise_entry(%{declared: declared} = entry), do: %{entry | declared: localise(declared)}
  defp localise_entry(entry), do: entry

  @doc "Get all keys (both config and settings)"
  def all do
    %{
      config: config(),
      settings: settings()
    }
  end

  @doc "Format the registry for display/documentation"
  def format_registry do
    %{
      config: Enum.map(config(), &format_entry/1),
      settings: Enum.map(settings(), &format_entry/1)
    }
  end

  defp format_entry({keys, data}) do
    %{
      keys: keys,
      default: data.default,
      defaults: data.defaults || [],
      opts: data.opts,
      locations:
        Enum.map(data.locations || [], fn loc ->
          %{
            module: inspect(loc.module),
            file: loc.file,
            line: loc.line,
            default: loc.default,
            opts: loc.opts
          }
        end)
    }
  end

  # Common AST processing logic shared between evaluate_ast and simplified_ast
  defp process_ast(ast, opts \\ []) do
    processor = opts[:processor] || (& &1)
    env = opts[:env]
    on_error = opts[:on_error] || (&format_ast/1)
    defer_l10n? = opts[:defer_l10n] == true

    try do
      # is_atom(ast) or is_number(ast) or is_binary(ast) or is_boolean(ast) or is_nil(ast) or ast == [] or ast == %{}
      literal? = !(is_tuple(ast) or is_list(ast) or is_map(ast))

      if !literal?, do: debug(ast, "processing from #{env.file}")

      case ast do
        # Skip literals that don't need processing
        _
        when literal? == true ->
          ast

        # Handle l("text") functions - extract the string
        # a declaration's strings stay untranslated until read (`localise/1`, with the gettext domain of the module in its `declared_in:`), so the cached registry isn't in the language of whoever built it
        {:l, _, [text]} when is_binary(text) and defer_l10n? ->
          text

        {:l, _, [text]} when is_binary(text) ->
          # the string belongs to whichever extension declared the setting, so the gettext domain
          # has to come from `env.module` — without it the lookup goes to the `bonfire` domain,
          # which no longer has any strings extracted into it, and silently returns the msgid
          localise_dynamic(text, if(env, do: env.module))

        {:*, _, args} ->
          Enum.map(args, &process_ast(&1, opts))

        # Handle assigns.__context__
        {{:., _, [{:assigns, _, _}, :__context__]}, _, _} ->
          %{__context__: nil}

        {:assigns, _, [{:socket, _, nil}]} ->
          %{assigns: %{}}

        {:assigns, _, nil} ->
          %{assigns: %{}}

        {:., _, [{:assigns, _, nil}, assign_name]} when is_atom(assign_name) ->
          #   "@#{assign_name}"
          Map.new([{assign_name, nil}])

        {{:., _, [{:assigns, _, nil}, assign_name]}, _, []} when is_atom(assign_name) ->
          # "@#{assign_name}"
          Map.new([{assign_name, nil}])

        {:current_user, _,
         [
           _
         ]} ->
          {:current_user, nil}

        # Handle function calls like Keyword.merge
        {:||, _,
         [
           left,
           right
         ]} ->
          try do
            left = process_ast(left, opts)
            right = process_ast(right, opts)
            left || right
          rescue
            e ->
              warn(e, "Could not process args for ||")
              debug(__STACKTRACE__, "failed trace")
              on_error.(ast, env: env)
          end

        {{:., _, [:Keyword, :merge]}, _, [left, right]} ->
          try do
            left = process_ast(left, opts)
            right = process_ast(right, opts)

            if is_list(left) and is_list(right) and
                 Keyword.keyword?(left) and Keyword.keyword?(right) do
              Keyword.merge(left, right)
            else
              warn("not valid keyword lists")
              on_error.(ast, env: env)
            end
          rescue
            e ->
              warn(e, "Could not merge")
              debug(__STACKTRACE__, "failed trace")
              on_error.(ast, env: env)
          end

        # Handle module function calls
        {{:., _, [mod, fun]}, _, args}
        when (is_atom(mod) or is_tuple(mod)) and is_atom(fun) and is_list(args) ->
          debug(mod, "mod_fun_args")

          if(is_atom(mod), do: mod, else: process_ast(mod, opts))
          |> case do
            :error ->
              warn(mod, "Could not find module")
              on_error.(ast, env: env)

            module ->
              function = if is_atom(fun), do: fun, else: process_ast(fun, opts)

              processed_args =
                Enum.map(args, &process_ast(&1, opts))
                |> debug("processed_args")

              # Try to apply the function
              try do
                apply(module, function, processed_args)
              rescue
                e ->
                  warn(e, "Could not apply mfa")
                  debug(__STACKTRACE__, "failed trace")
                  on_error.(ast, env: env)
              end

              # end
          end

        {{:., _, [mod, fun]}} when (is_atom(mod) or is_tuple(mod)) and is_atom(fun) ->
          debug(mod, "mod_fun")

          if(is_atom(mod), do: mod, else: process_ast(mod, opts))
          |> case do
            :error ->
              warn(mod, "Could not find module")
              on_error.(ast, env: env)

            module ->
              function = if is_atom(fun), do: fun, else: process_ast(fun, opts)

              # Try to apply the function
              try do
                apply(module, function, [])
              rescue
                e ->
                  warn(e, "Could not apply mfa")
                  debug(__STACKTRACE__, "failed trace")
                  on_error.(ast, env: env)
              end
          end

        {:__MODULE__, _, nil} when not is_nil(env) ->
          env.module

        {:__aliases__, _, parts} ->
          debug(parts, "aliases")
          # use_aliases(ast, env)
          use_alias(env, parts)

        # Handle function call with no module, like l("string")
        # {fun, _, args} when is_atom(fun) and is_list(args) ->
        #   debug(fun, "fun")

        #   # For l() function specifically
        #   if fun == :l && length(args) == 1 && is_binary(hd(args)) do
        #     localise_dynamic(hd(args))
        #   else
        #       try do
        #         processed_args = Enum.map(args, &process_ast(&1, opts))
        #         apply(fun, processed_args)
        #       rescue
        #         e -> 
        #         warn(e, "Could not apply fa")
        #         debug(__STACKTRACE__, "failed trace")
        #         on_error.(ast, env: env)
        #       end

        #   end

        # Process lists (including keyword lists) recursively
        {{:., _, list}} when is_list(list) ->
          debug(":. with list")
          process_ast_list(list, opts)

        # Process lists (including keyword lists) recursively
        list when is_list(list) ->
          debug("list")
          process_ast_list(list, opts)

        # Handle maps
        map when is_map(map) ->
          debug("map")

          for {k, v} <- map, into: %{} do
            {process_ast(k, opts), process_ast(v, opts)}
          end

        {:%{}, _, map} when is_list(map) ->
          debug("map_ast")

          for {k, v} <- map, into: %{} do
            {process_ast(k, opts), process_ast(v, opts)}
          end

        {atom, _, nil} when is_atom(atom) ->
          debug("atom")
          atom

        # For all other AST expressions in evaluate mode
        _ast_expr when not is_nil(env) ->
          debug("other with env")

          try do
            # pass empty assings to avoid `undefined variable "assigns"` error with UI code
            {result, _} =
              Code.eval_quoted(
                ast,
                [
                  assigns: %{},
                  socket: nil,
                  socket_assigns: [],
                  conn: nil,
                  __context__: %{},
                  scope: nil
                ],
                env
              )

            result
          rescue
            e ->
              warn(e, "Could not eval")
              debug(__STACKTRACE__, "failed trace")
              on_error.(ast, env: env)
          end

        # Handle tuples that are not AST
        tuple when is_tuple(tuple) ->
          debug("tuple")

          tuple
          |> Tuple.to_list()
          |> Enum.map(&process_ast(&1, opts))
          |> List.to_tuple()

        # Default case - keep as is or apply custom processor
        value ->
          debug("no match")
          processor.(value)
      end
      |> debug("processed")
    rescue
      e ->
        warn(e, "Could not process")
        debug(__STACKTRACE__, "failed trace")
        on_error.(ast, env: env)
    end
  end

  # Helper to safely evaluate AST at compile time
  def evaluate_ast(nil, _), do: nil

  def evaluate_ast(ast, opts) do
    process_ast(
      ast,
      Keyword.put(opts, :on_error, fn failed_ast, opts ->
        simplified_ast(failed_ast, opts)
      end)
    )
  end

  # Create a simplified view of AST for display
  defp simplified_ast(nil, _), do: nil

  defp simplified_ast(ast, opts) do
    process_ast(
      ast,
      Keyword.put(opts, :on_error, fn failed_ast, _opts ->
        format_ast(failed_ast)
      end)
    )
  end

  defp process_ast_list(list, opts) do
    do_process_ast_list(
      list,
      &process_ast(&1, opts),
      fn {k, v} -> {k, process_ast(v, opts)} end
    )
  end

  # Helper function to process lists consistently in both evaluate_ast and simplified_ast
  defp do_process_ast_list(list, item_processor, kv_processor) do
    if Keyword.keyword?(list) do
      debug("kw")
      Enum.map(list, kv_processor)
    else
      debug("list")
      Enum.map(list, item_processor)
    end
  end

  @doc """
  Process keys for registration to make them more human-readable.
  """
  defp format_ast(keys) do
    keys
    |> Extend.prettify_ast()
    |> Extend.simplify_ast()
  end

  defp use_alias(env, parts) do
    env.aliases
    # |> debug("all_aliases")
    |> Enum.filter(fn {as, _fqn} ->
      Module.concat([as]) == Module.concat(parts)
    end)
    # |> Enum.filter(fn {_as, fqn} ->
    #   fqn_split = Module.split(fqn)
    #   |> Enum.map(&String.to_existing_atom/1)
    #   |> debug("fqn")

    #   List.starts_with?(parts, fqn_split)
    # end)
    |> Enum.sort_by(fn {_as, fqn} ->
      fqn
      |> Module.split()
      |> Enum.count()
    end)
    |> Enum.reverse()
    |> Enum.at(0)
    |> debug("result")
    |> case do
      nil ->
        maybe_without_alias = Module.concat([Elixir] ++ parts)

        if Code.ensure_loaded?(maybe_without_alias) do
          maybe_without_alias
        else
          :error
        end

      {_as, fqn} ->
        fqn
    end
  end

  defp imported?(env, split, name, arity) do
    mod = Module.concat(split)

    Enum.any?(env.functions, fn {imported_mod, funs} ->
      mod == imported_mod &&
        Enum.any?(funs, fn {fun_name, fun_arity} ->
          fun_name == name and fun_arity == arity
        end)
    end)
  end
end
