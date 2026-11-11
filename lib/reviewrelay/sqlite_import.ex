defmodule ReviewRelay.SQLiteImport do
  @moduledoc """
  Imports the data directory of the Node.js version (SQLite) into PostgreSQL
  (`mix reviewrelay.import_sqlite`, release command `bin/import-sqlite`).

  ## Source

  * `<data-dir>/*control.db` – control database (`tenants`, `server_admins`, `login_directory`, …)
  * `<data-dir>/tenants/<tenant_id>.db` – one database per tenant
  * `<data-dir>/*encryption.key` – master key of the Node.js installation (or `:source_key`)

  The SQLite files are opened read-only and never changed.

  ## Mapping

  The Postgres schema was generated 1:1 from the same SQLite schema, so tables and columns have the same names:
  control tables live in `public`, each tenant in `tenant_<id>`. Values are converted per target column type
  (`information_schema.columns`): 0/1 → boolean, ISO-8601 text → timestamp (UTC, without zone), integer/real/text
  as they are (citext as text). SQLite columns the target does not have are skipped with a warning; target columns
  the source does not have get their default. `schema_version` / `control_schema_version` are not imported
  (`schema_migrations` belongs to the migrator).

  * Tenant ids and every primary key are kept. A missing tenant schema is created with
    `ReviewRelay.Tenancy.create_schema!/1` (no default seeds: the imported data contains them). A new `tenants` row
    is inserted disabled and only enabled (if it was enabled in the source) once all its data is imported.
  * Tables are inserted in foreign-key order; self-references (`review_drafts.parent_draft_id`) are inserted as
    NULL and set afterwards. Each tenant is imported in one transaction with its user triggers disabled
    (`rr_set_tenant_user_triggers/2`), so the edit-version and draft-version triggers do not alter imported rows;
    the triggers are re-enabled before the commit (a rollback restores them as well).
  * Idempotent: rows are inserted with `ON CONFLICT (<primary key>) DO NOTHING`, a second run inserts nothing.
  * Apps sharing a Google Play package name (case-insensitive) fail the import before anything is written: Postgres
    allows one package name per tenant (`apps_google_package_name_unique`).
  * Secrets (`v2t.` tenant / `v2c.` control values, also inside JSON such as `recovery_codes_json`) are decrypted
    with the source key and encrypted again with the current `APP_ENCRYPTION_KEY`; with the same key they are
    copied as they are. `login_directory.email_digest` is recomputed with the current key.
  * Password hashes (scrypt) are copied; `ReviewRelay.Auth.Passwords` verifies them and the login replaces them
    with Argon2id.

  At the end the row count of every imported table is compared (SQLite vs. Postgres); any difference makes the
  import fail. Tenant schemas are compared by their full count; the shared control tables in `public` by the
  number of source rows present (by primary key), because other tenants may already exist on the server. Sessions are not imported (everyone signs in once), the session secret of the source is not used.
  """

  import Ecto.Query
  alias Exqlite.Sqlite3
  alias ReviewRelay.{Crypto, Repo, Tenancy}
  alias ReviewRelay.Settings.TenantExport

  @skip_source_tables ~w(schema_version control_schema_version)
  @skip_target_tables ~w(schema_migrations)
  @read_chunk 500
  @secret ~r/v2[tc]\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/
  @key_env "REVIEWRELAY_IMPORT_SOURCE_KEY"

  defmodule Error do
    @moduledoc false
    defexception [:message]
  end

  @doc "Environment variable with the source master key (alternative to the key file / `--source-key`)."
  def key_env, do: @key_env

  @doc """
  Runs the import. Options: `:data_dir` (required), `:source_key` (64 hex characters; default: the data
  directory's `*encryption.key`), `:log` and `:warn` (fun/1 for output lines).

  Returns `{:ok, report}` (`report.counts`: one `%{scope, table, sqlite, postgres}` per table, `report.inserted`:
  new rows of this run) or `{:error, message}` – also when a row count differs.
  """
  def run(opts) do
    log = opts[:log] || (&IO.puts/1)
    warn = opts[:warn] || fn message -> log.("warning: " <> message) end

    with {:ok, source} <- locate(opts[:data_dir]),
         {:ok, source_key} <- source_key(source, opts[:source_key]) do
      ensure_atoms_loaded()

      ctx = %{
        source: source,
        source_key: source_key,
        same_key?: Crypto.secure_compare(source_key, Crypto.master_key()),
        log: log,
        warn: warn
      }

      import_all(ctx)
    end
  rescue
    error in Error -> {:error, error.message}
    error -> {:error, "Import failed: " <> Exception.message(error)}
  end

  # ------------------------------------------------------------------------------------------------ source

  defp locate(dir) when is_binary(dir) and dir != "" do
    dir = Path.expand(dir)

    # Operator-given path (CLI argument), read with Erlang's :filelib/:file.
    with true <- :filelib.is_dir(dir) || {:error, "#{dir} is not a directory."},
         {:ok, control} <- single(dir, "*control.db", "control database (*control.db)") do
      key_file = dir |> Path.join("*encryption.key") |> Path.wildcard() |> Enum.sort() |> List.first()
      {:ok, %{dir: dir, control: control, tenants_dir: Path.join(dir, "tenants"), key_file: key_file}}
    end
  end

  defp locate(_), do: {:error, "--data-dir is required."}

  defp single(dir, pattern, label) do
    case dir |> Path.join(pattern) |> Path.wildcard() do
      [path] -> {:ok, path}
      [] -> {:error, "No #{label} found in #{dir}."}
      paths -> {:error, "More than one #{label} in #{dir}: #{Enum.map_join(paths, ", ", &Path.basename/1)}."}
    end
  end

  defp source_key(source, explicit) do
    {value, origin} =
      cond do
        is_binary(explicit) and explicit != "" ->
          {explicit, "--source-key / #{@key_env}"}

        source.key_file ->
          case :file.read_file(source.key_file) do
            {:ok, data} -> {data, Path.basename(to_string(source.key_file))}
            {:error, reason} -> {"", "#{source.key_file} (#{:file.format_error(reason)})"}
          end

        true ->
          {nil, nil}
      end

    case value && String.trim(value) do
      nil ->
        {:error,
         "No source encryption key: #{source.dir} has no *encryption.key; pass --source-key or set #{@key_env} " <>
           "(the APP_ENCRYPTION_KEY of the Node.js installation)."}

      hex ->
        case Regex.match?(~r/^[a-fA-F0-9]{64}$/, hex) && Base.decode16(hex, case: :mixed) do
          {:ok, key} -> {:ok, key}
          _ -> {:error, "The source encryption key from #{origin} is not 64 hex characters."}
        end
    end
  end

  # ------------------------------------------------------------------------------------------------ import

  defp import_all(ctx) do
    with_sqlite(ctx.source.control, fn control ->
      control_tables = source_tables(control)

      tenants =
        control
        |> read_rows("tenants", ["id", "slug", "enabled", "updated_at"])
        |> Enum.map(&to_tenant(&1, ctx.source.tenants_dir))

      check_tenant_files(ctx, tenants)
      Enum.each(tenants, &with_sqlite(&1.path, fn conn -> check_package_names(conn, &1) end))

      ctx.log.("Importing #{ctx.source.dir} (#{length(tenants)} tenant(s))" <> key_note(ctx))
      control_new = import_control(ctx, control, control_tables -- ["login_directory"])

      tenant_new =
        Map.new(tenants, fn tenant ->
          {tenant.id, with_sqlite(tenant.path, &import_tenant(ctx, &1, tenant))}
        end)

      directory_new = import_login_directory(ctx, control, tenants, control_tables)
      enable_tenants(tenants)

      counts =
        compare_counts("public", control, control_tables) ++
          Enum.flat_map(tenants, fn tenant ->
            with_sqlite(tenant.path, &compare_counts(tenant.id, &1, source_tables(&1)))
          end)

      inserted = Map.put(tenant_new, "public", control_new + directory_new)
      print_counts(ctx, counts, tenants, inserted)

      case Enum.reject(counts, &(&1.sqlite == &1.postgres)) do
        [] ->
          {:ok, %{counts: counts, inserted: inserted, tenants: Enum.map(tenants, & &1.id)}}

        mismatches ->
          {:error,
           "Row counts differ for #{length(mismatches)} table(s): " <>
             Enum.map_join(mismatches, ", ", &"#{&1.scope}.#{&1.table} (SQLite #{&1.sqlite}, Postgres #{&1.postgres})")}
      end
    end)
  end

  defp key_note(%{same_key?: true}), do: "; same encryption key, secrets are copied as they are."
  defp key_note(_), do: "; secrets are re-encrypted with the current APP_ENCRYPTION_KEY."

  defp to_tenant(%{"id" => id} = row, tenants_dir) do
    unless is_binary(id) and Regex.match?(~r/^[a-f0-9-]{16,64}$/i, id),
      do: raise(Error, "Invalid tenant id in the control database: #{inspect(id)}")

    %{
      id: id,
      slug: row["slug"],
      enabled: truthy?(row["enabled"]),
      updated_at: row["updated_at"],
      path: Path.join(tenants_dir, id <> ".db")
    }
  end

  defp check_tenant_files(ctx, tenants) do
    tenants
    |> Enum.reject(&:filelib.is_regular(&1.path))
    |> case do
      [] -> :ok
      missing -> raise Error, "Tenant database missing: #{Enum.map_join(missing, ", ", & &1.path)}"
    end

    known = MapSet.new(tenants, &(&1.id <> ".db"))

    for file <- ctx.source.tenants_dir |> Path.join("*.db") |> Path.wildcard(),
        not MapSet.member?(known, Path.basename(file)) do
      ctx.warn.("#{file} belongs to no tenant of the control database and is not imported.")
    end

    :ok
  end

  # `apps_google_package_name_unique` allows one package name per tenant (case-insensitive; NULL and '' are "none").
  # Duplicates in the source would fail the insert with a constraint error halfway through, so they are reported
  # up front, before anything is written; they are never dropped or changed silently.
  defp check_package_names(conn, tenant) do
    if "apps" in source_tables(conn) and "google_package_name" in sqlite_columns(conn, "apps") do
      conn
      |> read_rows("apps", ["id", "google_package_name"])
      |> Enum.filter(&(is_binary(&1["google_package_name"]) and &1["google_package_name"] != ""))
      |> Enum.group_by(&String.downcase(&1["google_package_name"]))
      |> Enum.filter(fn {_package, apps} -> length(apps) > 1 end)
      |> case do
        [] ->
          :ok

        duplicates ->
          raise Error,
                "tenant #{tenant.id}: several apps use the same Google Play package name (" <>
                  Enum.map_join(duplicates, "; ", fn {package, apps} ->
                    "#{package}: #{Enum.map_join(apps, ", ", & &1["id"])}"
                  end) <>
                  "). Assign each package name to one app only in the source installation, then import again."
      end
    else
      :ok
    end
  end

  # Control tables (public). The tenants rows are inserted disabled (enabled at the end).
  defp import_control(ctx, conn, tables) do
    transaction(fn ->
      tables
      |> ordered("public")
      |> Enum.map(fn {table, self_ref} ->
        transform = if table == "tenants", do: &Map.put(&1, "enabled", false), else: nil
        copy_table(ctx, conn, %{prefix: "public", label: "public", scope: :control}, table, self_ref, transform)
      end)
      |> Enum.sum()
    end)
  end

  defp import_tenant(ctx, conn, tenant) do
    unless Tenancy.schema_exists?(tenant.id), do: Tenancy.create_schema!(tenant.id)
    prefix = Tenancy.prefix(tenant.id)
    target = target_tables(prefix)
    {tables, unknown} = Enum.split_with(source_tables(conn), &(&1 in target))

    for table <- unknown,
        do: ctx.warn.("tenant #{tenant.id}: table #{table} does not exist in Postgres and is skipped.")

    transaction(fn ->
      Repo.query!("SELECT rr_set_tenant_user_triggers($1, false)", [prefix])

      inserted =
        tables
        |> ordered(prefix)
        |> Enum.map(fn {table, self_ref} ->
          copy_table(ctx, conn, %{prefix: prefix, label: tenant.id, scope: {:tenant, tenant.id}}, table, self_ref, nil)
        end)
        |> Enum.sum()

      Repo.query!("SELECT rr_set_tenant_user_triggers($1, true)", [prefix])
      inserted
    end)
  end

  # login_directory: the digest depends on the master key, so it is recomputed from the tenant user's email.
  defp import_login_directory(ctx, control, tenants, control_tables) do
    if "login_directory" in control_tables do
      emails =
        Map.new(tenants, fn tenant ->
          rows = with_sqlite(tenant.path, &read_rows(&1, "users", ["id", "email"]))
          {tenant.id, Map.new(rows, &{&1["id"], &1["email"]})}
        end)

      transform = fn row ->
        email = emails |> Map.get(row["tenant_id"], %{}) |> Map.get(row["user_id"])

        case ReviewRelay.LoginDirectory.digest(email || "") do
          nil ->
            ctx.warn.("login_directory: user #{row["user_id"]} of tenant #{row["tenant_id"]} has no email; skipped.")
            :skip

          digest ->
            Map.put(row, "email_digest", digest)
        end
      end

      transaction(fn ->
        copy_table(
          ctx,
          control,
          %{prefix: "public", label: "public", scope: :control},
          "login_directory",
          nil,
          transform
        )
      end)
    else
      0
    end
  end

  # A tenant row that is still exactly the imported one (same updated_at, disabled) gets the source's enabled flag.
  # A tenant an administrator changed after the import is left alone.
  defp enable_tenants(tenants) do
    for %{enabled: true} = tenant <- tenants do
      updated_at = to_naive!(tenant.updated_at, "tenants.updated_at")

      from(t in "tenants", where: t.id == ^tenant.id and t.enabled == false and t.updated_at == ^updated_at)
      |> Repo.update_all([set: [enabled: true]], prefix: "public")
    end

    :ok
  end

  defp transaction(fun) do
    case Repo.transaction(fun, timeout: :infinity) do
      {:ok, value} -> value
      {:error, reason} -> raise Error, "Import transaction failed: #{inspect(reason)}"
    end
  end

  # ------------------------------------------------------------------------------------------------ one table

  defp copy_table(ctx, conn, target, table, self_ref, transform) do
    target_columns = target_columns(target.prefix, table)
    source_columns = sqlite_columns(conn, table)
    {columns, unknown} = Enum.split_with(source_columns, &Map.has_key?(target_columns, &1))

    if unknown != [],
      do:
        ctx.warn.("#{target.label}.#{table}: column(s) #{Enum.join(unknown, ", ")} do not exist in Postgres; skipped.")

    keys = primary_key(target.prefix, table)
    crypt = crypt(ctx, target.scope)
    sql = "SELECT #{Enum.map_join(columns, ", ", &quote_ident/1)} FROM #{quote_ident(table)} ORDER BY rowid"

    {inserted, self_refs, undecryptable} =
      stream_rows(conn, sql, columns, {0, [], %{}}, fn rows, {inserted, refs, failed} ->
        {converted, {refs, failed}} =
          Enum.flat_map_reduce(rows, {refs, failed}, fn row, {refs, failed} ->
            row = if transform, do: transform.(row), else: row

            if row == :skip do
              {[], {refs, failed}}
            else
              {values, failed} = convert_row(row, target_columns, crypt, table, failed)
              {values, refs} = detach_self_ref(values, self_ref, keys, refs)
              {[values], {refs, failed}}
            end
          end)

        {inserted + insert(target.prefix, table, converted, keys), refs, failed}
      end)

    restore_self_refs(target.prefix, table, self_ref, self_refs)

    for {column, count} <- undecryptable do
      ctx.warn.(
        "#{target.label}.#{table}.#{column}: #{count} value(s) look encrypted but cannot be decrypted with the " <>
          "source key; copied unchanged."
      )
    end

    inserted
  end

  defp insert(_prefix, _table, [], _keys), do: 0

  defp insert(prefix, table, [first | _] = rows, keys) do
    batch = max(1, div(30_000, max(1, length(first))))

    rows
    |> Enum.chunk_every(batch)
    |> Enum.map(fn chunk ->
      {count, _} =
        Repo.insert_all(table, chunk, prefix: prefix, on_conflict: :nothing, conflict_target: keys, timeout: :infinity)

      count
    end)
    |> Enum.sum()
  end

  defp detach_self_ref(values, nil, _keys, refs), do: {values, refs}

  defp detach_self_ref(values, column, keys, refs) do
    field = String.to_existing_atom(column)

    case Keyword.get(values, field) do
      nil -> {values, refs}
      parent -> {Keyword.put(values, field, nil), [{Keyword.take(values, keys), parent} | refs]}
    end
  end

  # Only rows whose column is still NULL are touched (a second run changes nothing).
  defp restore_self_refs(_prefix, _table, _column, []), do: :ok

  defp restore_self_refs(prefix, table, column, refs) do
    field = String.to_existing_atom(column)

    for {key, parent} <- Enum.reverse(refs) do
      key
      |> Enum.reduce(from(t in table, where: is_nil(field(t, ^field))), fn {k, v}, query ->
        where(query, [t], field(t, ^k) == ^v)
      end)
      |> Repo.update_all([set: [{field, parent}]], prefix: prefix)
    end

    :ok
  end

  defp ordered(tables, prefix) do
    {order, self_refs} = TenantExport.dependency_order(prefix, tables)
    Enum.map(order, &{&1, Map.get(self_refs, &1)})
  end

  # ------------------------------------------------------------------------------------------------ values

  defp crypt(%{same_key?: true}, _scope), do: nil

  defp crypt(ctx, scope) do
    prefix = if scope == :control, do: "v2c.", else: "v2t."
    %{key: ctx.source_key, scope: scope, prefix: prefix}
  end

  defp convert_row(row, target_columns, crypt, table, failed) do
    Enum.map_reduce(row, failed, fn {column, value}, failed ->
      type = Map.fetch!(target_columns, column)
      {value, bad} = convert(value, type, crypt, "#{table}.#{column}")
      failed = if bad > 0, do: Map.update(failed, column, bad, &(&1 + bad)), else: failed
      {{String.to_existing_atom(column), value}, failed}
    end)
  end

  defp convert(nil, _type, _crypt, _where), do: {nil, 0}
  defp convert(value, "boolean", _crypt, where), do: {to_boolean!(value, where), 0}
  defp convert(value, "timestamp" <> _, _crypt, where), do: {to_naive!(value, where), 0}

  defp convert(value, type, _crypt, where) when type in ["bigint", "integer", "smallint"],
    do: {to_integer!(value, where), 0}

  defp convert(value, type, _crypt, where) when type in ["double precision", "real"], do: {to_float!(value, where), 0}

  defp convert(value, type, crypt, _where) when type in ["text", "citext", "character varying"],
    do: reencrypt(to_text(value), crypt)

  defp convert(_value, type, _crypt, where), do: raise(Error, "#{where}: unsupported Postgres column type #{type}")

  defp to_boolean!(value, _where) when value in [1, "1", true, "true"], do: true
  defp to_boolean!(value, _where) when value in [0, "0", false, "false"], do: false
  defp to_boolean!(value, _where) when is_integer(value), do: value != 0
  defp to_boolean!(_value, where), do: raise(Error, "#{where}: value is not a boolean (0/1)")

  defp to_integer!(value, _where) when is_integer(value), do: value
  defp to_integer!(value, _where) when is_float(value) and value == trunc(value), do: trunc(value)

  defp to_integer!(value, where) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} -> int
      _ -> raise Error, "#{where}: value is not an integer"
    end
  end

  defp to_integer!(_value, where), do: raise(Error, "#{where}: value is not an integer")

  defp to_float!(value, _where) when is_number(value), do: value * 1.0

  defp to_float!(value, where) when is_binary(value) do
    case Float.parse(String.trim(value)) do
      {float, ""} -> float
      _ -> raise Error, "#{where}: value is not a number"
    end
  end

  defp to_float!(_value, where), do: raise(Error, "#{where}: value is not a number")

  defp to_text(value) when is_binary(value), do: value
  defp to_text(value) when is_integer(value), do: Integer.to_string(value)
  defp to_text(value) when is_float(value), do: :erlang.float_to_binary(value, [:short])

  # ISO-8601 text (`2026-10-31T20:01:42.903Z`, `2026-10-31 20:01:42`, with offset, or a date) or Unix seconds /
  # milliseconds → NaiveDateTime in UTC. Text without offset is UTC (SQLite `datetime('now')`).
  defp to_naive!(value, where) when is_binary(value) do
    text = String.trim(value)

    with {:error, _} <- datetime(text),
         {:error, _} <- NaiveDateTime.from_iso8601(text),
         {:error, _} <- date(text) do
      raise Error, "#{where}: #{inspect(value)} is not an ISO-8601 timestamp"
    else
      {:ok, naive} -> naive
    end
  end

  defp to_naive!(value, _where) when is_integer(value) do
    unit = if abs(value) >= 100_000_000_000, do: :millisecond, else: :second
    value |> DateTime.from_unix!(unit) |> DateTime.to_naive()
  end

  defp to_naive!(_value, where), do: raise(Error, "#{where}: value is not a timestamp")

  defp datetime(text) do
    case DateTime.from_iso8601(text) do
      {:ok, dt, _offset} -> {:ok, DateTime.to_naive(dt)}
      error -> error
    end
  end

  defp date(text) do
    case Date.from_iso8601(text) do
      {:ok, date} -> {:ok, NaiveDateTime.new!(date, ~T[00:00:00])}
      error -> error
    end
  end

  # Every `v2t.`/`v2c.` value of the scope – a whole column value or embedded in JSON – is decrypted with the
  # source key and encrypted with the current key. Returns {text, number of values that could not be decrypted}.
  defp reencrypt(text, nil), do: {text, 0}

  defp reencrypt(text, crypt) do
    if String.contains?(text, crypt.prefix) do
      {replacements, failed} =
        @secret
        |> Regex.scan(text)
        |> List.flatten()
        |> Enum.uniq()
        |> Enum.filter(&String.starts_with?(&1, crypt.prefix))
        |> Enum.reduce({%{}, 0}, fn secret, {replacements, failed} ->
          case Crypto.decrypt_with_master_key(crypt.key, crypt.scope, secret) do
            {:ok, plain} -> {Map.put(replacements, secret, encrypt(crypt.scope, plain)), failed}
            _ -> {replacements, failed + 1}
          end
        end)

      {Regex.replace(@secret, text, &Map.get(replacements, &1, &1)), failed}
    else
      {text, 0}
    end
  end

  defp encrypt(:control, plain), do: Crypto.encrypt_control_secret(plain)
  defp encrypt({:tenant, tenant_id}, plain), do: Crypto.encrypt_secret(tenant_id, plain)

  defp truthy?(value), do: value in [1, "1", true, "true"]

  # ------------------------------------------------------------------------------------------------ counts

  # A tenant schema belongs to the imported tenant alone: its tables are compared by their full row count.
  # The control tables in `public` are shared with tenants that already exist on this server, so there the
  # Postgres count is the number of source rows present (by primary key); `total` is the table's full count.
  defp compare_counts(scope, conn, tables) do
    prefix = if scope == "public", do: "public", else: Tenancy.prefix(scope)
    target = target_tables(prefix)

    for table <- tables, table in target do
      total = Repo.one(from(t in table, select: count()), prefix: prefix, timeout: :infinity)
      postgres = if scope == "public", do: present_rows(conn, table), else: total
      %{scope: scope, table: table, sqlite: sqlite_count(conn, table), postgres: postgres, total: total}
    end
  end

  defp present_rows(conn, table) do
    keys = primary_key("public", table)
    names = Enum.map(keys, &Atom.to_string/1)
    types = target_columns("public", table)

    source =
      conn
      |> read_rows(table, names)
      |> MapSet.new(fn row ->
        Enum.map(names, fn name -> row[name] |> convert(types[name], nil, "#{table}.#{name}") |> elem(0) end)
      end)

    from(t in table, select: map(t, ^keys))
    |> Repo.all(prefix: "public", timeout: :infinity)
    |> Enum.count(fn row -> MapSet.member?(source, Enum.map(keys, &Map.get(row, &1))) end)
  end

  defp print_counts(ctx, counts, tenants, inserted) do
    slugs = Map.new(tenants, &{&1.id, &1.slug})

    counts
    |> Enum.group_by(& &1.scope)
    |> Enum.sort_by(fn {scope, _} -> scope != "public" end)
    |> Enum.each(fn {scope, rows} ->
      title = if scope == "public", do: "control (public)", else: "tenant #{scope} (#{slugs[scope]})"
      total = rows |> Enum.map(& &1.sqlite) |> Enum.sum()
      bad = Enum.count(rows, &(&1.sqlite != &1.postgres))

      ctx.log.(
        "#{title}: #{length(rows)} tables, #{total} rows, #{Map.get(inserted, scope, 0)} inserted in this run, " <>
          if(bad == 0, do: "all counts match", else: "#{bad} MISMATCH(ES)")
      )

      for row <- Enum.sort_by(rows, & &1.table) do
        status = if row.sqlite == row.postgres, do: "ok", else: "MISMATCH"
        others = if row.total != row.postgres, do: " (#{row.total} in the table)", else: ""

        ctx.log.(
          "  #{String.pad_trailing(row.table, 40)} sqlite #{row.sqlite}  postgres #{row.postgres}#{others}  #{status}"
        )
      end
    end)
  end

  # ------------------------------------------------------------------------------------------------ Postgres

  defp target_tables(prefix), do: TenantExport.tables(prefix) -- @skip_target_tables

  defp target_columns(prefix, table) do
    %{rows: rows} =
      Repo.query!(
        "SELECT column_name, data_type, udt_name FROM information_schema.columns WHERE table_schema = $1 AND table_name = $2",
        [prefix, table]
      )

    Map.new(rows, fn
      [name, "USER-DEFINED", udt] -> {name, udt}
      [name, type, _] -> {name, type}
    end)
  end

  defp primary_key(prefix, table) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT a.attname
        FROM pg_index i
        JOIN pg_class c ON c.oid = i.indrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = ANY(i.indkey)
        WHERE i.indisprimary AND n.nspname = $1 AND c.relname = $2
        ORDER BY array_position(i.indkey, a.attnum)
        """,
        [prefix, table]
      )

    case rows do
      [] -> raise Error, "#{prefix}.#{table} has no primary key"
      rows -> Enum.map(rows, fn [name] -> String.to_existing_atom(name) end)
    end
  end

  # Column names are atoms of the Ash resources; loading every resource guarantees `String.to_existing_atom/1`.
  defp ensure_atoms_loaded do
    for domain <- Application.get_env(:reviewrelay, :ash_domains, []),
        resource <- Ash.Domain.Info.resources(domain) do
      Code.ensure_loaded(resource)
      Ash.Resource.Info.attributes(resource)
    end

    :ok
  end

  # ------------------------------------------------------------------------------------------------ SQLite

  defp with_sqlite(path, fun) do
    case Sqlite3.open(path, mode: :readonly) do
      {:ok, conn} ->
        try do
          fun.(conn)
        after
          Sqlite3.close(conn)
        end

      {:error, reason} ->
        raise Error, "Cannot open #{path}: #{inspect(reason)}"
    end
  end

  defp source_tables(conn) do
    conn
    |> query!(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY name"
    )
    |> Enum.map(fn [name] -> name end)
    |> Enum.reject(&(&1 in @skip_source_tables))
  end

  defp sqlite_columns(conn, table) do
    conn |> query!("SELECT name FROM pragma_table_info(#{quote_literal(table)}) ORDER BY cid") |> Enum.map(&hd/1)
  end

  defp sqlite_count(conn, table) do
    [[count]] = query!(conn, "SELECT count(*) FROM #{quote_ident(table)}")
    count
  end

  # Rows as string-keyed maps (only the columns that exist in the source).
  defp read_rows(conn, table, wanted) do
    columns = Enum.filter(sqlite_columns(conn, table), &(&1 in wanted))
    sql = "SELECT #{Enum.map_join(columns, ", ", &quote_ident/1)} FROM #{quote_ident(table)} ORDER BY rowid"
    stream_rows(conn, sql, columns, [], fn rows, acc -> acc ++ rows end)
  end

  defp stream_rows(conn, sql, columns, acc, fun) do
    {:ok, stmt} = Sqlite3.prepare(conn, sql)

    try do
      step_rows(conn, stmt, columns, acc, fun)
    after
      Sqlite3.release(conn, stmt)
    end
  end

  defp step_rows(conn, stmt, columns, acc, fun) do
    case Sqlite3.multi_step(conn, stmt, @read_chunk) do
      {:rows, rows} -> step_rows(conn, stmt, columns, fun.(to_maps(rows, columns), acc), fun)
      {:done, rows} -> fun.(to_maps(rows, columns), acc)
      other -> raise Error, "SQLite read failed: #{inspect(other)}"
    end
  end

  defp to_maps(rows, columns), do: Enum.map(rows, &(columns |> Enum.zip(&1) |> Map.new()))

  defp query!(conn, sql) do
    {:ok, stmt} = Sqlite3.prepare(conn, sql)

    try do
      {:ok, rows} = Sqlite3.fetch_all(conn, stmt)
      rows
    after
      Sqlite3.release(conn, stmt)
    end
  end

  defp quote_ident(name), do: ~s(") <> String.replace(name, ~s("), ~s("")) <> ~s(")
  defp quote_literal(name), do: "'" <> String.replace(name, "'", "''") <> "'"
end
