defmodule Bonfire.Common.SettingsDeclaredWriteTest do
  @moduledoc """
  Writes of declared keys (`declare_and_get/4`, `Settings.declare_key/2`): `put/3` and `set/2` cast the value to its declared `type:` and check the scope against its `scopes:`, before anything is stored. One refused value refuses the whole write, with a message naming the key. A list type replaces what is stored. Secrets are matched however the write spells the key.

  The registry knows declarations from app code, which this file cannot add, so the declarations are planted in the registry's cached data (and the original put back), as `Bonfire.Common.SecretSettingsTest` does for secrets.
  """
  use Bonfire.Common.DataCase, async: false

  alias Bonfire.Common.Config
  alias Bonfire.Common.ConfigSettingsRegistry
  alias Bonfire.Common.Settings

  @header [:bonfire_common, :declared_write_probe, :guest_header]
  @title [:bonfire_common, :declared_write_probe, :title]
  @links [:bonfire_common, :declared_write_probe, :links]
  @widget [:bonfire_common, :declared_write_probe, :include, :*]
  @mediated [:bonfire_common, :declared_write_probe, :report_reasons]
  @undeclared [:bonfire_common, :declared_write_probe, :not_declared]
  @untyped [:bonfire_common, :declared_write_probe, :own_editor]
  # as the app's own settings are written: no app first, so `Config.keys_tree/1` puts it in front
  @app_secret [:declared_write_probe_ui, :api_key]
  @secret_value "sk_live_the_value_that_must_not_be_stored"

  setup do
    original = ConfigSettingsRegistry.cached_data()

    declared = %{
      exact: %{
        @header => [
          name: "Header layout",
          scopes: [:instance],
          type: {:enum, ~w(minimal logo_left masthead)}
        ],
        @title => [name: "Guest title", type: :string],
        @untyped => [name: "Own editor", scopes: [:instance]],
        @links => [name: "Links", type: {:list, :link}, max: 2],
        @mediated => [
          name: "Report reasons",
          scopes: [:instance],
          type: :string,
          access: [edit: :mediate, read: :mediate]
        ]
      },
      wildcards: [{@widget, [type: :boolean, scopes: [:user, :instance]]}]
    }

    planted =
      original
      |> Map.put(:declared, declared)
      |> Map.update(:secrets, %{}, &Map.put(&1, Config.keys_tree(@app_secret), type: :secret))

    :persistent_term.put(ConfigSettingsRegistry, planted)

    on_exit(fn ->
      :persistent_term.put(ConfigSettingsRegistry, original)
      Config.delete([:declared_write_probe], :bonfire_common)
      Application.delete_env(Config.top_level_otp_app(), :declared_write_probe_ui)

      for {key, _} <- Application.get_all_env(:bonfire_settings_baseline),
          do: Application.delete_env(:bonfire_settings_baseline, key)
    end)

    {:ok, original: original, planted: planted}
  end

  defp put_instance(keys, value, opts \\ []),
    do: Settings.put(keys, value, [scope: :instance, skip_boundary_check: true] ++ opts)

  defp stored(keys) do
    [otp_app | keys] = Config.keys_tree(keys)
    get_in(Settings.load_instance_settings(), [otp_app | keys])
  end

  defp stored_json,
    do: Bonfire.Common.Repo.get(Bonfire.Data.Identity.Settings, Settings.instance_scope()).json

  test "an enum value is stored as declared, from a form's text or an atom" do
    assert {:ok, _} = put_instance(@header, "masthead")
    assert stored(@header) == "masthead"

    assert {:ok, _} = put_instance(@header, :logo_left)
    assert stored(@header) == "logo_left"
  end

  test "a string keeps the text a form sent, where undeclared values would be converted" do
    assert {:ok, _} = put_instance(@title, "007")
    assert stored(@title) == "007"
  end

  test "a declared string such as coordinates is not tried as a number, where an undeclared value is converted" do
    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:ok, _} = put_instance(@title, "50.432,-3.684")
      end)

    refute log =~ "Float.parse found extra data"
    assert stored(@title) == "50.432,-3.684"

    assert {:ok, _} = put_instance(@undeclared, "5")
    assert stored(@undeclared) == 5
  end

  # the federation mode's form sends "false" and "allowlist_only", and its readers compare `false` and `:allowlist_only`
  test "a key declared without a type gets its value converted, as an undeclared one does" do
    for {sent, read} <- [{"false", false}, {"true", true}, {"minimal", :minimal}] do
      assert {:ok, _} = put_instance(@untyped, sent)
      assert stored(@untyped) == read

      assert {:ok, _} =
               Settings.set(
                 %{"bonfire_common" => %{"declared_write_probe" => %{"own_editor" => sent}}},
                 scope: :instance,
                 skip_boundary_check: true
               )

      assert stored(@untyped) == read
    end
  end

  test "an invalid value refuses the whole write, naming the key, and stores nothing" do
    assert {:error, message} =
             Settings.set(
               %{
                 "bonfire_common" => %{
                   "declared_write_probe" => %{"guest_header" => "sideways", "title" => "Kept?"}
                 }
               },
               scope: :instance,
               skip_boundary_check: true
             )

    assert message =~ "Header layout"
    assert message =~ "minimal, logo_left, masthead"
    assert stored(@header) == nil
    assert stored(@title) == nil
  end

  test "a key written at a scope its declaration doesn't list is refused" do
    assert {:error, message} = Settings.put(@header, "masthead", scope: :user)
    assert message =~ "Header layout"
  end

  test "a declared key nested in keyword lists is checked too" do
    assert {:error, message} =
             Settings.set([bonfire_common: [declared_write_probe: [guest_header: "sideways"]]],
               scope: :instance,
               skip_boundary_check: true
             )

    assert message =~ "Header layout"
    assert stored(@header) == nil
  end

  test "a secret nested in keyword lists is encrypted" do
    assert {:ok, _} =
             Settings.set([declared_write_probe_ui: [api_key: @secret_value]],
               scope: :instance,
               skip_boundary_check: true
             )

    refute Jason.encode!(stored_json()) =~ @secret_value
  end

  test "a wildcard declaration covers keys built at runtime" do
    widget = List.replace_at(@widget, -1, :declared_write_probe_widget)
    assert {:ok, _} = put_instance(widget, "on")
    assert stored(widget) == true

    assert {:error, _} = put_instance(widget, "maybe")
  end

  test "a list replaces what is stored, without replace: true, and its items are checked", %{
    original: original,
    planted: planted
  } do
    # stored before the key was declared, in the config's own shape (a name → address object)
    :persistent_term.put(ConfigSettingsRegistry, original)
    assert {:ok, _} = put_instance(@links, "Old link": "https://old.example")
    :persistent_term.put(ConfigSettingsRegistry, planted)

    assert {:ok, _} = put_instance(@links, [%{name: "New", url: "https://new.example"}])
    assert [%{url: "https://new.example"}] = stored(@links) |> Enum.map(&atom_keys/1)

    assert {:error, _} = put_instance(@links, [%{name: "Bad", url: "javascript:alert(1)"}])

    assert {:error, _} =
             put_instance(@links, [
               %{name: "1", url: "/a"},
               %{name: "2", url: "/b"},
               %{name: "3", url: "/c"}
             ])
  end

  test "a secret is encrypted when the write leaves out its app" do
    assert {:ok, _} = put_instance(@app_secret, @secret_value)
    refute Jason.encode!(stored_json()) =~ @secret_value
  end

  describe "per-setting access at instance scope" do
    # a user in a custom instance role granted only `verb` (or none), with their account's admin flag loaded, as `Bonfire.Me.InstanceSettingsAdminCheckTest` makes one
    defp instance_user(verb) do
      account = Bonfire.Me.Fake.fake_account!()
      user = Bonfire.Me.Fake.fake_user!(account)
      user = if verb, do: Bonfire.Me.Fake.instance_role!(user, verb), else: user

      account =
        Bonfire.Common.Repo.get!(Bonfire.Data.Identity.Account, account.id)
        |> Bonfire.Common.Repo.preload(:instance_admin)

      Map.put(user, :account, account)
    end

    defp put_as(user, keys, value, opts \\ []),
      do: Settings.put(keys, value, [scope: :instance, current_user: user] ++ opts)

    test "a role holding a key's edit: verb saves it without :configure" do
      mediator = instance_user(:mediate)

      assert {:ok, _} = put_as(mediator, @mediated, "spam, harassment")
      assert stored(@mediated) == "spam, harassment"
    end

    test "the same role is refused on an undeclared key, which still needs :configure" do
      mediator = instance_user(:mediate)

      assert_raise Bonfire.Fail, fn -> put_as(mediator, @undeclared, "x") end
      assert stored(@undeclared) == nil

      # a declared key with no `access:` is `[edit: :configure]`
      assert {:error, message} = put_as(mediator, @header, "masthead")
      assert message =~ "Header layout"
      assert stored(@header) == nil
    end

    test "a write mixing the key with an undeclared one is refused whole" do
      mediator = instance_user(:mediate)

      assert_raise Bonfire.Fail, fn ->
        Settings.set(
          %{
            bonfire_common: %{
              declared_write_probe: %{report_reasons: "spam", not_declared: "x"}
            }
          },
          scope: :instance,
          current_user: mediator
        )
      end

      assert stored(@mediated) == nil
      assert stored(@undeclared) == nil
    end

    test "a removal is refused without the key's edit: verb" do
      assert {:ok, _} = put_instance(@mediated, "spam")
      blocker = instance_user(:block)

      assert {:error, message} =
               Settings.delete(@mediated, scope: :instance, current_user: blocker)

      assert message =~ "Report reasons"
      assert stored(@mediated) == "spam"
    end

    test "a caller's own access_checked: is ignored" do
      nobody = instance_user(nil)

      assert_raise Bonfire.Fail, fn -> put_as(nobody, @undeclared, "x", access_checked: true) end
      assert stored(@undeclared) == nil

      assert {:error, _} = put_as(nobody, @mediated, "spam", access_checked: true)
      assert stored(@mediated) == nil
    end
  end

  defp atom_keys(%{} = map),
    do: Map.new(map, fn {k, v} -> {Bonfire.Common.Types.maybe_to_atom(k), v} end)
end
