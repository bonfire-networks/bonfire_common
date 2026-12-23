defmodule Bonfire.Common.Telemetry.SystemMonitor do
  @moduledoc """
  The handler of OTP's `:alarm_handler`, registered by `Bonfire.Common.Telemetry.setup_system_monitor/0`: each alarm set is logged as a warning and, in prod, emailed to the admins (see `send_alert/2`). Alarms come from `os_mon` (see `config :os_mon` for the thresholds; its `disk_almost_full` only for the disks `Bonfire.Common.Telemetry.DiskSpace` watches), from `Bonfire.Common.Telemetry.DiskSpace` (`disk_low`) and from `Bonfire.Common.Overload`.
  """
  @behaviour :gen_event
  import Untangle
  use Bonfire.Common.Config

  @impl true
  def init({_args, {:alarm_handler, alarms}}) do
    debug("Custom alarm handler init...")
    for {alarm_name, alarm_description} <- alarms, do: report(alarm_name, alarm_description)
    {:ok, alarms}
  end

  def init(_args), do: {:ok, []}

  @doc """
  The alarms set and not cleared, as `{alarm_id, description}`. Replaces `:alarm_handler.get_alarms/0`, which asks OTP's default handler, gone once this one is in its place (it returns `{:error, :bad_module}` then).
  """
  def get_alarms, do: :gen_event.call(:alarm_handler, __MODULE__, :get_alarms)

  # the state is the alarms set, as OTP's default handler keeps them
  @impl true
  def handle_event({:set_alarm, {alarm_id, alarm_description} = alarm}, alarms) do
    report(alarm_id, alarm_description)
    {:ok, [alarm | List.keydelete(alarms, alarm_id, 0)]}
  end

  def handle_event({:clear_alarm, alarm_id}, alarms) do
    debug(alarm_id, "Clearing the alarm")
    {:ok, List.keydelete(alarms, alarm_id, 0)}
  end

  def handle_event(_event, state), do: {:ok, state}

  @impl true
  def handle_call(:get_alarms, alarms), do: {:ok, alarms, alarms}
  def handle_call(_request, state), do: {:ok, :ok, state}

  @impl true
  def handle_info(_msg, state), do: {:ok, state}

  # `disksup` raises `disk_almost_full` for every disk, including ones the instance doesn't use (eg. read-only images, which are always full), so only the disks `Bonfire.Common.Telemetry.DiskSpace` watches are reported
  defp report({:disk_almost_full, mount} = alarm_name, alarm_description) do
    if to_string(mount) in Bonfire.Common.Telemetry.DiskSpace.watched_mounts(),
      do: do_report(alarm_name, alarm_description)
  end

  defp report(alarm_name, alarm_description), do: do_report(alarm_name, alarm_description)

  # a handler that raises is removed from `:alarm_handler`, so later alarms would go unreported
  defp do_report(alarm_name, alarm_description) do
    handle_alarm(alarm_name, alarm_description)
  rescue
    e -> error(e, "Could not handle the system monitor alarm #{inspect(alarm_name)}")
  end

  def handle_alarm({:disk_low, mount}, alarm_description),
    do: handle_alarm("disk_low : #{mount}", alarm_description)

  def handle_alarm({alarm_name, alarm_description}, []),
    do: handle_alarm(alarm_name, alarm_description)

  def handle_alarm(:disk_almost_full = alarm_name, alarm_description) do
    watched = Bonfire.Common.Telemetry.DiskSpace.watched_mounts()

    handle_alarm(
      "#{alarm_name} : #{alarm_description}",
      :disksup.get_disk_data()
      |> Enum.filter(fn {mountpoint, _, _} -> to_string(mountpoint) in watched end)
      |> Enum.map(fn {mountpoint, kbytes, percent} ->
        "#{mountpoint} is at #{format_percent(percent)} of #{Sizeable.filesize(kbytes * 1024)}"
      end)
      |> Enum.join("\n")
    )
  end

  # described by `Bonfire.Common.Overload`, in words meant for the admins who are emailed
  def handle_alarm(:overload, alarm_description),
    do: handle_alarm("The server is overloaded", alarm_description)

  def handle_alarm(:process_memory_high_watermark = alarm_name, alarm_description) do
    {total, allocated, {worst_pid, worst_usage}} = :memsup.get_memory_data()
    # system_memory = :memsup.get_system_memory_data()
    # system_total = system_memory[:total_memory] || system_memory[:system_total_memory] || total

    handle_alarm(
      "#{alarm_name} : #{alarm_description}",
      "OTP memory: #{Sizeable.filesize(allocated)} allocated of #{Sizeable.filesize(total)} (highest usage by #{inspect(worst_pid)}: #{Sizeable.filesize(worst_usage)} )"
      # <>"\nSystem memory is #{format_percent(system_total/system_memory[:free_memory])} free (#{Sizeable.filesize(system_memory[:free_memory])} of #{Sizeable.filesize(system_total)})"
    )
  end

  def handle_alarm(alarm_name, alarm_description) when not is_binary(alarm_description),
    do: handle_alarm(alarm_name, inspect(alarm_description))

  def handle_alarm(alarm_name, alarm_description) do
    warn(alarm_description, "System monitor alarm: #{alarm_name}")

    # in a task, since finding the admins queries the database, which mustn't hold up the alarm handler (and may be what is failing)
    if Config.get(:env) == :prod,
      do: Task.start(fn -> send_alert(alarm_name, alarm_description) end)
  end

  @doc """
  Emails an alert to the instance's admins (`Bonfire.Me.Users.email_admins/3`), at their accounts' addresses. When that isn't possible (no admin with an email address, `Bonfire.Me` not available, or the database failing, eg. on a full disk) it goes to the instance's sender address (`[Bonfire.Mailer, :reply_to]`, from `MAIL_FROM`) instead, which may be a mailbox nobody reads.

  Sends in the calling process: `handle_alarm/2` calls it from a task. Returns the addresses emailed.
  """
  def send_alert(alarm_name, alarm_description) do
    title = "Alert: #{alarm_name}"
    subject = "[System alert from Bonfire] " <> title
    text_body = title <> " " <> alarm_description

    html_body =
      title <> "<p><pre>" <> String.replace(alarm_description, "\n", "<br/>") <> "</pre></p>"

    case email_admins(subject, text_body, html_body) do
      [] -> email_instance_address(subject, text_body, html_body)
      addresses -> addresses
    end
  end

  defp email_admins(subject, text_body, html_body) do
    if users = Bonfire.Common.Extend.maybe_module(Bonfire.Me.Users) do
      users.email_admins(subject, text_body, html_body: html_body)
    else
      []
    end
  rescue
    e ->
      error(e, "Could not email the admins an alert, trying the instance's address")
      []
  end

  defp email_instance_address(subject, text_body, html_body) do
    mailer = Bonfire.Common.Extend.maybe_module(Bonfire.Mailer)

    case Config.get([Bonfire.Mailer, :reply_to]) do
      nil ->
        warn("No admin with an email address and no instance email configured, alert not emailed")
        []

      _ when is_nil(mailer) ->
        warn("Bonfire.Mailer is not available to send the alert")
        []

      to ->
        mailer.new(subject: subject, html_body: html_body, text_body: text_body)
        |> mailer.send_now(to)

        [to]
    end
  end

  @doc """
  Formats percent.
  """
  def format_percent(percent) when is_float(percent), do: "#{Float.round(percent, 1)}%"
  def format_percent(nil), do: "0%"
  def format_percent(percent), do: "#{percent}%"
end
