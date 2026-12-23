defmodule Bonfire.Common.Telemetry.SystemMonitorTest do
  @moduledoc """
  OTP alarms (a disk almost full from `os_mon`'s `disksup`, a sustained overload from `Bonfire.Common.Overload`) reach `Bonfire.Common.Telemetry.SystemMonitor`, which warns in the log and emails the instance's address in prod.
  """
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog

  alias Bonfire.Common.Telemetry.SystemMonitor

  @moduletag :backend

  # `set_alarm/1` notifies the handlers asynchronously; a call to the same event manager is handled after it
  defp set_alarm(alarm) do
    capture_log(fn ->
      :alarm_handler.set_alarm(alarm)
      :gen_event.which_handlers(:alarm_handler)
    end)
  end

  test "is registered with the alarm handler once the app has started" do
    assert SystemMonitor in :gen_event.which_handlers(:alarm_handler)
  end

  # `/` is watched by default
  test "a watched disk almost full warns with the alarm and the disk, and stays registered" do
    on_exit(fn -> :alarm_handler.clear_alarm({:disk_almost_full, "/"}) end)

    log = set_alarm({{:disk_almost_full, "/"}, []})

    assert log =~ "System monitor alarm: disk_almost_full"
    assert SystemMonitor in :gen_event.which_handlers(:alarm_handler)
  end

  # eg. a read-only image, which is always full
  test "a disk almost full that isn't watched is ignored" do
    mount = "/Library/Developer/CoreSimulator/Volumes/Some_Image"
    on_exit(fn -> :alarm_handler.clear_alarm({:disk_almost_full, mount}) end)

    log = set_alarm({{:disk_almost_full, mount}, []})

    refute log =~ "System monitor alarm"
  end

  test "a disk low alarm warns with the disk and its free space" do
    on_exit(fn -> :alarm_handler.clear_alarm({:disk_low, "/"}) end)

    log = set_alarm({{:disk_low, "/"}, "3.0 GB free of 20.0 GB"})

    assert log =~ "System monitor alarm: disk_low"
    assert log =~ "3.0 GB free of 20.0 GB"
  end

  test "a sustained overload warns with the alarm" do
    on_exit(fn -> :alarm_handler.clear_alarm(:overload) end)

    log = set_alarm({:overload, "500 tasks were waiting"})

    # the title of the email, in plain words
    assert log =~ "System monitor alarm: The server is overloaded"
    assert log =~ "500 tasks were waiting"
  end
end
