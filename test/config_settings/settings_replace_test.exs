defmodule Bonfire.Common.SettingsReplaceTest do
  @moduledoc """
  `Bonfire.Common.Settings.put/3` with `replace: true`: the new value replaces what is stored at its key, whatever the stored shape.

  Without it the value is deep-merged, and a stored map wins over a new list (`Bonfire.Common.Enums.merge_as_map/3`): that is how a list of links saved over links kept as a name → address object (the config's own shape) was silently lost.

  Each test checks the stored row (`Settings.load_instance_settings/0`) as well as what the app reads: the app config is only ever added to, so it can't show a key the row lost.
  """
  use Bonfire.Common.DataCase, async: false

  alias Bonfire.Common.Settings
  require Bonfire.Common.Settings

  @links [:bonfire_common, :replace_probe, :links]
  @title [:bonfire_common, :replace_probe, :title]
  # as every real caller passes them: no app first, so `Config.keys_tree/1` puts `:bonfire` in front
  @app_links [:replace_probe_ui, :links]

  setup do
    on_exit(fn ->
      Application.delete_env(:bonfire_common, :replace_probe)
      Application.delete_env(:bonfire, :replace_probe_ui)
    end)

    :ok
  end

  defp put_instance(keys, value, opts \\ []),
    do: Settings.put(keys, value, [scope: :instance, skip_boundary_check: true] ++ opts)

  defp stored(keys) do
    [otp_app | keys] = Bonfire.Common.Config.keys_tree(keys)
    get_in(Settings.load_instance_settings(), [otp_app | keys])
  end

  # the one link's address, whatever shape it's in (a keyword list or a map), or the whole value when it isn't one link
  defp the_url([link]) when is_list(link) or is_map(link), do: link[:url] || link["url"]
  defp the_url(other), do: other

  test "a list saved with replace: true replaces links stored as a name → address object" do
    assert {:ok, _} = put_instance(@links, "Old link": "https://old.example")

    assert {:ok, _} =
             put_instance(@links, [%{name: "New link", url: "https://new.example"}],
               replace: true
             )

    assert the_url(Settings.get(@links, nil, scope: :instance)) == "https://new.example"
    assert the_url(stored(@links)) == "https://new.example"
  end

  test "replace: true leaves the other keys under the same parent alone, in the stored row too" do
    assert {:ok, _} = put_instance(@title, "Riverside")
    assert {:ok, _} = put_instance(@links, "Old link": "https://old.example")

    assert {:ok, _} =
             put_instance(@links, [%{name: "New link", url: "https://new.example"}],
               replace: true
             )

    assert Settings.get(@title, nil, scope: :instance) == "Riverside"
    assert stored(@title) == "Riverside"
  end

  test "replace: true with a sibling stored but nothing at its own key yet" do
    assert {:ok, _} = put_instance(@title, "Riverside")

    assert {:ok, _} =
             put_instance(@links, [%{name: "First", url: "https://first.example"}], replace: true)

    assert the_url(stored(@links)) == "https://first.example"
    assert stored(@title) == "Riverside"
  end

  test "replace: true with keys that don't name their app, as the app's own settings do" do
    assert {:ok, _} = put_instance(@app_links, "Old link": "https://old.example")

    assert {:ok, _} =
             put_instance(@app_links, [%{name: "New link", url: "https://new.example"}],
               replace: true
             )

    assert the_url(Settings.get(@app_links, nil, scope: :instance)) == "https://new.example"
    assert the_url(stored(@app_links)) == "https://new.example"
  end

  test "saving settings for a scope that is not stored returns an error instead of raising" do
    unstored_account = %{id: Needle.ULID.generate()}

    assert {:error, _} =
             Settings.put(@title, "x",
               scope: :account,
               current_account: unstored_account,
               skip_boundary_check: true
             )
  end
end
