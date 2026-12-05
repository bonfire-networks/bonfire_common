defmodule Bonfire.Common.SettingsDeclarationsTest do
  @moduledoc """
  Declarations at the read site (`declare_and_get/4`), without one (`Settings.declare_key/2`), and of categories, as `Bonfire.Common.ConfigSettingsRegistry` puts them together: one entry per key normalised with `Config.keys_tree/1`, a declared key is a setting whatever macro reads it, the declaration's strings are translated when read, and duplicate or conflicting declarations are warnings.

  Built with `prepare_data_for_cache/1` from the modules below only, so the global registry is left alone.
  """
  use ExUnit.Case, async: true
  @moduletag :backend

  alias Bonfire.Common.Config
  alias Bonfire.Common.ConfigSettingsRegistry
  require Bonfire.Common.Settings

  defmodule Declaring do
    use Bonfire.Common.Config
    use Bonfire.Common.Settings
    use Bonfire.Common.Localise

    Settings.declare_key([Bonfire.Common.SettingsDeclarationsTest, :include, :*],
      type: :boolean,
      scopes: [:user, :instance]
    )

    Settings.declare_settings_category(:declared_probe_branding, name: l("Branding"))

    def header do
      Settings.declare_and_get(
        [
          category: :declared_probe_branding,
          name: l("Header layout"),
          keywords: [l("banner"), l("masthead")],
          scopes: [:instance],
          type: {:enum, ~w(minimal logo_left masthead)}
        ],
        [:declared_probe, :guest_header],
        "minimal"
      )
    end

    def layout do
      Settings.declare_and_get(
        [
          category: :declared_probe_discussions,
          name: l("Layout"),
          scopes: [:user, :instance],
          type: {:enum, [:nested, :flat]},
          labels: %{nested: l("Nested threads"), flat: l("Flat")}
        ],
        [:declared_probe, :layout],
        nil
      )
    end

    def depth do
      Settings.declare_and_get(
        [
          category: :declared_probe_discussions,
          name: l("Depth"),
          scopes: [:instance],
          type: {:enum, [3, 4]},
          labels: %{3 => l("3 levels"), 4 => l("4 levels")}
        ],
        [:declared_probe, :depth],
        3
      )
    end

    def read do
      Config.declare_and_get(
        [name: l("Guest title"), type: :string],
        [:declared_probe, :title],
        nil
      )

      # read under the app its options name
      Settings.declare_and_get([type: :boolean], [:declared_probe, :in_app], false,
        otp_app: :bonfire_common
      )

      # a second read with another default: drift
      Settings.get([:declared_probe, :guest_header], "masthead")
      Settings.get([:declared_probe, :internal], 1, declare: false)
      Settings.get([:declared_probe, :undeclared], nil)
    end

    # a tree of categories, three deep, for the search
    Settings.declare_settings_category(:search_probe_root, name: l("Probe area"))

    Settings.declare_settings_category(:search_probe_page,
      name: l("Probe page"),
      parent: :search_probe_root
    )

    Settings.declare_settings_category(:search_probe_section,
      name: l("Probe section"),
      parent: :search_probe_page
    )

    def search_probes do
      Settings.declare_and_get(
        [
          category: :search_probe_section,
          name: l("Zorblat width"),
          scopes: [:user, :instance],
          type: :integer
        ],
        [:search_probe, :by_name],
        nil
      )

      Settings.declare_and_get(
        [
          category: :search_probe_section,
          name: l("Second probe"),
          keywords: [l("zorblat")],
          scopes: [:user, :instance],
          type: :integer
        ],
        [:search_probe, :by_keyword],
        nil
      )

      Settings.declare_and_get(
        [
          category: :search_probe_section,
          name: l("Third probe"),
          description: l("Changes how the zorblat behaves."),
          scopes: [:user, :instance],
          type: :integer
        ],
        [:search_probe, :by_description],
        nil
      )

      Settings.declare_and_get(
        [
          category: :search_probe_section,
          name: l("Zorblat of the instance"),
          scopes: [:instance],
          access: [edit: :configure, read: :mediate],
          type: :integer
        ],
        [:search_probe, :instance_only],
        nil
      )

      Settings.declare_and_get(
        [
          category: :search_probe_section,
          name: l("Unrelated"),
          scopes: [:user, :instance],
          type: :integer
        ],
        [:search_probe, :other],
        nil
      )
    end
  end

  defmodule Conflicting do
    use Bonfire.Common.Settings

    # two categories that name each other as parent, and one whose parent nobody declares
    Settings.declare_settings_category(:search_probe_loop_a,
      name: "Loop A",
      parent: :search_probe_loop_b
    )

    Settings.declare_settings_category(:search_probe_loop_b,
      name: "Loop B",
      parent: :search_probe_loop_a
    )

    Settings.declare_settings_category(:search_probe_lost,
      name: "Lost",
      parent: :search_probe_nowhere
    )

    def read do
      Settings.declare_and_get([type: :string], [:declared_probe, :twice], nil)
      Settings.declare_and_get([type: :string], [:declared_probe, :twice], nil)
      # a type the compiler can't see is checked when the registry is built
      Settings.declare_and_get(
        [type: String.to_atom("wat")],
        [:declared_probe, :unknown_type],
        nil
      )

      Settings.declare_and_get([type: :integer], [:declared_probe, :internal], 1)
    end
  end

  defp data,
    do:
      ConfigSettingsRegistry.prepare_data_for_cache([
        {:test_app, [Declaring, Conflicting]}
      ])

  defp key(keys), do: Config.keys_tree(keys)

  test "declare_and_get reads exactly as get does" do
    assert "minimal" == Declaring.header()

    assert Declaring.header() ==
             Bonfire.Common.Settings.get([:declared_probe, :guest_header], "minimal")
  end

  test "a key read with Config but declared is a setting, under its normalised key" do
    data = data()
    title = key([:declared_probe, :title])

    assert %{declared: declared} = data.settings[title]
    assert declared[:type] == :string
    refute Map.has_key?(data.config, key([:declared_probe, :title]))
  end

  test "declaration strings stay untranslated in the cache and are translated when read" do
    data = data()
    entry = data.settings[key([:declared_probe, :guest_header])]
    assert "Header layout" == entry.declared[:name]
    assert Declaring == entry.declared[:declared_in]

    localised = ConfigSettingsRegistry.localise(entry.declared)
    assert "Header layout" == localised[:name]
    assert ["banner", "masthead"] == localised[:keywords]
  end

  test "a wildcard declaration and a category are registered" do
    data = data()

    assert [{pattern, declaration}] = data.declared.wildcards
    assert List.last(pattern) == :*
    assert declaration[:type] == :boolean
    assert %{declared_probe_branding: category} = data.categories
    assert "Branding" == category[:name]
    assert Declaring == category[:declared_in]
  end

  test "duplicate, conflicting and unknown-type declarations are warnings, and so is drift" do
    kinds = data().warnings |> Enum.map(&{&1.kind, &1.keys}) |> MapSet.new()

    assert {:duplicate_declaration, key([:declared_probe, :twice])} in kinds
    assert {:declared_and_hidden, key([:declared_probe, :internal])} in kinds
    assert {:unknown_type, key([:declared_probe, :unknown_type])} in kinds
    assert {:default_drift, key([:declared_probe, :guest_header])} in kinds
  end

  test "an undeclared key is a gap, and one opted out with declare: false is hidden" do
    data = data()
    undeclared = data.settings[key([:declared_probe, :undeclared])]
    assert undeclared.declared == nil
    refute undeclared.hidden
    assert data.settings[key([:declared_probe, :internal])].hidden
  end

  test "in_category lists a category's declarations that a scope may store, by name, with labels translated" do
    settings = data().settings

    assert [{layout_keys, layout}] =
             ConfigSettingsRegistry.in_category(:declared_probe_discussions, :user, settings)

    assert layout_keys == key([:declared_probe, :layout])
    assert %{nested: "Nested threads", flat: "Flat"} == layout[:labels]

    # a member's account may store what a member may
    assert [{^layout_keys, _}] =
             ConfigSettingsRegistry.in_category(:declared_probe_discussions, :account, settings)

    assert ["Depth", "Layout"] ==
             ConfigSettingsRegistry.in_category(:declared_probe_discussions, :instance, settings)
             |> Enum.map(fn {_keys, declaration} -> declaration[:name] end)

    assert %{3 => "3 levels", 4 => "4 levels"} ==
             ConfigSettingsRegistry.in_category(:declared_probe_discussions, :instance, settings)
             |> hd()
             |> elem(1)
             |> Keyword.get(:labels)

    # a category whose keys are all instance-only lists nothing for a member
    assert [] == ConfigSettingsRegistry.in_category(:declared_probe_branding, :user, settings)
  end

  test "a read naming its otp_app is registered under that app" do
    data = data()
    assert %{declared: _} = data.settings[[:bonfire_common, :declared_probe, :in_app]]
  end

  describe "the category tree" do
    test "gives each category its path from the root, and its children" do
      tree = data().category_tree

      assert tree[:search_probe_section].path ==
               [:search_probe_root, :search_probe_page, :search_probe_section]

      assert tree[:search_probe_section].parent == :search_probe_page
      assert tree[:search_probe_root].path == [:search_probe_root]
      assert tree[:search_probe_root].children == [:search_probe_page]
      assert tree[:search_probe_page].children == [:search_probe_section]

      # a category that declarations name but nobody declares is a root
      assert tree[:declared_probe_discussions].path == [:declared_probe_discussions]
    end

    test "warns about a cycle and an unknown parent, and gives those categories no path" do
      data = data()
      kinds = data.warnings |> Enum.map(&{&1.kind, &1.keys}) |> MapSet.new()

      assert {:category_cycle, [:search_probe_loop_a]} in kinds
      assert {:category_cycle, [:search_probe_loop_b]} in kinds
      assert {:unknown_parent, [:search_probe_lost]} in kinds

      refute {:unknown_parent, [:search_probe_page]} in kinds,
             "control: a declared parent is fine"

      assert data.category_tree[:search_probe_loop_a].path == nil
      assert data.category_tree[:search_probe_lost].path == nil
    end
  end

  describe "the search docs" do
    test "are built per scope, untranslated, with their category path and without wildcard keys" do
      docs = data().search_docs
      by_name = key([:search_probe, :by_name])
      instance_only = key([:search_probe, :instance_only])

      assert %{name: "Zorblat width", declared_in: Declaring} =
               doc = Enum.find(docs.user, &(&1.keys == by_name))

      assert doc.path == [:search_probe_root, :search_probe_page, :search_probe_section]

      refute Enum.any?(docs.user, &(&1.keys == instance_only))

      assert Enum.any?(docs.account, &(&1.keys == by_name)),
             "an account may store what a member may"

      assert %{verbs: [:configure, :mediate]} =
               Enum.find(docs.instance, &(&1.keys == instance_only))

      for scope <- [:user, :account, :instance] do
        refute Enum.any?(docs[scope], &(is_list(&1.keys) and :* in &1.keys))
      end

      # a category is a doc where it, or a category under it, holds a key for the scope
      for slug <- [:search_probe_root, :search_probe_page, :search_probe_section] do
        assert %{kind: :category} =
                 Enum.find(docs.user, &(&1.kind == :category and &1.category == slug))
      end

      refute Enum.any?(
               docs.user,
               &(&1.kind == :category and &1.category == :declared_probe_branding)
             ),
             "a category whose keys are all instance-only is no doc for a member"

      assert Enum.any?(
               docs.instance,
               &(&1.kind == :category and &1.category == :declared_probe_branding)
             )
    end
  end

  describe "search" do
    defp search(term, scope, opts \\ []),
      do: ConfigSettingsRegistry.search(term, scope, Keyword.put_new(opts, :data, data()))

    defp names(results), do: Enum.map(results, & &1.name)

    test "ranks a match in the name before one in a keyword, then the description" do
      assert ["Zorblat width", "Second probe", "Third probe"] ==
               search("zorblat", :user) |> names()
    end

    test "ignores case, matches parts of words and the key path, and needs every word" do
      assert ["Zorblat width"] == search("ZORBLAT WID", :user) |> names()
      assert ["Second probe"] == search("by_keyword", :user) |> names()
      assert ["Third probe"] == search("third zorblat", :user) |> names()
      assert [] == search("zorblat unrelated", :user)
      assert [] == search("zzqx", :user)
    end

    test "returns nothing for a blank term" do
      assert [] == search("", :user)
      assert [] == search("   ", :user)
    end

    test "gives each result its category path, root first, with names" do
      assert [%{keys: keys, category: :search_probe_section, category_path: path} | _] =
               search("zorblat width", :user)

      assert keys == key([:search_probe, :by_name])

      assert path == [
               search_probe_root: "Probe area",
               search_probe_page: "Probe page",
               search_probe_section: "Probe section"
             ]
    end

    test "finds a category by its name" do
      assert [%{kind: :category, category: :search_probe_section, name: "Probe section"}] =
               search("probe section", :user)
    end

    test "at instance scope, keeps only what the viewer may read or change" do
      everything = search("zorblat", :instance, skip_boundary_check: true) |> names()

      assert "Zorblat of the instance" in everything,
             "control: it is found when nothing is checked"

      assert "Zorblat width" in everything

      # a role that holds only :mediate reads the one key that names it
      assert ["Zorblat of the instance"] ==
               search("zorblat", :instance, granted: &(&1 == :mediate)) |> names()

      assert everything == search("zorblat", :instance, granted: &(&1 == :configure)) |> names()

      # with no viewer, nothing
      assert [] == search("zorblat", :instance)
      assert [] == search("zorblat", :instance, granted: fn _ -> false end)
    end

    test "translates the registry's docs once per language, and keeps them" do
      locale = Bonfire.Common.Localise.get_locale_id()
      assert is_list(ConfigSettingsRegistry.search("zzqx", :user))

      assert {stamp, %{user: _, account: _, instance: _} = index} =
               :persistent_term.get({ConfigSettingsRegistry, :search, locale})

      assert stamp == ConfigSettingsRegistry.cached_data().stamp

      ConfigSettingsRegistry.search("zzqx", :user)

      assert :erts_debug.same(
               index,
               elem(:persistent_term.get({ConfigSettingsRegistry, :search, locale}), 1)
             ),
             "a second search reads the kept index"

      Bonfire.Common.Localise.put_locale("fr")
      other = Bonfire.Common.Localise.get_locale_id()
      assert other != locale, "control: the language changed"

      ConfigSettingsRegistry.search("zzqx", :user)
      assert {^stamp, _} = :persistent_term.get({ConfigSettingsRegistry, :search, other})
    end
  end

  test "`scope:`, or `scopes:` that isn't a list, is a compile error, not an unscoped key" do
    for declaration <- ["[scope: :instance]", "[scopes: :instance]"] do
      assert_raise CompileError, ~r/scopes:/, fn ->
        Code.compile_string("""
        defmodule Bonfire.Common.SettingsDeclarationsTest.BadScope do
          use Bonfire.Common.Settings

          def read,
            do: Settings.declare_and_get(#{declaration}, [:declared_probe, :bad_scope], nil)
        end
        """)
      end
    end
  end

  test "a widget name or a typo as the type is a compile error, not an unchecked key" do
    assert_raise CompileError, ~r/not a settings value type/, fn ->
      Code.compile_string("""
      defmodule Bonfire.Common.SettingsDeclarationsTest.WidgetType do
        use Bonfire.Common.Settings

        def read,
          do: Settings.declare_and_get([type: :toggle], [:declared_probe, :widget_type], false)
      end
      """)
    end
  end

  test "`labels:` written as a list is a compile error, not a page that breaks" do
    assert_raise CompileError, ~r/labels:/, fn ->
      Code.compile_string("""
      defmodule Bonfire.Common.SettingsDeclarationsTest.ListLabels do
        use Bonfire.Common.Settings

        def read,
          do:
            Settings.declare_and_get(
              [type: {:enum, [:on, :off]}, labels: [on: "On", off: "Off"]],
              [:declared_probe, :list_labels],
              nil
            )
      end
      """)
    end
  end

  test "`access:` in a wrong shape is a compile error, not a save refused at runtime" do
    for access <- [
          "[view: :mediate]",
          ~s([read: "mediate"]),
          ":mediate",
          "[edit: [:configure, false]]",
          # nobody, admins included, could change the key
          "[edit: false, read: :mediate]"
        ] do
      assert_raise CompileError, ~r/access:/, fn ->
        Code.compile_string("""
        defmodule Bonfire.Common.SettingsDeclarationsTest.BadAccess do
          use Bonfire.Common.Settings

          def read,
            do:
              Settings.declare_and_get(
                [scopes: [:instance], access: #{access}],
                [:declared_probe, :bad_access],
                nil
              )
        end
        """)
      end
    end
  end

  test "a declaration in a module that only requires Settings is a compile error, not lost" do
    assert_raise CompileError, ~r/use Bonfire.Common.Settings/, fn ->
      Code.compile_string("""
      defmodule Bonfire.Common.SettingsDeclarationsTest.RequireOnly do
        require Bonfire.Common.Settings

        def read,
          do: Bonfire.Common.Settings.declare_and_get([type: :string], [:declared_probe, :lost], nil)
      end
      """)
    end
  end
end
