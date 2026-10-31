defmodule Mix.Tasks.ReviewRelay.TenantRestore do
  @shortdoc "Restores an encrypted tenant backup (RVBK1)"
  @moduledoc """
  Restores an encrypted tenant backup (`.rvbk`, format `RVBK1`) into the tenant's schema.

      mix reviewrelay.tenant_restore --file backup.rvbk --confirm-restore [--tenant <tenant-id>]

  The passphrase is read from `REVIEWRELAY_BACKUP_PASSPHRASE` (never from the command line, so it does not end up in
  the shell history). The restore replaces every row of the tenant schema and rebuilds the tenant's login
  directory in one transaction; it aborts without changes if an email belongs to a user of another tenant or the
  backup was created with a different encryption key. Stop the workers of the tenant first (disable the tenant).
  """
  use Mix.Task

  @switches [file: :string, tenant: :string, confirm_restore: :boolean]

  @impl true
  def run(argv) do
    {opts, _, _} = OptionParser.parse(argv, strict: @switches)
    file = opts[:file] || Mix.raise("--file is required")
    unless opts[:confirm_restore], do: Mix.raise("Add --confirm-restore: the restore replaces all data of the tenant.")

    passphrase =
      System.get_env("REVIEWRELAY_BACKUP_PASSPHRASE") || Mix.raise("REVIEWRELAY_BACKUP_PASSPHRASE is not set")

    Mix.Task.run("app.start")

    bundle =
      case :file.read_file(file) do
        {:ok, data} -> data
        {:error, reason} -> Mix.raise("Cannot read #{file}: #{inspect(reason)}")
      end

    case ReviewRelay.Settings.TenantRestore.restore(bundle, passphrase,
           tenant_id: opts[:tenant],
           warn: &Mix.shell().info("warning: " <> &1)
         ) do
      {:ok, %{tenant_id: tenant_id, counts: counts}} ->
        rows = counts |> Map.values() |> Enum.sum()
        Mix.shell().info("Restored tenant #{tenant_id}: #{map_size(counts)} tables, #{rows} rows.")

      {:error, %ReviewRelay.UserError{en: message}} ->
        Mix.raise(message)

      {:error, other} ->
        Mix.raise("Restore failed: #{inspect(other)}")
    end
  end
end
