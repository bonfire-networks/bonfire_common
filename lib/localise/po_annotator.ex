defmodule Bonfire.Common.Localise.POAnnotator do
  @moduledoc """
  Records which pages each translatable string actually appeared on, and writes those URLs into the .po files as translator-visible comments.

  A translator looking at a bare msgid like "Post" has very little to go on: the `#:` occurrence line gives a filename, which helps a developer and almost nobody else. This annotator adds a `#.` developer comment naming the real pages the string rendered on, which Transifex shows alongside the string — so the translator can open the page and see it in context.

      #. URLs: https://campground.bonfire.cafe/settings/user/extensions
      #: lib/integration.ex:11
      msgid "Posts"

  ## How it works

  `l/4` and `lc/4` expand to include a call to `maybe_patch_pot_with_url_ast/4`, which is a no-op unless the env's own variable is set when the caller compiles: `BONFIRE_POT_URL_BASE_DEV` in `:dev` (for annotating while browsing), `BONFIRE_POT_URL_BASE` in `:test` (set by CI, so local test runs don't pay for it). When active, each render looks up the current page from the process tree (`:bonfire_current_url`) and casts to this GenServer, which batches edits and rewrites the .po file after a few seconds of inactivity (`@after_seconds_inactivity`), keeping at most `@default_max_urls` URLs per entry. Parsing and composition go through `Expo` rather than string munging, so existing entries and comments survive.

  ## What this means in practice

  **Coverage is a side effect of browsing.** A string is only annotated if a developer, running with `BONFIRE_POT_URL_BASE` set, actually visited a page that rendered it. Strings behind rarely-visited screens, error states, or admin-only flows will have no URLs — their absence says nothing about whether the string is used. To improve coverage, browse the app with the variable set and commit the resulting .po changes.
  """

  use GenServer
  import Untangle
  use Bonfire.Common.Config

  # Configuration for max URLs per entry
  @default_max_urls 4
  # 5 seconds
  @after_seconds_inactivity 5000
  @comment_prefix " URLs: "

  # Helper to patch POT files with runtime URL context (dev and test only)
  def maybe_patch_pot_with_url_ast(msgid, domain, file, line) do
    case url_base(Config.env()) do
      nil ->
        quote do: :ok

      url_host ->
        # debug(msgid, "Will annotate POT file with URL host #{url_host} at #{(file)}:#{(line)} ")
        quote do
          case Bonfire.Common.Localise.POAnnotator.get_process_current_url() do
            nil ->
              :ok

            url ->
              Bonfire.Common.Localise.POAnnotator.patch_async(
                unquote(msgid),
                unquote(domain),
                unquote(file),
                unquote(line),
                unquote(url_host),
                url
              )
          end
        end
    end
  end

  # each env has its own switch: annotating in dev while browsing doesn't make every local test run pay for it too
  defp url_base(:dev), do: System.get_env("BONFIRE_POT_URL_BASE_DEV")
  defp url_base(:test), do: System.get_env("BONFIRE_POT_URL_BASE")
  defp url_base(_), do: nil

  @doc """
  Helper to get current URL from runtime context
  """
  def get_process_current_url do
    ProcessTree.get(:bonfire_current_url)
  end

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  end

  @doc """
  Asynchronously patches POT file with URL context.
  """
  def patch_async(msgid, domain, file, line, url_host, url) do
    if Process.whereis(__MODULE__) do
      GenServer.cast(__MODULE__, {:patch_url, msgid, domain, file, line, url_host, url})
    else
      error(
        msgid,
        "POAnnotator GenServer not running, cannot patch POT file at #{file}:#{line}"
      )
    end

    :ok
  end

  @doc """
  Writes every pending annotation to disk now, and returns once they are written.

  Writes are normally delayed until a file has been quiet for a few seconds, and nothing writes the rest when the VM halts. Call this at the end of a test suite, so the annotations of the pages it rendered are not lost.
  """
  def flush do
    if Process.whereis(__MODULE__),
      do: GenServer.call(__MODULE__, :flush, to_timeout(minute: 5)),
      else: :ok
  end

  # GenServer callbacks

  def init(_) do
    {:ok,
     %{
       # pot_file => %Expo.Messages{}
       parsed_cache: %{},
       # pot_file => %{{msgid, file} => [position in the messages list]}
       lookup_cache: %{},
       # {pot_file, {msgid, file}, url} already handled: every render casts, so a repeat must cost no more than this lookup
       seen: MapSet.new(),
       # {pot_file, {msgid, file}} whose URL comment is at the cap, so no further URL can change it
       full: MapSet.new(),
       # pot_file => timer_ref
       pending_writes: %{},
       # Track which files have changes pending
       dirty_files: MapSet.new(),
       # {pot_file, {msgid, file}} of entries already warned about as missing
       warned: MapSet.new()
     }}
  end

  def handle_cast({:patch_url, msgid, domain, file, line, url_host, url}, state) do
    pot_file =
      determine_pot_file(domain)

    # Normalize the file path to match what's in POT files
    relative_file = normalize_file_path(file)

    # the line is left out of the key: it drifts whenever the code above the string changes, until the next `gettext.extract`, and the entry is the same string in the same file
    entry_key = {msgid, relative_file}
    seen_key = {pot_file, entry_key, url}

    if MapSet.member?(state.seen, seen_key) or MapSet.member?(state.full, {pot_file, entry_key}) do
      {:noreply, state}
    else
      handle_patch(pot_file, entry_key, line, seen_key, url_host, url, state)
    end
  end

  defp handle_patch(
         pot_file,
         {msgid, relative_file} = entry_key,
         line,
         seen_key,
         url_host,
         url,
         state
       ) do
    # Ensure file is loaded and parsed
    case ensure_file_parsed(pot_file, state) do
      {:ok, new_state} ->
        # Check if this entry exists
        lookup = Map.get(new_state.lookup_cache, pot_file, %{})

        if positions = Map.get(lookup, entry_key) do
          # Entry exists, check if URL needs to be added/updated
          {result, updated_state} =
            update_entry_url_if_changed(new_state, pot_file, entry_key, positions, url_host, url)

          updated_state = %{updated_state | seen: MapSet.put(updated_state.seen, seen_key)}

          case result do
            :changed ->
              # Only schedule write if something actually changed
              schedule_write(pot_file)
              dirty_files = MapSet.put(updated_state.dirty_files, pot_file)
              {:noreply, %{updated_state | dirty_files: dirty_files}}

            :unchanged ->
              # No changes needed
              {:noreply, updated_state}
          end
        else
          # Entry doesn't exist yet (maybe new translation, or a path that does not match the references)
          # Once per entry: this runs on every render of the string, so a mismatch would otherwise log millions of times in a test suite
          warned_key = {pot_file, entry_key}

          if MapSet.member?(new_state.warned, warned_key) do
            {:noreply, new_state}
          else
            warn(
              "You might want to run `just mix gettext.extract` as an entry was not found: \"#{msgid}\" at #{url} from #{relative_file}:#{line} in POT file #{pot_file}"
            )

            {:noreply, %{new_state | warned: MapSet.put(new_state.warned, warned_key)}}
          end
        end

      {:error, reason} ->
        warn(reason, "Failed to parse POT file: #{pot_file}")
        {:noreply, state}
    end
  end

  # Add this new function to normalize file paths
  defp normalize_file_path(file) do
    # Convert absolute path to relative, and handle extensions subdirectory
    relative = Path.relative_to_cwd(file)

    # Remove the "{extensions,deps,forks}/{extension_name}/" prefix if present: the .po references are relative to the extension, wherever it is installed (`deps/` on CI)
    case String.split(relative, "/", parts: 3) do
      [dir, _extension_name, rest] when dir in ["extensions", "deps", "forks"] -> rest
      _ -> relative
    end
  end

  # a call is handled after every cast already in the mailbox, so all patches sent before `flush/0` are in `dirty_files` by now
  def handle_call(:flush, _from, state) do
    for pot_file <- state.dirty_files do
      case Process.get({:write_timer, pot_file}) do
        nil -> :ok
        timer_ref -> Process.cancel_timer(timer_ref)
      end

      case Map.get(state.parsed_cache, pot_file) do
        %Expo.Messages{} = messages ->
          File.write!(pot_file, IO.iodata_to_binary(Expo.PO.compose(messages)))

        _ ->
          warn(pot_file, "No parsed messages found in POT file, cannot flush")
      end
    end

    {:reply, :ok, %{state | dirty_files: MapSet.new(), pending_writes: %{}}}
  end

  def handle_info({:write_file, pot_file}, state) do
    # Only write if file is actually dirty
    state =
      if MapSet.member?(state.dirty_files, pot_file) do
        case Map.get(state.parsed_cache, pot_file) do
          %Expo.Messages{} = messages ->
            Task.start(fn ->
              try do
                content =
                  Expo.PO.compose(messages)

                File.write!(pot_file, content)
              rescue
                e ->
                  warn(e, "Failed to write POT file #{pot_file}")
              end
            end)

          _ ->
            warn(pot_file, "No parsed messages foun in POT file, cannot write")
        end

        # Remove from dirty files
        %{state | dirty_files: MapSet.delete(state.dirty_files, pot_file)}
      else
        state
      end

    # Remove from pending writes
    pending_writes = Map.delete(state.pending_writes, pot_file)
    {:noreply, %{state | pending_writes: pending_writes}}
  end

  # Private functions

  # the sources `mix bonfire.localise.sync` gathers from every extension (and the app's own, copied beside them), which CI pushes to translators
  defp determine_pot_file(""), do: "priv/localisation/default.pot"

  defp determine_pot_file(domain) when is_binary(domain) do
    "priv/localisation/#{domain}.pot"
  end

  defp determine_pot_file(_), do: "priv/localisation/default.pot"

  defp ensure_file_parsed(pot_file, state) do
    case Map.get(state.parsed_cache, pot_file) do
      nil ->
        # Load and parse file using Expo
        case load_pot_file_with_expo(pot_file) do
          {:ok, messages} ->
            # Build lookup cache for fast entry existence checks
            lookup = build_lookup_cache(messages)

            parsed_cache = Map.put(state.parsed_cache, pot_file, messages)
            lookup_cache = Map.put(state.lookup_cache, pot_file, lookup)

            {:ok, %{state | parsed_cache: parsed_cache, lookup_cache: lookup_cache}}

          error ->
            error
        end

      _messages ->
        # Already parsed
        {:ok, state}
    end
  end

  defp load_pot_file_with_expo(pot_file) do
    case Expo.PO.parse_file(pot_file) do
      {:ok, messages} ->
        {:ok, messages}

      {:error, :enoent} ->
        # File doesn't exist, create empty structure
        {:ok, %Expo.Messages{messages: [], headers: []}}

      {:error, error} ->
        error(error, "Failed to parse POT file: #{pot_file}")
    end
  end

  # {msgid, file} => positions of the messages it refers to, so a patch updates those directly instead of walking every message
  defp build_lookup_cache(%Expo.Messages{messages: messages}) do
    messages
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {message, position}, acc ->
      case message do
        %{msgid: msgid_parts, references: references}
        when is_struct(message, Expo.Message.Singular) or is_struct(message, Expo.Message.Plural) ->
          msgid_parts
          |> IO.iodata_to_binary()
          |> build_lookup_keys(references)
          # several references in one file are now the same key
          |> Enum.uniq()
          |> Enum.reduce(
            acc,
            &Map.update(&2, &1, [position], fn positions -> [position | positions] end)
          )

        _ ->
          acc
      end
    end)
  end

  defp build_lookup_keys(msgid, references) do
    try do
      references
      |> Enum.map(fn
        {file, _line} -> {msgid, file}
        [{file, _line}] -> {msgid, file}
      end)
    rescue
      e ->
        warn(
          e,
          "Failed to build lookup keys for msgid '#{msgid}' with references: #{inspect(references)}"
        )

        []
    end
  end

  # updates only the messages the entry's references point to; also records the entry as full once it holds the max number of URLs, so later patches for it return before reaching here
  defp update_entry_url_if_changed(state, pot_file, entry_key, positions, url_host, url) do
    case Map.get(state.parsed_cache, pot_file) do
      %Expo.Messages{messages: messages} = expo_messages ->
        max_urls = Config.get(:pot_max_urls_per_entry, @default_max_urls)

        {updated_messages, changed?, full?} =
          Enum.reduce(positions, {messages, false, true}, fn position, {msgs, changed?, full?} ->
            msg = Enum.at(msgs, position)

            {msgs, changed?, comments} =
              case update_url_comments_if_needed(msg.extracted_comments, url_host, url) do
                {:changed, updated_comments} ->
                  {List.replace_at(msgs, position, %{msg | extracted_comments: updated_comments}),
                   true, updated_comments}

                {:unchanged, comments} ->
                  {msgs, changed?, comments}
              end

            {msgs, changed?, full? and length(existing_urls(comments)) >= max_urls}
          end)

        state =
          if full?,
            do: %{state | full: MapSet.put(state.full, {pot_file, entry_key})},
            else: state

        if changed? do
          updated_expo_messages = %{expo_messages | messages: updated_messages}
          parsed_cache = Map.put(state.parsed_cache, pot_file, updated_expo_messages)
          {:changed, %{state | parsed_cache: parsed_cache}}
        else
          {:unchanged, state}
        end

      _ ->
        {:unchanged, state}
    end
  end

  @doc """
  Combines several annotated copies of the same `.po` into one: each entry gets the URLs found in any copy (the first copy's first), capped at the same number as when annotating. Everything else comes from the first copy.

  CI spreads the test suite over several jobs, and each annotates only the strings its own tests rendered, so their copies are merged before being pushed to translators (see `mix bonfire.localise.merge_annotations`).
  """
  def merge_annotations([%Expo.Messages{} = first | rest]) do
    max_urls = Config.get(:pot_max_urls_per_entry, @default_max_urls)
    urls_in_rest = Enum.map(rest, &urls_by_message/1)

    messages =
      Enum.map(first.messages, fn message ->
        key = message_key(message)

        case existing_urls(message.extracted_comments) ++
               Enum.flat_map(urls_in_rest, &Map.get(&1, key, [])) do
          [] ->
            message

          urls ->
            urls = urls |> Enum.uniq() |> Enum.take(max_urls)

            other_comments =
              Enum.reject(message.extracted_comments, &String.starts_with?(&1, @comment_prefix))

            %{
              message
              | extracted_comments: [@comment_prefix <> Enum.join(urls, " ") | other_comments]
            }
        end
      end)

    %{first | messages: messages}
  end

  defp urls_by_message(%Expo.Messages{messages: messages}) do
    Map.new(messages, &{message_key(&1), existing_urls(&1.extracted_comments)})
  end

  defp message_key(%{msgid: msgid} = message),
    do: {Map.get(message, :msgctxt), IO.iodata_to_binary(msgid)}

  # the URLs in an entry's URL comment line(s); merges them if there are somehow several lines
  defp existing_urls(extracted_comments) when is_list(extracted_comments) do
    extracted_comments
    |> Enum.filter(&String.starts_with?(&1, @comment_prefix))
    |> Enum.flat_map(fn line ->
      line
      |> String.replace_prefix(@comment_prefix, "")
      |> String.split(" ")
      |> Enum.reject(&(&1 == ""))
    end)
  end

  defp existing_urls(_), do: []

  defp update_url_comments_if_needed(extracted_comments, url_host, new_url)
       when is_list(extracted_comments) and extracted_comments != [] do
    max_urls = Config.get(:pot_max_urls_per_entry, @default_max_urls)

    new_url = "#{url_host}#{new_url}"

    other_comments = Enum.reject(extracted_comments, &String.starts_with?(&1, @comment_prefix))
    existing_urls = existing_urls(extracted_comments)

    # Check if new URL is already present
    if length(existing_urls) == max_urls or new_url in existing_urls do
      # URL already exists, no change needed
      {:unchanged, extracted_comments}
    else
      do_update_urls(other_comments, [new_url | existing_urls], max_urls)
    end
  end

  defp update_url_comments_if_needed(_extracted_comments, url_host, new_url) do
    max_urls = Config.get(:pot_max_urls_per_entry, @default_max_urls)

    new_url = "#{url_host}#{new_url}"

    do_update_urls([], [new_url], max_urls)
  end

  defp do_update_urls(other_comments, urls, max_urls) do
    # Add new URL, respecting max limit
    updated_urls =
      urls
      |> Enum.uniq()
      |> Enum.take(max_urls)

    # Create single URL comment line
    url_comment =
      @comment_prefix <> Enum.join(updated_urls, " ")

    # Combine with other comments (URL comment first)
    updated_comments = [url_comment | other_comments]

    {:changed, updated_comments}
  end

  # Debounce writes - only write after X seconds of no activity
  defp schedule_write(pot_file, after_seconds_inactivity \\ @after_seconds_inactivity) do
    case Process.get({:write_timer, pot_file}) do
      nil -> :ok
      timer_ref -> Process.cancel_timer(timer_ref)
    end

    timer_ref = Process.send_after(self(), {:write_file, pot_file}, after_seconds_inactivity)
    Process.put({:write_timer, pot_file}, timer_ref)
  end
end
