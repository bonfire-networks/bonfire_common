defmodule Bonfire.Common.Repo.PreloadPointerSchemasTest do
  @moduledoc """
  `maybe_follow_pointer_schemas/4` looks down a path for a pointer whose schema it should preload. An association part-way down that isn't loaded means there's nothing there to follow, not an error: a post being created as a relayed Lemmy `Page` raised here, which left the placeholder it was filling half-filled.
  """
  use Bonfire.Common.DataCase, async: true
  @moduletag :backend

  alias Bonfire.Common.Repo.Preload

  defp not_loaded(field),
    do: %Ecto.Association.NotLoaded{
      __field__: field,
      __owner__: __MODULE__,
      __cardinality__: :one
    }

  test "an association on the path that isn't loaded leaves the object as it is" do
    activity = %{id: "an activity", replied: not_loaded(:replied)}

    assert Preload.maybe_follow_pointer_schemas(activity, [:replied, :reply_to], [], []) ==
             activity

    assert Preload.maybe_follow_pointer_schemas([activity], [:replied, :reply_to], [], []) ==
             [activity]
  end
end
