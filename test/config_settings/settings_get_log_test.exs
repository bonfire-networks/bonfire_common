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

  test "reading at :instance scope does not log a missing ID" do
    prev = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: prev) end)

    log =
      capture_log([level: :debug], fn ->
        Settings.__get__([:some_key], nil, scope: :instance, otp_app: :bonfire_social)

        Logger.debug("settings_get_log_test instance marker")
      end)

    # the positive first: the capture sees `debug` events, where the missing-ID message is logged
    assert log =~ "settings_get_log_test instance marker"

    refute log =~ "Expected an ID"
  end

  # a read with no user at all (a guest, a background job) is normal: the notice is for a caller that has a signed-in user and passes only its id, so the user's settings are not used
  describe "reading settings without a usable user" do
    @hint "You should pass a current_user"

    test "notices a user known only by id" do
      log =
        capture_log([level: :notice], fn ->
          Settings.__get__([:some_key], nil,
            current_user_id: Needle.UID.generate(),
            otp_app: :bonfire_social
          )
        end)

      assert log =~ @hint
    end

    test "does not notice a read with no user, account or id, only logs it at debug" do
      Logger.configure(level: :debug)

      notice_log =
        capture_log([level: :notice], fn ->
          Settings.__get__([:some_key], nil, otp_app: :bonfire_social)
        end)

      refute notice_log =~ @hint

      # the positive: the same read is still logged at debug
      debug_log =
        capture_log([level: :debug], fn ->
          Settings.__get__([:some_key], nil, otp_app: :bonfire_social)
        end)

      assert debug_log =~ @hint
    end
  end

  describe "reading with only an id (all scopes)" do
    test "a loaded user gets their own value, with nothing invalid logged" do
      user = %{
        id: Needle.UID.generate(),
        settings: %Bonfire.Data.Identity.Settings{json: %{bonfire_social: %{some_key: :mine}}}
      }

      log =
        capture_log([level: :debug], fn ->
          assert Settings.__get__([:some_key], :dflt,
                   current_user: user,
                   otp_app: :bonfire_social
                 ) ==
                   :mine
        end)

      refute log =~ "invalid scope"
    end

    test "a user known only by id gets the instance value and nothing invalid is logged" do
      Logger.configure(level: :debug)

      log =
        capture_log([level: :debug], fn ->
          assert Settings.__get__([:some_key], :dflt,
                   current_user_id: Needle.UID.generate(),
                   otp_app: :bonfire_social
                 ) == :dflt

          Logger.debug("settings_get_log_test id marker")
        end)

      # the positive first: the capture sees `debug` events, where the invalid-scope message is logged
      assert log =~ "settings_get_log_test id marker"

      refute log =~ "invalid scope"
    end
  end

  describe "reading one scope only" do
    # `err` logs at error level in production; in dev and test it raises, so the hint is seen as the message
    test "a user known only by id reports the hint as an error" do
      error =
        assert_raise RuntimeError, fn ->
          capture_log([level: :error], fn ->
            Settings.__get__([:some_key], :dflt,
              current_user_id: Needle.UID.generate(),
              one_scope_only: true,
              otp_app: :bonfire_social
            )
          end)
        end

      assert error.message =~ @hint
    end

    test "scope :instance with only a user id gets the instance value and logs no error" do
      log =
        capture_log([level: :error], fn ->
          assert Settings.__get__([:some_key], :dflt,
                   current_user_id: Needle.UID.generate(),
                   one_scope_only: true,
                   scope: :instance,
                   otp_app: :bonfire_social
                 ) == :dflt

          Logger.error("settings_get_log_test instance error marker")
        end)

      # the positive first: the capture sees `error` events, so the refute below means something
      assert log =~ "settings_get_log_test instance error marker"

      refute log =~ @hint
    end

    test "no user, account or id logs no error" do
      log =
        capture_log([level: :error], fn ->
          assert Settings.__get__([:some_key], :dflt,
                   one_scope_only: true,
                   otp_app: :bonfire_social
                 ) ==
                   :dflt

          Logger.error("settings_get_log_test none error marker")
        end)

      assert log =~ "settings_get_log_test none error marker"

      refute log =~ @hint
    end
  end
end
