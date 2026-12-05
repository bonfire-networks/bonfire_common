defmodule Bonfire.Common.EnumsTryAccessTest do
  use ExUnit.Case, async: false

  # bucket this into the backend CI leg, like the other bare `ExUnit.Case` modules
  @moduletag :backend

  import ExUnit.CaptureLog

  alias Bonfire.Common.Enums

  # the rescue is `debug` level, and the test env logs from `info` up, so lower the level for the test
  setup do
    previous = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: previous) end)
  end

  describe "get_in_access_keys/3, when the access raises" do
    test "logs the rescued error by default, and returns the error atom" do
      log =
        capture_log([level: :debug], fn ->
          assert Enums.get_in_access_keys(:not_a_map, [:a], nil) == FunctionClauseError
        end)

      assert log =~ "FunctionClauseError"
    end

    test "stays quiet when the caller says a miss is expected, and returns the fallback" do
      log =
        capture_log([level: :debug], fn ->
          assert Enums.get_in_access_keys(:not_a_map, [:a], :empty) == :empty
        end)

      refute log =~ "FunctionClauseError"
    end
  end
end
