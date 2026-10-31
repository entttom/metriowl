defmodule ReviewRelay.Settings.ServerRecovery do
  @moduledoc """
  Server recovery kit (replaces RRSRK3 of `src/lib/server-recovery.ts`).

  The kit is an `RVSRK1` envelope (`ReviewRelay.Settings.BackupFormat`, PBKDF2-SHA256 + AES-256-GCM over gzip) around
  JSON lines:

    1. header: `{"format": "reviewrelay-server-recovery-v1", "createdAt", "encryptionKey": <64 hex>,
       "encryptionKeyFingerprint": sha256(hex key), "tables": {"<table>": <rows>}}`
    2. one block per control table (`public` schema tables of the `ReviewRelay.Control` resources: tenants, server
       admins, login directory, control audit log, runtime settings, server passkeys, …) in the same block format
       as tenant backups (`ReviewRelay.Settings.TenantExport`).

  The kit contains the master key (it is needed to decrypt every stored secret after a restore) but never the
  session secret. The passphrase must have at least 16 characters.
  """

  alias ReviewRelay.{Crypto, UserError}
  alias ReviewRelay.Settings.{BackupFormat, TenantExport}

  @payload_format "reviewrelay-server-recovery-v1"

  def payload_format, do: @payload_format

  @doc "Control tables included in a kit."
  def control_tables do
    ReviewRelay.Control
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

      case BackupFormat.seal("RVSRK1", payload, passphrase, opts) do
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
    with {:ok, payload} <- BackupFormat.open("RVSRK1", kit, passphrase),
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
end
