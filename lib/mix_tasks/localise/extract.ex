defmodule Mix.Tasks.Bonfire.Localise.Extract do
  @shortdoc "Extracts the strings of every path dep, and writes each domain back to the repo that owns it"

  @moduledoc """
  Extracts the `l()` strings of the app's own `lib/` and of every Mix dep that uses a `path` (the extensions and forks in `config/deps.path`), and writes each domain's template back where it is kept:

  - into the app's `priv/localisation/<domain>.po`, when the app commits that file (its own domains, and extensions not moved yet)
  - else into the owning dep's `priv/localisation/<domain>.pot`

  Run `mix bonfire.localise.sync` first, so that every source is in `priv/localisation` as a `<domain>.pot` for Gettext to merge into.

  A domain is only written when the dep it is named after was compiled in this run. Strings that a dep gives to another domain (eg. `lc("object", "article", [], :bonfire_articles)`) need that domain's own strings too, else they would replace its whole catalogue. So it always compiles every path dep, never a subset.
  """
  use Mix.Task

  @backend Bonfire.Common.Localise.Gettext

  @impl true
  def run(_args) do
    Application.ensure_all_started(:gettext)
    _ = Mix.Project.get!()

    app_dir = Application.get_env(:bonfire_common, :localisation_path, "priv/localisation")
    deps = Mix.Dep.cached()
    owners = owners(deps, {Mix.Project.config()[:app], File.cwd!()})

    app_domains = app_domains(app_dir, Mix.Project.config()[:app])

    {written, dropped} =
      deps
      |> path_dep_owners()
      |> Map.keys()
      |> extract()
      |> write_back(owners, app_dir: app_dir, app_domains: app_domains)

    Mix.shell().info("Extracted #{length(written)} domains: #{Enum.join(written, ", ")}")

    if dropped != [],
      do:
        Mix.shell().info(
          "Skipped #{length(dropped)} domains whose owner isn't a path dep: #{Enum.join(dropped, ", ")}"
        )

    :ok
  end

  @doc "The domains whose catalogues the app commits in `app_dir` as `<domain>.po`, plus the app's own, even before its file exists."
  def app_domains(app_dir, app) do
    Path.join(app_dir, "*.po")
    |> Path.wildcard()
    |> Enum.map(&Path.basename(&1, ".po"))
    |> Enum.concat([Atom.to_string(app)])
    |> Enum.uniq()
  end

  @doc "Maps each path dep's domain (its app name) to the dep's dir. Git and Hex deps are left out: their repo isn't checked out to commit to, and isn't recompiled."
  def path_dep_owners(deps) do
    for %Mix.Dep{scm: Mix.SCM.Path, app: app, opts: opts} <- deps, into: %{} do
      {Atom.to_string(app), opts[:dest]}
    end
  end

  @doc """
  The `l("...")` texts in settings declarations (`Settings.declare_and_get/4` and the like), each with the env of its declaration. A declaration is kept as an AST and only evaluated when the registry is built, so its `l()` never expands and Gettext never sees it.
  """
  def declaration_strings(entries) do
    for %{declaration: declaration, env: env} <- entries,
        not is_nil(declaration),
        text <- l_texts(declaration),
        do: {text, env}
  end

  defp l_texts(ast) do
    {_, texts} =
      Macro.prewalk(ast, [], fn
        {:l, _, [text]} = node, texts when is_binary(text) -> {node, [text | texts]}
        node, texts -> {node, texts}
      end)

    Enum.reverse(texts)
  end

  @doc """
  Each object type name (`Bonfire.Common.Types.all_object_type_names_by_owner/0`) as `{name, domain, owner}`, in the owner's domain, where `Bonfire.Common.Types.object_type_display/1` looks it up. The names come from the loaded schemas rather than from source, so they can only be listed once every dep is compiled.
  """
  def object_type_strings(by_owner) do
    for {owner, names} <- by_owner,
        domain = Bonfire.Common.Localise.Gettext.Helpers.extension_name(owner),
        name <- names,
        do: {name, domain, owner}
  end

  @doc "The domains compiled in a run, each mapped to its owner's dir: every path dep's, plus the app's own (`{app, root_dir}`)."
  def owners(deps, {app, app_root}) do
    deps
    |> path_dep_owners()
    |> Map.put(Atom.to_string(app), app_root)
  end

  @doc """
  Writes the results of `Gettext.Extractor.pot_files/2` for each domain whose owner is in `owners`, to the app's `<domain>.po` when the domain is in `:app_domains`, else to `<owner>/priv/localisation/<domain>.pot`: a `{:changed, contents}` result, and an `:unchanged` one whose file is missing there (its contents are the `.pot` Gettext compared it with).

  Other changed domains are dropped: their owner wasn't compiled, so Gettext returns them emptied, or holding only the strings other deps give them. Returns `{written, dropped}` domain names, sorted.
  """
  def write_back(pot_files, owners, opts) do
    app_dir = Keyword.fetch!(opts, :app_dir)
    app_domains = Keyword.get(opts, :app_domains, [])

    {written, dropped} =
      Enum.reduce(pot_files, {[], []}, fn {path, result}, {written, dropped} ->
        domain = Path.basename(path, ".pot")

        dest =
          case {Map.fetch(owners, domain), domain in app_domains} do
            {:error, _} ->
              nil

            {{:ok, _}, true} ->
              Path.join(app_dir, "#{domain}.po")

            {{:ok, owner_dir}, false} ->
              Path.join([owner_dir, "priv/localisation", "#{domain}.pot"])
          end

        case {result, dest} do
          {{:changed, _}, nil} ->
            {written, [domain | dropped]}

          {{:changed, contents}, dest} ->
            write!(dest, contents)
            {[domain | written], dropped}

          {:unchanged, dest} when is_binary(dest) ->
            if File.exists?(dest) do
              {written, dropped}
            else
              write!(dest, File.read!(path))
              {[domain | written], dropped}
            end

          {:unchanged, nil} ->
            {written, dropped}
        end
      end)

    {Enum.sort(written), Enum.sort(dropped)}
  end

  defp write!(path, contents) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
  end

  defp extract(dep_names) do
    # above 1, `deps.compile` runs in separate OS processes, where the extractor isn't running
    System.put_env("MIX_OS_DEPS_COMPILE_PARTITION_COUNT", "1")
    Gettext.Extractor.enable()

    # Mix runs each task once per project per VM, and the deps were already compiled when this task loaded, so without this their `compile` is a no-op
    Mix.Task.clear()
    Mix.Task.rerun("deps.compile", dep_names ++ ["--force"])
    # then the app's own lib/, as `mix gettext.extract` does
    Mix.Task.reenable("compile.elixir")
    Mix.Task.run("compile", ["--force-elixir"])
    Mix.Task.run("compile.elixir", ["--force"])
    extract_declarations(dep_names)

    # after `extract_declarations/1`, which loads every dep's application, as the schemas are found through them
    extract_object_types()

    # the backend lives in bonfire_common, which may compile before the extractor sees it, so it may never register itself
    Gettext.ExtractorAgent.add_backend(@backend)
    Gettext.Extractor.pot_files(:bonfire_common, Mix.Project.config()[:gettext] || [])
  after
    Gettext.Extractor.disable()
  end

  # into the domain `localise_dynamic/3` translates them in when the registry is read: the declaring module's extension
  defp extract_declarations(dep_names) do
    # the registry finds modules through the loaded applications
    Enum.each(dep_names, &Application.load(Bonfire.Common.Types.naughty_to_atom!(&1)))
    Application.load(Mix.Project.config()[:app])

    strings =
      Bonfire.Common.ConfigSettingsRegistry.find_registered_keys()
      |> declaration_strings()

    for {text, env} <- strings do
      Gettext.Extractor.extract(
        env,
        @backend,
        Bonfire.Common.Localise.Gettext.Helpers.extension_name(env.module) || "bonfire",
        nil,
        text,
        []
      )
    end

    Mix.shell().info("Extracted #{length(strings)} strings from settings declarations")
  end

  defp extract_object_types do
    strings =
      Bonfire.Common.Types.all_object_type_names_by_owner()
      |> object_type_strings()

    for {name, domain, owner} <- strings do
      # referenced at the owner's source, so translators see which extension the type belongs to
      env = %{__ENV__ | module: owner, file: source_file(owner) || __ENV__.file, line: 1}
      Gettext.Extractor.extract(env, @backend, domain, nil, name, [])
    end

    Mix.shell().info("Extracted #{length(strings)} object type names")
  end

  defp source_file(module) do
    case module.module_info(:compile)[:source] do
      nil -> nil
      source -> to_string(source)
    end
  rescue
    _ -> nil
  end
end
