defmodule Mix.Tasks.Bonfire.FullDocs do
  use Mix.Task
  use Bonfire.Common.Config

  @shortdoc "Generates docs for your app and *all* of its deps"
  @recursive true
  # TODO: removed because `:root_path` is only set in runtime config, so this compile-time read was always nil
  # @root Bonfire.Common.Config.get(:root_path)

  @moduledoc """
  Generates docs for your app and *all* of its deps

  ## Command line options
    * `--only` - the environment to include dependencies for
    * `--target` - the target to include dependencies for
    * `--exclude` - exclude dependencies which you do not want to see in docs.
    * any arguments supported by `mix docs` will be passed along
  """

  @switches [only: :string, target: :string, exclude: :keep]

  @impl true
  def run(args) do
    Mix.Project.get!()
    {opts, args, _} = OptionParser.parse(args, switches: @switches)

    deps_opts =
      for {switch, key} <- [only: :env, target: :target],
          value = opts[switch],
          do: {key, Bonfire.Common.Types.naughty_to_atom!(value)}

    excluded = Keyword.get_values(opts, :exclude)

    deps =
      deps(deps_opts)
      |> prepare_list(opts)
      |> List.flatten()
      |> Enum.reject(&(Atom.to_string(dep_name(&1)) in excluded))
      |> Enum.uniq_by(&dep_name(&1))

    config = Mix.Project.config()
    build_path = Mix.Project.build_path()

    docs_config = Keyword.get(config, :docs, [])

    docs_config =
      docs_config
      |> Keyword.put(:deps, Enum.map(deps, &{dep_name(&1), "./"}))
      |> Keyword.put(
        :source_beam,
        Enum.map(
          deps,
          &Path.join([build_path, "lib", Atom.to_string(dep_name(&1)), "ebin"])
        )
      )
      |> Keyword.put(
        :extras,
        Keyword.get(docs_config, :extras, []) ++
          Enum.flat_map(deps, &readme_path/1)
      )

    run_docs(args, Keyword.put(config, :docs, docs_config))
  end

  @doc "Runs `mix docs` with `args` on the given project `config` (as `Mix.Project.config/0` returns it), documenting the beam dirs in its `docs: [source_beam: ...]`. ExDoc's own `mix docs` ignores `source_beam:` since ExDoc 0.40 and documents only the app's compile path. Used by this task with a config covering every dep, and by `mix bonfire.docs` with the app's own config."
  def run_docs(args, config), do: Mix.Tasks.Docs.run(args, config, generator())

  @doc """
  A generator for `Mix.Tasks.Docs.run/3` that documents the `source_beam:` directories in place of ExDoc's own, and sets `apps:` to the apps in those directories so their modules link within the docs. Without `source_beam:`, ExDoc's directories and apps are kept. `next` is the generator to call, `ExDoc.generate/4` by default.
  """
  def generator(next \\ &ExDoc.generate/4) do
    fn project, version, default_beams, opts ->
      case List.wrap(opts[:source_beam]) do
        [] ->
          next.(project, version, default_beams, Keyword.delete(opts, :source_beam))

        beams ->
          Code.prepend_paths(beams)

          opts =
            opts
            |> Keyword.delete(:source_beam)
            |> Keyword.put(:apps, Enum.map(beams, &beam_dir_app/1))

          next.(project, version, beams, opts)
      end
    end
  end

  # a beam directory is `<build>/lib/<app>/ebin`
  defp beam_dir_app(beam_dir),
    do:
      beam_dir
      |> Path.dirname()
      |> Path.basename()
      |> Bonfire.Common.Types.naughty_to_atom!()

  defp deps(args \\ [[]]) do
    func = loaded_deps_func_name()
    apply(Mix.Dep, func, args)
  end

  defp loaded_deps_func_name() do
    if Keyword.has_key?(Mix.Dep.__info__(:functions), :load_on_environment) do
      :load_on_environment
    else
      :loaded
    end
  end

  defp prepare_list(deps, opts) when is_list(deps) do
    Enum.flat_map(deps, fn
      %Mix.Dep{deps: nested_deps} = dep ->
        [dep] ++ prepare_list(nested_deps, opts)

      dep ->
        [dep]
    end)
  end

  defp readme_path(dep) when not is_nil(dep),
    do: dep_paths(dep, "README.md") |> List.first() |> readme_path(dep)

  defp readme_path(path, dep) when not is_nil(path),
    do: [
      {Bonfire.Common.Types.naughty_to_atom!(path), [filename: "extension-#{dep_name(dep)}"]}
    ]

  defp readme_path(_, _), do: []

  @doc "The directory relative dep paths are expanded against: the configured root, else the current directory. Read at run time, as `:root_path` is only set by the runtime config."
  def root_path, do: Bonfire.Common.Config.get(:root_path) || File.cwd!()

  defp dep_path(dep) do
    path =
      if is_list(dep) && dep[:path],
        do: dep[:path],
        else: (Mix.Project.deps_path() <> "/#{dep_name(dep)}") |> Path.expand(root_path())

    path_if_exists(path)
  end

  defp dep_paths(dep, extra) when is_list(extra),
    do: Enum.flat_map(extra, &dep_paths(dep, &1))

  defp dep_paths(dep, extra) when is_binary(extra) do
    dep_path = dep_path(dep)

    if dep_path do
      path = Path.join(dep_path, extra) |> path_if_exists()
      if path, do: [path], else: []
    else
      []
    end
  end

  defp dep_name(%Mix.Dep{app: dep}) when is_atom(dep), do: dep
  defp dep_name(dep) when is_tuple(dep), do: elem(dep, 0) |> dep_name()
  defp dep_name(dep) when is_atom(dep), do: dep
  defp dep_name(dep) when is_binary(dep), do: dep

  defp path_if_exists(path), do: if(File.exists?(path), do: path)
end
