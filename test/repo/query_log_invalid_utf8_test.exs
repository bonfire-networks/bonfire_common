defmodule Bonfire.Common.Repo.QueryLogInvalidUtf8Test do
  @moduledoc """
  A query param that can't be JSON-encoded (eg. Latin-1 text in a jsonb map) must still be logged, and must not get the query log's telemetry handler detached.
  """
  # async: false — telemetry handlers are global
  use Bonfire.Common.DataCase, async: false
  @moduletag :backend

  import ExUnit.CaptureLog

  alias Bonfire.Common.Repo

  # "perchè" in Latin-1, which is not valid UTF-8
  @latin1 <<"perch", 0xE8>>

  defp query_log_attached? do
    Repo
    |> EctoSparkles.Log.query_event()
    |> :telemetry.list_handlers()
    |> Enum.any?(&(&1.id == "ectosparkles-log"))
  end

  test "the query log handler logs the failed query and stays attached" do
    assert query_log_attached?()

    log =
      capture_log(fn ->
        assert_raise Jason.EncodeError, fn ->
          Repo.query("SELECT $1::jsonb", [%{"description" => @latin1}])
        end
      end)

    assert query_log_attached?()
    assert log =~ "SELECT $1::jsonb"
    # the offending bytes are shown, not dropped
    assert log =~ inspect(@latin1)
  end
end
