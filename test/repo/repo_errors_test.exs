defmodule Bonfire.Common.Repo.ErrorsTest do
  @moduledoc """
  A query that Postgres rejects must not look like an empty result in tests.
  """
  use Bonfire.Common.DataCase, async: false
  @moduletag :backend
  @moduletag capture_log: true

  import Ecto.Query

  alias Bonfire.Common.Repo

  # selecting `p.id` while grouping by `p.table_id` makes Postgres raise `grouping_error`
  defp grouping_error_query do
    from(p in Needle.Pointer, group_by: p.table_id, select: {p.id, p.table_id})
  end

  test "the test query really raises a Postgrex grouping_error" do
    assert %Postgrex.Error{postgres: %{code: :grouping_error}} =
             catch_error(Repo.all(grouping_error_query()))
  end

  test "many/1 raises on a query Postgres rejects instead of returning []" do
    assert_raise RuntimeError, ~r/database error/, fn ->
      Repo.many(grouping_error_query())
    end
  end
end
