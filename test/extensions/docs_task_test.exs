defmodule Bonfire.Common.DocsTaskTest do
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend

  # ExDoc's `mix docs` documents only the app's own compile path since 0.40, whatever `source_beam:` says, so the generator puts the configured beam dirs back
  defp generate(default_beams, opts) do
    test = self()

    Mix.Tasks.Bonfire.FullDocs.generator(fn project, version, beams, opts ->
      send(test, {:generated, project, version, beams, opts})
      []
    end).("bonfire", "1.0.0", default_beams, opts)

    assert_received {:generated, "bonfire", "1.0.0", beams, opts}
    {beams, opts}
  end

  test "the configured beam dirs are documented, not only the app's own" do
    configured = ["/build/lib/bonfire_common/ebin", "/build/lib/needle/ebin"]

    {beams, opts} =
      generate(["/build/lib/bonfire/ebin"], source_beam: configured, apps: [:bonfire])

    assert beams == configured
    refute Keyword.has_key?(opts, :source_beam)
  end

  test "modules of every documented app link within the docs, not out to hexdocs" do
    {_beams, opts} =
      generate(["/build/lib/bonfire/ebin"],
        source_beam: ["/build/lib/bonfire_common/ebin", "/build/lib/needle/ebin"],
        apps: [:bonfire]
      )

    assert opts[:apps] == [:bonfire_common, :needle]
  end

  test "without a configured beam list, ExDoc's own beam dirs and apps are kept" do
    {beams, opts} = generate(["/build/lib/bonfire/ebin"], apps: [:bonfire])

    assert beams == ["/build/lib/bonfire/ebin"]
    assert opts[:apps] == [:bonfire]
  end
end
