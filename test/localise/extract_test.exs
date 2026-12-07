defmodule Bonfire.Common.Localise.ExtractTest do
  @moduledoc """
  `mix bonfire.localise.extract` compiles every path dep with the Gettext extractor on, then writes each domain's strings back to the repo that owns it. These cover which repo that is, and what gets written.
  """
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend
  @moduletag :tmp_dir

  alias Mix.Tasks.Bonfire.Localise.Extract

  test "each path dep owns the domain named after it, and git or Hex deps own none" do
    deps = [
      %Mix.Dep{
        app: :ext_a,
        scm: Mix.SCM.Path,
        opts: [path: "extensions/ext_a", dest: "/app/extensions/ext_a"]
      },
      %Mix.Dep{
        app: :ext_b,
        scm: Mix.SCM.Git,
        opts: [git: "https://example.com/ext_b", dest: "/app/deps/ext_b"]
      },
      %Mix.Dep{app: :jason, scm: Hex.SCM, opts: [hex: :jason, dest: "/app/deps/jason"]}
    ]

    assert %{"ext_a" => "/app/extensions/ext_a"} == Extract.path_dep_owners(deps)
  end

  test "the app owns its own domain too, as its lib/ is compiled in the same run" do
    deps = [
      %Mix.Dep{
        app: :ext_a,
        scm: Mix.SCM.Path,
        opts: [path: "extensions/ext_a", dest: "/app/extensions/ext_a"]
      }
    ]

    assert %{"ext_a" => "/app/extensions/ext_a", "bonfire" => "/app"} ==
             Extract.owners(deps, {:bonfire, "/app"})
  end

  # a settings declaration's `l()` never expands, so the extractor never sees it: the task reads those texts from the declarations instead
  test "finds the l() texts of settings declarations, and nothing else" do
    env = __ENV__

    entries = [
      %{
        declaration:
          quote(
            do: [
              name: l("Probe name"),
              description: l("Probe description"),
              labels: %{3 => l("Probe label")},
              keywords: "not localised"
            ]
          ),
        env: env
      },
      %{keys: [:probe, :read_only], env: env}
    ]

    assert [{"Probe name", env}, {"Probe description", env}, {"Probe label", env}] ==
             Extract.declaration_strings(entries)
  end

  test "a declare_and_get inside a function gives its l() texts, at its own line" do
    module = Module.concat(__MODULE__, "Declaring#{System.unique_integer([:positive])}")

    Code.compile_string("""
    defmodule #{inspect(module)} do
      use Bonfire.Common.Settings

      def depth(context) do
        Settings.declare_and_get(
          [
            category: :discussions,
            name: l("Probe depth"),
            scopes: [:user],
            type: {:enum, [3, 4]},
            labels: %{3 => l("Probe three"), 4 => l("Probe four")}
          ],
          [:probe_extract, :depth],
          3,
          context
        )
      end
    end
    """)

    strings = Extract.declaration_strings(module.__bonfire_config_keys__())

    assert ["Probe depth", "Probe four", "Probe three"] ==
             strings |> Enum.map(&elem(&1, 0)) |> Enum.sort()

    assert Enum.all?(strings, fn {_, env} -> env.module == module and env.line == 5 end)
  end

  # object type names come from the loaded schemas, not from source, so the task emits them once every dep is compiled, each in the domain `object_type_display/1` looks it up in
  test "object type names go to their owner's domain" do
    by_owner = %{
      Bonfire.Common.Types => ["thing", "Delete this thing"],
      Bonfire.Common.Localise => ["widget"]
    }

    assert [
             {"Delete this thing", "bonfire_common", Bonfire.Common.Types},
             {"thing", "bonfire_common", Bonfire.Common.Types},
             {"widget", "bonfire_common", Bonfire.Common.Localise}
           ] == by_owner |> Extract.object_type_strings() |> Enum.sort()
  end

  test "the app's own domain is kept by the app even before its catalogue exists, beside the others it commits",
       %{
         tmp_dir: tmp_dir
       } do
    File.write!(Path.join(tmp_dir, "errors.po"), "")
    File.write!(Path.join(tmp_dir, "errors.pot"), "")

    assert ["bonfire", "errors"] == tmp_dir |> Extract.app_domains(:bonfire) |> Enum.sort()
  end

  # gettext calls a domain unchanged when its strings match the `.pot` in the backend's dir, which says nothing about whether the owner's own file exists
  test "an unchanged domain is still written where its owner's file is missing", %{
    tmp_dir: tmp_dir
  } do
    app_dir = Path.join(tmp_dir, "app/priv/localisation")
    ext_a = Path.join(tmp_dir, "ext_a")
    File.mkdir_p!(app_dir)
    File.write!(Path.join(app_dir, "bonfire.pot"), "app strings")
    File.write!(Path.join(app_dir, "ext_a.pot"), "ext_a strings")
    File.write!(Path.join(app_dir, "errors.pot"), "errors strings")
    File.write!(Path.join(app_dir, "errors.po"), "kept as it is")

    pot_files = [
      {Path.join(app_dir, "bonfire.pot"), :unchanged},
      {Path.join(app_dir, "ext_a.pot"), :unchanged},
      {Path.join(app_dir, "errors.pot"), :unchanged}
    ]

    owners = %{"bonfire" => tmp_dir, "ext_a" => ext_a, "errors" => tmp_dir}

    assert {["bonfire", "ext_a"], []} ==
             Extract.write_back(pot_files, owners,
               app_dir: app_dir,
               app_domains: ["bonfire", "errors"]
             )

    assert {:ok, "app strings"} == File.read(Path.join(app_dir, "bonfire.po"))
    assert {:ok, "ext_a strings"} == File.read(Path.join(ext_a, "priv/localisation/ext_a.pot"))
    assert {:ok, "kept as it is"} == File.read(Path.join(app_dir, "errors.po"))
  end

  test "writes each changed domain whose owner was compiled: to the app when the app commits its catalogue, else to the owner",
       %{tmp_dir: tmp_dir} do
    ext_a = Path.join(tmp_dir, "ext_a")
    needle = Path.join(tmp_dir, "needle")
    app_dir = Path.join(tmp_dir, "app/priv/localisation")

    pot_files = [
      {Path.join(app_dir, "ext_a.pot"), {:changed, "ext_a strings"}},
      # a path dep, but the app commits its catalogue
      {Path.join(app_dir, "needle.pot"), {:changed, "needle strings"}},
      # the app's own lib/ isn't compiled here, so this holds only the strings deps give it with an explicit domain
      {Path.join(app_dir, "bonfire.pot"), {:changed, "only cross-domain strings"}},
      {Path.join(app_dir, "ext_unchanged.pot"), :unchanged},
      # a git dep's domain: its repo wasn't compiled, so gettext returns it emptied
      {Path.join(app_dir, "ext_b.pot"), {:changed, ""}}
    ]

    ext_unchanged_pot = Path.join(tmp_dir, "ext_unchanged/priv/localisation/ext_unchanged.pot")
    File.mkdir_p!(Path.dirname(ext_unchanged_pot))
    File.write!(ext_unchanged_pot, "kept as it is")

    owners = %{
      "ext_a" => ext_a,
      "needle" => needle,
      "ext_unchanged" => Path.join(tmp_dir, "ext_unchanged")
    }

    assert {["ext_a", "needle"], ["bonfire", "ext_b"]} ==
             Extract.write_back(pot_files, owners,
               app_dir: app_dir,
               app_domains: ["bonfire", "needle"]
             )

    assert {:ok, "ext_a strings"} == File.read(Path.join(ext_a, "priv/localisation/ext_a.pot"))
    assert {:ok, "needle strings"} == File.read(Path.join(app_dir, "needle.po"))
    refute File.exists?(Path.join(needle, "priv/localisation/needle.pot"))
    refute File.exists?(Path.join(app_dir, "bonfire.po"))
    assert {:ok, "kept as it is"} == File.read(ext_unchanged_pot)
    refute File.exists?(Path.join(app_dir, "ext_b.po"))
  end
end
