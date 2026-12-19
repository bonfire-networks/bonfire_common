defmodule Bonfire.Common.SentryDsnTest do
  # Sentry parses the configured DSN into a `%Sentry.DSN{}`, so `Sentry.Config.dsn()` gives a struct, not the string from `SENTRY_DSN`. Every Sentry hook is switched on by `maybe_sentry_dsn/0`, so reading only a string turned them all off wherever Sentry was set up. The `sentry` dep isn't compiled in test, so this checks the reading with a map of the same shape
  use ExUnit.Case, async: true

  alias Bonfire.Common.Errors

  @dsn "https://public@sentry.example.com/1"

  test "a parsed DSN gives its original string" do
    assert Errors.dsn_string(%{original_dsn: @dsn, endpoint_uri: "https://sentry.example.com"}) ==
             @dsn
  end

  test "a DSN string is kept as it is" do
    assert Errors.dsn_string(@dsn) == @dsn
  end

  test "control: no DSN gives nil" do
    assert Errors.dsn_string(nil) == nil
    assert Errors.dsn_string(false) == nil
  end
end
