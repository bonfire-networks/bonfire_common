defmodule Mix.Tasks.BonfireTest.ProbeInstall do
  use Igniter.Mix.Task

  def info(_argv, _composing_task), do: %Igniter.Mix.Task.Info{}

  def igniter(igniter), do: Igniter.create_new_file(igniter, "probe_installed.txt", "installed")
end

defmodule Bonfire.Common.InstallExtensionTest do
  # bucket this into the backend CI leg, like the other bare `ExUnit.Case` modules
  use ExUnit.Case, async: false
  @moduletag :backend

  import Igniter.Test

  alias Mix.Tasks.Bonfire.Install.Extension

  test "an extension's own installer task changes the returned igniter" do
    igniter =
      test_project()
      |> Extension.compose_installers([{"probe", Mix.Tasks.BonfireTest.ProbeInstall}], [])

    assert_creates(igniter, "probe_installed.txt", "installed")
  end
end
