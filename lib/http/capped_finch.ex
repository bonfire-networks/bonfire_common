defmodule Bonfire.Common.HTTP.CappedFinch do
  @moduledoc """
  A Tesla adapter over Finch that stops reading a response at a size limit, instead of reading all of it and comparing afterwards.

  As URLs may come from users or remote servers that answer with whatever they like, with the `:max_body_bytes` adapter option set:

  - a `content-length` over the limit is refused as soon as the headers are in, before any of the body is read
  - a body with no (or a wrong) `content-length` is read only until it goes over the limit, and the connection is then closed

  Either way the result is `{:error, :body_too_large}`.

  With `response: :stream` as well, the call returns as soon as the status and headers are in, with `body` a lazy stream of chunks (an empty one for a status outside 200 to 299, whose connection is closed at once). The stream reads one chunk at a time, only when it is asked for, and closing it, or the death of the process that made the call, closes the connection. A body that ends incomplete raises `Bonfire.Common.HTTP.Error` when the stream is read (`:body_too_large` past the limit, `:deadline_exceeded`, or the failed read's own reason). The stream can be read by any process (a `Task`, a tool's stdin feeder): each chunk goes to the process that asked for it. The `:deadline` option (milliseconds) limits the whole call, the wait for the headers and for the consumer included. The task is in the env's `opts` (`:stream_task`), and `stop_stream/1` stops it.

  Without the `:max_body_bytes` option this is `Tesla.Adapter.Finch`, and so are requests with a body that is not a binary (multipart, streams), as those are uploads.

  The same adapter exists as `ActivityPub.Federator.HTTP.CappedFinch`, since the ActivityPub library doesn't depend on this one: a fix here belongs there too.
  """
  # TODO: move this adapter into a small package that both this app and the ActivityPub library depend on, so there is one copy
  @behaviour Tesla.Adapter

  import Tesla.Adapter.Shared, only: [format_method: 1]

  @defaults [receive_timeout: 15_000]

  @impl Tesla.Adapter
  def call(%Tesla.Env{} = env, opts) do
    opts = Tesla.Adapter.opts(@defaults, env, opts)

    case Keyword.get(opts, :max_body_bytes) do
      max when is_integer(max) and (is_nil(env.body) or is_binary(env.body)) ->
        if opts[:response] == :stream,
          do: stream_call(env, opts, max),
          else: capped_call(env, opts, max)

      _ ->
        Tesla.Adapter.Finch.call(env, opts)
    end
  end

  defp build_request(env, opts) do
    Finch.build(
      format_method(env.method),
      Tesla.build_url(env),
      env.headers,
      env.body,
      Keyword.take(opts, [:unix_socket, :pool_tag])
    )
  end

  defp request_options(opts),
    do: Keyword.take(opts, [:pool_timeout, :receive_timeout, :request_timeout, :pool_strategy])

  defp capped_call(env, opts, max) do
    name = Keyword.fetch!(opts, :name)
    req_opts = request_options(opts)
    req = build_request(env, opts)

    acc = %{status: nil, headers: [], chunks: [], size: 0, too_large: false}

    # an answer to HEAD declares the length of a body it does not send
    check_declared? = env.method != :head

    case Finch.stream_while(req, name, acc, &read(&1, &2, max, check_declared?), req_opts) do
      {:ok, %{too_large: true}} ->
        {:error, :body_too_large}

      {:ok, %{status: status, headers: headers, chunks: chunks}} ->
        {:ok,
         %Tesla.Env{
           env
           | status: status,
             headers: headers,
             body: chunks |> Enum.reverse() |> IO.iodata_to_binary()
         }}

      {:error, reason, _acc} ->
        {:error, unwrap_error(reason)}
    end
  end

  defp read({:status, status}, acc, _max, _check_declared?), do: {:cont, %{acc | status: status}}

  defp read({:headers, headers}, acc, max, check_declared?) do
    acc = %{acc | headers: headers}

    if check_declared? and declared_length(headers) > max,
      do: {:halt, %{acc | too_large: true}},
      else: {:cont, acc}
  end

  defp read({:data, data}, %{size: size, chunks: chunks} = acc, max, _check_declared?) do
    size = size + byte_size(data)

    if size > max,
      do: {:halt, %{acc | size: size, chunks: [], too_large: true}},
      else: {:cont, %{acc | size: size, chunks: [data | chunks]}}
  end

  defp read({:trailers, _trailers}, acc, _max, _check_declared?), do: {:cont, acc}

  # Stream mode (`response: :stream`). A task reads the response and hands the caller the status and headers as soon as they are in, and then one chunk each time the caller asks for the next: it never reads the socket ahead of the consumer, so a slow consumer holds back the download instead of piling chunks up in its mailbox. Whatever ends the body early (a failed read, the cap, the deadline) raises `Bonfire.Common.HTTP.Error` when the body is read, so a halt never stands for a whole body.
  defp stream_call(env, opts, max) do
    name = Keyword.fetch!(opts, :name)
    deadline = deadline_at(opts[:deadline])
    ref = make_ref()

    ctx = %{
      owner: self(),
      ref: ref,
      max: max,
      # an answer to HEAD declares the length of a body it does not send
      check_declared?: env.method != :head,
      deadline: deadline
    }

    req = build_request(env, opts)
    req_opts = request_options(opts)

    task = spawn(fn -> run_stream(req, name, req_opts, ctx) end)
    mon = Process.monitor(task)

    receive do
      {^ref, {:headers, status, headers}} ->
        Process.demonitor(mon, [:flush])

        env_opts =
          env.opts |> Keyword.put(:stream_task, task) |> Keyword.put(:stream_ref, ref)

        # the task stops by itself after the headers of an answer that is not a success, which a redirect needs no body of
        body = if status in 200..299, do: body_stream(task, ref, deadline), else: []

        {:ok, %Tesla.Env{env | status: status, headers: headers, body: body, opts: env_opts}}

      {^ref, {:error, reason}} ->
        stop_task(task, mon, ref)
        {:error, reason}

      {:DOWN, ^mon, :process, _pid, reason} ->
        flush(ref)
        {:error, {:stream_task_down, reason}}
    after
      time_left(deadline) ->
        stop_task(task, mon, ref)
        {:error, :deadline_exceeded}
    end
  end

  @doc """
  Stops the task that reads the response of a streamed call (and so closes its connection), given the `Tesla.Env` it returned. For a caller that decides, once it has the headers, not to read the body. Does nothing for an env that has no such task, and can be called again.
  """
  def stop_stream(%{opts: opts}) when is_list(opts) do
    with task when is_pid(task) <- opts[:stream_task] do
      stop_task(task, Process.monitor(task), opts[:stream_ref])
    end

    :ok
  end

  def stop_stream(_env), do: :ok

  defp run_stream(req, name, req_opts, ctx) do
    ctx = Map.put(ctx, :owner_mon, Process.monitor(ctx.owner))

    acc = %{
      status: nil,
      size: 0,
      declared: 0,
      failure: nil,
      reported?: false,
      headers_sent?: false,
      reader: nil,
      reader_mon: nil
    }

    case Finch.stream_while(req, name, acc, &stream_event(&1, &2, ctx), req_opts) do
      {:ok, %{reported?: true}} ->
        :ok

      {:ok, %{failure: :owner_down}} ->
        :ok

      {:ok, %{failure: :reader_down}} ->
        :ok

      {:ok, %{failure: nil, size: size, declared: declared} = acc} when size < declared ->
        report_end(ctx, acc, {:error, :incomplete_body})

      {:ok, %{failure: nil} = acc} ->
        report_end(ctx, acc, :eof)

      {:ok, %{failure: failure} = acc} ->
        report_end(ctx, acc, {:error, failure})

      {:error, _reason, %{reported?: true}} ->
        :ok

      {:error, reason, acc} ->
        report_end(ctx, acc, {:error, unwrap_error(reason)})
    end
  end

  # the headers (and a refusal made at them) go to the process that made the call
  defp report(ctx, message), do: send(ctx.owner, {ctx.ref, message})

  # the end of the body, or its failure, goes to the process that reads the body, which is the one that asked for the next chunk (so it is waiting for it); before the headers there is no reader yet
  defp report_end(ctx, %{headers_sent?: false}, message), do: report(ctx, message)

  # the deadline passed while the consumer was busy, so no ask is pending: the last reader gets it when it comes back
  defp report_end(ctx, %{reader: reader}, {:error, :deadline_exceeded} = message)
       when is_pid(reader),
       do: send(reader, {ctx.ref, message})

  defp report_end(ctx, acc, message) do
    ref = ctx.ref
    owner_mon = ctx.owner_mon
    reader_mon = acc.reader_mon

    receive do
      {^ref, {:next, reader}} -> send(reader, {ref, message})
      {:DOWN, ^owner_mon, :process, _pid, _reason} -> :ok
      {:DOWN, ^reader_mon, :process, _pid, _reason} -> :ok
    after
      time_left(ctx.deadline) -> :ok
    end
  end

  defp stream_event({:status, status}, acc, _ctx), do: {:cont, %{acc | status: status}}

  defp stream_event({:headers, headers}, acc, ctx) do
    declared = if ctx.check_declared?, do: declared_length(headers), else: 0

    cond do
      declared > ctx.max ->
        report(ctx, {:error, :body_too_large})
        {:halt, %{acc | reported?: true}}

      acc.status not in 200..299 ->
        report(ctx, {:headers, acc.status, headers})
        {:halt, %{acc | reported?: true}}

      true ->
        report(ctx, {:headers, acc.status, headers})
        {:cont, %{acc | declared: declared, headers_sent?: true}}
    end
  end

  defp stream_event({:data, data}, acc, ctx) do
    size = acc.size + byte_size(data)

    if size > ctx.max do
      {:halt, %{acc | size: size, failure: :body_too_large}}
    else
      case wait_next(ctx, acc) do
        {:next, reader} ->
          send(reader, {ctx.ref, {:data, data}})
          {:cont, track_reader(%{acc | size: size}, reader, ctx)}

        failure ->
          {:halt, %{acc | failure: failure}}
      end
    end
  end

  defp stream_event({:trailers, _trailers}, acc, _ctx), do: {:cont, acc}

  # the backpressure: the chunk in hand is not sent until the consumer asks for it, and it goes to the process that asked (any process, not only the one that made the call). The death of the caller or of the reader that was sent the last chunk ends the wait.
  defp wait_next(%{ref: ref, owner_mon: owner_mon, deadline: deadline}, acc) do
    reader_mon = acc.reader_mon

    receive do
      {^ref, {:next, reader}} -> {:next, reader}
      {:DOWN, ^owner_mon, :process, _pid, _reason} -> :owner_down
      {:DOWN, ^reader_mon, :process, _pid, _reason} -> :reader_down
    after
      time_left(deadline) -> :deadline_exceeded
    end
  end

  # a reader other than the caller is monitored (the caller already is), once however many chunks it asks for, and the monitor of the reader it replaces is dropped
  defp track_reader(%{reader: reader} = acc, reader, _ctx), do: acc

  defp track_reader(acc, reader, ctx) do
    if acc.reader_mon, do: Process.demonitor(acc.reader_mon, [:flush])

    reader_mon = if reader == ctx.owner, do: nil, else: Process.monitor(reader)
    %{acc | reader: reader, reader_mon: reader_mon}
  end

  defp body_stream(task, ref, deadline) do
    Stream.resource(
      fn -> Process.monitor(task) end,
      fn mon ->
        send(task, {ref, {:next, self()}})

        receive do
          {^ref, {:data, data}} ->
            {[data], mon}

          {^ref, :eof} ->
            {:halt, mon}

          {^ref, {:error, reason}} ->
            raise Bonfire.Common.HTTP.Error, reason: reason

          {:DOWN, ^mon, :process, _pid, reason} ->
            raise Bonfire.Common.HTTP.Error, reason: {:stream_task_down, reason}
        after
          time_left(deadline) ->
            raise Bonfire.Common.HTTP.Error, reason: :deadline_exceeded
        end
      end,
      fn mon -> stop_task(task, mon, ref) end
    )
  end

  # killing the task closes the connection it holds. The monitor given may have delivered its message already (a stream that raised on the task's death), so a new one is waited on
  defp stop_task(task, mon, ref) do
    Process.demonitor(mon, [:flush])
    down = Process.monitor(task)
    Process.exit(task, :kill)

    receive do
      {:DOWN, ^down, :process, _pid, _reason} -> :ok
    end

    flush(ref)
  end

  defp flush(ref) do
    receive do
      {^ref, _message} -> flush(ref)
    after
      0 -> :ok
    end
  end

  defp deadline_at(ms) when is_integer(ms), do: System.monotonic_time(:millisecond) + ms
  defp deadline_at(_), do: nil

  defp time_left(nil), do: :infinity
  defp time_left(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

  defp declared_length(headers) do
    with value when is_binary(value) <-
           Enum.find_value(headers, fn {k, v} -> String.downcase(k) == "content-length" && v end),
         {length, _} <- Integer.parse(value) do
      length
    else
      _ -> 0
    end
  end

  defp unwrap_error(error) when is_struct(error, Finch.TransportError), do: error.reason
  defp unwrap_error(error) when is_struct(error, Finch.HTTPError), do: error.source || error
  defp unwrap_error(error), do: error
end
