# SPDX-License-Identifier: AGPL-3.0-only
defmodule Bonfire.Common.SettingsHookModule do
  @moduledoc """
  A global registry of modules that follow a setting: they process its stored value when it is read (`settings_loaded/2`), and they react when it is written at instance scope (`settings_set/2`). A module implements either callback, or both, besides `settings_hook_paths/0`.

  A setting's meaning belongs to the extension that owns it: the compiled pattern behind a user's filtered keywords is `bonfire_boundaries`'. `Bonfire.Common.Settings` cannot name that extension, which depends on it, so each module declares the paths it follows here instead, and `Settings` asks this registry. Same reasoning as `Bonfire.Common.FeedFilterModule`.

  ## Read: `settings_loaded/2`

  A hook receives the stored value at one of its paths and returns the value to use in its place. It runs on a copy of the stored data, on every read of that path's otp_app (the first element of the path), so it must be cheap: cache anything expensive, keyed by the value. Nothing a hook returns is written back to the database, so it may hold data that cannot be serialised, such as a compiled pattern.

  Several modules may declare the same path. They run in module-name order, each receiving the previous one's result.

  ## Write: `settings_set/2`

  Called after an instance setting was written (`Bonfire.Common.Settings.set/2`, `put/3` and `delete/2`, at instance scope), with the value written at one of the module's paths, or `nil` when the setting was deleted. An example: the Stripe extension makes or deletes a webhook endpoint when its Connect switch is written. It runs after the write, so it cannot refuse it: whatever it returns is ignored, and a failure is its to log (one that is raised is logged here, and the write stays). It is not called for a write at another scope, and the write was already checked, so a hook needs no check of its own.

  ## Cost

  Each runner skips the modules that do not export the callback it runs, so a module with only `settings_set/2` is never called on a read, and one with only `settings_loaded/2` never on a write. Which modules export which callback is worked out once per list of modules and kept in `:persistent_term` (see `hooks/1`), so a read costs the lookup of the otp_app's entry, and a write costs one lookup, and a walk of the written settings for each path of an app that is in them.

  ## Not moved yet

  `Bonfire.Common.Settings` still has hard-coded clauses that react to a write (in `set_with_hooks`): the instance's undiscoverable users setting, `Bonfire.Common.ObanPresets`, `Bonfire.Common.Settings.Calm.InstanceTuning` and `Bonfire.Common.Localise.Cldr`. They are candidates to become modules of this behaviour (`settings_set/2`), and have not been moved.
  """
  @behaviour Bonfire.Common.ExtensionBehaviour
  use Bonfire.Common.Utils, only: []
  import Untangle

  @doc "The settings paths this module follows, each starting with the otp_app, eg. `[[:activity_pub, :mrf_keyword]]`"
  @callback settings_hook_paths() :: [[atom]]

  @doc "Returns the value to use in place of the `value` stored at `path` (one of the paths declared by `settings_hook_paths/0`), when it is read."
  @callback settings_loaded(path :: [atom], value :: any) :: any

  @doc "Called after the instance setting at `path` (one of the paths declared by `settings_hook_paths/0`) was written, with the value written, or `nil` when it was deleted."
  @callback settings_set(path :: [atom], value :: any) :: any

  @optional_callbacks settings_loaded: 2, settings_set: 2

  @spec modules() :: [atom]
  def modules() do
    Bonfire.Common.ExtensionBehaviour.behaviour_modules(__MODULE__)
  end

  @doc """
  Runs the read hooks of one otp_app, or of every app when `otp_app` is `nil`, over a map of settings, and returns the processed copy.

  A read for an app with no hooks costs a lookup in the cached table (see `hooks/1`).
  """
  def apply_hooks(settings, otp_app \\ nil)

  def apply_hooks(settings, otp_app) when is_map(settings) do
    otp_app
    |> hooks_for()
    |> Enum.reduce(settings, fn {path, module}, acc ->
      case get_in(acc, path) do
        nil ->
          acc

        value ->
          # extensions are toggled at runtime, so this is checked here and not when the table is built
          if Bonfire.Common.Extend.module_enabled?(module),
            do: put_in(acc, path, module.settings_loaded(path, value)),
            else: acc
      end
    end)
  end

  def apply_hooks(settings, _otp_app), do: settings

  defp hooks_for(nil), do: hooks() |> Map.values() |> List.flatten()
  defp hooks_for(otp_app), do: hooks()[otp_app] || []

  @doc """
  Calls the write hooks whose path is in the written settings (a map or a keyword list, as `Settings` was given them). Cost: a lookup in the cached table, and a walk of the written settings for each path of an app that is in them.
  """
  def apply_set_hooks(written) do
    hooks(:settings_set)
    |> Map.values()
    |> List.flatten()
    |> Enum.each(fn {path, module} ->
      with {:ok, value} <- fetch_path(written, path),
           true <- Bonfire.Common.Extend.module_enabled?(module) do
        module.settings_set(path, value)
      end
    end)

    :ok
  rescue
    e ->
      error(e, "a settings write hook failed, after the setting was written")
      :ok
  end

  defp fetch_path(value, []), do: {:ok, value}

  defp fetch_path(%{} = map, [key | rest]) when not is_struct(map) do
    case Map.fetch(map, key) do
      {:ok, v} -> fetch_path(v, rest)
      :error -> :error
    end
  end

  defp fetch_path([_ | _] = list, [key | rest]) do
    if Keyword.keyword?(list) do
      case Keyword.fetch(list, key) do
        {:ok, v} -> fetch_path(v, rest)
        :error -> :error
      end
    else
      :error
    end
  end

  defp fetch_path(_other, [_ | _]), do: :error

  @doc """
  The `{path, module}` pairs of the registered modules that export `callback` (`:settings_loaded`, the default, or `:settings_set`), grouped by otp_app and in the order they run.

  The paths come from `ExtensionBehaviour.apply_modules_cached/2`, which keeps what the modules declare (enabled or not) and rebuilds when the list of modules changes. Which modules export the callback is kept the same way, in one `:persistent_term` per callback and list of modules, set once: adding a term does not trigger the global garbage collection that replacing one does, and a different list of modules is a different key. The price is that a code reload which adds or removes the callback, with the same modules, is not picked up until restart.
  """
  @spec hooks(:settings_loaded | :settings_set) :: %{atom => [{[atom], module}]}
  def hooks(callback \\ :settings_loaded) when callback in [:settings_loaded, :settings_set] do
    modules = modules()

    paths_by_module =
      Bonfire.Common.ExtensionBehaviour.apply_modules_cached(modules, :settings_hook_paths)

    modules
    |> exporting(callback)
    |> Enum.sort()
    |> Enum.flat_map(fn module ->
      paths_by_module
      |> Map.get(module, [])
      |> Enum.flat_map(fn
        [otp_app | _] = path when is_atom(otp_app) ->
          [{path, module}]

        other ->
          warn(other, "ignoring an invalid settings hook path declared by #{inspect(module)}")
          []
      end)
    end)
    |> Enum.group_by(fn {[otp_app | _], _module} -> otp_app end)
  end

  defp exporting(modules, callback) do
    key = {__MODULE__, :exporting, callback, modules}

    case :persistent_term.get(key, :not_built) do
      :not_built ->
        result =
          Enum.filter(modules, &(Code.ensure_loaded?(&1) and function_exported?(&1, callback, 2)))

        :persistent_term.put(key, result)
        result

      result ->
        result
    end
  end
end
