defmodule Bonfire.Common.HTTP.GetBodyTest do
  @moduledoc """
  `get_body` gives the body of a 200 answer as `{:ok, body}`, and any other answer or failure as an error tuple. `get_cached_body` caches that, and gives the body or `nil`. The HTTP adapter is mocked.
  """
  use ExUnit.Case, async: false
  @moduletag :backend

  alias Bonfire.Common.HTTP

  setup do
    Tesla.Mock.mock(fn env ->
      case URI.parse(env.url).path do
        "/missing" -> %{env | status: 404, body: "not here"}
        "/redirect" -> %{env | status: 302, headers: [{"location", "http://example.com/ok"}]}
        "/boom" -> {:error, :econnrefused}
        _ -> %{env | status: 200, body: "the body"}
      end
    end)

    :ok
  end

  test "a 200 answer is {:ok, body}" do
    assert {:ok, "the body"} = HTTP.get_body("http://example.com/ok")
  end

  test "any other status is an error with that status, whatever the body" do
    assert {:error, {:unexpected_status, 404}} = HTTP.get_body("http://example.com/missing")
  end

  test "a redirect is an unexpected status without the option, and followed with it" do
    assert {:error, {:unexpected_status, 302}} = HTTP.get_body("http://example.com/redirect")

    assert {:ok, "the body"} =
             HTTP.get_body("http://example.com/redirect", [], follow_redirects: 2)
  end

  test "a request error passes through" do
    assert {:error, _} = HTTP.get_body("http://example.com/boom")
  end

  test "an unexpected shape from get is a short :unexpected_response error, not the shape itself" do
    # no real request path returns a non-tuple (the mock raises, which request/5 rescues), so patch get
    Repatch.patch(HTTP, :get, [mode: :local], fn _url, _headers, _options ->
      {:weird, String.duplicate("big", 1000)}
    end)

    assert {:error, :unexpected_response} = HTTP.get_body("http://example.com/ok")
  end

  test "get_cached_body gives the body on a 200, and nil on a 404" do
    assert "the body" = HTTP.get_cached_body("http://example.com/cached-ok")
    assert is_nil(HTTP.get_cached_body("http://example.com/missing"))
  end

  # each URL is used once (the query string only makes the cache key unique), so no test reads another's cached result
  test "get_cached_body passes request_options on to the request" do
    assert "the body" =
             HTTP.get_cached_body("http://example.com/redirect?body-with-option",
               request_options: [follow_redirects: 2]
             )

    assert is_nil(HTTP.get_cached_body("http://example.com/redirect?body-without-option"))
  end

  test "get_cached passes request_options on to the request" do
    assert {:ok, %{status: 200}} =
             HTTP.get_cached("http://example.com/redirect?env-with-option",
               request_options: [follow_redirects: 2]
             )

    assert {:ok, %{status: 302}} =
             HTTP.get_cached("http://example.com/redirect?env-without-option")
  end
end
