# SPDX-License-Identifier: AGPL-3.0-only
defmodule Mix.Tasks.Bonfire.Settings.Gaps do
  use Mix.Task
  alias Bonfire.Common.ConfigSettingsRegistry

  @shortdoc "Reports undeclared settings keys and what is wrong with the declarations"

  @moduledoc """
  Builds `Bonfire.Common.ConfigSettingsRegistry` from the compiled code and reports:

    * how many keys are declared (`declare_and_get/4`, `Settings.declare_key/2`), opted out (`declare: false` at a read site), and undeclared: the gaps, every key read with `Config` or `Settings` that nobody declares
    * the registry's warnings, by kind (duplicate or conflicting declarations, unknown types, default drift)

  ## Usage

      just mix bonfire.settings.gaps
      just mix bonfire.settings.gaps --list
      just mix bonfire.settings.gaps --strict

  ## Options

    * `--list` - print every undeclared key, and every warning, not only the counts.
    * `--strict` - exit with an error when a declaration is duplicated, conflicts with a `declare: false` opt-out, or can't be enforced (see `ConfigSettingsRegistry.strict_warnings/0`), for CI. Undeclared keys and default drift are reported, not an error.
  """

  @switches [list: :boolean, strict: :boolean]

  @impl Mix.Task
  def run(argv) do
    {opts, _, _} = OptionParser.parse(argv, switches: @switches)

    Mix.Task.run("app.config")
    ConfigSettingsRegistry.populate()

    declared = ConfigSettingsRegistry.declared()
    undeclared = ConfigSettingsRegistry.undeclared()
    hidden = ConfigSettingsRegistry.hidden()
    warnings = ConfigSettingsRegistry.warnings()
    strict = ConfigSettingsRegistry.strict_warnings()

    Mix.shell().info("""
    Declared: #{map_size(declared)}
    Opted out (declare: false): #{map_size(hidden)}
    Undeclared (gaps): #{map_size(undeclared)}
    """)

    if opts[:list] do
      undeclared
      |> Map.keys()
      |> Enum.map(&inspect/1)
      |> Enum.sort()
      |> Enum.each(&Mix.shell().info("  " <> &1))
    end

    warnings
    |> Enum.group_by(& &1.kind)
    |> Enum.each(fn {kind, list} ->
      Mix.shell().info("Warnings, #{kind}: #{length(list)}")

      if opts[:list] or opts[:strict] do
        Enum.each(list, &Mix.shell().info("  " <> describe(&1)))
      end
    end)

    if opts[:strict] and strict != [] do
      Mix.raise("#{length(strict)} settings declarations to fix, listed above")
    end
  end

  defp describe(%{keys: keys} = warning) do
    at =
      warning
      |> Map.get(:at, [])
      |> Enum.map_join(", ", &"#{Path.relative_to_cwd(to_string(&1.file))}:#{&1.line}")

    "#{inspect(keys)} #{at}"
  end
end
