defmodule Bonfire.Common.ETest do
  use Bonfire.Common.DataCase, async: true
  use Bonfire.Common.E
  import ExUnit.CaptureLog

  doctest Bonfire.Common, import: true
  doctest Bonfire.Common.E, import: false

  # a missing object is a normal case (eg. a page with no JSON-LD), as `e/3` treats it: the fallback, not a warning
  describe "ed on a nil object" do
    test "returns the fallback without warning" do
      log =
        capture_log([level: :warning], fn ->
          assert "fb" == ed(nil, "name", "fb")
          assert "fb" == ed(nil, "a", "b", "fb")
          assert "fb" == ed(nil, "a", "b", "c", "fb")
          assert "fb" == ed(nil, "a", "b", "c", "d", "fb")
          assert "fb" == ed(nil, "a", "b", "c", "d", "e", "fb")
          assert "fb" == ed(nil, "a", "b", "c", "d", "e", "f", "fb")
        end)

      refute log =~ "did not know"
    end

    test "still warns about an object that is neither a map, a list nor nil" do
      log =
        capture_log([level: :warning], fn ->
          assert "fb" == ed(:an_atom, "name", "fb")
        end)

      assert log =~ "did not know"
    end
  end
end
