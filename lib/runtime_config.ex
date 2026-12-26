defmodule Bonfire.Common.RuntimeConfig do
  @moduledoc """
  Config and helpers for this library.

  ## Environment Variables

    * `ENCRYPTION_KEY` - the key that encrypts the secrets stored in the database, such as an API key a user pastes in (see `Bonfire.Common.Vault`). Any string, which is hashed into the key. When it is not set, `SECRET_KEY_BASE` is used. Set it to the current value of `SECRET_KEY_BASE` before changing `SECRET_KEY_BASE`, or the stored secrets cannot be read any more. With neither set, secrets cannot be stored.
    * `ENCRYPTION_OLD_KEYS` - the keys that `ENCRYPTION_KEY` replaced, separated by commas, so secrets written with them can still be read. New secrets are written with `ENCRYPTION_KEY`.

  Either can instead be given as a file path in `<NAME>_FILE`.
  """

  import Untangle
  require Bonfire.Common.Config
  use Bonfire.Common.Localise

  @behaviour Bonfire.Common.ConfigModule
  def config_module, do: true

  @yes? ~w(true yes 1)
  @no? ~w(false no none 0)

  # The RAM in MB that the Cachex store caps are sized from, or nil to keep today's caps.
  # TODO: the source of the RAM is not decided yet (`AVAILABLE_RAM_MB` is Postgres's own limit in the deploy recipe and is not set in the app container), so the caps stay at today's values until it is.
  defp cache_ram_mb, do: nil

  def config do
    import Config

    config :bonfire_common,
      root_path: File.cwd!()

    # One-shot startup tasks, run once per boot (after instance Settings are loaded into Config) by `Bonfire.Common.StartupTasks`. Keyword list so any extension can register its own task module (deep-merges across `config` declarations; set a module to `false` to unregister).
    config :bonfire_common, Bonfire.Common.StartupTasks,
      run: [
        id_cutoffs: Bonfire.Common.Settings.IdCutoffs,
        metadata_endpoint_check: Bonfire.Common.HTTP.MetadataEndpointCheck
      ]

    # How big an uploaded zip for an import may be, checked by `Bonfire.Common.Import.Zip` before anything is extracted: the total uncompressed size (`IMPORT_ARCHIVE_LIMIT`, in MB) and the number of files in it.
    config :bonfire_common, Bonfire.Common.Import,
      max_archive_size:
        (System.get_env("IMPORT_ARCHIVE_LIMIT", "5000") |> String.to_integer()) * 1_000_000,
      max_archive_entries:
        System.get_env("IMPORT_ARCHIVE_MAX_ENTRIES", "100000") |> String.to_integer()

    # Entry caps of the Cachex stores, fixed at boot (they are given to the cache hooks as the stores start, and activity_pub starts before the app, so they are worked out here). `BONFIRE_CACHE_MAX_ENTRIES` sets the `:bonfire_cache` cap by hand.
    cache_caps = Bonfire.Common.Cache.caps_for_ram(cache_ram_mb())

    cache_max_entries =
      case Integer.parse(System.get_env("BONFIRE_CACHE_MAX_ENTRIES", "")) do
        {max, _} when max > 0 -> max
        _ -> cache_caps[:bonfire_cache]
      end

    # a store with no cap (the tunables are missing from the config) is left unset, so each store keeps its own default instead of getting `nil`
    cache_limits =
      Enum.reject(
        [
          cache_max_entries: cache_max_entries,
          actor_cache_limit: cache_caps[:ap_actor_cache],
          object_cache_limit: cache_caps[:ap_object_cache],
          host_cache_limit: cache_caps[:ap_host_cache],
          context_cache_limit: cache_caps[:ap_context_cache]
        ],
        fn {_key, cap} -> is_nil(cap) end
      )

    config :bonfire, Keyword.take(cache_limits, [:cache_max_entries])
    config :activity_pub, Keyword.delete(cache_limits, :cache_max_entries)

    test_instance = System.get_env("TEST_INSTANCE")

    # Which database a test run gets. The invariant: an UNSANDBOXED run must never share a database with a sandboxed one. Unsandboxed runs COMMIT, so anything they leave behind stays visible to every later sandboxed test, surfacing as failures that are perfectly reproducible and look exactly like code bugs (see the `sql_sandbox` condition in `config/test.exs`: the sandbox is on only when NEITHER var is set).
    # `TEST_INSTANCE` already gets its own DB via the suffix below; `PHX_SERVER` (live-federation, browser/UI tests, a test-env dev server) did not, and so was the one that could poison plain runs.
    test_db_suffix =
      test_instance ||
        if(System.get_env("PHX_SERVER") in @yes?, do: "server")

    repo_app =
      Bonfire.Common.Config.get(:umbrella_otp_app) || Bonfire.Common.Config.get(:otp_app) ||
        :bonfire_common

    repos =
      if Code.ensure_loaded?(Beacon.Repo),
        do: [Bonfire.Common.Repo, Beacon.Repo],
        else: [Bonfire.Common.Repo]

    repos =
      if test_instance in @yes?,
        do: repos ++ [Bonfire.Common.TestInstanceRepo],
        else: repos

    db_url =
      Bonfire.Common.EnvSecrets.env_or_file("DATABASE_URL") ||
        Bonfire.Common.EnvSecrets.env_or_file("CLOUDRON_POSTGRESQL_URL")

    pg_username =
      System.get_env("POSTGRES_USER") ||
        System.get_env("CLOUDRON_POSTGRESQL_USERNAME", "postgres")

    pg_host =
      System.get_env("POSTGRES_HOST") ||
        System.get_env("CLOUDRON_POSTGRESQL_HOST", "localhost")

    pg_pw =
      Bonfire.Common.EnvSecrets.env_or_file("POSTGRES_PASSWORD") ||
        Bonfire.Common.EnvSecrets.env_or_file("CLOUDRON_POSTGRESQL_PASSWORD")

    db_url || pg_pw ||
      System.get_env("MIX_QUIET") ||
      error("""
      Environment variables for database are missing.
      For example: DATABASE_URL=ecto://USER:PASS@HOST/DATABASE
      You can also set POSTGRES_PASSWORD (required),
      and POSTGRES_USER (default: postgres) and POSTGRES_HOST (default: localhost)
      """)

    maybe_repo_ipv6 = if System.get_env("ECTO_IPV6") in @yes?, do: [:inet6], else: []

    repo_connection_config =
      if db_url do
        [
          url: db_url,
          socket_options: maybe_repo_ipv6
        ]
      else
        [
          username: pg_username,
          password: pg_pw || "postgres",
          hostname: pg_host,
          socket_options: maybe_repo_ipv6
        ]
      end

    database =
      case config_env() do
        :test ->
          "bonfire_test_#{test_db_suffix}_#{System.get_env("MIX_TEST_PARTITION") || 0}"

        :dev ->
          System.get_env("POSTGRES_DB", "bonfire_dev")

        _ ->
          System.get_env("POSTGRES_DB") || System.get_env("CLOUDRON_POSTGRESQL_DATABASE") ||
            "bonfire"
      end

    pool_size =
      case System.get_env("POOL_SIZE") do
        pool when is_binary(pool) and pool not in ["", "0"] ->
          String.to_integer(pool)

        # Default to twice the number of CPU cores, with minimum safe sizes.
        # Minimum pool size should account for:
        # - Oban workers (~18 by default for federation queues)
        # - Web requests (varies)
        # - LiveView connections (varies)
        _ ->
          base_size = System.schedulers_online() * 2
          min_safe_size = 25
          if config_env() == :test, do: max(base_size, 20), else: max(base_size, min_safe_size)
      end

    if System.get_env("DB_ADAPTER") == "yugabyte" do
      # YugabyteDB table locks are experimental (off by default) but advisory locks are on, and non-concurrent indexes select the advisory migration lock below
      System.put_env("DB_MIGRATE_INDEXES_CONCURRENTLY", "false")
    end

    migration_lock =
      if System.get_env("DB_MIGRATION_LOCKS") in @no? do
        System.put_env("DB_MIGRATE_INDEXES_CONCURRENTLY", "false")
        false
      else
        # use lighter advisory locks for migrations, allowing concurrent indexing?
        if System.get_env("DB_MIGRATE_INDEXES_CONCURRENTLY") in @no?,
          do: :pg_advisory_lock,
          else: :table_lock
      end

    IO.puts(
      "Note: Starting database connection pool of #{pool_size} with #{migration_lock} migration lock for #{database}"
    )

    config repo_app, ecto_repos: repos
    config :paginator, ecto_repos: repos
    config :activity_pub, ecto_repos: repos

    config repo_app, Bonfire.Common.Repo, repo_connection_config
    config repo_app, Bonfire.Common.TestInstanceRepo, repo_connection_config

    config repo_app, Bonfire.Common.Repo, database: database
    config :paginator, Paginator.Repo, database: database

    config repo_app, Bonfire.Common.Repo, migration_lock: migration_lock
    config repo_app, Bonfire.Common.TestInstanceRepo, migration_lock: migration_lock

    config repo_app, Bonfire.Common.Repo, pool_size: pool_size
    config repo_app, Bonfire.Common.TestInstanceRepo, pool_size: pool_size
    config :paginator, Paginator.Repo, pool_size: pool_size

    # only when Beacon is in the build, as for `repos` above
    if Code.ensure_loaded?(Beacon.Repo) do
      config :beacon, Beacon.Repo, repo_connection_config
      config :beacon, Beacon.Repo, database: database
      config :beacon, Beacon.Repo, pool_size: pool_size
    end

    repo_path = System.get_env("DB_REPO_PATH", "priv/repo")
    config repo_app, Bonfire.Common.Repo, priv: repo_path
    config repo_app, Bonfire.Common.Repo, priv: repo_path
    config repo_app, Bonfire.Common.TestInstanceRepo, priv: repo_path

    config :ecto_sparkles,
      slow_query_ms: String.to_integer(System.get_env("DB_SLOW_QUERY_MS", "100")),
      queries_log_level: String.to_atom(System.get_env("DB_QUERIES_LOG_LEVEL", "debug"))

    if config_env() == :test do
      # Configure your test database
      # db = "bonfire_test#{System.get_env("MIX_TEST_PARTITION") || 0}"
      #
      # The MIX_TEST_PARTITION environment variable can be used
      # to provide built-in test partitioning in CI environment.
      # Run `mix help test` for more information.
      config repo_app, Bonfire.Common.Repo,
        pool: Ecto.Adapters.SQL.Sandbox,
        # show_sensitive_data_on_connection_error: true,
        # database: db,
        slow_query_ms: 500,
        queue_target: 5_000,
        queue_interval: 2_000,
        timeout: 50_000,
        connect_timeout: 10_000,
        ownership_timeout: 100_000,
        # Increase pool size for CI to handle concurrent tests - force minimum of 20 for tests
        pool_size: max(pool_size, 20),
        log: false,
        stacktrace: true

      config :paginator, Paginator.Repo,
        pool: Ecto.Adapters.SQL.Sandbox,
        username: pg_username,
        password: pg_pw,
        hostname: pg_host
    end

    # only if the `sql` dep is part of this build, to avoid warnings about configuring an app that is not available
    if :code.lib_dir(:sql) != {:error, :bad_name} do
      config :sql,
        pools: [
          default: %{
            username: pg_username,
            password: pg_pw,
            hostname: pg_host,
            database: database,
            adapter: SQL.Adapters.Postgres,
            repo: Bonfire.Common.Repo,
            ssl: false
          }
        ]
    end

    config :bonfire, :http,
      proxy_url: System.get_env("HTTP_PROXY_URL"),
      adapter_options: [
        ssl_options: [
          verify: :verify_peer,
          # Workaround for remote server certificate chain issues
          # partial_chain: &:hackney_connect.partial_chain/1,
          # Some servers don't support TLS v1.3 yet so we disable it for compatibility
          versions: [:tlsv1, :"tlsv1.1", :"tlsv1.2"]
        ]
      ]

    # How the HTTP clients that refuse private addresses resolve a host (see `Bonfire.Common.HTTP.SSRF.resolve/4`). Tests have their own resolver, as the hosts they mock don't exist.
    if config_env() != :test do
      for app <- [:activity_pub, :bonfire_common, :faviconic, :unfurl] do
        config app, :ssrf, resolver: &Bonfire.Common.HTTP.SSRF.resolve/3
      end
    end

    config :bonfire_common, Bonfire.Common.Localise.Cldr, locales: :all

    config :bonfire_common, Bonfire.Common.AntiSpam.Akismet,
      api_key: Bonfire.Common.EnvSecrets.env_or_file("AKISMET_API_KEY")

    # Oban throughput presets (#1638) — admin-switchable multipliers over the configured queue sizes.
    # `:default` (the env baseline) and `:custom` (per-queue overrides) are built-in; the rest scale
    # every managed queue's limit by their factor. `cards` is the per-preset UI metadata (here, since
    # this module has `l()` for i18n, unlike `config/runtime.exs`).
    config :bonfire_common, Bonfire.Common.ObanPresets,
      preset_names: [:eco, :default, :turbo, :custom],
      multipliers: [eco: 0.5, turbo: 2.0],
      cards: [
        eco: [
          icon: "ph:leaf-duotone",
          name: l("Eco"),
          description:
            l(
              "Gentler on the server (half the default concurrency). Good for small or shared hosting."
            )
        ],
        default: [
          icon: "ph:gauge-duotone",
          name: l("Default"),
          description: l("As configured by server admins, your app flavour, or developers.")
        ],
        turbo: [
          icon: "ph:rocket-launch-duotone",
          name: l("Turbo"),
          description:
            l("Double the concurrency for faster federation and such on capable servers.")
        ],
        custom: [
          icon: "ph:sliders-horizontal-duotone",
          name: l("Custom"),
          description: l("Fine-tune individual queue concurrency.")
        ]
      ],
      # Human labels for known queues (advanced editor rows; unknown queues fall back to the
      # technical name, which always shows in the row tooltip)
      queue_labels: [
        federator_incoming: l("Incoming activities"),
        federator_incoming_unverified: l("Incoming activities (unverified)"),
        federator_incoming_mentions: l("Incoming mentions & messages"),
        federator_incoming_follows: l("Incoming follows"),
        federator_outgoing: l("Outgoing deliveries"),
        remote_fetcher: l("Fetching remote content"),
        remote_media: l("Fetching remote files"),
        import: l("Data Imports"),
        deletion: l("Data Deletions"),
        database_prune: l("Database pruning"),
        static_generator: l("Static page generation"),
        fetch_open_science: l("Open science sync"),
        ghost_webhooks: l("Ghost webhooks"),
        search_index: l("Search indexing")
      ],
      # Quick per-group boost toggles (Layer 2): toggling one runs that group of federation queues
      # at double concurrency (the `turbo` level), on top of whatever preset is active.
      groups: [
        interactions: [
          name: l("Mentions & follows"),
          description: l("Keep incoming messages, mentions and follow requests snappy."),
          queues: [:federator_incoming_mentions, :federator_incoming_follows]
        ],
        incoming: [
          name: l("Incoming"),
          description: l("See remote activities appear faster in feeds."),
          queues: [:federator_incoming]
        ],
        outgoing: [
          name: l("Outgoing delivery"),
          description: l("Sending local activities out to the fediverse."),
          queues: [:federator_outgoing]
        ]
      ]

    # Instance performance tuning (calm-empowerment over the Postgres layer; see
    # `Bonfire.Common.Settings.Calm.InstanceTuning`).
    # Presets/toggles are TRANSFORMS over the boot baseline (a pg_settings snapshot) — boot config
    # stays the single source of truth; values are typed + clamped, applied via whitelisted
    # ALTER SYSTEM + pg_reload_conf. NOTE bounds/tiers are in each GUC's base unit (work_mem: kB).
    # Enum-typed GUCs (wal_compression, default_toast_compression) await an :enum knob type.
    config :bonfire_common, Bonfire.Common.Settings.Calm.InstanceTuning,
      preset_names: [:eco, :default, :turbo, :custom],
      cards: [
        eco: [
          icon: "ph:leaf-duotone",
          name: l("Eco"),
          description: l("Leave headroom for other services sharing this machine.")
        ],
        default: [
          icon: "ph:gauge-duotone",
          name: l("Default"),
          description: l("The default configuration.")
        ],
        turbo: [
          icon: "ph:rocket-launch-duotone",
          name: l("Turbo"),
          description: l("This machine is for Bonfire: favor speed.")
        ],
        custom: [
          icon: "ph:sliders-horizontal-duotone",
          name: l("Custom"),
          description: l("Manually adjust individual settings.")
        ]
      ],
      # Level 1: per-knob transforms over the baseline (only deviations listed)
      presets: [
        eco: [
          work_mem: {:scale, 0.5},
          maintenance_work_mem: {:scale, 0.5},
          log_min_duration_statement: {:set, 5_000},
          lv_hibernate_after: {:set, 3_000},
          app_log_level: {:set, :warning}
        ],
        turbo: [
          work_mem: {:scale, 2.0},
          maintenance_work_mem: {:scale, 2.0},
          autovacuum_vacuum_cost_limit: {:set, 2_000},
          autovacuum_vacuum_cost_delay: {:set, 2.0},
          track_io_timing: {:set, "on"},
          log_min_duration_statement: {:set, 2_000},
          lv_hibernate_after: {:set, 15_000}
        ]
      ],
      # Level 2: outcome-named override toggles (each bundles a few knob transforms)
      groups: [
        faster_feeds: [
          name: l("Faster feeds & threads"),
          description: l("Give queries more memory to sort with."),
          knobs: [work_mem: {:step, 1}, log_temp_files: {:set, 0}]
        ],
        lean_database: [
          name: l("Keep the database lean"),
          description:
            l("Clean up more aggressively (good for busy or bulk-importing instances)."),
          knobs: [
            autovacuum_vacuum_cost_limit: {:set, 2_000},
            autovacuum_vacuum_insert_scale_factor: {:set, 0.02},
            autovacuum_naptime: {:set, 30}
          ]
        ],
        diagnostics: [
          name: l("Deep diagnostics"),
          description:
            l(
              "Log slow queries and I/O details (small overhead, enable when things feel slow and you want to investigate)."
            ),
          knobs: [
            log_min_duration_statement: {:set, 2_000},
            track_io_timing: {:set, "on"},
            log_lock_waits: {:set, "on"},
            n_plus_1_detect: {:set, "on"}
          ]
        ],
        quiet_logs: [
          name: l("Quiet logs"),
          description: l("Only log warnings, errors, and unusually slow things."),
          knobs: [
            log_min_duration_statement: {:set, -1},
            log_autovacuum_min_duration: {:set, 10_000},
            app_log_level: {:set, :warning}
          ]
        ]
      ],
      # Level 3: the knob registry (context :user/:sighup = live on reload; :postmaster would need
      # a restart badge — none included yet). `unit:` is the HUMAN unit all our numbers use
      # (bounds/tiers/presets/UI); the applier emits pg unit-suffixed literals and converts the
      # pg-native units back on baseline read. `name:` is the admin-facing label (the technical
      # GUC name shows in a tooltip).
      knob_registry: [
        work_mem: [
          name: l("Query working memory"),
          layer: :postgres,
          context: :user,
          type: :int,
          unit: "MB",
          bounds: {4, 2_048},
          tiers: [16, 32, 64, 128, 256],
          # admin overrides stored as % of the tuner's baseline (slider UI) — recomputes on resize
          relative: true
        ],
        maintenance_work_mem: [
          name: l("Maintenance memory"),
          layer: :postgres,
          context: :user,
          type: :int,
          unit: "MB",
          bounds: {16, 4_096},
          relative: true
        ],
        effective_cache_size: [
          name: l("Assumed OS cache size (query planner)"),
          layer: :postgres,
          context: :user,
          type: :int,
          unit: "MB",
          bounds: {256, 65_536},
          relative: true
        ],
        effective_io_concurrency: [
          name: l("Concurrent disk reads"),
          layer: :postgres,
          context: :user,
          type: :int,
          bounds: {0, 512}
        ],
        max_parallel_workers_per_gather: [
          name: l("Parallel workers per query"),
          layer: :postgres,
          context: :user,
          type: :int,
          bounds: {0, 16},
          # CPU-scaled by the tuner → admin overrides stored as % of baseline
          relative: true
        ],
        max_parallel_workers: [
          name: l("Parallel workers (total)"),
          layer: :postgres,
          context: :sighup,
          type: :int,
          bounds: {0, 64},
          relative: true
        ],
        max_parallel_maintenance_workers: [
          name: l("Parallel maintenance workers"),
          layer: :postgres,
          context: :user,
          type: :int,
          bounds: {0, 16},
          relative: true
        ],
        default_statistics_target: [
          name: l("Planner statistics detail"),
          layer: :postgres,
          context: :user,
          type: :int,
          bounds: {10, 10_000}
        ],
        random_page_cost: [
          name: l("Random read cost (query planner)"),
          layer: :postgres,
          context: :user,
          type: :real
        ],
        jit: [name: l("JIT query compilation"), layer: :postgres, context: :user, type: :bool],
        track_io_timing: [
          name: l("Track I/O timing"),
          layer: :postgres,
          context: :user,
          type: :bool
        ],
        log_min_duration_statement: [
          name: l("Log queries slower than"),
          layer: :postgres,
          context: :user,
          type: :int,
          unit: "ms",
          bounds: {-1, 3_600_000},
          sentinels: %{-1 => l("disabled"), 0 => l("log everything")},
          # curated choices render as a labeled select — no bare -1/0 magic numbers in the UI
          choices: [
            {-1, l("disabled")},
            {100, "100 ms"},
            {500, "500 ms"},
            {1_000, "1 s"},
            {2_000, "2 s"},
            {5_000, "5 s"},
            {30_000, "30 s"}
          ]
        ],
        log_temp_files: [
          name: l("Log temp files larger than"),
          layer: :postgres,
          context: :user,
          type: :int,
          unit: "MB",
          bounds: {-1, 1_024},
          sentinels: %{-1 => l("disabled"), 0 => l("log all")},
          choices: [
            {-1, l("disabled")},
            {0, l("log all")},
            {8, "8 MB"},
            {64, "64 MB"},
            {256, "256 MB"}
          ]
        ],
        log_lock_waits: [
          name: l("Log lock waits"),
          layer: :postgres,
          context: :user,
          type: :bool
        ],
        autovacuum_vacuum_scale_factor: [
          name: l("Vacuum when dead rows exceed (fraction)"),
          layer: :postgres,
          context: :sighup,
          type: :real
        ],
        autovacuum_vacuum_insert_scale_factor: [
          name: l("Vacuum after inserts exceed (fraction)"),
          layer: :postgres,
          context: :sighup,
          type: :real
        ],
        autovacuum_analyze_scale_factor: [
          name: l("Refresh statistics when changes exceed (fraction)"),
          layer: :postgres,
          context: :sighup,
          type: :real
        ],
        autovacuum_vacuum_cost_limit: [
          name: l("Cleanup work per round"),
          layer: :postgres,
          context: :sighup,
          type: :int,
          bounds: {-1, 10_000},
          sentinels: %{-1 => l("use the global vacuum limit")},
          choices: [
            {-1, l("use the global vacuum limit")},
            {200, l("gentle (200)")},
            {1_000, l("steady (1000)")},
            {2_000, l("brisk (2000)")},
            {5_000, l("aggressive (5000)")}
          ]
        ],
        autovacuum_vacuum_cost_delay: [
          name: l("Cleanup pause between rounds"),
          layer: :postgres,
          context: :sighup,
          type: :real,
          unit: "ms"
        ],
        autovacuum_naptime: [
          name: l("Time between cleanup checks"),
          layer: :postgres,
          context: :sighup,
          type: :int,
          unit: "s",
          bounds: {1, 86_400}
        ],
        log_checkpoints: [
          name: l("Log checkpoints"),
          layer: :postgres,
          context: :sighup,
          type: :bool
        ],
        log_autovacuum_min_duration: [
          name: l("Log cleanups slower than"),
          layer: :postgres,
          context: :sighup,
          type: :int,
          unit: "ms",
          bounds: {-1, 3_600_000},
          sentinels: %{-1 => l("disabled"), 0 => l("log all")},
          choices: [
            {-1, l("disabled")},
            {0, l("log all")},
            {1_000, "1 s"},
            {10_000, "10 s"},
            {60_000, "1 min"}
          ]
        ],
        # ── Elixir layer (live via Logger.configure / app env read at call time) ──
        app_log_level: [
          name: l("App log level"),
          layer: :elixir,
          type: :enum,
          values: [:debug, :info, :warning, :error]
        ],
        ecto_slow_query_ms: [
          name: l("Log queries slower than (app-side)"),
          layer: :elixir,
          type: :int,
          unit: "ms",
          bounds: {50, 60_000}
        ],
        ecto_queries_log_level: [
          name: l("Query log level"),
          layer: :elixir,
          type: :enum,
          values: [:debug, :info, :warning]
        ],
        n_plus_1_detect: [
          name: l("Detect repeated queries (N+1)"),
          layer: :elixir,
          type: :bool
        ],
        # ── Overload shedding (`Bonfire.Common.Overload` reads these live, per tick) ──
        overload_mode: [
          name: l("Overload protection"),
          layer: :elixir,
          type: :enum,
          values: [:monitor, :enforce, :off]
        ],
        overload_run_queue_soft_multiplier: [
          name: l("Overload: soft threshold (× CPU cores)"),
          layer: :elixir,
          bounds: {1, 64}
        ],
        overload_run_queue_hard_multiplier: [
          name: l("Overload: hard threshold (× CPU cores)"),
          layer: :elixir,
          bounds: {2, 128}
        ],
        overload_up_ticks: [
          name: l("Overload: ticks to escalate"),
          layer: :elixir,
          bounds: {1, 30}
        ],
        overload_down_ticks: [
          name: l("Overload: clear ticks to relax"),
          layer: :elixir,
          bounds: {3, 120}
        ],
        overload_cooldown_ms: [
          name: l("Overload: cooldown after hard"),
          layer: :elixir,
          unit: "ms",
          bounds: {0, 600_000}
        ],
        overload_retry_base_s: [
          name: l("Overload: minimum retry delay"),
          layer: :elixir,
          unit: "s",
          bounds: {5, 120}
        ],
        overload_retry_max_s: [
          name: l("Overload: maximum retry delay"),
          layer: :elixir,
          unit: "s",
          bounds: {30, 600}
        ],
        overload_escalation_signal: [
          name: l("Overload: escalation signal"),
          layer: :elixir,
          type: :enum,
          # :run_queue = backlog only (observe-first); :confirmed = backlog AND real scheduling delay
          values: [:run_queue, :confirmed]
        ],
        overload_sched_delay_confirm_us: [
          name: l("Overload: scheduling delay to confirm (µs)"),
          layer: :elixir,
          unit: "µs",
          bounds: {1_000, 1_000_000}
        ],
        # ── boot-time env knobs: displayed read-only with their env-var hint ──
        pool_size: [
          name: l("Database pool size"),
          layer: :elixir,
          read_only: true,
          env: "POOL_SIZE",
          repo_key: :pool_size
        ],
        # The cap is on the number of entries of the main cache store, fixed at boot: increase it for instances with more users (at least the number of users x 2 + 1). Cachex caps by count, not memory, so big entries use more memory (see `Bonfire.Common.Cache.caps_for_ram/2`). The row shows the cap in effect (`config_key`).
        cache_max_entries: [
          name: l("Cache size"),
          layer: :elixir,
          read_only: true,
          env: "BONFIRE_CACHE_MAX_ENTRIES",
          config_key: :cache_max_entries,
          unit: l("entries"),
          display_default: "2500"
        ],
        db_query_timeout: [
          name: l("Query timeout"),
          layer: :elixir,
          read_only: true,
          env: "DB_QUERY_TIMEOUT",
          unit: "ms",
          repo_key: :timeout
        ],
        db_connect_timeout: [
          name: l("Database connect timeout"),
          layer: :elixir,
          read_only: true,
          env: "DB_CONNECT_TIMEOUT",
          unit: "ms",
          repo_key: :connect_timeout
        ],

        # LIVE: LV reads endpoint.config(:live_view)[:hibernate_after] from mutable ETS per mount
        # (verified in deps 2026-07-05) — new mounts pick changes up instantly, no restart
        lv_hibernate_after: [
          name: l("LiveView hibernation delay"),
          layer: :elixir,
          type: :int,
          unit: "ms",
          bounds: {1_000, 120_000},
          tiers: [3_000, 7_000, 15_000, 30_000]
        ],
        finch_connect_timeout: [
          name: l("Outbound HTTP connect timeout"),
          layer: :elixir,
          read_only: true,
          env: "FINCH_CONNECT_TIMEOUT",
          unit: "ms",
          display_default: "5000"
        ],
        # ── deploy-side Postgres tuner inputs (read by postgres-tune.sh at DB CONTAINER start —
        # the app can only display them, and only if the deploy compose passes them to the app
        # service too; changing them = edit deploy env + restart the db service) ──
        available_ram_mb: [
          name: l("RAM allotted to services (deploy)"),
          layer: :elixir,
          read_only: true,
          env: "AVAILABLE_RAM_MB",
          unit: "MB"
        ],
        pg_ram_percent: [
          name: l("Share of RAM for the database (deploy)"),
          layer: :elixir,
          read_only: true,
          env: "PG_RAM_PERCENT",
          unit: "%"
        ],
        cpu_count: [
          name: l("CPU cores assumed by the DB tuner (deploy)"),
          layer: :elixir,
          read_only: true,
          env: "CPU_COUNT"
        ],
        pg_db_type: [
          name: l("Database workload profile (deploy)"),
          layer: :elixir,
          read_only: true,
          env: "PG_DB_TYPE",
          display_default: "mixed"
        ],
        disk_storage_type: [
          name: l("Database disk type (deploy)"),
          layer: :elixir,
          read_only: true,
          env: "DISK_STORAGE_TYPE",
          display_default: "ssd"
        ],
        pg_max_connections: [
          name: l("Max database connections (deploy)"),
          layer: :elixir,
          read_only: true,
          env: "PG_MAX_CONNECTIONS",
          display_default: "100"
        ]
      ]
  end

  @doc """
  Tags that skip a test in CI only: `@tag Bonfire.Common.RuntimeConfig.skip_in_ci("why")`.

  In CI it's ExUnit's own `skip:` tag, which still applies when the run filters by `--only` (an include filter wins over every exclude filter, so an exclude-based `:skip_ci` tag would not, see `ExUnit.Filters.eval/4`). Outside CI it's no tag at all rather than `skip: false`, since an `--exclude skip` filter matches any test that has the key, whatever its value.
  """
  def skip_in_ci(reason \\ "test skipped in CI"),
    do: if(System.get_env("CI") in @yes?, do: [skip: reason], else: [])

  def skip_test_tags(extras \\ []) do
    chromedriver_path = Bonfire.Common.Config.get([:wallaby, :chromedriver, :path])

    # TODO: less ugly
    # :fixme
    skip =
      extras ++
        [
          :skip,
          :todo,
          :benchmark,
          :live_federation,
          :live_fasp,
          :test_instance,
          :rate_limit,
          :masto_clients
        ]

    # skip two-instances-required federation tests
    skip =
      if System.get_env("TEST_INSTANCE") == "yes",
        do: skip,
        else: [:test_instance] ++ skip

    # skip tests that need a database without PostGIS (run them with `just test-without-postgis`)
    skip =
      if System.get_env("TEST_WITHOUT_POSTGIS") == "yes",
        do: skip,
        else: [:without_postgis] ++ skip

    ci? = System.get_env("CI") in @yes?
    # tests to skip in CI env
    skip = if ci?, do: [:skip_ci] ++ skip, else: skip

    skip = if System.get_env("TEST_WITH_MNEME") == "no", do: [:mneme] ++ skip, else: skip

    # skip tests that need network access or live services, unless explicitly requested
    skip =
      if System.get_env("RUN_INTEGRATION_TESTS") == "true",
        do: skip,
        else: [:integration] ++ skip

    # skip end-to-end-encryption tests when the extension providing it isn't in this build (e.g. the ActivityPub lib's `mls:messages` actor advertisement, which the adapter only emits with it)
    skip =
      if Code.ensure_loaded?(Bonfire.Encrypt),
        do: skip,
        else: [:e2ee] ++ skip

    # skip tests that use Bypass when it isn't in this build (it's only added with TEST_WITH_BYPASS, because it needs Ranch 1 and Cowboy)
    skip =
      if Code.ensure_loaded?(Bypass),
        do: skip,
        else: [:bypass] ++ skip

    # skip tests that need FASP when the extensions providing it aren't in this build (e.g. the community flavour)
    skip =
      if Code.ensure_loaded?(Fasp.Peer) and Code.ensure_loaded?(Bonfire.Fasp),
        do: skip,
        else: [:fasp] ++ skip

    # skip tests that depend on behaviour only the Image library gives (reading or editing an image with it) when it isn't in this build (e.g. the community flavour)
    skip =
      if Code.ensure_loaded?(Image),
        do: skip,
        else: [:image_lib] ++ skip

    # skip tests that need some image tool (the Image library, libvips or ImageMagick) to resize or read the size of an image, when this machine has none. Found as the upload code finds them, through bonfire_files (called at runtime, as it may not be in this build)
    # TODO: the tests that force one tool (the `vipsthumbnail` and `webpmux` branches in bonfire_files' animated_emoji_upload_test and images_test) carry this tag, so on a machine with some tools but not that one they fail instead of being skipped: give each its own check of that tool, as the `convert` ones have
    skip =
      if Enum.any?(
           [Image, "vipsthumbnail", "vipsheader", "convert", "magick", "identify"],
           fn tool ->
             Bonfire.Common.Utils.maybe_apply(
               Bonfire.Files.MediaEdit,
               :choose_executable,
               [:image_tool, tool],
               fallback_return: nil,
               no_argument_rescue: true
             )
           end
         ),
         do: skip,
         else: [:image_tool] ++ skip

    # skip browser automation tests in CI
    skip =
      if ci? || is_nil(chromedriver_path),
        do: [:browser] ++ skip,
        else: skip

    debug(skip, "Skipping tests tagged with")
  end

  def test_formatters(extra) do
    extra ++ test_formatters()
  end

  def test_formatters do
    [
      Bonfire.Common.TestSummary,
      ExUnit.CLIFormatter,
      ExUnitNotifier
      # ExUnitSummary.Formatter
      # Bonfire.UI.Kanban.TestDrivenCoordination
    ]
  end
end
