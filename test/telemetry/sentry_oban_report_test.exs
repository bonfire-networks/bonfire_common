defmodule Bonfire.Common.Errors.SentryObanReportTest do
  @moduledoc """
  A failing Oban job goes to Sentry only on its last attempt, when Oban gives up on it. Earlier attempts are retried, and many succeed, so they are noise.
  """
  use ExUnit.Case, async: true

  alias Bonfire.Common.Errors

  test "an attempt that will be retried is not reported" do
    refute Errors.sentry_report_oban_error?(SomeWorker, %Oban.Job{attempt: 1, max_attempts: 3})
    refute Errors.sentry_report_oban_error?(SomeWorker, %Oban.Job{attempt: 2, max_attempts: 3})
  end

  test "the last attempt is reported" do
    assert Errors.sentry_report_oban_error?(SomeWorker, %Oban.Job{attempt: 3, max_attempts: 3})
  end

  test "a job with a single attempt is reported" do
    assert Errors.sentry_report_oban_error?(SomeWorker, %Oban.Job{attempt: 1, max_attempts: 1})
  end
end
