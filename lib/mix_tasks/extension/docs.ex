defmodule Mix.Tasks.Bonfire.Docs do
  use Mix.Task

  @shortdoc "Generates docs for the app and the extensions listed in its `source_beam:` docs config"
  @requirements ["compile"]

  @moduledoc """
  Runs `mix docs` with the beam directories listed in the project's `docs: [source_beam: ...]`, so every listed extension gets its module pages. See `Mix.Tasks.Bonfire.FullDocs.run_docs/2`.

  The app aliases `docs` to this task, so `mix docs` and `just docs` go through it. Takes the same arguments as `mix docs`.
  """

  @impl true
  def run(args), do: Mix.Tasks.Bonfire.FullDocs.run_docs(args, Mix.Project.config())
end
