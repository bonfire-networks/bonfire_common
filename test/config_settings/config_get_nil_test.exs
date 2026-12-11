defmodule Bonfire.Common.ConfigGetNilTest do
  @moduledoc "A key stored as `nil` reads as unset, so the caller's default, whether it is a key of the app or nested under one. `false` is a value."
  use ExUnit.Case, async: false

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend

  alias Bonfire.Common.Config
  # `Config.get/3` is a macro
  require Config

  @otp_app :bonfire_common
  @key __MODULE__.TestKey

  setup do
    original = Application.fetch_env(@otp_app, @key)

    on_exit(fn ->
      case original do
        {:ok, value} -> Application.put_env(@otp_app, @key, value)
        :error -> Application.delete_env(@otp_app, @key)
      end
    end)

    :ok
  end

  test "a key of the app stored as nil reads the default" do
    Application.put_env(@otp_app, @key, nil)

    assert Config.get(@key, :the_default, @otp_app) == :the_default
  end

  test "a nested key stored as nil reads the default" do
    Application.put_env(@otp_app, @key, child: nil)

    assert Config.get([@key, :child], :the_default, @otp_app) == :the_default
  end

  test "a key stored as false reads false, at either depth" do
    Application.put_env(@otp_app, @key, false)
    assert Config.get(@key, :the_default, @otp_app) == false

    Application.put_env(@otp_app, @key, child: false)
    assert Config.get([@key, :child], :the_default, @otp_app) == false
  end

  test "a missing key reads the default, at either depth" do
    Application.delete_env(@otp_app, @key)

    assert Config.get(@key, :the_default, @otp_app) == :the_default
    assert Config.get([@key, :child], :the_default, @otp_app) == :the_default
  end
end
