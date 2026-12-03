defmodule Bonfire.Common.Repo.PostgrexExceptionTest do
  @moduledoc """
  A Postgres `undefined_file` error (eg. a missing extension such as PostGIS) should be logged with a hint about the missing extension, and the caller's fallback returned.
  """
  use Bonfire.Common.DataCase, async: false

  import Ecto.Query
  import ExUnit.CaptureLog
  require Logger

  alias Bonfire.Common.Repo

  # CI runs at `notice` (`TEST_LOG_LEVEL`): set the level the capture needs here
  setup do
    level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: level) end)
  end

  # reading a file that does not exist makes Postgres raise `undefined_file` (SQLSTATE 58P01), the same code as a missing extension control file
  defp undefined_file_query do
    from(f in fragment("(select pg_read_file('/nonexistent/bonfire_test_file') as content)"),
      select: f.content
    )
  end

  test "the test query really raises a Postgrex undefined_file error" do
    assert %Postgrex.Error{postgres: %{code: :undefined_file}} =
             catch_error(Repo.one(undefined_file_query()))
  end

  test "an undefined_file error logs the missing extension hint and returns the fallback" do
    log =
      capture_log([level: :info], fn ->
        assert Repo.maybe_one(undefined_file_query(), :my_fallback) == :my_fallback
        Logger.info("postgrex_exception_test capture marker")
      end)

    # the positive first: the capture sees events
    assert log =~ "postgrex_exception_test capture marker"

    assert log =~ "probably a missing extension"
  end

  test "without a fallback an undefined_file error returns a missing_db_extension error" do
    capture_log([level: :info], fn ->
      assert Repo.maybe_one(undefined_file_query(), false) == {:error, :missing_db_extension}
    end)
  end
end
