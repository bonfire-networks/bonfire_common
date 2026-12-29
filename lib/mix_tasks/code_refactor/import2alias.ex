defmodule Mix.Tasks.Import2alias do
  use Mix.Task

  @impl true
  def run(args) do
    unless Version.match?(System.version(), ">= 1.10.0-rc") do
      Mix.raise("Elixir v1.10+ is required!")
    end

    case args do
      [module, alias] ->
        run(
          Bonfire.Common.Types.naughty_to_atom!("Elixir." <> module),
          Bonfire.Common.Types.naughty_to_atom!("Elixir." <> alias)
        )

      _ ->
        Mix.raise("Usage: elixir -r lib_import2alias.ex -S mix import2alias MODULE ALIAS")
    end
  end

  defp run(module, alias) do
    {:ok, _} = Import2Alias.Server.start_link(module)

    Code.compiler_options(parser_options: [columns: true])

    args = ["--force", "--tracer", "Import2Alias.CallerTracer"]

    # Mix.Task.rerun("compile.elixir", args)
    deps = Bonfire.Mixer.deps_names_for(:bonfire)
    # 

    Mix.Tasks.Bonfire.Extension.Compile.try_compile(deps, args)

    entries = Import2Alias.Server.entries()
    Import2Alias.import2alias(alias, entries)
  end
end
