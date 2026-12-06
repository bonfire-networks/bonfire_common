defmodule Bonfire.Common.Repo.PreloadInOptsTest do
  @moduledoc "`maybe_preload_in_opts/3` loads associations on the object under a key of the options, and leaves options without one as they are."
  use Bonfire.Common.DataCase, async: true
  @moduletag :backend

  alias Bonfire.Common.Repo

  test "a struct under the key gets its association loaded, and the other options stay" do
    {:ok, user} = Bonfire.Me.Users.by_id(Bonfire.Me.Fake.fake_user!().id)

    refute Ecto.assoc_loaded?(user.settings), "control: settings are not loaded"

    opts =
      Repo.maybe_preload_in_opts(
        [current_user: user, boundary: "public"],
        :current_user,
        :settings
      )

    assert Ecto.assoc_loaded?(opts[:current_user].settings)
    assert opts[:current_user].id == user.id
    assert opts[:boundary] == "public"
  end

  test "options with no struct under the key are returned unchanged" do
    for opts <- [
          [],
          [current_user: nil],
          [current_user: "01ARZ3NDEKTSV4RRFFQ69G5FAV"],
          [other: 1]
        ] do
      assert Repo.maybe_preload_in_opts(opts, :current_user, :settings) == opts
    end
  end
end
