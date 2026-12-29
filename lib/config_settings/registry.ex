# SPDX-License-Identifier: AGPL-3.0-only
defmodule Bonfire.Common.ConfigSettingsRegistry do
  @moduledoc """
  Registry for configuration and settings keys: every read site of `Bonfire.Common.Config` and `Bonfire.Common.Settings`, and every declaration (`declare_and_get/4`, `Settings.declare_key/2`, `Settings.declare_settings_category/2`), collected at compile time and put together here, one entry per key.

  Keys are normalised with `Bonfire.Common.Config.keys_tree/1` (otp_app first), as reads and writes resolve them, so `[:ui, :theme, :accent]` and `[:bonfire, :ui, :theme, :accent]` are one entry. A key is a setting (rather than config) when it is declared or read with `Settings.get`, whichever macro reads it elsewhere.

  Built at boot (a child in `Bonfire.Application`), or on first use when it isn't (mix tasks, a failed boot build, see `cached_data/0`), and kept in a `:persistent_term`. Declaration strings (`l("...")`) are kept untranslated, and translated when read (`declared/0`, `locate/1`, `category/1`, `format_registry/0`), so they come back in the reader's language rather than in that of whoever built the registry.
  """
  use GenServer, restart: :transient
  use Untangle
  require Bonfire.Common.Utils
  Bonfire.Common.Utils.__common_utils__()
  Bonfire.Common.Utils.__localise__()

  alias Bonfire.Common.Extend
  alias Bonfire.Common.ModuleAnalyzer
  alias Bonfire.Common.Settings.ValueType

  @localised_keys [:name, :description, :keywords, :label, :unit]

  # the warnings that make `mix bonfire.settings.gaps --strict` fail: a declaration that is duplicated, conflicts with an opt-out, or can't be enforced (invalid, an unknown type, a leading `:*`, a duplicate category, a category with no way up to a root, a declared key with no `category:`), and a secret key read without `type: :secret` in another module; an undeclared key is listed, not a failure, and so is default drift
  @strict_warnings [
    :duplicate_declaration,
    :declared_and_hidden,
    :invalid_declaration,
    :unknown_type,
    :wildcard_first_segment,
    :duplicate_category,
    :category_cycle,
    :unknown_parent,
    :uncategorised_key,
    :secret_read_without_type
  ]

  @doc """
  Prepare data structure for the cache.
  """
  def prepare_data_for_cache(modules_to_scan \\ ModuleAnalyzer.app_modules_to_scan()) do
    # tab and category declarations are not keys: split out before the keys are built
    {tab_entries, declarations} =
      find_registered_keys(modules_to_scan)
      |> Enum.split_with(&(&1[:type] == :instance_tab))

    {category_entries, key_entries} = Enum.split_with(declarations, &(&1[:type] == :category))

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

    categories = categories_from(category_entries)
    category_tree = category_tree_from(categories, entries)

    %{
      # tells one build from the next, for what is derived from a build and kept apart (`search_index/1`)
      stamp: System.unique_integer([:positive]),
      config: Map.new(config),
      settings: Map.new(settings),
      secrets: secrets_from(entries),
      tracked: tracked_from(entries),
      declared: declared_from(entries),
      categories: categories,
      category_tree: category_tree,
      search_docs: search_docs_from(entries, categories, category_tree),
      category_access: category_access_from(entries, category_tree),
      # a link page opens a hand-written tab, so its `access:` counts as a tab's
      instance_tab_access:
        Map.merge(
          link_page_access_from(categories),
          instance_tab_access_from(tab_entries)
        ),
      warnings: warnings_from(entries, category_entries, category_tree)
    }
  end

  # The categories as a tree, by slug: each with its `parent:`, its `path:` from the root down to itself, and its `children:`. A category that declarations name but nobody declares is a root. A category whose parent nobody declares, or whose parents come back to it, has no way up to a root, so its `path:` is `nil` (both are warnings, see `category_tree_warnings/2`). Worked out once here, so that a page, a nav or a search reads a path or the children with one lookup.
  defp category_tree_from(categories, entries) do
    named =
      for {_keys, %{declared: [_ | _] = declared}} <- entries,
          slug = declared[:category],
          is_atom(slug),
          do: slug

    slugs = Enum.uniq(Map.keys(categories) ++ named)
    parents = Map.new(slugs, &{&1, opt(categories[&1], :parent)})
    children = Enum.group_by(slugs, &parents[&1])

    Map.new(slugs, fn slug ->
      {slug,
       %{
         parent: parents[slug],
         path: category_path(slug, parents, []),
         children: children |> Map.get(slug, []) |> Enum.sort()
       }}
    end)
  end

  # from the root down to `slug`, or `nil` when the way up meets a parent nobody declares or a category already passed
  defp category_path(slug, parents, below) do
    cond do
      slug in below -> nil
      not Map.has_key?(parents, slug) -> nil
      is_nil(parents[slug]) -> [slug | below]
      true -> category_path(parents[slug], parents, [slug | below])
    end
  end

  @doc """
  Whether going up from `slug` through its parents in `tree` (shaped like `category_tree/0`) comes back to it. A category under a cycle without being in it is not. Public for the settings pages, which list an orphan category under "Other" but give one in a cycle no page: both have `path: nil`.

      iex> tree = %{a: %{parent: :b}, b: %{parent: :a}, c: %{parent: :a}, d: %{parent: :missing}}
      iex> Enum.map([:a, :c, :d], &Bonfire.Common.ConfigSettingsRegistry.category_in_cycle?(&1, tree))
      [true, false, false]
  """
  def category_in_cycle?(slug, tree) do
    Stream.unfold({tree[slug][:parent], []}, fn
      {nil, _seen} ->
        nil

      {parent, seen} ->
        if parent in seen, do: nil, else: {parent, {tree[parent][:parent], [parent | seen]}}
    end)
    |> Enum.member?(slug)
  end

  # The declared settings as documents to search, by the scope they may be stored at, with the categories that hold them. A document keeps what doesn't depend on who reads it: the strings are untranslated (`search_index/1` translates them, once per language), and `verbs:` are the instance permissions of which one is enough to see it (to change it, or to read it).
  defp search_docs_from(entries, categories, category_tree) do
    settings =
      for {keys, %{declared: [_ | _] = declared}} <- entries,
          is_list(keys),
          :* not in keys,
          is_list(declared[:scopes]) do
        %{
          kind: :setting,
          keys: keys,
          category: declared[:category],
          path: category_tree[declared[:category]][:path],
          declared_in: declared[:declared_in],
          app: declared[:app],
          name: declared[:name],
          description: declared[:description],
          keywords: declared[:keywords],
          key_text: keys |> Enum.map_join(" ", &to_string/1) |> String.downcase(),
          verbs: declared |> access_verbs() |> Enum.uniq(),
          if: declared[:if],
          scopes: declared[:scopes]
        }
      end

    Map.new([:user, :account, :instance], fn scope ->
      in_scope =
        settings
        |> Enum.filter(&Bonfire.Common.Settings.scope_allowed?(&1.scopes, scope))
        |> Enum.map(&Map.delete(&1, :scopes))

      {scope, in_scope ++ category_docs(in_scope, categories, category_tree)}
    end)
  end

  defp access_verbs(declared) do
    {edit, read} = edit_and_read_verbs(declared)
    edit ++ read
  end

  # `:configure` when a key names no edit verb, as `Bonfire.Common.Settings` checks a write
  defp edit_and_read_verbs(declared) do
    access = if is_list(declared[:access]), do: declared[:access], else: []

    {
      [Keyword.get(access, :edit, :configure)] |> Enum.reject(&(&1 in [nil, false, []])),
      [Keyword.get(access, :read, false)] |> Enum.reject(&(&1 in [nil, false, []]))
    }
  end

  # An alternative is kept whole, since a list of verbs (all needed) can't join a flat `{:any, verbs}`. `read:` holds the `edit:` verbs: a role that may change a key may see it. Kept apart from `category_docs/3`, which merges the two for search.
  defp category_access_from(entries, category_tree) do
    for {keys, %{declared: [_ | _] = declared}} <- entries,
        is_list(keys),
        :* not in keys,
        is_list(declared[:scopes]),
        Bonfire.Common.Settings.scope_allowed?(declared[:scopes], :instance),
        slug <- category_tree[declared[:category]][:path] || [] do
      {slug, edit_and_read_verbs(declared)}
    end
    |> Enum.group_by(fn {slug, _verbs} -> slug end, fn {_slug, verbs} -> verbs end)
    |> Map.new(fn {slug, verbs} ->
      edit = verbs |> Enum.flat_map(&elem(&1, 0)) |> Enum.uniq()
      read = verbs |> Enum.flat_map(&elem(&1, 1)) |> then(&(edit ++ &1)) |> Enum.uniq()
      {slug, [edit: edit, read: read]}
    end)
  end

  # one document per category that holds one of `settings`, itself or in a category under it: seen by whoever may see one of those settings
  defp category_docs(settings, categories, category_tree) do
    settings
    |> Enum.flat_map(fn doc -> Enum.map(doc.path || [], &{&1, doc.verbs}) end)
    |> Enum.group_by(fn {slug, _verbs} -> slug end, fn {_slug, verbs} -> verbs end)
    |> Enum.map(fn {slug, verbs} ->
      declaration = Map.get(categories, slug, [])

      %{
        kind: :category,
        keys: nil,
        category: slug,
        path: category_tree[slug].path,
        declared_in: declaration[:declared_in],
        name: declaration[:name] || default_category_name(slug),
        description: declaration[:description],
        keywords: declaration[:keywords],
        key_text: to_string(slug),
        verbs: verbs |> Enum.concat() |> Enum.uniq()
      }
    end)
  end

  defp default_category_name(slug),
    do: slug |> to_string() |> String.replace("_", " ") |> String.capitalize()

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

  defp link_page_access_from(categories) do
    for {slug, declaration} <- categories,
        opt(declaration, :link) != nil,
        access = opt(declaration, :access),
        into: %{},
        do: {slug, access}
  end

  # kept as declared: `Bonfire.UI.Me.InstanceSettings` turns it into alternatives
  defp instance_tab_access_from(tab_entries),
    do:
      tab_entries
      |> categories_from()
      |> Map.new(fn {slug, declaration} -> {slug, declaration[:access]} end)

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
          declaration:
            entry.declaration
            |> evaluate_declaration(entry.env)
            |> with_declaring_app(entry[:declaring_app]),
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
      opts: evaluate(entry[:opts], env) || options_in_app_position(evaluate(entry[:app], env))
    }
  end

  # a `Config.get` takes its options where a `Settings.get` takes the otp_app: a list there is the read's options
  defp options_in_app_position(opts) when is_list(opts), do: opts
  defp options_in_app_position(_), do: nil

  # the app whose modules were scanned for the declaration, kept as `app:`: the extension whose settings page lists the key
  defp with_declaring_app(declaration, app) when is_list(declaration) and not is_nil(app),
    do: Keyword.put(declaration, :app, app)

  defp with_declaring_app(declaration, _app), do: declaration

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

  defp warnings_from(entries, category_entries, category_tree) do
    key_warnings =
      Enum.flat_map(entries, fn {keys, entry} ->
        declaration_warnings(keys, entry) ++
          drift_warnings(keys, entry) ++ secret_read_warnings(keys, entry)
      end)

    category_warnings =
      category_entries
      |> Enum.group_by(&evaluate(&1.keys, &1.env))
      |> Enum.filter(fn {_slug, entries} -> length(entries) > 1 end)
      |> Enum.map(fn {slug, entries} ->
        %{kind: :duplicate_category, keys: slug, at: Enum.map(entries, &at(&1.env))}
      end)

    key_warnings ++ category_warnings ++ category_tree_warnings(category_tree, category_entries)
  end

  # a category with no way up to a root: its parents come back to it (`:category_cycle`), or it names a parent nobody declares (`:unknown_parent`)
  defp category_tree_warnings(category_tree, category_entries) do
    at = fn slug ->
      category_entries
      |> Enum.filter(&(evaluate(&1.keys, &1.env) == [slug]))
      |> Enum.map(&at(&1.env))
    end

    Enum.flat_map(category_tree, fn {slug, %{parent: parent}} ->
      cond do
        is_nil(parent) ->
          []

        not Map.has_key?(category_tree, parent) ->
          [%{kind: :unknown_parent, keys: [slug], parent: parent, at: at.(slug)}]

        category_in_cycle?(slug, category_tree) ->
          [%{kind: :category_cycle, keys: [slug], at: at.(slug)}]

        true ->
          []
      end
    end)
  end

  # a key read with `type: :secret` at one read site and without it at another: the read without it gets the stored ciphertext. A module that does both fails to compile (`Bonfire.Common.ConfigSettingsRegistration`); this is the check across modules, where it is the plain reads that are reported.
  defp secret_read_warnings(keys, %{locations: [_, _ | _] = locations}) do
    {secret, plain} = Enum.split_with(locations, &(opt(&1.opts, :type) == :secret))

    if secret != [] and plain != [],
      do: [%{kind: :secret_read_without_type, keys: keys, at: Enum.map(plain, &at/1)}],
      else: []
  end

  defp secret_read_warnings(_keys, _entry), do: []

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
      if(
        is_list(entry.declared) and Keyword.keyword?(entry.declared) and
          is_nil(entry.declared[:category]),
        do: %{kind: :uncategorised_key, keys: keys, at: at}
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

  # Find all registered keys from modules.
  @doc "Every entry the modules registered at compile time (read sites and declarations), as raw ASTs with each one's env. Also read by `mix bonfire.localise.extract`."
  def find_registered_keys(modules \\ nil) do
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
    Enum.flat_map(modules_with_keys, fn {app, k_modules} ->
      Enum.flat_map(k_modules, fn module ->
        try do
          # the app that holds the module, for the page of the extension that declares a key
          Enum.map(module.__bonfire_config_keys__(), &Map.put(&1, :declaring_app, app))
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

  @doc """
  The declared keys (with the otp_app first) that a read site gives an environment variable with `default_from_env:`, as `{keys, var}`. Secrets and patterns with a `:*` segment are left out: a secret is read from the variable where it is used, and a pattern has no single value to give.
  """
  def env_defaults do
    for {keys, %{declared: [_ | _], locations: locations}} <- all_entries(),
        is_list(keys),
        :* not in keys,
        not secret?(keys),
        var = Enum.find_value(locations, &env_var/1),
        do: {keys, var}
  end

  defp env_var(%{opts: opts}) do
    case opt(opts, :default_from_env) do
      var when is_binary(var) -> var
      _ -> nil
    end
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

  defp all_entries do
    data = cached_data()
    Map.merge(data.config, data.settings)
  end

  @doc """
  What the registry found wrong when it was built: each a map with `kind:` (`:duplicate_declaration`, `:declared_and_hidden`, `:invalid_declaration`, `:unknown_type`, `:wildcard_first_segment`, `:duplicate_category`, `:category_cycle`, `:unknown_parent`, `:uncategorised_key`, `:secret_read_without_type`, `:default_drift`), the `keys:` and where (`at:`). Stored with the registry and counted, not logged.
  """
  def warnings, do: Map.get(cached_data(), :warnings, [])

  @doc "The warnings that make `mix bonfire.settings.gaps --strict` fail: every kind but `:default_drift`, ie. a declaration that is duplicated, conflicts with a `declare: false` opt-out, or can't be enforced."
  def strict_warnings, do: Enum.filter(warnings(), &(&1.kind in @strict_warnings))

  @doc "The declared settings categories by name, untranslated (`category/1` translates one)."
  def declared_categories, do: Map.get(cached_data(), :categories, %{})

  @doc "A category's declaration, translated: the declared one, or for a category only named by declarations, a `name:` made from it."
  def category(slug) when is_atom(slug) do
    localise(declared_categories()[slug]) || [name: default_category_name(slug)]
  end

  @doc "Whether a category links to a hand-written tab (`link:`) instead of having a generated page."
  def link_page?(slug) when is_atom(slug),
    do: opt(declared_categories()[slug], :link) != nil

  @doc """
  The page a category shows on: itself if it is a root, right under a root, or declared `page: true`, else the nearest such category above it. `nil` with no way up to a root.

      iex> tree = %{look: %{path: [:look]}, identity: %{path: [:look, :identity]}, identity_name: %{path: [:look, :identity, :identity_name]}}
      iex> Bonfire.Common.ConfigSettingsRegistry.page_of(:identity_name, tree, %{})
      :identity
      iex> Bonfire.Common.ConfigSettingsRegistry.page_of(:identity, tree, %{})
      :identity
      iex> Bonfire.Common.ConfigSettingsRegistry.page_of(:identity_name, tree, %{identity_name: [page: true]})
      :identity_name
  """
  def page_of(slug, tree \\ category_tree(), categories \\ declared_categories())

  def page_of(slug, tree, categories) when is_atom(slug) do
    case tree[slug][:path] do
      [_ | _] = path ->
        path
        |> Enum.with_index()
        |> Enum.filter(fn {slug, depth} -> depth <= 1 or opt(categories[slug], :page) == true end)
        |> List.last()
        |> elem(0)

      _ ->
        nil
    end
  end

  @doc "The categories as a tree, by slug: each a map with its `parent:`, its `path:` (the slugs from the root down to itself, or `nil` when it has no way up to a root) and its `children:`. Built with the registry."
  def category_tree, do: Map.get(cached_data(), :category_tree, %{})

  @doc """
  Who may open a category's instance settings page, worked out from the `access:` of the instance-scope keys in it and in every category under it, when the registry is built: `edit:` the verbs that let a role change at least one of them (`:configure` for a key that names none), `read:` those that let it see at least one. Holding one alternative is enough; an alternative may be a list of verbs, all needed, so ask each with `Bonfire.Common.Settings.instance_granted?/2`. `nil` for a category with no instance-scope key.

      category_access(:discussions)
      #=> [edit: [:configure, :mediate], read: [:configure, :mediate]]
  """
  def category_access(slug) when is_atom(slug),
    do: cached_data() |> Map.get(:category_access, %{}) |> Map.get(slug)

  @doc """
  Who may open an instance settings tab declared with `Bonfire.Common.Settings.declare_instance_tab/2`: its `access:` as declared, or `nil` for a tab nobody declared that way.

      instance_tab_access(:flags)
      #=> [edit: :mediate]
  """
  def instance_tab_access(slug) when is_atom(slug),
    do: cached_data() |> Map.get(:instance_tab_access, %{}) |> Map.get(slug)

  @doc "The slugs of the instance settings tabs declared with `Bonfire.Common.Settings.declare_instance_tab/2`."
  def instance_tabs, do: cached_data() |> Map.get(:instance_tab_access, %{}) |> Map.keys()

  @doc """
  Translates a declaration's display strings (`name:`, `description:`, `keywords:`, a `badge:`'s `label:`, and the texts of `labels:`), kept untranslated in the registry, with `Bonfire.Common.Localise.Gettext.Helpers.localise_tree/3` and the gettext domain of the module that declared them (`declared_in:`).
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
  The declared settings of a category that may be stored at `scope` (`:user`, `:account` or `:instance`, as `Bonfire.Common.Settings.scope_allowed?/2` decides), for a settings page to render: `{keys, declaration, access}`, the declaration translated and holding the read site's default as `default:` (`nil` when read sites disagree or give none), sorted by `order:`, then `name:` (see `order_key/2`). Keys with a `:*` segment are left out: they have no single value to show.

  `access` is what the viewer may do with the row: `:edit`, or `:read` to show it without a control. At `:instance` scope a row is `:edit` when the viewer holds one of its key's `access:` `edit:` verbs (`:configure` when it names none), `:read` when they hold its `read:` verb, and left out otherwise; at the other scopes every row is `:edit`, since `access:` applies at instance scope only. Options, as for `search/3`:

    * `current_user:` and `current_account:`, or `socket:` - the viewer, asked with `Bonfire.Common.Settings.instance_granted?/2`. With no viewer, an instance page has no rows.
    * `granted:` - a function of the verbs that answers for the viewer instead.
    * `skip_boundary_check: true` - every row `:edit`, for a caller that has checked already.
    * `entries:` - the settings to list instead of the registry's (`prepare_data_for_cache/1`'s `settings`, for tests).
  """
  def in_category(slug, scope, opts \\ []) when is_atom(slug) and is_list(opts) do
    rows_where(scope, opts, &(&1[:category] == slug))
    |> with_row_access(scope, opts)
    |> localised_and_sorted()
  end

  @doc """
  A settings page: the category's own rows and, under it, the categories below it as sections, nested as deep as the tree goes. Each is `%{slug, name, description, rows, sections}`, `rows` as `in_category/3` gives them (access included), `name` and `description` translated. Sections are sorted as rows are (see `order_key/2`).

  A category declared with `page: true` has a page of its own, so its section is only `%{slug, name, description, page: true}`, to link to that page, with no rows. A section with no rows at the scope (or none the viewer may read) is left out, unless a section under it has some. Same options as `in_category/3`; `data:` is the registry's data (`prepare_data_for_cache/1`) to read the tree, categories and settings from instead of the cached one.
  """
  def in_page(slug, scope, opts \\ []) when is_atom(slug) and is_list(opts) do
    {data, opts} = data_and_opts(opts)
    page_section(slug, scope, opts, data)
  end

  defp data_and_opts(opts) do
    case opts[:data] do
      %{settings: settings} = data -> {data, Keyword.put(opts, :entries, settings)}
      _ -> {cached_data(), opts}
    end
  end

  defp page_section(slug, scope, opts, data) do
    sections =
      for child <- tree_children(slug, data),
          section = child_section(child, scope, opts, data),
          do: section

    Map.merge(category_summary(slug, data), %{
      rows: in_category(slug, scope, opts),
      sections: sort_by_name(sections)
    })
  end

  defp child_section(slug, scope, opts, data) do
    if opt(data.categories[slug], :page) == true do
      if subtree_has_rows?(slug, scope, opts, data),
        do: Map.put(category_summary(slug, data), :page, true)
    else
      section = page_section(slug, scope, opts, data)
      if section.rows != [] or section.sections != [], do: section
    end
  end

  # a category with no way up to a root (a cycle, or a parent nobody declares) is not part of any page
  defp tree_children(slug, data) do
    for child <- data.category_tree[slug][:children] || [],
        data.category_tree[child][:path] != nil,
        do: child
  end

  defp subtree_has_rows?(slug, scope, opts, data) do
    category_has_rows?(slug, scope, opts) or
      Enum.any?(tree_children(slug, data), &subtree_has_rows?(&1, scope, opts, data))
  end

  defp category_summary(slug, data) do
    declaration =
      case data.categories[slug] do
        nil -> [name: default_category_name(slug)]
        declared -> localise(declared)
      end

    %{
      slug: slug,
      name: declaration[:name],
      description: declaration[:description],
      order: declaration[:order],
      link: declaration[:link],
      icon: declaration[:icon],
      if: declaration[:if],
      declared_in: declaration[:declared_in]
    }
  end

  @doc """
  The categories a settings nav links to at `scope`, in three levels: a root with no keys of its own is a heading, `%{slug, name, kind: :heading, pages: [...]}` over its children; a page is `%{slug, name, kind: :page, sub_pages: [...]}` (a child of a heading, or a category under the last heading, "Other", `%{slug: :other, kind: :heading, ...}`, which holds a parentless category with keys of its own, a category whose `parent:` nobody declares and a category that only keys name); a category below a page declared with `page: true` is a sub-page link under it, `%{slug, name, kind: :sub, page: true}`. Each level is sorted by `order_key/2`. A page with no rows at the scope in its subtree is left out, unless it is a link page (`link:`) whose `scopes:` hold the scope, and a heading with no pages left. Checks the scope only, as `category_has_rows?/3` does; the page itself leaves out the rows a viewer may not read. Same options as `in_page/3`.
  """
  def nav_categories(scope, opts \\ []) when is_list(opts) do
    {data, opts} = data_and_opts(opts)

    # no rows to show it by, so it declares its scopes
    linked =
      for {slug, declaration} <- data.categories,
          opt(declaration, :link) != nil,
          Bonfire.Common.Settings.scope_allowed?(opt(declaration, :scopes) || [], scope),
          do: slug

    own =
      rows_where(scope, opts, &(&1[:category] != nil), fn declaration, _default -> declaration end)
      |> MapSet.new(fn {_keys, declaration} -> declaration[:category] end)
      |> MapSet.union(MapSet.new(linked))

    has_rows? = fn has_rows?, slug ->
      MapSet.member?(own, slug) or
        Enum.any?(tree_children(slug, data), &has_rows?.(has_rows?, &1))
    end

    with_rows = fn slugs -> Enum.filter(slugs, &has_rows?.(has_rows?, &1)) end

    sub_pages = fn sub_pages, slug ->
      Enum.flat_map(with_rows.(tree_children(slug, data)), fn child ->
        if opt(data.categories[child], :page) == true,
          do: [category_summary(child, data) |> Map.merge(%{kind: :sub, page: true})],
          else: sub_pages.(sub_pages, child)
      end)
    end

    page = fn slug ->
      Map.merge(category_summary(slug, data), %{
        kind: :page,
        sub_pages: sub_pages.(sub_pages, slug) |> sort_by_name()
      })
    end

    roots =
      for {slug, %{parent: nil, path: [_ | _]}} <- data.category_tree, do: slug

    # a root with keys of its own, and a category whose parent nobody declares (with keys of its own, as it has no children to show)
    loose =
      for {slug, %{parent: parent, path: path}} <- data.category_tree,
          MapSet.member?(own, slug),
          is_nil(parent) or (is_nil(path) and not Map.has_key?(data.category_tree, parent)),
          do: slug

    headings =
      roots
      |> Enum.reject(&MapSet.member?(own, &1))
      |> with_rows.()
      |> Enum.map(fn slug ->
        Map.merge(category_summary(slug, data), %{
          kind: :heading,
          pages: tree_children(slug, data) |> with_rows.() |> Enum.map(page) |> sort_by_name()
        })
      end)
      |> sort_by_name()

    case loose do
      [] ->
        headings

      _ ->
        headings ++
          [
            %{
              slug: :other,
              kind: :heading,
              name: l("Other"),
              pages: loose |> Enum.map(page) |> sort_by_name()
            }
          ]
    end
  end

  defp sort_by_name(items), do: Enum.sort_by(items, &order_key(&1[:order], &1.name))

  @doc """
  Sort key of the settings nav, sections and rows: those with an `order:` first, then the others by translated name.

      iex> Enum.sort_by([{nil, "b"}, {2, "z"}, {nil, "a"}, {1, "y"}], fn {o, n} -> Bonfire.Common.ConfigSettingsRegistry.order_key(o, n) end)
      [{1, "y"}, {2, "z"}, {nil, "a"}, {nil, "b"}]
  """
  def order_key(order, name) when is_number(order), do: {0, order, to_string(name)}
  def order_key(_order, name), do: {1, 0, to_string(name)}

  @doc """
  The declared settings of an extension (the app whose modules declare them) that may be stored at `scope`, for its settings page: the rows of `in_category/3` for every key the app declares, with a category or without one. Same options, and the same `{keys, declaration, access}` rows.
  """
  def in_app(app, scope, opts \\ []) when is_atom(app) and is_list(opts) do
    rows_where(scope, opts, &(&1[:app] == app))
    |> with_row_access(scope, opts)
    |> localised_and_sorted()
  end

  @doc """
  The apps that declare at least one setting that may be stored at `scope` and that the viewer may see (`in_app/3`'s rows), for a nav to link to their settings pages. Same options as `in_category/3`. One pass over the settings, without translating or working out defaults.
  """
  def apps(scope, opts \\ []) when is_list(opts) do
    rows_where(scope, opts, &(&1[:app] != nil), fn declaration, _default -> declaration end)
    |> with_row_access(scope, opts)
    |> Enum.map(fn {_keys, declaration, _access} -> declaration[:app] end)
    |> Enum.uniq()
  end

  @doc """
  Whether a category has at least one declared setting storable at `scope` (`:user`, `:account` or `:instance`), so a scope switcher links only to pages with rows and a page knows it is empty. Checks the scope only, not what the viewer may do with the rows (`in_category/3` does), as it is about whether the page exists. Skips translating and defaults, like `apps/2`. `entries:` replaces the registry's settings, as in `in_category/3`.

      iex> entries = [{[:my_app, :limit], %{declared: [category: :posting, scopes: [:instance]]}}]
      iex> Bonfire.Common.ConfigSettingsRegistry.category_has_rows?(:posting, :instance, entries: entries)
      true
      iex> Bonfire.Common.ConfigSettingsRegistry.category_has_rows?(:posting, :user, entries: entries)
      false
      iex> Bonfire.Common.ConfigSettingsRegistry.category_has_rows?(:registration, :instance, entries: entries)
      false
  """
  def category_has_rows?(slug, scope, opts \\ []) when is_atom(slug) and is_list(opts) do
    rows_where(scope, opts, &(&1[:category] == slug), fn declaration, _default -> declaration end) !=
      []
  end

  # the keys, with their declarations, that `keep?` accepts among those a `scope` may store (a `:*` key has no single value to show)
  defp rows_where(scope, opts, keep?, prepare \\ &with_row_default/2) do
    (opts[:entries] || settings())
    |> Enum.flat_map(fn {keys, entry} ->
      declaration = entry[:declared]

      if is_list(declaration) and keep?.(declaration) and :* not in keys and
           is_list(declaration[:scopes]) and
           Bonfire.Common.Settings.scope_allowed?(declaration[:scopes], scope),
         # the read site's default rides in the declaration, for a row to show the value used while nothing is set
         do: [{keys, prepare.(declaration, row_default(keys, entry))}],
         else: []
    end)
  end

  defp localised_and_sorted(rows_with_access) do
    rows_with_access
    |> Enum.map(fn {keys, declaration, access} -> {keys, localise(declaration), access} end)
    |> Enum.sort_by(fn {_keys, declaration, _access} ->
      order_key(declaration[:order], declaration[:name])
    end)
  end

  # a declaration's own `default:` wins over the read site's; either way a default the registry couldn't work out is kept as its code (eg. `@default_max_visual_depth`), which no row can show, so only a value of the declared type is kept
  # a key read with `default_from_env:` shows what the layers below the instance's setting hold (the variable's value, which `LoadInstanceConfig` puts in Config at boot, unless the config files set the key), rather than the code's default, as that is what a read gives while nothing is stored
  defp row_default(keys, entry) do
    with [otp_app | path] when path != [] <- keys,
         var when is_binary(var) <- opt(entry[:opts], :default_from_env) do
      case Bonfire.Common.Settings.Baseline.get(otp_app, path) do
        {:ok, below} -> below
        :none -> entry[:default]
        :error -> Bonfire.Common.Config.get_config(path, entry[:default], otp_app)
      end
    else
      _ -> entry[:default]
    end
  end

  defp with_row_default(declaration, read_site_default) do
    declaration
    |> Keyword.get(:default, read_site_default)
    |> then(&Bonfire.Common.Settings.ValueType.cast(declaration[:type], &1, declaration))
    |> case do
      {:ok, value} -> Keyword.put(declaration, :default, value)
      _ -> Keyword.put(declaration, :default, nil)
    end
  end

  # `if:` comes first: a row that doesn't apply is hidden even from those who may edit it
  defp with_row_access(rows, scope, opts) do
    context = viewer_context(opts, scope)

    rows
    |> Enum.filter(fn {_keys, declaration} -> shown_to?(declaration[:if], context) end)
    |> with_verbs_access(scope, opts)
  end

  # with the scope being shown, so an `if:` can hide a row from members and keep it for admins
  defp viewer_context(opts, scope) do
    case opts[:socket] do
      %{assigns: %{__context__: context}} -> context
      _ -> opts[:context] || Map.new(Keyword.take(opts, [:current_user, :current_account]))
    end
    |> Map.put(:settings_scope, scope)
  end

  @doc """
  Whether an `if: {Module, :fun}` holds for the viewer's `context`. Anything but `true` hides what it is declared on, as does a crash, a disabled module or a missing function. No `if:` always shows.

      iex> Bonfire.Common.ConfigSettingsRegistry.shown_to?(nil, %{})
      true
      iex> Bonfire.Common.ConfigSettingsRegistry.shown_to?({Bonfire.Common.NoSuchModule, :shown?}, %{})
      false
  """
  def shown_to?({module, fun}, context) when is_atom(module) and is_atom(fun) do
    Bonfire.Common.Utils.maybe_apply(module, fun, [context], fallback_return: false) == true
  rescue
    # `maybe_apply` only rescues argument errors
    e ->
      error(e, "Could not tell whether to show a setting, so it is hidden")
      false
  end

  def shown_to?(_none, _context), do: true

  defp with_verbs_access(rows, :instance, opts) do
    if opts[:skip_boundary_check] == true do
      Enum.map(rows, fn {keys, declaration} -> {keys, declaration, :edit} end)
    else
      granted? = opts[:granted] || (&Bonfire.Common.Settings.instance_granted?(opts, &1))

      # each distinct verbs is asked once per page
      {rows, _answers} = Enum.flat_map_reduce(rows, %{}, &row_access(&1, &2, granted?))
      rows
    end
  end

  defp with_verbs_access(rows, _scope, _opts),
    do: Enum.map(rows, fn {keys, declaration} -> {keys, declaration, :edit} end)

  defp row_access({keys, declaration}, answers, granted?) do
    {edit, read} = edit_and_read_verbs(declaration)
    {edit?, answers} = any_granted(edit, granted?, answers)
    {read?, answers} = if edit?, do: {true, answers}, else: any_granted(read, granted?, answers)

    cond do
      edit? -> {[{keys, declaration, :edit}], answers}
      read? -> {[{keys, declaration, :read}], answers}
      true -> {[], answers}
    end
  end

  # answers are kept by verbs, so each is asked once
  defp any_granted(alternatives, granted?, answers) do
    Enum.reduce_while(alternatives, {false, answers}, fn verbs, {_, answers} ->
      answers = Map.put_new_lazy(answers, verbs, fn -> granted?.(verbs) == true end)
      if answers[verbs], do: {:halt, {true, answers}}, else: {:cont, {false, answers}}
    end)
  end

  @doc """
  The declared settings, and the categories that hold them, that match `term` and may be stored at `scope` (`:user`, `:account` or `:instance`), best match first.

      search("nest", :user)
      #=> [%{kind: :setting, keys: [:bonfire, :ui, :thread, :max_visual_depth], name: "Max nesting depth", description: "...", category: :discussions, category_path: [discussions: "Discussions"], declared_in: Bonfire.UI.Social.ThreadBranchLive}]

  A result matches when every word of `term` is part of its name, keywords, description or key path, whatever the case. Results whose name matches come first, then keywords, then description, then key path, and by name within each. A category's result has `kind: :category` and no `keys:`. `category_path:` is the result's categories from the root down, each with its name, or `nil` when it has none. Strings are in the reader's language. A blank term gives `[]`.

  At `:instance` scope a result is kept only when the viewer holds one of the permissions that change or read it. Options:

    * `current_user:` and `current_account:` (or a `context:` holding them) - the viewer, asked with `Bonfire.Common.Settings.instance_granted?/2`. With no viewer, nothing is found.
    * `granted:` - a function of the verbs that answers for the viewer instead, for a caller that already knows.
    * `skip_boundary_check: true` - keep everything, for a caller that has checked already.
    * `data:` - a registry build to search instead of the cached one (`prepare_data_for_cache/1`, for tests); it is translated on each call.

  The cached registry's documents are translated once per language and kept (`search_index/1`), so a search translates nothing and reads no declaration.
  """
  def search(term, scope, opts \\ [])
      when is_binary(term) and scope in [:user, :account, :instance] do
    case term |> fold() |> String.split() do
      [] ->
        []

      words ->
        context = viewer_context(opts, scope)

        opts[:data]
        |> search_index()
        |> Map.get(scope, [])
        |> matching(words)
        |> visible(scope, opts)
        |> Enum.filter(&shown_to?(&1[:if], context))
        |> Enum.map(&Map.drop(&1, [:text, :fields, :verbs, :key_text, :path, :keywords, :if]))
    end
  end

  @doc """
  The results of `search/3` narrowed to one category: those whose `category_path` holds `slug` (a page, or a nav section above it; a category's own result holds itself). `nil` keeps them all. A pure filter, so a page can narrow the results it already has without searching again.
  """
  def within_category(results, nil), do: results

  def within_category(results, slug) when is_atom(slug) do
    Enum.filter(results, fn result ->
      Enum.any?(List.wrap(result[:category_path]), &(elem(&1, 0) == slug))
    end)
  end

  # how the texts to match, and the term, are made comparable
  defp fold(text), do: text |> to_string() |> String.downcase()

  # Cached in a `:persistent_term` per language with the registry's build stamp, as translating is the costly part of a search and a dev rebuild gets a new stamp. The key is what translation reads (Gettext locale and the viewer's fallback languages), not the CLDR locale, so a viewer never gets the strings of whoever searched first.
  defp search_index(nil) do
    data = cached_data()

    key =
      {__MODULE__, :search, Gettext.get_locale(Bonfire.Common.Localise.Gettext),
       Process.get(Bonfire.Common.Localise.Gettext.Fallback.extras_key())}

    stamp = Map.get(data, :stamp)

    case :persistent_term.get(key, nil) do
      {^stamp, index} ->
        index

      _ ->
        index = search_index(data)
        :persistent_term.put(key, {stamp, index})
        index
    end
  end

  defp search_index(%{} = data) do
    categories = Map.get(data, :categories, %{})

    category_names =
      data
      |> Map.get(:category_tree, %{})
      |> Map.new(fn {slug, _} ->
        {slug, localise(Map.get(categories, slug, []))[:name] || default_category_name(slug)}
      end)

    data
    |> Map.get(:search_docs, %{})
    |> Map.new(fn {scope, docs} ->
      {scope, Enum.map(docs, &search_doc(&1, category_names))}
    end)
  end

  defp search_doc(doc, category_names) do
    translated =
      localise(
        name: doc.name,
        description: doc.description,
        keywords: doc.keywords,
        declared_in: doc.declared_in
      )

    # in the order a match ranks
    fields = [
      fold(translated[:name]),
      translated[:keywords] |> List.wrap() |> Enum.join(" ") |> fold(),
      fold(translated[:description]),
      doc.key_text
    ]

    Map.merge(doc, %{
      name: translated[:name],
      description: translated[:description],
      category_path: if(doc.path, do: Enum.map(doc.path, &{&1, category_names[&1]})),
      fields: fields,
      # one text to look for a word in: only a document that matches has its fields looked at, for its rank
      text: Enum.join(fields, "\n")
    })
  end

  defp matching(docs, words) do
    docs
    |> Enum.flat_map(fn doc ->
      if Enum.all?(words, &found?(doc.text, &1)),
        do: [{doc.kind != :category, rank(doc.fields, words), to_string(doc.name), doc}],
        else: []
    end)
    # the categories first, as a page to go to, then the settings by the field that matched
    |> Enum.sort_by(fn {not_category, rank, name, _doc} -> {not_category, rank, name} end)
    |> Enum.map(fn {_not_category, _rank, _name, doc} -> doc end)
  end

  defp found?(text, word), do: :binary.match(text, word) != :nomatch

  # the first field that any word is found in
  defp rank(fields, words) do
    words
    |> Enum.map(fn word -> Enum.find_index(fields, &found?(&1, word)) end)
    |> Enum.min()
  end

  defp visible(docs, :instance, opts) do
    if opts[:skip_boundary_check] == true do
      docs
    else
      granted? = opts[:granted] || (&Bonfire.Common.Settings.instance_granted?(opts, &1))

      # each distinct verbs is asked once per search
      {kept, _answers} =
        Enum.flat_map_reduce(docs, %{}, fn doc, answers ->
          {seen?, answers} = any_granted(doc.verbs, granted?, answers)
          {if(seen?, do: [doc], else: []), answers}
        end)

      kept
    end
  end

  defp visible(docs, _scope, _opts), do: docs

  defp localise_entry(%{declared: declared} = entry), do: %{entry | declared: localise(declared)}
  defp localise_entry(entry), do: entry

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

  # variables given to an evaluated expression, empty, to avoid `undefined variable "assigns"` errors with UI code
  @eval_binding [
    assigns: %{},
    socket: nil,
    socket_assigns: [],
    conn: nil,
    __context__: %{},
    scope: nil
  ]

  @special_vars [:__MODULE__, :__ENV__, :__DIR__, :__CALLER__, :__STACKTRACE__]

  # the variables (and capture arguments, `&1`) an expression reads that neither the binding nor the expression itself (in a pattern or a capture) gives a value
  defp unbound_vars(ast, binding) do
    {_, {read, bound}} =
      Macro.prewalk(ast, {MapSet.new(), MapSet.new(binding)}, fn
        {op, _, [pattern, _]} = node, {read, bound} when op in [:=, :<-, :->] ->
          {node, {read, MapSet.union(bound, vars_in(pattern))}}

        {:&, _, [body]} = node, {read, bound} when not is_integer(body) ->
          {node, {read, MapSet.union(bound, MapSet.filter(vars_in(body), &match?({:&, _}, &1)))}}

        node, {read, bound} ->
          {node, {MapSet.union(read, var(node)), bound}}
      end)

    MapSet.difference(read, bound)
  end

  defp vars_in(ast) do
    {_, vars} = Macro.prewalk(ast, MapSet.new(), &{&1, MapSet.union(&2, var(&1))})
    vars
  end

  defp var({:&, _, [n]}) when is_integer(n), do: MapSet.new([{:&, n}])

  defp var({name, _, context})
       when is_atom(name) and is_atom(context) and name not in @special_vars,
       do: MapSet.new([name])

  defp var(_), do: MapSet.new()

  # Common AST processing logic shared between evaluate_ast and simplified_ast
  defp process_ast(ast, opts) do
    processor = opts[:processor] || (& &1)
    env = opts[:env]
    # called with the env too, as `evaluate_ast/2` and `simplified_ast/2` pass theirs
    on_error = opts[:on_error] || fn ast, _opts -> format_ast(ast) end
    defer_l10n? = opts[:defer_l10n] == true

    try do
      literal? = !(is_tuple(ast) or is_list(ast) or is_map(ast))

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

        # Process lists (including keyword lists) recursively
        {{:., _, list}} when is_list(list) ->
          debug(":. with list")
          process_ast_list(list, opts)

        # Process lists (including keyword lists) recursively
        list when is_list(list) ->
          # commented out: one line per list in every analysed AST, at each boot
          # debug("list")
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

          if Enum.empty?(unbound_vars(ast, Keyword.keys(@eval_binding))) do
            try do
              {result, _} = Code.eval_quoted(ast, @eval_binding, env)

              result
            rescue
              e ->
                warn(e, "Could not eval")
                debug(__STACKTRACE__, "failed trace")
                on_error.(ast, env: env)
            end
          else
            # its value is only known at runtime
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
  defp evaluate_ast(nil, _), do: nil

  defp evaluate_ast(ast, opts) do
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

  # Process keys for registration to make them more human-readable.
  defp format_ast(keys) do
    keys
    |> Extend.prettify_ast()
    |> Extend.simplify_ast()
  end

  # as the compiler resolves it, so an alias's prefix (`Common.Settings` after `alias Bonfire.Common`) resolves too; `trace: false` as the module was compiled already
  defp use_alias(env, parts) do
    case Macro.Env.expand_alias(env, [], parts, trace: false) do
      :error ->
        # a module that exists has an atom, from the list of modules of its loaded application
        maybe_without_alias =
          Bonfire.Common.Types.maybe_to_atom!(Enum.join([Elixir | parts], "."))

        if maybe_without_alias && Code.ensure_loaded?(maybe_without_alias) do
          maybe_without_alias
        else
          :error
        end

      {:alias, fqn} ->
        fqn
    end
  end
end
