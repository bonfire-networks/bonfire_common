defmodule Bonfire.Common.ReleaseCheckTest do
  @moduledoc """
  The update notice offers an instance only releases at or above the stability stage its operator runs (alpha < beta < rc < stable), and only versions newer than the running one. The stage comes from the `latest-*` image tag the operator follows (the `release_tag` config, from the `APP_VERSION` env var) when it names one, else from the running version's suffix. Releases come from GitHub, or from a distribution's own `version_check_url`, checked against the distribution's own version. The HTTP adapter is mocked, so the answers are made up here.
  """
  # not async: sets the running version and flavour in the application env
  use ExUnit.Case, async: false
  @moduletag :backend

  alias Bonfire.Common.ReleaseCheck

  @github_url "https://api.github.com/repos/bonfire-networks/bonfire-app/releases"
  @distribution_url "https://example.com/VERSION"

  @releases ["v1.1.3-alpha.9", "v1.1.3-beta.1", "v1.1.2", "v1.1.1-beta.23"]

  setup do
    previous =
      for key <- [:app_version, :flavour], do: {key, Application.fetch_env(:bonfire, key)}

    on_exit(fn ->
      for {key, value} <- previous do
        case value do
          {:ok, value} -> Application.put_env(:bonfire, key, value)
          :error -> Application.delete_env(:bonfire, key)
        end
      end
    end)

    for url <- [@github_url, @distribution_url],
        do: Bonfire.Common.Cache.remove("fetched_body:#{url}")

    Process.put([:bonfire_common, ReleaseCheck, :enabled], true)
    :ok
  end

  defp running(version), do: Application.put_env(:bonfire, :app_version, version)

  defp following(tag), do: Process.put([:bonfire, :release_tag], tag)

  # answers each URL from `answers`, and records every requested URL (with its headers) in the test process
  defp serve(answers) do
    test_pid = self()

    Tesla.Mock.mock(fn %{url: url, headers: headers} ->
      send(test_pid, {:requested, url, headers})

      case Map.fetch(answers, url) do
        {:ok, {:error, _} = error} -> error
        {:ok, body} -> %Tesla.Env{status: 200, body: body}
        :error -> %Tesla.Env{status: 404, body: "not found"}
      end
    end)
  end

  defp github_releases(tags, drafts) do
    Enum.map(tags, &%{"tag_name" => &1, "draft" => false, "prerelease" => false}) ++
      Enum.map(drafts, &%{"tag_name" => &1, "draft" => true, "prerelease" => false})
  end

  defp serve_github(tags, drafts \\ []),
    do: serve(%{@github_url => Jason.encode!(github_releases(tags, drafts))})

  describe "release_stage/0" do
    test "is inferred from the running version's suffix" do
      for {version, expected} <- [
            {"1.1.3-alpha.9", :alpha},
            {"1.1.0-rc.1", :rc},
            {"1.1.0-beta.29", :beta},
            {"1.1.2", :stable}
          ] do
        running(version)
        assert ReleaseCheck.release_stage() == expected, "for #{version}"
      end
    end

    test "is the stage of the latest-* tag the operator follows, whatever the running version" do
      for {tag, running_version, expected} <- [
            {"latest", "1.1.3-beta.1", :stable},
            {"latest-rc", "1.1.2", :rc},
            {"latest-beta", "1.1.2", :beta},
            {"latest-alpha", "1.1.2", :alpha}
          ] do
        running(running_version)
        following(tag)
        assert ReleaseCheck.release_stage() == expected, "for #{tag}"
      end
    end

    test "is inferred when the operator pins a version or follows a tag that is not a stage" do
      running("1.1.0-rc.1")

      for tag <- ["1.1.0-rc.1", "1.0.4", "latest-unstable"] do
        following(tag)
        assert ReleaseCheck.release_stage() == :rc, "for #{tag}"
      end
    end
  end

  describe "available_update/0 from GitHub releases" do
    test "offers a newer stable to a stable instance (control)" do
      running("1.1.2")
      serve_github(["v1.1.3" | @releases])

      assert ReleaseCheck.available_update() == "1.1.3"
    end

    test "offers no pre-release to a stable instance" do
      running("1.1.2")
      serve_github(@releases)

      assert ReleaseCheck.available_update() == nil
      assert_received {:requested, @github_url, _}
    end

    test "offers a beta to an instance whose operator follows latest-beta while it runs a stable" do
      running("1.1.2")
      following("latest-beta")
      serve_github(@releases)

      assert ReleaseCheck.available_update() == "1.1.3-beta.1"
    end

    test "offers a newer beta to an alpha instance, since beta is more stable" do
      running("1.1.3-alpha.9")
      serve_github(@releases)

      assert ReleaseCheck.available_update() == "1.1.3-beta.1"
    end

    test "offers nothing to an instance that runs a version newer than every release" do
      running("1.2.0-alpha.1")
      serve_github(@releases)

      assert ReleaseCheck.available_update() == nil
    end

    test "ignores drafts and tags that are not versions" do
      running("1.1.2")
      serve_github(["not-a-version" | @releases], ["v1.2.0"])

      assert ReleaseCheck.available_update() == nil
    end

    test "sends a User-Agent, which GitHub requires" do
      running("1.1.2")
      serve_github(["v1.1.3" | @releases])

      assert ReleaseCheck.available_update() == "1.1.3"
      assert_received {:requested, @github_url, headers}
      assert {_, agent} = List.keyfind(headers, "user-agent", 0)
      assert agent =~ "Bonfire"
    end

    test "offers nothing when GitHub can't be reached" do
      running("1.1.2")
      serve(%{@github_url => {:error, :econnrefused}})

      assert ReleaseCheck.available_update() == nil
    end

    test "fetches nothing when the check is turned off" do
      Process.put([:bonfire_common, ReleaseCheck, :enabled], false)
      running("1.1.2")
      serve_github(["v1.1.3" | @releases])

      assert ReleaseCheck.available_update() == nil
      refute_received {:requested, _, _}
    end
  end

  describe "available_update/0 from version_check_url" do
    setup do
      Process.put([:bonfire, :flavour_overrides, :version_check_url], @distribution_url)
      :ok
    end

    test "offers the newer version the URL gives" do
      running("1.1.2")
      serve(%{@distribution_url => "1.1.3\n"})

      assert ReleaseCheck.available_update() == "1.1.3"
      refute_received {:requested, @github_url, _}
    end

    test "offers no pre-release the URL gives to a stable instance" do
      running("1.1.2")
      serve(%{@distribution_url => "1.1.3-beta.1"})

      assert ReleaseCheck.available_update() == nil
    end

    test "offers nothing when the URL answers with something that is not a version" do
      running("1.1.2")
      serve(%{@distribution_url => "<html><body>Bad gateway</body></html>"})

      assert ReleaseCheck.available_update() == nil
    end
  end

  describe "available_update/0 for a distribution that shows its own version" do
    setup do
      # ember is always a dependency (the base flavour), so it has a version to compare
      Application.put_env(:bonfire, :flavour, "ember")
      Process.put([:bonfire, :flavour_overrides, :version], true)

      {:ok, ember_version: Version.parse!(to_string(Application.spec(:ember, :vsn)))}
    end

    test "compares the URL's version with the distribution's, not Bonfire's", %{
      ember_version: ember_version
    } do
      Process.put([:bonfire, :flavour_overrides, :version_check_url], @distribution_url)
      newer = to_string(%{ember_version | patch: ember_version.patch + 1, pre: []})

      # Bonfire's own version is far ahead, so only a comparison with the distribution's offers `newer`
      running("99.0.0")
      serve(%{@distribution_url => newer})

      assert ReleaseCheck.available_update() == newer
    end

    test "does not offer the version the distribution already runs, even when it is newer than Bonfire's",
         %{
           ember_version: ember_version
         } do
      Process.put([:bonfire, :flavour_overrides, :version_check_url], @distribution_url)
      running("0.0.0")
      serve(%{@distribution_url => to_string(ember_version)})

      assert ReleaseCheck.available_update() == nil
    end

    test "offers no Bonfire release when the distribution sets no URL of its own" do
      running("1.1.2")
      serve_github(["v1.1.3" | @releases])

      assert ReleaseCheck.available_update() == nil
      refute_received {:requested, _, _}
    end
  end
end
