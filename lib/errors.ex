defmodule Bonfire.Common.Errors do
  @moduledoc "Helpers for handling error messages and exceptions"

  import Untangle
  require Logger
  alias Bonfire.Common.Utils
  use Bonfire.Common.Config

  @doc """
  Turns various kinds of errors into an error message string. Used to format errors in a way that can be easily read by the user.

  ## Examples

      iex> error_msg([{:error, "something went wrong"}])
      ["something went wrong"]

      iex> error_msg(%{message: "custom error"})
      "custom error"

      iex> error_msg(:some_other_error)
      ":some_other_error"
  """
  def error_msg(errors) when is_list(errors) do
    errors
    |> Enum.map(&error_msg/1)

    # |> Enum.join("\n")
  end

  def error_msg(%Ecto.Changeset{} = cs),
    do: EctoSparkles.Changesets.Errors.changeset_errors_string(cs)

  def error_msg(exception) when is_exception(exception), do: Exception.message(exception)
  def error_msg(%{message: message}), do: error_msg(message)
  def error_msg({:error, :not_found}), do: "Not Found"
  def error_msg({:error, error}), do: error_msg(error)

  def error_msg(%{__struct__: struct} = epic) when struct == Bonfire.Epics.Epic,
    do: Utils.maybe_apply(Bonfire.Epics.Epic, :render_errors, [epic])

  def error_msg(%{errors: errors}), do: error_msg(errors)
  def error_msg(%{error: error}), do: error_msg(error)
  def error_msg(%{term: term}), do: error_msg(term)
  def error_msg(message) when is_binary(message), do: message
  def error_msg(message), do: inspect(message)

  @spec maybe_ok_error(any, any) :: any
  @doc """
  Applies `change_fn` if the first parameter is an `{:ok, val}` tuple, else returns the value.

  ## Examples

      iex> maybe_ok_error({:ok, 42}, &(&1 * 2))
      {:ok, 84}

      iex> maybe_ok_error({:error, :some_error}, &(&1 * 2))
      {:error, :some_error}

      iex> maybe_ok_error(42, &(&1 * 2))
      42
  """
  def maybe_ok_error({:ok, val}, change_fn) do
    {:ok, change_fn.(val)}
  end

  def maybe_ok_error(other, _change_fn), do: other

  @doc """
  Maps an error tuple to a new value using the provided function.

  ## Examples

      iex> map_error({:error, :some_error}, &(&1 |> to_string()))
      "some_error"

      iex> map_error(42, &(&1 * 2))
      42
  """
  def map_error({:error, value}, fun), do: fun.(value)
  def map_error(other, _), do: other

  @doc """
  Replaces the error value in an error tuple with a new value.

  ## Examples

      iex> replace_error({:error, :old_value}, :new_value)
      {:error, :new_value}

      iex> replace_error(42, :new_value)
      42
  """
  def replace_error({:error, _}, value), do: {:error, value}
  def replace_error(other, _), do: other

  @doc """
  Logs a debug message with exception and stacktrace information.

  ## Examples

      iex> debug_exception("An error occurred", %RuntimeError{message: "error"}, nil, :error, [])
      # Output: An error occurred: %RuntimeError{message: "error"}
      {:error, "An error occurred"}

  """
  def debug_exception(msg, exception \\ nil, stacktrace \\ nil, kind \\ :error, opts \\ [])

  def debug_exception(msg, exception, stacktrace, kind, opts) do
    {error_msg, exception} =
      if is_exception(exception) do
        {error_msg(msg), exception}
      else
        if is_nil(exception) do
          {error_msg(msg), nil}
        else
          {[error_msg(msg), error_msg(exception)], nil}
        end
      end

    if Config.env() == :dev and
         Config.get(:show_debug_errors_in_dev) != false do
      {exception_banner, formatted_stacktrace} =
        debug_banner_with_trace(kind, exception, stacktrace, opts)

      debug_log_with_banner(msg, exception, exception_banner, stacktrace, error_msg)
      # error(stacktrace, inspect exception_banner)

      # Only surface the banner + stacktrace in the UI for actual exceptions.
      # Expected, control-flow errors (e.g. a thrown friendly message with no
      # real crash) just show the message — the full trace is still logged above.
      if is_nil(exception) do
        {:error, error_msg}
      else
        {:error,
         Enum.join(
           Bonfire.Common.Enums.filter_empty(
             [
               error_msg,
               "",
               to_string(exception_banner) |> String.slice(0..1000),
               "\n",
               to_string(formatted_stacktrace) |> String.slice(0..1000),
               ""
             ],
             []
           ),
           "\n"
         )
         |> String.slice(0..3000)}
      end
    else
      debug_log(msg, exception, stacktrace, kind, error_msg)
      {:error, error_msg}
    end
  end

  # TODO: as opts to format_stacktrace instead
  # defp maybe_stacktrace(stacktrace) when not is_nil(stacktrace) and stacktrace != "",
  #   do: "```\n#{stacktrace |> String.slice(0..2000)}\n```"

  # defp maybe_stacktrace(_), do: nil

  @doc """
  Logs a debug message with optional exception and stacktrace information.

  ## Examples

      > debug_log("A debug message", %RuntimeError{message: "error"}, nil, :error)
      # Output: A debug message: %RuntimeError{message: "error"}

      > debug_log("A debug message", nil, nil, :info)
      # Output: A debug message: nil
  """
  def debug_log(msg, exception \\ nil, stacktrace \\ nil, kind \\ :error, msg_text \\ nil) do
    msg_text = msg_text || error_msg(msg)

    if exception && stacktrace do
      {exception_banner, formatted_stacktrace} =
        debug_banner_with_trace(kind, exception, stacktrace)

      # exception_banner = debug_banner(kind, exception, stacktrace)

      # slice the banner (may inline a huge inspected term) so the stacktrace after it survives Logger's `:truncate`
      reserved =
        String.length(to_string(msg_text)) + String.length(to_string(formatted_stacktrace)) + 8

      Logger.error(
        "#{msg_text} - #{sliced_banner(exception_banner, reserved)}\n#{formatted_stacktrace}",
        limit: :infinity,
        printable_limit: :infinity
      )

      # Logger.warning(stacktrace, truncate: :infinity)
    else
      Logger.error("#{msg_text} - #{inspect(exception)}")
    end

    debug_maybe_sentry(msg, exception, stacktrace)
  end

  defp debug_log_with_banner(
         msg,
         exception,
         exception_banner,
         stacktrace,
         msg_text
       ) do
    msg_text = msg_text || error_msg(msg)
    formatted_stacktrace = format_stacktrace(stacktrace, [])

    reserved =
      String.length(to_string(msg_text)) + String.length(to_string(formatted_stacktrace)) + 8

    Logger.error(
      "#{msg_text} - #{sliced_banner(exception_banner || exception, reserved)}\n#{formatted_stacktrace}",
      limit: :infinity,
      printable_limit: :infinity
    )

    debug_maybe_sentry(msg, exception, stacktrace)
  end

  # FIXME: sentry lib often crashes
  defp debug_maybe_sentry(msg, error, stacktrace) do
    with dsn when is_binary(dsn) <- maybe_sentry_dsn(),
         {function, args} <- sentry_capture(msg, error, stacktrace) do
      # through `maybe_apply` because the `sentry` dep is not compiled in every env (eg. test)
      Bonfire.Common.Utils.maybe_apply(Sentry, function, args, fallback_return: nil)
    end
  end

  @doc """
  What `debug_log/5` sends to Sentry for a logged error, as `{function, args}` for the `Sentry` module, or nil when it sends nothing.

  - An exception (or `{:error, exception}`) goes to `Sentry.capture_exception/2`, with the stacktrace when there is one.
  - Any other error goes to `Sentry.capture_message/2`, titled with the log message when it is a string, else with the inspected error. The inspected error is in `extra` as `:error`, and the stacktrace is attached when there is one.
  - `extra` is the log message: as is when it is a map (eg. a failed job's id, queue, worker and args), else as `:message`.
  - A `:uri` in a map log message (eg. the page of a LiveView error) is the event's request URL. It replaces the URL of the process's request context, if one is set.
  - Nothing is sent (nil) for a failed job (a map log message with `:queue`, as `Bonfire.Common.Telemetry` logs it): Sentry's Oban integration reports its last attempt (`sentry_report_oban_error?/2`), so sending it here too would report it twice.

  Limits: a title is grouped by Sentry as written, so a log message that inlines ids makes one issue per id; log a fixed message and put the ids in a map instead. A message containing `%s` is read by Sentry as an interpolation marker. An error logged outside a request (eg. in a job) has no URL unless its log message carries a `:uri`.

      iex> Bonfire.Common.Errors.sentry_capture("Not found or permitted", nil, nil)
      {:capture_message, ["Not found or permitted", [extra: %{error: "nil", message: "Not found or permitted"}]]}
  """
  def sentry_capture(msg, error, stacktrace) do
    if not failed_job?(msg) and not expected_fail?(msg) and not expected_fail?(error),
      do: do_sentry_capture(msg, error, stacktrace)
  end

  @doc "Whether the error (or `{:error, error}`) is a `Bonfire.Fail` or `Bonfire.Fail.Auth` with a status below 500 (eg. not found, bad request, unauthorized): an expected outcome the user is told about, not a bug to report."
  def expected_fail?({:error, error}), do: expected_fail?(error)

  def expected_fail?(%struct{status: status})
      when struct in [Bonfire.Fail, Bonfire.Fail.Auth] and is_integer(status) and status < 500,
      do: true

  def expected_fail?(_), do: false

  # Sentry's Oban integration reports a failed job on its last attempt, so it isn't sent again here
  defp failed_job?(%{queue: queue, worker: _}) when not is_nil(queue), do: true
  defp failed_job?(_), do: false

  defp do_sentry_capture(msg, {:error, %_{} = exception}, stacktrace)
       when is_exception(exception),
       do: do_sentry_capture(msg, exception, stacktrace)

  defp do_sentry_capture(msg, exception, stacktrace) when is_exception(exception) do
    {:capture_exception, [exception, sentry_opts(msg, stacktrace, %{})]}
  end

  defp do_sentry_capture(msg, error, stacktrace) do
    title = if is_binary(msg) and msg != "", do: msg, else: inspect(error)

    {:capture_message, [title, sentry_opts(msg, stacktrace, %{error: inspect(error)})]}
  end

  defp sentry_opts(msg, stacktrace, extra) do
    opts = [extra: Map.merge(sentry_extra(msg), extra)]

    opts =
      case msg do
        %{uri: uri} when is_binary(uri) and uri != "" -> [request: %{url: uri}] ++ opts
        _ -> opts
      end

    if is_list(stacktrace) and stacktrace != [],
      do: [stacktrace: stacktrace] ++ opts,
      else: opts
  end

  defp sentry_extra(nil), do: %{}
  defp sentry_extra(msg) when is_map(msg) and not is_struct(msg), do: msg
  defp sentry_extra(msg), do: %{message: error_msg(msg)}

  @doc "The configured Sentry DSN as a string, or nil when Sentry is off or not set up. Every Sentry hook checks it."
  def maybe_sentry_dsn do
    (Bonfire.Common.Extend.extension_enabled?(:sentry) and
       Bonfire.Common.Utils.maybe_apply(Sentry.Config, :dsn, [], fallback_return: nil))
    |> dsn_string()
  end

  @doc """
  The DSN string from what `Sentry.Config.dsn/0` gives: Sentry parses the configured DSN into a `%Sentry.DSN{}`, which keeps the string as `original_dsn`.

      iex> Bonfire.Common.Errors.dsn_string(%{original_dsn: "https://public@sentry.example.com/1"})
      "https://public@sentry.example.com/1"

      iex> Bonfire.Common.Errors.dsn_string(nil)
      nil
  """
  def dsn_string(%{original_dsn: dsn}) when is_binary(dsn), do: dsn
  def dsn_string(dsn) when is_binary(dsn), do: dsn
  def dsn_string(_), do: nil

  @doc """
  Sentry's `should_report_error_callback` for the Oban integration: reports a failing job only on its last attempt, when Oban gives up on it. Earlier attempts are retried, and many of them then succeed.

  Sentry calls it with the worker and the job, not the error, so it can't tell one error from another. An expected failure should end the job with `{:cancel, reason}` instead, which Sentry does not report. A job that fails the same way on every attempt reaches Sentry once, after its last attempt.

      iex> Bonfire.Common.Errors.sentry_report_oban_error?(SomeWorker, %{attempt: 1, max_attempts: 3})
      false
      iex> Bonfire.Common.Errors.sentry_report_oban_error?(SomeWorker, %{attempt: 3, max_attempts: 3})
      true
  """
  def sentry_report_oban_error?(_worker, %{attempt: attempt, max_attempts: max_attempts}),
    do: attempt >= max_attempts

  @doc """
  The Sentry message for a remote fetch given up because the remote refused it (the `[:activity_pub, :fetch, :refused]` telemetry event), as `{message, opts}` for `Sentry.capture_message/2`, or nil when it is not worth reporting.

  Only a refusal marked `signature_failed?` is reported: the remote could not verify our signature, which may be our bug (eg. our key or signing). Other refusals (a 403, a 401 naming no signature problem) are expected and give nil. Each host is one Sentry issue (`fingerprint`), so many hosts refusing at once shows as many issues, not one that only grows. Whether the refusal names a signature is guessed from the remote's message (see `ActivityPub.Federator.Fetcher.signature_refused?/1`), so a server that words it otherwise is not reported.

  The host is the refusing one only when the job (`oban_worker` tag) was a fetch. For another job it is that of the activity it handled, which needed the fetch.

      iex> Bonfire.Common.Errors.fetch_refused_sentry_event(%{signature_failed?: false, host: "example.local"})
      nil
  """
  def fetch_refused_sentry_event(%{signature_failed?: true, host: host} = metadata) do
    reason = metadata[:reason]
    host = host || "unknown"

    {"A remote instance could not verify our signature: %s",
     level: :warning,
     fingerprint: ["activity_pub_signature_refused", host],
     interpolation_parameters: [host],
     tags: if(worker = metadata[:worker], do: %{oban_worker: worker}, else: %{}),
     extra: %{
       reason: if(is_binary(reason), do: reason, else: inspect(reason)),
       url: metadata[:url]
     }}
  end

  def fetch_refused_sentry_event(_), do: nil

  @doc "Telemetry handler for `[:activity_pub, :fetch, :refused]`: sends the refusals `fetch_refused_sentry_event/1` picks to Sentry. Does nothing when Sentry is not loaded."
  def sentry_report_fetch_refused(_event, _measurements, metadata, _config) do
    with {message, opts} <- fetch_refused_sentry_event(metadata) do
      Bonfire.Common.Utils.maybe_apply(Sentry, :capture_message, [message, opts],
        fallback_return: nil
      )
    end
  end

  @ip_headers ~w(x-forwarded-for x-real-ip forwarded cf-connecting-ip true-client-ip x-client-ip)

  @doc """
  Sentry `before_send` callback that removes client IP addresses from every event, whichever integration captured it: `user.ip_address` (set by `Sentry.LiveViewHook`), `REMOTE_ADDR` (set by `Sentry.PlugContext`), and the proxy headers that carry the same address.

  It also drops `Bonfire.Fail` and `Bonfire.Fail.Auth` exceptions with a 4xx status (eg. not found or unauthorized), since these are expected outcomes rather than bugs.

  Errors that mean the database is stopped or unreachable are grouped into one Sentry issue per clock hour. By default Sentry groups by stacktrace, so each query cut off by a database restart would be an issue, and an alert, of its own. With the hour, a later restart or outage still alerts.
  """
  def sentry_before_send(%{original_exception: %struct{status: status}})
      when struct in [Bonfire.Fail, Bonfire.Fail.Auth] and is_integer(status) and status < 500,
      do: false

  def sentry_before_send(%{request: request, user: user} = event) do
    %{
      event
      | user: if(is_map(user), do: Map.delete(user, :ip_address), else: user),
        request: request |> sentry_inherit_request() |> sentry_strip_request_ip()
    }
    |> sentry_group_database_unavailable()
  end

  def sentry_before_send(event), do: event

  # `timestamp` is an ISO 8601 string in UTC, so its first 13 characters are the date and hour
  defp sentry_group_database_unavailable(
         %{original_exception: exception, timestamp: <<hour::binary-size(13), _::binary>>} = event
       ) do
    if database_unavailable?(exception),
      do: %{event | fingerprint: ["database_unavailable", hour]},
      else: event
  end

  defp sentry_group_database_unavailable(event), do: event

  defp database_unavailable?(%Postgrex.Error{postgres: %{code: code}}),
    do: code in [:admin_shutdown, :crash_shutdown, :cannot_connect_now]

  # Postgrex gives no code for these. Only a failed connect counts: a connection lost later can be a query cut off by its timeout, and a full pool can mean overload
  defp database_unavailable?(%DBConnection.ConnectionError{message: "tcp connect" <> _}), do: true
  defp database_unavailable?(_), do: false

  defp sentry_strip_request_ip(%{env: env, headers: headers} = request) do
    %{
      request
      | env: if(is_map(env), do: Map.delete(env, "REMOTE_ADDR"), else: env),
        headers: if(is_map(headers), do: Map.drop(headers, @ip_headers), else: headers)
    }
  end

  defp sentry_strip_request_ip(request), do: request

  # Sentry keeps its context in the Logger metadata, which a spawned process (a `Task`, `start_async`) doesn't inherit, so an event sent from one has no request: take the request of the nearest ancestor with Logger metadata. The walk runs only for an event with no URL. Limits: it stops at the nearest ancestor with any Logger metadata, even one with no Sentry context, and doesn't reach an Oban job enqueued by a request.
  defp sentry_inherit_request(%{url: url} = request) when url in [nil, ""] do
    case ProcessTree.get(:"$logger_metadata$") do
      %{__sentry__: %{request: %{url: url} = inherited}} when is_binary(url) and url != "" ->
        if is_struct(request), do: struct(request, inherited), else: Map.merge(request, inherited)

      _ ->
        request
    end
  end

  defp sentry_inherit_request(request), do: request

  def debug_banner_with_trace(kind, exception, stacktrace, opts \\ []) do
    exception = if exception, do: debug_banner(kind, exception, stacktrace, opts)
    stacktrace = if stacktrace, do: format_stacktrace(stacktrace, stacktrace_opts(opts))
    {exception, stacktrace}
  end

  def debug_banner(kind, errors, stacktrace, opts \\ [])

  def debug_banner(kind, errors, stacktrace, opts) when is_list(errors) do
    errors
    |> Enum.map(&debug_banner(kind, &1, stacktrace, opts))
    |> Enum.join("\n")
  end

  def debug_banner(kind, {:error, error}, stacktrace, opts) do
    debug_banner(kind, error, stacktrace, opts)
  end

  # def debug_banner(_kind, %Ecto.Changeset{} = _cs, _, _opts) do
  #   # TODO?
  #   EctoSparkles.Changesets.Errors.changeset_errors_string(cs)
  # end

  def debug_banner(kind, %_{} = exception, stacktrace, opts)
      when not is_nil(stacktrace) and stacktrace != [] do
    format_banner(kind, exception, stacktrace, opts)
  end

  def debug_banner(_kind, exception, _stacktrace, _opts) when is_binary(exception) do
    exception
  end

  def debug_banner(_kind, exception, _stacktrace, _opts) do
    inspect(exception)
  end

  def mf_maybe_link_to_code(text \\ nil, mod, fun, opts) do
    mf = "#{mod}.#{fun}"

    if opts[:as_markdown] do
      "[#{text || mf}](/settings/extensions/code/#{mod}/#{fun})"
    else
      "#{text || mf}"
    end
  end

  def module_maybe_link_to_code(text \\ nil, mod, opts) do
    if opts[:as_markdown] do
      "[#{text || mod}](/settings/extensions/code/#{mod})"
    else
      "#{text || mod}"
    end
  end

  @doc """
  Normalizes and formats any throw/error/exit. The message is formatted and displayed in the same format as used by Elixir's CLI.

  The third argument is the stacktrace which is used to enrich a normalized error with more information. It is only used when the kind is an error.

  ## Examples

      iex> format_banner(:error, %RuntimeError{message: "error"})
      "** Elixir.RuntimeError: error"

      iex> format_banner(:throw, :some_reason)
      "** (throw) :some_reason"

      iex> format_banner(:exit, :some_reason)
      "** (exit) :some_reason"

      > format_banner({:EXIT, self()}, :some_reason)
      "** (EXIT from #PID<0.780.0>) :some_reason"
  """
  def format_banner(kind, exception, stacktrace \\ [], opts \\ [])

  def format_banner(:error, exception, stacktrace, opts) do
    exception = Exception.normalize(:error, exception, stacktrace)

    "** " <>
      module_maybe_link_to_code(exception.__struct__, opts) <>
      ": " <> Exception.message(exception)
  end

  def format_banner(:throw, reason, _stacktrace, _opts) do
    "** (throw) " <> inspect(reason)
  end

  def format_banner(:exit, reason, _stacktrace, _opts) do
    "** (exit) " <> Exception.format_exit(reason)
  end

  def format_banner({:EXIT, pid}, reason, _stacktrace, _opts) do
    "** (EXIT from #{inspect(pid)}) " <> Exception.format_exit(reason)
  end

  # An exception's banner (its type and message) is what says what went wrong, so it keeps up to half the log line's budget even when the stacktrace after it needs more. The line then exceeds the budget and Logger trims its tail, which is the deepest frames, the least useful end
  defp sliced_banner(banner, reserved) do
    slice_to_log_limit(banner,
      reserved: reserved,
      min:
        case log_truncate_limit() do
          limit when is_integer(limit) -> div(limit, 2)
          _ -> nil
        end
    )
  end

  # how `Untangle.format_stacktrace/2` lays a stacktrace out for where it is shown: in the in-app error view (`as_markdown`) each frame's location links to its code, frames are not indented (four spaces would make a markdown code block, where links don't render), and each is capped so one frame can't fill the view
  defp stacktrace_opts(opts) do
    if opts[:as_markdown],
      do: [
        indent: "",
        link_to_code: &mf_maybe_link_to_code(&1, &2, &3, opts),
        entry_max_length: 200
      ],
      else: []
  end
end
