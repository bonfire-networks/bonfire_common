defmodule Bonfire.Common.SentryInheritedRequestTest do
  @moduledoc """
  An event sent from a spawned process (a `Task` of a LiveView or a request) carries the request of the process that spawned it, since Sentry's context (kept in the Logger metadata) isn't inherited. Sentry isn't loaded in tests, so the events here are plain maps with the fields `sentry_before_send/1` reads.
  """
  use ExUnit.Case, async: true

  alias Bonfire.Common.Errors

  @moduletag :backend

  @request %{
    url: "https://bonfire.local/feed/local",
    method: "GET",
    headers: %{"accept" => "text/html", "x-forwarded-for" => "203.0.113.7"},
    env: %{"REMOTE_ADDR" => "203.0.113.7"}
  }

  defp event(request \\ %{url: nil, headers: %{}, env: %{}}), do: %{request: request, user: nil}

  defp in_task(fun), do: Task.async(fun) |> Task.await()

  test "an event from a Task carries the request of the process that started it, without its IPs" do
    Logger.metadata(__sentry__: %{request: @request})

    sent = in_task(fn -> Errors.sentry_before_send(event()) end)

    assert sent.request.url == "https://bonfire.local/feed/local"
    assert sent.request.method == "GET"
    assert sent.request.headers == %{"accept" => "text/html"}
    refute inspect(sent) =~ "203.0.113.7"
  end

  test "an event with its own request URL keeps it" do
    Logger.metadata(__sentry__: %{request: @request})

    own = %{url: "https://bonfire.local/own", headers: %{}, env: %{}}
    sent = in_task(fn -> Errors.sentry_before_send(event(own)) end)

    assert sent.request.url == "https://bonfire.local/own"
  end

  test "an event from a Task with no request above it is left without one" do
    sent = in_task(fn -> Errors.sentry_before_send(event()) end)

    assert sent.request.url == nil
  end
end
