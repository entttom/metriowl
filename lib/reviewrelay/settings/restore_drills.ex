defmodule ReviewRelay.Settings.RestoreDrills do
  @moduledoc """
  Restore drill (port of `src/lib/restore-drill.ts`). Instead of copying a SQLite file, the drill exports the tenant
  schema, encrypts and decrypts it in the backup format (`RVBK1`), restores it into a scratch schema and compares
  the row count of every table. The scratch schema is always dropped again; the live data is never touched.

  `quick_check` holds `ok · <tables> tables · <rows> rows`; `schema_version` the number of tenant migrations of the
  restored schema.
  """

  alias ReviewRelay.Settings.{RestoreDrill, TenantExport}
  alias ReviewRelay.Tenancy

  @day_ms 24 * 60 * 60 * 1000

  @doc ~s(Runs a drill now. Returns `%{id, status: "passed" | "failed", ...}`.)
  def run(tenant_id, label \\ "automatic") do
    opts = Tenancy.system_opts(tenant_id)
    label = String.slice(to_string(label), 0, 200)

    drill =
      RestoreDrill
      |> Ash.Changeset.for_create(:create, %{backup_label: label, status: "running", checked_at: DateTime.utc_now()})
      |> Ash.create!(opts)

    case verify(tenant_id) do
      {:ok, %{tables: tables, rows: rows, migrations: migrations}} ->
        quick = "ok · #{tables} tables · #{rows} rows"

        drill
        |> Ash.Changeset.for_update(:update, %{
          status: "passed",
          quick_check: quick,
          schema_version: migrations,
          error: nil
        })
        |> Ash.update!(opts)

        ReviewRelay.Audit.log(tenant_id, "backup.restore_drill_passed",
          entity_type: "restore_drill",
          entity_id: drill.id,
          actor: "worker",
          detail: %{label: label, schemaVersion: migrations, baseline: "production-v1"}
        )

        %{id: drill.id, status: "passed", quick_check: quick, schema_version: migrations}

      {:error, message} ->
        message = String.slice(message, 0, 1500)

        drill
        |> Ash.Changeset.for_update(:update, %{status: "failed", error: message})
        |> Ash.update!(opts)

        ReviewRelay.Audit.log(tenant_id, "backup.restore_drill_failed",
          entity_type: "restore_drill",
          entity_id: drill.id,
          actor: "worker",
          detail: %{label: label, error: message}
        )

        %{id: drill.id, status: "failed", error: message}
    end
  end

  @doc "Daily automatic drill: skipped while the latest drill is younger than 24 h."
  def run_scheduled(tenant_id, now \\ DateTime.utc_now()) do
    case list(tenant_id, 1) do
      [%{checked_at: %DateTime{} = at} | _] ->
        if DateTime.diff(now, at, :millisecond) < @day_ms,
          do: %{skipped: true},
          else: %{skipped: false, result: run(tenant_id, "daily automatic snapshot")}

      _ ->
        %{skipped: false, result: run(tenant_id, "daily automatic snapshot")}
    end
  end

  @doc "Latest drills (1..100)."
  def list(tenant_id, limit \\ 30) do
    RestoreDrill
    |> Ash.Query.sort(checked_at: :desc)
    |> Ash.Query.limit(limit |> max(1) |> min(100))
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  # Export → RVBK1 round trip → restore into a scratch schema → compare counts → drop scratch schema.
  defp verify(tenant_id) do
    passphrase = ReviewRelay.Crypto.random_token(24)

    with {:ok, bundle} <- TenantExport.encrypted_bundle(tenant_id, passphrase, iterations: 100_000),
         {:ok, %{header: header, tables: tables}} <- TenantExport.open_bundle(bundle, passphrase) do
      verify_parsed(header, tables)
    else
      {:error, %ReviewRelay.UserError{} = error} -> {:error, error.en}
    end
  rescue
    error -> {:error, ReviewRelay.ExternalHTTP.sanitize_upstream_text(Exception.message(error), 1500)}
  end

  @doc """
  Restores parsed backup tables into a scratch schema and compares the row counts with the header. The scratch
  schema is dropped afterwards. Returns `{:ok, %{tables, rows, migrations}}` or `{:error, message}`.
  """
  def verify_parsed(header, tables) do
    scratch = Ash.UUID.generate()

    try do
      with :ok <- check_fingerprint(header),
           _ <- Tenancy.create_schema!(scratch),
           {:ok, _} <- TenantExport.import_tables(scratch, tables),
           :ok <- compare(header["tables"], TenantExport.row_counts(scratch)) do
        counts = header["tables"] || %{}

        {:ok,
         %{
           tables: map_size(counts),
           rows: counts |> Map.values() |> Enum.sum(),
           migrations: length(header["migrations"] || [])
         }}
      else
        {:error, %ReviewRelay.UserError{} = error} -> {:error, error.en}
        {:error, message} when is_binary(message) -> {:error, message}
      end
    rescue
      error -> {:error, ReviewRelay.ExternalHTTP.sanitize_upstream_text(Exception.message(error), 1500)}
    after
      if Tenancy.schema_exists?(scratch), do: Tenancy.drop_schema!(scratch)
    end
  end

  defp check_fingerprint(%{"encryptionKeyFingerprint" => fp}) do
    if fp == ReviewRelay.Crypto.key_fingerprint(), do: :ok, else: {:error, "Backup encryption key fingerprint mismatch"}
  end

  defp check_fingerprint(_), do: {:error, "Backup has no encryption key fingerprint"}

  defp compare(expected, actual) when is_map(expected) do
    diffs =
      for {table, count} <- expected, Map.get(actual, table) != count do
        "#{table}: #{count} → #{inspect(Map.get(actual, table))}"
      end

    if diffs == [], do: :ok, else: {:error, "Row counts differ after restore: " <> Enum.join(diffs, ", ")}
  end

  defp compare(_, _), do: {:error, "Backup header has no table counts"}
end
