defmodule ReviewRelay.Settings.TenantRestore do
  @moduledoc """
  Restore of an `RVBK1` tenant backup into the tenant's schema (replaces `src/scripts/tenant-backup-restore.ts`;
  used by `mix reviewrelay.tenant_restore`).

  * The bundle is decrypted and parsed first; the master-key fingerprint must match this server (otherwise the
    stored secrets could not be decrypted after the restore).
  * Everything happens in one transaction: all rows of the tenant schema are replaced, then the login directory of
    the tenant is rebuilt from the restored users. An email that belongs to a user of another tenant aborts the
    restore (nothing is changed); users without email are skipped with a warning.
  """

  require Ash.Query
  alias ReviewRelay.Settings.TenantExport
  alias ReviewRelay.{Tenancy, UserError}

  @doc """
  Restores `bundle` into `tenant_id` (default: the tenant id stored in the backup). Options: `:tenant_id`,
  `:warn` (fun/1 for warnings), `:safety_dir` (before anything is replaced, the current tenant data is written there
  as an encrypted `RVBK1` safety copy with the same passphrase, like the `.pre-restore-*` copy of
  `tenant-backup-restore.ts`). Returns `{:ok, %{tenant_id, counts, warnings, safety_copy}}` or
  `{:error, %UserError{}}`.
  """
  def restore(bundle, passphrase, opts \\ []) do
    warn = Keyword.get(opts, :warn, fn _ -> :ok end)

    with {:ok, %{header: header, tables: tables}} <- TenantExport.open_bundle(bundle, passphrase),
         tenant_id = opts[:tenant_id] || header["tenantId"],
         {:ok, _tenant} <- tenant(tenant_id),
         :ok <- fingerprint(header),
         {:ok, safety_copy} <- safety_copy(tenant_id, passphrase, opts[:safety_dir]) do
      unless Tenancy.schema_exists?(tenant_id), do: Tenancy.create_schema!(tenant_id)

      ReviewRelay.Repo.transaction(
        fn ->
          with {:ok, counts} <- TenantExport.import_tables(tenant_id, tables, replace: true),
               {:ok, warnings} <- rebuild_login_directory(tenant_id) do
            Enum.each(warnings, warn)
            %{tenant_id: tenant_id, counts: counts, warnings: warnings, safety_copy: safety_copy}
          else
            {:error, error} -> ReviewRelay.Repo.rollback(error)
          end
        end,
        timeout: :infinity
      )
    end
  end

  defp safety_copy(_tenant_id, _passphrase, nil), do: {:ok, nil}

  defp safety_copy(tenant_id, passphrase, dir) do
    if Tenancy.schema_exists?(tenant_id) do
      with {:ok, bundle} <- TenantExport.encrypted_bundle(tenant_id, passphrase) do
        stamp = DateTime.utc_now() |> DateTime.to_iso8601() |> String.replace(~r/[:.]/, "-")
        path = Path.join(dir, "#{tenant_id}.pre-restore-#{stamp}.rvbk")
        write_private(path, bundle)
      end
    else
      {:ok, nil}
    end
  end

  @doc false
  # Writes a file only the server user can read (0600, directory 0700). Returns `{:ok, path}` or a `UserError`.
  # The path is built from the operator-configured data directory (release command), never from request input.
  def write_private(path, data) do
    with :ok <- :filelib.ensure_dir(path),
         :ok <- :file.change_mode(Path.dirname(path), 0o700),
         :ok <- :file.write_file(path, data, [:exclusive]),
         :ok <- :file.change_mode(path, 0o600) do
      {:ok, path}
    else
      {:error, reason} ->
        {:error,
         UserError.new(
           "Die Sicherheitskopie konnte nicht geschrieben werden (#{inspect(reason)}). Es wurde nichts geändert.",
           "The safety copy could not be written (#{inspect(reason)}). Nothing was changed."
         )}
    end
  end

  defp tenant(tenant_id) when is_binary(tenant_id) do
    case ReviewRelay.Tenants.get(tenant_id) do
      {:ok, %{} = tenant} ->
        {:ok, tenant}

      _ ->
        {:error,
         UserError.new(
           "Der Mandant #{tenant_id} existiert auf diesem Server nicht. Zuerst das Server-Recovery-Kit einspielen.",
           "Tenant #{tenant_id} does not exist on this server. Restore the server recovery kit first."
         )}
    end
  end

  defp tenant(_), do: {:error, UserError.new("Ungültige Mandanten-ID.", "Invalid tenant id.")}

  defp fingerprint(%{"encryptionKeyFingerprint" => fp}) do
    if fp == ReviewRelay.Crypto.key_fingerprint(),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Die Sicherung wurde mit einem anderen Verschlüsselungs-Key erstellt.",
           "The backup was created with a different encryption key."
         )}
  end

  defp fingerprint(_), do: {:error, UserError.new("Die Sicherung ist unvollständig.", "The backup is incomplete.")}

  defp rebuild_login_directory(tenant_id) do
    users = Ash.read!(ReviewRelay.Accounts.User, Tenancy.system_opts(tenant_id))

    ReviewRelay.Control.LoginDirectory
    |> Ash.Query.filter(tenant_id == ^tenant_id)
    |> Ash.bulk_destroy!(:destroy, %{}, actor: ReviewRelay.Actor.system(), strategy: [:atomic, :stream])

    Enum.reduce_while(users, {:ok, []}, fn user, {:ok, warnings} ->
      email = user.email && String.trim(to_string(user.email))

      if email in [nil, ""] do
        {:cont, {:ok, warnings ++ ["User #{user.username} has no email address and cannot sign in by email."]}}
      else
        case ReviewRelay.LoginDirectory.upsert(tenant_id, user.id, email, user.enabled) do
          {:ok, _} ->
            {:cont, {:ok, warnings}}

          {:error, :login_email_already_exists} ->
            {:halt,
             {:error,
              UserError.new(
                "Wiederherstellung abgebrochen: Die E-Mail-Adresse von #{user.username} gehört bereits einem Benutzer eines anderen Mandanten.",
                "Restore aborted: the email address of #{user.username} already belongs to a user of another tenant."
              )}}

          {:error, _} ->
            {:halt,
             {:error,
              UserError.new(
                "Das Login-Verzeichnis konnte nicht aktualisiert werden.",
                "The login directory could not be updated."
              )}}
        end
      end
    end)
  end
end
