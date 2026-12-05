defmodule Bonfire.Common.SettingsSearchBenchmarkTest do
  @moduledoc """
  Compares ways to match a search term against declared settings (name, keywords, description and key path), at 20, 300 and 3,000 settings, to choose how `Bonfire.Common.ConfigSettingsRegistry` searches them.

  Every candidate gets the same generated settings and the same three terms (a part of one word, three words, and a term nothing matches). A setting matches when every word of the term is found in one of its four texts, and it ranks by the first text a word is found in (name, then keywords, then description, then key path). The candidates:

  - fold on every search: lower-case the texts on each search, then scan them (no index kept);
  - prefolded, scan 4 fields: the texts are lower-cased once, and each search scans the four of every setting;
  - prefolded, scan joined text: each search scans one joined text per setting, and ranks only the settings that match;
  - inverted index, whole words: a map of word to the settings that hold it, which finds whole words only (so it returns less than the others, and shows the floor);
  - inverted index, substring: the same map, with each word of the term matched against every word the map knows.

  A second run compares where the index is kept (a `:persistent_term`, which a read doesn't copy, and an ETS table, which it does, as a cache does), what translating the texts costs, and what `ConfigSettingsRegistry.declared/0` costs today.

  The generated texts draw from 600 made-up words, so the inverted index's vocabulary stops growing with the number of settings sooner than real texts' would.

  Excluded from the normal suite (`@moduletag :benchmark`).

  Run: `just test extensions/bonfire_common/test/config_settings/settings_search_benchmark_test.exs --only benchmark`
  """
  use ExUnit.Case, async: false
  @moduletag :benchmark
  @moduletag timeout: :infinity

  alias Bonfire.Common.ConfigSettingsRegistry
  alias Bonfire.Common.Localise.Gettext.Helpers, as: L10n

  @sizes [20, 300, 3_000]
  @syllables ~w(ba co di fe gu ha jo ki lu me no pa qui ro se ti vu wa xe yo za bre cla dro fli gra ple sto tru)
  @bench [warmup: 0.5, time: 2, memory_time: 0.5]

  # the generated settings

  defp vocabulary do
    for _ <- 1..600, uniq: true do
      Enum.map_join(1..Enum.random(2..4), fn _ -> Enum.random(@syllables) end)
    end
  end

  defp words(vocabulary, range),
    do: Enum.map(1..Enum.random(range)//1, fn _ -> Enum.random(vocabulary) end)

  defp raw_docs(n) do
    # seeded, so every run and every candidate gets the same settings
    :rand.seed(:exsss, {1, 2, 3})
    vocabulary = vocabulary()

    for id <- 1..n do
      %{
        id: id,
        name: vocabulary |> words(2..4) |> Enum.map_join(" ", &String.capitalize/1),
        keywords: words(vocabulary, 0..3),
        description: vocabulary |> words(8..15) |> Enum.join(" ") |> String.capitalize(),
        key_path: Enum.map(1..3, fn _ -> vocabulary |> words(1..2) |> Enum.join("_") end)
      }
    end
  end

  defp terms(raw) do
    doc = Enum.at(raw, div(length(raw), 2))
    [first | _] = String.split(doc.name)

    [
      String.slice(first, 0, 4),
      doc.description |> String.split() |> Enum.take(3) |> Enum.join(" "),
      "zzqx"
    ]
  end

  defp prepared(n) do
    raw = raw_docs(n)
    docs = Enum.map(raw, &folded/1)

    %{
      raw: raw,
      docs: docs,
      index: inverted(docs),
      names: Map.new(docs, &{&1.id, &1.name}),
      terms: terms(raw)
    }
  end

  # the candidates

  defp fold(text), do: String.downcase(text)

  defp split(term), do: term |> fold() |> String.split()

  defp folded(doc) do
    fields = [
      fold(doc.name),
      fold(Enum.join(doc.keywords, " ")),
      fold(doc.description),
      fold(Enum.join(doc.key_path, " "))
    ]

    %{id: doc.id, name: doc.name, fields: fields, all: Enum.join(fields, "\n")}
  end

  defp found?(text, word), do: :binary.match(text, word) != :nomatch

  # the first field any word is found in, or nil when a word is found in none
  defp rank(fields, words) do
    Enum.reduce_while(words, 4, fn word, best ->
      case Enum.find_index(fields, &found?(&1, word)) do
        nil -> {:halt, nil}
        index -> {:cont, min(best, index)}
      end
    end)
  end

  defp ordered(hits), do: hits |> Enum.sort() |> Enum.map(&elem(&1, 2))

  defp scan_fields(docs, term) do
    words = split(term)

    docs
    |> Enum.flat_map(fn doc ->
      case rank(doc.fields, words) do
        nil -> []
        rank -> [{rank, doc.name, doc.id}]
      end
    end)
    |> ordered()
  end

  defp scan_joined(docs, term) do
    words = split(term)

    docs
    |> Enum.flat_map(fn doc ->
      if Enum.all?(words, &found?(doc.all, &1)),
        do: [{rank(doc.fields, words), doc.name, doc.id}],
        else: []
    end)
    |> ordered()
  end

  defp fold_then_scan(raw, term), do: raw |> Enum.map(&folded/1) |> scan_fields(term)

  # word => %{setting id => the first field that holds the word}
  defp inverted(docs) do
    for doc <- docs,
        {field, index} <- Enum.with_index(doc.fields),
        word <- String.split(field),
        reduce: %{} do
      acc ->
        Map.update(acc, word, %{doc.id => index}, fn hits ->
          Map.update(hits, doc.id, index, &min(&1, index))
        end)
    end
  end

  defp intersect([first | rest]) do
    Enum.reduce(rest, first, fn hits, acc ->
      for {id, rank} <- acc, other = hits[id], into: %{}, do: {id, min(rank, other)}
    end)
  end

  defp intersect([]), do: %{}

  defp by_rank(hits, names),
    do: hits |> Enum.map(fn {id, rank} -> {rank, names[id], id} end) |> ordered()

  defp index_whole_words(index, names, term) do
    term
    |> split()
    |> Enum.map(&Map.get(index, &1, %{}))
    |> intersect()
    |> by_rank(names)
  end

  defp index_substring(index, names, term) do
    term
    |> split()
    |> Enum.map(fn word ->
      Enum.reduce(index, %{}, fn {token, hits}, acc ->
        if found?(token, word),
          do: Map.merge(acc, hits, fn _id, a, b -> min(a, b) end),
          else: acc
      end)
    end)
    |> intersect()
    |> by_rank(names)
  end

  test "the candidates that match parts of words give the same results" do
    for n <- @sizes do
      %{raw: raw, docs: docs, index: index, names: names, terms: [one_word, _three, miss] = terms} =
        prepared(n)

      for term <- terms do
        expected = scan_fields(docs, term)

        assert scan_joined(docs, term) == expected
        assert fold_then_scan(raw, term) == expected
        assert index_substring(index, names, term) == expected
      end

      assert scan_fields(docs, one_word) != [], "control: the one-word term finds a setting"
      assert scan_fields(docs, miss) == []
    end
  end

  test "matching a term, by candidate and number of settings" do
    inputs = Enum.map(@sizes, &{"#{&1} settings", prepared(&1)})

    Benchee.run(
      %{
        "fold on every search" => fn i -> Enum.map(i.terms, &fold_then_scan(i.raw, &1)) end,
        "prefolded, scan 4 fields" => fn i -> Enum.map(i.terms, &scan_fields(i.docs, &1)) end,
        "prefolded, scan joined text" => fn i -> Enum.map(i.terms, &scan_joined(i.docs, &1)) end,
        "inverted index, whole words" => fn i ->
          Enum.map(i.terms, &index_whole_words(i.index, i.names, &1))
        end,
        "inverted index, substring" => fn i ->
          Enum.map(i.terms, &index_substring(i.index, i.names, &1))
        end
      },
      [inputs: inputs] ++ @bench
    )
  end

  test "where the index is kept, and what translating it costs" do
    %{raw: raw, docs: docs} = prepared(300)

    term_key = {__MODULE__, :docs}
    :persistent_term.put(term_key, docs)
    table = :ets.new(:settings_search_benchmark, [:set, :public, read_concurrency: true])
    :ets.insert(table, {:docs, docs})

    on_exit(fn -> :persistent_term.erase(term_key) end)

    IO.puts("declared keys in the real registry: #{map_size(ConfigSettingsRegistry.declared())}")

    registry = ConfigSettingsRegistry.cached_data()

    IO.puts(
      "documents to search at instance scope: #{length(registry.search_docs.instance)}, found for \"header\": #{length(ConfigSettingsRegistry.search("header", :instance, skip_boundary_check: true))}"
    )

    Benchee.run(
      %{
        "read 300 settings from a persistent_term" => fn -> :persistent_term.get(term_key) end,
        "read 300 settings from ETS (copied)" => fn -> :ets.lookup(table, :docs) end,
        "translate 300 settings (gettext, no translation found)" => fn ->
          Enum.map(raw, fn doc ->
            {L10n.localise_dynamic(doc.name, Bonfire.Common),
             L10n.localise_dynamic(doc.description, Bonfire.Common),
             Enum.map(doc.keywords, &L10n.localise_dynamic(&1, Bonfire.Common))}
          end)
        end,
        "today: ConfigSettingsRegistry.declared/0 (real registry)" => fn ->
          ConfigSettingsRegistry.declared()
        end,
        "search/3, real registry, index kept" => fn ->
          ConfigSettingsRegistry.search("header", :instance, skip_boundary_check: true)
        end,
        # what the first search in a language pays: the registry's documents translated
        "search/3, real registry, translated on the call" => fn ->
          ConfigSettingsRegistry.search("header", :instance,
            skip_boundary_check: true,
            data: registry
          )
        end
      },
      @bench
    )
  end
end
