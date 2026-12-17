defmodule Bonfire.Common.Import.CSVSource do
  @moduledoc """
  Stages a CSV list (follows, blocks, ghosts, silences, bookmarks, circles, likes or boosts, see `Bonfire.Common.Import.csv_type/1`), uploaded or from a link, so what it holds is shown before anything is imported, as for any other source of `Bonfire.Common.ImportModule`.

  It declares no `import_source/0`, since it reads several types: `Bonfire.Common.Import.archive_source/1` gives it for any CSV list type, and `Bonfire.Common.Import.stage_archive/3` calls `stage/2` with the type. The staged import keeps the type as `type`, which its jobs and kept links name.

  A blocks list in Mastodon's blocklist format (a `#domain,#severity,...` header) is split by severity: `suspend` is blocked, `silence` is silenced, and `noop` is left out.

  A sync of a kept block list (`sync: true` in `materialize/3`) leaves out the domains already blocked as it says, for the instance or for the person (see `Bonfire.Federate.ActivityPub.Instances.blocked_domains/3`). Handles and profile links are queued again each time.

  Limitations: `materialize/3` holds each item's identifiers in memory, as `t:Bonfire.Common.ImportModule.job/0` takes a list; a domain that leaves a kept list is not unblocked (no `sync_gone/3`).
  """
  @behaviour Bonfire.Common.ImportModule

  use Bonfire.Common.Localise
  import Untangle
  alias NimbleCSV.RFC4180, as: CSV
  alias Bonfire.Common.Import

  # TODO: `sync_gone/3`, to lift what a kept list no longer has, only where this list was what added it, once that is decided

  @doc """
  Reads the CSV list at `path` as `type` (an atom of `Bonfire.Common.Import.csv_type/1`), one row at a time, and writes each row to a new staged dir, so a large file is never held in memory.

  The first row is left out when it is a header: when it starts with `#`, or none of its cells has a `.` or `@` (eg. the export's `Account address`). A list with no header keeps its first row. A row starting with `#`, a blank row, and an identifier with a `*` (an obfuscated domain) are left out; a circles row needs two cells, the circle and the handle.

  Returns the staged import, with one item per op its rows go to (two for a Mastodon blocklist with silenced domains) and a summary line for each row left out, or an error when the file isn't a CSV list.
  """
  def stage(path, type) when is_binary(path) and is_atom(type) and not is_nil(type) do
    with {:ok, dir} <- Import.make_staging_dir() do
      keys = item_keys(type)
      files = Map.new(keys, &{&1, File.open!(rows_path(dir, &1), [:write, :binary])})

      try do
        {counts, skipped, _columns} =
          path
          |> File.stream!()
          |> CSV.parse_stream(skip_headers: false)
          |> Stream.with_index()
          |> Enum.reduce({Map.new(keys, &{&1, 0}), [], nil}, fn
            {row, 0}, {counts, skipped, nil} = acc ->
              if header?(row),
                do: {counts, skipped, columns(row)},
                else: add_row(acc, row, type, files)

            {row, _}, acc ->
              add_row(acc, row, type, files)
          end)

        Import.enqueue_archive_cleanup(dir)

        {:ok,
         %{
           source: __MODULE__,
           type: type,
           dir: dir,
           items: items(type, counts),
           summary: Enum.reverse(skipped)
         }}
      rescue
        e in NimbleCSV.ParseError ->
          File.rm_rf(dir)
          error(e, l("This file isn't a CSV list"))
      after
        Enum.each(files, fn {_key, file} -> File.close(file) end)
      end
    end
  end

  @doc "One job per picked item, with the item's rows as its identifiers and its op from `Bonfire.Common.Import.csv_op/1`. The rows are read back from the staged dir, never from the form."
  @impl Bonfire.Common.ImportModule
  def materialize(%{dir: dir, items: items}, keys, opts) do
    if Import.staged_dir?(dir) do
      {:ok,
       %{
         jobs:
           for(
             %{key: key, importable?: true} <- items,
             key in keys,
             do: %{
               key: key,
               op: Import.csv_op(key),
               identifiers: maybe_not_blocked(read_rows(dir, key), key, opts)
             }
           )
       }}
    else
      error(dir, "Not a staged import dir")
    end
  end

  # how each block list item blocks (as its import op does)
  @block_types %{blocks: [:ghost, :silence], ghosts: [:ghost], silences: [:silence]}

  # a sync of a kept block list leaves out the domains already blocked as it says, so a big list doesn't queue a job per row each time. Handles and links are always kept: only a bare domain is checked
  defp maybe_not_blocked(identifiers, key, opts) do
    block_types = @block_types[key]
    scope = if opts[:scope] == :instance_wide, do: :instance_wide, else: opts[:current_user]
    domains = for id when is_binary(id) <- identifiers, domain?(id), do: id

    if opts[:sync] == true and block_types != nil and scope != nil and domains != [] do
      blocked =
        Bonfire.Common.Utils.maybe_apply(
          Bonfire.Federate.ActivityPub.Instances,
          :blocked_domains,
          [domains, block_types, scope],
          fallback_return: MapSet.new()
        )

      Enum.reject(identifiers, &(is_binary(&1) and MapSet.member?(blocked, &1)))
    else
      identifiers
    end
  end

  defp domain?(id), do: not String.contains?(id, ["@", "/", ":"])

  # a blocks list can hold silenced domains too, when it says their severity
  defp item_keys(:blocks), do: [:blocks, :silences]
  defp item_keys(type), do: [type]

  defp rows_path(dir, key), do: Path.join(dir, "#{key}.csv")

  defp read_rows(dir, key) do
    path = rows_path(dir, key)

    if File.exists?(path) do
      path
      |> File.stream!()
      |> CSV.parse_stream(skip_headers: false)
      |> Enum.map(fn
        [circle, handle] -> {circle, handle}
        [identifier] -> identifier
      end)
    else
      []
    end
  end

  defp header?([first | _] = row),
    do: String.starts_with?(first, "#") or not Enum.any?(row, &String.contains?(&1, [".", "@"]))

  defp header?(_), do: false

  # the header's column names, lowercased without their `#`, by position
  defp columns(row),
    do: Enum.map(row, &(&1 |> String.trim() |> String.trim_leading("#") |> String.downcase()))

  defp add_row({counts, skipped, columns}, row, type, files) do
    case row(row, type, columns) do
      {:ok, key, cells} ->
        IO.binwrite(files[key], CSV.dump_to_iodata([cells]))
        {Map.update!(counts, key, &(&1 + 1)), skipped, columns}

      {:skip, identifier, reason} ->
        {counts, [%{key: identifier, reason: reason} | skipped], columns}

      :ignore ->
        {counts, skipped, columns}
    end
  end

  # which item a row goes to, with the cells to keep
  defp row(row, type, columns) do
    case Enum.map(row, &String.trim/1) do
      [] ->
        :ignore

      ["" | _] ->
        :ignore

      ["#" <> _ | _] ->
        :ignore

      [circle, handle | _] when type == :circles ->
        {:ok, :circles, [circle, String.trim_leading(handle, "@")]}

      [first | _] when type == :circles ->
        {:skip, first, l("A circles row needs the circle and the handle")}

      [first | _] = cells ->
        identifier = String.trim_leading(first, "@")

        cond do
          String.contains?(identifier, "*") ->
            {:skip, identifier, l("Hidden in the list, so it can't be imported")}

          type == :blocks ->
            by_severity(identifier, severity(cells, columns))

          true ->
            {:ok, type, [identifier]}
        end
    end
  end

  defp severity(cells, columns) when is_list(columns) do
    case Enum.find_index(columns, &(&1 == "severity")) do
      nil -> nil
      index -> cells |> Enum.at(index, "") |> String.downcase()
    end
  end

  defp severity(_cells, _columns), do: nil

  defp by_severity(identifier, severity) when severity in [nil, "", "suspend"],
    do: {:ok, :blocks, [identifier]}

  defp by_severity(identifier, "silence"), do: {:ok, :silences, [identifier]}

  defp by_severity(identifier, "noop"),
    do: {:skip, identifier, l("Listed with no action (noop)")}

  defp by_severity(identifier, severity),
    do: {:skip, identifier, l("Unknown severity: %{severity}", severity: severity)}

  # a blocks list's silences item is only offered when it has some
  defp items(type, counts) do
    for key <- item_keys(type),
        key == type or counts[key] > 0 do
      count = counts[key]

      %{
        key: key,
        label: label(key),
        count: count,
        importable?: count > 0,
        reason: if(count == 0, do: l("Nothing to import in this list"))
      }
    end
  end

  defp label(:following), do: l("Follows")
  defp label(:blocks), do: l("Blocks")
  defp label(:silences), do: l("Silences")
  defp label(:ghosts), do: l("Ghosts")
  defp label(:bookmarks), do: l("Bookmarks")
  defp label(:circles), do: l("Circles")
  defp label(:likes), do: l("Likes")
  defp label(:boosts), do: l("Boosts")
end
