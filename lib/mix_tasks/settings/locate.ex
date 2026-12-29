# SPDX-License-Identifier: AGPL-3.0-only
defmodule Mix.Tasks.Bonfire.Settings.Locate do
  use Mix.Task
  alias Bonfire.Common.ConfigSettingsRegistry

  @shortdoc "Shows where a settings key is declared and read"

  @moduledoc """
  Prints where a key is declared (with its declaration) and every place it is read, from `Bonfire.Common.ConfigSettingsRegistry`. The key is given as Elixir terms, and is normalised as reads resolve it (`Bonfire.Common.Config.keys_tree/1`), so `[:ui, :theme, :accent]` finds `[:bonfire, :ui, :theme, :accent]`.

  ## Usage

      just mix bonfire.settings.locate "[:ui, :theme, :accent]"
  """

  @impl Mix.Task
  def run([key | _]) do
    Mix.Task.run("app.config")
    ConfigSettingsRegistry.populate()

    keys =
      case Code.string_to_quoted(key) do
        {:ok, quoted} -> safe_eval(quoted)
        _ -> Mix.raise("Not a key: #{key}")
      end

    case ConfigSettingsRegistry.locate(keys) do
      nil ->
        Mix.shell().info("No read site or declaration found for #{inspect(keys)}")

      entry ->
        Mix.shell().info("#{inspect(entry.keys)} (#{entry.kind})")

        if entry.declared do
          %{file: file, line: line} = entry.declared_at
          Mix.shell().info("Declared at #{Path.relative_to_cwd(to_string(file))}:#{line}")
          Mix.shell().info("  " <> inspect(entry.declared, pretty: true))
        else
          Mix.shell().info("Not declared")
        end

        Mix.shell().info("Read at #{length(entry.locations)} site(s):")

        Enum.each(entry.locations, fn loc ->
          Mix.shell().info(
            "  #{Path.relative_to_cwd(to_string(loc.file))}:#{loc.line} default: #{inspect(loc.default)}"
          )
        end)
    end
  end

  def run(_), do: Mix.raise("Usage: mix bonfire.settings.locate \"[:ui, :theme, :accent]\"")

  # only literals (atoms, strings, lists, aliases), never code
  defp safe_eval({:__aliases__, _, parts}),
    do: Bonfire.Common.Types.naughty_to_atom!(Enum.join([Elixir | parts], "."))

  defp safe_eval(list) when is_list(list), do: Enum.map(list, &safe_eval/1)
  defp safe_eval(atom) when is_atom(atom), do: atom
  defp safe_eval(text) when is_binary(text), do: text
  defp safe_eval(other), do: Mix.raise("Not a key: #{Macro.to_string(other)}")
end
