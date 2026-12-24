defmodule Bonfire.Common.DetectLinkTest do
  @moduledoc "A pasted link is asked of every import source that can say whether it reads it, with the link fetched once."
  use Bonfire.Common.DataCase, async: true

  @moduletag :backend

  alias Bonfire.Common.Import

  @ics Path.join(
         Path.expand("../../../", __DIR__),
         "bonfire_gatherings/test/fixtures/totnes_cinema_subset.ics"
       )
  @link "https://totnescinema.local/events.ics"

  defmodule Strong do
    @behaviour Bonfire.Common.ImportModule
    def import_source, do: :strong
    def import_source_label, do: "Strong"

    def detect_link(_link, %{content_type: "text/calendar"}),
      do: {10, "https://totnescinema.local/events.ics"}

    def detect_link(_link, _unfurled), do: nil
  end

  defmodule Weak do
    @behaviour Bonfire.Common.ImportModule
    def import_source, do: :weak
    def import_source_label, do: "Weak"
    def detect_link(link, _unfurled), do: {1, link}
  end

  defmodule Feed do
    @behaviour Bonfire.Common.ImportModule
    def import_source, do: :feed
    def import_source_label, do: "Feed"

    # claims a page's feed, which is another link than the pasted one
    def detect_link(_link, %{feeds: [%{href: href} | _]}), do: {5, href}
    def detect_link(_link, _unfurled), do: nil
  end

  defmodule Silent do
    @behaviour Bonfire.Common.ImportModule
    def import_source, do: :silent
    def import_source_label, do: "Silent"
  end

  @sources [strong: Strong, weak: Weak, feed: Feed, silent: Silent]

  defp serve(body, content_type) do
    {:ok, requests} = Agent.start_link(fn -> [] end)

    Tesla.Mock.mock(fn %{url: url} ->
      Agent.update(requests, &[url | &1])
      %Tesla.Env{status: 200, headers: [{"content-type", content_type}], body: body}
    end)

    requests
  end

  defp detect!(link) do
    assert {:ok, matches} = Import.detect_link(link, sources: @sources)

    on_exit(fn ->
      for %{body_path: path} when is_binary(path) <- matches, do: File.rm_rf(Path.dirname(path))
    end)

    matches
  end

  test "a source that claims the link is returned with its score, label and link" do
    serve(File.read!(@ics), "text/calendar; charset=utf-8")

    assert [%{source: :strong, label: "Strong", score: 10, link: @link} | _] = detect!(@link)
  end

  test "sources that claim the link come back best first" do
    serve(File.read!(@ics), "text/calendar")

    assert [:strong, :weak] = detect!(@link) |> Enum.map(& &1.source)
  end

  test "a source without detect_link/2 is never returned" do
    serve(File.read!(@ics), "text/calendar")

    refute :silent in (detect!(@link) |> Enum.map(& &1.source))
  end

  test "a source that claims none of it gives no match" do
    serve("<html><body>Nothing here</body></html>", "text/html")

    # only the weak source claims everything
    assert [:weak] = detect!("https://nothing.local/") |> Enum.map(& &1.source)

    assert {:ok, []} =
             Import.detect_link("https://nothing.local/",
               sources: [strong: Strong, silent: Silent]
             )
  end

  test "a source can claim another link than the pasted one, such as the feed a page links" do
    serve(
      ~s(<html><head><link rel="alternate" type="text/calendar" href="/feed.ics"></head><body></body></html>),
      "text/html"
    )

    matches = detect!("https://venue.local/whats-on")

    assert %{link: "https://venue.local/feed.ics", source: :feed, body_path: nil} =
             Enum.find(matches, &(&1.source == :feed))

    # while the pasted link's own body is kept for a source that reads it
    assert %{body_path: path} = Enum.find(matches, &(&1.source == :weak))
    assert File.read!(path) =~ "/feed.ics"
  end

  # gives the page's title back as the link it claims, to show what a source is handed
  defmodule Title do
    @behaviour Bonfire.Common.ImportModule
    def import_source, do: :title
    def import_source_label, do: "Title"
    def detect_link(_link, %{other: %{"title" => title}}), do: {1, title}
    def detect_link(_link, _unfurled), do: nil
  end

  test "a page declared as Latin-1 in its Content-Type is handed to sources as UTF-8" do
    serve(
      <<"<html><head><title>Perch", 0xE8, "</title></head></html>">>,
      "text/html; charset=iso-8859-1"
    )

    assert {:ok, [%{link: "Perchè", body_path: path}]} =
             Import.detect_link("https://latin1.local/", sources: [title: Title])

    on_exit(fn -> path && File.rm_rf(Path.dirname(path)) end)
  end

  if !Bonfire.Common.Extend.extension_enabled?(:bonfire_gatherings),
    do: @tag(skip: "stages a calendar, whose import is in `bonfire_gatherings`")

  test "the link is fetched once, across detection and staging the match" do
    requests = serve(File.read!(@ics), "text/calendar")

    assert [%{link: @link, body_path: path} | _] = detect!(@link)
    assert File.read!(path) == File.read!(@ics)

    assert {:ok, staged} = Import.stage_archive(:ical, {:url, @link}, body_path: path)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    assert [%{key: :events, importable?: true} | _] = staged.items
    assert staged.link == @link

    assert [@link] = Agent.get(requests, & &1)
  end

  test "a link to a private address is refused, and nothing is requested" do
    requests = serve(File.read!(@ics), "text/calendar")

    assert {:error, _} = Import.detect_link("http://127.0.0.1/events.ics", sources: @sources)
    assert Agent.get(requests, & &1) == []
  end
end
