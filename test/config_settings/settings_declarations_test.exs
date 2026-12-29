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

    # a category whose description matches a term that its setting's name matches too
    Settings.declare_settings_category(:rank_probe,
      name: l("Rank area"),
      description: l("Where the quibblex is tuned.")
    )

    def rank_probes do
      Settings.declare_and_get(
        [
          category: :rank_probe,
          name: l("Quibblex width"),
          scopes: [:user, :instance],
          type: :integer
        ],
        [:rank_probe, :width],
        nil
      )
    end

    # categories whose keys declare different `access:`, for who may open their instance page
    Settings.declare_settings_category(:access_probe, name: l("Access probe"))

    Settings.declare_settings_category(:access_probe_child,
      name: l("Access probe child"),
      parent: :access_probe
    )

    def access_probes do
      Settings.declare_and_get(
        [
          category: :access_probe,
          name: l("No access probe"),
          scopes: [:instance],
          type: :integer
        ],
        [:access_probe, :no_access],
        nil
      )

      Settings.declare_and_get(
        [
          category: :access_probe,
          name: l("Mediate probe"),
          scopes: [:instance],
          access: [edit: :mediate],
          type: :integer
        ],
        [:access_probe, :mediate],
        nil
      )

      Settings.declare_and_get(
        [
          category: :access_probe,
          name: l("Read by mediate probe"),
          scopes: [:user, :instance],
          access: [edit: :configure, read: :mediate],
          type: :integer
        ],
        [:access_probe, :read_by_mediate],
        nil
      )

      # every verb of the list is needed, so it stays one alternative
      Settings.declare_and_get(
        [
          category: :access_probe_child,
          name: l("Child probe"),
          scopes: [:instance],
          access: [edit: [:invite, :block]],
          type: :integer
        ],
        [:access_probe, :child],
        nil
      )

      Settings.declare_and_get(
        [
          category: :access_probe_default,
          name: l("Default probe"),
          scopes: [:instance],
          type: :integer
        ],
        [:access_probe, :default_only],
        nil
      )

      Settings.declare_and_get(
        [
          category: :access_probe_members,
          name: l("Member probe"),
          scopes: [:user],
          access: [edit: :mediate],
          type: :integer
        ],
        [:access_probe, :member_only],
        nil
      )
    end

    Settings.declare_instance_tab(:tab_probe, access: [edit: :invite, read: :mediate])
  end

  # declared by an app of its own, for the per-extension page
  defmodule AppDeclaring do
    use Bonfire.Common.Config
    use Bonfire.Common.Settings
    use Bonfire.Common.Localise

    def probes do
      Settings.declare_and_get(
        [name: l("Beta no category"), scopes: [:user, :instance], type: :boolean],
        [:app_probe, :no_category],
        false
      )

      Settings.declare_and_get(
        [
          category: :app_probe_category,
          name: l("Alpha with category"),
          scopes: [:user, :instance],
          type: :boolean
        ],
        [:app_probe, :with_category],
        false
      )

      Settings.declare_and_get(
        [name: l("Instance only"), scopes: [:instance], type: :boolean],
        [:app_probe, :instance_only],
        false
      )

      Settings.declare_and_get(
        [
          name: l("Read by mediate"),
          scopes: [:instance],
          access: [edit: :configure, read: :mediate],
          type: :boolean
        ],
        [:app_probe, :mediate_reads],
        false
      )

      # no `scopes:`: listed on no page
      Settings.declare_and_get(
        [name: l("No scopes"), type: :boolean],
        [:app_probe, :no_scopes],
        false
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
        [type: Function.identity(:wat)],
        [:declared_probe, :unknown_type],
        nil
      )

      Settings.declare_and_get([type: :integer], [:declared_probe, :internal], 1)
    end
  end

  # more categories under the search probes of `Declaring`, for a page's nested sections and the nav, kept apart so the other tests' trees don't change
  defmodule Nesting do
    use Bonfire.Common.Settings
    use Bonfire.Common.Localise

    # a section inside a section
    Settings.declare_settings_category(:search_probe_deeper,
      name: l("Probe deeper"),
      parent: :search_probe_section
    )

    # a category with its own page
    Settings.declare_settings_category(:search_probe_sub,
      name: l("Probe sub page"),
      description: l("Has a page of its own."),
      parent: :search_probe_page,
      page: true
    )

    # no keys at all, and keys that only an instance may store
    Settings.declare_settings_category(:nest_probe_empty,
      name: l("Probe empty"),
      parent: :search_probe_page
    )

    Settings.declare_settings_category(:nest_probe_instance_only,
      name: l("Probe instance only"),
      parent: :search_probe_page
    )

    # no keys of its own, one under it has
    Settings.declare_settings_category(:nest_probe_hollow,
      name: l("Probe hollow"),
      parent: :search_probe_page
    )

    Settings.declare_settings_category(:nest_probe_hollow_child,
      name: l("Probe hollow child"),
      parent: :nest_probe_hollow
    )

    # a root that holds keys of its own, and a root with a page that has none
    Settings.declare_settings_category(:nest_probe_keyed, name: l("Probe keyed root"))
    Settings.declare_settings_category(:nest_probe_bare_root, name: l("Probe bare root"))

    Settings.declare_settings_category(:nest_probe_bare_page,
      name: l("Probe bare page"),
      parent: :nest_probe_bare_root
    )

    def probes do
      Settings.declare_and_get(
        [
          category: :search_probe_page,
          name: l("Page own"),
          scopes: [:user, :instance],
          type: :integer
        ],
        [:nest_probe, :page_own],
        nil
      )

      Settings.declare_and_get(
        [
          category: :search_probe_deeper,
          name: l("Deeper"),
          scopes: [:user, :instance],
          type: :integer
        ],
        [:nest_probe, :deeper],
        nil
      )

      Settings.declare_and_get(
        [category: :search_probe_sub, name: l("Sub"), scopes: [:user, :instance], type: :integer],
        [:nest_probe, :sub],
        nil
      )

      Settings.declare_and_get(
        [
          category: :nest_probe_instance_only,
          name: l("Instance only"),
          scopes: [:instance],
          type: :integer
        ],
        [:nest_probe, :instance_only],
        nil
      )

      Settings.declare_and_get(
        [
          category: :nest_probe_hollow_child,
          name: l("Hollow child"),
          scopes: [:user, :instance],
          type: :integer
        ],
        [:nest_probe, :hollow_child],
        nil
      )

      Settings.declare_and_get(
        [
          category: :nest_probe_keyed,
          name: l("Keyed"),
          scopes: [:user, :instance],
          type: :integer
        ],
        [:nest_probe, :keyed],
        nil
      )

      # a category whose parent nobody declares (declared in `Conflicting`), and one that only keys name
      Settings.declare_and_get(
        [
          category: :search_probe_lost,
          name: l("Lost key"),
          scopes: [:user, :instance],
          type: :integer
        ],
        [:nest_probe, :lost],
        nil
      )

      Settings.declare_and_get(
        [
          category: :nest_probe_ghost,
          name: l("Ghost key"),
          scopes: [:user, :instance],
          type: :integer
        ],
        [:nest_probe, :ghost],
        nil
      )
    end
  end

  # keys written as a module attribute or through an alias prefix, registered apart from the modules above so their entries don't change the other tests
  defmodule KeyForms do
    use Bonfire.Common.Settings
    alias Bonfire.Common

    @probe_keys [:declared_probe, :attr_key]

    def attr_key, do: Settings.declare_and_get([type: :boolean], @probe_keys, false)

    def alias_prefix,
      do: Settings.declare_and_get([type: :boolean], [Common.Settings, :alias_probe], false)
  end

  defp key_forms_data,
    do: ConfigSettingsRegistry.prepare_data_for_cache([{:test_app, [KeyForms]}])

  defp data,
    do:
      ConfigSettingsRegistry.prepare_data_for_cache([
        {:test_app, [Declaring, Conflicting]}
      ])

  defp key(keys), do: Config.keys_tree(keys)

  test "declare_and_get reads exactly as get does" do
    assert "minimal" == Declaring.header()

    # a stored value, so both reads must return it and not their literal default
    Process.put(key([:declared_probe, :guest_header]), "masthead")

    assert "masthead" == Declaring.header()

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

  describe "a declared key with no category" do
    test "is a warning that fails --strict" do
      data = data()
      kinds = data.warnings |> Enum.map(&{&1.kind, &1.keys}) |> MapSet.new()

      assert {:uncategorised_key, key([:declared_probe, :unknown_type])} in kinds

      assert %{at: [_ | _]} =
               Enum.find(
                 data.warnings,
                 &(&1.kind == :uncategorised_key and
                     &1.keys == key([:declared_probe, :unknown_type]))
               )

      assert :uncategorised_key in Enum.map(
               data.warnings |> Enum.filter(&(&1.kind == :uncategorised_key)),
               & &1.kind
             )
    end

    test "is not a warning for a declared key with a category, or an undeclared read" do
      kinds = data().warnings |> Enum.map(&{&1.kind, &1.keys}) |> MapSet.new()

      refute {:uncategorised_key, key([:declared_probe, :guest_header])} in kinds
      refute {:uncategorised_key, key([:declared_probe, :undeclared])} in kinds
    end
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

    assert [{layout_keys, layout, :edit}] =
             ConfigSettingsRegistry.in_category(:declared_probe_discussions, :user,
               entries: settings
             )

    assert layout_keys == key([:declared_probe, :layout])
    assert %{nested: "Nested threads", flat: "Flat"} == layout[:labels]

    # a member's account may store what a member may
    assert [{^layout_keys, _, :edit}] =
             ConfigSettingsRegistry.in_category(:declared_probe_discussions, :account,
               entries: settings
             )

    # pins the current sort by name; the `:todo` test below wants declaration order
    assert ["Depth", "Layout"] ==
             ConfigSettingsRegistry.in_category(:declared_probe_discussions, :instance,
               entries: settings,
               skip_boundary_check: true
             )
             |> Enum.map(fn {_keys, declaration, _access} -> declaration[:name] end)

    # by key, so this check doesn't depend on row order
    depth_keys = key([:declared_probe, :depth])

    assert {^depth_keys, depth, :edit} =
             ConfigSettingsRegistry.in_category(:declared_probe_discussions, :instance,
               entries: settings,
               skip_boundary_check: true
             )
             |> List.keyfind(depth_keys, 0)

    assert %{3 => "3 levels", 4 => "4 levels"} == depth[:labels]

    # a category whose keys are all instance-only lists nothing for a member
    assert [] ==
             ConfigSettingsRegistry.in_category(:declared_probe_branding, :user,
               entries: settings
             )
  end

  # not built yet; `layout` is declared before `depth`
  @tag :todo
  test "in_category lists a category's declarations in the order they are declared" do
    assert ["Layout", "Depth"] ==
             ConfigSettingsRegistry.in_category(:declared_probe_discussions, :instance,
               entries: data().settings,
               skip_boundary_check: true
             )
             |> Enum.map(fn {_keys, declaration, _access} -> declaration[:name] end)
  end

  # a row shows the default used while nothing is set, but only one it can show
  test "in_category gives each row a default of its declared type, the declaration's own first, and none for code" do
    declared =
      &[category: :default_probe, name: &1, scopes: [:user], type: {:enum, [:calm, :loud]}]

    entries = %{
      [:default_probe, :literal] => %{declared: declared.("Literal"), default: :loud},
      # what the registry keeps for a default it couldn't evaluate, eg. a module attribute
      [:default_probe, :code] => %{
        declared: declared.("Code"),
        default: {:@, [line: 1], [{:default_tone, [line: 1], nil}]}
      },
      [:default_probe, :off_type] => %{declared: declared.("Off type"), default: :shouty},
      [:default_probe, :own] => %{declared: declared.("Own") ++ [default: :calm], default: :loud}
    }

    assert [{"Code", nil}, {"Literal", :loud}, {"Off type", nil}, {"Own", :calm}] ==
             ConfigSettingsRegistry.in_category(:default_probe, :user, entries: entries)
             |> Enum.map(fn {_keys, declaration, _access} ->
               {declaration[:name], declaration[:default]}
             end)
  end

  def shown_probe?(context), do: context[:shown_probe] == true

  test "in_category leaves out a row whose `if:` doesn't hold for the viewer, at every scope" do
    entries =
      for {key, condition} <- [always: nil, some: {__MODULE__, :shown_probe?}] do
        {[:my_app, key],
         %{
           declared: [
             category: :if_probe,
             name: to_string(key),
             scopes: [:user, :instance],
             type: :boolean,
             if: condition
           ]
         }}
      end

    names = fn scope, shown? ->
      ConfigSettingsRegistry.in_category(:if_probe, scope,
        entries: entries,
        skip_boundary_check: true,
        context: %{shown_probe: shown?}
      )
      |> Enum.map(fn {_keys, declaration, _access} -> declaration[:name] end)
    end

    for scope <- [:user, :instance] do
      assert names.(scope, true) == ["always", "some"]
      assert names.(scope, false) == ["always"]
    end
  end

  # an `if:` often asks another extension, which a flavour may not have
  def broken_probe?(_context), do: apply(Bonfire.Common.NoSuchModule, :shown?, [])

  test "in_category hides a row whose `if:` crashes, and keeps the others" do
    entries =
      for {key, condition} <- [always: nil, broken: {__MODULE__, :broken_probe?}] do
        {[:my_app, key],
         %{
           declared: [
             category: :if_probe,
             name: to_string(key),
             scopes: [:user, :instance],
             type: :boolean,
             if: condition
           ]
         }}
      end

    for scope <- [:user, :instance] do
      assert [{_keys, declaration, _access}] =
               ConfigSettingsRegistry.in_category(:if_probe, scope,
                 entries: entries,
                 skip_boundary_check: true,
                 context: %{}
               )

      assert declaration[:name] == "always"
    end
  end

  test "in_category at instance scope marks each row with what the viewer may do, and leaves out what they may not read" do
    settings = data().settings

    rows = fn granted ->
      ConfigSettingsRegistry.in_category(:access_probe, :instance,
        entries: settings,
        granted: granted
      )
      |> Enum.map(fn {_keys, declaration, access} -> {declaration[:name], access} end)
    end

    # control: a viewer holding every verb changes every row
    assert [
             {"Mediate probe", :edit},
             {"No access probe", :edit},
             {"Read by mediate probe", :edit}
           ] == rows.(fn _ -> true end)

    assert [{"Mediate probe", :edit}, {"Read by mediate probe", :read}] ==
             rows.(&(&1 == :mediate))

    assert [] == rows.(fn _ -> false end)

    assert [] ==
             ConfigSettingsRegistry.in_category(:access_probe, :instance, entries: settings),
           "with no viewer, an instance page has no rows"

    assert [{_, _, :edit}] =
             ConfigSettingsRegistry.in_category(:access_probe, :user,
               entries: settings,
               granted: fn _ -> false end
             ),
           "`access:` applies at instance scope only"
  end

  describe "the settings of an app" do
    defp app_settings,
      do:
        ConfigSettingsRegistry.prepare_data_for_cache([
          {:probe_app, [AppDeclaring]},
          {:other_probe_app, [Declaring]}
        ]).settings

    defp app_rows(app, scope, opts) do
      ConfigSettingsRegistry.in_app(app, scope, [entries: app_settings()] ++ opts)
      |> Enum.map(fn {_keys, declaration, access} -> {declaration[:name], access} end)
    end

    test "in_app lists every key the app declares that a scope may store, with or without a category" do
      assert [{"Alpha with category", :edit}, {"Beta no category", :edit}] ==
               app_rows(:probe_app, :user, [])

      assert [
               {"Alpha with category", :edit},
               {"Beta no category", :edit},
               {"Instance only", :edit},
               {"Read by mediate", :edit}
             ] == app_rows(:probe_app, :instance, skip_boundary_check: true)

      # control: a key of another app is listed under its own app
      assert {"Layout", :edit} in app_rows(:other_probe_app, :user, [])
      refute {"Beta no category", :edit} in app_rows(:other_probe_app, :user, [])

      assert [] == app_rows(:no_such_app, :user, [])
    end

    test "in_app at instance scope follows each key's access" do
      rows = &app_rows(:probe_app, :instance, granted: &1)

      assert {"Read by mediate", :read} in rows.(&(&1 == :mediate))
      refute {"Read by mediate", :edit} in rows.(&(&1 == :mediate))
      assert [] == rows.(fn _ -> false end)
    end

    test "apps lists the apps with a key the viewer may see at a scope" do
      settings = app_settings()

      assert [:other_probe_app, :probe_app] ==
               ConfigSettingsRegistry.apps(:user, entries: settings) |> Enum.sort()

      assert [:other_probe_app, :probe_app] ==
               ConfigSettingsRegistry.apps(:instance,
                 entries: settings,
                 granted: fn _ -> true end
               )
               |> Enum.sort()

      assert [] == ConfigSettingsRegistry.apps(:instance, entries: settings)

      # a viewer holding only `:mediate` reads one key of the app
      assert [:probe_app] ==
               ConfigSettingsRegistry.apps(:instance,
                 entries:
                   Map.filter(settings, fn {_keys, entry} ->
                     entry.declared[:app] == :probe_app
                   end),
                 granted: &(&1 == :mediate)
               )
    end

    test "a search result carries the app that declares it" do
      docs =
        ConfigSettingsRegistry.prepare_data_for_cache([{:probe_app, [AppDeclaring]}]).search_docs

      assert %{app: :probe_app} =
               Enum.find(docs.user, &(&1.kind == :setting and &1.name == "Beta no category"))
    end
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

  defp nest_data,
    do: ConfigSettingsRegistry.prepare_data_for_cache([{:test_app, [Declaring, Nesting]}])

  describe "a page's nested sections" do
    test "in_page gives the page's own rows, and its sections nested, each with its rows" do
      assert %{
               slug: :search_probe_page,
               name: "Probe page",
               rows: [{[_, :nest_probe, :page_own], _declaration, :edit}],
               sections: sections
             } = ConfigSettingsRegistry.in_page(:search_probe_page, :user, data: nest_data())

      assert [:nest_probe_hollow, :search_probe_section, :search_probe_sub] ==
               Enum.map(sections, & &1.slug)

      assert %{name: "Probe section", rows: [_ | _], sections: [deeper]} =
               Enum.find(sections, &(&1.slug == :search_probe_section))

      assert %{
               slug: :search_probe_deeper,
               name: "Probe deeper",
               rows: [{[_, :nest_probe, :deeper], _, :edit}],
               sections: []
             } = deeper
    end

    test "a section with a page of its own comes back with its heading and description, and no rows" do
      assert %{sections: sections} =
               ConfigSettingsRegistry.in_page(:search_probe_page, :user, data: nest_data())

      assert sub = Enum.find(sections, &(&1.slug == :search_probe_sub))
      assert %{name: "Probe sub page", description: "Has a page of its own.", page: true} = sub
      refute Map.has_key?(sub, :rows)

      assert %{rows: [{[_, :nest_probe, :sub], _, :edit}]} =
               ConfigSettingsRegistry.in_page(:search_probe_sub, :user, data: nest_data()),
             "control: its own page holds its rows"
    end

    test "a category with an unknown parent has a page with its own rows" do
      data =
        ConfigSettingsRegistry.prepare_data_for_cache([
          {:test_app, [Declaring, Conflicting, Nesting]}
        ])

      assert data.category_tree[:search_probe_lost].path == nil

      assert %{
               slug: :search_probe_lost,
               name: "Lost",
               rows: [{[_, :nest_probe, :lost], _, :edit}],
               sections: []
             } =
               ConfigSettingsRegistry.in_page(:search_probe_lost, :user, data: data)
    end

    test "a section with no rows at the scope is left out, unless one under it has some" do
      user = ConfigSettingsRegistry.in_page(:search_probe_page, :user, data: nest_data())
      slugs = Enum.map(user.sections, & &1.slug)

      refute :nest_probe_empty in slugs
      refute :nest_probe_instance_only in slugs

      instance =
        ConfigSettingsRegistry.in_page(:search_probe_page, :instance,
          data: nest_data(),
          skip_boundary_check: true
        )

      assert :nest_probe_instance_only in Enum.map(instance.sections, & &1.slug),
             "control: at the scope that may store its keys it is there"
    end

    test "a section with no rows of its own stays when one under it has some" do
      assert %{sections: sections} =
               ConfigSettingsRegistry.in_page(:search_probe_page, :user, data: nest_data())

      assert %{rows: [], sections: [%{slug: :nest_probe_hollow_child, rows: [_]}]} =
               Enum.find(sections, &(&1.slug == :nest_probe_hollow))
    end

    test "a section's rows follow what the viewer may read" do
      page =
        ConfigSettingsRegistry.in_page(:search_probe_section, :instance,
          data: nest_data(),
          granted: fn _ -> false end
        )

      assert [] == page.rows
      assert [] == page.sections
    end
  end

  describe "the nav's categories" do
    defp nav(scope \\ :user),
      do:
        ConfigSettingsRegistry.nav_categories(scope,
          data:
            ConfigSettingsRegistry.prepare_data_for_cache([
              {:test_app, [Declaring, Conflicting, Nesting]}
            ])
        )

    test "a root without keys of its own is a heading, over its pages, with the sub-links of the pages" do
      assert %{kind: :heading, name: "Probe area", pages: [page]} =
               Enum.find(nav(), &(&1.slug == :search_probe_root))

      assert %{slug: :search_probe_page, kind: :page, name: "Probe page", sub_pages: [sub]} = page
      assert %{slug: :search_probe_sub, kind: :sub, name: "Probe sub page", page: true} = sub
    end

    test "a root with keys of its own, a category with an unknown parent and a category only keys name are pages under \"Other\"" do
      assert %{kind: :heading, slug: :other, name: "Other", pages: pages} =
               Enum.find(nav(), &(&1.slug == :other))

      assert %{kind: :page, name: "Probe keyed root", sub_pages: []} =
               Enum.find(pages, &(&1.slug == :nest_probe_keyed))

      assert %{kind: :page, name: "Lost"} = Enum.find(pages, &(&1.slug == :search_probe_lost))
      assert %{kind: :page} = Enum.find(pages, &(&1.slug == :nest_probe_ghost))

      top = Enum.map(nav(), & &1.slug)
      assert :search_probe_root in top, "control: a root without keys stays a heading of its own"
      refute :nest_probe_keyed in top
      refute :search_probe_lost in top
      refute :nest_probe_ghost in top
      refute :search_probe_loop_a in Enum.map(pages, & &1.slug), "a cycle stays out"
    end

    test "\"Other\" is the last heading" do
      assert :other == nav() |> List.last() |> Map.get(:slug)
    end

    test "a page with no rows in its subtree is left out, and a heading with no pages left" do
      slugs = Enum.map(nav(), & &1.slug)

      refute :nest_probe_bare_root in slugs
      assert :search_probe_root in slugs, "control: one with rows is there"
      refute :search_probe_loop_a in slugs, "a category with no way up to a root is not a link"
    end
  end

  describe "category access" do
    defp access(slug) do
      case data().category_access[slug] do
        nil -> nil
        access -> Map.new(access, fn {action, verbs} -> {action, MapSet.new(verbs)} end)
      end
    end

    test "gathers the instance verbs of a category's keys and of the categories under it" do
      # `:configure` for the key with no `access:`, a read verb counts for reading only, and a list verb stays one alternative
      assert %{
               edit: MapSet.new([:configure, :mediate, [:invite, :block]]),
               read: MapSet.new([:configure, :mediate, [:invite, :block]])
             } == access(:access_probe)

      assert %{edit: MapSet.new([[:invite, :block]]), read: MapSet.new([[:invite, :block]])} ==
               access(:access_probe_child),
             "a category counts only its own subtree"
    end

    test "gives `:configure` for a category whose keys declare no access" do
      assert %{edit: MapSet.new([:configure]), read: MapSet.new([:configure])} ==
               access(:access_probe_default)
    end

    test "gives nothing for a category with no instance-scope key" do
      assert nil == access(:access_probe_members)
    end

    test "reads the read verb apart from the edit verbs" do
      # the control: `:mediate` is also an edit verb of `:access_probe`, so check a category where it is read-only
      assert %{edit: MapSet.new([:configure]), read: MapSet.new([:configure, :mediate])} ==
               access(:search_probe_section)
    end
  end

  describe "instance tab access" do
    test "keeps a tab's access as declared, by its slug" do
      assert [edit: :invite, read: :mediate] == data().instance_tab_access[:tab_probe]
    end

    test "a tab declaration is not read as a setting" do
      data = data()

      refute Map.has_key?(data.settings, key([:tab_probe]))
      refute Map.has_key?(data.config, key([:tab_probe]))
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

    test "lists a matching category before the settings, though a name match ranks above a description match" do
      assert [%{kind: :category, category: :rank_probe}, %{name: "Quibblex width"}] =
               search("quibblex", :user)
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

    test "`within_category/2` keeps only the results whose category path holds the slug" do
      results = search("probe", :user)
      all = names(results)

      assert "Probe area" in all, "control: the root category is found before narrowing"
      assert "Second probe" in all

      narrowed = ConfigSettingsRegistry.within_category(results, :search_probe_page) |> names()

      refute "Probe area" in narrowed
      assert "Probe page" in narrowed
      assert "Probe section" in narrowed
      assert "Second probe" in narrowed

      assert [] == ConfigSettingsRegistry.within_category(results, :search_probe_nowhere)
      assert results == ConfigSettingsRegistry.within_category(results, nil)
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

  # the registry keeps the labels as written, so anything but texts in a map literal reaches the settings page as code (a computed map crashed every page listing the row)
  test "`labels:` that isn't a map literal of texts is a compile error, not a page that breaks" do
    for {name, labels} <- [
          {"ListLabels", ~S|[on: "On", off: "Off"]|},
          {"ComputedLabels", ~S|Map.new([:on, :off], &{&1, l("Choice")})|},
          {"BoundLabels", ~S|%{on: l("%{state} on", state: "Now"), off: l("Off")}|}
        ] do
      assert_raise CompileError, ~r/labels:/, fn ->
        Code.compile_string("""
        defmodule Bonfire.Common.SettingsDeclarationsTest.#{name} do
          use Bonfire.Common.Settings

          def read,
            do:
              Settings.declare_and_get(
                [type: {:enum, [:on, :off]}, labels: #{labels}],
                [:declared_probe, :refused_labels],
                nil
              )
        end
        """)
      end
    end
  end

  test "control: `labels:` as a map literal of texts and `l/1` texts compiles" do
    assert [{_, _}] =
             Code.compile_string("""
             defmodule Bonfire.Common.SettingsDeclarationsTest.LiteralLabels do
               use Bonfire.Common.Settings

               def read,
                 do:
                   Settings.declare_and_get(
                     [type: {:enum, [:on, :off, 5]}, labels: %{:on => l("On"), :off => "Off", 5 => l("5 km")}],
                     [:declared_probe, :literal_labels],
                     nil
                   )
             end
             """)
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

  test "a tab nobody could change is a compile error" do
    assert_raise CompileError, ~r/access:/, fn ->
      Code.compile_string("""
      defmodule Bonfire.Common.SettingsDeclarationsTest.BadTab do
        use Bonfire.Common.Settings

        Settings.declare_instance_tab(:bad_tab_probe, access: [edit: false, read: :mediate])
      end
      """)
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

  describe "a declaration's key" do
    test "written as a module attribute at the read site is registered under the attribute's value" do
      assert %{declared: declared} = key_forms_data().settings[key([:declared_probe, :attr_key])]
      assert declared[:type] == :boolean
    end

    test "written as a module attribute in the module body is a compile error, not a lost declaration" do
      # in the body the attribute isn't set yet when the declaration is expanded
      for keys <- ["@probe_body_keys", "@probe_body_keys ++ [:more]"] do
        assert_raise CompileError, ~r/key/, fn ->
          Code.compile_string("""
          defmodule Bonfire.Common.SettingsDeclarationsTest.BodyAttributeKey do
            use Bonfire.Common.Settings

            @probe_body_keys [:declared_probe, :attr_body_key]

            Settings.declare_key(#{keys}, type: :boolean)
          end
          """)
        end
      end
    end

    test "written through an alias prefix is registered under the full module name" do
      assert %{declared: declared} =
               key_forms_data().settings[key([Bonfire.Common.Settings, :alias_probe])]

      assert declared[:type] == :boolean
    end

    test "only known at runtime (a variable) is a compile error, not a lost declaration" do
      assert_raise CompileError, ~r/key/, fn ->
        Code.compile_string("""
        defmodule Bonfire.Common.SettingsDeclarationsTest.VariableKey do
          use Bonfire.Common.Settings

          def read(keys), do: Settings.declare_and_get([type: :boolean], keys, false)
        end
        """)
      end
    end
  end
end
