defmodule Bonfire.Common.Docs do
  @moduledoc "Reads the docs and guides shown in the app."

  use Bonfire.Common.Config
  alias Bonfire.Common.Text
  alias Bonfire.Common.Types

  @doc "The folder of the docs' markdown pages: `docs/exdoc` as `just docs` builds it, unless configured."
  def dir, do: Config.get([__MODULE__, :dir], "docs/exdoc")

  @doc "The markdown of the docs page called `name` (its file name without `.md`), or `{:error, :not_found}`. A name is letters, digits, dots, dashes and underscores, starting with a letter or digit, so it cannot reach outside `dir/0`."
  def page(name) when is_binary(name) do
    with true <- Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/, name),
         {:ok, markdown} <- File.read(Path.join(dir(), name <> ".md")) do
      {:ok, markdown}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Renders a markdown guide as HTML, cut where a live example goes: `{:html, html}` for each part between, and `{:example, examples_module, example_id}` for each link alone on its line whose URL is `example:<examples module>/<example id>`, such as `[Try it](example:Bonfire.UI.Boundaries.YesMaybeFalseLive.Examples/can)`. Where the docs cannot run LiveView (such as on the ExDoc site) the link stays a link.

  An examples module has `examples/0` (see `Bonfire.UI.Boundaries.YesMaybeFalseLive.Examples`). A link naming a module that does not exist or has no `examples/0` is dropped.
  """
  def example_parts(markdown) when is_binary(markdown) do
    urls =
      markdown
      |> Text.standalone_urls()
      |> Enum.filter(&String.starts_with?(&1, "example:"))

    markdown
    |> Text.markdown_parts(urls)
    |> Enum.flat_map(fn
      {:url, "example:" <> key} -> List.wrap(example(key))
      part -> [part]
    end)
  end

  defp example(key) do
    with [name, id] <- String.split(key, "/", parts: 2),
         # only resolves modules that already exist, so a guide cannot create atoms
         module when is_atom(module) and not is_nil(module) <- Types.maybe_to_module(name),
         true <- function_exported?(module, :examples, 0) do
      {:example, module, id}
    else
      _ -> nil
    end
  end
end
