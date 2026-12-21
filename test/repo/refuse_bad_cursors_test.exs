defmodule Bonfire.Common.Repo.RefuseBadCursorsTest do
  use Bonfire.Common.DataCase, async: true
  @moduletag :backend

  alias Bonfire.Common.Repo

  describe "refuse_bad_cursors/2" do
    @fields [{:id, :desc}]

    test "nil and valid cursors pass" do
      good = Paginator.Cursor.encode(%{id: "x"})
      assert :ok = Repo.refuse_bad_cursors([after: nil], [@fields])
      assert :ok = Repo.refuse_bad_cursors([after: good, before: good], [@fields])
      assert :ok = Repo.refuse_bad_cursors([], [@fields])
    end

    test "a cursor for other fields passes when another allowed set fits" do
      other = Paginator.Cursor.encode(%{start: 1})
      assert :ok = Repo.refuse_bad_cursors([after: other], [@fields, [{:start, :asc}]])
    end

    for {label, cursor} <- [
          garbage: "not-a-cursor!",
          foreign: Paginator.Cursor.encode(%{other: 1})
        ] do
      test "a #{label} cursor is a bad request" do
        assert_raise Bonfire.Fail, fn ->
          Repo.refuse_bad_cursors([before: unquote(cursor)], [@fields])
        end
      end
    end
  end
end
