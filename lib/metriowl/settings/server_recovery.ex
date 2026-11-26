defmodule MetriOwl.Settings.ServerRecovery do
  @moduledoc """
  Server recovery kit (replaces RRSRK3 of `src/lib/server-recovery.ts`).

  The kit is an `MOSRK1` envelope (`MetriOwl.Settings.BackupFormat`, PBKDF2-SHA256 + AES-256-GCM over gzip) around
  JSON lines:

    1. header: `{"format": "metriowl-server-recovery-v1", "createdAt", "encryptionKey": <64 hex>,
       "encryptionKeyFingerprint": sha256(hex key), "tables": {"<table>": <rows>}}`
    2. one block per control table (`public` schema tables of the `MetriOwl.Control` resources: tenants, server
       admins, login directory, control audit log, runtime settings, server passkeys, …) in the same block format
       as tenant backups (`MetriOwl.Settings.TenantExport`).

  The kit contains the master key (it is needed to decrypt every stored secret after a restore) but never the
  session secret. The passphrase must have at least 16 characters.
  """

  alias MetriOwl.{Crypto, UserError}
  alias MetriOwl.Settings.{BackupFormat, TenantExport}

  @payload_format "metriowl-server-recovery-v1"

  def payload_format, do: @payload_format

  @doc "Control tables included in a kit."
  def control_tables do
    MetriOwl.Control
    |> Ash.Domain.Info.resources()
    |> Enum.map(&AshPostgres.DataLayer.Info.table/1)
    |> Enum.sort()
  end

  @doc "Creates a kit. Returns `{:ok, kit}` or `{:error, %UserError{}}`."
  def create_kit(passphrase, opts \\ []) when is_binary(passphrase) do
    if String.length(passphrase) < 16 do
      {:error,
       UserError.new(
         "Die Recovery-Passphrase muss mindestens 16 Zeichen lang sein.",
         "The recovery passphrase must be at least 16 characters long."
       )}
    else
      payload =
        TenantExport.snapshot(fn ->
          {chunks, counts} = TenantExport.dump("public", control_tables())
          key = Base.encode16(Crypto.master_key(), case: :lower)

          header =
            Jason.encode!(%{
              format: @payload_format,
              createdAt: DateTime.to_iso8601(DateTime.utc_now()),
              encryptionKey: key,
              encryptionKeyFingerprint: Crypto.key_fingerprint(),
              tables: counts
            })

          IO.iodata_to_binary([header, ?\n | chunks])
        end)

      case BackupFormat.seal("MOSRK1", payload, passphrase, opts) do
        {:ok, kit} -> {:ok, kit}
        {:error, reason} -> {:error, BackupFormat.error_text(reason)}
      end
    end
  end

  @doc """
  Decrypts and validates a kit (format, key, fingerprint). Returns `{:ok, %{header, tables}}` or
  `{:error, %UserError{}}`.
  """
  def open_kit(kit, passphrase) do
    with {:ok, payload} <- BackupFormat.open("MOSRK1", kit, passphrase),
         [first | rest] <- String.split(payload, "\n", trim: true),
         {:ok, %{"format" => @payload_format, "encryptionKey" => key, "encryptionKeyFingerprint" => fp} = header} <-
           Jason.decode(first),
         true <- is_binary(key) and Regex.match?(~r/^[a-fA-F0-9]{64}$/, key),
         true <- Crypto.sha256_hex(key) == fp,
         {:ok, tables} <- TenantExport.parse_tables(rest) do
      {:ok, %{header: header, tables: tables}}
    else
      {:error, reason} when is_atom(reason) -> {:error, BackupFormat.error_text(reason)}
      _ -> {:error, BackupFormat.error_text(:invalid_payload)}
    end
  end

  @doc """
  Restores a kit into the control tables of this server (port of `src/scripts/server-recovery-restore.ts`).

  1. The kit is decrypted and validated (format, key, fingerprint, table shape) before anything is touched.
  2. An `APP_ENCRYPTION_KEY` from the environment must equal the kit's key (otherwise the stored secrets could not
     be decrypted after the restore).
  3. With `:safety_dir` the current control data is written there first as a recovery kit with the same passphrase
     (`server.pre-restore-<time>.mosrk`, 0600) – the TS `.pre-restore-*` copy of the control DB.
  4. All control tables are replaced in one transaction (a failure leaves them unchanged).
  5. Without an environment key the kit's key is installed as `metriowl-encryption.key` in `:data_dir` (0600).
     A file-managed session secret is removed (sessions are invalidated; a new one is generated on start); an
     environment-managed `SESSION_SECRET` must be rotated by the operator (`:session_env_managed?` in the result).

  Options: `:data_dir` (default `Application.get_env(:metriowl, :data_dir)`), `:safety_dir`,
  `:env_key` (default `APP_ENCRYPTION_KEY`), `:env_session` (default `SESSION_SECRET`).
  Returns `{:ok, %{created_at, counts, key_installed?, session_env_managed?, safety_copy}}` or
  `{:error, %UserError{}}`.
  """
  def restore(kit, passphrase, opts \\ []) do
    env_key = Keyword.get_lazy(opts, :env_key, fn -> System.get_env("APP_ENCRYPTION_KEY") end)
    env_session = Keyword.get_lazy(opts, :env_session, fn -> System.get_env("SESSION_SECRET") end)
    data_dir = opts[:data_dir] || Application.get_env(:metriowl, :data_dir)

    with {:ok, %{header: header, tables: tables}} <- open_kit(kit, passphrase),
         key = String.downcase(header["encryptionKey"]),
         :ok <- check_env_key(env_key, key),
         :ok <- check_data_dir(env_key, data_dir),
         {:ok, safety_copy} <- safety_copy(passphrase, opts[:safety_dir]),
         {:ok, counts} <- replace_control_tables(tables) do
      key_installed? = env_key in [nil, ""]

      if key_installed?,
        do: MetriOwl.RuntimeSecrets.publish(Path.join(data_dir, MetriOwl.RuntimeSecrets.key_file()), key, replace: true)

      session_env_managed? = env_session not in [nil, ""]

      if not session_env_managed? and data_dir,
        do: :file.delete(Path.join(data_dir, MetriOwl.RuntimeSecrets.session_file()))

      {:ok,
       %{
         created_at: header["createdAt"],
         counts: counts,
         key_installed?: key_installed?,
         session_env_managed?: session_env_managed?,
         safety_copy: safety_copy
       }}
    end
  end

  defp check_env_key(env, _key) when env in [nil, ""], do: :ok

  defp check_env_key(env, key) do
    if String.downcase(env) == key,
      do: :ok,
      else:
        {:error,
         UserError.new(
           "APP_ENCRYPTION_KEY aus der Umgebung passt nicht zum Recovery-Kit.",
           "APP_ENCRYPTION_KEY environment value does not match recovery kit."
         )}
  end

  defp check_data_dir(env, data_dir) when env in [nil, ""] and not is_binary(data_dir),
    do:
      {:error,
       UserError.new(
         "Kein Datenverzeichnis für den Schlüssel konfiguriert (METRIOWL_DATA_DIR).",
         "No data directory configured for the key (METRIOWL_DATA_DIR)."
       )}

  defp check_data_dir(_env, _data_dir), do: :ok

  defp safety_copy(_passphrase, nil), do: {:ok, nil}

  defp safety_copy(passphrase, dir) do
    with {:ok, kit} <- create_kit(passphrase) do
      stamp = DateTime.utc_now() |> DateTime.to_iso8601() |> String.replace(~r/[:.]/, "-")
      MetriOwl.Settings.TenantRestore.write_private(Path.join(dir, "server.pre-restore-#{stamp}.mosrk"), kit)
    end
  end

  defp replace_control_tables(tables) do
    MetriOwl.Repo.transaction(
      fn ->
        case TenantExport.import_into("public", tables, replace: true, only: control_tables()) do
          {:ok, counts} -> counts
          {:error, error} -> MetriOwl.Repo.rollback(error)
        end
      end,
      timeout: :infinity
    )
  end
end
