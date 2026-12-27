defmodule Bonfire.Common.Errors.SentrySignatureRefusedTest do
  @moduledoc """
  A remote that refuses our fetch because it could not verify our signature may point at a bug on our side (eg. our key or signing), so it goes to Sentry, as one issue per remote host, so that many hosts refusing at once stands out. Other refusals (a 403, or a 401 that names no signature problem) are expected and are not reported. Sentry is not loaded in tests, so this checks the event the report is built from.
  """
  use ExUnit.Case, async: true

  alias Bonfire.Common.Errors

  test "a signature failure gives a Sentry message grouped by host" do
    assert {message, opts} =
             Errors.fetch_refused_sentry_event(%{
               host: "refusing.local",
               signature_failed?: true,
               reason: "Remote response with HTTP 401: authentication NOT PASSED",
               url: "https://refusing.local/objects/1"
             })

    assert is_binary(message)
    assert "refusing.local" in opts[:fingerprint]
    assert opts[:interpolation_parameters] == ["refusing.local"]
    assert opts[:extra][:reason] =~ "authentication NOT PASSED"
    assert opts[:extra][:url] == "https://refusing.local/objects/1"
  end

  test "the report says which worker's job it was" do
    assert {_message, opts} =
             Errors.fetch_refused_sentry_event(%{
               host: "sender.local",
               signature_failed?: true,
               reason: "Remote response with HTTP 401: authentication NOT PASSED",
               url: "https://sender.local/activities/1",
               worker: "ActivityPub.Federator.Workers.ReceiverWorker"
             })

    assert opts[:tags] == %{oban_worker: "ActivityPub.Federator.Workers.ReceiverWorker"}
  end

  test "a job that names no activity is reported with an unknown host" do
    assert {_message, opts} =
             Errors.fetch_refused_sentry_event(%{
               host: nil,
               signature_failed?: true,
               reason: "Remote response with HTTP 401: authentication NOT PASSED",
               url: nil
             })

    assert opts[:interpolation_parameters] == ["unknown"]
  end

  test "another refusal gives nothing to report" do
    assert nil ==
             Errors.fetch_refused_sentry_event(%{
               host: "refusing.local",
               signature_failed?: false,
               reason: :forbidden,
               url: "https://refusing.local/objects/1"
             })
  end
end
