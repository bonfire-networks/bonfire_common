defmodule Bonfire.Common.ObanTickTest do
  @moduledoc "A worker that wakes itself up when there is something to do next, and can be woken sooner when something is set up or changed."
  use Bonfire.Common.DataCase, async: false

  @moduletag :backend

  alias Bonfire.Common.ObanTick

  defmodule Worker do
    @moduledoc false
    use Bonfire.Common.ObanTick

    @impl Bonfire.Common.ObanTick
    def run_due do
      Agent.update(Bonfire.Common.ObanTickTest.State, &Map.update!(&1, :runs, fn n -> n + 1 end))
    end

    @impl Bonfire.Common.ObanTick
    def next_tick_at, do: Agent.get(Bonfire.Common.ObanTickTest.State, & &1.next)
  end

  setup do
    {:ok, _} = Agent.start_link(fn -> %{runs: 0, next: nil} end, name: __MODULE__.State)
    :ok
  end

  defp next_at(at), do: Agent.update(__MODULE__.State, &%{&1 | next: at})
  defp in_minutes(n), do: DateTime.add(DateTime.utc_now(), n * 60, :second)

  defp ticks do
    Oban.Testing.all_enqueued(repo: Bonfire.Common.Repo, prefix: false, worker: Worker)
  end

  defp assert_at(job, expected),
    do: assert(abs(DateTime.diff(job.scheduled_at, expected, :second)) <= 2)

  test "a run does what is due, then schedules the next tick at the time the worker gives" do
    next_at(in_minutes(30))

    assert :ok = Worker.perform(%Oban.Job{})

    assert Agent.get(__MODULE__.State, & &1.runs) == 1
    assert [job] = ticks()
    assert_at(job, in_minutes(30))
  end

  test "a run with nothing to do next schedules no tick" do
    next_at(nil)
    assert :ok = Worker.perform(%Oban.Job{})
    assert ticks() == []
  end

  test "two runs leave one tick, the sooner of the two" do
    next_at(in_minutes(60))
    Worker.perform(%Oban.Job{})
    next_at(in_minutes(20))
    Worker.perform(%Oban.Job{})

    assert [job] = ticks()
    assert_at(job, in_minutes(20))
  end

  test "reschedule moves a tick that is later to an earlier time" do
    next_at(in_minutes(120))
    Worker.perform(%Oban.Job{})

    ObanTick.reschedule(Worker, in_minutes(10))

    assert [job] = ticks()
    assert_at(job, in_minutes(10))
  end

  test "reschedule never moves a tick later, and makes one when there is none" do
    assert ticks() == []
    ObanTick.reschedule(Worker, in_minutes(10))
    assert [job] = ticks()
    assert_at(job, in_minutes(10))

    ObanTick.reschedule(Worker, in_minutes(90))
    assert [job] = ticks()
    assert_at(job, in_minutes(10))
  end
end
