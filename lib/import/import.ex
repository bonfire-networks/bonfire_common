defmodule Bonfire.Common.Import do
  @moduledoc """
  Importing data into Bonfire: the framework that extensions hook into with `Bonfire.Common.ImportModule`.

  A source stages a file (eg. an account archive) and lists what it offers; the picked items become jobs of this Oban worker, one per item, on the `import` queue; each job is done by the extension that declares its op. Every source's jobs share this worker, queue and args shape (`op`, `user_id`, `identifier`), so they all show in the same import status page.

  Jobs run as federation jobs do (`ActivityPub.Federator.Worker.run_job/2`): one that is rate limited waits and goes on, which costs it no attempt, and one refused (eg. an account of an instance we don't federate with) is cancelled with the reason, which the status page shows. So an op's `perform_import` should return the reason it was given (through `handle_error/3`), not a text of its own.
  """
  use Oban.Worker,
    queue: :import,
    max_attempts: 1

  use Arrows

  alias NimbleCSV.RFC4180, as: CSV

  import Untangle
  use Bonfire.Common.E
  use Bonfire.Common.Localise
  use Bonfire.Common.Config
  alias Bonfire.Common.Utils
  alias Bonfire.Common.Enums
  alias Bonfire.Common.ImportModule
  alias Bonfire.Common.Import.CSVSource

  # which import job each of a source's lists goes to
  @list_ops %{
    following: "follows_import",
    requests: "follows_import",
    ghosted: "ghosts_import",
    silenced: "silences_import",
    blocked: "blocks_import",
    bookmarks: "bookmarks_import",
    likes: "likes_import",
    boosts: "boosts_import",
    circles: "circles_import"
  }

  # the import types a single CSV upload can be, with the op its rows go to and whether the file has a header row
  @csv_types %{
    following: {"follows_import", true},
    ghosts: {"ghosts_import", true},
    silences: {"silences_import", true},
    blocks: {"blocks_import", true},
    bookmarks: {"bookmarks_import", false},
    circles: {"circles_import", false},
    likes: {"likes_import", false},
    boosts: {"boosts_import", false}
  }

  # the CSV list types an instance admin can import for the whole instance, and the ops their jobs may be
  @instance_wide_types [:blocks, :ghosts, :silences]
  @instance_wide_ops ["blocks_import", "ghosts_import", "silences_import"]

  @doc "The import types that can be imported for the whole instance (block lists), by someone who may block for the instance."
  def instance_wide_types, do: @instance_wide_types

  @doc """
  Import follows, ghosts, silences, blocks, bookmarks, circles, likes or boosts from a CSV file.

  ## Examples

      iex> import_from_csv_file(:following, scope, "path/to/file.csv")

  """
  def import_from_csv_file(type, scope, path) do
    case @csv_types[type] do
      {op, with_header} -> process_csv(op, scope, read_file(path), with_header)
      nil -> error(l("Please select a valid type of import"))
    end
  end

  # TODO: import keyword filters from a Mastodon-style `custom_filters.json` export: each filter's keywords go into the person's keyword lists, `"action": "hide"` into `[:activity_pub, :mrf_keyword, :reject]` and `"warn"` into `[:activity_pub, :mrf_keyword, :warn]`, a keyword with `"whole_word": false` as `*keyword*`. Titles, contexts, expiry and per-post filters are ignored. Parsed and saved in one write, not queued per row

  @doc "Checks an uploaded account archive zip and lists what it holds (see `staged_items/1`), without importing anything yet."
  def stage_archive(zip_path), do: stage_archive(:archive, zip_path)

  @doc """
  Stages the file at `path`, or the one `{:url, link}` points to, with the source registered as `type` (a key of `archive_sources/0`, as an atom or as the string a form sends).

  A link is fetched to a temp file, which the source stages as it does an upload, and which is removed after. It is fetched through `Bonfire.Common.HTTP`, which refuses private addresses, and is capped at the upload limit (`[Bonfire.UI.Social.ImportLive, :max_upload_size]`). `webcal://` is fetched as `https://`, and Google Calendar's `calendar/render?cid=<link>` as its `cid`.

  Option `headers:` (a list of `{name, value}`) is sent with a link's request, as a sync sends `If-None-Match` and `If-Modified-Since`; a link that answers `304 Not Modified` then gives `{:ok, :not_modified}`.

  Option `body_path:` (a match of `detect_link/2`) stages from that already downloaded file instead of fetching the link again; `body_headers:` (its response headers, as `detect_link/2` returns them) give the staged import its `etag` and `last_modified`, and `headers:` has no use. The file is left where it is for the caller to remove. A source that stages from the link itself (`stage_link/2`) ignores them, and is given option `unfurled:` (the match's, from `detect_link/2`) to read instead of fetching the page again. `unfurled:` is always the unfurl of the link being staged. When that link was found on a pasted page (a match whose link is not the pasted one), the page's unfurl is given as option `page_unfurled:` instead, for a source that reads a hint from the page (eg. a ticket site); a source that stages from its own link has no use for it, and it is not kept in the staged import's options.

  Limitations: a link that needs a login (eg. Facebook's export link) answers a web page, which is refused; the file is only checked by the source, not by its type; there is no way to send a login, and `headers:` is ignored for an uploaded file.
  """
  def stage_archive(type, path_or_link, opts \\ []) do
    case archive_source(type) do
      nil -> {:error, l("This kind of import isn't available")}
      CSVSource -> stage_csv(csv_type(type), path_or_link, opts)
      source -> stage_source(source, path_or_link, opts)
    end
  end

  # a CSV list is staged by `CSVSource` for its type, from a link fetched as any source's file is
  defp stage_csv(type, {:url, link}, opts),
    do: stage_fetched(&CSVSource.stage(&1, type), link, opts)

  defp stage_csv(type, path, _opts), do: CSVSource.stage(path, type)

  @doc """
  Stages the link with the picked source (`type`, as `stage_archive/3`), and when that finds nothing, with every other source that claims it (`stage_detected/2`).

  The picked source finds nothing when it returns an error or stages no item that can be imported. Then the other sources are asked: when any of them stages something, returns `{:ok, %{staged: list, fediverse: link, picked: label}}` as `stage_detected/2` does, with `picked` the label of the picked source. When none does, returns what the picked source returned, so its own error is the one shown. When the picked source stages something, returns it as `stage_archive/3` does. `opts` go to the picked source's `stage_archive/3`.

  Limitations: the link may be fetched twice, once by the picked source and once by detection; the picked source's error is not shown when another source can read the link; a fediverse object at the link is not offered, only sources that stage. Alternative to read a link with no type picked: `stage_detected/2`.
  """
  def stage_link_or_detect(link, type, opts \\ []) do
    picked = archive_source(type)
    first = stage_archive(type, {:url, link}, opts)

    if picked && nothing_staged?(first) do
      others = Enum.reject(archive_sources(), fn {_key, source} -> source == picked end)

      case stage_detected(link, sources: others) do
        {:ok, %{staged: [_ | _]} = result} ->
          # what the picked source staged with nothing to import is not kept
          with {:ok, %{dir: dir}} when is_binary(dir) <- first,
               true <- staged_dir?(dir),
               do: File.rm_rf(dir)

          {:ok, Map.put(result, :picked, picked.import_source_label())}

        _ ->
          first
      end
    else
      first
    end
  end

  defp nothing_staged?({:ok, %{items: items}}), do: not Enum.any?(items, & &1.importable?)
  defp nothing_staged?({:ok, _other}), do: false
  defp nothing_staged?(_error), do: true

  # a source that stages from the link itself (`Bonfire.Common.ImportModule` `stage_link/1`) isn't given a fetched file
  defp stage_source(source, {:url, link}, opts) do
    if Code.ensure_loaded?(source) and function_exported?(source, :stage_link, 2) do
      # the form's other fields for this source, kept so a sync can stage again with them
      fields =
        opts
        |> Keyword.drop([:headers, :body_path, :body_headers, :unfurled, :page_unfurled])
        |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

      with {:ok, staged} <-
             source.stage_link(link, fields ++ Keyword.take(opts, [:unfurled, :page_unfurled])) do
        staged = from_link(staged, staged[:link] || link, [])

        {:ok,
         if(fields == [], do: staged, else: Map.put(staged, :stage_options, Map.new(fields)))}
      end
    else
      stage_fetched(source, link, opts)
    end
  end

  # `stage` is what stages the fetched file: a source's `stage/1`, or the CSV source's for one type
  defp stage_fetched(stage, link, opts) when is_function(stage, 1) do
    if is_binary(opts[:body_path]),
      do: stage_downloaded(stage, link, opts),
      else: stage_download(stage, link, opts)
  end

  defp stage_fetched(source, link, opts), do: stage_fetched(&source.stage/1, link, opts)

  # already downloaded by `detect_link/2`
  defp stage_downloaded(stage, link, opts) do
    with {:ok, url} <- link_url(link),
         {:ok, staged} <- stage.(opts[:body_path]),
         do: {:ok, from_link(staged, url, opts[:body_headers] || [])}
  end

  defp stage_download(stage, link, opts) do
    with {:ok, path, url, headers} <- fetch_link(link, opts[:headers] || []) do
      try do
        with {:ok, staged} <- stage.(path), do: {:ok, from_link(staged, url, headers)}
      after
        File.rm(path)
      end
    else
      :not_modified -> {:ok, :not_modified}
      other -> other
    end
  end

  # a file given to a source that only reads a link gets that source's own message about what to give
  defp stage_source(source, path, _opts) do
    if link_only?(source), do: source.stage_link(nil, []), else: source.stage(path)
  end

  @doc """
  Whether a source can only be staged from a link: it has `stage_link/2` and no `stage/1`. `type` is a source's key (an atom, or the string a form sends) or its module.

  Limitations: found by reflection on the loaded module, so a type that names no enabled source, and nil, are not link-only (false); a source that has both, or neither, isn't either. Alternative for a source that takes a file as well as a link: give it both functions.
  """
  def link_only?(type) do
    source = if is_atom(type) and Code.ensure_loaded?(type), do: type, else: archive_source(type)

    not is_nil(source) and Code.ensure_loaded?(source) and
      function_exported?(source, :stage_link, 2) and
      not function_exported?(source, :stage, 1)
  end

  # what staged from a link adds: where it came from (`link`, as fetched) and the headers to ask again with (`etag`, `last_modified`), and on each importable item the option to keep importing from the link (see `Bonfire.Social.Import.Subscriptions`)
  defp from_link(staged, url, headers) do
    # how often by default: as often as the source says the link changes, else the picker's default
    keep = %{
      key: :keep_importing,
      label: l("Regularly check and import updates"),
      default: false,
      interval: staged[:refresh_minutes]
    }

    items =
      for item <- staged.items do
        if item.importable?,
          do: Map.update(item, :options, [keep], &(List.wrap(&1) ++ [keep])),
          else: item
      end

    staged
    |> Map.put(:items, items)
    |> Map.merge(%{
      link: url,
      etag: header(headers, "etag"),
      last_modified: header(headers, "last-modified")
    })
  end

  defp header(headers, name),
    do: Enum.find_value(headers, fn {k, v} -> String.downcase(k) == name && v end)

  # the link's file, in a temp file the caller removes. Options: `allow_html: true` takes a web page too, `dir:` is where to write it (the system temp dir by default)
  defp fetch_link(link, request_headers, opts \\ []) do
    with {:ok, url} <- link_url(link),
         {:ok, %{status: 200, body: stream, headers: headers}} <-
           fetch(
             url,
             request_headers,
             Config.get([Bonfire.UI.Social.ImportLive, :max_upload_size], 500_000_000),
             opts[:allow_html] == true
           ) do
      path =
        Path.join(
          opts[:dir] || System.tmp_dir!(),
          "link-#{Needle.UID.generate()}#{Path.extname(URI.parse(url).path || "")}"
        )

      try do
        stream |> Enum.into(File.stream!(path))
        {:ok, path, url, headers}
      rescue
        e in Bonfire.Common.HTTP.Error ->
          File.rm(path)
          error(e, l("This link could not be fetched"))
      end
    else
      {:ok, %{status: 304}} -> :not_modified
      {:ok, %{status: status}} -> error(status, l("This link could not be fetched"))
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, reason} -> error(reason, l("This link could not be fetched"))
    end
  end

  defp fetch(url, headers, max_bytes, allow_html?) do
    Bonfire.Common.HTTP.get_stream(url, headers,
      follow_redirects: 5,
      max_body_bytes: max_bytes,
      check_headers: fn _status, headers ->
        case Enum.find_value(headers, fn {k, v} -> String.downcase(k) == "content-type" && v end) do
          "text/html" <> _ when not allow_html? ->
            {:error,
             l("This link gave a web page, not a file: download the file and upload it instead")}

          _ ->
            :ok
        end
      end
    )
  end

  # a link as people paste it, as the URL to fetch: a calendar app's `webcal://` is `https://`, and Google Calendar's "add by link" page holds the calendar's own link as its `cid`
  defp link_url(link) when is_binary(link) do
    case URI.parse(String.trim(link)) do
      %URI{scheme: scheme} = uri when scheme in ["webcal", "webcals"] ->
        link_url(URI.to_string(%{uri | scheme: "https"}))

      %URI{scheme: scheme, host: host, path: "/calendar/render", query: query}
      when scheme in ["http", "https"] and is_binary(host) and is_binary(query) ->
        case URI.decode_query(query) do
          %{"cid" => cid} when cid != "" -> link_url(cid)
          _ -> error(link, l("This link isn't one that can be fetched"))
        end

      %URI{scheme: scheme, host: host} = uri
      when scheme in ["http", "https"] and is_binary(host) ->
        {:ok, URI.to_string(uri)}

      _ ->
        error(link, l("This link isn't one that can be fetched"))
    end
  end

  defp link_url(link), do: error(link, l("This link isn't one that can be fetched"))

  @doc """
  Finds which import sources can read a pasted link, best first, downloading and unfurling it once.

  The link is fetched like `stage_archive/3` fetches one (through `Bonfire.Common.HTTP`, which refuses private addresses, capped at the upload limit; `webcal://` is fetched as `https://`) except that a web page is accepted, and kept in a temp file. It is unfurled from that file (`Unfurl.unfurl_html/3`, with no favicon or oEmbed request, so `oembed` is nil), and each source adopting `Bonfire.Common.ImportModule` with `detect_link/2` is asked to claim it with the result (see that callback).

  Returns `{:ok, matches}`, each `%{source:, label:, score:, link:, body_path:, headers:, unfurled:, page_unfurled:}`: the source's key and label, its score, the link to stage with it, and, when that link is the pasted one, the downloaded file, its response headers and what unfurl read from it, to stage from with `stage_archive/3`'s `body_path:`, `body_headers:` and `unfurled:` (so no second request). `page_unfurled` is what unfurl read from the pasted page, on every match: for a match whose link is another one (a feed, a venue's client link) `unfurled` is nil and only `page_unfurled` is set, so a source can read hints from the page it was found on. `[]` when no source claims the link. The files are in a staging dir that is removed after the usual retention, or sooner by removing the dir of `body_path`; with no match it is removed at once.

  Option `sources:` (`[key: module]`) asks only those, instead of every one of `archive_sources/0`.

  Costs one request for the pasted link. Each match whose link is another one costs its own request when it is staged. Limitations: a source without `detect_link/2` is never returned, so choose it with the type dropdown instead; a page that builds its content in JavaScript shows only what its HTML holds; only the pasted link is read, never what it links to, apart from what a source asks to stage.
  """
  def detect_link(link, opts \\ []) do
    with {:ok, matches, _fediverse} <- detect(link, opts), do: {:ok, matches}
  end

  @actor_types ~w(Person ProfilePage Organization Group Application Service)

  @doc """
  Whether the page unfurled says it is about an account (`:account`) or something else (`:post`), from its `og:type` (`profile`) and its JSON-LD types (`Person`, `ProfilePage`, `Organization`...). It reads only what the page gave, and fetches nothing.

  Limitation: a page that declares neither is taken for a post.
  """
  def activitypub_kind(%{} = unfurled) do
    # unfurl keeps the Open Graph tags without their `og:` prefix
    og_type = get_in(unfurled, [:facebook, "type"])

    json_ld_types =
      for %{"@type" => type} <- List.wrap(unfurled[:json_ld]), t <- List.wrap(type), do: t

    if og_type == "profile" or Enum.any?(json_ld_types, &(&1 in @actor_types)),
      do: :account,
      else: :post
  end

  defp detect(link, opts) do
    sources = opts[:sources] || archive_sources()

    with {:ok, dir} <- make_staging_dir() do
      case detect_fetched(link, dir, sources) do
        {:ok, [_ | _], _} = found ->
          enqueue_archive_cleanup(dir)
          found

        other ->
          File.rm_rf(dir)
          other
      end
    end
  end

  @doc """
  The ActivityPub object a link points at, when what `detect_link/2` unfurled for it says so: its `application/activity+json` (or `application/ld+json` with the ActivityStreams profile) alternate link, or the link itself when it answered with one of those types. Nil otherwise.

  Limitation: it only reads what the page declares, so a fediverse page that doesn't link its object (or builds the link with JavaScript) isn't found; it doesn't check the object exists.
  """
  def activitypub_link(%{} = unfurled) do
    ap_type? = fn type ->
      type = type |> to_string() |> String.downcase()

      String.starts_with?(type, "application/activity+json") or
        (String.starts_with?(type, "application/ld+json") and
           String.contains?(type, "https://www.w3.org/ns/activitystreams"))
    end

    cond do
      ap_type?.(unfurled[:content_type] || "") -> unfurled[:url]
      feed = Enum.find(List.wrap(unfurled[:feeds]), &ap_type?.(&1.type)) -> feed.href
      true -> nil
    end
  end

  @doc """
  Detects which sources can read a pasted link (`detect_link/2`) and stages each of them, so the person can pick among what every one offers.

  Returns `{:ok, %{staged: staged_list, fediverse: link}}`: `staged_list` is best match first, each as `stage_archive/3` returns it plus `detected: %{label:, best?:, link:}` (the source's label, whether it is the best match, whose items are the ones to tick by default, and the pasted link, which a kept link is listed under), `[]` when no source reads the link; `fediverse` is `%{link:, kind:}` for the link's ActivityPub object (`activitypub_link/1`, `activitypub_kind/1`), or nil; nothing is fetched or created for it. When no source reads the link and none is a fediverse object, it is the error of the first match that failed to stage, if any. A match that fails to stage while another succeeds is left out (and logged). The pasted link's downloaded file is removed once they are staged. Options go to `detect_link/2`.

  Costs one request for the pasted link, then what each match's staging costs: none for a source staging from the pasted link (it is staged from the file already downloaded), one for a feed a page links, two for a Spektrix venue. All of them run before the person picks. Limitation: the matches are staged one after the other.
  """
  def stage_detected(link, opts \\ []) do
    with {:ok, matches, fediverse} <- detect(link, opts) do
      try do
        results =
          matches
          |> Enum.with_index()
          |> Enum.map(fn {match, i} ->
            with {:ok, staged} <- stage_match(match) do
              {:ok,
               Map.put(staged, :detected, %{
                 label: match.label,
                 best?: i == 0,
                 link: String.trim(link)
               })}
            end
          end)

        case {for({:ok, staged} <- results, do: staged), results} do
          {[], []} ->
            {:ok, %{staged: [], fediverse: fediverse}}

          # nothing to import from it, but it is a fediverse object
          {[], [error | _]} when is_nil(fediverse) ->
            error

          {staged, _} ->
            for {:error, e} <- results, do: warn(e, "A detected source could not stage the link")
            {:ok, %{staged: staged, fediverse: fediverse}}
        end
      after
        for %{body_path: path} when is_binary(path) <- matches,
            dir = Path.dirname(path),
            staged_dir?(dir),
            do: File.rm_rf(dir)
      end
    end
  end

  defp stage_match(%{body_path: path} = match) when is_binary(path),
    do:
      stage_archive(match.source, {:url, match.link},
        body_path: path,
        body_headers: match.headers,
        unfurled: match.unfurled,
        page_unfurled: match.page_unfurled
      )

  defp stage_match(match),
    do: stage_archive(match.source, {:url, match.link}, page_unfurled: match.page_unfurled)

  defp detect_fetched(link, dir, sources) do
    with {:ok, path, url, headers} <- fetch_link(link, [], allow_html: true, dir: dir) do
      unfurled = unfurl_fetched(url, path, headers)

      matches =
        for {key, source} <- sources,
            Code.ensure_loaded?(source) and function_exported?(source, :detect_link, 2),
            {score, match_link} <- List.wrap(source.detect_link(url, unfurled)) do
          pasted? = match_link in [url, link]

          %{
            source: key,
            label: source.import_source_label(),
            score: score,
            link: match_link,
            body_path: if(pasted?, do: path),
            headers: if(pasted?, do: headers),
            unfurled: if(pasted?, do: unfurled),
            page_unfurled: unfurled
          }
        end

      fediverse =
        with link when is_binary(link) <- activitypub_link(unfurled),
             do: %{link: link, kind: activitypub_kind(unfurled)}

      {:ok, Enum.sort_by(matches, & &1.score, :desc), fediverse}
    end
  end

  # unfurl parses the file we already downloaded (`Unfurl.unfurl/2` would fetch the link again, and ask oEmbed providers and Wikipedia about it), so the link is requested once. A non-HTML answer's body is left in the file, as unfurl drops it
  defp unfurl_fetched(url, path, headers) do
    content_type =
      case header(headers, "content-type") do
        type when is_binary(type) ->
          type |> String.split(";") |> hd() |> String.trim() |> String.downcase()

        _ ->
          nil
      end

    unfurled =
      with true <- read_for_unfurl?(path, content_type),
           {:ok, unfurled} when is_map(unfurled) <-
             Unfurl.unfurl_html(
               url,
               Unfurl.Fetcher.decode_body(%{body: File.read!(path), headers: headers}),
               skip_fetches: true,
               collect_links: true,
               extra: %{status_code: 200}
             ) do
        unfurled
      else
        # not a page: as `Unfurl.unfurl/2` does, only what it is
        false ->
          %{status_code: 200, content_type: content_type}

        other ->
          debug(other, "Could not unfurl the link, detecting from its content type only")
          %{content_type: content_type}
      end

    # unfurl calls any page it parses `text/html`, including the XML it takes for one
    unfurled = if content_type, do: Map.put(unfurled, :content_type, content_type), else: unfurled

    Map.merge(unfurled, %{url: url, body_path: path, headers: headers})
  end

  # a page is read up to the size unfurl itself reads
  defp read_for_unfurl?(path, content_type) do
    max = Unfurl.Fetcher.max_body_bytes()

    (is_nil(content_type) or String.contains?(content_type, ["html", "xml"])) and
      match?({:ok, %{size: size}} when size <= max, File.stat(path))
  end

  @doc """
  The sources a whole file can be staged from, as `[key: module]`: every enabled module adopting `Bonfire.Common.ImportModule` that declares a key in `import_source/0` (eg. `:wordpress`), so an extension adds a source just by adopting the behaviour.
  """
  def archive_sources do
    declared =
      Bonfire.Common.ExtensionBehaviour.apply_modules_cached(
        ImportModule.modules(),
        :import_source
      )

    # the cached map holds both directions (module → key and key → module), so it's read from the modules' side
    for module <- ImportModule.modules(),
        key = declared[module],
        is_atom(key) and not is_nil(key),
        Bonfire.Common.Extend.module_enabled?(module),
        do: {key, module}
  end

  @doc "The registered source for `type`, matched by name so a string from a form never becomes an atom, else `Bonfire.Common.Import.CSVSource` for a CSV list type (see `csv_type/1`). Nil when there's none."
  def archive_source(type) when is_atom(type) and not is_nil(type),
    do: Keyword.get(archive_sources(), type) || csv_source(type)

  def archive_source(type) when is_binary(type),
    do:
      Enum.find_value(archive_sources(), fn {key, source} -> to_string(key) == type && source end) ||
        csv_source(type)

  def archive_source(_), do: nil

  defp csv_source(type), do: if(csv_type(type), do: CSVSource)

  @doc "The CSV list type that `type` names (eg. `:blocks`), as an atom or the string a form sends, matched by name so a string never becomes an atom. Nil when it names none."
  def csv_type(type) when is_atom(type) and not is_nil(type),
    do: if(Map.has_key?(@csv_types, type), do: type)

  def csv_type(type) when is_binary(type),
    do: Enum.find(Map.keys(@csv_types), &(to_string(&1) == type))

  def csv_type(_), do: nil

  @doc "The import op that the rows of a CSV list type go to (eg. `\"blocks_import\"` for `:blocks`), or nil."
  def csv_op(type) do
    case @csv_types[csv_type(type)] do
      {op, _with_header} -> op
      nil -> nil
    end
  end

  @doc "The enabled module that does `op`, among those declaring it in their `import_ops/0`. Nil when there's none."
  def op_handler(op) when is_binary(op) do
    with module when is_atom(module) and not is_nil(module) <-
           Bonfire.Common.ExtensionBehaviour.apply_modules_cached(
             ImportModule.modules(),
             :import_ops
           )[op],
         true <- Bonfire.Common.Extend.module_enabled?(module) do
      module
    else
      _ -> nil
    end
  end

  def op_handler(_), do: nil

  # the op of the job preparing an import (see `queue_import/4`), which this module does itself
  @materialize_op "import_materialize"

  @doc "What the import status page calls `op`: its handler's label, or nil."
  def op_label(@materialize_op), do: l("Preparing import")
  def op_label(op), do: from_handler(op, :import_op_label)

  @doc "What the import status page says one of `op`'s jobs is doing: its handler's phrase, else its label, else nil. Picked by op, never by matching a label, since labels are translated."
  def op_phrase(@materialize_op), do: op_label(@materialize_op)
  def op_phrase(op), do: from_handler(op, :import_op_phrase) || op_label(op)

  defp from_handler(op, fun) do
    with handler when not is_nil(handler) <- op_handler(op),
         true <- function_exported?(handler, fun, 1) do
      apply(handler, fun, [op])
    else
      _ -> nil
    end
  end

  @doc "The import job op for a list a source holds, by the list's key (eg. `:following`, `:ghosted`, `:likes`), or nil."
  def list_op(key), do: @list_ops[key]

  @doc "What a staged import offers, each with `key`, `label`, `count`, `importable?` and the `reason` when it isn't."
  def staged_items(%{items: items}), do: items

  @doc "What importing a staged import will do, said before it's started (eg. what's left out, what's already imported), as `%{key:, reason:}` lines."
  def staged_summary(staged), do: List.wrap(staged[:summary])

  @doc "The options `item` offers `user` (see `Bonfire.Common.ImportModule.t:item/0`): an option only for instance admins is left out for anyone else."
  def offered_options(item, user) do
    for option <- List.wrap(item[:options]),
        !option[:admin_only?] or instance_admin?(user),
        do: option
  end

  @doc "Whether `user` is an instance admin: allowed to configure the instance, as its settings pages check."
  def instance_admin?(nil), do: false

  def instance_admin?(user),
    do: Bonfire.Common.Settings.can_configure_instance?(user)

  # The picked items' options, as `key: true | false`: ticked or not among the options offered to `user`, matched as strings so a form's values never become atoms. An option `user` isn't offered (eg. an admin's) is left out, even when sent.
  defp option_flags(items, keys, ticked, user) do
    ticked = Enum.map(List.wrap(ticked), &to_string/1)

    for %{key: key} = item <- items,
        key in keys,
        %{key: option} <- offered_options(item, user),
        do: {option, to_string(option) in ticked}
  end

  @doc """
  Starts importing the picked items of a staged import into `user`'s account, in the background: saves `staged` in its dir and queues one job that prepares the import (see `perform/1`), which then queues the items' jobs. So a slow source (many authors' users to make, a live fetch) never holds up the person who clicked.

  `keys` are the picked items' keys, and `ticked` the values of the options ticked (see `Bonfire.Common.ImportModule.t:item/0`), both as the form sent them. `fields` is a map of the picker's text fields for this source, as the form sent them (string keys); only `"booking_site"` and `"interval"` (how often a kept link is checked, in minutes) are read, blank values are left out, and the source takes each as an option of its name (eg. `booking_site:`). Limitation: the fields are a fixed list here, so another source's field needs a change to it. Returns `{:ok, job}`, or an error when nothing importable was picked.

  `opts`: `scope: :instance_wide` imports for the whole instance (see `import_staged/3`), checked here and again when the job runs, so a job queued by someone who may no longer block for the instance does nothing.
  """
  def queue_import(
        user,
        %{dir: dir, items: items, source: _} = staged,
        keys,
        ticked \\ [],
        fields \\ %{},
        opts \\ []
      ) do
    keys = List.wrap(keys)
    importable = for %{importable?: true, key: key} <- items, do: key
    instance_wide? = opts[:scope] == :instance_wide

    cond do
      keys == [] ->
        error(l("Please pick something to import"))

      keys -- importable != [] ->
        error(keys -- importable, l("This archive doesn't hold that"))

      not staged_dir?(dir) ->
        error(dir, "Not a staged import dir")

      # checked again when the job runs (by `import_staged/3`), in case the person may no longer block for the instance
      (checked = check_instance_wide(instance_wide?, user, keys)) != :ok ->
        checked

      true ->
        File.write!(staged_path(dir), :erlang.term_to_binary(staged))

        job_enqueue(
          [queue: :import, priority: 0],
          %{
            "op" => @materialize_op,
            "user_id" => Enums.id(user),
            "identifier" => to_string(staged_key(staged)),
            "dir" => dir,
            "keys" => Enum.map(keys, &to_string/1),
            "options" => Enum.map(List.wrap(ticked), &to_string/1),
            "fields" => Map.new(field_opts(fields), fn {k, v} -> {to_string(k), v} end)
          }
          |> Map.merge(if instance_wide?, do: %{"scope" => "instance_wide"}, else: %{})
        )
    end
  end

  # the text fields of the picker that sources take (as `booking_site:`), as the form sent them
  @source_fields ~w(booking_site interval)a

  # matched against `@source_fields` as strings, so a form's keys never become atoms; blank values are left out
  defp field_opts(fields) when is_map(fields) do
    for key <- @source_fields,
        value = fields[to_string(key)],
        is_binary(value),
        String.trim(value) != "",
        do: {key, String.trim(value)}
  end

  defp field_opts(_), do: []

  defp staged_path(dir), do: Path.join(dir, "staged.term")

  defp source_key(source) do
    if function_exported?(source, :import_source, 0), do: source.import_source()
  end

  # the type a staged import names again (in its jobs and kept links): a CSV list's type, else its source's key
  defp staged_key(%{type: type}) when is_atom(type) and not is_nil(type), do: type
  defp staged_key(%{source: source}), do: source_key(source)

  @doc "The dir on our server holding a staged import's files."
  def staged_dir(%{dir: dir}), do: dir

  @doc "Makes a new, empty dir for a source to stage an import in, under the configured `archive_dir`. The caller queues its cleanup with `enqueue_archive_cleanup/1` once staging succeeds."
  def make_staging_dir do
    dir =
      Path.join(
        Config.get([__MODULE__, :archive_dir], System.tmp_dir!()),
        "import-" <> Needle.UID.generate()
      )

    with :ok <- File.mkdir_p(dir), do: {:ok, dir}
  end

  @doc """
  Imports the picked items of a staged import into `scope` (a user): the source materializes them as jobs (see `Bonfire.Common.ImportModule.materialize/3`), which are queued here.

  `only:` takes keys from `staged_items/1`, and anything not offered there as importable is refused. The staged dir comes from `staged` as the server kept it, never from the form. Other `opts` (the items' options, eg. `include_boosts:`) are passed on to the source. A person's import goes through `queue_import/4`, which runs this in a job.

  `scope: :instance_wide` imports for the whole instance instead: only the keys of `instance_wide_types/0` are taken, only jobs that block are queued, and only when `scope` (the user importing) may block for the instance; the jobs name no user. Its `keep_importing:` keeps the link for the instance (see `Bonfire.Social.Import.Subscriptions.subscribe/2`).

  Returns, for each item key, how many of its jobs were queued and how many failed to (`%{ok: n, error: n}`), what the source did itself (eg. `profile:`), what's left out (`skipped:`, the items that can't be imported then what the source left out) and anything that came in differently (`notes:`).
  """
  def import_staged(scope, %{source: source, items: items} = staged, opts) do
    keys = List.wrap(opts[:only])
    importable = for %{importable?: true, key: key} <- items, do: key
    instance_wide? = opts[:scope] == :instance_wide

    case keys -- importable do
      [] when keys != [] ->
        with :ok <- check_instance_wide(instance_wide?, scope, keys),
             {:ok, materialized} <-
               source.materialize(
                 staged,
                 keys,
                 opts |> Keyword.drop([:only]) |> Keyword.put(:current_user, scope)
               ),
             :ok <- check_instance_wide_ops(instance_wide?, materialized) do
          # an instance-wide job names no user, so nobody acts when it runs (see `perform/1`)
          user_id = if instance_wide?, do: "instance_wide", else: Enums.id(scope)

          keep_importing(scope, staged, keys, opts)

          # in the order the source gives them
          queued =
            Enum.reduce(List.wrap(materialized[:jobs]), %{}, fn job, acc ->
              counts =
                enqueue_many(job.op, user_id, job.identifiers, job[:args] || %{},
                  priority: job[:priority]
                )

              Map.update(acc, job.key, counts, &Map.merge(&1, counts, fn _, a, b -> a + b end))
            end)

          skipped =
            for(%{importable?: false} = item <- items, do: Map.take(item, [:key, :reason])) ++
              List.wrap(materialized[:skipped])

          {:ok,
           queued
           |> Map.merge(materialized[:done] || %{})
           |> Map.put(:skipped, skipped)
           # eg. posts brought in visible only to the person
           |> Map.put(:notes, List.wrap(materialized[:notes]))}
        end

      [] ->
        error(l("Please pick something to import"))

      not_offered ->
        error(not_offered, l("This archive doesn't hold that"))
    end
  end

  # an instance-wide import is only of block lists, by someone who may block for the instance
  defp check_instance_wide(false, _user, _keys), do: :ok

  defp check_instance_wide(true, user, keys) do
    cond do
      keys -- @instance_wide_types != [] ->
        error(
          keys -- @instance_wide_types,
          l("Only blocks, ghosts and silences can be imported for the whole instance")
        )

      Utils.maybe_apply(Bonfire.Boundaries, :can?, [user, :block, :instance]) != true ->
        error(l("You may not import blocks for the whole instance."))

      true ->
        :ok
    end
  end

  # whatever the keys, the source's jobs must only block, for the whole instance
  defp check_instance_wide_ops(false, _materialized), do: :ok

  defp check_instance_wide_ops(true, materialized) do
    case Enum.reject(List.wrap(materialized[:jobs]), &(&1.op in @instance_wide_ops)) do
      [] ->
        :ok

      other ->
        error(
          Enum.map(other, & &1.op),
          l("Only blocks, ghosts and silences can be imported for the whole instance")
        )
    end
  end

  # an import staged from a link, with "keep importing" ticked, is saved as the person's subscription to the link (see `Bonfire.Social.Import.Subscriptions`); what was picked is kept, so each fetch can import it again
  defp keep_importing(scope, %{link: link, source: _} = staged, keys, opts)
       when is_binary(link) do
    if opts[:keep_importing] == true do
      chosen =
        opts
        |> Keyword.drop([:only, :keep_importing, :current_user, :scope, :interval])
        |> Map.new()

      case Utils.maybe_apply(Bonfire.Social.Import.Subscriptions, :subscribe, [
             scope,
             %{
               # a link several sources were found for is kept as the pasted one, each source keeping the link it staged
               link: staged[:detected][:link] || link,
               source_link: link,
               source: staged_key(staged),
               keys: keys,
               options: chosen,
               # how often was picked, else how often the source says the link changes
               interval: minutes(opts[:interval]),
               refresh_minutes: staged[:refresh_minutes],
               name: staged[:name],
               stage_options: staged[:stage_options],
               etag: staged[:etag],
               last_modified: staged[:last_modified],
               scope: opts[:scope]
             }
           ]) do
        {:ok, _} -> :ok
        other -> error(other, "Could not keep importing from this link")
      end
    end
  end

  defp keep_importing(_scope, _staged, _keys, _opts), do: nil

  # a number of minutes, as a form sends it or given, else nil
  defp minutes(minutes) when is_integer(minutes) and minutes > 0, do: minutes

  defp minutes(minutes) when is_binary(minutes) do
    case Integer.parse(minutes) do
      {minutes, ""} when minutes > 0 -> minutes
      _ -> nil
    end
  end

  defp minutes(_), do: nil

  @doc false
  def enqueue_archive_cleanup(dir) do
    job_enqueue(
      [
        queue: :import,
        schedule_in: div(archive_retention(), 1000)
      ],
      %{"op" => "archive_cleanup", "dir" => dir}
    )
  end

  defp read_file(path) do
    path
    |> File.read!()

    # |> File.stream!(read_ahead: 100_000) # FIXME?
  end

  defp process_csv(type, scope, csv, with_header)

  defp process_csv("circles_import" = type, scope, csv, with_header) when is_binary(csv) do
    csv
    |> parse_pairs(with_header)
    |> enqueue_many(type, scope, ...)
  end

  defp process_csv(type, scope, csv, with_header) when is_binary(csv) do
    csv
    |> parse_list(with_header)
    |> enqueue_many(type, scope, ...)
  end

  defp process_csv("circles_import" = type, scope, csv, with_header) do
    # using Stream for circles with two columns
    csv
    |> CSV.parse_stream(skip_headers: with_header)
    |> Stream.map(fn data_cols ->
      case data_cols do
        [circle_name, username] ->
          enqueue_many(
            type,
            scope,
            {String.trim(circle_name), String.trim(username) |> String.trim_leading("@")}
          )

        _ ->
          # Skip invalid rows
          {:ok, %{errors: ["Invalid format"]}}
      end
    end)
    |> results_return()
  end

  #  for any other types that have a single (relevant) column
  defp process_csv(type, scope, csv, with_header) do
    # using Stream
    csv
    |> CSV.parse_stream(skip_headers: with_header)
    |> Stream.map(fn data_cols ->
      enqueue_many(
        type,
        scope,
        data_cols
        |> List.first()
        |> String.trim()
        |> String.trim_leading("@")
      )
    end)
    |> results_return()
  end

  @doc "The identifiers in a list file (handles or URLs, one per row, in the first column), as the CSV upload and an archive's lists both hold them."
  def parse_list(csv, with_header) when is_binary(csv) do
    csv
    |> parse_rows(with_header)
    |> Enum.map(&(&1 |> List.first() |> String.trim() |> String.trim_leading("@")))
    |> Enum.reject(&(&1 == ""))
  end

  @doc "The `{circle name, handle}` pairs in a circles file."
  def parse_pairs(csv, with_header) when is_binary(csv) do
    csv
    |> parse_rows(with_header)
    # For circles, we need both columns: circle_name,username
    |> Enum.map(fn row ->
      case row do
        [circle_name, username] ->
          {String.trim(circle_name), String.trim(username) |> String.trim_leading("@")}

        [_single_value] ->
          # If only one column, skip this row as it's invalid
          nil

        _ ->
          nil
      end
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.reject(&(&1 == {"", ""}))
  end

  defp parse_rows(csv, with_header) do
    case csv
         |> CSV.parse_string(skip_headers: with_header) do
      # for cases where its a simple text file
      [] -> [[csv]]
      csv -> csv
    end
    |> debug()
  end

  @doc """
  Queues one job of `op` per identifier, for `scope` (a user id, or `\"instance_wide\"`), each carrying `extra_args`. Returns how many were queued and how many failed to.

  `priority:` is Oban's (a lower number runs first, default 1), eg. 0 for an outbox's posts, so someone moving here sees their own posts before their likes, bookmarks and other lists come in.

  `unique:` is Oban's too, eg. `[keys: [:op, :identifier], states: [:available, :scheduled], period: :infinity]` so a job already waiting isn't queued twice.
  """
  def enqueue_many(op, scope, identifiers, extra_args \\ %{}, opts \\ [])

  def enqueue_many(op, scope, identifiers, extra_args, opts) when is_list(identifiers) do
    identifiers
    |> Enum.map(fn identifier ->
      enqueue(op, scope, identifier, extra_args, job_spec(opts))
    end)
    |> results_return()
  end

  def enqueue_many(op, scope, identifier, extra_args, opts) do
    enqueue(op, scope, identifier, extra_args, job_spec(opts))
    |> List.wrap()
    |> results_return()
  end

  defp job_spec(opts),
    do:
      [queue: :import, priority: opts[:priority] || 1] ++
        if(opts[:unique], do: [unique: opts[:unique]], else: [])

  defp enqueue(op, scope, {circle_name, username}, _extra_args, spec),
    do:
      job_enqueue(spec, %{
        "op" => op,
        "user_id" => scope,
        "context" => circle_name,
        "identifier" => username
      })

  # `extra_args` carry what every item of one import shares, eg. the staged dir of an archive's media
  defp enqueue(op, scope, identifier, extra_args, spec),
    do:
      job_enqueue(
        spec,
        Map.merge(extra_args, %{"op" => op, "user_id" => scope, "identifier" => identifier})
      )

  defp job_enqueue(spec, worker_args),
    do: new(worker_args, spec) |> Bonfire.Common.TestInstanceRepo.oban_insert()

  defp results_return(results) do
    results
    |> Enum.frequencies_by(fn
      {:ok, %{errors: errors}} when is_list(errors) and errors != [] and not is_nil(errors) ->
        error(errors, "import error")
        :error

      {:ok, result} ->
        debug(result, "import result")
        :ok

      other ->
        error(other, "import error")
        :error
    end)
  end

  @doc """
  Performs a queued import job: its op is done by the extension declaring it (see `op_handler/1`), for the user who queued it, or instance-wide.

  ## Examples

      iex> perform(%{args: %{"op" => "follows_import", "user_id" => "user1", "identifier" => "id1"}})
      :ok

      iex> perform(%{args: %{"op" => "blocks_import", "user_id" => "instance_wide", "identifier" => "id1"}})
      :ok

  """
  @impl Oban.Worker
  def perform(job) do
    # most ops fetch from other servers, so they wait when rate limited, and are cancelled when refused, as federation jobs
    case Bonfire.Common.Extend.maybe_module(ActivityPub.Federator.Worker) do
      nil -> do_perform(job)
      federation_worker -> federation_worker.run_job(job, fn -> do_perform(job) end)
    end
  end

  defp do_perform(%{args: %{"op" => "archive_cleanup", "dir" => dir}}) when is_binary(dir) do
    # only ever a dir staging made, so a job's args can't point the cleanup anywhere else
    if staged_dir?(dir) do
      # a job run before its time (Oban's inline mode runs scheduled jobs straight away) leaves the dir, since its import may not have read it yet
      with {:ok, %{mtime: mtime}} <- File.stat(dir, time: :posix),
           true <- System.os_time(:millisecond) - mtime * 1000 >= archive_retention() do
        File.rm_rf(dir)
      end

      :ok
    else
      error(dir, "Not a staged import dir, not deleting it")
    end
  end

  # The job preparing an import (see `queue_import/4`): reads the staged import back from its dir, matches the picked items and options against what it offers (never trusting the job's args to name anything else), and imports them for the person who queued it. Options only for instance admins are dropped for anyone else.
  defp do_perform(%{
         args:
           %{
             "op" => @materialize_op,
             "user_id" => user_id,
             "identifier" => source_key,
             "dir" => dir
           } = args
       }) do
    with true <- staged_dir?(dir) || {:error, :not_a_staged_dir},
         {:ok, binary} <- File.read(staged_path(dir)),
         %{dir: ^dir, source: source, items: items} = staged <-
           :erlang.binary_to_term(binary, [:safe]),
         ^source <- archive_source(source_key) || {:error, :unknown_source},
         {:ok, user} <- user_by_id_or_username(user_id) do
      picked = Enum.map(List.wrap(args["keys"]), &to_string/1)
      keys = for %{importable?: true, key: key} <- items, to_string(key) in picked, do: key

      case import_staged(
             user,
             staged,
             [only: keys] ++
               option_flags(items, keys, args["options"], user) ++
               field_opts(args["fields"]) ++
               if(args["scope"] == "instance_wide", do: [scope: :instance_wide], else: [])
           ) do
        {:ok, _report} -> :ok
        other -> other
      end
    else
      {:error, _} = e -> e
      other -> error(other, "Could not prepare this import")
    end
  end

  defp do_perform(%{
         args: %{"op" => op, "user_id" => "instance_wide", "identifier" => identifier}
       }) do
    # the job doesn't say who queued it, so nobody acts when it runs: a system path
    perform_op(op, identifier, scope: :instance_wide, skip_boundary_check: true)
  end

  defp do_perform(%{
         args: %{
           "op" => "circles_import",
           "user_id" => user_id,
           "context" => circle_name,
           "identifier" => username
         }
       }) do
    with {:ok, user} <- user_by_id_or_username(user_id) do
      perform_op("circles_import", {circle_name, username}, current_user: user)
    end
  end

  defp do_perform(%{
         args: %{"op" => op, "user_id" => user_id, "identifier" => identifier} = args
       }) do
    with {:ok, user} <- user_by_id_or_username(user_id) do
      perform_op(
        op,
        identifier,
        Enums.filter_empty(
          [
            current_user: user,
            media_dir: args["media_dir"],
            # what the source queued with every item of the import (see `enqueue_many/5`)
            args: Map.drop(args, ["op", "user_id", "identifier"])
          ],
          []
        )
      )
    end
  end

  @doc "Whether `dir` is a dir `make_staging_dir/0` made, so a job's args can't point an op at files anywhere else."
  def staged_dir?(dir) when is_binary(dir),
    do:
      Path.dirname(dir) ==
        Path.expand(Config.get([__MODULE__, :archive_dir], System.tmp_dir!())) and
        String.starts_with?(Path.basename(dir), "import-")

  def staged_dir?(_), do: false

  # an op nobody declares fails its job, so a typo or a disabled extension shows as an error rather than as done
  defp perform_op(op, identifier, opts) do
    case op_handler(op) do
      nil -> error(op, "No enabled extension handles this import")
      handler -> handler.perform_import(op, identifier, opts)
    end
  end

  # loaded as for a signed-in user (with their settings and account's), as the ops read the importer's settings
  defp user_by_id_or_username(user_id),
    do: Utils.maybe_apply(Bonfire.Me.Users, :by_username, [user_id, [preload: :current]])

  defp archive_retention,
    do: Config.get([__MODULE__, :archive_retention]) || to_timeout(day: 7)

  @doc "Logs an item that failed to import, and returns the error for its job: a reason given as a code (eg. `{:error, :not_allowed}`) or a refusal stays as it is, so the job can go by it (see `perform/1`), anything else becomes its message."
  def handle_error(_op, identifier, error) do
    error(
      error,
      "could not import #{if is_binary(identifier), do: identifier, else: inspect(identifier)}"
    )

    job_error(error)
  end

  defp job_error({:error, reason} = error) when is_atom(reason) and not is_nil(reason), do: error

  defp job_error({:error, {kind, _reason}} = error) when kind in [:cancel, :reject, :ssrf],
    do: error

  defp job_error({kind, _reason} = refused) when kind in [:cancel, :reject], do: refused
  defp job_error(error), do: {:error, Bonfire.Common.Errors.error_msg(error)}
end
