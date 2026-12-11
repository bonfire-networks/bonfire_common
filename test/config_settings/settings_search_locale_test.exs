defmodule Bonfire.Common.SettingsSearchLocaleTest do
  @moduledoc """
  The settings search translates the declared names once per language and keeps the result (`ConfigSettingsRegistry.search_index/1`). What it keeps must not depend on who searched first: each viewer gets the names in their own text language, with their own fallback languages.

  The registry's cached data is replaced by one planted setting (and the original put back), whose name is a msgid with the fixtures of `Bonfire.Common.Localise.LocaleFallbackTest`: "3 days ago" in `bonfire_ui_common` is translated in `it` and not in `fr_FR`. Each viewer runs in its own process, as two LiveViews would, since the Gettext locale and the fallback extras are kept per process. Only the Gettext locale is set, as those tests do, so both viewers share the CLDR locale the index is kept under.
  """
  use ExUnit.Case, async: false

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend

  alias Bonfire.Common.ConfigSettingsRegistry
  alias Bonfire.Common.Localise
  alias Bonfire.Common.Localise.Gettext, as: Backend
  alias Bonfire.Common.Localise.Gettext.Fallback

  @msgid "3 days ago"
  @msgid_it "3 giorni fa"
  @keys [:bonfire_common, :b6_search_locale_probe]
  @term "b6_search_locale_probe"

  setup do
    original = ConfigSettingsRegistry.cached_data()
    index_key = {ConfigSettingsRegistry, :search, Localise.get_locale_id()}

    doc = %{
      kind: :setting,
      keys: @keys,
      category: nil,
      path: nil,
      declared_in: Bonfire.UI.Common,
      app: :bonfire_common,
      name: @msgid,
      description: nil,
      keywords: nil,
      key_text: Enum.map_join(@keys, " ", &to_string/1),
      verbs: []
    }

    # a new stamp, so no index kept from the real registry is used
    :persistent_term.put(
      ConfigSettingsRegistry,
      Map.merge(original, %{
        stamp: System.unique_integer([:positive]),
        categories: %{},
        category_tree: %{},
        search_docs: %{user: [doc], account: [], instance: []}
      })
    )

    on_exit(fn ->
      :persistent_term.put(ConfigSettingsRegistry, original)
      :persistent_term.erase(index_key)
    end)

    :ok
  end

  # what a viewer in `locale`, with `extras` as their other languages, finds, in a process of its own
  defp search_as(locale, extras) do
    Task.async(fn ->
      Gettext.put_locale(Backend, locale)
      Fallback.delete_extras()
      if extras != [], do: Localise.put_fallback_extras(extras)

      own_name =
        ConfigSettingsRegistry.localise(name: @msgid, declared_in: Bonfire.UI.Common)[:name]

      found = ConfigSettingsRegistry.search(@term, :user) |> Enum.map(& &1.name)

      {own_name, found}
    end)
    |> Task.await()
  end

  # the index's strings depend on the Gettext locale and the viewer's fallback languages, not only the CLDR locale
  describe "search index per viewer language" do
    test "a viewer without a fallback language doesn't get the names of the viewer who built the index with one" do
      # the first viewer builds the index, with Italian as another language they understand
      assert {@msgid_it, [@msgid_it]} = search_as("fr_FR", ["it"]),
             "precondition: the fixture falls back to Italian for this viewer"

      # the second has the same text language and no extras: the name is English for them
      assert {@msgid, found} = search_as("fr_FR", [])
      assert found == [@msgid]
    end

    test "a viewer in another text language doesn't get the names of the viewer who built the index" do
      assert {@msgid_it, [@msgid_it]} = search_as("it", [])

      assert {@msgid, found} = search_as("en", [])
      assert found == [@msgid]
    end
  end
end
