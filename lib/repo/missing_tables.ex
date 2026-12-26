defmodule Bonfire.Common.Repo.MissingTables do
  @moduledoc """
  Finds the schemas whose table is missing from the database, for example because the migrations of an extension failed at boot (boot logs a failed migration and carries on).
  """
  import Untangle

  alias Bonfire.Common.Config
  require Bonfire.Common.Config
  alias Bonfire.Common.ContextModule
  alias Bonfire.Common.QueryModule

  @key {__MODULE__, :missing}

  @doc """
  Returns the schemas, out of the given ones (by default every schema `Bonfire.Common.SchemaModule.modules_all/0` knows about), whose table does not exist in the database.

  Runs one query for all the tables, using `to_regclass` on each schema's source.

  Limitations: only tables are checked, not columns, so a missing column still fails its queries. Schemas with no table of their own (embedded or virtual ones) are ignored. If the query itself fails (eg. no database connection), an error is logged and no schema is reported as missing.
  """
  @spec missing([module()]) :: [module()]
  def missing(schemas \\ Bonfire.Common.SchemaModule.modules_all()) do
    by_table =
      schemas
      |> Enum.uniq()
      |> Enum.flat_map(fn schema ->
        case qualified_table(schema) do
          nil -> []
          table -> [{table, schema}]
        end
      end)

    case by_table do
      [] ->
        []

      _ ->
        tables = Enum.map(by_table, &elem(&1, 0))

        case Config.repo().query(
               "SELECT t FROM unnest($1::text[]) AS t WHERE to_regclass(t) IS NULL",
               [tables]
             ) do
          {:ok, %{rows: rows}} ->
            absent = MapSet.new(rows, &List.first/1)

            for {table, schema} <- by_table, MapSet.member?(absent, table), do: schema

          other ->
            error(other, "could not check which tables are missing")
            []
        end
    end
  end

  @doc """
  Returns the given schemas plus the context and query modules linked to them, in both directions: the ones a schema names with `context_module/0` and `query_module/0`, and the ones that name the schema with `schema_module/0`.

  Pure: nothing is disabled. Limitations: only modules that declare the `ContextModule`, `QueryModule` or `SchemaModule` behaviours are linked, so a module that reaches a schema in any other way (an alias, a join in a query of another module) is not returned and needs its own `Bonfire.Common.Extend.module_enabled?/2` check.
  """
  @spec modules_to_disable([module()]) :: [module()]
  def modules_to_disable(schemas) do
    schemas = Enum.filter(schemas, &(is_atom(&1) and not is_nil(&1)))

    named_by_schema =
      for schema <- schemas,
          callback <- [:context_module, :query_module],
          module <- declared(schema, callback),
          do: module

    naming_schema =
      for module <- ContextModule.modules() ++ QueryModule.modules(),
          Enum.any?(declared(module, :schema_module), &(&1 in schemas)),
          do: module

    Enum.uniq(schemas ++ named_by_schema ++ naming_schema)
  end

  @doc """
  Disables, for this run of the instance, every schema (default: all the known ones) whose table is missing, with the modules `modules_to_disable/1` finds for it.

  A module is disabled by putting `:disabled` as its `:modularity` in `Bonfire.Common.Config`, which `Bonfire.Common.Extend.module_enabled?/2` reads. This is never saved to Settings, so once the table exists a restart enables the module again. Every missing schema is disabled and recorded first, then all of them are reported together, in one message naming each missing table and the modules disabled for it. The report uses Untangle's `err` (an error log in prod, a visible warning in dev, and a raise in test env, so a table missing from the test database fails the run). Pass `skip_err: true` to only warn, for a test that leaves a table missing on purpose. Because the disabling and recording come first, a raise from `err` leaves them in place. The missing schemas are recorded for `missing_schemas/0`.

  Schemas whose module or extension is already disabled by config (`Bonfire.Common.Extend.module_enabled?/2` is false) are not checked, not recorded and not reported: they are off on purpose. Schemas listed in `config :bonfire_common, Bonfire.Common.Repo.MissingTables, expected_missing: [...]` are still disabled and recorded when their table is missing, but are reported with `info` instead (even without `skip_err`), for a schema that stays enabled where its table exists.

  An extension that is of no use without some schema names it in `config :bonfire_common, Bonfire.Common.Repo.MissingTables, required_schemas: [my_extension: [MyExtension.Schema]]`. When that schema's table is missing, the whole extension is disabled too, so its pages, components and filters that only check their own module or the extension are off as well.

  Limitations: a process that has already looked up a disabled module keeps its cached answer; direct calls that do not check `module_enabled?/2` still run; a module disabled here stays disabled until restart, even if the table is created meanwhile; and `expected_missing` has no effect on schemas that are not missing.
  """
  @spec run([module()], keyword()) :: :ok
  def run(schemas \\ Bonfire.Common.SchemaModule.modules_all(), opts \\ []) do
    schemas |> missing_if_enabled() |> disable_missing(opts)
  end

  defp missing_if_enabled(schemas) do
    schemas |> Enum.filter(&Bonfire.Common.Extend.module_enabled?/1) |> missing()
  end

  defp disable_missing([], _opts), do: :ok

  defp disable_missing(missing, opts) do
    disabled =
      for schema <- missing do
        # an extension is disabled the same way as a module, by its `:modularity`
        modules = modules_to_disable([schema]) ++ extensions_requiring(schema)

        Enum.each(modules, fn module ->
          Config.put([module, :modularity], :disabled)
          # the check for modules disabled by config cached its answer in this process
          Bonfire.Common.Extend.clear_modularity_cache(module)
        end)

        {schema, modules}
      end

    record_missing(missing)

    expected = List.wrap(Config.get([__MODULE__, :expected_missing], []))

    {expected_missing, unexpected_missing} =
      Enum.split_with(disabled, fn {schema, _modules} -> schema in expected end)

    report(expected_missing, :info)

    report(unexpected_missing, if(opts[:skip_err], do: :warn, else: :err))
  end

  # the extensions that declare they can't work without the schema
  defp extensions_requiring(schema) do
    for {extension, schemas} <- Config.get([__MODULE__, :required_schemas], []),
        schema in List.wrap(schemas),
        do: extension
  end

  defp report([], _level), do: :ok

  defp report(disabled, level) do
    table_names = Enum.map(disabled, fn {schema, _modules} -> schema.__schema__(:source) end)

    msg =
      Enum.map_join(disabled, "; ", fn {schema, modules} ->
        "The table #{schema.__schema__(:source)} is missing in the database, so #{Enum.map_join(modules, ", ", &inspect/1)} #{if match?([_], modules), do: "is", else: "are"} disabled (schema #{inspect(schema)})"
      end)

    case level do
      :info -> info(table_names, msg)
      :warn -> warn(table_names, msg)
      :err -> err(table_names, msg)
    end

    :ok
  end

  @doc """
  Supervision tree entry that runs `run/0` to completion when it starts, then ignores itself (so no process stays). Because a supervisor starts its children in order, placing it right after the migrator means the check sees the migrated database, and finishes before the children after it start.

  Limitations: only a failure of the check's own query is logged, with boot carrying on and nothing disabled; a missing table is reported with `err` as in `run/2`, so it raises in test env and is not swallowed here. With automatic migrations turned off, it checks whatever state the database is in at that point.
  """
  def child_spec(_opts),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [[]]}, restart: :temporary}

  @doc false
  def start_link(_opts) do
    missing =
      try do
        Bonfire.Common.SchemaModule.modules_all() |> missing_if_enabled()
      rescue
        e ->
          error(e, "could not check for missing tables")
          []
      end

    disable_missing(missing, [])

    :ignore
  end

  @doc """
  The schemas whose table was found missing by `run/1` (empty if none, or if it has not run).

  Read by `Bonfire.Common.Repo.Preload` to skip assocs to those schemas.
  """
  @spec missing_schemas() :: [module()]
  def missing_schemas(), do: :persistent_term.get(@key, [])

  @doc """
  Records which schemas are missing their table, for `missing_schemas/0`. `run/1` calls this; pass `[]` to clear it.

  Limitation: it only records, it does not disable anything (use `run/1` for that).
  """
  @spec record_missing([module()]) :: :ok
  def record_missing(schemas) when is_list(schemas) do
    if schemas == [] do
      # erasing a persistent term triggers a global garbage collection, and there is nothing to erase when none was recorded
      if :persistent_term.get(@key, nil), do: :persistent_term.erase(@key)
    else
      :persistent_term.put(@key, schemas)
    end

    :ok
  end

  defp declared(module, fun) do
    if Code.ensure_loaded?(module) and function_exported?(module, fun, 0) do
      module |> apply(fun, []) |> List.wrap() |> Enum.filter(&(is_atom(&1) and not is_nil(&1)))
    else
      []
    end
  end

  defp qualified_table(schema) when is_atom(schema) and not is_nil(schema) do
    if Code.ensure_loaded?(schema) and function_exported?(schema, :__schema__, 1) do
      case schema.__schema__(:source) do
        source when is_binary(source) ->
          case schema.__schema__(:prefix) do
            nil -> quote_ident(source)
            prefix -> quote_ident(prefix) <> "." <> quote_ident(source)
          end

        _ ->
          nil
      end
    end
  end

  defp qualified_table(_), do: nil

  defp quote_ident(name), do: ~s("#{String.replace(name, "\"", "\"\"")}")
end
