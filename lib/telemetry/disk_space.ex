defmodule Bonfire.Common.Telemetry.DiskSpace do
  @moduledoc """
  Watches the free space of the disks the instance uses, and sets a `{:disk_low, mount}` alarm on OTP's `:alarm_handler` when one has less than its minimum, which `Bonfire.Common.Telemetry.SystemMonitor` reports. The alarm is cleared once the disk has enough space again.

  A disk's minimum is the smaller of `min_free_gb` and `min_free_percent` of its size, so a small disk isn't flagged while it still has most of its space, and a big one isn't left to fill to its last few GB. Config (`config :bonfire_common, Bonfire.Common.Telemetry.DiskSpace`):
  - `min_free_gb` (10)
  - `min_free_percent` (10)
  - `paths`: the folders whose disks are watched (`data/uploads` and `/` by default), each resolved to the disk that holds it.

  Reads `:disksup.get_disk_info/0` (from `os_mon`), so no database: it keeps working when the database has stalled. Limits: it only sees the disks visible to the app, so a database running in another container or host is watched only if its disk is mounted here too; and it checks on a schedule (see `start/0`), so a disk filling within the interval is caught only at the next check.
  """
  use Bonfire.Common.Config
  import Untangle

  @kib_per_gb 1024 * 1024
  @defaults [min_free_gb: 10, min_free_percent: 10, paths: ["data/uploads", "/"]]

  @doc "The settings in use: the config, with the defaults for any not set."
  def config do
    Keyword.new(@defaults, fn {key, default} ->
      {key, Config.get([__MODULE__, key], default)}
    end)
  end

  @doc """
  Checks the watched disks now (once at boot, then every `interval`, 60 minutes by default), from a `:timer` interval, which isn't supervised: started by `Bonfire.Common.Telemetry.setup_system_monitor/0`.
  """
  def start(interval \\ to_timeout(minute: 60)) do
    check()
    :timer.apply_interval(interval, __MODULE__, :check, [])
  end

  @doc """
  Sets a `{:disk_low, mount}` alarm for each watched disk under its minimum, and clears the ones set before for disks that have enough space again. Does nothing when `os_mon` isn't running.
  """
  def check do
    with info when is_list(info) <- disk_info() do
      config = config()
      low = low_mounts(info, config[:paths], config)
      low_ids = Enum.map(low, fn {mount, _, _} -> {:disk_low, mount} end)

      for {mount, available, total} <- low,
          {:disk_low, mount} not in set_alarm_ids() do
        :alarm_handler.set_alarm(
          {{:disk_low, mount}, "#{format_gb(available)} free of #{format_gb(total)}"}
        )
      end

      for {:disk_low, _} = id <- set_alarm_ids(), id not in low_ids do
        :alarm_handler.clear_alarm(id)
      end

      low
    end
  end

  @doc "The mount points of the watched disks, eg. for `SystemMonitor` to ignore alarms about other disks."
  def watched_mounts(info \\ disk_info()) do
    if is_list(info),
      do:
        config()[:paths] |> Enum.map(&mount_of(&1, info)) |> Enum.reject(&is_nil/1) |> Enum.uniq(),
      else: []
  end

  @doc """
  The watched disks under their minimum, as `{mount, available_kib, total_kib}`, from `info` in the shape of `:disksup.get_disk_info/0`.
  """
  def low_mounts(info, paths, opts) do
    mounts = paths |> Enum.map(&mount_of(&1, info)) |> Enum.uniq()

    for {mount, total, available, _percent} <- info,
        to_string(mount) in mounts,
        available < min_free_kib(total, opts) do
      {to_string(mount), available, total}
    end
  end

  @doc "A disk's minimum free space in KiB: the smaller of `min_free_gb` and `min_free_percent` of its `total_kib`."
  def min_free_kib(total_kib, opts) do
    min(opts[:min_free_gb] * @kib_per_gb, div(total_kib * opts[:min_free_percent], 100))
  end

  @doc "The mount point of the disk that holds `path` (expanded from the working directory): the longest one it is under."
  def mount_of(path, info) do
    path = Path.expand(path)

    info
    |> Enum.map(fn {mount, _, _, _} -> to_string(mount) end)
    |> Enum.filter(&under?(path, &1))
    |> Enum.max_by(&String.length/1, fn -> nil end)
  end

  defp under?(_path, "/"), do: true
  defp under?(path, mount), do: path == mount or String.starts_with?(path, mount <> "/")

  defp disk_info do
    :disksup.get_disk_info()
  catch
    :exit, e -> debug(e, "Could not read the disks, is os_mon running?")
  end

  defp set_alarm_ids do
    case Bonfire.Common.Telemetry.SystemMonitor.get_alarms() do
      alarms when is_list(alarms) -> Enum.map(alarms, &elem(&1, 0))
      _ -> []
    end
  end

  defp format_gb(kib), do: "#{Float.round(kib / @kib_per_gb, 1)} GB"
end
