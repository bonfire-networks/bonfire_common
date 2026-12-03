defmodule Bonfire.Common.SettingsGetLogTest do
  @moduledoc """
  `Settings.get` runs many times on every page, and an instance running at `info` level formats what it logs on each call. So what a read logs must not grow with what the user has stored. It used to print the user's whole settings struct on every read, which made each read slower the longer the user's stored settings were (see plans/keyword-filters.md, "Settings.get profile").
  """
  use ExUnit.Case, async: false

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend

  import ExUnit.CaptureLog
  require Logger

  alias Bonfire.Common.Settings

  # CI runs at `notice` (`TEST_LOG_LEVEL` in .github/workflows/test.yaml), where no `info` event is emitted at all and the capture below would be empty: the level this is about has to be set here
  setup do
    level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: level) end)
  end

  test "reading a setting does not log what the user has stored" do
    stored = %{
      bonfire_social: %{some_key: 1},
      activity_pub: %{mrf_keyword: %{reject: for(i <- 1..50, do: "logmarker#{i}")}}
    }

    user = %{id: "log_test_user", settings: %Bonfire.Data.Identity.Settings{json: stored}}

    log =
      capture_log([level: :info], fn ->
        # the read used what the user has stored
        assert Settings.__get__([:some_key], nil, current_user: user, otp_app: :bonfire_social) ==
                 1

        # after the read, so the capture is shown to still be listening when the read is done
        Logger.info("settings_get_log_test capture marker")
      end)

    # the positive first: the capture sees `info` events, so the refute below means something (a read itself no longer logs at `info`)
    assert log =~ "settings_get_log_test capture marker"

    refute log =~ "logmarker"
  end
end
