defmodule Bonfire.Common.Localise.ExtensionNameTest do
  @moduledoc """
  `extension_name/1` picks the gettext domain when `l/4` compiles, so its answer must not depend on which deps happen to be loaded at that moment. An app named for a string another extension owns (eg. `l("Spotlight", [], nil, :bonfire_ui_me)`) is that app's domain even when it has not compiled yet.
  """
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend

  alias Bonfire.Common.Localise.Gettext.Helpers

  test "an app that is not loaded is its own domain" do
    assert Application.spec(:bonfire_app_not_loaded) == nil
    assert Helpers.extension_name(:bonfire_app_not_loaded) == "bonfire_app_not_loaded"
  end

  test "control: a loaded app is its own domain" do
    assert Helpers.extension_name(:bonfire_common) == "bonfire_common"
  end

  test "control: a loaded module's domain is its app" do
    assert Helpers.extension_name(Bonfire.Common.Localise.Gettext) == "bonfire_common"
  end

  test "control: a module no app knows takes the domain of the project being compiled" do
    assert Helpers.extension_name(Bonfire.NotAModuleAnywhere) ==
             to_string(Mix.Project.config()[:app])
  end
end
