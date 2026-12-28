defmodule Bonfire.Common.SentryDatabaseUnavailableTest do
  @moduledoc """
  A database restart cuts off many queries at once, each with its own stacktrace, which Sentry would show as as many issues. Sentry isn't loaded in tests, so the events here are plain maps with the fields `sentry_before_send/1` reads.
  """
  use ExUnit.Case, async: true

  alias Bonfire.Common.Errors

  @moduletag :backend

  @default_fingerprint ["{{ default }}"]

  defp fingerprint(exception, timestamp \\ "2026-12-28T20:19:26.123456") do
    %{
      original_exception: exception,
      timestamp: timestamp,
      fingerprint: @default_fingerprint,
      request: %{url: nil, headers: %{}, env: %{}},
      user: nil
    }
    |> Errors.sentry_before_send()
    |> Map.fetch!(:fingerprint)
  end

  defp postgres_error(code), do: %Postgrex.Error{postgres: %{code: code, message: "test"}}

  defp connection_error(message), do: DBConnection.ConnectionError.exception(message)

  test "errors of a stopped or unreachable database are one issue" do
    fingerprints =
      Enum.map(
        [
          postgres_error(:admin_shutdown),
          postgres_error(:crash_shutdown),
          postgres_error(:cannot_connect_now),
          connection_error("tcp connect (db.local:5432): connection refused - :econnrefused"),
          connection_error("tcp connect (db.local:5432): non-existing domain - :nxdomain"),
          connection_error("tcp connect (db.local:5432): timeout")
        ],
        &fingerprint/1
      )

    assert [shared] = Enum.uniq(fingerprints)
    refute shared == @default_fingerprint
  end

  test "a restart in another hour is a new issue, one later in the same hour is not" do
    error = postgres_error(:admin_shutdown)
    first = fingerprint(error, "2026-12-28T20:19:26.123456")

    assert fingerprint(error, "2026-12-28T20:59:59.000000") == first
    refute fingerprint(error, "2026-12-28T21:00:00.000000") == first
    refute fingerprint(error, "2026-12-29T20:19:26.123456") == first
  end

  test "other database errors keep Sentry's own grouping" do
    for exception <- [
          postgres_error(:query_canceled),
          connection_error("tcp recv (idle): closed"),
          DBConnection.ConnectionError.exception(
            "connection not available and request was dropped from queue after 10171ms",
            :queue_timeout
          ),
          %RuntimeError{message: "tcp connect"}
        ] do
      assert fingerprint(exception) == @default_fingerprint
    end
  end
end
