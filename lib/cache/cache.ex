defmodule Bonfire.Common.Cache do
  @moduledoc """
  Helpers for caching data and operations.

  This module provides functions to efficiently cache values and function results, with automatic expiration. Use it to avoid repeating expensive operations.

  """

  use Untangle
  use Arrows
  alias Bonfire.Common.Utils
  alias Bonfire.Common.Cache.Backend, as: CacheBackend
  use Bonfire.Common.Config

  # 6 hours
  @default_cache_ttl 1_000 * 60 * 60 * 6
  # 5 min
  @error_cache_ttl 1_000 * 60 * 5

  @default_store :bonfire_cache
  @default_backend Cachex

  # TODO: explore using Decorator lib to support decorating functions to cache them
  # use Decorator.Define, cache: 0
  # def cache(fn_body, context) do
  # end

  @doc """
  Stores a value in the cache with the given key and options.

  ## Options
    * `:cache_backend` - The cache backend module to use (defaults to `Cachex`)
    * `:cache_store` - The Cachex store atom (defaults to #{inspect(@default_store)}; ignored for Nebulex backends)
    * `:expire` - Time in milliseconds until the cache entry expires (defaults to #{@default_cache_ttl}ms meaning 6 hours); pass `expire: nil` for an entry that never expires

  ## Examples

      iex> Bonfire.Common.Cache.put("my_key", "my_value", async: false)
      "my_value"
      iex> Bonfire.Common.Cache.get("my_key")
      {:ok, "my_value"}

      iex> Bonfire.Common.Cache.put("expires_soon", "temporary", expire: 1000)
      "temporary"
  """
  def put(key, value, opts \\ []) do
    CacheBackend.put(
      opts[:cache_backend] || @default_backend,
      key,
      value,
      Keyword.put_new(opts, :expire, @default_cache_ttl)
    )

    value
  end

  @doc """
  Retrieves a value from the cache with the given key.

  Returns `{:ok, value}` if the key exists, `{:ok, nil}` if the key does not exist, or `{:error, reason}` if there was an error.

  ## Options
    * `:cache_backend` - The cache backend module to use (defaults to `Cachex`)
    * `:cache_store` - The Cachex store atom (defaults to #{inspect(@default_store)}; ignored for Nebulex backends)

  ## Examples

      iex> Bonfire.Common.Cache.put("fetch_me", "hello", async: false)
      iex> Bonfire.Common.Cache.get("fetch_me")
      {:ok, "hello"}
      
      iex> Bonfire.Common.Cache.get("non_existent_key")
      {:ok, nil}
  """
  def get(key, opts \\ []),
    do: CacheBackend.get(opts[:cache_backend] || @default_backend, key, opts)

  @doc """
  Retrieves several values from the cache in one call.

  Returns a map of the keys that hold a value to their values; keys that are missing (or hold `nil`) are left out. An empty list returns an empty map.

  ## Options
    * `:cache_backend` - The cache backend module to use (defaults to `Cachex`)
    * `:cache_store` - The Cachex store atom (defaults to #{inspect(@default_store)}; ignored for Nebulex backends)

  ## Examples

      iex> Bonfire.Common.Cache.put("many_a", 1, async: false)
      iex> Bonfire.Common.Cache.get_many(["many_a", "many_missing"])
      %{"many_a" => 1}

      iex> Bonfire.Common.Cache.get_many([])
      %{}
  """
  def get_many(keys, opts \\ [])
  def get_many([], _opts), do: %{}

  def get_many(keys, opts) when is_list(keys),
    do: CacheBackend.get_many(opts[:cache_backend] || @default_backend, keys, opts)

  @doc """
  Retrieves a value from the cache with the given key and unwraps the result.

  Returns the value if the key exists or nil if it doesn't exist or there was an error.

  ## Options
    * `:cache_backend` - The cache backend module to use (defaults to `Cachex`)
    * `:cache_store` - The Cachex store atom (defaults to #{inspect(@default_store)}; ignored for Nebulex backends)

  ## Examples

      iex> Bonfire.Common.Cache.put("my_key", "my_value", async: false)
      iex> Bonfire.Common.Cache.get!("my_key")
      "my_value"
      
      iex> Bonfire.Common.Cache.get!("missing_key")
      nil
  """
  def get!(key, opts \\ []) do
    case get(key, opts) do
      {:ok, val} ->
        val

      {:error, e} ->
        case opts[:on_error] do
          :error -> error(e)
          nil -> opts[:default]
          other -> other
        end

      _ ->
        opts[:default]
    end
  end

  @doc """
  Removes the entry associated with a key from the cache.

  ## Options
    * `:cache_backend` - The cache backend module to use (defaults to `Cachex`)
    * `:cache_store` - The Cachex store atom (defaults to #{inspect(@default_store)}; ignored for Nebulex backends)

  ## Examples

      iex> Bonfire.Common.Cache.put("delete_me", "value", async: false)
      iex> Bonfire.Common.Cache.remove("delete_me")
      iex> Bonfire.Common.Cache.get!("delete_me")
      nil
  """
  def remove(key, opts \\ []) do
    CacheBackend.delete(opts[:cache_backend] || @default_backend, key, opts)
    # ~> debug("Removed from cache: #{inspect key}")
  end

  @doc """
  Clears all entries from the cache.

  ## Options
    * `:cache_backend` - The cache backend module to use (defaults to `Cachex`)
    * `:cache_store` - The Cachex store atom (defaults to #{inspect(@default_store)}; ignored for Nebulex backends)

  ## Examples

      iex> Bonfire.Common.Cache.remove_all()
      iex> Bonfire.Common.Cache.put("key1", "value1", async: false)
      iex> Bonfire.Common.Cache.put("key2", "value2", async: false)
      iex> _removed_count = Bonfire.Common.Cache.remove_all()
      iex> Bonfire.Common.Cache.get!("key1")
      nil
  """
  def remove_all(opts \\ []) do
    CacheBackend.clear(opts[:cache_backend] || @default_backend, opts)
    ~> debug("Cleared cache")
  end

  @doc """
  Takes a function (or module and function names) and a set of arguments for that function,  and tries to fetch the previous result of running that function from the in-memory cache, and if it's not in the cache it executes the function, and caches and returns the result.

  Uses the MFA (module name/function name/arguments used) to generate the cache key (see `key_for_call/2` and `args_to_string/1`).

  ## Options
    * `:cache_store` - The cache store to use (defaults to #{inspect(@default_store)})
    * `:cache_key` - Custom cache key to use (defaults to auto-generated key based on function and args)
    * `:expire` - Time in milliseconds until the cache entry expires (defaults to #{@default_cache_ttl}ms)
    * `:check_env` - When set to false, bypasses error-retry logic in dev environment (defaults to true)
    * `:guard` - When true, an exception raised by the function is logged and reported, and becomes `{:error, exception}`, which the cache keeps for #{div(@error_cache_ttl, 60_000)} minutes so the failing function is not run again on every call. Without it a raise reaches the caller. Use it for a function whose failure should not take the caller down (eg. a widget's query)
    * `:fallback` - The value to give in place of any `{:error, _}` the function returned, raised (with `:guard`) or had cached. Without it the caller gets the error tuple. Note that it also replaces an error the function returns by design, so use it only where the caller has no use for the error
    * `:group` - Any term naming a group of entries, which `remove_group/2` makes unreachable all at once. The entries of a removed group are not deleted: they stay in memory until their TTL or a prune and count toward the cache's size cap meanwhile, so for large values or long TTLs use a short `:expire`, or `remove/2` for keys you know (see `remove_group/2` for the details and other alternatives)
    * `:single_flight` - When true, callers that ask for the same missing entry at the same time wait for one run of the function and share its result, instead of each running it. Use it for a slow function whose entry many people share (eg. a trending list). Cachex only: other backends ignore it. Limitations:
        * The function runs in another process, so it can't read what the caller keeps in its process dictionary (eg. the current locale): pass what it needs as arguments. If it raises, each waiting caller gets the exception, as without this option.
        * A caller waits for as long as the run takes, so the function needs a time limit of its own (as database queries have).
        * With `cache: :refresh` or `cache: :reset` while a run is in progress, that run still stores its result when it ends, and the refresh gets that result too. When that matters, use `:group` and `remove_group/2`, which changes the key.

  ## Examples

      iex> Bonfire.Common.Cache.maybe_apply_cached({String, :upcase}, ["hello"])
      "HELLO"

      iex> # Second call uses cached result
      iex> Bonfire.Common.Cache.maybe_apply_cached({String, :upcase}, ["hello"])
      "HELLO"

      iex> Bonfire.Common.Cache.maybe_apply_cached(fn x -> x * 2 end, [21])
      42
  """
  def maybe_apply_cached(fun, args \\ [], opts \\ [])

  def maybe_apply_cached(fun, args, opts) when is_function(fun) and is_list(args) do
    opts
    # |> debug()
    |> Keyword.put_new_lazy(:cache_key, fn ->
      key_for_call(fun, args)
    end)
    |> cache_dispatch(nil, fun, args)
  end

  def maybe_apply_cached({module, fun}, args, opts)
      when is_atom(module) and is_atom(fun) and is_list(args) do
    opts
    |> Keyword.put_new_lazy(:cache_key, fn ->
      key_for_call({module, fun}, args)
    end)
    |> cache_dispatch(module, fun, args)
  end

  def maybe_apply_cached(fun, args, opts), do: maybe_apply_cached(fun, [args], opts)

  # Standard `:cache` verb dispatch, shared by every cached fn (DRY):
  #   * `false`    -> bypass entirely: run the fn, neither read nor write the cache
  #   * `:reset`   -> remove the (resolved) key only, no recompute
  #   * `:refresh` -> remove the key, then recompute + repopulate
  #   * otherwise  -> serve from cache (default)
  # Dispatch happens AFTER `:cache_key` is resolved, so explicit-key callers reset/refresh correctly.
  defp cache_dispatch(opts, module, fun, args) do
    opts = maybe_put_group_in_key(opts)
    key = Keyword.fetch!(opts, :cache_key)

    case opts[:cache] do
      false ->
        maybe_apply_or_fun(module, fun, args, opts) |> maybe_fallback(opts)

      :reset ->
        remove(key, opts)

      :refresh ->
        remove(key, opts)
        do_maybe_apply_cached(module, fun, args, opts) |> maybe_fallback(opts)

      _ ->
        do_maybe_apply_cached(module, fun, args, opts) |> maybe_fallback(opts)
    end
  end

  # with a `:group`, the key also holds the group's current generation, so `remove_group/2` makes the old keys unreachable
  defp maybe_put_group_in_key(opts) do
    case opts[:group] do
      nil -> opts
      group -> Keyword.update!(opts, :cache_key, &"#{&1}:group-gen-#{generation(group, opts)}")
    end
  end

  defp generation(group, opts), do: get!(group_key(group), opts) || 0

  defp group_key(group) when is_binary(group) or is_atom(group),
    do: "bonfire_cache_group:#{group}"

  defp group_key(group), do: "bonfire_cache_group:#{inspect(group)}"

  @doc """
  Makes every result cached with `maybe_apply_cached/3` and the option `group: group` unreachable, so the next call runs the function again. The entries are not deleted: the group's generation, which is part of their keys, is increased, so they are never read again.

  Limitations:
    * The old entries stay in memory until their TTL (`expire:`, six hours by default) or until the cache is pruned, and until then they count toward the cache's size cap (`:bonfire_cache` holds at most 2,500 entries, and the pruning removes the least recently written first). Many groups removed often, or large values, or long TTLs, can crowd live entries out.
    * The generation is stored with no expiry (an expired one would go back to 0 and bring the old entries back), so each group that was ever removed keeps one small entry.
    * Two removals at once may count once, which still changes the generation.

  Alternatives when that matters: pass a short `expire:` to the cached calls, or delete the keys yourself with `remove/2` when you know them.

  ## Options
    * `:cache_backend` and `:cache_store`, as for `put/3`
  """
  def remove_group(group, opts \\ []) do
    put(
      group_key(group),
      generation(group, opts) + 1,
      Keyword.merge(opts, expire: nil, async: false)
    )

    :ok
  end

  @doc """
  Works out the entry cap of each Cachex store from the RAM of the instance, as a map of store name to cap.

  Each cap is today's cap multiplied by `share` of the RAM in bytes, divided by the reference: the sum over the stores of today's cap times the store's average entry size in bytes. So at the reference size the caps are today's caps, and they grow in proportion to the RAM. A cap is at least 1. A store with no entry size in `:entry_bytes` keeps today's cap and is left out of the reference. With a RAM of `nil` (or not above 0) every store keeps today's cap.

  Limitations and drawbacks:
    * It is an estimate. The default `:entry_bytes` are averages of `:erlang.external_size/1` over the first 200 entries of each store, measured once on one instance. Another instance, with other content or other traffic, can have much bigger or smaller entries, so the memory the caches really use can be well above or below `share`.
    * `:erlang.external_size/1` is the size of the term when serialised, which is not what the table holds in memory: `:ets.info(table, :memory)` (what `Cachex.inspect/2` reports as memory) is different, and leaves out binaries over 64 bytes, which are stored off the table. Values such as cached HTTP bodies are counted by the first and not by the second.
    * Cachex caps by the number of entries, not by memory, so a store full of unusually big entries can use more than its share. The result only applies at boot (the caps are given to the cache hooks as they start): changing the RAM or the config later does nothing until a restart.
    * The result does not count the caches of other libraries, nor the rest of the application.

  Alternatives when that matters: set the cap of a store by hand (`BONFIRE_CACHE_MAX_ENTRIES` for `:bonfire_cache`), re-measure the average entry sizes on your own instance and set `:entry_bytes` in the config, or use a cache backend that limits memory (with the drawbacks of its own: the Nebulex local adapter evicts a whole generation at a time and measures memory the same way as ETS).

  To size the caches from a fixed number of bytes instead of a part of the RAM, pass the budget in MB as `ram_mb` and `share: 1`.

  ## Options
    * `:share` - the part of the RAM (0 to 1) that the caches may use, from the config `:ram_share` of this module (default 0.05)
    * `:caps` - a map of store name to today's cap, from the config `:caps` of this module
    * `:entry_bytes` - a map of store name to the average size of an entry in bytes, from the config `:entry_bytes` of this module

  ## Examples

      iex> Bonfire.Common.Cache.caps_for_ram(nil, caps: %{a: 100}, entry_bytes: %{a: 1000})
      %{a: 100}
  """
  def caps_for_ram(ram_mb, opts \\ []) do
    caps =
      Keyword.get_lazy(opts, :caps, fn -> Bonfire.Common.Config.get([__MODULE__, :caps], %{}) end)

    entry_bytes =
      Keyword.get_lazy(opts, :entry_bytes, fn ->
        Bonfire.Common.Config.get([__MODULE__, :entry_bytes], %{})
      end)

    share =
      Keyword.get_lazy(opts, :share, fn ->
        Bonfire.Common.Config.get([__MODULE__, :ram_share], 0.05)
      end)

    reference =
      Enum.sum(for {store, cap} <- caps, bytes = entry_bytes[store], do: cap * bytes)

    if is_number(ram_mb) and ram_mb > 0 and reference > 0 do
      factor = share * ram_mb * 1_048_576 / reference

      Map.new(caps, fn {store, cap} ->
        if entry_bytes[store], do: {store, max(1, round(cap * factor))}, else: {store, cap}
      end)
    else
      caps
    end
  end

  @doc """
  Removes the result of a given function ran using `maybe_apply_cached/3` from the cache.

  This is useful when you know a cached value is stale and want to force
  re-computation on the next call.

  ## Options
    * `:cache_store` - The cache store to use (defaults to `default_cache_store/0`})

  ## Examples

      iex> Bonfire.Common.Cache.maybe_apply_cached({String, :upcase}, ["hello"])
      "HELLO"
      iex> Bonfire.Common.Cache.reset({String, :upcase}, ["hello"])
      iex> # Will compute the result again
      iex> Bonfire.Common.Cache.maybe_apply_cached({String, :upcase}, ["hello"])
      "HELLO"
  """
  def reset(fun, args, opts \\ []) do
    key_for_call(fun, args)
    |> remove(opts)
  end

  @doc """
  Generates a cache key for a function and its arguments.

  This function is used internally by `maybe_apply_cached/3` to create consistent cache keys based on function references and their arguments.

  ## Examples

      iex> Bonfire.Common.Cache.key_for_call(fn x -> x * 2 end, [21])
      iex> # Returns something like "fn/1 in Bonfire.Common.Cache.key_for_call/2(21)"
      iex> # FYI actual result in doctest is more like "Bonfire.Common.CashTest."doctest Bonfire.Common.Cache.key_for_call/2 (13)"/1(21)"
      
      iex> Bonfire.Common.Cache.key_for_call({String, :upcase}, "hello")
      "String.upcase(\\\"hello\\\")"

      iex> Bonfire.Common.Cache.key_for_call({String, :upcase}, ["hello"])
      "String.upcase(\\\"hello\\\")"
      
      iex> Bonfire.Common.Cache.key_for_call({Map, :get}, [%{"a"=>1, b: 2}, :a])
      "Map.get([{:b, 2}, {\\\"a\\\", 1}], :a)"
  """
  def key_for_call(fun, args) when is_function(fun) do
    mod_fun =
      String.split(inspect(fun), " in ")
      |> List.last()
      |> String.trim_leading("anonymous ")
      |> String.trim_trailing(">")

    "#{mod_fun}(#{args_to_string(args)})"
  end

  def key_for_call({module, fun}, args)
      when is_atom(module) and is_atom(fun) do
    "#{String.trim_leading(Atom.to_string(module), "Elixir.")}.#{fun}(#{args_to_string(args)})"
  end

  defp do_maybe_apply_cached(module, fun, args, opts) do
    # debug(opts)
    key = Keyword.fetch!(opts, :cache_key)
    expire = opts[:expire] || @default_cache_ttl
    backend = opts[:cache_backend] || @default_backend
    cache_store = opts[:cache_store] || @default_store

    if Code.loaded?(backend) and
         (backend != Cachex or :ets.whereis(cache_store) != :undefined) do
      CacheBackend.execute_transaction(
        backend,
        key,
        fn cache_ref ->
          # Cachex: cache_ref is the transaction handle; must override cache_store
          inner_opts =
            if backend == Cachex, do: Keyword.put(opts, :cache_store, cache_ref), else: opts

          case CacheBackend.has_key?(backend, key, inner_opts) do
            {:ok, true} ->
              # debug(key, "getting from cache")
              # warn(key, "getting from cache", trace_limit: 100)

              # the entry can expire or be removed between `has_key?` and `get`, which then reads it as `nil`: only a key still there means a cached `nil`, otherwise it's a miss
              case CacheBackend.get(backend, key, inner_opts) do
                {:ok, nil} ->
                  case CacheBackend.has_key?(backend, key, inner_opts) do
                    {:ok, true} ->
                      nil

                    _ ->
                      apply_and_put(module, fun, args, opts, backend, key, inner_opts, expire)
                  end

                {:error, e} = got ->
                  if opts[:check_env] == false or Config.env() != :dev do
                    elem(got, 1)
                  else
                    error(
                      e,
                      "DEV convenience: An error was cached, so we'll ignore it and try running the function again"
                    )

                    val = maybe_apply_or_fun(module, fun, args, opts)
                    CacheBackend.put(backend, key, val, Keyword.put(inner_opts, :expire, expire))
                    val
                  end

                got ->
                  elem(got, 1)
              end

            {:ok, false} ->
              apply_and_put(module, fun, args, opts, backend, key, inner_opts, expire)

            {:error, e} ->
              error(e, "!! CACHE IS NOT WORKING !!")
              maybe_apply_or_fun(module, fun, args, opts)
          end
        end,
        opts
      )
    else
      # warn(nil, "!! Cache not available, fallback to [re-]running the function without cache !!")

      maybe_apply_or_fun(module, fun, args, opts)

      # ^ this avoids compilation locks when cache is attempted to be used at compile time
    end
  rescue
    e in Cachex.ExecutionError ->
      error(e, "!! Error with the cache, fallback to [re-]running the function without cache !!")
      maybe_apply_or_fun(module, fun, args, opts)
  end

  defp apply_and_put(module, fun, args, opts, backend, key, inner_opts, expire) do
    if opts[:single_flight] && backend == Cachex do
      apply_and_put_once(module, fun, args, opts, backend, key, inner_opts, expire)
    else
      do_apply_and_put(module, fun, args, opts, backend, key, inner_opts, expire)
    end
  end

  # Cachex runs the function in a process of its own and gives its result to every caller waiting for the key
  defp apply_and_put_once(module, fun, args, opts, backend, key, inner_opts, expire) do
    run = fn ->
      try do
        case maybe_apply_or_fun(module, fun, args, opts) do
          # Cachex doesn't store an `{:error, _}` unless told to
          {:error, _} = ret -> {:commit, ret, expire: @error_cache_ttl}
          ret -> {:commit, ret, expire: expire}
        end
      catch
        # not stored, and handed over so each caller raises the original, where Cachex would only give them its message
        kind, reason -> {:ignore, {:raised, kind, reason, __STACKTRACE__}}
      end
    end

    case CacheBackend.fetch(backend, key, run, inner_opts) do
      # `:commit` for the caller that started the run, `:ok` for those who waited for it
      {status, ret} when status in [:commit, :ok] ->
        ret

      {:ignore, {:raised, kind, reason, stacktrace}} ->
        :erlang.raise(kind, reason, stacktrace)

      # eg. the process running the function was killed
      {:error, e} ->
        error(e, "Could not share one run of the function, so running it for this caller")
        do_apply_and_put(module, fun, args, opts, backend, key, inner_opts, expire)
    end
  end

  # writes synchronously: an async write still in flight when the caller then resets or refreshes the key would land afterwards and put the stale value back
  defp do_apply_and_put(module, fun, args, opts, backend, key, inner_opts, expire) do
    inner_opts = Keyword.put(inner_opts, :async, false)

    with {:error, _e} = ret <- maybe_apply_or_fun(module, fun, args, opts) do
      debug(key, "got an error, putting in cache with short TTL")

      CacheBackend.put(
        backend,
        key,
        ret,
        Keyword.put(inner_opts, :expire, @error_cache_ttl)
      )

      ret
    else
      ret ->
        # debug(key, "fetched and putting in cache for next time")
        CacheBackend.put(backend, key, ret, Keyword.put(inner_opts, :expire, expire))
        ret
    end
  end

  @doc """
  Efficiently preloads and caches data for a list of objects.

  This function is useful when you need to fetch related data for a collection of objects (e.g. associations for a list of Ecto structs), and want to cache the results and minimize database queries.

  ## Parameters
    * `name` - A name for this type of preload, used as part of the cache key
    * `objects` - List of objects that need preloading
    * `fun` - A function that takes a list of IDs and returns a map of `{id, preloaded_data}`

  ## Examples

      iex> users = [%{id: "01BX5ZZKBKACTAV9WEVGEMMVRZ", name: "Alice"}, %{id: "01BX5ZZKBKACTAV9WEVGEMMVS0", name: "Bob"}]
      iex> loader = fn ids -> 
      ...>   # Simulating a database call that returns posts for users
      ...>   Enum.map(ids, fn id -> {id, ["Post by User"]} end) |> Map.new()
      ...> end
      iex> Bonfire.Common.Cache.cached_preloads_for_objects("user_posts", users, loader)
      %{"01BX5ZZKBKACTAV9WEVGEMMVRZ" => ["Post by User"], "01BX5ZZKBKACTAV9WEVGEMMVS0" => ["Post by User"]}
      
      # On subsequent calls, data will be retrieved from cache
  """
  def cached_preloads_for_objects(name, objects, fun, opts \\ [])
      when is_list(objects) and is_function(fun) do
    backend = opts[:cache_backend] || @default_backend

    CacheBackend.execute_transaction(
      backend,
      name,
      fn cache ->
        inner_opts = Keyword.put(opts, :cache_store, cache)

        maybe_cached =
          Enum.map(objects, fn obj ->
            id = Bonfire.Common.Types.uid(obj)
            key = "#{name}:{id}"

            with {:ok, ret} <- CacheBackend.get(backend, key, inner_opts) do
              {id, ret}
            end
          end)

        not_cached =
          maybe_cached
          |> Enum.filter(fn {_, v} -> is_nil(v) end)
          |> Enum.map(fn {id, _} -> id end)
          # |> debug("not yet cached")
          |> fun.()

        # |> debug("fetched")

        Enum.each(not_cached, fn {id, v} ->
          # TODO: longer cache TTL?
          CacheBackend.put(backend, "#{name}:#{id}", v, inner_opts)
        end)

        # cached = Enum.reject(maybe_cached, fn {_, v} -> is_nil(v) end)
        maybe_cached
        |> Map.new()
        |> Map.merge(not_cached)

        # |> debug("all")
      end,
      opts
    )
  end

  @doc """
  Converts function arguments to a string representation for cache keys.

  For large argument lists, it creates a hash to keep keys at a reasonable length.

  ## Examples

      iex> Bonfire.Common.Cache.args_to_string(["hello"])
      "\\\"hello\\\""
      
      iex> Bonfire.Common.Cache.args_to_string("hello")
      "\\\"hello\\\""
      
      iex> Bonfire.Common.Cache.args_to_string([1, 2, 3, 4, 5])
      "1, 2, 3, 4, 5"

      iex> Bonfire.Common.Cache.args_to_string([0, [1, 2, 3, 4, 5]])
      "0, [1, 2, 3, 4, 5]"
      
      # For very long arguments, generates a hash
      > Bonfire.Common.Cache.args_to_string(Enum.to_list(1..100))
      # Returns a hashed string
  """
  def args_to_string(args) do
    case args
         |> args_transform()
         |> inspect()
         |> remove_list_brackets() do
      string_representation when byte_size(string_representation) > 36 ->
        "h:#{Bonfire.Common.Text.hash(string_representation)}"

      string_representation ->
        string_representation
    end
  end

  defp args_transform(%struct{id: id} = _struct) do
    {struct, id}
  end

  defp args_transform(%{id: id} = _map) do
    id
  end

  defp args_transform({key, value}) do
    {key, args_transform(value)}
  end

  defp args_transform(args) when is_list(args) or is_map(args) do
    Enum.map(args, &args_transform/1)
  end

  defp args_transform(value), do: value

  defp remove_list_brackets(<<"[", rest::binary>>) do
    binary_part(rest, 0, byte_size(rest) - 1)
  end

  defp remove_list_brackets(other), do: other

  # with `guard: true`, a raise in the function is reported and becomes `{:error, exception}`, which `apply_and_put/8` keeps for a short while
  defp maybe_apply_or_fun(module, fun, args, opts) do
    if opts[:guard] do
      try do
        do_maybe_apply_or_fun(module, fun, args, opts)
      rescue
        e ->
          Bonfire.Common.Errors.debug_exception(
            "Cache: the function raised, giving an error instead",
            e,
            __STACKTRACE__
          )

          {:error, e}
      end
    else
      do_maybe_apply_or_fun(module, fun, args, opts)
    end
  end

  defp do_maybe_apply_or_fun(module, fun, args, opts)
       when not is_nil(module) and is_atom(fun) and is_list(args) do
    Utils.maybe_apply(module, fun, args, opts)
  end

  defp do_maybe_apply_or_fun(_module, fun, no_args, _)
       when (is_function(fun) and is_nil(no_args)) or no_args == [] do
    apply(fun, [])
  end

  defp do_maybe_apply_or_fun(_module, fun, args, _) when is_function(fun) and is_list(args) do
    apply(fun, args)
  end

  # with a `:fallback`, a function that gave (or had cached) an error gives that value instead
  defp maybe_fallback({:error, _} = error, opts) do
    if Keyword.has_key?(opts, :fallback), do: opts[:fallback], else: error
  end

  defp maybe_fallback(result, _opts), do: result

  @doc """
  Returns the default cache backend module.

  ## Examples

      iex> Bonfire.Common.Cache.default_cache_backend()
      Cachex
  """
  def default_cache_backend, do: @default_backend
end
