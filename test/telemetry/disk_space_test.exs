defmodule Bonfire.Common.Telemetry.DiskSpaceTest do
  @moduledoc """
  A watched disk with less free space than `min_free_gb` sets a `{:disk_low, mount}` alarm, whatever the disk's size, and the alarm clears once there is enough space again. The disks watched are the ones holding the configured paths.
  """
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog

  alias Bonfire.Common.Telemetry.DiskSpace

  @moduletag :backend

  @gb_kib 1024 * 1024

  # `:disksup.get_disk_info/0`'s shape: mount, total KiB, available KiB, percent used
  @disk_info [
    {"/", 100 * @gb_kib, 50 * @gb_kib, 50},
    {"/srv/data", 2000 * @gb_kib, 5 * @gb_kib, 99},
    {"/srv/data/cache", 20 * @gb_kib, 1 * @gb_kib, 95}
  ]

  describe "min_free_kib/2: the smaller of `min_free_gb` and `min_free_percent` of the disk" do
    test "on a small disk the percent is smaller" do
      assert DiskSpace.min_free_kib(50 * @gb_kib, min_free_gb: 10, min_free_percent: 10) ==
               5 * @gb_kib
    end

    test "on a big disk the GB are smaller" do
      assert DiskSpace.min_free_kib(2000 * @gb_kib, min_free_gb: 10, min_free_percent: 10) ==
               10 * @gb_kib
    end
  end

  describe "low_mounts/3" do
    test "a path is on the longest mount point that holds it" do
      assert DiskSpace.mount_of("/srv/data/uploads/abc", @disk_info) == "/srv/data"
      assert DiskSpace.mount_of("/srv/database", @disk_info) == "/"
      assert DiskSpace.mount_of("/srv/data/cache/x", @disk_info) == "/srv/data/cache"
    end

    # "/srv/data": 5 GB free of 2000; "/": 50 GB free of 100
    test "a watched mount with less free space than its minimum is low" do
      assert [{"/srv/data", _, _}] =
               DiskSpace.low_mounts(@disk_info, ["/srv/data/uploads", "/"],
                 min_free_gb: 10,
                 min_free_percent: 10
               )
    end

    test "a mount with more free space than its minimum is not low, even when nearly full in percent" do
      assert [] =
               DiskSpace.low_mounts(@disk_info, ["/srv/data/uploads", "/"],
                 min_free_gb: 4,
                 min_free_percent: 10
               )
    end

    # "/srv/data/cache": 1 GB free of 20, so 95% full, and its minimum is 2 GB (10%), not 10
    test "a small disk is low by its percent minimum" do
      assert [{"/srv/data/cache", _, _}] =
               DiskSpace.low_mounts(@disk_info, ["/srv/data/cache"],
                 min_free_gb: 10,
                 min_free_percent: 10
               )

      assert [] =
               DiskSpace.low_mounts(@disk_info, ["/srv/data/cache"],
                 min_free_gb: 10,
                 min_free_percent: 4
               )
    end
  end

  describe "check/0, with the disks of the machine running the tests" do
    setup do
      mount = DiskSpace.mount_of(File.cwd!(), :disksup.get_disk_info())
      Process.put([:bonfire_common, DiskSpace, :paths], [File.cwd!()])
      on_exit(fn -> :alarm_handler.clear_alarm({:disk_low, mount}) end)
      %{mount: mount}
    end

    defp alarm_ids,
      do: Bonfire.Common.Telemetry.SystemMonitor.get_alarms() |> Enum.map(&elem(&1, 0))

    test "sets a disk low alarm for a watched disk with less free space than the minimum, and clears it when there is enough",
         %{mount: mount} do
      Process.put([:bonfire_common, DiskSpace, :min_free_gb], 1_000_000)
      Process.put([:bonfire_common, DiskSpace, :min_free_percent], 100)
      capture_log(fn -> DiskSpace.check() end)
      assert {:disk_low, mount} in alarm_ids()

      Process.put([:bonfire_common, DiskSpace, :min_free_gb], 0)
      capture_log(fn -> DiskSpace.check() end)
      refute {:disk_low, mount} in alarm_ids()
    end
  end
end
