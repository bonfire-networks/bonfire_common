defmodule Bonfire.Common.DatesTimesToDateTest do
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies, so without it this also runs in the federation job catch-all
  @moduletag :backend

  alias Bonfire.Common.DatesTimes

  describe "to_date/1 with a string" do
    test "a plain ISO date" do
      assert DatesTimes.to_date("2024-01-02") == ~D[2024-01-02]
    end

    test "a date without zero padding" do
      assert DatesTimes.to_date("2024-1-2") == ~D[2024-01-02]
    end

    test "an ISO datetime in UTC" do
      assert DatesTimes.to_date("2024-01-02T10:00:00Z") == ~D[2024-01-02]
    end

    test "an ISO datetime with an offset gives the UTC date, like a DateTime does" do
      assert DatesTimes.to_date("2024-01-02T23:30:00-05:00") == ~D[2024-01-03]

      assert DatesTimes.to_date("2024-01-02T23:30:00-05:00") ==
               DatesTimes.to_date(~U[2024-01-03 04:30:00Z])
    end

    test "garbage gives nil" do
      assert DatesTimes.to_date("not a date") == nil
    end
  end
end
