defmodule Bonfire.Common.StageFromLinkTest do
  @moduledoc "Any import source can be staged from a link: the link is fetched to a temp file, and the source stages it as it does an upload."
  use Bonfire.Common.DataCase, async: true

  @moduletag :backend

  alias Bonfire.Common.Import

  @fixtures Path.expand("../../../", __DIR__)
  @ics Path.join(@fixtures, "bonfire_gatherings/test/fixtures/totnes_cinema_subset.ics")
  @wxr Path.join(@fixtures, "bonfire_wordpress/test/fixtures/totnespulse_subset.xml")

  # the links people paste, all for the same Totnes feed
  @https "https://totnescinema.co.uk/03/events/list/?ical=1"
  @webcal "webcal://totnescinema.co.uk/03/?post_type=tribe_events&ical=1&eventDisplay=list"
  @google "https://www.google.com/calendar/render?cid=webcal%3A%2F%2Ftotnescinema.co.uk%2F03%2F%3Fpost_type%3Dtribe_events%26ical%3D1%26eventDisplay%3Dlist"

  # serves `body` with `content_type` for every request, and keeps the URLs asked for
  defp serve(body, content_type) do
    {:ok, requests} = Agent.start_link(fn -> [] end)

    Tesla.Mock.mock(fn %{url: url} ->
      Agent.update(requests, &[url | &1])
      %Tesla.Env{status: 200, headers: [{"content-type", content_type}], body: body}
    end)

    requests
  end

  defp stage_items(type, input) do
    assert {:ok, staged} = Import.stage_archive(type, input)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    staged.items
  end

  defp option_keys(items),
    do: Enum.flat_map(items, &Enum.map(&1[:options] || [], fn o -> o.key end))

  # a link can be kept in sync, a file can't: that is the only difference in what is offered
  defp without_keep_importing(items) do
    Enum.map(items, fn item ->
      Map.update(item, :options, [], fn opts ->
        Enum.reject(opts, &(&1.key == :keep_importing))
      end)
    end)
  end

  defp assert_same_but_keep_importing(from_link, from_file) do
    assert :keep_importing in option_keys(from_link)
    refute :keep_importing in option_keys(from_file)
    assert without_keep_importing(from_link) == without_keep_importing(from_file)
  end

  for {name, link} <- [https: @https, webcal: @webcal, google: @google] do
    if !Bonfire.Common.Extend.extension_enabled?(:bonfire_gatherings),
      do: @tag(skip: "stages a calendar, whose import is in `bonfire_gatherings`")

    test "an iCal feed's #{name} link stages the same as the file" do
      requests = serve(File.read!(@ics), "text/calendar; charset=utf-8")

      assert_same_but_keep_importing(
        stage_items(:ical, {:url, unquote(link)}),
        stage_items(:ical, @ics)
      )

      # asked for over https, whatever the link said it was
      assert [url] = Agent.get(requests, & &1)
      assert String.starts_with?(url, "https://totnescinema.co.uk/03")
    end
  end

  if !Bonfire.Common.Extend.extension_enabled?(:bonfire_wordpress),
    do: @tag(skip: "stages a WordPress export, whose import is in `bonfire_wordpress`")

  test "another source is staged from a link too" do
    serve(File.read!(@wxr), "application/xml")

    items = stage_items(:wordpress, {:url, "https://www.totnespulse.local/export.xml"})
    assert_same_but_keep_importing(items, stage_items(:wordpress, @wxr))
    assert [%{key: :posts, count: 4} | _] = items
  end

  if !Bonfire.Common.Extend.extension_enabled?(:bonfire_gatherings),
    do: @tag(skip: "stages a calendar, whose import is in `bonfire_gatherings`")

  test "a link that answers with a web page is refused, and says to upload the file instead" do
    serve("<html><body>Log in</body></html>", "text/html; charset=utf-8")

    assert {:error, message} = Import.stage_archive(:ical, {:url, @https})
    assert message =~ "web page, not a file"
  end

  test "a link to a private address is refused, and nothing is requested" do
    requests = serve(File.read!(@ics), "text/calendar")

    assert {:error, _} = Import.stage_archive(:ical, {:url, "http://127.0.0.1/events.ics"})
    assert Agent.get(requests, & &1) == []
  end

  test "a link to a kind of import that isn't available is refused" do
    assert {:error, _} = Import.stage_archive(:nope, {:url, @https})
  end
end
