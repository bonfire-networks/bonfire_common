defmodule Bonfire.Common.DatesTimesUlidTest do
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies, so without it this also runs in the federation job catch-all
  @moduletag :backend

  alias Bonfire.Common.DatesTimes

  @max_unix_time 2 ** 48 - 1

  defp decoded_ms(id) do
    assert {:ok, ms} = Needle.UID.timestamp(id)
    ms
  end

  describe "generate_ulid/1" do
    test "a DateTime before 2038 round-trips" do
      date_time = ~U[2030-06-15 12:34:56.789Z]

      assert decoded_ms(DatesTimes.generate_ulid(date_time)) ==
               DateTime.to_unix(date_time, :millisecond)
    end

    test "a DateTime after 2037 round-trips" do
      date_time = ~U[2050-01-31 12:34:56.789Z]

      assert decoded_ms(DatesTimes.generate_ulid(date_time)) ==
               DateTime.to_unix(date_time, :millisecond)
    end

    test "a Date after 2037 round-trips to midnight UTC" do
      assert decoded_ms(DatesTimes.generate_ulid(~D[2050-01-31])) ==
               DateTime.to_unix(~U[2050-01-31 00:00:00Z], :millisecond)
    end

    test "a date string after 2037 round-trips" do
      assert decoded_ms(DatesTimes.generate_ulid("2050-01-31")) ==
               DateTime.to_unix(~U[2050-01-31 00:00:00Z], :millisecond)
    end

    test "an integer within range round-trips" do
      ms = 1_700_000_000_123
      assert decoded_ms(DatesTimes.generate_ulid(ms)) == ms
    end

    test "the largest representable integer round-trips" do
      assert decoded_ms(DatesTimes.generate_ulid(@max_unix_time)) == @max_unix_time
    end

    test "an integer beyond the largest representable time is clamped to it" do
      assert decoded_ms(DatesTimes.generate_ulid(@max_unix_time + 1)) == @max_unix_time
    end

    test "a negative integer is clamped to 0" do
      assert decoded_ms(DatesTimes.generate_ulid(-1)) == 0
    end

    test "the latest DateTime Elixir can represent (year 9999) round-trips" do
      # Calendar.ISO stops at year 9999, below the ULID limit (year 10889), so no DateTime can reach the clamp
      date_time = ~U[9999-12-31 23:59:59.999Z]

      assert decoded_ms(DatesTimes.generate_ulid(date_time)) ==
               DateTime.to_unix(date_time, :millisecond)
    end

    test "the clamping warning names the real ULID limit" do
      log =
        ExUnit.CaptureLog.capture_log([level: :warning], fn ->
          DatesTimes.generate_ulid(@max_unix_time + 1)
        end)

      assert log =~ "beyond the latest a ULID can hold"
      refute log =~ "2038"
    end
  end

  describe "generate_ulid_if_past/1" do
    test "dates an id from any past date" do
      date = DateTime.utc_now() |> DateTime.add(-to_timeout(day: 400), :millisecond)
      assert id = DatesTimes.generate_ulid_if_past(date)

      assert DatesTimes.date_from_pointer(id) |> DateTime.truncate(:second) ==
               DateTime.truncate(date, :second)
    end

    test "gives nothing for a future date" do
      assert DatesTimes.generate_ulid_if_past(
               DateTime.utc_now()
               |> DateTime.add(to_timeout(day: 1), :millisecond)
             ) == nil
    end
  end
end
