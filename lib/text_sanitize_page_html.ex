if Code.ensure_loaded?(HtmlSanitizeEx) do
  defmodule Bonfire.Common.Text.SanitizePageHTML do
    @moduledoc """
    Sanitises the HTML of a page or a section written on this instance: everything `Bonfire.Common.Text.SanitizeImportedHTML` does (its tags, attributes and URLs, and removing anything that could run), except that a `class` keeps every token that looks like a utility class, as the layout of a page is written with them.

    Limitation: any such class is kept, so page content can use the instance's own styles; use it for content only people allowed to write pages can store.
    """
    use HtmlSanitizeEx, extend: Bonfire.Common.Text.SanitizeImportedHTML

    alias Bonfire.Common.Text.SanitizeImportedHTML

    # page authors may use utility classes (eg. `md:grid-cols-[1fr_2fr]`), unlike imported content, whose own classes are the only ones kept
    @class_token ~r/\A[a-zA-Z0-9:\/\[\]._-]+\z/

    # the node is sanitised by the imported-content scrubber without its `class`, which is then filtered here and put back on what is kept
    def scrub({tag, attributes, children}) when is_binary(tag) and is_list(attributes) do
      {classes, others} = Enum.split_with(attributes, &match?({"class", _}, &1))

      case SanitizeImportedHTML.scrub({tag, others, children}) do
        {kept_tag, kept_attributes, kept_children} when is_binary(kept_tag) ->
          {kept_tag, class_attributes(classes) ++ kept_attributes, kept_children}

        other ->
          other
      end
    end

    defp class_attributes(classes) do
      tokens =
        classes
        |> Enum.flat_map(fn {"class", value} ->
          :binary.split(to_string(value), [" ", "\t", "\n", "\r", "\f"], [:global, :trim_all])
        end)
        |> Enum.filter(&Regex.match?(@class_token, &1))

      if tokens == [], do: [], else: [{"class", Enum.join(tokens, " ")}]
    end
  end
end
