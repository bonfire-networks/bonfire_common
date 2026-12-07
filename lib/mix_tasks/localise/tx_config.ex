defmodule Mix.Tasks.Bonfire.Localise.TxConfig do
  @shortdoc "Points the Transifex config at the repo that keeps each domain"

  @moduledoc """
  Points each resource in the committed `.tx/config` whose domain a path dep keeps (the extensions and forks in `config/deps.path`) at that dep:

  - `file_filter` at `<dep>/priv/localisation/<lang>/LC_MESSAGES/<domain>.po`, so `tx pull` writes its translations into the dep's own repo
  - `source_file` at `priv/localisation/<domain>.pot`, where `mix bonfire.localise.sync` gathers the sources, so `tx push` sends them

  App domains (eg. `bonfire`, `errors`) keep their `file_filter` in the app, and get only their `source_file` pointed at `priv/localisation/<domain>.pot`, the copy the sync makes of their committed `.po`, which CI annotates. Domains with no path dep in this flavour are left as they are.

  Only those lines change: a section is never added, removed or renamed, as Transifex identifies a resource by its section header, so another header would be a duplicate resource there.

  Run by `just localise-tx-setup`, after an extension is added.
  """
  use Mix.Task

  alias Mix.Tasks.Bonfire.Localise.Extract

  @config ".tx/config"

  @impl true
  def run(_args) do
    _ = Mix.Project.get!()
    app_dir = Application.get_env(:bonfire_common, :localisation_path, "priv/localisation")
    root = File.cwd!()

    owners =
      Mix.Dep.cached()
      |> Extract.path_dep_owners()
      |> Map.new(fn {domain, dir} -> {domain, Path.relative_to(dir, root)} end)

    config = File.read!(@config)
    rewritten = rewrite(config, owners, Extract.app_domains(app_dir, Mix.Project.config()[:app]))

    if rewritten != config do
      File.write!(@config, rewritten)
      Mix.shell().info("Updated #{@config}")
    else
      Mix.shell().info("#{@config} already up to date")
    end
  end

  @doc "The config text with the `file_filter` and `source_file` of each section whose domain is in `owners` (and not in `app_domains`) pointed at its owner's dir, relative to the app, and the `source_file` of each app domain pointed at its `.pot`. Every other line is kept as it is."
  def rewrite(config, owners, app_domains) do
    config
    |> String.split("\n")
    |> Enum.map_reduce(nil, fn line, domain ->
      case Regex.run(~r/^\[o:[^:\]]+:p:[^:\]]+:r:([^\]]+)\]/, line) do
        [_, section_domain] ->
          {line, section_domain}

        nil ->
          {rewrite_line(line, domain, owners[domain], domain in app_domains), domain}
      end
    end)
    |> elem(0)
    |> Enum.join("\n")
  end

  defp rewrite_line(line, domain, owner_dir, false) when is_binary(owner_dir) do
    cond do
      String.starts_with?(line, "file_filter") ->
        set_value(line, "#{owner_dir}/priv/localisation/<lang>/LC_MESSAGES/#{domain}.po")

      String.starts_with?(line, "source_file") ->
        set_value(line, "priv/localisation/#{domain}.pot")

      true ->
        line
    end
  end

  # an app domain keeps its translations in the app, but its source goes to Transifex from the `.pot` copy the sync makes, which CI annotates
  defp rewrite_line("source_file" <> _ = line, domain, _owner_dir, true),
    do: set_value(line, "priv/localisation/#{domain}.pot")

  defp rewrite_line(line, _domain, _owner_dir, _app_domain?), do: line

  # keeps the key and its padding
  defp set_value(line, value), do: Regex.replace(~r/=.*$/, line, "= " <> value)
end
