defmodule Bonfire.Common.Import.CSVSourceTest do
  @moduledoc "A CSV list (follows, blocks, bookmarks, circles...) is staged like any other import: what it holds is shown before anything is imported. A blocklist in Mastodon's format is split by severity."
  use Bonfire.Common.DataCase, async: true

  @moduletag :backend
  @moduletag :tmp_dir

  alias Bonfire.Common.Import
  alias Bonfire.Common.Import.CSVSource

  @mastodon_blocklist """
  #domain,#severity,#reject_media,#reject_reports,#public_comment,#obfuscate
  spam.example.local,suspend,true,true,spam,false
  hate.example.local,suspend,true,true,,false
  loud.example.local,silence,false,false,,false
  fine.example.local,noop,false,false,,false
  bad*.example.local,suspend,true,true,,true
  """

  defp write!(dir, name, content) do
    path = Path.join(dir, name)
    File.write!(path, content)
    path
  end

  defp stage!(type, path) do
    assert {:ok, staged} = Import.stage_archive(type, path)
    on_exit(fn -> File.rm_rf(staged.dir) end)
    staged
  end

  defp item(staged, key), do: Enum.find(staged.items, &(&1.key == key))

  test "a CSV type is staged by the CSV source, which isn't listed as a source of its own" do
    assert Import.archive_source(:following) == CSVSource
    assert Import.archive_source("blocks") == CSVSource
    refute CSVSource in Keyword.values(Import.archive_sources())
  end

  test "a follows list with the export's header row is staged with its count, the header left out",
       %{tmp_dir: dir} do
    path =
      write!(dir, "following.csv", """
      Account address
      alice@a.example.local
      @bob@b.example.local
      carol@c.example.local
      """)

    staged = stage!(:following, path)

    assert staged.type == :following
    assert %{importable?: true, count: 3} = item(staged, :following)
  end

  test "a list with no header row keeps its first entry", %{tmp_dir: dir} do
    path = write!(dir, "blocks.txt", "one.example.local\ntwo.example.local\n")

    assert %{count: 2} = item(stage!(:blocks, path), :blocks)
  end

  test "a Mastodon blocklist is split by severity, and what's left out is said",
       %{tmp_dir: dir} do
    staged = stage!(:blocks, write!(dir, "blocklist.csv", @mastodon_blocklist))

    assert %{importable?: true, count: 2} = item(staged, :blocks)
    assert %{importable?: true, count: 1} = item(staged, :silences)

    skipped = Enum.map(staged.summary, & &1.key)
    assert "fine.example.local" in skipped, "noop is skipped"
    assert "bad*.example.local" in skipped, "an obfuscated domain can't be blocked"
  end

  # as The Bad Space exports it: the comment before the flags, which are in capitals
  test "a Mastodon blocklist with its columns in another order is split by severity",
       %{tmp_dir: dir} do
    staged =
      stage!(
        :blocks,
        write!(dir, "blocklist.csv", """
        #domain,#severity,#public_comment,#reject_media,#reject_reports,#obfuscate
        spam.example.local,suspend,2023-09-11 - spam+https://a.example.local/@moderation/1,FALSE,FALSE,FALSE
        hate.example.local,suspend,Racism & supporting racists+,FALSE,FALSE,FALSE
        loud.example.local,silence,Harassment+,FALSE,FALSE,FALSE
        """)
      )

    assert %{count: 2} = item(staged, :blocks)
    assert %{count: 1} = item(staged, :silences)
  end

  # as Garden Fence's is: a quoted comment holding commas
  test "a Mastodon blocklist with quoted comments holding commas is read by its columns",
       %{tmp_dir: dir} do
    staged =
      stage!(
        :blocks,
        write!(dir, "blocklist.csv", """
        #domain,#severity,#reject_media,#reject_reports,#public_comment,#obfuscate
        spam.example.local,suspend,false,false,"anti-lgbtq, harassment, hate-speech, spam",false
        loud.example.local,silence,false,false,"harassment, ""brigading\""",false
        """)
      )

    assert %{count: 1} = item(staged, :blocks)
    assert %{count: 1} = item(staged, :silences)
    assert staged.summary == []
  end

  test "materializing gives each item's rows to its op", %{tmp_dir: dir} do
    staged = stage!(:blocks, write!(dir, "blocklist.csv", @mastodon_blocklist))

    assert {:ok, %{jobs: jobs}} = CSVSource.materialize(staged, [:blocks, :silences], [])

    assert %{op: "blocks_import", identifiers: ["spam.example.local", "hate.example.local"]} =
             Enum.find(jobs, &(&1.key == :blocks))

    assert %{op: "silences_import", identifiers: ["loud.example.local"]} =
             Enum.find(jobs, &(&1.key == :silences))
  end

  test "a circles list is staged as pairs", %{tmp_dir: dir} do
    path =
      write!(dir, "circles.csv", "friends,alice@a.example.local\nfriends,bob@b.example.local\n")

    staged = stage!(:circles, path)

    assert %{count: 2} = item(staged, :circles)

    assert {:ok,
            %{
              jobs: [
                %{op: "circles_import", identifiers: [{"friends", "alice@a.example.local"} | _]}
              ]
            }} =
             CSVSource.materialize(staged, [:circles], [])
  end
end
