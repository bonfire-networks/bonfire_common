defmodule Bonfire.Common.Repo.Preload do
  @moduledoc """
  Helpers for preloading Ecto struct associations
  """

  use Bonfire.Common.E
  import Bonfire.Common.Config, only: [repo: 0]
  # alias Bonfire.Common.Utils
  alias Bonfire.Common.Cache
  alias Bonfire.Common.Enums

  use Bonfire.Common.Repo

  # import Ecto.Query
  import Untangle
  use Arrows

  alias Needle.Pointer
  # alias Needle.Tables
  alias Bonfire.Common.Needles

  # The opts a Pointer follow gets from the caller: who is looking and how to check boundaries. Other preload opts such as `filters_override` (which skips the boundary query) or `force` must not leak into it.
  @follow_opts [:current_user, :current_account, :skip_boundary_check, :verbs]

  @doc """
  Preloads all associations for a given Ecto struct.

  ## Examples

      iex> preload_all(some_struct)
  """
  def preload_all(%{} = structure, opts \\ []) do
    for({key, %Ecto.Association.NotLoaded{}} <- Map.from_struct(structure), do: key)
    |> maybe_preload(structure, ..., opts)
  end

  @doc """
  Preloads mixin associations for a given Ecto struct.

  ## Examples

      iex> preload_mixins(some_struct)
  """
  def preload_mixins(%{} = structure, opts \\ []) do
    maybe_preload(structure, Needles.Tables.schema_mixins_not_loaded(structure), opts)
  end

  # def maybe_preload(obj, :context) do
  # # follow the context Pointer
  #   CommonsPub.Contexts.prepare_context(obj)
  # end

  @doc """
  Conditionally preloads associations based on provided options.

  ## Options

    * `:prune` - when the preload list is a deliberate superset across possible schemas, pass `prune: true` to fit it to the actual schema(s) upfront via reflection (entries that are undefined, or point at a schema whose table is missing, are dropped quietly instead of raising)
    * `:skip_err` - only warn (instead of `err`, which raises in test env) when a batch preload
      raises and gets recovered, or when the upfront walk drops an undefined entry without `prune: true`

  Assocs to a schema whose table is missing (see `Bonfire.Common.Repo.MissingTables`) are always dropped. The preload tree is walked upfront only when `prune: true` is given or some table is missing; otherwise the batch is tried as it is, and recovered if it fails. Without `prune: true`, an undefined entry found by the upfront walk is reported as a bug at the call site. Limitation: found by reflection, so entries that can't be resolved to a schema (queries, functions, through-assocs) are kept.
    * `:follow_pointers` - set false to avoid following pointers
    * `:with_cache` - cache preload results (only with `follow_pointers: false`)

  ## Examples

      iex> maybe_preload(some_struct, [:assoc1, :assoc2])
      %{...}

      iex> maybe_preload({:ok, some_struct}, [:assoc1, :assoc2])
      {:ok, %{...}}
  """
  def maybe_preload(obj, preloads, opts \\ [])

  def maybe_preload({:ok, obj}, preloads, opts),
    do: {:ok, maybe_preload(obj, preloads, opts)}

  def maybe_preload(%{edges: list} = page, preloads, opts) when is_list(list),
    do: Map.put(page, :edges, maybe_preload(list, preloads, opts))

  # deprecate
  def maybe_preload(obj, preloads, false = _follow_pointers?),
    do: maybe_preload(obj, preloads, follow_pointers: false)

  def maybe_preload(obj, preloads, opts)
      when is_struct(obj) or (is_list(obj) and is_list(opts)) do
    if Keyword.get(opts, :follow_pointers, true) do
      debug(
        preloads,
        "maybe_preload #{opts[:label]}: trying to preload (and follow pointers)"
      )

      try_repo_preload(obj, preloads, opts)
      # TODO: use maybe_preload_nested_pointers instead of maybe_preload_pointers ? (but note the difference in key format)
      # |> Needles.Preload.maybe_preload_nested_pointers(preloads, opts)
      |> Needles.Preload.maybe_preload_pointers(preloads, opts)

      # TODO: cache this as well (only if not needing to double check pointer boundaries)
    else
      if Keyword.get(opts, :with_cache, false) do
        debug(
          preloads,
          "maybe_preload #{opts[:label]}: trying to preload using cache (without following pointers)"
        )

        maybe_preload_from_cache(obj, preloads, opts)
      else
        debug(
          preloads,
          "maybe_preload #{opts[:label]}: trying to preload (without using cache or following pointers)"
        )

        try_repo_preload(obj, preloads, opts)
      end
    end
  end

  def maybe_preload(obj, _, opts) do
    debug("#{e(opts, :label, nil)}: can only preload from struct or list of structs")

    obj
  end

  @doc """
  Preloads `preloads` on the object under `key` in a keyword list of options, and puts it back. Options with no struct under `key` (missing, nil, an id) are returned unchanged. Use it to load what the code downstream reads (eg. the current user's settings) once, where the options enter.

  ## Examples

      iex> maybe_preload_in_opts([current_user: user, boundary: "public"], :current_user, :settings)
      [current_user: %{settings: %Settings{}}, boundary: "public"]

      iex> maybe_preload_in_opts([current_user: "01ABC"], :current_user, :settings)
      [current_user: "01ABC"]
  """
  def maybe_preload_in_opts(opts, key, preloads) when is_list(opts) do
    case Keyword.get(opts, key) do
      %{} = obj -> Keyword.put(opts, key, maybe_preload(obj, preloads))
      _ -> opts
    end
  end

  def maybe_preload_in_opts(opts, _key, _preloads), do: opts

  defp maybe_preload_from_cache(obj, preloads, opts) when is_list(obj) do
    Enum.map(obj, &maybe_preload_from_cache(&1, preloads, opts))
  end

  defp maybe_preload_from_cache(%{id: id} = obj, preloads, opts)
       when is_struct(obj) do
    opts
    # FIXME: some opts should also be included in key
    |> Keyword.put_new(:cache_key, "preload:#{id}:#{inspect(preloads)}")
    |> Cache.maybe_apply_cached(&try_repo_preload/3, [obj, preloads, opts], ...)

    # |> debug("preloads from cache")
  end

  defp try_repo_preload(%Ecto.Association.NotLoaded{}, _, _), do: nil
  defp try_repo_preload(%Ecto.Changeset{} = object, _, _), do: object

  # An association field that already holds a plain map (as ValueFlows puts its agent maps in `creator`, or an activity's `subject`) counts as loaded and is left as it is: Ecto's preloader accepts only a struct there and raises on a map. A list holding one is preloaded one object at a time, so each keeps its own map, which costs one preload per object for that rare list instead of one batch.
  defp try_repo_preload(objects, preloads, opts)
       when is_struct(objects) or is_list(objects) do
    case preloads_around_plain_maps(objects, List.wrap(preloads)) do
      :unchanged -> repo_preload(objects, preloads, opts)
      {:skip, kept} -> repo_preload(objects, kept, opts)
      :one_by_one -> Enum.map(objects, &try_repo_preload(&1, preloads, opts))
    end
  end

  defp try_repo_preload(obj, preloads, opts), do: repo_preload(obj, preloads, opts)

  defp preloads_around_plain_maps(%_{} = object, entries) do
    case Enum.reject(entries, &holds_plain_map?(object, &1)) do
      ^entries -> :unchanged
      kept -> {:skip, kept}
    end
  end

  defp preloads_around_plain_maps(objects, entries) when is_list(objects) do
    if Enum.any?(objects, fn object ->
         is_struct(object) and Enum.any?(entries, &holds_plain_map?(object, &1))
       end),
       do: :one_by_one,
       else: :unchanged
  end

  defp preloads_around_plain_maps(_objects, _entries), do: :unchanged

  defp holds_plain_map?(object, {assoc, _nested}) when is_atom(assoc),
    do: holds_plain_map?(object, assoc)

  defp holds_plain_map?(object, assoc) when is_atom(assoc) do
    case Map.get(object, assoc) do
      %_{} -> false
      %{} -> true
      _ -> false
    end
  end

  defp holds_plain_map?(_object, _entry), do: false

  defp repo_preload(objects, preloads, opts)
       when is_struct(objects) or is_list(objects) do
    debug(
      # preloads,
      "maybe_preload: trying Ecto.Repo.preload"
    )

    # `prune: true` — for call sites whose preload list is a deliberate superset across possible
    # schemas: fit it to the actual schema(s) upfront via reflection, so nothing raises. On a
    # heterogeneous list this must split per schema FIRST (each subset pruned to its own schema's
    # assocs) — pruning the mixed list to the intersection could silently drop everything, and
    # batch-preloading it would raise anyway (Ecto requires a homogeneous list).
    heterogeneous? = heterogeneous?(objects)
    prune? = opts[:prune]
    missing = Bonfire.Common.Repo.MissingTables.missing_schemas()
    check = preload_check(missing, if(!prune?, do: opts))

    # the tree is walked upfront only when it is walked anyway: with `prune: true` (per schema, below) or when some schema is missing its table
    preloads =
      if prune?,
        do: preloads,
        else: without_missing_table_schemas(objects, preloads, missing, check)

    # explicit `try` (not a function-level rescue) so the bindings above stay visible in `rescue`
    try do
      if prune?,
        do: preload_pruned(objects, List.wrap(preloads), opts, check),
        else: repo().preload(objects, preloads, opts)
    rescue
      e in ArgumentError ->
        # A single invalid (sub-)assoc makes the whole batch `Repo.preload` raise, and a
        # heterogeneous list makes it raise outright (Ecto requires a homogeneous list). Recover by
        # preloading the valid subset (split per schema when heterogeneous) instead of dropping
        # everything. A mixed-struct list is legitimate in Bonfire (pointers!), so it only warns;
        # an invalid-assoc list is a bug at its source, so `err` raises in test env to get it fixed
        # there — pass `skip_err: true` to only warn (used by the recovery tests).
        msg =
          "batch preload raised; recovering by preloading only the valid entries: #{inspect(preloads)}"

        cond do
          opts[:skip_err] ->
            warn(e.message, msg)

          heterogeneous? ->
            err(
              e.message,
              msg <>
                " (heterogeneous list: can batch per schema but fix the call site or pass `prune: true` to filter the list to the actual schema(s))"
            )

          true ->
            err(
              e.message,
              msg <>
                " (can skip invalid entries but fix the call site or pass `prune: true` to automatically group and filter the list to the actual schema(s))"
            )
        end

        recover_preload(objects, preloads, heterogeneous?, opts)
    catch
      :exit, e ->
        err(e, "skipped with exit: #{inspect(preloads)}")
        objects

      e ->
        err(e, "skipped with catch: #{inspect(preloads)}")
        objects
    end
  end

  defp repo_preload(obj, preloads, _) do
    err(preloads, "unsupported preloads, return original object(s)")
    obj
  end

  # Recovery path (only after a batch preload raised): a heterogeneous list can't be batch-preloaded
  # at all (Ecto requires a homogeneous list), so split it per schema, recover each subset, and
  # reassemble in the original order; a homogeneous batch goes straight to the prune-and-retry path.
  defp recover_preload(objects, preloads, true = _heterogeneous?, opts) do
    Enums.map_grouped(objects, &object_schema/1, &recover_preload_batch(&1, preloads, opts))
  end

  defp recover_preload(objects, preloads, _not_heterogeneous?, opts),
    do: recover_preload_batch(objects, preloads, opts)

  # Prune the invalid (sub-)entries via schema REFLECTION (`__schema__(:association, name)` — no
  # queries), then run ONE `Repo.preload` with the valid subset, so one bad assoc doesn't drop the
  # rest and nothing is loaded twice.
  defp recover_preload_batch(objects, preloads, opts) do
    case prune_preloads(object_schemas(objects), List.wrap(preloads)) do
      [] ->
        objects

      pruned ->
        try do
          repo().preload(objects, pruned, opts)
        rescue
          _ -> objects
        end
    end
  end

  # Drops the entries (top-level and nested) whose assoc points at a schema `Bonfire.Common.Repo.MissingTables` found without its table, since preloading them would fail the whole call. Reads the missing set once; when it is empty (a healthy instance) the preloads are returned as they are. Limitation: found by reflection, so an entry that can't be resolved to a schema (queries, functions, through-assocs) is kept.
  defp without_missing_table_schemas(_objects, preloads, [] = _missing, _check), do: preloads

  defp without_missing_table_schemas(objects, preloads, _missing, check) do
    case objects |> object_schemas() |> Enum.reject(&is_nil/1) do
      [] -> preloads
      schemas -> do_prune_preloads(schemas, List.wrap(preloads), nil, check)
    end
  end

  # The check that decides whether an entry stays in the walk: the assoc is defined on every schema, and its related schema is not missing its table. An undefined assoc dropped when `opts` are given (a walk without `prune: true`) is a bug at the call site, so it goes to `err` (raises in test env), or `warn` with `skip_err: true`; with no `opts` it is dropped quietly.
  defp preload_check(missing, opts) do
    fn schemas, assoc ->
      cond do
        not known_assoc?(schemas, assoc) ->
          if opts do
            msg =
              "maybe_preload: dropping #{inspect(assoc)}, not an association of #{inspect(schemas)} (fix the call site or pass `prune: true`)"

            if opts[:skip_err], do: warn(assoc, msg), else: err(assoc, msg)
          end

          false

        missing == [] ->
          true

        true ->
          not Enum.any?(related_schemas(schemas, assoc), &(&1 in missing))
      end
    end
  end

  defp object_schema(%schema{}), do: schema
  defp object_schema(_), do: nil

  defp object_schemas(objects) do
    objects
    |> List.wrap()
    |> Enum.map(&object_schema/1)
    |> Enum.uniq()
  end

  # More than one distinct struct type in the list (nil entries aside) — `Repo.preload` refuses these
  defp heterogeneous?(objects) when is_list(objects) do
    objects |> object_schemas() |> Enum.reject(&is_nil/1) |> length() > 1
  end

  defp heterogeneous?(_), do: false

  # A pointer association may already contain its resolved concrete struct (for example an Activity.object containing a User). Group by that loaded shape before pruning so each batch keeps the nested preloads valid for its concrete schema instead of reflecting only on Pointer.
  defp preload_pruned([], _preloads, _opts, _check), do: []

  defp preload_pruned(objects, preloads, opts, check) when is_list(objects) do
    Enums.map_grouped(
      objects,
      &preload_shape(&1, preloads),
      &preload_pruned_batch(&1, preloads, opts, check)
    )
  end

  defp preload_pruned(object, preloads, opts, check),
    do: List.first(preload_pruned_batch([object], preloads, opts, check))

  defp preload_pruned_batch([%_{} = example | _] = objects, preloads, opts, check) do
    case prune_preloads_for_object(example, preloads, check) do
      [] -> objects
      pruned -> repo().preload(objects, pruned, opts)
    end
  end

  defp preload_pruned_batch(objects, _preloads, _opts, _check), do: objects

  defp preload_shape(%schema{} = object, entries) do
    {preload_shape_schema(object, schema),
     Enum.map(entries, fn
       {assoc, nested} when is_atom(assoc) and (is_list(nested) or is_atom(nested)) ->
         {assoc, nested_preload_shape(Map.get(object, assoc), List.wrap(nested))}

       entry ->
         entry
     end)}
  end

  defp preload_shape(object, _entries), do: object_schema(object)

  defp preload_shape_schema(%Needle.Pointer{} = pointer, _schema),
    do: {Needle.Pointer, concrete_pointer_schema(pointer)}

  defp preload_shape_schema(_object, schema), do: schema

  defp nested_preload_shape(%Ecto.Association.NotLoaded{}, _entries), do: :not_loaded
  defp nested_preload_shape(%_{} = object, entries), do: preload_shape(object, entries)

  defp nested_preload_shape(objects, entries) when is_list(objects) do
    objects
    |> Enum.map(&preload_shape(&1, entries))
    |> Enum.uniq()
  end

  defp nested_preload_shape(_object, _entries), do: nil

  # Keeps the entries whose assoc every schema in the (possibly heterogeneous) list defines,
  # recursing into nested preloads via each assoc's related schema.
  defp prune_preloads(schemas, entries) do
    do_prune_preloads(schemas, entries, nil, preload_check([], nil))
  end

  defp prune_preloads_for_object(%schema{} = object, entries, check) do
    do_prune_preloads([schema], entries, object, check)
  end

  # The one walk over a preload tree: `check.(schemas, assoc)` says whether an entry stays.
  defp do_prune_preloads(schemas, entries, object, check) do
    Enum.flat_map(entries, fn
      assoc when is_atom(assoc) ->
        if check.(schemas, assoc), do: [assoc], else: []

      {assoc, nested} when is_atom(assoc) and (is_list(nested) or is_atom(nested)) ->
        if check.(schemas, assoc) do
          loaded_related = loaded_assoc_objects(object, assoc)

          related =
            case loaded_assoc_schemas(loaded_related) do
              [] -> related_schemas(schemas, assoc)
              concrete_schemas -> concrete_schemas
            end

          case related do
            [] ->
              # can't resolve the nested schema (e.g. a through-assoc): keep the entry as-is; if its
              # nested part is what's invalid, the outer rescue returns the objects unchanged
              [{assoc, nested}]

            _ ->
              case do_prune_preloads(
                     related,
                     List.wrap(nested),
                     List.first(loaded_related),
                     check
                   ) do
                [] -> [assoc]
                valid_nested -> [{assoc, valid_nested}]
              end
          end
        else
          []
        end

      other ->
        # entries we can't reflect on (queries, functions): keep them; the outer rescue copes
        [other]
    end)
  end

  defp known_assoc?(schemas, assoc) do
    schemas != [] and
      Enum.all?(schemas, fn schema ->
        is_atom(schema) and not is_nil(schema) and function_exported?(schema, :__schema__, 2) and
          not is_nil(schema.__schema__(:association, assoc))
      end)
  end

  # The related schema(s) an assoc points at, via the existing reflection helper (which returns
  # nil/false for shapes with no queryable, e.g. through-assocs).
  defp related_schemas(schemas, assoc) do
    schemas
    |> Enum.map(&Needles.Tables.maybe_assoc_module(assoc, &1))
    |> Enum.filter(&(is_atom(&1) and not is_nil(&1) and &1 != false))
    |> Enum.uniq()
  end

  @doc """
  Conditionally preloads associations for nested schemas.

  ## Examples

      iex> maybe_preloads_per_nested_schema(objects, path, preloads)
      [%{...}, %{...}]
  """
  def maybe_preloads_per_nested_schema(objects, path, preloads, opts \\ [])

  def maybe_preloads_per_nested_schema(object, _, [], _opts), do: object

  def maybe_preloads_per_nested_schema(objects, path, preloads, opts)
      when is_list(path) and is_list(preloads) do
    preloads
    |> debug("iterate list of preloads")
    |> Enum.reduce(
      objects,
      &maybe_preloads_per_nested_schema(&2, path, &1, opts)
    )
  end

  def maybe_preloads_per_nested_schema(objects, path, schema_and_or_preloads, opts)
      when is_list(path) and is_list(objects) do
    debug(
      path,
      "trying #{inspect(schema_and_or_preloads)} in path"
    )

    # Group objects by how much of the path they have
    grouped_objects = group_objects_by_path_depth(objects, path)

    # Process each group with a single preload operation per group
    processed_objects =
      Enum.flat_map(grouped_objects, fn {path_depth, group_objects} ->
        if path_depth == 0 do
          # No path available, return as-is
          group_objects
        else
          partial_path = Enum.take(path, path_depth)

          # FIXME: this is causing n+1 queries for bonfire_data_social_apactivity
          with {_old, loaded} <-
                 get_and_update_in(
                   group_objects,
                   [Access.all()] ++ Enum.map(partial_path, &Access.key(&1, %{})),
                   &{&1, maybe_preloads_per_schema(&1, schema_and_or_preloads, opts)}
                 ) do
            loaded
          end
        end
      end)
      |> Map.new(fn obj -> {Map.get(obj, :id), obj} end)

    # Reconstruct original order and include any objects that were not processed 
    Enum.map(objects, fn obj ->
      case Map.get(obj, :id) do
        nil -> obj
        id -> Map.get(processed_objects, id) || obj
      end
    end)
  end

  def maybe_preloads_per_nested_schema(%{edges: edges} = page, path, schema_and_or_preloads, opts) do
    %{
      page
      | edges:
          edges
          |> maybe_preloads_per_nested_schema(path, schema_and_or_preloads, opts)
    }
  end

  def maybe_preloads_per_nested_schema(%{} = object, path, schema_and_or_preloads, opts)
      when is_list(path) do
    path_depth = calculate_path_depth(object, path)

    if path_depth == 0 do
      object
    else
      partial_path = Enum.take(path, path_depth)

      with {_old, loaded} <-
             get_and_update_in(
               object,
               Enum.map(partial_path, &Access.key(&1, %{})),
               &{&1, maybe_preloads_per_schema(&1, schema_and_or_preloads, opts)}
             ) do
        loaded
      end
    end
  end

  def maybe_preloads_per_nested_schema(object, _, _, _opts), do: object

  defp loaded_assoc_objects(%{} = object, assoc) do
    case Map.get(object, assoc) do
      %Ecto.Association.NotLoaded{} -> []
      %_{} = loaded -> [loaded]
      loaded when is_list(loaded) -> Enum.filter(loaded, &is_struct(&1))
      _ -> []
    end
  end

  defp loaded_assoc_objects(_object, _assoc), do: []

  defp loaded_assoc_schemas(objects) do
    objects
    |> Enum.map(fn
      %Needle.Pointer{} = pointer -> concrete_pointer_schema(pointer)
      object -> object_schema(object)
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  defp concrete_pointer_schema(pointer) do
    Bonfire.Common.Types.object_type_schema(pointer) || Needle.Pointer
  end

  # Group objects by how much of the path they have
  defp group_objects_by_path_depth(objects, path) do
    objects
    |> Enum.group_by(&calculate_path_depth(&1, path))
    |> Enum.sort_by(fn {depth, _} -> -depth end)

    # |> debug()
  end

  # Calculate how deep into the path an object can go
  defp calculate_path_depth(object, path) do
    path
    |> Enum.with_index()
    |> Enum.reduce_while(0, fn {_key, index}, acc ->
      partial_path = Enum.take(path, index + 1)

      case get_in(object, partial_path) do
        nil -> {:halt, acc}
        %Ecto.Association.NotLoaded{} -> {:halt, acc}
        _ -> {:cont, index + 1}
      end
    end)

    # |> debug()
  end

  @doc """
  Conditionally preloads associations for a schema.

  ## Examples

      iex> maybe_preloads_per_schema(some_struct, {Schema, [:assoc1, :assoc2]})

      iex> maybe_preloads_per_schema(pointer_struct, {PointerSchema, [:assoc1, :assoc2]})
  """
  def maybe_preloads_per_schema(object, schema_and_or_preloads, opts \\ [])

  def maybe_preloads_per_schema(
        %Pointer{} = object,
        {preload_schema, preloads},
        opts
      ) do
    # compared against a schema, so ask for one: without `only_schemas` a group's pointer answers `:group`, which never equals `Bonfire.Classify.Category`
    object_schema = Bonfire.Common.Types.object_type_schema(object)

    if object_schema == preload_schema do
      debug(preload_schema, "resolving Pointer before applying preloads")

      object
      |> Needles.follow!(Keyword.take(opts, @follow_opts))
      |> debug("followed")
      |> try_repo_preload(preloads, opts)
      |> debug("preloads done")

      # TODO: make one preload per type to avoid n+1
    else
      debug(
        {object_schema, object.table_id, object.id},
        "pointer is not a #{inspect(preload_schema)}, so not following it"
      )

      object
    end
  end

  def maybe_preloads_per_schema(
        %{__struct__: object_schema} = object,
        {preload_schema, preloads},
        opts
      )
      when object_schema == preload_schema do
    debug("preloading schema: #{inspect(preload_schema)}")

    try_repo_preload(object, preloads, opts)

    # TODO: make one preload per type to avoid n+1
  end

  def maybe_preloads_per_schema(object, schema_preloads, opts)
      when is_list(schema_preloads) do
    debug("iterate list of preloads")

    Enum.reduce(
      schema_preloads,
      object,
      &maybe_preloads_per_schema(&2, &1, opts)
    )
  end

  def maybe_preloads_per_schema(
        %Pointer{} = object,
        preload_schema,
        opts
      )
      when is_atom(preload_schema) do
    object_schema = Bonfire.Common.Types.object_type_schema(object)

    if object_schema == preload_schema do
      if Needle.is_needle?(object_schema, [:virtual]) do
        debug("no need to follow virtuals")

        object
      else
        object
        |> Needles.follow!(Keyword.take(opts, @follow_opts))
        |> debug("followed")
      end
    else
      object
    end
  end

  def maybe_preloads_per_schema(object, other, _opts) do
    debug(other, "skip")
    object
  end

  @doc """
  Follows any unresolved `%Needle.Pointer{}` values found at `path` within `objects`,
  skipping those whose schema role is `:virtual` or `:mixin` (which don't need a DB query).
  Also applies any explicit `preload_nested` schema/preload pairs (e.g. `{Schema, assocs}` tuples).
  Both are merged into one `maybe_preloads_per_nested_schema/4` call.
  """
  def maybe_follow_pointer_schemas(objects, path, preload_nested \\ [], opts \\ [])

  def maybe_follow_pointer_schemas(%{edges: edges} = page, path, preload_nested, opts) do
    %{page | edges: maybe_follow_pointer_schemas(edges, path, preload_nested, opts)}
  end

  def maybe_follow_pointer_schemas(objects, path, preload_nested, opts) when is_list(objects) do
    schemas = detect_pointer_schemas(objects, path, preload_nested)
    maybe_preloads_per_nested_schema(objects, path, preload_nested ++ schemas, opts)
  end

  def maybe_follow_pointer_schemas(object, path, preload_nested, opts) do
    schemas = detect_pointer_schemas([object], path, preload_nested)
    maybe_preloads_per_nested_schema(object, path, preload_nested ++ schemas, opts)
  end

  defp detect_pointer_schemas(objects, path, preload_nested) do
    already_covered =
      MapSet.new(preload_nested, fn
        {schema, _assocs} -> schema
        schema -> schema
      end)
      |> debug("already covered schemas in detect_pointer_schemas")

    objects
    |> Enum.flat_map(fn obj ->
      # `ed/3`, not `get_in`: an association part-way down that isn't loaded has nothing to follow, where `get_in` raises
      case ed(obj, path, nil) do
        %Pointer{table_id: table_id} ->
          case Needle.Tables.schema(table_id) do
            {:ok, schema} ->
              if MapSet.member?(already_covered, schema) or
                   Needle.Util.role(schema) in [:virtual, :mixin],
                 do: [],
                 else: [schema]

            _ ->
              []
          end

        _ ->
          []
      end
    end)
    |> Enum.uniq()
    |> debug("dynamic pointer schemas to follow")
  end
end
