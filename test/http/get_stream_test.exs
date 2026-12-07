defmodule Bonfire.Common.HTTP.GetStreamTest do
  @moduledoc """
  `Bonfire.Common.HTTP.get_stream/3` hands back the status, the headers and a lazy body as soon as the headers are in, through the same chain as every other request: the private address check on every hop, redirects when asked for, the body size limit. A refusal made at the headers, or an early halt, closes the connection. The servers here are real local ones (`TestServer`), and what they report (a write that fails because the client closed, and how much they had sent) is what shows a connection was closed and how far the download got.
  """
  use ExUnit.Case, async: false
  @moduletag :backend

  alias Bonfire.Common.HTTP
  alias Bonfire.Common.HTTP.TestServer

  @chunk String.duplicate("a", 64 * 1024)
  @max_to_send 256 * 1024 * 1024
  # socket buffers on both sides hold a few MB; far under what the server was ready to send
  @max_sent_before_close 24 * 1024 * 1024

  setup do
    # the test env mocks the HTTP adapter, so the requests here would never reach the real listeners
    previous_adapter = Application.get_env(:tesla, :adapter)
    Application.put_env(:tesla, :adapter, {Tesla.Adapter.Finch, name: Bonfire.Finch})

    on_exit(fn ->
      if previous_adapter,
        do: Application.put_env(:tesla, :adapter, previous_adapter),
        else: Application.delete_env(:tesla, :adapter)
    end)

    :ok
  end

  # a server that answers with `status` and then chunks of 64 KB until the client closes the connection (or 256 MB are sent), and reports `{tag, :closed, sent}` when a write fails
  defp endless_server(tag, status \\ 200, headers \\ []) do
    test_pid = self()

    port =
      TestServer.start(fn conn ->
        send(test_pid, {tag, :hit, conn.request_path})
        conn = Enum.reduce(headers, conn, fn {k, v}, c -> Plug.Conn.put_resp_header(c, k, v) end)
        send_endless(Plug.Conn.send_chunked(conn, status), 0, test_pid, tag)
      end)

    {"http://127.0.0.1:#{port}/", "127.0.0.1:#{port}"}
  end

  defp send_endless(conn, sent, test_pid, tag) when sent >= @max_to_send do
    send(test_pid, {tag, :finished, sent})
    conn
  end

  defp send_endless(conn, sent, test_pid, tag) do
    case Plug.Conn.chunk(conn, @chunk) do
      {:ok, conn} ->
        send_endless(conn, sent + byte_size(@chunk), test_pid, tag)

      {:error, _closed} ->
        send(test_pid, {tag, :closed, sent})
        conn
    end
  end

  defp assert_closed_early(tag) do
    assert_receive {^tag, :closed, sent}, 10_000

    assert sent < @max_sent_before_close,
           "the server could send #{div(sent, 1024 * 1024)} MB before the client closed the connection"
  end

  # a server that answers every request with the given status, headers and body
  defp static_server(tag, status, headers, body) do
    test_pid = self()

    port =
      TestServer.start(fn conn ->
        send(test_pid, {tag, :hit, conn.request_path})
        conn = Enum.reduce(headers, conn, fn {k, v}, c -> Plug.Conn.put_resp_header(c, k, v) end)
        Plug.Conn.resp(conn, status, body)
      end)

    {"http://127.0.0.1:#{port}/", "127.0.0.1:#{port}"}
  end

  test "a 200 answer is the status, the headers and a body that is the served bytes (control)" do
    {url, host_port} =
      static_server(:s, 200, [{"x-test", "yes"}], "hello world")

    Process.put(:ssrf_allow_hosts, [host_port])

    assert {:ok, %{status: 200, headers: headers, body: body}} = HTTP.get_stream(url)
    assert {"x-test", "yes"} in headers
    refute is_binary(body)
    assert body |> Enum.to_list() |> IO.iodata_to_binary() == "hello world"
  end

  test "a status other than 200 is returned as it is, with an empty body and its connection closed" do
    {url, host_port} = endless_server(:s, 404)
    Process.put(:ssrf_allow_hosts, [host_port])

    assert {:ok, %{status: 404, body: body}} = HTTP.get_stream(url)
    assert Enum.to_list(body) == []
    assert_closed_early(:s)
  end

  test "a content-length over the limit is refused at the headers" do
    {url, host_port} = static_server(:s, 200, [], String.duplicate("b", 50_000))
    Process.put(:ssrf_allow_hosts, [host_port])

    assert {:error, :body_too_large} = HTTP.get_stream(url, [], max_body_bytes: 1_000)
  end

  test "a body over the limit with no content-length raises while it is read, and closes the connection" do
    {url, host_port} = endless_server(:s)
    Process.put(:ssrf_allow_hosts, [host_port])

    assert {:ok, %{body: body}} = HTTP.get_stream(url, [], max_body_bytes: 200_000)

    assert %Bonfire.Common.HTTP.Error{reason: :body_too_large} =
             catch_error(Enum.to_list(body))

    assert_closed_early(:s)
  end

  describe "check_headers" do
    test "a function that returns :ok gives the stream, and the body arrives (control)" do
      {url, host_port} = static_server(:s, 200, [], "fine")
      Process.put(:ssrf_allow_hosts, [host_port])

      assert {:ok, %{body: body}} = HTTP.get_stream(url, [], check_headers: fn _, _ -> :ok end)
      assert body |> Enum.to_list() |> IO.iodata_to_binary() == "fine"
    end

    test "a refusal returns the error, with no stream, and closes the connection after the headers" do
      {url, host_port} = endless_server(:s)
      Process.put(:ssrf_allow_hosts, [host_port])

      assert {:error, :nope} =
               HTTP.get_stream(url, [], check_headers: fn 200, _headers -> {:error, :nope} end)

      assert_closed_early(:s)
    end

    test "it gets the status and headers of the final response only, once, and every connection is closed" do
      test_pid = self()
      {final_url, final_host} = endless_server(:final, 200, [{"x-final", "yes"}])
      {redirect_url, redirect_host} = endless_server(:redirect, 302, [{"location", final_url}])
      Process.put(:ssrf_allow_hosts, [final_host, redirect_host])

      check = fn status, headers ->
        send(test_pid, {:checked, status, List.keymember?(headers, "x-final", 0)})
        {:error, :nope}
      end

      assert {:error, :nope} =
               HTTP.get_stream(redirect_url, [], follow_redirects: 3, check_headers: check)

      assert_receive {:checked, 200, true}, 5_000
      refute_receive {:checked, _, _}, 200
      assert_closed_early(:redirect)
      assert_closed_early(:final)
    end

    test "a function that raises gives an error tuple and the connection is closed" do
      {url, host_port} = endless_server(:s)
      Process.put(:ssrf_allow_hosts, [host_port])

      assert {:error, _} = HTTP.get_stream(url, [], check_headers: fn _, _ -> raise "boom" end)
      assert_closed_early(:s)
    end
  end

  test "the connection is closed when the caller dies mid-stream" do
    {url, host_port} = endless_server(:s)
    test_pid = self()

    caller =
      spawn(fn ->
        Process.put(:ssrf_allow_hosts, [host_port])
        {:ok, %{body: body}} = HTTP.get_stream(url)

        Enum.each(body, fn _chunk ->
          send(test_pid, :reading)
          Process.sleep(:infinity)
        end)
      end)

    assert_receive :reading, 5_000
    Process.exit(caller, :kill)
    assert_closed_early(:s)
  end

  defmodule StubS3Client do
    @moduledoc "An ExAws HTTP client that answers a multipart upload and reports each part to the test."
    @behaviour ExAws.Request.HttpClient

    @impl true
    def request(method, url, body, _headers, _opts) do
      test_pid = Application.fetch_env!(:bonfire_common, :stub_s3_test_pid)
      query = URI.parse(url).query || ""

      cond do
        method == :post and query =~ "uploads" ->
          xml =
            "<InitiateMultipartUploadResult><Bucket>b</Bucket><Key>k</Key><UploadId>up1</UploadId></InitiateMultipartUploadResult>"

          {:ok, %{status_code: 200, body: xml, headers: []}}

        method == :put ->
          %{"partNumber" => n} = URI.decode_query(query)
          send(test_pid, {:part, String.to_integer(n), IO.iodata_to_binary(body)})
          {:ok, %{status_code: 200, body: "", headers: [{"ETag", "\"etag#{n}\""}]}}

        method == :post ->
          xml =
            "<CompleteMultipartUploadResult><Location>l</Location><Bucket>b</Bucket><Key>k</Key><ETag>e</ETag></CompleteMultipartUploadResult>"

          {:ok, %{status_code: 200, body: xml, headers: []}}
      end
    end
  end

  # the task that reads a response is the new process that monitors the caller
  defp stream_task_of_caller(fun) do
    before = Process.info(self(), :monitored_by) |> elem(1)
    result = fun.()
    task = (Process.info(self(), :monitored_by) |> elem(1)) -- before
    {result, task}
  end

  describe "read by another process" do
    test "the body enumerated inside a Task is the whole body, from one request" do
      served = String.duplicate("0123456789", 30_000)
      {url, host_port} = static_server(:s, 200, [], served)
      Process.put(:ssrf_allow_hosts, [host_port])

      assert {:ok, %{body: body}} = HTTP.get_stream(url)

      assert body
             |> then(&Task.async(fn -> Enum.to_list(&1) end))
             |> Task.await(10_000)
             |> IO.iodata_to_binary() == served

      assert_receive {:s, :hit, _}
      refute_receive {:s, :hit, _}, 200
    end

    @tag timeout: 30_000
    test "the body given as the stdin of a tool comes out whole" do
      served = String.duplicate("0123456789", 30_000)
      {url, host_port} = static_server(:s, 200, [], served)
      Process.put(:ssrf_allow_hosts, [host_port])

      assert {:ok, %{body: body}} = HTTP.get_stream(url)

      assert ExCmd.stream!(["cat"], input: body) |> Enum.to_list() |> IO.iodata_to_binary() ==
               served

      assert_receive {:s, :hit, _}
      refute_receive {:s, :hit, _}, 200
    end

    @tag timeout: 60_000
    test "the body given to an S3 upload is sent as parts that make up the whole body" do
      Application.put_env(:bonfire_common, :stub_s3_test_pid, self())
      on_exit(fn -> Application.delete_env(:bonfire_common, :stub_s3_test_pid) end)

      served = String.duplicate("0123456789", 30_000)
      {url, host_port} = static_server(:s, 200, [], served)
      Process.put(:ssrf_allow_hosts, [host_port])

      assert {:ok, %{body: body}} = HTTP.get_stream(url)

      config =
        ExAws.Config.new(:s3,
          http_client: StubS3Client,
          access_key_id: "k",
          secret_access_key: "s",
          region: "us-east-1",
          retries: [max_attempts: 1]
        )

      assert {:ok, _} = body |> ExAws.S3.upload("b", "k") |> ExAws.Operation.perform(config)

      parts = collect_parts([])
      assert parts |> Enum.sort_by(&elem(&1, 0)) |> Enum.map_join(&elem(&1, 1)) == served
      assert_receive {:s, :hit, _}
      refute_receive {:s, :hit, _}, 200
    end

    test "halting early from another process closes the connection and ends the task" do
      {url, host_port} = endless_server(:s)
      Process.put(:ssrf_allow_hosts, [host_port])

      {{:ok, %{body: body}}, [task]} = stream_task_of_caller(fn -> HTTP.get_stream(url) end)

      assert [_] = Task.await(Task.async(fn -> Enum.take(body, 1) end), 10_000)

      assert_closed_early(:s)
      assert eventually(fn -> not Process.alive?(task) end)
    end

    test "the caller dying while another process reads closes the connection, and the reader raises" do
      {url, host_port} = endless_server(:s)
      test_pid = self()

      caller =
        spawn(fn ->
          Process.put(:ssrf_allow_hosts, [host_port])
          {:ok, %{body: body}} = HTTP.get_stream(url)
          send(test_pid, {:body, body})
          Process.sleep(:infinity)
        end)

      assert_receive {:body, body}, 5_000

      reader =
        spawn(fn ->
          result =
            try do
              Enum.each(body, fn _chunk ->
                send(test_pid, :chunk)
                receive do: (:go -> :ok)
              end)

              :ended
            rescue
              e -> {:raised, e}
            end

          send(test_pid, {:reader_result, result})
        end)

      assert_receive :chunk, 5_000
      Process.exit(caller, :kill)

      # the task, waiting for the reader's next ask, sees the caller go and closes the connection before the reader asks again
      assert_closed_early(:s)
      send(reader, :go)

      # recorded, not decided: what the reader sees once the monitor of the caller has stopped the task
      assert_receive {:reader_result, result}, 10_000
      assert {:raised, %Bonfire.Common.HTTP.Error{}} = result
    end

    # a reader process that takes one chunk, reports it, and waits for `:go` before asking for the next
    defp slow_reader(body, test_pid) do
      spawn(fn ->
        Enum.each(body, fn _chunk ->
          send(test_pid, {:chunk, self()})
          receive do: (:go -> :ok)
        end)
      end)
    end

    test "a reader that is not the caller dying mid-stream closes the connection and ends the task, well before the deadline" do
      {url, host_port} = endless_server(:s)
      Process.put(:ssrf_allow_hosts, [host_port])

      {{:ok, %{body: body}}, [task]} =
        stream_task_of_caller(fn -> HTTP.get_stream(url, [], deadline: 120_000) end)

      reader = slow_reader(body, self())
      assert_receive {:chunk, ^reader}, 5_000

      # the positive first: the reader is mid-stream, the task is alive and the connection is open
      assert Process.alive?(task)
      refute_receive {:s, :closed, _}, 300

      Process.exit(reader, :kill)

      assert_closed_early(:s)
      assert eventually(fn -> not Process.alive?(task) end)
    end

    test "a reader that is alive but slow keeps the connection open, and reads on (control)" do
      {url, host_port} = endless_server(:s)
      Process.put(:ssrf_allow_hosts, [host_port])

      {{:ok, %{body: body}}, [task]} = stream_task_of_caller(fn -> HTTP.get_stream(url) end)

      reader = slow_reader(body, self())
      assert_receive {:chunk, ^reader}, 5_000
      refute_receive {:s, :closed, _}, 300
      assert Process.alive?(task)

      send(reader, :go)
      assert_receive {:chunk, ^reader}, 5_000
      assert Process.alive?(task)

      Process.exit(reader, :kill)
      assert_closed_early(:s)
    end

    test "a reader that asks for several chunks adds one monitor on the task, not one per ask" do
      {url, host_port} = endless_server(:s)
      Process.put(:ssrf_allow_hosts, [host_port])

      {{:ok, %{body: body}}, [task]} = stream_task_of_caller(fn -> HTTP.get_stream(url) end)

      reader = slow_reader(body, self())

      for _ <- 1..4 do
        assert_receive {:chunk, ^reader}, 5_000
        send(reader, :go)
      end

      assert_receive {:chunk, ^reader}, 5_000
      {:monitors, monitors} = Process.info(task, :monitors)
      assert Enum.count(monitors, &(&1 == {:process, reader})) == 1

      Process.exit(reader, :kill)
      assert_closed_early(:s)
    end
  end

  defp collect_parts(acc) do
    receive do
      {:part, n, data} -> collect_parts([{n, data} | acc])
    after
      200 -> acc
    end
  end

  defp eventually(fun, tries \\ 50) do
    cond do
      fun.() ->
        true

      tries == 0 ->
        false

      true ->
        Process.sleep(100)
        eventually(fun, tries - 1)
    end
  end

  test "a loopback host that is not allowlisted is refused, and the server gets no request" do
    {url, _host_port} = static_server(:s, 200, [], "secret")

    assert {:error, _} = HTTP.get_stream(url)
    refute_receive {:s, :hit, _}, 500
  end

  test "a redirect to a host that is not allowlisted is refused, and the target gets no request" do
    {target_url, _} = static_server(:target, 200, [], "secret")
    {redirect_url, redirect_host} = static_server(:redirect, 302, [{"location", target_url}], "")
    Process.put(:ssrf_allow_hosts, [redirect_host])

    assert {:error, _} = HTTP.get_stream(redirect_url, [], follow_redirects: 3)

    assert_receive {:redirect, :hit, _}, 2_000
    refute_receive {:target, :hit, _}, 500
  end

  test "a redirect between two allowlisted hosts is followed, and the first hop's connection is closed" do
    {target_url, target_host} = static_server(:target, 200, [], "arrived")
    {redirect_url, redirect_host} = endless_server(:redirect, 302, [{"location", target_url}])
    Process.put(:ssrf_allow_hosts, [redirect_host, target_host])

    assert {:ok, %{status: 200, body: body}} =
             HTTP.get_stream(redirect_url, [], follow_redirects: 3)

    assert body |> Enum.to_list() |> IO.iodata_to_binary() == "arrived"
    assert_closed_early(:redirect)
  end

  describe "with the mock adapter, which returns a whole body" do
    setup do
      Application.put_env(:tesla, :adapter, Tesla.Mock)
      Tesla.Mock.mock(fn env -> %{env | status: 200, body: "whole body"} end)
      :ok
    end

    test "the body comes back as a one-element stream" do
      assert {:ok, %{status: 200, body: body}} = HTTP.get_stream("http://example.com/")
      assert Enum.to_list(body) == ["whole body"]
    end
  end
end
