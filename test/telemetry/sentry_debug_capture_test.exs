defmodule Bonfire.Common.Errors.SentryDebugCaptureTest do
  @moduledoc """
  A logged error goes to Sentry with what the log says: its message as the title, the error value and the stacktrace attached, so the issue shows where it comes from. An exception goes as an exception, with or without a stacktrace. Sentry is not loaded in tests, so this checks the call the report is built from.
  """
  use ExUnit.Case, async: true
  @moduletag :backend

  alias Bonfire.Common.Errors

  @stacktrace [{Bonfire.Common.Errors, :some_function, 2, [file: ~c"lib/errors.ex", line: 1]}]

  test "an error of nil is titled with the log message, and the error is attached" do
    assert {:capture_message, [message, opts]} =
             Errors.sentry_capture("Not found or permitted", nil, nil)

    assert message == "Not found or permitted"
    assert opts[:extra][:error] == "nil"
  end

  test "the stacktrace of a logged error that is not an exception reaches Sentry" do
    assert {:capture_message, [_message, opts]} =
             Errors.sentry_capture("Could not load", {:error, :timeout}, @stacktrace)

    assert opts[:stacktrace] == @stacktrace
    assert opts[:extra][:error] == "{:error, :timeout}"
  end

  test "with no log message, the error is the title" do
    assert {:capture_message, [message, _opts]} = Errors.sentry_capture(nil, :timeout, nil)
    assert message == ":timeout"
  end

  test "an exception without a stacktrace is sent as an exception, with the log message" do
    exception = %RuntimeError{message: "boom"}

    assert {:capture_exception, [^exception, opts]} =
             Errors.sentry_capture("Job failed", exception, nil)

    assert opts[:extra][:message] == "Job failed"
    refute Keyword.has_key?(opts, :stacktrace)
  end

  test "an exception with its stacktrace is sent as an exception, with the stacktrace" do
    exception = %RuntimeError{message: "boom"}

    assert {:capture_exception, [^exception, opts]} =
             Errors.sentry_capture("Job failed", {:error, exception}, @stacktrace)

    assert opts[:stacktrace] == @stacktrace
  end

  test "the URI of a LiveView error is the event's request URL" do
    assert {:capture_exception, [_exception, opts]} =
             Errors.sentry_capture(
               %{
                 telemetry_event: [:phoenix, :live_view, :handle_params, :exception],
                 uri: "https://example.local/circle/members"
               },
               %RuntimeError{message: "boom"},
               @stacktrace
             )

    assert opts[:request][:url] == "https://example.local/circle/members"
  end

  test "an error logged without a URI sets no request" do
    assert {:capture_message, [_message, opts]} = Errors.sentry_capture("Oops", :error, nil)
    refute Keyword.has_key?(opts, :request)
  end

  describe "a Bonfire.Fail" do
    test "with a 4xx status as the log message is not sent" do
      assert nil == Errors.sentry_capture(Bonfire.Fail.fail(:not_found), nil, nil)
      assert nil == Errors.sentry_capture(Bonfire.Fail.fail(:bad_request), nil, @stacktrace)
    end

    test "with a 4xx status as the error, bare or in an error tuple, is not sent" do
      fail = Bonfire.Fail.fail(:not_found)
      assert nil == Errors.sentry_capture("Not found or permitted", fail, @stacktrace)
      assert nil == Errors.sentry_capture("Not found or permitted", {:error, fail}, nil)
    end

    test "with a 5xx status is still sent" do
      fail = %Bonfire.Fail{code: :server_error, message: "Boom", status: 500}
      assert {:capture_exception, [^fail, _opts]} = Errors.sentry_capture("Boom", fail, nil)

      assert {:capture_exception, [^fail, _opts]} =
               Errors.sentry_capture("Boom", {:error, fail}, nil)
    end

    test "a plain exception is still sent" do
      exception = %RuntimeError{message: "bug"}

      assert {:capture_exception, [^exception, _opts]} =
               Errors.sentry_capture("Oops", exception, nil)
    end
  end

  describe "a failed Oban job" do
    @error %Oban.PerformError{
      message: "ActivityPub.Federator.Workers.ReceiverWorker failed with {:error, :remote_error}",
      reason: {:error, :remote_error}
    }

    # what `Bonfire.Common.Telemetry` logs for `[:oban, :job, :exception]`
    defp job_log(queue),
      do: %{id: 1, queue: queue, worker: "Some.Worker", args: %{}, meta: %{}, duration: 10}

    test "of a queue the Federation Status page lists is not sent, as the page shows it" do
      assert nil == Errors.sentry_capture(job_log("federator_incoming"), @error, [])
    end

    test "of another queue is sent" do
      assert {:capture_exception, [@error, opts]} =
               Errors.sentry_capture(job_log("import"), @error, [])

      assert opts[:extra][:queue] == "import"
      assert opts[:extra][:worker] == "Some.Worker"
    end
  end
end
