defmodule Bonfire.Common.SettingsStaleCopyTest do
  use Bonfire.Common.DataCase, async: false
  @moduletag :backend

  alias Bonfire.Common.Settings
  require Bonfire.Common.Settings

  @first [:bonfire_common, :stale_copy_probe, :first]
  @second [:bonfire_common, :stale_copy_probe, :second]

  # eg. two tabs open, or two components of a page: each has the user as loaded before the other's save
  test "a setting saved or deleted from an older copy of the user keeps what was saved since" do
    user = Bonfire.Me.Fake.fake_user!()
    stored = fn -> Bonfire.Me.Users.get_current(user.id) end

    assert {:ok, _} = Settings.put(@first, "probe value 1", current_user: user)
    older = stored.()

    assert {:ok, _} = Settings.put(@first, "probe value 1b", current_user: older)
    assert {:ok, saved} = Settings.put(@second, "probe value 2", current_user: older)

    # the copy given back, which the page goes on with, has both too
    for user <- [stored.(), saved.__context__.current_user] do
      assert Settings.get(@first, nil, current_user: user) == "probe value 1b"
      assert Settings.get(@second, nil, current_user: user) == "probe value 2"
    end

    assert {:ok, _} = Settings.delete(@first, current_user: older)
    assert Settings.get(@first, nil, current_user: stored.()) == nil
    assert Settings.get(@second, nil, current_user: stored.()) == "probe value 2"
  end
end
