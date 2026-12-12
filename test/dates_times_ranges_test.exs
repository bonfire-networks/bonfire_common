defmodule Bonfire.Common.DatesTimesRangesTest do
  @moduledoc "How a span of `wall_time/2` maps reads: the end's wording is decided in the event's own zone, clock times are written in the zone shown."
  use ExUnit.Case, async: true
  @moduletag :backend

  alias Bonfire.Common.DatesTimes

  # 2030-06-01 is a Saturday; Rome is GMT+2 and Auckland GMT+12 in June
  defp rome(iso),
    do: DatesTimes.wall_time(DateTime.from_iso8601(iso <> "Z") |> elem(1), "Europe/Rome")

  # the clock text goes in the zone given, the decisions stay in the event's own zone (`own`)
  defp shown_in(zone, own_start, own_end) do
    show = fn own ->
      utc = DateTime.from_iso8601(own.iso) |> elem(1)
      DatesTimes.wall_time(utc, zone) |> Map.put(:own, own)
    end

    {show.(own_start), own_end && show.(own_end)}
  end

  # local times in Rome, given as UTC
  @start "2030-06-01T16:00:00"

  describe "hour cycle" do
    setup do
      on_exit(fn -> Bonfire.Common.Localise.put_locale("en") end)
    end

    test "the locale's own short time by default: 12 hours in en, 24 in fr_CA" do
      Bonfire.Common.Localise.put_locale("en")
      assert DatesTimes.format_time_range(rome(@start), nil) == "6:00 PM"

      Bonfire.Common.Localise.put_locale("fr_CA")
      assert DatesTimes.format_time_range(rome(@start), nil) == "18:00"
    end

    test ":h24 and :h12 override the locale, in a range and in a range with a date" do
      Bonfire.Common.Localise.put_locale("en")

      assert DatesTimes.format_time_range(rome(@start), rome("2030-06-01T18:00:00"),
               hour_cycle: :h24
             ) == "18:00 to 20:00"

      assert DatesTimes.format_range(rome(@start), rome("2030-06-02T12:00:00"), hour_cycle: :h24) ==
               "Sat, Jun 1, 2030 · 18:00 until Sunday, June 2 · 14:00"

      Bonfire.Common.Localise.put_locale("fr_CA")

      assert DatesTimes.format_time_range(rome(@start), nil, hour_cycle: :h12) =~
               ~r/^6:00.PM$/u
    end

    test ":locale is the same as no option" do
      Bonfire.Common.Localise.put_locale("fr_CA")
      assert DatesTimes.format_time_range(rome(@start), nil, hour_cycle: :locale) == "18:00"
    end
  end

  describe "format_time_range/3" do
    test "a span within a day" do
      assert DatesTimes.format_time_range(rome(@start), rome("2030-06-01T18:00:00")) ==
               "6:00 PM to 8:00 PM"
    end

    test "no end" do
      assert DatesTimes.format_time_range(rome(@start), nil) == "6:00 PM"
    end

    test "an end at 23:59 the same day, or at 00:00 the next day, reads midnight" do
      assert DatesTimes.format_time_range(rome(@start), rome("2030-06-01T21:59:00")) ==
               "6:00 PM to midnight"

      assert DatesTimes.format_time_range(rome(@start), rome("2030-06-01T22:00:00")) ==
               "6:00 PM to midnight"
    end

    test "an end at 23:59 or at 00:00 on a later day reads until that day, all day" do
      # 23:59 in Rome on Monday
      assert DatesTimes.format_time_range(rome(@start), rome("2030-06-03T21:59:00")) ==
               "6:00 PM until Monday, June 3 (all day)"

      # 00:00 in Rome on Tuesday is the end of Monday
      assert DatesTimes.format_time_range(rome(@start), rome("2030-06-03T22:00:00")) ==
               "6:00 PM until Monday, June 3 (all day)"
    end

    test "any other end on a later day reads until its day and time" do
      assert DatesTimes.format_time_range(rome(@start), rome("2030-06-02T12:00:00")) ==
               "6:00 PM until Sunday, June 2 · 2:00 PM"
    end

    test "a whole day has no times" do
      assert is_nil(DatesTimes.format_time_range(rome("2030-05-31T22:00:00"), nil))

      assert is_nil(
               DatesTimes.format_time_range(
                 rome("2030-05-31T22:00:00"),
                 rome("2030-06-01T21:59:00")
               )
             )
    end
  end

  describe "all_day?/2" do
    test "a 23:59 end counts as midnight" do
      assert DatesTimes.all_day?(rome("2030-05-31T22:00:00"), rome("2030-06-01T21:59:00"))
      assert DatesTimes.all_day?(rome("2030-05-31T22:00:00"), rome("2030-06-01T22:00:00"))
      refute DatesTimes.all_day?(rome(@start), rome("2030-06-01T21:59:00"))
    end
  end

  describe "format_range/2" do
    test "the day once, then the times, with no zone label" do
      assert DatesTimes.format_range(rome(@start), rome("2030-06-01T18:00:00")) ==
               "Sat, Jun 1, 2030 · 6:00 PM to 8:00 PM"

      assert DatesTimes.format_range(rome(@start), nil) == "Sat, Jun 1, 2030 · 6:00 PM"

      assert DatesTimes.format_range(rome(@start), rome("2030-06-03T21:59:00")) ==
               "Sat, Jun 1, 2030 · 6:00 PM until Monday, June 3 (all day)"
    end

    test "a whole day says so" do
      assert DatesTimes.format_range(rome("2030-05-31T22:00:00"), nil) ==
               "Sat, Jun 1, 2030 (all day)"
    end
  end

  describe "short_day/2" do
    # noon in Rome on Saturday 2030-06-01
    @now ~U[2030-06-01 10:00:00Z]

    test "today and tomorrow say so" do
      assert DatesTimes.short_day(rome(@start), @now) == "Today"
      assert DatesTimes.short_day(rome("2030-06-02T16:00:00"), @now) == "Tomorrow"
    end

    test "a day in the next 6 days is its weekday" do
      assert DatesTimes.short_day(rome("2030-06-05T16:00:00"), @now) == "Wednesday"
      assert DatesTimes.short_day(rome("2030-06-07T16:00:00"), @now) == "Friday"
    end

    test "a day a week or more away, or past, is the full date" do
      assert DatesTimes.short_day(rome("2030-06-08T16:00:00"), @now) == "Saturday, June 8, 2030"
      assert DatesTimes.short_day(rome("2030-05-30T16:00:00"), @now) == "Thursday, May 30, 2030"
    end
  end

  describe "zone_label/2" do
    test "names the zone of the clock times, and nothing for a whole day" do
      assert DatesTimes.zone_label(rome(@start), nil) == "GMT+2"
      assert is_nil(DatesTimes.zone_label(rome("2030-05-31T22:00:00"), nil))
    end
  end

  describe "viewed from another zone than the event's own" do
    test "an all day event keeps its own day, with no times and no label" do
      {s, e} =
        shown_in("Pacific/Auckland", rome("2030-05-31T22:00:00"), rome("2030-06-01T21:59:00"))

      assert DatesTimes.all_day?(s, e)
      assert is_nil(DatesTimes.format_time_range(s, e))
      assert DatesTimes.format_range(s, e) == "Sat, Jun 1, 2030 (all day)"
      assert is_nil(DatesTimes.zone_label(s, e))
    end

    test "a mixed span converts only the start's clock time, and the label is the viewer's" do
      {s, e} = shown_in("Pacific/Auckland", rome(@start), rome("2030-06-03T21:59:00"))

      # 18:00 in Rome is 04:00 the next day in Auckland
      assert DatesTimes.format_range(s, e) ==
               "Sun, Jun 2, 2030 · 4:00 AM until Monday, June 3 (all day)"

      assert DatesTimes.format_time_range(s, e) == "4:00 AM until Monday, June 3 (all day)"
      assert DatesTimes.zone_label(s, e) == "GMT+12"
    end

    test "an end that is midnight in the event's zone still reads midnight" do
      {s, e} = shown_in("Pacific/Auckland", rome(@start), rome("2030-06-01T21:59:00"))
      assert DatesTimes.format_time_range(s, e) == "4:00 AM to midnight"
    end
  end
end
