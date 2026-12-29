defmodule Bonfire.Common.Testing do
  use Bonfire.Common.Config

  def configure_start_test(opts \\ [migrate: false]) do
    running_a_second_test_instance? = System.get_env("TEST_INSTANCE") == "yes"

    # Start ExUnitSummary application, with recommended config 
    # ExUnitSummary.start(:normal, %ExUnitSummary.Config{
    #   filter_results: :success, 
    #   # filter_results: :failed, 
    #   print_delay: 100
    #   })

    ExUnit.configure(
      # please note that Mneme overrides any custom formatters
      formatters: Bonfire.Common.RuntimeConfig.test_formatters(),
      #  miliseconds
      timeout: 120_000,
      assert_receive_timeout: 1000,
      # max_cases: 10,
      exclude: Bonfire.Common.RuntimeConfig.skip_test_tags(),
      # only show log for failed tests (Can be overridden for individual tests via `@tag capture_log: false`)
      capture_log:
        !running_a_second_test_instance? and System.get_env("CAPTURE_LOG") != "no" and
          System.get_env("UNTANGLE_TO_IO") != "yes"
    )

    # ExUnit.configuration()
    #

    # Code.put_compiler_option(:nowarn_unused_vars, true)

    # the exit code for failed tests, set here rather than by a formatter: ExUnit runs this only once every formatter has finished, so the failures `ExUnit.CLIFormatter` prints (each with its captured log) are never cut off by the halt
    ExUnit.after_suite(fn result ->
      # first, before any halt below: translation annotations are written after a delay, so the last ones of the run would be lost (no-op unless `BONFIRE_POT_URL_BASE` made the strings record their pages)
      # a failed flush only loses annotations: say so, but do not change the exit code of a passing suite
      try do
        Bonfire.Common.Localise.POAnnotator.flush()
      catch
        :exit, reason -> IO.puts("POAnnotator flush failed, annotations lost: #{inspect(reason)}")
      end

      case result do
        %{failures: failures} when failures > 0 ->
          code = min(failures, 255)
          IO.puts("Exiting with code #{code} due to #{failures} failed tests")
          System.halt(code)

        _ ->
          :ok
      end
    end)

    ExUnit.start()

    # `enable_global` lets a test patch with `mode: :global`, for code run by processes it does not start (the HTTP server's and Oban's in a dance test); it changes nothing for a test that does not ask for it, and one that does must be `async: false`
    Repatch.setup(enable_global: true)

    if System.get_env("TEST_WITH_MNEME") != "no",
      do: Mneme.start(),
      else: Mneme.Options.configure([])

    repo = Bonfire.Common.Config.repo()

    if repo do
      try do
        if opts[:migrate] do
          Mix.Task.run("ecto.create")

          # it stops at the first migration that fails, and without PostGIS the ones for places always do: there, only the migrator below runs, which warns and carries on
          if System.get_env("TEST_WITHOUT_POSTGIS") != "yes", do: Mix.Task.run("ecto.migrate")

          EctoSparkles.Migrator.migrate_repo(repo,
            migration_error_callback_fn: &warn_migration_failed/4
          )
        end

        # Ecto.Adapters.SQL.Sandbox.mode(repo, :manual)

        # if System.get_env("PHX_SERVER") !="yes" do
        Ecto.Adapters.SQL.Sandbox.mode(repo, :auto)
        # end

        # insert fixtures in test instance's repo on startup
        if running_a_second_test_instance?,
          do:
            Bonfire.Common.TestInstanceRepo.apply(fn ->
              EctoSparkles.Migrator.migrate_repo(Bonfire.Common.TestInstanceRepo,
                migration_error_callback_fn: &warn_migration_failed/4
              )

              # nil
            end)
      rescue
        e in RuntimeError ->
          IO.warn("Could not set up test database")
          IO.inspect(e)
      end
    end

    # ExUnit.after_suite(fn results ->
    #     # do stuff
    #     IO.inspect(test_results: results)

    #     :ok
    # end)

    # Wallaby (and its pool of chromedrivers) only starts for a run that can and will run browser tests: they need the endpoint served (`PHX_SERVER=yes`, as `just test-ui-browser` sets), and a run that excludes `:browser` has none to run
    browser_run? =
      System.get_env("PHX_SERVER") in ["yes", "true", "1"] and
        :browser not in List.wrap(ExUnit.configuration()[:exclude])

    # the tests that use Playwright don't need Wallaby or its chromedriver
    if browser_run? do
      if endpoint = Bonfire.Common.Extend.maybe_module(Bonfire.Web.Endpoint),
        do: Application.put_env(:phoenix_test, :base_url, endpoint.url())
    end

    wallaby_started? =
      if browser_run? do
        try do
          if endpoint = Bonfire.Common.Extend.maybe_module(Bonfire.Web.Endpoint),
            do: Application.put_env(:wallaby, :base_url, endpoint.url())

          chromedriver_path = Bonfire.Common.Config.get([:wallaby, :chromedriver, :path])

          if chromedriver_path && File.exists?(chromedriver_path) do
            match?({:ok, _}, Application.ensure_all_started(:wallaby))
          else
            IO.puts("Note: Wallaby UI tests will not run because the chromedriver is missing")
            false
          end
        rescue
          e in RuntimeError ->
            IO.warn("Could not set up Wallaby UI tests: #{Exception.message(e)}")
            false
        end
      else
        false
      end

    # Wallaby's tests can only run where it did start, so they're left out rather than each failing on a session it can't open
    if not wallaby_started?,
      do: ExUnit.configure(exclude: [:browser | ExUnit.configuration()[:exclude] || []])

    # an included tag wins over an excluded one, so this keeps the Playwright tests when Wallaby didn't start
    if browser_run? and not wallaby_started?,
      do: ExUnit.configure(include: [:playwright | ExUnit.configuration()[:include] || []])

    IO.puts("""

    Testing shows the presence, not the absence of bugs.
     - Edsger W. Dijkstra
    """)

    with true <- System.get_env("OBSERVE") != nil,
         app when not is_nil(app) <- Bonfire.Common.Extend.maybe_module(Bonfire.Application) do
      app.observer()
    end

    # ExUnit.configuration()
    # 

    :ok
  end

  @doc """
  Runs a function and counts the database queries it made, returning `{result, count}`.

  For a test that has to pin work as batched: assert the count stays the same as the number of
  records grows, and an N+1 reintroduced later fails the test rather than only showing up as
  slowness in production.

  Counts the queries made in the calling process and in the processes it started with `Task` (those whose `$callers` include the calling process), since work the function hands to a `Task.async` is still work it caused. Queries from any other process, such as a LiveView or another test running alongside, are not counted, since telemetry handlers are global. Pass `include_tasks: false` to count the calling process only.

      {targets, queries} = count_queries(fn -> FanOut.targets(recipients, activity) end)
      assert queries == 2

      {_, own_queries} = count_queries(fn -> run() end, include_tasks: false)
  """
  def count_queries(fun, opts \\ []) when is_function(fun, 0) and is_list(opts) do
    repo = Bonfire.Common.Config.repo()
    event = repo.config()[:telemetry_prefix] ++ [:query]
    counting_for = self()
    include_tasks? = Keyword.get(opts, :include_tasks, true)
    handler_id = {__MODULE__, :count_queries, make_ref()}

    :telemetry.attach(
      handler_id,
      event,
      fn _event, _measurements, _metadata, _config ->
        if self() == counting_for or
             (include_tasks? and counting_for in List.wrap(Process.get(:"$callers"))),
           do: send(counting_for, {handler_id, :query})
      end,
      nil
    )

    try do
      result = fun.()
      {result, drain_query_count(handler_id, 0)}
    after
      :telemetry.detach(handler_id)
    end
  end

  defp drain_query_count(handler_id, count) do
    receive do
      {^handler_id, :query} -> drain_query_count(handler_id, count + 1)
    after
      0 -> count
    end
  end

  @doc """
  Runs a function with an extension (OTP app) disabled at instance level, as `Process.put([otp_app, :modularity], :disabled)` does in the calling process, and restores it afterwards, also if the function raises.

  The process's cached modularity value for that extension is cleared before and after: it is cached per process, so a value computed earlier in the test would win over the `Process.put`, and the disabled value would outlive the call.

  Only the calling process sees the extension as disabled, but whatever the function triggers in shared caches (the behaviour registry, the module maps) is built while it is disabled. That is the point: a test for a lookup that must not stay stale after the extension is enabled again.

      with_extension_disabled(:bonfire_poll, fn -> Extend.module_enabled?(Bonfire.Poll.Questions) end)
      # => false
  """
  def with_extension_disabled(otp_app, fun) when is_atom(otp_app) and is_function(fun, 0) do
    key = [otp_app, :modularity]

    Bonfire.Common.Extend.clear_modularity_cache(otp_app)
    Process.put(key, :disabled)

    try do
      fun.()
    after
      Process.delete(key)
      Bonfire.Common.Extend.clear_modularity_cache(otp_app)
    end
  end

  # setting up a test database carries on past a failed migration, so one broken migration shows as failing tests rather than no test run
  defp warn_migration_failed(version, desc, error, _stacktrace) do
    IO.warn("Migration #{version} (#{desc}) failed: #{inspect(error)}")
  end
end
