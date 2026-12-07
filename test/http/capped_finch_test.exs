defmodule Bonfire.Common.HTTP.CappedFinchTest do
  @moduledoc """
  A server that answers with a huge body must not get all of it read: `Bonfire.Common.HTTP.CappedFinch` stops reading at the size limit and closes the connection, or refuses at once when the headers declare a body over the limit. The server here is a real local socket that sends until the client closes (or 256 MB are sent), so what it managed to send says how much the client read: far less than what it had to send.
  """
  use ExUnit.Case, async: false
  @moduletag :backend

  alias Bonfire.Common.HTTP.CappedFinch

  @cap 1_000_000
  @chunk_size 64 * 1024
  @max_to_send 256 * 1024 * 1024
  # socket buffers on both sides hold a few MB; far under what the server was ready to send
  @max_sent_before_close 24 * 1024 * 1024

  setup do
    finch = :"capped_finch_test_#{System.unique_integer([:positive])}"
    start_supervised!({Finch, name: finch})

    client = Tesla.client([], {CappedFinch, name: finch, max_body_bytes: @cap})
    {:ok, client: client}
  end

  # answers the first request with `head` and then, until the client closes the connection, with chunks of 64 KB (or `body`, if given, once)
  defp serve(head, body \\ nil) do
    {:ok, listen} =
      :gen_tcp.listen(0, [
        :binary,
        active: false,
        reuseaddr: true,
        send_timeout: 5_000,
        send_timeout_close: true
      ])

    {:ok, port} = :inet.port(listen)
    test_pid = self()

    spawn_link(fn ->
      {:ok, socket} = :gen_tcp.accept(listen)
      {:ok, _request} = :gen_tcp.recv(socket, 0, 5_000)
      :ok = :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\n" <> head <> "\r\n")

      sent =
        if body do
          :gen_tcp.send(socket, body)
          byte_size(body)
        else
          send_chunks(socket, 0)
        end

      send(test_pid, {:server_sent, sent})
      :gen_tcp.close(socket)
      :gen_tcp.close(listen)
    end)

    "http://127.0.0.1:#{port}/"
  end

  defp send_chunks(_socket, sent) when sent >= @max_to_send, do: sent

  defp send_chunks(socket, sent) do
    chunk = String.duplicate("a", @chunk_size)
    framed = Integer.to_string(@chunk_size, 16) <> "\r\n" <> chunk <> "\r\n"

    case :gen_tcp.send(socket, framed) do
      :ok -> send_chunks(socket, sent + @chunk_size)
      {:error, _closed} -> sent
    end
  end

  test "a body under the limit is read whole (control)", %{client: client} do
    url = serve("content-length: 5\r\n", "hello")

    assert {:ok, %{status: 200, body: "hello"}} = Tesla.get(client, url)
  end

  test "a body with no length that goes on past the limit is read only up to it", %{
    client: client
  } do
    url = serve("transfer-encoding: chunked\r\n")

    assert {:error, :body_too_large} = Tesla.get(client, url)

    assert_receive {:server_sent, sent}, 10_000

    assert sent < @max_sent_before_close,
           "the server could send #{div(sent, 1024 * 1024)} MB before the client closed the connection"
  end

  test "a content-length over the limit is refused before the body is read", %{client: client} do
    url = serve("content-length: #{@max_to_send}\r\n")

    assert {:error, :body_too_large} = Tesla.get(client, url)

    assert_receive {:server_sent, sent}, 10_000

    assert sent < @max_sent_before_close,
           "the server could send #{div(sent, 1024 * 1024)} MB before the client closed the connection"
  end

  describe "stream" do
    alias Bonfire.Common.HTTP.Error

    setup %{client: _} do
      finch = :"capped_finch_stream_test_#{System.unique_integer([:positive])}"
      start_supervised!({Finch, name: finch}, id: :stream_finch)
      {:ok, finch: finch}
    end

    defp stream_client(finch, opts \\ []) do
      Tesla.client(
        [],
        {CappedFinch, [name: finch, max_body_bytes: @cap, response: :stream] ++ opts}
      )
    end

    defp frame(data), do: Integer.to_string(byte_size(data), 16) <> "\r\n" <> data <> "\r\n"

    # accepts one connection, reads the request, runs `fun` with the socket (it returns how many bytes it sent, or any count of its own) and reports it as `{:server_sent, count}`. `fun` receives the pid of the test, to report what it waits for
    defp serve_raw(fun) do
      {:ok, listen} =
        :gen_tcp.listen(0, [
          :binary,
          active: false,
          reuseaddr: true,
          send_timeout: 5_000,
          send_timeout_close: true
        ])

      {:ok, port} = :inet.port(listen)
      test_pid = self()

      spawn_link(fn ->
        {:ok, socket} = :gen_tcp.accept(listen)
        {:ok, _request} = :gen_tcp.recv(socket, 0, 5_000)
        sent = fun.(socket, test_pid)
        send(test_pid, {:server_sent, sent})
        :gen_tcp.close(socket)
        :gen_tcp.close(listen)
      end)

      "http://127.0.0.1:#{port}/"
    end

    # sends the head and then, until the client closes the connection, chunks of 64 KB
    defp serve_endless(head, status \\ "200 OK") do
      serve_raw(fn socket, _test ->
        :ok = :gen_tcp.send(socket, "HTTP/1.1 #{status}\r\n" <> head <> "\r\n")
        send_chunks(socket, 0)
      end)
    end

    # sends a small chunk every `every` ms, `count` times at most, and stops as soon as sending fails; returns how many chunks it sent
    defp serve_trickle(count, every, wait_before_head \\ 0) do
      serve_raw(fn socket, _test ->
        Process.sleep(wait_before_head)

        case :gen_tcp.send(
               socket,
               "HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\n\r\n"
             ) do
          :ok -> trickle(socket, count, every, 0)
          _ -> 0
        end
      end)
    end

    defp trickle(socket, count, _every, sent) when sent >= count do
      # the end of a chunked body
      :gen_tcp.send(socket, "0\r\n\r\n")
      sent
    end

    defp trickle(socket, count, every, sent) do
      case :gen_tcp.send(socket, frame(String.duplicate("b", 100))) do
        :ok ->
          Process.sleep(every)
          trickle(socket, count, every, sent + 1)

        _ ->
          sent
      end
    end

    defp assert_closed_early(sent) do
      assert sent < @max_sent_before_close,
             "the server could send #{div(sent, 1024 * 1024)} MB before the client closed the connection"
    end

    defp eventually(fun, tries \\ 50) do
      cond do
        fun.() -> true
        tries == 0 -> false
        true -> Process.sleep(50) && eventually(fun, tries - 1)
      end
    end

    test "the status and headers come back before the body is read, and the body is the one served (control)",
         %{finch: finch} do
      url =
        serve_raw(fn socket, _test ->
          :ok =
            :gen_tcp.send(
              socket,
              "HTTP/1.1 200 OK\r\ncontent-length: 10\r\ncontent-type: text/x-test\r\n\r\nhelloworld"
            )

          10
        end)

      assert {:ok, %{status: 200, headers: headers, body: body}} =
               Tesla.get(stream_client(finch), url)

      assert {"content-type", "text/x-test"} in headers
      refute is_binary(body)
      assert body |> Enum.to_list() |> IO.iodata_to_binary() == "helloworld"
      assert_receive {:server_sent, 10}, 5_000
    end

    test "the headers arrive before the server has sent any of the body", %{finch: finch} do
      url =
        serve_raw(fn socket, test ->
          :ok = :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\ncontent-length: 4\r\n\r\n")
          send(test, {:server_waiting, self()})

          receive do
            :go -> :gen_tcp.send(socket, "done")
          after
            5_000 -> :timeout
          end

          4
        end)

      assert {:ok, %{status: 200, body: body}} = Tesla.get(stream_client(finch), url)

      assert_receive {:server_waiting, server}, 5_000
      send(server, :go)
      assert body |> Enum.to_list() |> IO.iodata_to_binary() == "done"
    end

    test "a consumer that halts early closes the connection", %{finch: finch} do
      url = serve_endless("transfer-encoding: chunked\r\n")

      assert {:ok, %{body: body}} = Tesla.get(stream_client(finch), url)
      assert [chunk] = Enum.take(body, 1)
      assert byte_size(chunk) > 0

      assert_receive {:server_sent, sent}, 10_000
      assert_closed_early(sent)
    end

    test "a slow consumer is not sent more than it asked for", %{finch: finch} do
      url = serve_endless("transfer-encoding: chunked\r\n")
      {:ok, %{body: body}} = Tesla.get(stream_client(finch), url)

      queue_len =
        Enum.reduce_while(body, nil, fn _chunk, _ ->
          Process.sleep(1_000)
          {:message_queue_len, len} = Process.info(self(), :message_queue_len)
          {:halt, len}
        end)

      assert queue_len <= 1

      assert_receive {:server_sent, sent}, 10_000
      assert_closed_early(sent)
    end

    test "a body that goes past the limit raises with :body_too_large, after the chunks under it",
         %{finch: finch} do
      url = serve_endless("transfer-encoding: chunked\r\n")
      {:ok, %{body: body}} = Tesla.get(stream_client(finch), url)

      error =
        assert_raise Error, fn ->
          Enum.each(body, fn chunk -> send(self(), {:chunk, byte_size(chunk)}) end)
        end

      assert error.reason == :body_too_large

      read = for({:chunk, size} <- flush_messages(), do: size) |> Enum.sum()
      assert read > 0 and read <= @cap

      assert_receive {:server_sent, sent}, 10_000
      assert_closed_early(sent)
    end

    defp flush_messages(acc \\ []) do
      receive do
        msg -> flush_messages([msg | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    test "a content-length over the limit is refused at the headers, with no body read", %{
      finch: finch
    } do
      url = serve_endless("content-length: #{@max_to_send}\r\n")

      assert {:error, :body_too_large} = Tesla.get(stream_client(finch), url)

      assert_receive {:server_sent, sent}, 10_000
      assert_closed_early(sent)
    end

    test "a body cut short of its content-length raises, and is never read as whole", %{
      finch: finch
    } do
      url =
        serve_raw(fn socket, _test ->
          :ok = :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\ncontent-length: 100000\r\n\r\n")
          :ok = :gen_tcp.send(socket, String.duplicate("c", 50_000))
          50_000
        end)

      {:ok, %{body: body}} = Tesla.get(stream_client(finch), url)

      assert %Error{reason: reason} = catch_error(Enum.to_list(body))
      assert reason != nil
    end

    test "a connection dropped in the middle of a chunked body raises", %{finch: finch} do
      url =
        serve_raw(fn socket, _test ->
          :ok = :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\n\r\n")
          :ok = :gen_tcp.send(socket, frame(String.duplicate("d", 1_000)))
          # half of the next chunk, then the connection ends
          :ok = :gen_tcp.send(socket, "800\r\n" <> String.duplicate("d", 100))
          1_100
        end)

      {:ok, %{body: body}} = Tesla.get(stream_client(finch), url)

      assert %Error{} = catch_error(Enum.to_list(body))
    end

    test "a pause longer than the receive timeout raises", %{finch: finch} do
      url =
        serve_raw(fn socket, _test ->
          :ok = :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\ncontent-length: 100\r\n\r\n")
          :ok = :gen_tcp.send(socket, String.duplicate("e", 10))
          Process.sleep(1_500)
          10
        end)

      {:ok, %{body: body}} = Tesla.get(stream_client(finch, receive_timeout: 300), url)

      assert %Error{reason: reason} = catch_error(Enum.to_list(body))
      assert reason == :timeout
    end

    for status <- [302, 404] do
      test "a #{status} answer has an empty body and its connection is closed at once", %{
        finch: finch
      } do
        url =
          serve_endless("transfer-encoding: chunked\r\nlocation: /x\r\n", "#{unquote(status)} X")

        assert {:ok, %{status: unquote(status), body: body}} =
                 Tesla.get(stream_client(finch), url)

        assert Enum.to_list(body) == []

        assert_receive {:server_sent, sent}, 10_000
        assert_closed_early(sent)
      end
    end

    test "the task stops, and the connection closes, when the caller dies mid-stream", %{
      finch: finch
    } do
      url = serve_endless("transfer-encoding: chunked\r\n")
      test = self()

      caller =
        spawn(fn ->
          {:ok, %{body: body} = env} = Tesla.get(stream_client(finch), url)
          send(test, {:task, env.opts[:stream_task]})

          # blocked inside the stream, after its first chunk
          Enum.each(body, fn _chunk ->
            send(test, :reading)
            Process.sleep(:infinity)
          end)
        end)

      assert_receive {:task, task}, 5_000
      assert is_pid(task)
      assert_receive :reading, 5_000
      Process.exit(caller, :kill)

      assert_receive {:server_sent, sent}, 10_000
      assert_closed_early(sent)
      assert eventually(fn -> not Process.alive?(task) end)
    end

    test "the task stops when the caller dies before it has asked for any chunk", %{finch: finch} do
      url = serve_endless("transfer-encoding: chunked\r\n")
      test = self()

      caller =
        spawn(fn ->
          {:ok, env} = Tesla.get(stream_client(finch), url)
          send(test, {:task, env.opts[:stream_task]})
          Process.sleep(:infinity)
        end)

      assert_receive {:task, task}, 5_000
      Process.exit(caller, :kill)

      assert_receive {:server_sent, sent}, 10_000
      assert_closed_early(sent)
      assert eventually(fn -> not Process.alive?(task) end)
    end

    test "a deadline longer than a slow body lets it arrive whole (control)", %{finch: finch} do
      url = serve_trickle(4, 300)

      assert {:ok, %{body: body}} = Tesla.get(stream_client(finch, deadline: 5_000), url)
      assert body |> Enum.to_list() |> IO.iodata_to_binary() |> byte_size() == 400
      assert_receive {:server_sent, 4}, 5_000
    end

    test "a body still coming at the deadline raises :deadline_exceeded and closes the connection",
         %{finch: finch} do
      url = serve_trickle(15, 300)

      assert {:ok, %{body: body}} = Tesla.get(stream_client(finch, deadline: 1_000), url)

      assert %Error{reason: :deadline_exceeded} = catch_error(Enum.to_list(body))

      assert_receive {:server_sent, sent}, 10_000
      assert sent < 15
    end

    test "the deadline covers the wait for the headers", %{finch: finch} do
      url = serve_trickle(15, 100, 1_500)

      assert {:error, :deadline_exceeded} =
               Tesla.get(stream_client(finch, deadline: 500), url)

      assert_receive {:server_sent, sent}, 10_000
      assert sent < 15
    end

    test "a slow consumer over the deadline stops the same way", %{finch: finch} do
      url = serve_trickle(30, 100)

      assert {:ok, %{body: body}} = Tesla.get(stream_client(finch, deadline: 1_000), url)

      assert %Error{reason: :deadline_exceeded} =
               catch_error(Enum.each(body, fn _chunk -> Process.sleep(1_300) end))

      assert_receive {:server_sent, sent}, 10_000
      assert sent < 30
    end
  end
end
