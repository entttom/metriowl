defmodule MetriOwl.Settings.TenantExport do
  @moduledoc """
  Logical export and import of one tenant schema (replaces the SQLite file copies of the Node.js version).

  ## Payload (`metriowl-tenant-backup-v1`, JSON lines, UTF-8)

    1. header: `{"format", "tenantId", "createdAt", "encryptionKeyFingerprint", "migrations": [versions],
       "tables": {"<table>": <row count>}}`
    2. per table: `{"table": "<name>", "columns": [{"name", "type"}]}` followed by one JSON array per row
       (values in column order).

  Value encoding follows the Postgres column type: timestamps/dates as ISO 8601, `numeric` as string, `bytea` as
  base64, `uuid` as text; everything else is plain JSON. The payload is encrypted with
  `MetriOwl.Settings.BackupFormat` (`MOBK1`). The master key is never part of a tenant backup, only its fingerprint
  (`sha256(hex master key)`), so a restore on a server with a different key is refused.

  All tables of the tenant schema are exported via Ecto (schemaless queries with `prefix:`), except
  `schema_migrations`, which `MetriOwl.Tenancy.create_schema!/1` recreates.
  """

  import Ecto.Query
  alias MetriOwl.{Crypto, Repo, Tenancy, UserError}
  alias MetriOwl.Settings.BackupFormat

  @payload_format "metriowl-tenant-backup-v1"
  @skip_tables ["schema_migrations"]

  def payload_format, do: @payload_format

  # ------------------------------------------------------------------------------------------------- export

  @doc "Exports the tenant schema as payload lines (binary). Returns `{:ok, payload, table_counts}`."
  def export(tenant_id) do
    prefix = Tenancy.prefix(tenant_id)
    ensure_atoms_loaded()

    snapshot(fn ->
      {chunks, counts} = dump(prefix, tables(prefix))

      header =
        Jason.encode!(%{
          format: @payload_format,
          tenantId: tenant_id,
          createdAt: DateTime.utc_now() |> DateTime.to_iso8601(),
          encryptionKeyFingerprint: Crypto.key_fingerprint(),
          migrations: migrations(prefix),
          tables: counts
        })

      payload = IO.iodata_to_binary([header, ?\n | chunks])

      if byte_size(payload) > BackupFormat.max_bytes(),
        do: {:error, too_large(byte_size(payload))},
        else: {:ok, payload, counts}
    end)
  end

  @doc "Table blocks (header line + row lines) of `tables` in `prefix`. Returns `{iodata, counts}`."
  def dump(prefix, tables) do
    ensure_atoms_loaded()

    Enum.map_reduce(tables, %{}, fn table, counts ->
      columns = columns(prefix, table)
      rows = read_rows(prefix, table, columns)
      header = Jason.encode!(%{table: table, columns: Enum.map(columns, fn {n, t} -> %{name: n, type: t} end)})
      lines = Enum.map(rows, fn row -> [Jason.encode!(encode_row(row, columns)), ?\n] end)
      {[header, ?\n | lines], Map.put(counts, table, length(rows))}
    end)
  end

  @doc "Exports and encrypts (`MOBK1`). Returns `{:ok, bundle}` or `{:error, %UserError{}}`."
  def encrypted_bundle(tenant_id, passphrase, opts \\ []) do
    with {:ok, payload, _counts} <- export(tenant_id) do
      case BackupFormat.seal("MOBK1", payload, passphrase, opts) do
        {:ok, bundle} -> {:ok, bundle}
        {:error, :too_large} -> {:error, too_large(byte_size(payload))}
      end
    end
  end

  @doc "User error for a backup above the restore limit (same wording as the Node.js version)."
  def too_large(bytes) do
    mb = fn value -> div(value + 1024 * 1024 - 1, 1024 * 1024) end
    limit = mb.(BackupFormat.max_bytes())

    UserError.new(
      "Backup abgebrochen: Die Tenant-Datenbank ist zu groß (#{mb.(bytes)} MB Backup-Inhalt, Restore-Grenze #{limit} MB). Ein solches Backup ließe sich nicht wiederherstellen.",
      "Backup aborted: the tenant database is too large (#{mb.(bytes)} MB backup payload, restore limit #{limit} MB). Such a backup could not be restored."
    )
  end

  # ------------------------------------------------------------------------------------------------- parse

  @doc """
  Decrypts and parses a bundle. Returns `{:ok, %{header: map, tables: [%{table, columns, rows}]}}` or
  `{:error, %UserError{}}`.
  """
  def open_bundle(bundle, passphrase) do
    case BackupFormat.open("MOBK1", bundle, passphrase) do
      {:ok, payload} -> parse(payload)
      {:error, reason} -> {:error, BackupFormat.error_text(reason)}
    end
  end

  @doc "Parses payload lines."
  def parse(payload) when is_binary(payload) do
    [first | rest] = String.split(payload, "\n", trim: true)

    with {:ok, %{"format" => @payload_format, "tenantId" => tenant_id} = header} <- Jason.decode(first),
         true <- is_binary(tenant_id) and Regex.match?(~r/^[a-f0-9-]{16,64}$/i, tenant_id),
         {:ok, tables} <- parse_tables(rest) do
      {:ok, %{header: header, tables: tables}}
    else
      _ -> {:error, BackupFormat.error_text(:invalid_payload)}
    end
  rescue
    _ -> {:error, BackupFormat.error_text(:invalid_payload)}
  end

  @doc false
  def parse_tables(lines) do
    lines
    |> Enum.reduce_while({:ok, []}, fn line, {:ok, acc} ->
      case {Jason.decode(line), acc} do
        {{:ok, %{"table" => table, "columns" => columns}}, acc} when is_binary(table) and is_list(columns) ->
          cols = Enum.map(columns, fn %{"name" => n, "type" => t} -> {n, t} end)
          {:cont, {:ok, [%{table: table, columns: cols, rows: []} | acc]}}

        {{:ok, row}, [current | acc]} when is_list(row) ->
          {:cont, {:ok, [%{current | rows: [row | current.rows]} | acc]}}

        _ ->
          {:halt, :error}
      end
    end)
    |> case do
      {:ok, tables} -> {:ok, tables |> Enum.map(&%{&1 | rows: Enum.reverse(&1.rows)}) |> Enum.reverse()}
      :error -> :error
    end
  end

  # ------------------------------------------------------------------------------------------------- import

  @doc """
  Inserts the parsed tables into the schema of `target_tenant_id`. Options: `replace: true` deletes the existing
  rows of every table first (all in the caller's transaction). Returns `{:ok, counts}` or `{:error, %UserError{}}`.
  """
  def import_tables(target_tenant_id, tables, opts \\ []),
    do: import_into(Tenancy.prefix(target_tenant_id), tables, opts)

  @doc """
  `import_tables/3` for any schema `prefix`. `only: [table]` restricts the target tables (e.g. the control tables
  of `public` for the server recovery restore); a backup table outside that list is a schema mismatch.
  """
  def import_into(prefix, tables, opts \\ []) do
    ensure_atoms_loaded()

    names =
      case opts[:only] do
        nil -> tables(prefix)
        only -> Enum.filter(tables(prefix), &(&1 in only))
      end

    target_columns = Map.new(names, fn table -> {table, columns(prefix, table)} end)
    {order, self_refs} = dependency_order(prefix, Map.keys(target_columns))
    tables = upgrade_legacy(tables, target_columns)

    with :ok <- check_tables(tables, target_columns) do
      if Keyword.get(opts, :replace, false) do
        for table <- Enum.reverse(order), do: Repo.delete_all(from(t in table), prefix: prefix)
      end

      by_name = Map.new(tables, &{&1.table, &1})

      counts =
        for table <- order, Map.has_key?(by_name, table), into: %{} do
          data = Map.fetch!(by_name, table)
          rows = data |> decode_rows(Map.fetch!(target_columns, table)) |> order_rows(table, self_refs[table])
          insert_rows(prefix, table, rows)
          {table, length(rows)}
        end

      {:ok, counts}
    end
  end

  @doc "Row counts of every table of a tenant schema."
  def row_counts(tenant_id) do
    prefix = Tenancy.prefix(tenant_id)

    Map.new(tables(prefix), fn table ->
      {table, Repo.one(from(t in table, select: count()), prefix: prefix)}
    end)
  end

  # ------------------------------------------------------------------------------------------------- old backups

  @legacy_app_columns ["github_repo", "github_token_encrypted"]
  @repo_pattern ~r/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/

  # Backups from before change `add-multiple-github-repos` keep the GitHub repository and its token on the app row
  # (`apps.github_repo`, `apps.github_token_encrypted`, removed by a later migration). Such a backup still restores:
  # the two columns are taken out of `apps` and, when the backup has no `app_repositories` table yet, each valid
  # repository becomes the app's default entry there, like the data step of the migration `AppRepositories`.
  defp upgrade_legacy(tables, target_columns) do
    apps_target = target_columns |> Map.get("apps", []) |> Enum.map(&elem(&1, 0))

    case Enum.find(tables, &(&1.table == "apps")) do
      %{columns: columns} = apps ->
        legacy = Enum.filter(@legacy_app_columns, &(&1 in Enum.map(columns, fn {n, _} -> n end)))

        if legacy == [] or Enum.any?(legacy, &(&1 in apps_target)) do
          tables
        else
          upgrade_apps(tables, apps, Map.has_key?(target_columns, "app_repositories"))
        end

      nil ->
        tables
    end
  end

  defp upgrade_apps(tables, %{columns: columns, rows: rows} = apps, repositories_table?) do
    names = Enum.map(columns, &elem(&1, 0))
    keep = Enum.map(names, &(&1 not in @legacy_app_columns))
    index = fn name -> Enum.find_index(names, &(&1 == name)) end
    value = fn row, name -> if i = index.(name), do: Enum.at(row, i) end

    stripped = %{
      apps
      | columns: Enum.zip(columns, keep) |> Enum.filter(&elem(&1, 1)) |> Enum.map(&elem(&1, 0)),
        rows: Enum.map(rows, fn row -> Enum.zip(row, keep) |> Enum.filter(&elem(&1, 1)) |> Enum.map(&elem(&1, 0)) end)
    }

    repositories =
      for row <- rows,
          repo = String.trim(value.(row, "github_repo") || ""),
          Regex.match?(@repo_pattern, repo) do
        token = value.(row, "github_token_encrypted")
        [value.(row, "id"), repo, "app", if(token in [nil, ""], do: nil, else: token), true, 0]
      end

    tables = Enum.map(tables, &if(&1.table == "apps", do: stripped, else: &1))

    if repositories_table? and repositories != [] and not Enum.any?(tables, &(&1.table == "app_repositories")) do
      columns = [
        {"app_id", "text"},
        {"repo", "text"},
        {"role", "text"},
        {"token_encrypted", "text"},
        {"is_default", "boolean"},
        {"position", "bigint"}
      ]

      tables ++ [%{table: "app_repositories", columns: columns, rows: repositories}]
    else
      tables
    end
  end

  defp check_tables(tables, target_columns) do
    Enum.reduce_while(tables, :ok, fn %{table: table, columns: columns}, :ok ->
      target = Map.get(target_columns, table)
      target_names = MapSet.new(target || [], &elem(&1, 0))

      cond do
        is_nil(target) ->
          {:halt, {:error, mismatch("#{table}")}}

        Enum.any?(columns, fn {name, _} -> not MapSet.member?(target_names, name) end) ->
          {:halt, {:error, mismatch("#{table}")}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  defp mismatch(detail),
    do:
      UserError.new(
        "Die Sicherung passt nicht zum Datenbankschema dieser Installation (#{detail}).",
        "The backup does not match the database schema of this installation (#{detail})."
      )

  defp decode_rows(%{columns: columns, rows: rows}, target_columns) do
    types = Map.new(target_columns)
    keys = Enum.map(columns, fn {name, _} -> {String.to_existing_atom(name), Map.fetch!(types, name)} end)

    Enum.map(rows, fn values ->
      keys
      |> Enum.zip(values)
      |> Enum.map(fn {{key, type}, value} -> {key, decode_value(value, type)} end)
    end)
  end

  # Self-referencing tables: parents before children. review_drafts: ascending version_number, because the insert
  # trigger renumbers a draft with version 1 when other versions of the review already exist.
  defp order_rows(rows, "review_drafts", _), do: Enum.sort_by(rows, &(Keyword.get(&1, :version_number) || 0))
  defp order_rows(rows, _table, nil), do: rows

  defp order_rows(rows, _table, column) do
    key = String.to_existing_atom(column)
    ids = MapSet.new(rows, &Keyword.get(&1, :id))
    do_order(rows, key, ids, MapSet.new(), [])
  end

  defp do_order([], _key, _ids, _done, acc), do: Enum.reverse(acc)

  defp do_order(rows, key, ids, done, acc) do
    {ready, waiting} =
      Enum.split_with(rows, fn row ->
        parent = Keyword.get(row, key)
        is_nil(parent) or not MapSet.member?(ids, parent) or MapSet.member?(done, parent)
      end)

    if ready == [] do
      Enum.reverse(acc, waiting)
    else
      done = Enum.reduce(ready, done, &MapSet.put(&2, Keyword.get(&1, :id)))
      do_order(waiting, key, ids, done, Enum.reverse(ready, acc))
    end
  end

  defp insert_rows(_prefix, _table, []), do: :ok

  defp insert_rows(prefix, table, [first | _] = rows) do
    batch = max(1, div(30_000, max(1, length(first))))

    rows
    |> Enum.chunk_every(batch)
    |> Enum.each(fn chunk -> Repo.insert_all(table, chunk, prefix: prefix) end)
  end

  # ------------------------------------------------------------------------------------------------- schema info

  @doc "Tables of a schema (without schema_migrations), sorted by name."
  def tables(prefix) do
    %{rows: rows} =
      Repo.query!(
        "SELECT table_name FROM information_schema.tables WHERE table_schema = $1 AND table_type = 'BASE TABLE' ORDER BY table_name",
        [prefix]
      )

    rows |> List.flatten() |> Enum.reject(&(&1 in @skip_tables))
  end

  defp columns(prefix, table) do
    %{rows: rows} =
      Repo.query!(
        "SELECT column_name, data_type FROM information_schema.columns WHERE table_schema = $1 AND table_name = $2 ORDER BY ordinal_position",
        [prefix, table]
      )

    Enum.map(rows, fn [name, type] -> {name, type} end)
  end

  defp migrations(prefix) do
    Repo.all(from(m in "schema_migrations", select: m.version, order_by: m.version), prefix: prefix)
  rescue
    _ -> []
  end

  @doc "Insert order by foreign keys plus the self-referencing column per table."
  def dependency_order(prefix, tables) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT cl.relname, att.attname, pcl.relname
        FROM pg_constraint c
        JOIN pg_class cl ON cl.oid = c.conrelid
        JOIN pg_namespace n ON n.oid = cl.relnamespace
        JOIN pg_class pcl ON pcl.oid = c.confrelid
        JOIN pg_attribute att ON att.attrelid = c.conrelid AND att.attnum = c.conkey[1]
        WHERE c.contype = 'f' AND n.nspname = $1
        """,
        [prefix]
      )

    self_refs = for [child, column, parent] <- rows, child == parent, into: %{}, do: {child, column}
    # Only parents inside `tables` count (the SQLite import orders a subset of the schema's tables).
    known = MapSet.new(tables)
    rows = Enum.filter(rows, fn [_child, _column, parent] -> MapSet.member?(known, parent) end)
    deps = Enum.reduce(rows, Map.new(tables, &{&1, MapSet.new()}), &add_dep/2)
    {topo(Enum.sort(tables), deps, MapSet.new(), []), self_refs}
  end

  defp add_dep([child, _column, parent], acc) when child != parent,
    do: Map.update(acc, child, MapSet.new([parent]), &MapSet.put(&1, parent))

  defp add_dep(_, acc), do: acc

  defp topo([], _deps, _done, acc), do: Enum.reverse(acc)

  defp topo(pending, deps, done, acc) do
    {ready, waiting} =
      Enum.split_with(pending, fn table ->
        deps |> Map.get(table, MapSet.new()) |> MapSet.subset?(MapSet.put(done, table))
      end)

    case ready do
      # A cycle between tables cannot be ordered; append the rest (inserts would fail loudly).
      [] -> Enum.reverse(acc, waiting)
      _ -> topo(waiting, deps, Enum.reduce(ready, done, &MapSet.put(&2, &1)), Enum.reverse(ready, acc))
    end
  end

  defp read_rows(prefix, table, columns) do
    fields = Enum.map(columns, fn {name, _} -> String.to_existing_atom(name) end)
    order = if "id" in Enum.map(columns, &elem(&1, 0)), do: [asc: :id], else: []

    from(t in table, select: map(t, ^fields), order_by: ^order)
    |> Repo.all(prefix: prefix)
    |> Enum.map(fn row -> Enum.map(fields, &Map.get(row, &1)) end)
  end

  # Consistent snapshot of all tables (repeatable read). Inside the test sandbox the transaction is a savepoint
  # where the isolation level cannot be changed any more.
  @doc false
  def snapshot(fun) do
    result =
      Repo.transaction(
        fn ->
          unless sandbox?(), do: Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
          fun.()
        end,
        timeout: :infinity
      )

    case result do
      {:ok, value} -> value
      {:error, _} = error -> error
    end
  end

  defp sandbox?, do: Application.get_env(:metriowl, Repo, [])[:pool] == Ecto.Adapters.SQL.Sandbox

  # Column names are atoms of the Ash resources; loading every resource guarantees `String.to_existing_atom/1`.
  defp ensure_atoms_loaded do
    for domain <- Application.get_env(:metriowl, :ash_domains, []),
        resource <- Ash.Domain.Info.resources(domain) do
      Code.ensure_loaded(resource)
      Ash.Resource.Info.attributes(resource)
    end

    _ = [:version, :inserted_at]
    :ok
  end

  # ------------------------------------------------------------------------------------------------- values

  defp encode_row(values, columns) do
    columns |> Enum.zip(values) |> Enum.map(fn {{_, type}, value} -> encode_value(value, type) end)
  end

  defp encode_value(nil, _), do: nil
  defp encode_value(%DateTime{} = v, _), do: DateTime.to_iso8601(v)
  defp encode_value(%NaiveDateTime{} = v, _), do: NaiveDateTime.to_iso8601(v)
  defp encode_value(%Date{} = v, _), do: Date.to_iso8601(v)
  defp encode_value(%Time{} = v, _), do: Time.to_iso8601(v)
  defp encode_value(%Decimal{} = v, _), do: Decimal.to_string(v)
  defp encode_value(v, "bytea"), do: Base.encode64(v)
  defp encode_value(<<_::128>> = v, "uuid"), do: Ecto.UUID.load!(v)
  defp encode_value(v, _), do: v

  defp decode_value(nil, _), do: nil
  defp decode_value(v, "timestamp without time zone"), do: NaiveDateTime.from_iso8601!(v)

  defp decode_value(v, "timestamp with time zone") do
    {:ok, dt, _} = DateTime.from_iso8601(v)
    dt
  end

  defp decode_value(v, "date"), do: Date.from_iso8601!(v)
  defp decode_value(v, "time without time zone"), do: Time.from_iso8601!(v)
  defp decode_value(v, "numeric"), do: Decimal.new(to_string(v))
  defp decode_value(v, "bytea"), do: Base.decode64!(v)
  defp decode_value(v, "uuid"), do: Ecto.UUID.dump!(v)
  defp decode_value(v, type) when type in ["double precision", "real"] and is_number(v), do: v * 1.0
  defp decode_value(v, _), do: v
end
