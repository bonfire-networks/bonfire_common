defmodule Bonfire.Common.Settings.Baseline do
  @moduledoc """
  What the layers below the instance's stored settings hold, for every key those settings overwrite: the config files, then the environment (`config/runtime.exs`, which fills the app config at boot), then the instance's stored settings, each overwriting the one below in the app config.

  The stored settings are written over the app config (at boot, `Bonfire.Common.Settings.LoadInstanceConfig`, and on every instance write, `Bonfire.Common.Settings`), so what was there is gone from it. This keeps what was, per key, taken just before the first overwrite: `snapshot/1`. Removing the instance's setting then puts it back (`restore/2`), with no restart, and a key that nothing set below is deleted as before. `overridden?/2` says whether a key holds an instance value now, which is how a secret read tells the instance's ciphertext from the plain value of the layer below.

  It is kept in the application environment of `:bonfire_settings_baseline`: one key for each app, holding a tree of maps by the keys of the settings, with an entry (`{:value, v}`, or `:none`) as each leaf. There is an entry for each overwritten key that a lower layer held a value for, and for each key that opts in with `track_overrides: true` or is a secret (`Bonfire.Common.ConfigSettingsRegistry.tracked?/1`), whether or not a lower layer held one. Any other key that nothing set below has no entry, and is just deleted when removed. A key holds an entry or a level of keys, not both: a key is not recorded when an entry is already at it or above it, or below it.

  So a lookup is one ETS read, and copies that app's recorded tree (small: only the keys the instance overwrote). Lookups happen only on a secret's read and on an admin's removal, and a write or a removal (the admin's, rarely) never touches a term that every process may hold.
  """
  alias Bonfire.Common.Config

  @store :bonfire_settings_baseline

  @doc """
  Records the current app config value of every key in the settings tree (`%{otp_app => settings}` or `[otp_app: settings]`, as stored), for the keys not recorded yet. Call it just before the tree is put in the config. Cost: for each key of the tree, one read of the app's recorded tree (a copy of it), and one write for each key new to it.

  `stored_before` is what the instance had stored before the write that is being put in the config (`nil` at boot, when the config still holds only the layers below): a key it already held was overwritten in the config by an earlier write, so what the config holds for it is not a lower layer, and it is not recorded now (a key of the lower layers was recorded then).
  """
  @spec snapshot(map | keyword, map | keyword | nil) :: :ok
  def snapshot(tree, stored_before \\ nil)

  def snapshot(tree, stored_before) when is_map(tree) or is_list(tree) do
    Enum.each(tree, fn
      {otp_app, subtree} when is_atom(otp_app) ->
        snapshot_app(otp_app, [], subtree, stored_before)

      _ ->
        :skip
    end)
  end

  def snapshot(_, _), do: :ok

  # the same walk as `Bonfire.Common.Config.put_tree/2`: maps and keyword lists are subtrees, anything else (an empty list too) is a value
  defp snapshot_app(otp_app, keys, tree, before)
       when is_map(tree) and not is_struct(tree) and map_size(tree) > 0,
       do:
         Enum.each(tree, fn {key, value} ->
           snapshot_app(otp_app, keys ++ [key], value, before)
         end)

  defp snapshot_app(otp_app, keys, [_ | _] = tree, before) do
    if Keyword.keyword?(tree),
      do:
        Enum.each(tree, fn {key, value} -> snapshot_app(otp_app, keys ++ [key], value, before) end),
      else: record(otp_app, keys, before)
  end

  defp snapshot_app(otp_app, keys, _leaf, before), do: record(otp_app, keys, before)

  # a key that the instance's settings have no path for (the app itself) is nothing to record
  defp record(_otp_app, [], _before), do: :ok

  defp record(otp_app, keys, before) do
    if not recorded?(otp_app, keys) and not stored_before?(before, [otp_app | keys]) do
      case current(otp_app, keys) do
        {:value, _} = held ->
          Config.put_nested(@store, [otp_app | keys], held)

        # nothing below: kept only for a key that opts in (see `Bonfire.Common.ConfigSettingsRegistry.tracked?/1`), as the others are deleted when removed whether or not this says so
        :none ->
          if Bonfire.Common.ConfigSettingsRegistry.tracked?([otp_app | keys]),
            do: Config.put_nested(@store, [otp_app | keys], :none)
      end
    end

    :ok
  end

  # The record is a tree of maps under the app: an entry (`{:value, v}` or `:none`) is a leaf, so a key cannot hold an entry and have entries below it. A key counts as recorded when an entry is at it or above it (which holds the whole value, the key's included), or when entries are below it (which were recorded from the same lower layers, and a write of the key itself would hide them).
  defp recorded?(otp_app, keys),
    do: do_recorded?(Config.get_config(otp_app, nil, @store), keys)

  defp do_recorded?(nil, _keys), do: false
  defp do_recorded?(%{}, []), do: true

  defp do_recorded?(%{} = level, [key | rest]),
    do: do_recorded?(Map.get(level, key), rest)

  defp do_recorded?(_entry, _keys), do: true

  # the entry at the key, or `:error` when there is none there: a level of entries below the key is not an entry of the key
  defp entry(otp_app, keys) do
    case Bonfire.Common.Enums.fetch_in(Config.get_config(otp_app, nil, @store), keys) do
      {:ok, %{}} -> :error
      {:ok, entry} when entry != nil -> {:ok, entry}
      _ -> :error
    end
  end

  # keys are atoms in what is loaded, and may be strings in what came from the database
  defp stored_before?(_value, []), do: true
  defp stored_before?(nil, _path), do: false

  defp stored_before?(%{} = map, [key | rest]) when not is_struct(map) do
    case Map.fetch(map, key) do
      {:ok, v} ->
        stored_before?(v, rest)

      :error ->
        is_atom(key) and match?({:ok, _}, Map.fetch(map, to_string(key))) and
          stored_before?(Map.fetch!(map, to_string(key)), rest)
    end
  end

  # a keyword list only has atom keys
  defp stored_before?([_ | _] = list, [key | rest]) when is_atom(key) do
    Keyword.keyword?(list) and match?({:ok, _}, Keyword.fetch(list, key)) and
      stored_before?(Keyword.fetch!(list, key), rest)
  end

  defp stored_before?(_other, _path), do: false

  defp current(otp_app, [first | rest]) do
    with {:ok, value} <- Application.fetch_env(otp_app, first),
         {:ok, value} <- Bonfire.Common.Enums.fetch_in(value, rest) do
      {:value, value}
    else
      _ -> :none
    end
  end

  @doc "Whether the key holds a value of the instance's stored settings (one was recorded and not restored since). Exact for a key that opts in with `track_overrides: true` at a read site and for a secret key, which are recorded even when no lower layer held a value. For any other key, only when a lower layer held a value."
  @spec overridden?(atom, [term]) :: boolean
  def overridden?(otp_app, keys), do: entry(otp_app, keys) != :error

  @doc "What the layers below held for the key: `{:ok, value}`, or `:none` when nothing, or `:error` when it is not overridden."
  @spec get(atom, [term]) :: {:ok, term} | :none | :error
  def get(otp_app, keys) do
    case entry(otp_app, keys) do
      {:ok, {:value, value}} -> {:ok, value}
      {:ok, :none} -> :none
      :error -> :error
    end
  end

  @doc """
  After the instance's setting at `keys` (and every key below it) was removed from the app config: puts back what the layers below held, key by key, and forgets the record. A key that nothing set below stays deleted. Cost: one read of the app's recorded keys (a copy of that small subtree), one config write for each key put back, and one write to forget them.
  """
  @spec restore(atom, [term]) :: :ok
  def restore(otp_app, keys) do
    with {:ok, %{} = below} <-
           Bonfire.Common.Enums.fetch_in(Config.get_config(otp_app, nil, @store), keys) do
      for {recorded, held} <- entries(below, keys),
          {:value, value} <- [held],
          do: Config.put(recorded, value, otp_app)

      Config.delete_nested(@store, [otp_app | keys])
    else
      # an entry at the key itself: its value is the whole of what was below, the key's children included
      {:ok, {:value, value}} ->
        Config.put(keys, value, otp_app)
        Config.delete_nested(@store, [otp_app | keys])

      {:ok, :none} ->
        Config.delete_nested(@store, [otp_app | keys])

      _ ->
        :ok
    end

    :ok
  end

  defp entries(%{} = level, keys),
    do: Enum.flat_map(level, fn {key, below} -> entries(below, keys ++ [key]) end)

  defp entries(entry, keys), do: [{keys, entry}]
end
