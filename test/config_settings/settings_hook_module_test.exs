defmodule Bonfire.Common.SettingsHookModuleTest do
  @moduledoc """
  Modules declaring `Bonfire.Common.SettingsHookModule` process the stored value at the settings paths they name, when a setting is read.

  The hook modules below are defined in this file, which no app lists among its modules, so the registry scan can't find them: each test plants them in the behaviour registry by hand (see `behaviour_cache_invalidation_test.exs`).
  """
  # the data case, for the tests that write settings
  use Bonfire.Common.DataCase, async: false

  alias Bonfire.Common.ExtensionBehaviour
  alias Bonfire.Common.Settings
  require Bonfire.Common.Settings

  # follows its path when it is written, and does not process what is read
  defmodule FakeSetOnly do
    @behaviour Bonfire.Common.SettingsHookModule

    @impl true
    def settings_hook_paths, do: [[:bonfire_common, :set_probe]]

    @impl true
    def settings_set(path, value) do
      send(self(), {:set, __MODULE__, path, value})
    end
  end

  defmodule FakeHookA do
    @behaviour Bonfire.Common.SettingsHookModule

    @impl true
    def settings_hook_paths, do: [[:bonfire_common, :hook_probe]]

    @impl true
    def settings_loaded(path, value) do
      send(self(), {:hook, __MODULE__, path})
      Map.update(value, :order, [:a], &(&1 ++ [:a]))
    end
  end

  defmodule FakeHookB do
    @behaviour Bonfire.Common.SettingsHookModule

    @impl true
    def settings_hook_paths, do: [[:bonfire_common, :hook_probe]]

    @impl true
    def settings_loaded(path, value) do
      send(self(), {:hook, __MODULE__, path})
      Map.update(value, :order, [:b], &(&1 ++ [:b]))
    end
  end

  setup do
    # put back the exact registry these tests replace (`register_hooks/1`), rather than rebuilding it: a rebuild left it without the payment gateways for the test modules that ran after these
    original = :persistent_term.get(ExtensionBehaviour, nil)

    on_exit(fn ->
      if original,
        do: :persistent_term.put(ExtensionBehaviour, original),
        else: ExtensionBehaviour.populate()
    end)

    :ok
  end

  # `modules` is the order the registry lists them in
  defp register_hooks(modules) do
    others =
      ExtensionBehaviour.behaviours()
      |> Enum.reject(&match?({Bonfire.Common.SettingsHookModule, _}, &1))

    :persistent_term.put(
      ExtensionBehaviour,
      [{Bonfire.Common.SettingsHookModule, %{bonfire_common: modules}} | others]
    )
  end

  defp user_with_stored(json) do
    %{id: "hook_test_user", settings: %Bonfire.Data.Identity.Settings{json: json}}
  end

  defp read(user, otp_app, keys),
    do: Settings.__get__(keys, nil, current_user: user, otp_app: otp_app)

  # the user's own value is reloaded from the database, without the instance's under it
  defp stored_at_instance(keys), do: Settings.get(keys, nil, :instance)

  defp stored_for_user(user, keys) do
    user = Bonfire.Common.Repo.maybe_preload(user, :settings, force: true)
    Settings.get(keys, nil, current_user: user, one_scope_only: true)
  end

  describe "settings load hooks" do
    test "a hook's return value is what a read of its path gives, and the stored value stays as written" do
      register_hooks([FakeHookA])
      user = user_with_stored(%{bonfire_common: %{hook_probe: %{n: 1}}})

      assert read(user, :bonfire_common, [:hook_probe, :order]) == [:a]
      assert_received {:hook, FakeHookA, [:bonfire_common, :hook_probe]}

      # a second read starts again from the stored value: the hook's output was not written back
      assert read(user, :bonfire_common, [:hook_probe, :order]) == [:a]
      assert user.settings.json == %{bonfire_common: %{hook_probe: %{n: 1}}}
    end

    test "a read for another otp_app runs no hook" do
      register_hooks([FakeHookA])

      user =
        user_with_stored(%{
          bonfire_common: %{hook_probe: %{n: 1}},
          bonfire_social: %{hook_unrelated: 1}
        })

      # the positive first: the hook does run for its own app
      assert read(user, :bonfire_common, [:hook_probe, :order]) == [:a]
      assert_received {:hook, FakeHookA, _}

      assert read(user, :bonfire_social, [:hook_unrelated]) == 1
      refute_received {:hook, _, _}
    end

    test "several hooks on one path all run, in module-name order whatever order the registry lists them in" do
      register_hooks([FakeHookB, FakeHookA])
      user = user_with_stored(%{bonfire_common: %{hook_probe: %{n: 1}}})

      assert read(user, :bonfire_common, [:hook_probe, :order]) == [:a, :b]
    end
  end

  describe "settings write hooks" do
    setup do
      on_exit(fn ->
        Application.delete_env(:bonfire_common, :set_probe)

        for {key, _} <- Application.get_all_env(:bonfire_settings_baseline),
            do: Application.delete_env(:bonfire_settings_baseline, key)
      end)
    end

    test "a module with only settings_set/2 is called after an instance write, and with nil after a delete" do
      register_hooks([FakeSetOnly])

      assert {:ok, _} =
               Settings.put([:bonfire_common, :set_probe, :on], true,
                 scope: :instance,
                 skip_boundary_check: true
               )

      assert_received {:set, FakeSetOnly, [:bonfire_common, :set_probe], %{on: true}}

      assert {:ok, _} =
               Settings.delete([:bonfire_common, :set_probe],
                 scope: :instance,
                 skip_boundary_check: true
               )

      assert_received {:set, FakeSetOnly, [:bonfire_common, :set_probe], nil}
    end

    test "it is not called for a write at user scope" do
      register_hooks([FakeSetOnly])
      user = Bonfire.Me.Fake.fake_user!()

      # the positive first: the same write at instance scope calls it
      assert {:ok, _} =
               Settings.put([:bonfire_common, :set_probe, :on], true,
                 scope: :instance,
                 skip_boundary_check: true
               )

      assert_received {:set, FakeSetOnly, _, _}

      assert {:ok, _} =
               Settings.put([:bonfire_common, :set_probe, :on], false,
                 current_user: user,
                 scope: :user
               )

      refute_received {:set, _, _, _}
    end

    test "an ordinary write calls it once" do
      register_hooks([FakeSetOnly])

      assert {:ok, _} =
               Settings.put([:bonfire_common, :set_probe, :on], true,
                 scope: :instance,
                 skip_boundary_check: true
               )

      assert_received {:set, FakeSetOnly, [:bonfire_common, :set_probe], %{on: true}}
      refute_received {:set, _, _, _}
    end

    test "a write that also carries a key of a hard-coded clause (here the language, Cldr) calls it once" do
      register_hooks([FakeSetOnly])

      assert {:ok, _} =
               Settings.set(
                 %{
                   Bonfire.Common.Localise.Cldr => %{default_locale: "en"},
                   bonfire_common: %{set_probe: %{on: true}}
                 },
                 scope: :instance,
                 skip_boundary_check: true
               )

      assert_received {:set, FakeSetOnly, [:bonfire_common, :set_probe], %{on: true}}
      refute_received {:set, _, _, _}
    end

    test "a write whose attrs say instance and opts say user is stored at instance scope, so it is called" do
      register_hooks([FakeSetOnly])
      user = Bonfire.Me.Fake.fake_user!()

      assert {:ok, _} =
               Settings.set(
                 %{bonfire_common: %{set_probe: %{on: true}}, scope: :instance},
                 scope: :user,
                 current_user: user,
                 skip_boundary_check: true
               )

      assert_received {:set, FakeSetOnly, [:bonfire_common, :set_probe], %{on: true}}

      # the hook's scope must be the scope the value was stored at
      assert stored_at_instance([:bonfire_common, :set_probe, :on]) == true
      assert stored_for_user(user, [:bonfire_common, :set_probe, :on]) == nil
    end

    test "a write whose attrs say user and opts say instance is stored for the user, so it is not called" do
      register_hooks([FakeSetOnly])
      user = Bonfire.Me.Fake.fake_user!()

      assert {:ok, _} =
               Settings.set(
                 %{bonfire_common: %{set_probe: %{on: false}}, scope: :user},
                 scope: :instance,
                 current_user: user,
                 skip_boundary_check: true
               )

      # positive first, so refuting the hook below says something
      assert stored_for_user(user, [:bonfire_common, :set_probe, :on]) == false
      assert stored_at_instance([:bonfire_common, :set_probe, :on]) == nil

      refute_received {:set, _, _, _}
    end

    test "reads of its path are unchanged: there is no settings_loaded/2 to run" do
      register_hooks([FakeSetOnly])
      user = user_with_stored(%{bonfire_common: %{set_probe: %{n: 1}}})

      assert read(user, :bonfire_common, [:set_probe, :n]) == 1
      refute_received {:set, _, _, _}
      assert Bonfire.Common.SettingsHookModule.hooks()[:bonfire_common] in [nil, []]

      assert [{[:bonfire_common, :set_probe], FakeSetOnly}] ==
               Bonfire.Common.SettingsHookModule.hooks(:settings_set)[:bonfire_common]
    end

    test "a module with only settings_loaded/2 has no write hook, and still processes reads" do
      register_hooks([FakeHookA])

      assert Bonfire.Common.SettingsHookModule.hooks(:settings_set)[:bonfire_common] in [nil, []]

      assert [{[:bonfire_common, :hook_probe], FakeHookA}] ==
               Bonfire.Common.SettingsHookModule.hooks()[:bonfire_common]

      user = user_with_stored(%{bonfire_common: %{hook_probe: %{n: 1}}})
      assert read(user, :bonfire_common, [:hook_probe, :order]) == [:a]
    end
  end

  # Enablement is toggled at runtime (instance level), so a hook must follow it: skipped while its extension is disabled, back as soon as it is enabled, with nothing to reset in between. These use the real keyword hook of `bonfire_boundaries`.
  describe "settings load hooks and a toggled extension" do
    test "a hook table first built while its extension is disabled has the hook once it is enabled" do
      Bonfire.Common.Testing.with_extension_disabled(:bonfire_boundaries, fn ->
        Bonfire.Common.SettingsHookModule.hooks()
      end)

      assert {[:activity_pub, :mrf_keyword], Bonfire.Boundaries.BlockKeywords} in (Bonfire.Common.SettingsHookModule.hooks()[
                                                                                     :activity_pub
                                                                                   ] || [])
    end

    test "a hook does not run while its extension is disabled, and runs again once enabled" do
      user = user_with_stored(%{activity_pub: %{mrf_keyword: %{reject: ["spam"]}}})
      read = fn -> read(user, :activity_pub, [:mrf_keyword, :reject_compiled]) end

      # the positive first: the hook builds the compiled pattern while enabled
      assert %{regex: %Regex{}} = read.()

      assert Bonfire.Common.Testing.with_extension_disabled(:bonfire_boundaries, read) == nil

      assert %{regex: %Regex{}} = read.()
    end
  end
end
