defmodule Bonfire.Common.ReleaseCheck do
  @moduledoc """
  Finds whether a newer release is out at the stability stage the instance's operator runs, for the update notice in the footer.

  Stages, least stable first: alpha, beta, rc, stable. An instance is offered releases at its own stage or a more stable one, and only versions newer than the one it runs. The same tiers decide which `latest-*` Docker tags a release gets (`just release-tags`).

  Releases come from the GitHub Releases of the app's `source_url` (in mix.exs) by default. A `source_url` that is not on github.com gives no releases, so no notice. A distribution that shows its own version (`config :bonfire, :flavour_overrides, version: true`) sets `version_check_url:` there too: a plain-text file holding its latest version, compared with the distribution's own version, so its instances only see its own releases.
  """
  use Bonfire.Common.Config

  @stages [:alpha, :beta, :rc, :stable]

  @doc """
  The stability stage the operator runs: `:alpha`, `:beta`, `:rc` or `:stable`.

  It comes from the image tag the operator follows, the `release_tag` config (from the `APP_VERSION` env var, which the Co-op Cloud recipe also uses to pick the image): `latest` gives `:stable`, and `latest-rc`, `latest-beta` or `latest-alpha` give that stage. Any other value, such as a pinned version (`1.1.2`) or `latest-unstable`, is ignored. Then the stage is inferred from the running version: a `-rc`, `-beta` or `-alpha` suffix gives that stage, no suffix gives `:stable`.

  The inferred stage can be wrong. The `latest-*` tags are cumulative (a stable release is also tagged `latest-beta`), so an operator who follows `latest-beta` while it points at a stable runs a version without a suffix, and is taken to run stable until the next beta. Set `APP_VERSION` to the tag you follow to avoid that. A Docker or bare-metal install that does not set it always gets the inferred stage.
  """
  def release_stage do
    case Config.get(:release_tag) do
      "latest" -> :stable
      "latest-rc" -> :rc
      "latest-beta" -> :beta
      "latest-alpha" -> :alpha
      _ -> stage_of(running_version())
    end
  end

  @doc """
  The newest version the instance is offered, as a string, or nil when there is none.

  A version is offered when it is newer than the running one and its stage is `release_stage/0` or more stable. Nil also when the check is turned off (`config :bonfire_common, #{inspect(__MODULE__)}, enabled: false`, the default in tests), when the releases can't be fetched or parsed, and for a distribution that shows its own version but sets no `version_check_url` (Bonfire's releases are not its releases).

  The answer is fetched with `Bonfire.Common.HTTP.get_cached_body/2` and cached for 12 hours, so a call with a cold cache waits for the fetch. GitHub allows 60 unauthenticated requests an hour per IP address, and the cache keeps an instance at about 2 a day.
  """
  def available_update do
    with true <- Config.get([__MODULE__, :enabled], Config.env() != :test),
         running when is_binary(running) <- running_version(),
         {:ok, running} <- Version.parse(running),
         [_ | _] = candidates <- fetch_candidates() do
      min_stage = Enum.find_index(@stages, &(&1 == release_stage()))

      candidates
      |> Enum.flat_map(fn candidate ->
        with {:ok, version} <- Version.parse(candidate),
             true <- Enum.find_index(@stages, &(&1 == stage_of(candidate))) >= min_stage,
             :gt <- Version.compare(version, running) do
          [version]
        else
          _ -> []
        end
      end)
      |> Enum.max(Version, fn -> nil end)
      |> case do
        nil -> nil
        version -> to_string(version)
      end
    else
      _ -> nil
    end
  end

  defp running_version do
    if Config.get([:flavour_overrides, :version], false),
      do: Config.app_module().flavour_version(),
      else: Config.app_module().version()
  end

  defp fetch_candidates do
    case Config.get([:flavour_overrides, :version_check_url]) do
      url when is_binary(url) and url != "" ->
        [String.trim(Bonfire.Common.HTTP.get_cached_body(url) || "")]

      _ ->
        # Bonfire's releases are not a distribution's own releases
        if Config.get([:flavour_overrides, :version], false),
          do: [],
          else: github_release_versions()
    end
  end

  defp github_release_versions do
    # the app's `source_url` in mix.exs, eg. https://github.com/bonfire-networks/bonfire-app
    with "https://github.com/" <> org_and_repo <- Config.app_module().project()[:source_url],
         body when is_binary(body) <-
           Bonfire.Common.HTTP.get_cached_body(
             "https://api.github.com/repos/#{String.trim_trailing(org_and_repo, "/")}/releases",
             # GitHub refuses requests without one
             headers: [{"user-agent", "Bonfire update check"}]
           ),
         {:ok, releases} when is_list(releases) <- Jason.decode(body) do
      for %{"tag_name" => "v" <> version} = release <- releases,
          release["draft"] != true,
          do: version
    else
      _ -> []
    end
  end

  defp stage_of(version) when is_binary(version) do
    cond do
      String.contains?(version, "-rc") -> :rc
      String.contains?(version, "-beta") -> :beta
      String.contains?(version, "-alpha") -> :alpha
      true -> :stable
    end
  end

  defp stage_of(_), do: :stable
end
