defmodule Bonfire.Common.ObanTick do
  @moduledoc """
  An Oban worker that wakes itself up when there is something to do next, instead of running on a fixed schedule.

  A worker does `use Bonfire.Common.ObanTick` and gives two callbacks:

  - `run_due/0`: does what is due now.
  - `next_tick_at/0`: when to run next (a `DateTime`), or nil when there is nothing to wait for.

  After each run the worker schedules its next tick at `next_tick_at/0`. There is one tick per worker: a scheduled tick is moved, not added to (Oban `unique` with `replace`). When something is set up or changed that is due sooner than the tick (eg. a new subscription), `reschedule/2` moves the tick earlier. It never moves one later.

  Limitations: a tick chain that is lost (the job discarded or deleted, or the queue cleared) stays lost until the worker is run again, so also run the worker from `Oban.Plugins.Cron` once a day, which restarts it; the tick is at best as exact as the `queue` it runs in. Alternative: when the rhythm is fixed, a plain `Oban.Plugins.Cron` entry, which needs no tick.

  Options of `use`: `queue` (default `:scheduled`).
  """
  import Ecto.Query

  @doc "Does what is due now. Its result is ignored."
  @callback run_due() :: any()

  @doc "When to run next, or nil when there is nothing to wait for. Called after each run."
  @callback next_tick_at() :: DateTime.t() | nil

  defmacro __using__(opts) do
    quote do
      use Oban.Worker,
        queue: unquote(opts[:queue] || :scheduled),
        max_attempts: 1,
        # a waiting tick is moved by a new one; one that is running doesn't count, so it can schedule the next
        unique: [period: :infinity, states: [:available, :scheduled]],
        replace: [scheduled: [:scheduled_at]]

      @behaviour Bonfire.Common.ObanTick

      @impl Oban.Worker
      def perform(_job), do: Bonfire.Common.ObanTick.run(__MODULE__)
    end
  end

  @doc "Runs the worker's `run_due/0`, then schedules its next tick (see `reschedule/2`) at its `next_tick_at/0`, if it gives one."
  def run(worker) do
    try do
      worker.run_due()
    after
      # the chain goes on even when a run fails
      if at = worker.next_tick_at(), do: reschedule(worker, at)
    end

    :ok
  end

  @doc """
  Makes sure the worker has a tick at `at` or sooner: makes one when there is none, moves a later one to `at`, and leaves a sooner one where it is. Returns `:ok`.

  Limitation: it reads the waiting tick and then writes, so two calls at the same moment may both write; the worker's `unique` still leaves one tick, at the time of the last write.
  """
  def reschedule(worker, %DateTime{} = at) do
    case waiting(worker) do
      %{scheduled_at: current} when current != nil ->
        if DateTime.compare(current, at) == :gt, do: insert(worker, at)

      _ ->
        insert(worker, at)
    end

    :ok
  end

  defp insert(worker, at), do: Oban.insert(worker.new(%{}, scheduled_at: at))

  defp waiting(worker) do
    name = worker |> Atom.to_string() |> String.trim_leading("Elixir.")

    from(j in Oban.Job,
      where: j.worker == ^name and j.state in ["available", "scheduled"],
      order_by: j.scheduled_at,
      limit: 1
    )
    |> Bonfire.Common.Repo.one()
  end
end
