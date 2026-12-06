defmodule Bonfire.Common.FullDocsTest do
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend

  test "the root used to expand dep paths is read at run time and is never nil" do
    root = Mix.Tasks.Bonfire.FullDocs.root_path()

    assert is_binary(root)
    assert Path.type(root) == :absolute
  end
end
