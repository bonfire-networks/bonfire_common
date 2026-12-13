defmodule Bonfire.Common.SettingsOneScopeByIdTest do
  @moduledoc """
  Reading one scope only (`one_scope_only: true`) for a user known only by id: with `preload: true` their settings are fetched by that id (one more query). Without it the read can't reach them, so the caller is flagged with `err` (which raises in test; in dev and prod the instance's settings are used).
  """
  use Bonfire.Common.DataCase, async: false
  @moduletag :backend

  alias Bonfire.Common.Settings
  require Bonfire.Common.Settings

  @key [:bonfire_common, :one_scope_by_id_probe]

  setup do
    user = Bonfire.Me.Fake.fake_user!()
    assert {:ok, _} = Settings.put(@key, "the_users", current_user: user, scope: :user)
    {:ok, user: user}
  end

  test "a loaded user gets their own value", %{user: user} do
    user = Bonfire.Common.Repo.maybe_preload(user, :settings, force: true)

    assert "the_users" == Settings.get(@key, nil, current_user: user, one_scope_only: true)
  end

  test "a user known only by id, with `preload: true`, gets their own value, fetched by id", %{
    user: user
  } do
    assert "the_users" ==
             Settings.get(@key, nil,
               current_user_id: user.id,
               one_scope_only: true,
               preload: true
             )
  end

  test "an id passed as scope, with `preload: true`, gets that scope's own value", %{user: user} do
    assert "the_users" ==
             Settings.get(@key, nil, scope: user.id, one_scope_only: true, preload: true)
  end

  # as a settings form sends it (eg. `phx-value-scope="user"`), which names a scope rather than an id
  test "a scope named as text reads that scope", %{user: user} do
    user = Bonfire.Common.Repo.maybe_preload(user, :settings, force: true)

    assert {:ok, _} =
             Settings.put(@key, "the_instances", scope: :instance, skip_boundary_check: true)

    # the row goes with the test's transaction, but an instance setting is also written to the app's config, which outlives it
    on_exit(fn -> Application.delete_env(:bonfire_common, :one_scope_by_id_probe) end)

    assert "the_users" ==
             Settings.get(@key, nil,
               current_user: user,
               scope: "user",
               one_scope_only: true,
               preload: true
             )

    assert "the_instances" ==
             Settings.get(@key, nil,
               current_user: user,
               scope: "instance",
               one_scope_only: true,
               preload: true
             )
  end

  test "an id passed as scope, without `preload: true`, is reported as an error", %{user: user} do
    assert_raise RuntimeError, ~r/an ID was provided as scope/, fn ->
      Settings.get(@key, nil, scope: user.id, one_scope_only: true)
    end
  end

  test "a user known only by id, without `preload: true`, is reported as an error", %{user: user} do
    # `err` raises in test
    assert_raise RuntimeError, ~r/You should pass a current_user/, fn ->
      Settings.get(@key, nil, current_user_id: user.id, one_scope_only: true)
    end
  end

  # a blank at a member's scope stores no key, so the value falls back; at instance scope a blank is kept as `nil` on purpose (#1649)
  test "a member's later blank write removes the key they had stored" do
    user = Bonfire.Me.Fake.fake_user!()
    assert {:ok, _} = Settings.put(@key, "theirs", current_user: user, scope: :user)

    assert {:ok, _} = Settings.put(@key, "", current_user: user, scope: :user)
    assert nil == Settings.get(@key, nil, scope: user.id, one_scope_only: true, preload: true)
  end
end
