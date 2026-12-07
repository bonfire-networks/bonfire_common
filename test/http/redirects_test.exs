defmodule Bonfire.Common.HTTP.RedirectsTest do
  @moduledoc """
  No request follows a redirect, unless it opts in with `follow_redirects: n`. Then every hop goes through the same checks as a direct request (the private address check among them), and more than `n` hops is an error. The HTTP adapter is mocked and reports every request it gets.
  """
  use ExUnit.Case, async: false
  @moduletag :backend

  alias Bonfire.Common.HTTP

  setup do
    test_pid = self()

    Tesla.Mock.mock(fn env ->
      send(test_pid, {:hit, env.url})

      # the answer keeps the request's URL, as a real adapter's does, which a relative location is resolved against
      case URI.parse(env.url).path do
        "/start" -> %{env | status: 302, headers: [{"location", "http://example.com/final"}]}
        "/relative" -> %{env | status: 301, headers: [{"location", "/final"}]}
        "/to-private" -> %{env | status: 302, headers: [{"location", "http://127.0.0.1/secret"}]}
        "/loop" -> %{env | status: 302, headers: [{"location", "http://example.com/loop"}]}
        _ -> %{env | status: 200, body: "final"}
      end
    end)

    :ok
  end

  test "a redirect is not followed without the option" do
    assert {:ok, %{status: 302}} = HTTP.get("http://example.com/start")
    refute_received {:hit, "http://example.com/final"}
  end

  test "a redirect to a public URL is followed with the option" do
    assert {:ok, %{status: 200, body: "final"}} =
             HTTP.get("http://example.com/start", [], follow_redirects: 3)

    assert_received {:hit, "http://example.com/final"}
  end

  test "a relative location is followed with the option" do
    assert {:ok, %{status: 200, body: "final"}} =
             HTTP.get("http://example.com/relative", [], follow_redirects: 3)

    assert_received {:hit, "http://example.com/final"}
  end

  test "a redirect to a private address is refused with the option, and never requested" do
    refute match?(
             {:ok, _},
             HTTP.get("http://example.com/to-private", [], follow_redirects: 3)
           )

    assert_received {:hit, "http://example.com/to-private"}
    refute_received {:hit, "http://127.0.0.1/secret"}
  end

  test "more hops than allowed is an error" do
    refute match?({:ok, _}, HTTP.get("http://example.com/loop", [], follow_redirects: 2))
  end
end
