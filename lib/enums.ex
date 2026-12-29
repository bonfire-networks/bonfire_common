# SPDX-License-Identifier: AGPL-3.0-only
defmodule Bonfire.Common.Enums do
  @moduledoc "Extra functions to manipulate enumerables, basically an extension of `Enum`"

  use Arrows
  import Untangle
  use Bonfire.Common.E
  import Bonfire.Common.Config, only: [repo: 0]
  alias Bonfire.Common.Extend
  alias Ecto.Changeset
  # alias Bonfire.Common
  use Bonfire.Common.Config
  # alias Bonfire.Common.Text
  alias Bonfire.Common.Types
  alias Bonfire.Common.Utils

  @compile {:inline, group: 3}

  @doc """
  Applies a function from one of Elixir's `Map`, `Keyword`, `List`, `Tuple` modules depending on the type of the given enumerable, or using a function in `Enum` if no specific one is defined.

  ## Examples

      > Bonfire.Common.Enums.fun(%{a: 1, b: 2}, :values)
      # runs `Map.values/1`
      [2, 1]

      iex> Bonfire.Common.Enums.fun([a: 1, b: 2], :values)
      # runs `Keyword.values/1`
      [1, 2]

      iex> Bonfire.Common.Enums.fun([1, 2, 3], :first)
      # runs `List.first/1`
      1

      iex> Bonfire.Common.Enums.fun({1, 2}, :sum)
      # runs `Tuple.sum/1`
      3

      iex> Bonfire.Common.Enums.fun({1, 2}, :last)
      # runs `List.last/1` after converting the tuple to a list
      2

      iex> Bonfire.Common.Enums.fun([1, 2, 3], :sum)
      # runs `Enum.sum/1` because there's no `List.sum/1`
      6

  """
  def fun(map, fun, args \\ [])

  def fun(map, fun, args) when is_map(map) do
    args = [map] ++ List.wrap(args)

    Utils.maybe_apply(Map, fun, args, fallback_fun: fn -> Utils.maybe_apply(Enum, fun, args) end)
  end

  def fun(list, fun, args) when is_list(list) do
    args = [list] ++ List.wrap(args)

    if Keyword.keyword?(list) do
      Utils.maybe_apply(Keyword, fun, args,
        fallback_fun: fn -> Utils.maybe_apply(Enum, fun, args) end
      )
    else
      Utils.maybe_apply(List, fun, args,
        fallback_fun: fn -> Utils.maybe_apply(Enum, fun, args) end
      )
    end
  end

  def fun(tuple, func, args) when is_tuple(tuple) do
    # Note: tuples aren't technically enumerables, but included for convenience
    Utils.maybe_apply(Tuple, func, [tuple] ++ List.wrap(args),
      fallback_fun: fn ->
        fun(Tuple.to_list(tuple), func, args)
      end
    )
  end

  @doc """
  Extracts a binary ID from various data structures, such as a map containing the key :id or "id", a changeset, or a tuple containing the atom :id.
  """
  def id(id) when is_binary(id), do: id
  def id(%{id: id}), do: id
  def id(%Changeset{} = cs), do: id(Changeset.get_field(cs, :id))
  def id({:id, id}), do: id
  def id(%{"id" => id}), do: id
  def id(%{value: value}), do: id(value)
  def id(%{"value" => value}), do: id(value)
  def id(%{pointer: %{id: id}}), do: id

  # TODO: avoid logging each when recursing
  def id(ids) when is_list(ids),
    do: ids |> maybe_flatten() |> Enum.map(&id/1) |> filter_empty(nil)

  def id({:ok, other}), do: id(other)

  # nil is routinely passed on purpose (e.g. optional or not-yet-set objects), so no log
  def id(nil), do: nil

  def id(id) do
    e = "Expected an ID (or an object with one)"
    # throw {:error, e}
    debug(id, e, trace_skip: 1)
    nil
  end

  @doc """
  Extracts the IDs from a list of maps, changesets, or other data structures and returns a list of these IDs.

        iex> ids([%{id: 1, name: "Alice"}, %{id: 2, name: "Bob"}])
        [1, 2]

        iex> ids(%{id: 3})
        [3]
  """
  def ids(objects), do: id(objects) |> List.wrap()

  @doc """
  Picks one item of a list from a seed (eg. an object's id): the same seed always gives the same item, with the seeds spread over the items. `nil` for an empty list.

      iex> pick_by_hash([:a, :b, :c], "seed") == pick_by_hash([:a, :b, :c], "seed")
      true

      iex> pick_by_hash([], "seed")
      nil
  """
  def pick_by_hash([], _seed), do: nil

  def pick_by_hash(list, seed) when is_list(list),
    do: Enum.at(list, :erlang.phash2(seed, length(list)))

  @doc """
  Groups `list` by `key_fn` (called on each item), calls `fun` once per group with that group's items, and returns the results in the order of `list`. Groups run in order of first appearance.

  `fun` takes a list and must return a list of the same length, in the same order. A list with one group, which is the common case, calls `fun` once with the whole list. An empty list does not call `fun`.

  Groups run in order of first appearance, and results come back in input order (here the evens first, because `2` comes first):

        iex> map_grouped([2, 1, 3], &rem(&1, 2), fn group -> Enum.map(group, &{group, &1}) end)
        [{[2], 2}, {[1, 3], 1}, {[1, 3], 3}]

  One group means one call with the whole list (each result holds the list `fun` received):

        iex> map_grouped([1, 3, 5], &rem(&1, 2), fn group -> Enum.map(group, &{group, &1}) end)
        [{[1, 3, 5], 1}, {[1, 3, 5], 3}, {[1, 3, 5], 5}]

        iex> map_grouped([], & &1, fn _group -> raise "not called" end)
        []
  """
  def map_grouped(list, key_fn, fun)
      when is_list(list) and is_function(key_fn, 1) and is_function(fun, 1) do
    groups =
      list
      |> Enum.with_index()
      |> Enum.group_by(fn {item, _index} -> key_fn.(item) end)
      |> Map.values()

    case groups do
      [_] ->
        fun.(list)

      groups ->
        groups
        |> Enum.sort_by(fn [{_, first_index} | _] -> first_index end)
        |> Enum.flat_map(fn group ->
          {items, indexes} = Enum.unzip(group)
          Enum.zip(indexes, fun.(items))
        end)
        |> Enum.sort_by(fn {index, _result} -> index end)
        |> Enum.map(fn {_index, result} -> result end)
    end
  end

  @doc "Takes an enumerable object and converts it to a map. If it is not an enumerable, a map is created with the data under a fallback key (`:data` by default)."
  def map_new(data, fallback_key \\ :data) do
    if Enumerable.impl_for(data),
      do: Map.new(data),
      else: Map.put(%{}, fallback_key, data)
  end

  @doc """
  Updates a nested map using a list of keys and a value to set. It returns a new map with the updated value at the specified location.

  ## Examples

      iex> map_put_in(%{}, [:a, :b, :c], 3)
      %{a: %{b: %{c: 3}}}

  ## Parameters
    * `root` - The initial map (can be an empty map or a populated one).
    * `keys` - A list of keys specifying the path to the value.
    * `value` - The value to set at the specified location.
  """
  def map_put_in(root \\ %{}, keys, value) do
    # root = %{} or non empty map
    # keys = [:a, :b, :c]
    # value = 3
    put_in(root, access_keys(keys, %{}), value)
  end

  def get_in_access_keys!(%schema{} = map, keys, last_fallback) when is_map(map) do
    if Extend.module_behaviour?(schema, Access) do
      # log only when the caller did NOT say `:empty`, which means "a miss is expected here". The fallback itself stays `nil` so the error atoms below keep reaching their own branches, since `UndefinedFunctionError` retries rather than falling back
      case try_access(fn -> get_in(map, keys) end, nil, last_fallback != :empty) do
        nil ->
          last_fallback

        BadMapError ->
          last_fallback

        FunctionClauseError ->
          last_fallback

        ArgumentError ->
          last_fallback

        UndefinedFunctionError ->
          get_in(map, access_keys(keys, last_fallback))

        val ->
          val
          # |> debug("with struct Access")
      end
    else
      get_in(map, access_keys(keys, last_fallback))
    end
  end

  def get_in_access_keys!(map, keys, last_fallback) when is_map(map) do
    get_in(map, access_keys(keys, last_fallback))
  end

  @doc """
  Fetches the value at a path of keys in nested maps and keyword lists: `{:ok, value}`, or `:error` when the path is not there. Unlike `get_in/2` and `Bonfire.Common.E.ed/3`, a `nil` that is set is found (`{:ok, nil}`), keys are matched exactly as given (no atom/string variant is tried), and a list that is not a keyword list is a value, not something to search in.

      iex> fetch_in(%{a: %{b: 1}}, [:a, :b])
      {:ok, 1}

      iex> fetch_in(%{a: nil}, [:a])
      {:ok, nil}

      iex> fetch_in(%{a: %{}}, [:a, :b])
      :error

      iex> fetch_in([a: [b: 2]], [:a, :b])
      {:ok, 2}

      iex> fetch_in(%{"a" => 1}, [:a])
      :error

      iex> fetch_in([free: false], ["gold"])
      :error

      iex> fetch_in(%{a: [1, 2]}, [:a, :b])
      :error

      iex> fetch_in(%{a: 1}, [])
      {:ok, %{a: 1}}
  """
  def fetch_in(value, []), do: {:ok, value}

  def fetch_in(%{} = map, [key | rest]) when not is_struct(map) do
    with {:ok, v} <- Map.fetch(map, key), do: fetch_in(v, rest)
  end

  # a keyword list only has atom keys, so a string key is not in it
  def fetch_in([_ | _] = list, [key | rest]) when is_atom(key) do
    if Keyword.keyword?(list),
      do: with({:ok, v} <- Keyword.fetch(list, key), do: fetch_in(v, rest)),
      else: :error
  end

  def fetch_in(_other, _keys), do: :error

  def get_in_access_keys(map, keys, last_fallback) do
    try_access(fn -> get_in_access_keys!(map, keys, last_fallback) end, last_fallback)
  end

  # Rescuing is the ORDINARY path here, not an exception: traversing heterogeneous data is what this
  # function is for, and each rescue below names a shape that legitimately turns up, so these log at
  # `debug`. `log?` is separate from `error_fallback` because a caller passing `:empty` is saying "a
  # miss is expected, stay quiet" while still needing the error atoms to reach their own branches
  # upstream, `UndefinedFunctionError` in particular retries rather than falling back.
  defp try_access(fun, error_fallback, log? \\ nil) do
    # the default is worked out here, since a `rescue` clause cannot see a variable bound in the body it guards
    log? = if is_nil(log?), do: error_fallback != :empty, else: log?

    do_try_access(fun, error_fallback, log?)
  end

  defp do_try_access(fun, error_fallback, log?) do
    fun.()
  rescue
    e in BadMapError ->
      # eg. an element in the tree is not a map
      if log?, do: debug(e)
      error_fallback || BadMapError

    e in FunctionClauseError ->
      if log?, do: debug(e)
      error_fallback || FunctionClauseError

    e in ArgumentError ->
      # eg. `Access.get/3` on a list that isn't a keyword list, which is how a JSON-LD array arrives
      if log?, do: debug(e)
      error_fallback || ArgumentError

    e in UndefinedFunctionError ->
      # eg. function MyStruct.fetch/2 is undefined (does not implement the Access behaviour)
      if log?, do: debug(e)
      error_fallback || UndefinedFunctionError
  end

  def access_keys(keys, last_fallback \\ nil)

  def access_keys(key, last_fallback) when not is_list(key), do: access_keys([key], last_fallback)

  def access_keys(keys, %{}) do
    Enum.map(keys, &Access.key(&1, %{}))
  end

  def access_keys(keys, last_fallback) do
    {last, keys} = List.pop_at(keys, -1)

    access_keys(keys, %{}) ++
      [Access.key(last, last_fallback)]
  end

  @doc """
  Attempts to retrieve a value from a data structure (map, keyword list, or list) by key, with flexible matching and fallback support.

  - For maps: If given an atom key, tries the atom, then stringified versions.
  For string keys, tries the string, then camelCase, then an atomized version (if the atom exists).
  - For keyword lists: Only atom keys are supported.
  - For lists of maps/structs: Returns a list of values for each element, applying the same logic to each.
  - For a list of keys: Returns a list of values for each key, applying the same logic to each.

  Returns the fallback if no value is found or if the value is considered empty (nil, empty list, empty map, etc).

  ## Examples

      iex> get_eager(%{foo: 1}, :foo, :none)
      1
      iex> get_eager(%{foo: 1}, "foo", :none)
      1
      iex> get_eager(%{"bar" => 2, foo: 1}, "bar", :none)
      2
      iex> get_eager(%{"bar" => 2, foo: 1}, :bar, :none)
      2
      iex> get_eager(%{"barBaz" => 3, foo: 1}, :bar_baz, :none)
      3
      iex> get_eager(%{"barBaz" => 3, foo: 1}, "bar_baz", :none)
      3
      iex> get_eager(%{"foo" => 1}, :foo, :none)
      1
      iex> get_eager(%{"foo" => 1}, :bar, :none)
      :none
      iex> get_eager([a: 1, b: 2], :b, :none)
      2
      iex> get_eager([%{id: 1, foo: 2}, %{id: 2, foo: 3}], :foo, :none)
      [2, 3]
      iex> get_eager([%{id: 1, foo: 2}, %{id: 2}], :foo, :none)
      [2]
      iex> get_eager([%{foo: 1}, %{bar: 2}], :foo, :none)
      [1]
      iex> get_eager([%{foo: 1}, %{bar: 2}], :baz, :fallback)
      :fallback
      iex> get_eager(%{foo: 1, bar: 2}, [:foo, :bar], :none)
      [1, 2]
      iex> get_eager([%{foo: 1}, %{bar: 2}], [:foo, :bar], :none) |> List.flatten()
      [1, 2]
      iex> get_eager(%{}, :foo, :fallback)
      :fallback
      iex> get_eager(nil, :foo, :fallback)
      :fallback
      iex> get_eager([a: 1, b: nil], :b, :fallback)
      :fallback

  """
  def get_eager(map, key, fallback \\ nil)

  def get_eager(map, key, fallback) when is_map(map) and is_atom(key) do
    case maybe_get(map, key, :empty) do
      :empty -> do_get_eager_with_strings(map, Atom.to_string(key), fallback)
      val -> val
    end
    |> magic_filter_empty(map, key, fallback)
  end

  def get_eager(map, key, fallback) when is_map(map) and is_binary(key) do
    # Attempt getting a value out of a map by stringified key, or try with atom key (if it's an existing atom), or return a fallback
    case do_get_eager_with_strings(map, key, :empty) do
      :empty ->
        maybe_get(map, Types.maybe_to_atom(key), fallback)

      val ->
        val
    end
    |> magic_filter_empty(map, key, fallback)
  end

  def get_eager(enum, keys, fallback) when is_list(keys) do
    # Get one or more matches for each key in list
    Enum.map(keys, &get_eager(enum, &1, nil))
    |> filter_empty(fallback)
  end

  def get_eager(enum, key, fallback) when is_list(enum) do
    if Keyword.keyword?(enum) do
      # keyword can't have string keys, so do a normal get
      maybe_get(enum, key, fallback)
      |> magic_filter_empty(enum, key, fallback)
    else
      # Get one or more matches for each element in list
      Enum.map(enum, &get_eager(&1, key, nil))
      |> filter_empty(fallback)
    end
  end

  def get_eager(enum, key, fallback) do
    # any other enumerable, try a normal get
    maybe_get(enum, key, fallback)
    |> magic_filter_empty(enum, key, fallback)
  end

  defp do_get_eager_with_strings(map, key, fallback) when is_map(map) and is_binary(key) do
    # Attempt getting a value out of a map by string key, or try with key in camelCase 
    case maybe_get(map, key, :empty) do
      :empty ->
        maybe_get(map, Recase.to_camel(key), fallback)

      val ->
        val
    end
  end

  @doc """
  Attempts to retrieve a value from a map or keyword list by key, returning the fallback if not found.

  - For maps: Uses `Map.get/3`.
  - For keyword lists: Uses `Keyword.get/3`.
  - For other lists: Returns the fallback and logs a warning.
  - For all other types: Always returns the fallback.

  ## Examples

      iex> import Bonfire.Common.Enums
      iex> maybe_get(%{foo: 1}, :foo, :none)
      1
      iex> maybe_get(%{"foo" => 2}, "foo", :none)
      2
      iex> maybe_get([a: 1, b: 2], :b, :none)
      2
      iex> maybe_get([{:a, 1}, {:b, nil}], :b, :none)
      nil
      iex> maybe_get([1, 2, 3], :foo, :fallback)
      :fallback
      iex> maybe_get(nil, :foo, :fallback)
      :fallback
      iex> maybe_get(%{}, :foo, :fallback)
      :fallback

  """
  def maybe_get(_, _, fallback \\ nil)

  def maybe_get(%{} = map, key, fallback),
    do: Map.get(map, key, fallback)

  def maybe_get(enum, key, fallback) when is_list(enum) do
    if Keyword.keyword?(enum) do
      Keyword.get(enum, key, fallback)
    else
      warn(enum, "maybe_get expects a map or keyword list")
      fallback
    end
  end

  def maybe_get(_, _, fallback), do: fallback

  def first!(list) when is_list(list) do
    case List.first(list, :none) do
      :none ->
        debug(list)
        raise ArgumentError, message: "List is empty"

      val ->
        val
    end
  end

  def first!(tuple) when is_tuple(tuple) do
    elem(tuple, 0)
  end

  def first!(enum) do
    case Enum.at(enum, 0, :none) do
      :none ->
        debug(enum)
        raise ArgumentError, message: "Enumerable is empty"

      val ->
        val
    end
  end

  @doc "Checks if the given list contains any duplicates. Takes an optional function that can be used to extract and/or compute the value to compare for each element in the list."
  def has_duplicates?(list, fun \\ nil),
    do: check_has_duplicates?(list, %{}, fun || fn x -> x end)

  defp check_has_duplicates?([], _, _) do
    false
  end

  defp check_has_duplicates?([head | tail], set, fun) do
    value = fun.(head)

    case set do
      %{^value => true} ->
        true

      _ ->
        check_has_duplicates?(tail, Map.put(set, value, true), fun)
    end
  end

  @doc "Takes a list of maps that have an id field and returns a list with only the unique maps. Uniqueness is determined based on the id field and not the full contents of the maps."
  def uniq_by_id(list) do
    list
    |> Enum.uniq_by(&id/1)
    |> filter_empty([])
  end

  @doc """
  This function is used to insert a new value into a nested map data structure, where the path to the location of the value is specified as a list of keys.

  When the path is a single-element list, if the key already exists in the map, it returns the original map; otherwise, it inserts the key-value pair.

  When the path is a list of more than one key, the first element of the list (key) represents the key for the current level of the nested map, and the remaining elements (path) represent the keys for the nested map at the next level. The function starts by retrieving the value at the current level of the map (if it exists) and updates the map with the new value.
  """
  def put_new_in(%{} = map, [key], val) do
    Map.put_new(map, key, val)
  end

  def put_new_in(%{} = map, [key | path], val) when is_list(path) do
    {_, ret} =
      Map.get_and_update(map, key, fn existing ->
        {val, put_new_in(existing || %{}, path, val)}
      end)

    ret
  end

  defp magic_filter_empty(val, map, key, fallback)

  defp magic_filter_empty(
         %Ecto.Association.NotLoaded{},
         %{__struct__: schema} = map,
         key,
         fallback
       )
       when is_atom(key) do
    if Config.env() == :dev && Config.get(:e_auto_preload, false) do
      warn(
        "The `e` function is attempting some handy but dangerous magic by preloading data for you. Performance will suffer if you ignore this warning, as it generates extra DB queries. Please preload all assocs (in this case #{key} of #{schema}) that you need in the original query or somewhere where it won't trigger n+1 performance issues..."
      )

      repo().maybe_preload(map, key)
      |> Map.get(key, fallback)
      |> filter_empty(fallback)
    else
      debug("`e` requested #{inspect(key)} on #{schema} but that assoc was not preloaded")

      fallback
    end
  end

  defp magic_filter_empty(val, _, _, fallback), do: filter_empty(val, fallback)

  @doc """
  Takes a value and a fallback value. If the value is empty (e.g. an empty map, a non-loaded association, an empty list, an empty string, or nil), the fallback value is returned.

  For lists and maps, empty elements/values are removed at the top level. By default, does NOT recurse into nested structures. Pass `recurse: true` as a third argument to `filter_empty/3` to deeply filter nested lists/maps.
  """
  def filter_empty(val, fallback)
  def filter_empty(%Ecto.Association.NotLoaded{}, fallback), do: fallback

  def filter_empty(%Needle.Pointer{deleted_at: del}, fallback) when not is_nil(del),
    do: fallback

  def filter_empty([], fallback), do: fallback
  def filter_empty(map, fallback) when map == %{}, do: fallback
  def filter_empty("", fallback), do: fallback
  def filter_empty(nil, fallback), do: fallback
  def filter_empty({:error, _}, fallback), do: fallback

  def filter_empty(enum, fallback) when is_list(enum),
    do:
      enum
      |> Enum.reject(&empty?/1)
      |> re_filter_empty(fallback)

  def filter_empty(enum, fallback) when is_map(enum) and not is_struct(enum),
    do:
      enum
      |> Enum.reject(fn {_k, v} -> empty?(v) end)
      |> Enum.into(%{})
      |> re_filter_empty(fallback)

  def filter_empty(val, _fallback), do: val

  @doc "Like `filter_empty/2` but with options. Pass `recurse: true` to deeply filter nested lists/maps (the old default behavior)."
  def filter_empty(enum, fallback, opts) when is_list(opts) and is_list(enum) do
    if opts[:recurse] do
      enum |> filter_empty_enum(false) |> re_filter_empty(fallback)
    else
      enum |> Enum.reject(&empty?/1) |> re_filter_empty(fallback)
    end
  end

  def filter_empty(enum, fallback, opts)
      when is_list(opts) and is_map(enum) and not is_struct(enum) do
    if opts[:recurse] do
      enum |> filter_empty_enum(false) |> Enum.into(%{}) |> re_filter_empty(fallback)
    else
      enum
      |> Enum.reject(fn {_k, v} -> empty?(v) end)
      |> Enum.into(%{})
      |> re_filter_empty(fallback)
    end
  end

  def filter_empty(val, fallback, opts) when is_list(opts), do: filter_empty(val, fallback)

  def filter_empty(%{key: nil}, fallback, key) when is_atom(key) or is_binary(key) do
    fallback
  end

  def filter_empty(enum, fallback, key) when is_atom(key) or is_binary(key) do
    case get_eager(enum, key) do
      nil -> fallback
      _ -> filter_empty(enum, fallback)
    end
  end

  @doc """
  Filters empty values from an enumerable. When given key-value pairs, it can either check keys as well, or only filter based on values.

  ## Examples

      iex> filter_empty_enum([1, nil, 2, "", 3, [], 4, %{}], true)
      [1, 2, 3, 4]

      iex> filter_empty_enum([{:a, 1}, {:b, nil}, {:c, ""}, {:d, 2}], true)
      [a: 1, d: 2]

      iex> filter_empty_enum([{:a, 1}, {:b, nil}, {:c, ""}, {:d, 2}], false)
      [{:a, 1}, {:d, 2}]

      iex> filter_empty_enum([{nil, 1}, {false, nil}, {:b, []}, {:c, 3}], true)
      [c: 3]

      iex> filter_empty_enum([{nil, 1}, {false, nil}, {:b, []}, {:c, 3}], false)
      [{nil, 1}, {:c, 3}]

  """
  def filter_empty_enum(enum, check_keys? \\ false)

  def filter_empty_enum(enum, check_keys?) when is_struct(enum),
    do: struct_to_map(enum) |> filter_empty_enum(check_keys?)

  def filter_empty_enum(enum, check_keys?) when is_map(enum) or is_list(enum) do
    Enum.reduce(enum, [], fn
      {key, val}, acc when check_keys? == false ->
        filtered_val = filter_empty(val, nil, recurse: true)
        if filtered_val == nil, do: acc, else: [{key, filtered_val} | acc]

      {key, val}, acc ->
        filtered_key = filter_empty(key, nil, recurse: true)
        filtered_val = filter_empty(val, nil, recurse: true)

        cond do
          filtered_key == nil or filtered_val == nil -> acc
          true -> [{filtered_key, filtered_val} | acc]
        end

      val, acc ->
        filtered_val = filter_empty(val, nil, recurse: true)
        if filtered_val == nil, do: acc, else: [filtered_val | acc]
    end)
    |> Enum.reverse()
  end

  defp re_filter_empty([], fallback), do: fallback
  defp re_filter_empty(map, fallback) when is_map(map) and map == %{}, do: fallback
  defp re_filter_empty(nil, fallback), do: fallback
  # defp re_filter_empty([val], nil), do: val
  defp re_filter_empty(val, _fallback), do: val

  # Shallow emptiness check for element-level filtering (does not recurse)
  defp empty?(nil), do: true
  defp empty?(""), do: true
  defp empty?([]), do: true
  defp empty?(map) when map == %{}, do: true
  defp empty?(%Ecto.Association.NotLoaded{}), do: true
  defp empty?(%Needle.Pointer{deleted_at: del}) when not is_nil(del), do: true
  defp empty?({:error, _}), do: true
  defp empty?(_), do: false

  # def filter_empty(enum, fallback, keys) when is_list(keys)  do
  #   case enum do
  #     _ when is_map(enum) ->
  #       enum_keys = Map.keys(enum)
  #       if Enum.any?(keys, fn key -> key in keys end) fallback
  #     nil -> fallback
  #     _ -> filter_empty(enum, fallback)
  #   end
  # end
  # def filter_empty(enum, fallback, key) do
  #   filter_empty(enum, fallback, [key])
  # end

  def maybe_list(val, change_fn) when is_list(val) do
    change_fn.(val)
  end

  def maybe_list(val, _) do
    val
  end

  @doc """
  Takes any element, an index and a fallback value. If the element is a Tuple it returns either the tuple value at that index, otherwise it returns the fallback. If the tuple doesn't contain such an index, it raises `ArgumentError`.
  """
  def maybe_elem(tuple, index, fallback \\ nil)
  def maybe_elem(tuple, index, _fallback) when is_tuple(tuple), do: elem(tuple, index)
  def maybe_elem(_, _index, fallback), do: fallback

  @doc "Renames a key in a map. Optionally changes the value as well."
  def map_key_replace(%{} = map, key, new_key, new_value \\ nil) do
    map
    |> Map.put(new_key, new_value || Map.get(map, key))
    |> Map.delete(key)
  end

  @doc """
  Renames a key in a `map`, only if the key exists in the `map`. Optionally changes the value as well.
  """
  def map_key_replace_existing(%{} = map, key, new_key, new_value \\ nil) do
    if Map.has_key?(map, key) do
      map_key_replace(map, key, new_key, new_value)
    else
      map
    end
  end

  @doc """
  Checks a map for a value with provided key. If it already exists, the existing value is retained, but if not set or nil, then it is set to the provided default.
  """
  def map_put_default(map, key, default) do
    Map.update(map, key, default, fn
      nil -> default
      existing_value -> existing_value
    end)
  end

  @doc """
  Gets the value of a key in a map and returns the ID of that value (i.e. either the :id field of that association, or the value itself).
  """
  def attr_get_id(attrs, field_name) do
    if is_map(attrs) and Map.has_key?(attrs, field_name) do
      Map.get(attrs, field_name)
      |> id()
    end
  end

  @doc """
  Updates a `Map` or `Keyword` with the given `key` and `value`, but only if the `value` is not `nil`, an empty list or an empty string.
  """
  def maybe_put(map, _key, nil), do: map
  def maybe_put(map, _key, []), do: map
  def maybe_put(map, _key, ""), do: map
  def maybe_put(map, key, value) when is_map(map), do: Map.put(map, key, value)
  def maybe_put(list, key, value) when is_list(list), do: Keyword.put(list, key, value)

  @doc """
  Recursively merges two data structures (`left` and `right`), which can be structs, maps or lists.
  If `left` and `right` are `Ecto.Changeset`s, `merge_changesets/2` is called on them.
  If `left` is a struct, a similar struct is returned with the merged values.
  If `left` and `right` are lists, they are concatenated unless `:replace_lists` option is set to `true`.
  """
  def deep_merge(left, right, opts \\ [])

  def deep_merge(left, nil, _opts) do
    left
  end

  def deep_merge(%Ecto.Changeset{} = left, %Ecto.Changeset{} = right, _opts) do
    merge_changesets(left, right)
  end

  def deep_merge(left, right, opts) when is_struct(left) do
    struct(left, deep_merge(maybe_to_map(left), right, opts))
  end

  def deep_merge(left, right, opts) when is_map(left) or is_map(right) do
    # `put_new`, not appended: a caller's own `on_conflict` still wins, and the opts don't grow by one entry per level of nesting
    merge_as_map(left, right, Keyword.put_new(opts, :on_conflict, :deep_merge))
  end

  def deep_merge(left, right, opts) when is_list(left) and is_list(right) do
    if Keyword.keyword?(left) and Keyword.keyword?(right) do
      Keyword.merge(left, right, fn k, v1, v2 ->
        deep_resolve(k, v1, v2, opts)
      end)
    else
      if opts[:replace_lists] do
        right
      else
        Enum.uniq(left ++ right)
      end
    end
  end

  def deep_merge(_left, right, _opts) do
    right
  end

  # Key exists in both maps - these can be merged recursively.
  defp deep_resolve(_key, left, right, opts)

  defp deep_resolve(_key, left, right, opts)
       when (is_map(left) or is_list(left)) and
              (is_map(right) or is_list(right)) do
    deep_merge(left, right, opts)
  end

  # Key exists in both maps or keylists, but at least one of the values is
  # NOT a map or list. We fall back to standard merge behavior, preferring
  # the value on the right.
  defp deep_resolve(_key, _left, right, _opts) do
    right
  end

  @doc "Deep merges a list of maps or keyword lists into a single map."
  def deep_merge_reduce(list_or_map, opts \\ [])
  def deep_merge_reduce([], _opts), do: %{}
  def deep_merge_reduce(nil, _opts), do: %{}
  # to avoid Enum.EmptyError
  def deep_merge_reduce([only_one], _opts), do: only_one

  def deep_merge_reduce(list_or_map, opts) do
    Enum.reduce(list_or_map, fn elem, acc ->
      deep_merge(acc, elem, opts)
    end)
  end

  def merge_uniq(left, right) when is_list(left) and is_list(right) do
    if Keyword.keyword?(left) and Keyword.keyword?(right) do
      Keyword.merge(left, right, fn _k, _v1, v2 ->
        v2
      end)
    else
      Enum.uniq(left ++ right)
    end
  end

  @doc "Merges two maps or lists into a single map"
  def merge_as_map(left, right, opts \\ [])

  def merge_as_map(%Ecto.Changeset{} = left, %Ecto.Changeset{} = right, _opts) do
    # special case
    merge_changesets(left, right)
  end

  def merge_as_map(left = %{}, right = %{}, opts) do
    # to avoid overriding with empty fields
    right = maybe_to_map(right)

    case opts[:on_conflict] do
      :deep_merge ->
        Map.merge(left, right, fn k, v1, v2 ->
          deep_resolve(k, v1, v2, opts)
        end)

      conflict_fn when is_function(conflict_fn) ->
        Map.merge(left, right, conflict_fn)

      _ ->
        Map.merge(left, right)
    end
  end

  def merge_as_map(left, right, opts) when is_list(left) and is_list(right) do
    if Keyword.keyword?(left) and Keyword.keyword?(right) do
      merge_as_map(Enum.into(left, %{}), Enum.into(right, %{}), opts)
    else
      if opts[:replace_lists] do
        right
      else
        left ++ right
      end
    end
  end

  # A list of pairs merges as a map even when it is not a valid keyword list: one string key (eg. a setting stored under a module that was since renamed) must not make the whole list disappear from the merge.
  def merge_as_map(%{} = left, right, opts) when is_list(right) do
    if pairs?(right) do
      merge_as_map(left, Map.new(right), opts)
    else
      left
    end
  end

  def merge_as_map(left, %{} = right, opts) when is_list(left) do
    if pairs?(left) do
      merge_as_map(Map.new(left), right, opts)
    else
      right
    end
  end

  def merge_as_map(_left, right, _) do
    right
  end

  defp pairs?(list), do: Enum.all?(list, &match?({_, _}, &1))

  @doc "Merges two `Ecto` changesets. If both changesets have a prepare field, the function concatenates the values of the prepare fields. Either way it also calls `Ecto.Changeset.merge/2` operation."
  def merge_changesets(%Ecto.Changeset{prepare: p1} = cs1, %Ecto.Changeset{prepare: p2} = cs2)
      when is_list(p1) and is_list(p2) and p2 != [] do
    # workaround for `Ecto.Changeset.merge` not merging prepare
    %{Ecto.Changeset.merge(cs1, cs2) | prepare: p1 ++ p2}
  end

  def merge_changesets(%Ecto.Changeset{} = cs1, %Ecto.Changeset{} = cs2) do
    Ecto.Changeset.merge(cs1, cs2)
  end

  @doc """
  Merges two maps while keeping only the keys that exist in the first map.
  """
  def merge_keeping_only_first_keys(map_1, map_2) do
    map_1
    |> Map.keys()
    |> then(&Map.take(map_2, &1))
    |> then(&Map.merge(map_1, &1))
  end

  @doc "Appends a value to a list, but only if the value is not nil or an empty list. "
  @spec maybe_append([any()], any()) :: [any()]
  def maybe_append(list, value) when is_nil(value) or value == [], do: list

  def maybe_append(list, {:ok, value}) when is_nil(value) or value == [],
    do: list

  def maybe_append(list, value) when is_list(list), do: [value | list]
  def maybe_append(obj, value), do: maybe_append([obj], value)

  @doc "Flattens the list if provided a list, otherwise just return the input"
  def maybe_flatten(list) when is_list(list), do: List.flatten(list)
  def maybe_flatten(map) when is_map(map), do: flatten_map(map)
  def maybe_flatten(other), do: other

  @doc """
  Takes a list and recursively flattens it by recursively flattening the head and tail of the list
  """
  def flatter(list) when is_list(list), do: list |> do_flatter() |> maybe_flatten()
  def flatter(map) when is_map(map), do: flatten_map(map, true)

  defp do_flatter([element | nil]), do: do_flatter(element)
  defp do_flatter([head | tail]), do: [do_flatter(head), do_flatter(tail)]
  defp do_flatter([]), do: []
  defp do_flatter({head, tail}), do: [do_flatter(head), do_flatter(tail)]
  defp do_flatter(element), do: element

  defp flatten_map(map, recursive \\ false) when is_map(map) do
    map
    |> Map.to_list()
    |> do_flatten([], recursive)
    |> Map.new()
  end

  defp do_flatten([], acc, _), do: acc

  defp do_flatten([{_k, v} = kv | rest], acc, recursive) when is_struct(v) do
    do_flatten(rest, [kv | acc], recursive)
  end

  defp do_flatten([{_k, v} | rest], acc, true) when is_map(v) do
    v = Map.to_list(v)
    flattened_subtree = do_flatten(v, acc, true)
    do_flatten(flattened_subtree ++ rest, acc, true)
  end

  defp do_flatten([{_k, v} | rest], acc, _) when is_map(v) do
    v = Map.to_list(v)
    do_flatten(v ++ rest, acc, false)
  end

  defp do_flatten([kv | rest], acc, recursive) do
    do_flatten(rest, [kv | acc], recursive)
  end

  @doc """
  If given a struct, returns a map representation of it. 

  ## Examples

      iex> struct_to_map(%URI{host: nil, path: "/x"}) |> Map.has_key?(:host)
      false

      iex> struct_to_map(%URI{host: nil, path: "/x"}, false, preserve_nils: true) |> Map.has_key?(:host)
      true

      iex> struct_to_map(%URI{host: nil, path: "/x"}) |> Map.get(:path)
      "/x"
  """
  def struct_to_map(other, recursive \\ false, opts \\ [])

  def struct_to_map(struct = %{__struct__: type}, false, opts) do
    Map.from_struct(struct)
    |> Map.drop([:__meta__])
    |> Map.put_new(:__typename, type)
    |> map_filter_empty(opts)
  end

  def struct_to_map(struct = %{__struct__: _type}, true, opts) do
    struct_to_map(struct, false, opts)
    |> Enum.map(&struct_to_map(&1, true, opts))
    |> Map.new()
  end

  def struct_to_map(data, true, opts) when is_map(data) do
    struct_to_map(data, false, opts)
    |> Enum.map(&struct_to_map(&1, true, opts))
    |> Map.new()
  end

  def struct_to_map(data, true, opts) do
    if Enumerable.impl_for(data) do
      struct_to_map(data, false, opts)
      |> Enum.map(fn
        {k, v} -> {k, struct_to_map(v, true, opts)}
        v -> struct_to_map(v, true, opts)
      end)
    else
      data
    end
  end

  def struct_to_map(other, _false, _opts), do: other

  @doc """
  Converts a struct to a plain map, dropping only `:__meta__` (whose `source` is the struct's table) and `:__struct__`, and KEEPING everything else, including loaded-nil assocs. Unlike `struct_to_map/2` it does not filter out empty (`nil`/`NotLoaded`) values, so it's suitable as the input to `struct/2` when re-typing (e.g. resolving a `Needle.Pointer` to its concrete type while preserving a local object's loaded `:peered` == nil).

  ## Examples

      iex> m = de_struct(%URI{host: nil, path: "/x"})
      iex> {is_struct(m), Map.has_key?(m, :host), m.path}
      {false, true, "/x"}

      iex> de_struct("not a struct")
      "not a struct"
  """
  def de_struct(%_{} = struct), do: struct |> Map.from_struct() |> Map.drop([:__meta__])
  def de_struct(other), do: other

  @doc "Returns a map representation of the input object. If the second argument is `true`, the function will recursively convert nested data structures to maps as well."
  def maybe_to_map(obj, recursive \\ false)
  def maybe_to_map(struct = %{__struct__: _}, false), do: struct_to_map(struct)

  def maybe_to_map(data, false) when is_list(data) do
    if Keyword.keyword?(data), do: Enum.into(data, %{}), else: data
  end

  def maybe_to_map(data, false) when not is_tuple(data), do: data

  def maybe_to_map(data, false) do
    data
    |> Enum.chunk_every(2)
    |> Enum.into(%{}, fn [a, b] -> {a, b} end)
  end

  def maybe_to_map(date = %struct{}, true) when struct in [Date, DateTime],
    do: to_string(date)

  def maybe_to_map(struct = %{__struct__: _}, true),
    do: struct_to_map(struct) |> maybe_to_map(true)

  def maybe_to_map({a, b}, true), do: %{a => maybe_to_map(b, true)}

  def maybe_to_map(data, true) do
    if Enumerable.impl_for(data) do
      data
      |> Enum.map(fn
        {a, b} ->
          {a, maybe_to_map(b, true)}

        other ->
          debug(other, "Expected a tuple")
          throw(:not_tuples)
      end)
      |> Map.new()
    else
      data
    end
  catch
    :not_tuples ->
      data
      |> Enum.map(fn
        other -> maybe_to_map(other, true)
      end)
  end

  @doc """
  Returns a keyword list representation of the input object. If the second argument is `true`, the function will recursively convert nested data structures to keyword lists as well.
  Note: make sure that all keys are atoms, i.e. using `input_to_atoms` first, otherwise the enumerable(s) containing a string key won't be converted.
  """
  def maybe_to_keyword_list(obj, recursive \\ false, force_top_level \\ true)

  def maybe_to_keyword_list(obj, _, _)
      when not is_map(obj) and not is_list(obj),
      do: obj

  def maybe_to_keyword_list(object, false = _not_recursive, force_top_level) do
    maybe_keyword_new(object, force_top_level)
  end

  def maybe_to_keyword_list(obj, recursive_mode, force_top_level) do
    maybe_to_keyword_list_recurse(obj, recursive_mode, force_top_level)
  end

  defp maybe_to_keyword_list_recurse(object, recursive_mode, force_top_level) do
    force_recursive_levels? = recursive_mode == :force

    case maybe_keyword_new(object, force_top_level) do
      object when is_map(object) ->
        # a struct that can't be enumerated has no children to convert (eg. a compiled `Regex` in the instance's settings): it stays as it is
        if is_struct(object) and is_nil(Enumerable.impl_for(object)) do
          object
        else
          debug(object, "not able to turn into keyword list, but still try with the children")

          Map.new(object, fn
            {k, v} -> {k, maybe_to_keyword_list(v, recursive_mode, force_recursive_levels?)}
            v -> maybe_to_keyword_list(v, recursive_mode, force_recursive_levels?)
          end)
        end

      object when is_list(object) ->
        if Keyword.keyword?(object) do
          Keyword.new(object, fn
            {k, v} -> {k, maybe_to_keyword_list(v, recursive_mode, force_recursive_levels?)}
            v -> maybe_to_keyword_list(v, recursive_mode, force_recursive_levels?)
          end)
        else
          object
          |> debug("is a list but not a keyword list, will try to convert elements")
          |> Enum.map(fn v ->
            maybe_to_keyword_list(v, recursive_mode, force_recursive_levels?)
          end)
        end

      object ->
        object
    end
  end

  defp maybe_keyword_new(object, force?) do
    if Enumerable.impl_for(object) do
      Keyword.new(object, fn
        {key, val} when is_atom(key) ->
          {key, val}

        {key, val} when is_binary(key) ->
          case Types.maybe_to_atom!(key) do
            nil ->
              if force? do
                warn(val, "discarding item with non-atom key #{inspect(key)}")
                {:__item_discarded__, true}
              else
                warn(val, "will use a map due to an item with non-atom key #{inspect(key)}")
                throw(:__item_discarded__)
              end

            key ->
              {key, val}
          end

        other ->
          if force? do
            warn(other, "discarding item that isn't a key/value pair")
            {:__not_kv__, true}
          else
            warn(other, "will return item as-is because it isn't a key/value pair")
            throw(:__not_kv__)
          end
      end)
    else
      # commented out: dumped the whole object, often a large struct, many times at boot
      object
      # |> debug("will return item as-is because it isn't an enumerable")
    end
  rescue
    e ->
      warn(e)
      debug(__STACKTRACE__)
      object
  catch
    :__item_discarded__ ->
      Map.new(object)

    :__not_kv__ ->
      object
  end

  @value_structs Application.compile_env(
                   :bonfire_common,
                   [__MODULE__, :value_structs],
                   [DateTime, NaiveDateTime, Date, Time, Decimal]
                 )

  @doc """
  Recursively converts all nested structs to maps. Structs that hold a single value (dates, times, `Decimal`, geometries: the `:value_structs` of this module's config, read at compile time) are kept as they are, at any depth.

      iex> nested_structs_to_maps(%{at: ~U[2026-12-02 10:00:00Z], amount: Decimal.new("0.10")})
      %{at: ~U[2026-12-02 10:00:00Z], amount: Decimal.new("0.10")}

      iex> nested_structs_to_maps([a: %{b: Date.new!(2026, 12, 2)}])
      %{a: %{b: ~D[2026-12-02]}}
  """
  def nested_structs_to_maps(%type{} = value) when type in @value_structs, do: value

  def nested_structs_to_maps(%_{} = struct),
    do: struct_to_map(struct) |> nested_structs_to_maps()

  def nested_structs_to_maps(enum) when is_map(enum) or is_list(enum) do
    if is_map(enum) or Keyword.keyword?(enum) do
      enum
      |> Enum.map(fn {k, v} -> {k, nested_structs_to_maps(v)} end)
      |> Enum.into(%{})
    else
      enum
    end
  end

  def nested_structs_to_maps(v), do: v

  @doc """
  JSON of a struct, map or list and the structs in it (as `nested_structs_to_maps/1` turns them into maps), with each `Decimal` written as a JSON number with its exact digits, where Jason would write a string. The other value structs keep their own JSON encoding (a date as a string, a geometry as GeoJSON).

      iex> nested_structs_to_json(%{amount: Decimal.new("0.10")})
      ~s({"amount":0.10})

      iex> nested_structs_to_json(%{items: [%{amount: Decimal.new("5")}], note: "5"})
      ~s({"items":[{"amount":5}],"note":"5"})

      iex> nested_structs_to_json(%{at: ~U[2026-12-02 10:00:00Z]})
      ~s({"at":"2026-12-02T10:00:00Z"})

      iex> nested_structs_to_json(%{at: %Geo.Point{coordinates: {3.5, 50.1}}}) |> Jason.decode!()
      %{"at" => %{"type" => "Point", "coordinates" => [3.5, 50.1]}}
  """
  def nested_structs_to_json(data) do
    data
    |> nested_structs_to_maps()
    |> decimals_to_json_numbers()
    |> Jason.encode!()
  end

  defp decimals_to_json_numbers(%Decimal{} = decimal),
    do: Jason.Fragment.new(Decimal.to_string(decimal, :normal))

  defp decimals_to_json_numbers(%_{} = value), do: value

  defp decimals_to_json_numbers(%{} = map),
    do: Map.new(map, fn {k, v} -> {k, decimals_to_json_numbers(v)} end)

  defp decimals_to_json_numbers(list) when is_list(list),
    do: Enum.map(list, &decimals_to_json_numbers/1)

  defp decimals_to_json_numbers(other), do: other

  @doc """
  Merges two maps/structs into a struct. Given a `module` (1st arg), first coerces `first` into that struct type and then overlays `precedence`; without a module it just delegates to `maybe_merge_to_struct/3`.

  ## Examples

      iex> # with a module: coerce `first` into it, then overlay `precedence`
      iex> merge_to_struct(URI, %{host: "a"}, %{path: "/x"})
      %URI{host: "a", path: "/x"}

      iex> # no module (arity-2): delegates to maybe_merge_to_struct/3 (default preserve_nils: true → precedence's nil wins)
      iex> merge_to_struct(%URI{host: "a"}, %URI{host: nil, path: "/x"})
      %URI{host: nil, path: "/x"}
  """
  def merge_to_struct(module \\ nil, first, precedence)

  # coerce `first` into `module` via `maybe_to_struct` (NOT `struct(module, first)`, which crashes when
  # `first` is a struct — `struct/2` can't take a struct as fields); precedence then overlays with the
  # merge default (`preserve_nils: true`).
  def merge_to_struct(module, first, precedence) when not is_nil(module),
    do: maybe_merge_to_struct(maybe_to_struct(first, module, preserve_struct: true), precedence)

  def merge_to_struct(_, first, precedence),
    do: maybe_merge_to_struct(first, precedence)

  @doc """
  Overlays `precedence` onto `first`, returning a struct (keeping `first`'s type when it is one).

  When BOTH sides are structs, `precedence`'s real values and its loaded-`nil`s overlay `first`, but its `%Ecto.Association.NotLoaded{}` are dropped: an unloaded assoc is the absence of data, so letting it overlay would silently discard something `first` had loaded. Pass `preserve_nils: false` to drop `precedence`'s nils too (never clobber at all), or `preserve_struct: true` for a fully-verbatim `precedence` that keeps its `NotLoaded` as well.

  ## Examples

      iex> # both structs, default (preserve_nils: true): precedence's values AND its nil `host` overlay first
      iex> maybe_merge_to_struct(%URI{host: "a"}, %URI{host: nil, path: "/x"})
      %URI{host: nil, path: "/x"}

      iex> # preserve_nils: false — drop precedence's nils so they don't clobber; first's "a" survives
      iex> maybe_merge_to_struct(%URI{host: "a"}, %URI{host: nil, path: "/x"}, preserve_nils: false)
      %URI{host: "a", path: "/x"}

      iex> # preserve_struct: true — fully verbatim precedence (also keeps NotLoaded assocs)
      iex> maybe_merge_to_struct(%URI{host: "a"}, %URI{host: nil, path: "/x"}, preserve_struct: true)
      %URI{host: nil, path: "/x"}

      iex> # an UNLOADED assoc on precedence never replaces a value first had loaded (its other keys still overlay)
      iex> unloaded = %Ecto.Association.NotLoaded{__field__: :host, __owner__: URI, __cardinality__: :one}
      iex> merged = maybe_merge_to_struct(%URI{host: "loaded"}, %URI{host: unloaded, path: "/x"})
      iex> {merged.host, merged.path}
      {"loaded", "/x"}

      iex> # preserve_struct: true opts out — precedence verbatim, so its unloaded assoc DOES overlay
      iex> unloaded = %Ecto.Association.NotLoaded{__field__: :host, __owner__: URI, __cardinality__: :one}
      iex> merged = maybe_merge_to_struct(%URI{host: "loaded"}, %URI{host: unloaded}, preserve_struct: true)
      iex> match?(%Ecto.Association.NotLoaded{}, merged.host)
      true

      iex> # struct first, plain-map precedence: overlay the given keys onto first
      iex> maybe_merge_to_struct(%URI{host: "a", path: "/old"}, %{path: "/new"})
      %URI{host: "a", path: "/new"}

      iex> # map first: merge as plain maps, precedence winning on shared keys
      iex> maybe_merge_to_struct(%{a: 1}, %{a: 2, b: 3})
      %{a: 2, b: 3}

      iex> # nil first: return precedence unchanged
      iex> maybe_merge_to_struct(nil, %{a: 1})
      %{a: 1}

      iex> # nil precedence: return first unchanged, for any `first` (struct, map, or other value)
      iex> maybe_merge_to_struct(%URI{host: "a"}, nil)
      %URI{host: "a"}

      iex> maybe_merge_to_struct([1, 2], nil)
      [1, 2]
  """
  def maybe_merge_to_struct(first, precedence, opts \\ [])

  # nil on either side short-circuits — MUST precede the struct/map heads below, else a struct/map `first` with nil precedence hits `struct(first, nil)` / `merge_structs_as_map(map, nil)` and crashes.
  def maybe_merge_to_struct(nil, precedence, _opts), do: precedence
  def maybe_merge_to_struct(first, nil, _opts), do: first

  def maybe_merge_to_struct(first, precedence, opts)
      when is_struct(first) and is_struct(precedence) do
    # `struct/2` can't take a struct as its fields, so convert precedence to a plain map first.
    # `struct_to_map` always drops precedence's `%NotLoaded{}`: an unloaded assoc is the ABSENCE of data, so letting it overlay would silently discard something `first` had loaded (that cost us a silently-empty markdown export, via `Activities.activity_under_object/1` merging a `Needle.Pointer` — which declares every mixin, unloaded — over a freshly-loaded object). It still honours `preserve_nils` (default true) for precedence's loaded-nils, which locality classification relies on (eg. a local object's `:peered` == nil). `preserve_struct: true` opts out for a caller that really wants precedence verbatim, `NotLoaded` included.

    precedence =
      if Keyword.get(opts, :preserve_struct, false),
        do: de_struct(precedence),
        else: struct_to_map(precedence, false, Keyword.put_new(opts, :preserve_nils, true))

    struct(first, precedence)
  end

  def maybe_merge_to_struct(first, precedence, _opts) when is_struct(first),
    do: struct(first, precedence)

  def maybe_merge_to_struct(%{} = first, precedence, _opts) do
    merged = merge_structs_as_map(first, precedence)

    # |> debug()

    case Bonfire.Common.Types.object_type_schema(first) ||
           Bonfire.Common.Types.object_type_schema(precedence) do
      type when is_atom(type) and not is_nil(type) ->
        if Types.defines_struct?(type) do
          debug("schema is available in the compiled app :-)")
          struct(type, merged)
        else
          debug(type, "schema doesn't exist in the compiled app")
          merged
        end

      other ->
        debug(other, "unknown type")
        merged
    end
  end

  def merge_structs_as_map(%{__typename: type} = target, merge)
      when not is_struct(target) and not is_struct(merge),
      do:
        Map.merge(target, merge)
        |> Map.put(:__typename, type)

  def merge_structs_as_map(target, merge)
      when is_struct(target) or is_struct(merge),
      do:
        merge_structs_as_map(
          struct_to_map(target),
          struct_to_map(merge)
        )

  def merge_structs_as_map(target, merge) when is_map(target) and is_map(merge),
    do: Map.merge(target, merge)

  @doc """
  Recursively filters `nil` and `NotLoaded` values from a map. `opts[:preserve_nils]` retains loaded-`nil` values (a *loaded* assoc that happens to be nil, e.g. a local actor's `:shared_user` or object's `:peered`); `NotLoaded` (unloaded) assocs are ALWAYS dropped.
  """
  def map_filter_empty(data, opts \\ [])

  def map_filter_empty(data, opts) when is_map(data) and not is_struct(data) do
    preserve_nils = Keyword.get(opts, :preserve_nils, false)

    data
    |> Enum.reject(fn
      {_, nil} -> not preserve_nils
      {_, %Ecto.Association.NotLoaded{}} -> true
      _ -> false
    end)
    |> Map.new()
  end

  def map_filter_empty({k, v}, _opts) do
    {k, map_filter_empty(v)}
  end

  def map_filter_empty(v, _opts) do
    filter_empty(v, nil)
  end

  @doc """
  Takes a map or keyword list, and returns a map with any atom keys converted to string keys. It can optionally do so recursively.
  """
  def stringify_keys(map, recursive \\ false)
  def stringify_keys(nil, _recursive), do: nil

  def stringify_keys(object, true) when is_map(object) or is_list(object) do
    if is_map(object) or Keyword.keyword?(object) do
      object
      |> maybe_to_map()
      |> Enum.map(fn
        {k, v} when not is_binary(k) ->
          {
            Types.maybe_to_string(k),
            stringify_keys(v, true)
          }

        {k, v} when is_map(v) or is_list(v) ->
          {
            k,
            stringify_keys(v, true)
          }

        {k, v} ->
          {
            k,
            v
          }
      end)
      |> Enum.into(%{})
    else
      object
    end
  end

  def stringify_keys(object, _) when is_map(object) or is_list(object) do
    if is_map(object) or Keyword.keyword?(object) do
      object
      |> maybe_to_map()
      |> Enum.map(fn {k, v} -> {Types.maybe_to_string(k), v} end)
      |> Enum.into(%{})
    else
      object
    end
  end

  # Walk a list and stringify the keys of any map members
  # def stringify_keys([head | rest], recursive) do
  #   [stringify_keys(head, recursive) | stringify_keys(rest, recursive)]
  # end

  def stringify_keys(not_a_map, _recursive) do
    # warn(not_a_map, "Cannot stringify this object's keys")
    not_a_map
  end

  @doc """
  Params as a form would send them: keys written as input names (`"ui[theme][name]"`) nested into maps, as a browser's form submission is.

  For params that arrive flat, such as the values of a button that saves on click (`phx-value-<input name>`), so they can go wherever a form's params go. Keys that are not input names are kept as they are, and merged with the nested ones.

  ## Examples

      iex> as_form_params(%{"notifications[email][react]" => "true", "scope" => "user"})
      %{"notifications" => %{"email" => %{"react" => "true"}}, "scope" => "user"}

      iex> as_form_params(%{"a" => %{"b" => "1"}, "a[c]" => "2"})
      %{"a" => %{"b" => "1", "c" => "2"}}

      iex> as_form_params(%{"plain" => "1"})
      %{"plain" => "1"}
  """
  def as_form_params(params) when is_map(params) do
    {input_names, rest} =
      Enum.split_with(params, fn {key, value} ->
        is_binary(key) and String.contains?(key, "[") and is_binary(value)
      end)

    case input_names do
      [] ->
        params

      input_names ->
        # the decoder a form submission goes through, so nesting cannot differ from a form's
        deep_merge(Map.new(rest), input_names |> URI.encode_query() |> Plug.Conn.Query.decode())
    end
  end

  @doc "Takes a data structure and converts any keys in maps to (previously defined) atoms, recursively. By default any unknown string keys will be discarded. It can optionally also convert string values to known atoms as well."
  def input_to_atoms(
        data,
        opts \\ []
      )

  def input_to_atoms(data, opts) do
    opts =
      opts
      |> Keyword.put_new(:discard_unknown_keys, true)
      |> Keyword.put_new(:values, false)
      |> Keyword.put_new(:also_discard_unknown_nested_keys, true)
      # |> Keyword.put_new(:nested_discard_unknown, false)
      |> Keyword.put_new(:to_snake, false)
      |> Keyword.put_new(:values_to_integers, false)

    input_to_atoms(
      data,
      opts[:discard_unknown_keys],
      opts[:values],
      opts[:also_discard_unknown_nested_keys],
      false,
      opts[:to_snake],
      opts[:values_to_integers]
    )
  end

  @doc """
  Turns the keys of a map or list (recursively) into atoms, creating those that don't exist yet, with an error in the logs for each one created at runtime.

  Only do this with data whose keys are defined in the code (see `Bonfire.Common.Types.naughty_to_atom!/1`, which is also what to use for a single string). For anything user generated or coming from an HTTP request or socket, see `input_to_atoms/2`.

      iex> naughty_to_atoms!(%{"some_atom" => %{"another" => "text"}})
      %{some_atom: %{another: "text"}}
  """
  def naughty_to_atoms!(data, _opts \\ []) when is_map(data) or is_list(data),
    do: input_to_atoms(data, false, false, false, true, false, false)

  # only `naughty_to_atoms!/2` passes `force`
  defp key_to_atom(k, true = force, _to_snake) when is_binary(k),
    # calls of `naughty_to_atoms!/2` are what gets reported
    # credo:disable-for-next-line Jump.CredoChecks.ForbiddenFunction
    do: Types.maybe_to_module(k, force) || Types.naughty_to_atom!(k)

  defp key_to_atom(k, force, to_snake), do: Types.maybe_to_atom_or_module(k, force, to_snake)

  defp input_to_atoms(
         enum,
         discard_unknown_keys,
         including_values,
         also_discard_unknown_nested_keys,
         force,
         to_snake,
         values_to_integers
       )

  defp input_to_atoms(data, _, _, _, _, _, _) when is_struct(data) do
    # skip structs
    data
  end

  defp input_to_atoms(
         %{} = data,
         true = _discard_unknown_keys,
         including_values,
         also_discard_unknown_nested_keys,
         force,
         to_snake,
         values_to_integers
       ) do
    # turn any keys into atoms (if such atoms already exist) and discard the rest
    # (`maybe_to_atom_or_module` returns nil for unknown keys, and `is_atom(nil)` is
    # true, so nil must be excluded or unknown keys end up kept under a nil key)
    :maps.filter(
      fn k, _v -> is_atom(k) and not is_nil(k) end,
      data
      # `__struct__` would let client input forge a struct
      |> Map.drop(["_csrf_token", "_persistent_id", "__struct__"])
      |> Map.new(fn {k, v} ->
        {
          key_to_atom(k, force, to_snake),
          if(also_discard_unknown_nested_keys,
            do:
              input_to_atoms(
                v,
                true,
                including_values,
                true,
                force,
                to_snake,
                values_to_integers
              ),
            else:
              input_to_atoms(
                v,
                false,
                including_values,
                false,
                force,
                to_snake,
                values_to_integers
              )
          )
        }
      end)
    )
  end

  defp input_to_atoms(
         %{} = data,
         false = _discard_unknown_keys,
         including_values,
         also_discard_unknown_nested_keys,
         force,
         to_snake,
         values_to_integers
       ) do
    data
    |> Map.drop(["_csrf_token", "__struct__"])
    |> Map.new(fn {k, v} ->
      {
        key_to_atom(k, force, to_snake) || k,
        input_to_atoms(
          v,
          false,
          including_values,
          also_discard_unknown_nested_keys,
          force,
          to_snake,
          values_to_integers
        )
      }
    end)
  end

  defp input_to_atoms(
         list,
         true = _discard_unknown_keys,
         including_values,
         also_discard_unknown_nested_keys,
         force,
         to_snake,
         values_to_integers
       )
       when is_list(list) do
    if Keyword.keyword?(list) and list != [] do
      Map.new(list)
      |> input_to_atoms(
        true,
        including_values,
        also_discard_unknown_nested_keys,
        force,
        to_snake,
        values_to_integers
      )
    else
      Enum.map(
        list,
        &input_to_atoms(
          &1,
          false,
          including_values,
          also_discard_unknown_nested_keys,
          force,
          to_snake,
          values_to_integers
        )
      )
    end
  end

  defp input_to_atoms(
         list,
         false = _discard_unknown_keys,
         including_values,
         also_discard_unknown_nested_keys,
         force,
         to_snake,
         values_to_integers
       )
       when is_list(list) do
    if Keyword.keyword?(list) and list != [] do
      Map.new(list)
      |> input_to_atoms(
        false,
        including_values,
        also_discard_unknown_nested_keys,
        force,
        to_snake,
        values_to_integers
      )
    else
      Enum.map(
        list,
        &input_to_atoms(
          &1,
          false,
          including_values,
          also_discard_unknown_nested_keys,
          force,
          to_snake,
          values_to_integers
        )
      )
    end
  end

  # defp input_to_atoms(
  #       {key, val},
  #       discard_unknown_keys,
  #       including_values,
  #       also_discard_unknown_nested_keys,
  #       force,
  #       to_snake,
  #       values_to_integers
  #     )

  defp input_to_atoms(
         other,
         discard_unknown_keys,
         including_values,
         also_discard_unknown_nested_keys,
         force,
         to_snake,
         values_to_integers
       ),
       do:
         input_to_value(
           other,
           discard_unknown_keys,
           including_values,
           also_discard_unknown_nested_keys,
           force,
           to_snake,
           values_to_integers
         )

  @doc """
  Converts input to value based on the provided options.

  ## Examples

      iex> input_to_value("42", false, true, nil, true, nil, true)
      42

      iex> input_to_value("Bonfire.Common", false, true, nil, true, nil, false)
      Bonfire.Common

      iex> input_to_value("bonfire_common", false, true, nil, true, nil, false)
      :bonfire_common

      iex> input_to_value("unknown_example_string", false, true, nil, true, nil, false)
      "unknown_example_string"
  """
  # support truthy/falsy values
  def input_to_value("nil", _, true = _including_values, _, _, _, _), do: nil
  def input_to_value("false", _, true = _including_values, _, _, _, _), do: false
  def input_to_value("true", _, true = _including_values, _, _, _, _), do: true

  def input_to_value(
        v,
        _,
        true = _including_values,
        _,
        force,
        _to_snake,
        true = _values_to_integers
      )
      when is_binary(v) do
    Types.maybe_to_integer(v, nil) || value_to_atom(v, force)
  end

  def input_to_value(v, _, true = _including_values, _, force, _to_snake, _values_to_integers)
      when is_binary(v) do
    value_to_atom(v, force)
  end

  def input_to_value(v, _, _, _, _, _, true = _values_to_integers) when is_binary(v),
    do: Types.maybe_to_integer(v, nil) || v

  def input_to_value(v, _, _, _, _, _, _), do: v

  # a value only becomes a module when `force` is true (code-defined input), otherwise a string naming a module stays a string, so client input cannot forge a module reference
  defp value_to_atom(v, force) do
    mod = if force == true, do: Types.maybe_to_module(v, force)

    mod ||
      case Types.maybe_to_atom(v) do
        atom when is_atom(atom) and not is_nil(atom) ->
          if String.starts_with?(Atom.to_string(atom), "Elixir."), do: v, else: atom

        other ->
          other
      end || v
  end

  @doc """
  Takes a data structure and recursively converts any known keys to atoms and then tries to
  recursively convert any maps to structs, using hints in the data (eg. `__type` or `index_type` fields) or related schemas (eg. mixins).

  NOTE: you may want to call `input_to_atoms/2` on the data first if it contains string keys instead of atoms.

  ## Examples


      iex> # Nested maps with `index_type` or `__typename`
      iex> maybe_to_structs(%{
      ...>   index_type: "Bonfire.Data.Identity.User",
      ...>   id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>   character: %{
      ...>     __typename: Bonfire.Data.Identity.Character,
      ...>     id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>     username: "test"
      ...>   }
      ...> })
      %Bonfire.Data.Identity.User{
        id: "01JB4E8T1H928QC6E1MP1XDZD8",
        character: %Bonfire.Data.Identity.Character{
          id: "01JB4E8T1H928QC6E1MP1XDZD8",
          username: "test"
        }
      }
      iex> # Nested maps with `index_type` on top-level and nested mixin with no hint of type (gets inferred from the parent schema)
      iex> maybe_to_structs(%{
      ...>   index_type: "Bonfire.Data.Identity.User",
      ...>   id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>   character: %{
      ...>     id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>     username: "test"
      ...>   }
      ...> })
      %Bonfire.Data.Identity.User{
        id: "01JB4E8T1H928QC6E1MP1XDZD8",
        character: %Bonfire.Data.Identity.Character{
          id: "01JB4E8T1H928QC6E1MP1XDZD8",
          username: "test"
        }
      }

      iex> # Nested maps with `index_type` on top-level and nested mixin with no ID (gets inferred from the parent schema)
      iex> maybe_to_structs(%{
      ...>   index_type: "Bonfire.Data.Identity.User",
      ...>   id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>   character: %{
      ...>     __typename: Bonfire.Data.Identity.Character,
      ...>     username: "test"
      ...>   }
      ...> })
      %Bonfire.Data.Identity.User{
        id: "01JB4E8T1H928QC6E1MP1XDZD8",
        character: %Bonfire.Data.Identity.Character{
          id: "01JB4E8T1H928QC6E1MP1XDZD8",
          username: "test"
        }
      }

      iex> # Nested maps with `index_type` on top-level and nested mixin with no hint of type or ID (both get inferred from the parent schema)
      iex> maybe_to_structs(%{
      ...>   index_type: "Bonfire.Data.Identity.User",
      ...>   id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>   character: %{
      ...>     username: "test"
      ...>   }
      ...> })
      %Bonfire.Data.Identity.User{
        id: "01JB4E8T1H928QC6E1MP1XDZD8",
        character: %Bonfire.Data.Identity.Character{
          id: "01JB4E8T1H928QC6E1MP1XDZD8",
          username: "test"
        }
      }

      iex> # Nested maps with type override for the top level
      iex> maybe_to_structs(%{
      ...>   index_type: "Bonfire.Data.Identity.User",
      ...>   id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>   character: %{
      ...>     __typename: Bonfire.Data.Identity.Character,
      ...>     id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>     username: "test"
      ...>   }
      ...> }, Needle.Pointer)
      %Needle.Pointer{
        id: "01JB4E8T1H928QC6E1MP1XDZD8",
        character: %Bonfire.Data.Identity.Character{
          id: "01JB4E8T1H928QC6E1MP1XDZD8",
          username: "test"
        }
      }

      iex> # Struct with nested map with `__typename`
      iex> maybe_to_structs(%Bonfire.Data.Identity.User{
      ...>   id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>   character: %{
      ...>     __typename: Bonfire.Data.Identity.Character,
      ...>     id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>     username: "test"
      ...>   }
      ...> })
      %Bonfire.Data.Identity.User{
        id: "01JB4E8T1H928QC6E1MP1XDZD8",
        character: %Bonfire.Data.Identity.Character{
          id: "01JB4E8T1H928QC6E1MP1XDZD8",
          username: "test"
        }
      }
  """

  def maybe_to_structs(data, top_level_type \\ nil, parent_schema_throuple \\ nil)

  # Handle collections (lists, etc)
  def maybe_to_structs(list, top_level_type, parent_schema_throuple) when is_list(list) do
    Enum.map(list, &maybe_to_structs(&1, top_level_type, parent_schema_throuple))
  end

  # Handle maps (including those with type hints)
  def maybe_to_structs(%{} = data, top_level_type, parent_schema_throuple) do
    # infer mixins when recursing
    data = maybe_add_mixin(data, parent_schema_throuple)
    type = top_level_type || Types.maybe_to_module(schema_type(data))
    id = id(data)

    # First recursively process all nested values
    #  because can't enumerate a struct
    struct_to_map(data)
    |> Map.new(fn {k, v} ->
      #  passing current type as parent of next level
      {k, maybe_to_structs(v, nil, {type, id, k})}
    end)
    # Convert to struct if possible
    |> maybe_to_struct(type)
  end

  def maybe_to_structs(v, _, _), do: v

  # Adds parent ID to map if it represents a mixin of the parent schema.
  defp maybe_add_mixin(%{} = data, {parent_type, parent_id, assoc_key})
       when not is_nil(parent_type) do
    # debug(assoc_key, inspect(parent_type))

    if function_exported?(parent_type, :__schema__, 1) do
      if module =
           Bonfire.Common.Needles.Tables.maybe_assoc_mixin_module(assoc_key, parent_type) do
        data
        |> Map.put(:__typename, module)
        |> maybe_put(:id, parent_id)
      end
    end || data
  end

  defp maybe_add_mixin(data, _parent_schema_throuple), do: data

  @doc """
  Takes a data structure and tries to convert it to a struct, using the optional type provided or some hints in the data (eg. `__type` or `index_type` fields).

  NOTE: you may want to call `input_to_atoms/2` on the data first if it contains string keys instead of atoms.

  ## Examples

      iex> # Convert map with `index_type` to struct (and leave nested map alone, hint: use `maybe_to_structs/1` to also process nested data)
      iex> maybe_to_struct(%{
      ...>   index_type: "Bonfire.Data.Identity.User",
      ...>   id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>   character: %{
      ...>     id: "01JB4E8T1H928QC6E1MP1XDZD8",
      ...>     username: "test"
      ...>   }
      ...> })
      %Bonfire.Data.Identity.User{
        id: "01JB4E8T1H928QC6E1MP1XDZD8",
        character: %{
          id: "01JB4E8T1H928QC6E1MP1XDZD8",
          username: "test"
        }
      }

      iex> # Map to a specific struct (ignores hints in data)
      iex> maybe_to_struct(%{
      ...>   index_type: "Bonfire.Data.Identity.User",
      ...>   id: "01JB4E8T1H928QC6E1MP1XDZD8"
      ...> }, Bonfire.Data.Identity.Character)
      %Bonfire.Data.Identity.Character{
        id: "01JB4E8T1H928QC6E1MP1XDZD8"
      }

      iex> # Struct to a different structm a VERBATIM re-type by default (carries fields over), so we
      iex> # assert the type + id rather than full-struct equality (unloaded assocs keep the source's owner)
      iex> r = maybe_to_struct(%Bonfire.Data.Identity.User{id: "01JB4E8T1H928QC6E1MP1XDZD8"}, Bonfire.Data.Identity.Character)
      iex> {r.__struct__, r.id}
      {Bonfire.Data.Identity.Character, "01JB4E8T1H928QC6E1MP1XDZD8"}

  """
  def maybe_to_struct(obj, type \\ nil, opts \\ [])

  # Already the correct struct type
  def maybe_to_struct(%struct_type{} = obj, target_type, _opts)
      when target_type == struct_type,
      do: obj

  # Convert between struct types. Defaults to a VERBATIM copy (`preserve_struct: true` → `de_struct/1`): every field is carried over (incl. loaded-`nil` assocs like a local actor's `:shared_user` == nil), so re-typing (e.g. resolving a Pointer to its concrete type) never drops a loaded value and forces a downstream re-preload/raise. Pass `preserve_struct: false` for a FILTERED copy via `struct_to_map/3` (drops empties; `preserve_nils: true` then keeps loaded-nils), do this from MERGE call sites so they don't inherit the verbatim default.
  def maybe_to_struct(obj, type, opts) when is_struct(obj) do
    if Keyword.get(opts, :preserve_struct, true) do
      maybe_to_struct(de_struct(obj), type, opts)
    else
      maybe_to_struct(struct_to_map(obj, false, opts), type, opts)
    end
  end

  # Handle string type names
  def maybe_to_struct(obj, type, opts) when is_binary(type) do
    case Types.maybe_to_module(type) do
      module when is_atom(module) -> maybe_to_struct(obj, module, opts)
      _ -> obj
    end
  end

  # Try inferring type from data if no explicit type provided
  def maybe_to_struct(obj, nil, opts) do
    case schema_type(obj) do
      nil -> obj
      type -> maybe_to_struct(obj, type, opts)
    end
  end

  # Convert to struct if module exists (`obj` is already a map here — `opts` were applied above)
  def maybe_to_struct(obj, type, _opts) when is_atom(type) do
    if Extend.module_exists?(type) do
      struct(type, obj)
    else
      obj
    end
  end

  # Fallback for no conversion
  def maybe_to_struct(obj, _type, _opts), do: obj

  @doc "Infer the struct or schema type from a map"
  def schema_type(%type{}), do: type
  def schema_type(%{__struct__: type}) when not is_nil(type), do: type
  def schema_type(%{__typename: type}) when not is_nil(type), do: type
  def schema_type(%{index_type: type}) when not is_nil(type), do: type
  def schema_type(_), do: nil

  # @doc """
  # Converts a map to a struct (based on MIT licensed function by Kum Sackey)
  # """
  # def struct_from_map(a_map, as: a_struct) do
  #   keys = Map.keys(Map.delete(a_struct, :__struct__))
  #   # Process map, checking for both string / atom keys
  #   for(
  #     key <- keys,
  #     into: %{},
  #     do: {key, Map.get(a_map, key) || Map.get(a_map, to_string(key))}
  #   )
  #   |> Map.merge(a_struct, ...)
  # end

  @doc """
  Counts the number of items in an enumerable that satisfy the given function.

  ## Examples

      iex> Bonfire.Common.Enums.count_where([1, 2, 3, 4, 5], fn x -> rem(x, 2) == 0 end)
      2

      iex> Bonfire.Common.Enums.count_where([:ok, :error, :ok], &(&1 == :ok))
      2
  """
  def count_where(collection, function \\ &is_nil/1) do
    Enum.reduce(collection, 0, fn item, count ->
      if function.(item), do: count + 1, else: count
    end)
  end

  @doc """
  Like `Enum.group_by/3`, except children are required to be unique (will throw otherwise!) and the resulting map does not wrap each item in a list.

  ## Examples

      iex> Bonfire.Common.Enums.group([1, 2, 3], fn x -> x end)
      %{1 => 1, 2 => 2, 3 => 3}

      > Bonfire.Common.Enums.group([:a, :b, :b, :c], fn x -> x end)
      ** (throw) "Expected a unique value"
  """
  def group([], fun) when is_function(fun, 1), do: %{}

  def group(list, fun)
      when is_list(list) and is_function(fun, 1),
      do: group(list, %{}, fun)

  defp group([x | xs], acc, fun),
    do: group(xs, group_item(fun.(x), x, acc), fun)

  defp group([], acc, _), do: acc

  defp group_item(key, _value, acc)
       when is_map_key(acc, key),
       do: throw("Expected a unique value")

  defp group_item(key, value, acc),
    do: Map.put(acc, key, value)

  @doc """
  Groups an enumerable by a function that returns key-value pairs, ensuring that keys are unique.

  ## Examples

      iex> Bonfire.Common.Enums.group_map([:a, :b, :c], fn x -> {x, to_string(x)} end)
      %{a: "a", b: "b", c: "c"}

      > Bonfire.Common.Enums.group_map([1, 2, 2, 3], fn x -> {x, x * 2} end)
      ** (throw) "Expected a unique value"
  """
  def group_map([], fun) when is_function(fun, 1), do: %{}

  def group_map(list, fun)
      when is_list(list) and is_function(fun, 1),
      do: group_map(list, %{}, fun)

  defp group_map([x | xs], acc, fun),
    do: group_map(xs, group_map_item(fun.(x), acc), fun)

  defp group_map([], acc, _), do: acc

  defp group_map_item({key, _value}, acc)
       when is_map_key(acc, key),
       do: throw("Expected a unique value")

  defp group_map_item({key, value}, acc),
    do: Map.put(acc, key, value)

  @doc """
  Filters the given value or enumerable and if it contains any `:error` tuple, return an `:error` tuple with a list of error values, other return an `:ok` tuple with a list of values.

  ## Examples

      iex> Bonfire.Common.Enums.all_oks_or_error([{:ok, 1}, {:error, "failed"}])
      {:error, ["failed"]}

      iex> Bonfire.Common.Enums.all_oks_or_error([{:ok, 2}, {:ok, 3}])
      {:ok, [2, 3]}

      iex> Bonfire.Common.Enums.all_oks_or_error({:error, "failed"})
      {:error, ["failed"]}

      iex> Bonfire.Common.Enums.all_oks_or_error({:ok, 1})
      {:ok, [1]}
  """
  def all_oks_or_error(enum) when is_list(enum) or is_map(enum) do
    case enum
         |> Enum.group_by(&elem(&1, 0), &elem(&1, 1)) do
      %{error: errors} -> {:error, errors}
      %{ok: results} -> {:ok, results}
      empty when empty == %{} -> {:ok, nil}
    end
  end

  def all_oks_or_error({:ok, val}), do: {:ok, List.wrap(val)}
  def all_oks_or_error({:error, val}), do: {:error, List.wrap(val)}
  def all_oks_or_error(val), do: {:error, List.wrap(val)}

  @doc """
  Reduces a list of result tuples to the first `{:ok, _}`, or the last element (typically an
  `{:error, _}`) if none are ok. Use to combine several independent operations into one result where
  succeeding at *any* of them is enough.

  ## Examples

      iex> Bonfire.Common.Enums.first_ok_or_error([{:error, "a"}, {:ok, 2}, {:error, "b"}])
      {:ok, 2}

      iex> Bonfire.Common.Enums.first_ok_or_error([{:error, "a"}, {:error, "b"}])
      {:error, "b"}
  """
  def first_ok_or_error(results) when is_list(results) do
    Enum.find(results, List.last(results), &match?({:ok, _}, &1))
  end

  @doc """
  The strict sibling of `first_ok_or_error/1`: the first result, but only when EVERY result is an `{:ok, _}`, else an `{:error, _}` listing what failed (as `all_oks_or_error/1` does). Use to combine several operations that all have to succeed for the whole to count, while still returning one operation's result rather than a list.

  ## Examples

      iex> Bonfire.Common.Enums.first_ok_if_all_ok([{:ok, 1}, {:ok, 2}])
      {:ok, 1}

      iex> Bonfire.Common.Enums.first_ok_if_all_ok([{:ok, 1}, {:error, "b"}])
      {:error, ["b"]}
  """
  def first_ok_if_all_ok(results) when is_list(results) do
    with {:ok, _} <- all_oks_or_error(results), do: List.first(results)
  end

  @doc """
  Checks if there are any `:ok` tuples in the enumerable.

  ## Examples

      iex> Bonfire.Common.Enums.has_ok?([{:ok, 1}, {:error, "failed"}])
      true

      iex> Bonfire.Common.Enums.has_ok?([{:error, "failed"}])
      false
  """
  def has_ok?({:ok, inner}) when is_list(inner) or is_tuple(inner), do: not has_error?(inner)
  def has_ok?({:ok, _}), do: true
  def has_ok?({:error, _}), do: false

  def has_ok?(enum) do
    has_tuple_key?(enum, :ok)
  end

  @doc """
  Returns true only if the value explicitly contains an `:error` result tuple.

  Checks if there are any `:error` tuples in the enumerable.

  ## Examples

      iex> Bonfire.Common.Enums.has_error?([{:ok, 1}, {:error, "failed"}])
      true

      iex> Bonfire.Common.Enums.has_error?([{:ok, 1}])
      false
  """
  def has_error?({:error, _}), do: true
  def has_error?({:ok, _}), do: false
  def has_error?(list) when is_list(list), do: Enum.any?(list, &has_error?/1)
  def has_error?(_), do: false

  # TODO: unreachable, as the clause above matches everything; kept for reference of the `has_tuple_key?/2` based check
  # def has_error?(enum) do
  #   has_tuple_key?(enum, :error)
  # end

  @doc """
  Checks if all tuples in the enumerable are `:ok`.

  ## Examples

      iex> Bonfire.Common.Enums.all_ok?([{:ok, 1}, {:ok, 2}])
      true

      iex> Bonfire.Common.Enums.all_ok?([{:ok, 1}, {:error, "failed"}])
      false
  """
  def all_ok?(enum) do
    !has_error?(enum)
  end

  @doc """
  Checks if there are any tuples with the given key in the enumerable.

  ## Examples

      iex> Bonfire.Common.Enums.has_tuple_key?([{:ok, 1}, {:error, "failed"}], :ok)
      true

      iex> Bonfire.Common.Enums.has_tuple_key?([{:ok, 1}], :error)
      false
  """
  def has_tuple_key?(enum, key) do
    Enum.any?(enum, fn
      {i_key, _} -> i_key == key
      _ -> false
    end)
  end

  @doc """
  Unwraps tuples from a list of responses based on the specified key.

  ## Examples

      iex> Bonfire.Common.Enums.unwrap_tuples([{:ok, 1}, {:error, "failed"}, {:ok, 2}], :ok)
      [1, 2]

      iex> Bonfire.Common.Enums.unwrap_tuples([{:ok, 1}, {:error, "failed"}], :error)
      ["failed"]
  """
  def unwrap_tuples(enum, key) do
    # TODO: optimise & dedup all_oks_or_error?
    Enum.filter(enum, fn resp -> elem(resp, 0) == key end)
    |> Enum.map(fn v -> elem(v, 1) end)
    |> Enum.uniq()
    |> filter_empty(nil)
  end

  @doc """
  Ensures that the given keys in the map are not nil, replacing nil values with their provided defaults.

  ## Examples

      iex> set_default_values(%{"avatar" => nil, "locked" => nil}, %{"avatar" => "", "locked" => false})
      %{"avatar" => "", "locked" => false}

      iex> set_default_values(%{"avatar" => "a.png"}, %{"avatar" => ""})
      %{"avatar" => "a.png"}

  """
  def set_default_values(map, defaults) when is_map(map) and is_map(defaults) do
    Enum.reduce(defaults, map, fn {key, default}, acc ->
      Map.update(acc, key, default, fn
        nil -> default
        val -> val
      end)
    end)
  end

  # Check if all keys are atoms
  def atom_keys?(map) when is_map(map) do
    map |> Map.keys() |> Enum.all?(&is_atom/1)
  end

  # Check if all keys are strings
  def string_keys?(map) when is_map(map) do
    map |> Map.keys() |> Enum.all?(&is_binary/1)
  end

  @doc """
  Arithmetic mean of a list of numbers (0 for an empty list), rounded by default (pass `round: false` for the exact float).

  ## Examples

      iex> avg([1, 2, 3, 4])
      3

      iex> avg([1, 2], round: false)
      1.5

      iex> avg([])
      0
  """
  def avg(list, opts \\ [])
  def avg([], _opts), do: 0

  def avg(list, opts) when is_list(list),
    do: maybe_round(Enum.sum(list) / length(list), opts)

  @doc """
  The `p`th percentile (0-100) of a list of numbers, with linear interpolation between ranks (0 for an empty list), rounded by default (pass `round: false` for the exact value).

  ## Examples

      iex> percentile([1, 2, 3, 4, 5], 50)
      3

      iex> percentile([1, 2, 3, 4], 50)
      3

      iex> percentile([1, 2, 3, 4], 50, round: false)
      2.5

      iex> percentile([10, 20], 95)
      20

      iex> percentile([], 99)
      0
  """
  def percentile(list, p, opts \\ [])
  def percentile([], _p, _opts), do: 0

  def percentile(list, p, opts) when is_list(list) and is_number(p) do
    sorted = Enum.sort(list)
    k = (length(sorted) - 1) * p / 100
    f = floor(k)
    c = ceil(k)

    value =
      if f == c do
        Enum.at(sorted, round(k))
      else
        lower = Enum.at(sorted, f)
        upper = Enum.at(sorted, c)
        lower + (upper - lower) * (k - f)
      end

    maybe_round(value, opts)
  end

  defp maybe_round(value, opts) do
    if Keyword.get(opts, :round, true), do: round(value), else: value
  end
end
