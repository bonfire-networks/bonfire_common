defmodule Bonfire.Common.CacheTest do
  use Bonfire.Common.DataCase, async: true
  use Bonfire.Common.Utils

  alias Bonfire.Common.Cache

  doctest Bonfire.Common.Cache, import: true

  # a hook can remove a key where no cache runs (eg. a settings hook during `mix ecto.migrate`): there is nothing to evict, so it isn't an error
  describe "remove/2" do
    test "removing from a cache store that isn't running removes nothing, without an error" do
      assert {:ok, false} = Cache.remove("any key", cache_store: :a_cache_store_never_started)
    end

    # the control: a running store removes the key
    test "removing from the running cache store removes the key" do
      key = "remove_running:#{System.unique_integer([:positive])}"
      Cache.put(key, 1, async: false)

      assert {:ok, true} = Cache.remove(key)
      assert Cache.get_many([key]) == %{}
    end
  end

  # a loader that raises (eg. a query that times out) takes down the process that called it, and every later call tries again. With `guard: true` the raise becomes an error, which the cache keeps for a short while, and `fallback:` is what the caller gets in its place
  describe "maybe_apply_cached/3 with guard: true" do
    defp failing_loader(counter) do
      fn ->
        :counters.add(counter, 1, 1)
        raise "the loader failed"
      end
    end

    defp cache_key(name), do: "guard_#{name}:#{System.unique_integer([:positive])}"

    test "a loader that raises gives the fallback, and the failure is not run again on the next call" do
      counter = :counters.new(1, [])
      opts = [cache_key: cache_key("raises"), guard: true, fallback: []]

      assert Cache.maybe_apply_cached(failing_loader(counter), [], opts) == []
      assert Cache.maybe_apply_cached(failing_loader(counter), [], opts) == []
      assert :counters.get(counter, 1) == 1
    end

    test "without a fallback the caller gets the error" do
      counter = :counters.new(1, [])

      assert {:error, %RuntimeError{message: "the loader failed"}} =
               Cache.maybe_apply_cached(failing_loader(counter), [],
                 cache_key: cache_key("no_fallback"),
                 guard: true
               )
    end

    test "control: without guard the raise reaches the caller" do
      counter = :counters.new(1, [])

      assert_raise RuntimeError, "the loader failed", fn ->
        Cache.maybe_apply_cached(failing_loader(counter), [],
          cache_key: cache_key("unguarded"),
          fallback: []
        )
      end
    end

    test "control: a loader that works gives its value, cached" do
      counter = :counters.new(1, [])
      opts = [cache_key: cache_key("works"), guard: true, fallback: []]

      loader = fn ->
        :counters.add(counter, 1, 1)
        [:a_result]
      end

      assert Cache.maybe_apply_cached(loader, [], opts) == [:a_result]
      assert Cache.maybe_apply_cached(loader, [], opts) == [:a_result]
      assert :counters.get(counter, 1) == 1
    end
  end

  # when a costly entry expires, everyone who asks before it is stored again would otherwise compute it too
  describe "maybe_apply_cached/3 with single_flight: true" do
    @askers 20

    defp ask_together(loader, opts) do
      1..@askers
      |> Enum.map(fn _ ->
        Task.async(fn ->
          try do
            Cache.maybe_apply_cached(loader, [], opts)
          rescue
            e -> {:raised, e}
          end
        end)
      end)
      |> Task.await_many(10_000)
    end

    # slow enough that all the askers come while it is still running
    defp slow_loader(counter, fun) do
      fn ->
        :counters.add(counter, 1, 1)
        Process.sleep(300)
        fun.()
      end
    end

    test "callers that miss at the same time share one run and all get its value" do
      counter = :counters.new(1, [])
      opts = [cache_key: cache_key("shared"), single_flight: true]

      assert ask_together(slow_loader(counter, fn -> [:a_result] end), opts) ==
               List.duplicate([:a_result], @askers)

      assert :counters.get(counter, 1) == 1

      # and it was stored
      assert Cache.maybe_apply_cached(slow_loader(counter, fn -> :other end), [], opts) == [
               :a_result
             ]
    end

    test "with guard, callers share one failure, which is kept as without single_flight" do
      counter = :counters.new(1, [])

      opts = [
        cache_key: cache_key("shared_failure"),
        single_flight: true,
        guard: true,
        fallback: []
      ]

      loader = slow_loader(counter, fn -> raise "the loader failed" end)

      assert ask_together(loader, opts) == List.duplicate([], @askers)
      assert Cache.maybe_apply_cached(loader, [], opts) == []
      assert :counters.get(counter, 1) == 1
    end

    test "without guard, the original exception reaches every caller" do
      counter = :counters.new(1, [])
      loader = slow_loader(counter, fn -> raise "the loader failed" end)

      results = ask_together(loader, cache_key: cache_key("shared_raise"), single_flight: true)

      assert results ==
               List.duplicate({:raised, %RuntimeError{message: "the loader failed"}}, @askers)

      assert :counters.get(counter, 1) == 1
    end
  end

  describe "get_many/2" do
    test "returns the hits as a map and leaves out the misses" do
      n = System.unique_integer([:positive])
      a = "get_many_a:#{n}"
      b = "get_many_b:#{n}"
      missing = "get_many_missing:#{n}"
      Cache.put(a, %{x: 1}, async: false)
      Cache.put(b, "two", async: false)

      assert Cache.get_many([a, b, missing]) == %{a => %{x: 1}, b => "two"}
    end

    test "returns an empty map for no keys or only misses" do
      assert Cache.get_many([]) == %{}
      assert Cache.get_many(["get_many_none:#{System.unique_integer([:positive])}"]) == %{}
    end

    test "an entry put with `expire: nil` has no TTL" do
      key = "get_many_forever:#{System.unique_integer([:positive])}"
      Cache.put(key, 1, async: false, expire: nil)

      assert {:ok, nil} = Cachex.ttl(:bonfire_cache, key)
      assert Cache.get_many([key]) == %{key => 1}
    end
  end

  describe "maybe_apply_cached/3 standard `:cache` verb" do
    # a fn whose result changes on every invocation, so a cached read (same value) is
    # distinguishable from a recompute (new value). `async: false` forces synchronous cache
    # writes (Cachex writes async by default), so a read on the very next line sees the write.
    defp counter_fun do
      {:ok, agent} = start_supervised({Agent, fn -> 0 end})
      fn -> Agent.get_and_update(agent, fn n -> {n + 1, n + 1} end) end
    end

    defp cached(f, key, extra \\ []),
      do: Cache.maybe_apply_cached(f, [], [cache_key: key, async: false] ++ extra)

    test "default serves from cache" do
      f = counter_fun()
      key = "cache_verb_default:#{System.unique_integer([:positive])}"

      first = cached(f, key)
      # subsequent reads return the cached value, not a recompute
      assert first == cached(f, key)
      assert first == cached(f, key)
    end

    test ":refresh recomputes + repopulates" do
      f = counter_fun()
      key = "cache_verb_refresh:#{System.unique_integer([:positive])}"

      before = cached(f, key)
      refreshed = cached(f, key, cache: :refresh)

      # refresh recomputed (new value) and stored it (next plain read matches the refreshed value)
      assert refreshed != before
      assert refreshed == cached(f, key)
    end

    test ":reset clears so the next read recomputes" do
      f = counter_fun()
      key = "cache_verb_reset:#{System.unique_integer([:positive])}"

      before = cached(f, key)
      cached(f, key, cache: :reset)

      assert cached(f, key) != before
    end

    # as callers use it, without `async: false`: a miss's write must have landed before the call returns, else a reset right after can run first and the late write puts the stale value back
    test ":reset right after a miss is not undone by that miss's write" do
      f = counter_fun()
      key = "cache_verb_reset_after_miss:#{System.unique_integer([:positive])}"
      default_cached = fn extra -> Cache.maybe_apply_cached(f, [], [cache_key: key] ++ extra) end

      before = default_cached.([])
      default_cached.(cache: :reset)

      assert default_cached.([]) != before
    end

    test "cache: false bypasses the cache (recomputes every call, never writes)" do
      f = counter_fun()
      key = "cache_verb_bypass:#{System.unique_integer([:positive])}"

      a = cached(f, key, cache: false)
      b = cached(f, key, cache: false)
      # bypass always recomputes
      assert a != b
      # and never populated the cache, so the first normal read differs from the bypass values…
      normal = cached(f, key)
      assert normal not in [a, b]
      # …and is then cached
      assert normal == cached(f, key)
    end

    test "an entry that goes while it is being read is computed again, never returned as nil" do
      key = "cache_entry_gone_mid_read:#{System.unique_integer([:positive])}"

      # an entry expiring is the same as another process removing it: it can go between finding the key and reading its value
      remover =
        Task.async(fn ->
          Enum.each(1..20_000, fn _ -> Cache.remove(key) end)
        end)

      results = for _ <- 1..20_000, do: cached(fn -> :computed end, key)
      Task.await(remover, 30_000)

      assert Enum.reject(results, &(&1 == :computed)) == []
    end
  end
end

defmodule Bonfire.Common.CacheGroupTest do
  use Bonfire.Common.DataCase, async: true

  alias Bonfire.Common.Cache

  defp key, do: "group_test:#{System.unique_integer([:positive])}"

  test "a call cached with a group runs once, and again after the group is removed" do
    group = "g1:#{System.unique_integer([:positive])}"
    k = key()
    {:ok, runs} = Agent.start_link(fn -> 0 end)

    call = fn ->
      Cache.maybe_apply_cached(fn -> Agent.update(runs, &(&1 + 1)) end, [],
        cache_key: k,
        group: group
      )
    end

    call.()
    call.()
    assert 1 == Agent.get(runs, & &1)

    Cache.remove_group(group)
    call.()
    assert 2 == Agent.get(runs, & &1)
    call.()
    assert 2 == Agent.get(runs, & &1)
  end

  test "removing a group leaves another group's call cached" do
    g1 = "g1:#{System.unique_integer([:positive])}"
    g2 = "g2:#{System.unique_integer([:positive])}"
    k = key()
    {:ok, runs} = Agent.start_link(fn -> 0 end)

    call = fn group ->
      Cache.maybe_apply_cached(fn -> Agent.update(runs, &(&1 + 1)) end, [],
        cache_key: "#{k}:#{group}",
        group: group
      )
    end

    call.(g1)
    call.(g2)
    assert 2 == Agent.get(runs, & &1)

    Cache.remove_group(g1)
    call.(g2)
    assert 2 == Agent.get(runs, & &1)
    call.(g1)
    assert 3 == Agent.get(runs, & &1)
  end

  test "a call with no group keeps its given key" do
    k = key()
    Cache.maybe_apply_cached(fn -> :stored end, [], cache_key: k)
    assert {:ok, :stored} == Cache.get(k)
  end

  test "a call with no group keeps the key made from the function and arguments" do
    arg = "group-test-#{System.unique_integer([:positive])}"
    Cache.maybe_apply_cached({String, :upcase}, [arg])
    assert {:ok, String.upcase(arg)} == Cache.get(Cache.key_for_call({String, :upcase}, [arg]))
  end

  describe "caps_for_ram/2" do
    # the reference is 100*1000 + 50*2000 = 200_000 bytes; the share is 0.5 of 1 MB = 524_288 bytes, so each cap is today's cap x 2.62144
    @caps %{a: 100, b: 50}
    @entry_bytes %{a: 1000, b: 2000}

    test "scales today's caps by the share in bytes over the reference" do
      assert Cache.caps_for_ram(1, share: 0.5, caps: @caps, entry_bytes: @entry_bytes) == %{
               a: 262,
               b: 131
             }
    end

    test "gives today's caps when the RAM is not known" do
      assert Cache.caps_for_ram(nil, share: 0.5, caps: @caps, entry_bytes: @entry_bytes) == @caps
    end

    # b has no entry size: it keeps its cap and is left out of the reference (100 x 1000), so only a is scaled (x 5.24288)
    test "a store without an entry size keeps today's cap" do
      assert Cache.caps_for_ram(1, share: 0.5, caps: @caps, entry_bytes: %{a: 1000}) == %{
               a: 524,
               b: 50
             }
    end

    test "a computed cap is at least 1" do
      assert %{a: 1, b: 1} =
               Cache.caps_for_ram(1, share: 0.0000001, caps: @caps, entry_bytes: @entry_bytes)
    end

    test "the defaults come from config and give a cap for each of the five stores" do
      assert caps = Cache.caps_for_ram(nil)

      assert Enum.sort(Map.keys(caps)) ==
               Enum.sort([
                 :bonfire_cache,
                 :ap_actor_cache,
                 :ap_object_cache,
                 :ap_host_cache,
                 :ap_context_cache
               ])

      assert caps.bonfire_cache == 2_500 and caps.ap_actor_cache == 20_000
      assert %{bonfire_cache: bigger} = Cache.caps_for_ram(8192)
      assert bigger > 2_500
    end
  end
end
