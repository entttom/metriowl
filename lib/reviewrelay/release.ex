defmodule ReviewRelay.Release do
  @moduledoc """
  Release tasks, run with `bin/reviewrelay eval` (wrapped by the scripts in `rel/overlays/bin/`):

  * `migrate/0` – migrates the public schema and every tenant schema (the Docker entrypoint runs it before start)
  * `restore_server/2` – `bin/restore-server <kit.rvsrk> --confirm-restore` (port of `server-recovery-restore.ts`)
  * `restore_tenant/2` – `bin/restore-tenant <backup.rvbk> --confirm-restore [--tenant <id>]`
    (port of `tenant-backup-restore.ts`)
  * `import_sqlite/2` – `bin/import-sqlite --data-dir <path> [--source-key <hex>]`: imports the SQLite data
    directory of the Node.js version (`ReviewRelay.SQLiteImport`, also `mix reviewrelay.import_sqlite`)
  * `check/0` – `bin/db-check` (port of `db-check.ts`): migration status of every schema and login-directory
    consistency; the script exits with 1 when something is wrong

  Restores read the passphrase from `REVIEWRELAY_RECOVERY_PASSPHRASE` / `REVIEWRELAY_BACKUP_PASSPHRASE` (never from
  the command line), need `--confirm-restore` and must run while ReviewRelay is stopped: only the repository is
  started, never the endpoint, the scheduler or Oban. Before anything is replaced an encrypted safety copy of the
  current data is written next to the data directory (`<data dir>/restore-safety/`).
  """
  @app :reviewrelay

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))

      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn repo ->
          for prefix <- repo.all_tenants() do
            Ecto.Migrator.run(repo, tenant_migrations_path(repo), :up, all: true, prefix: prefix)
          end
        end)
    end

    :ok
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Restores a server recovery kit (`argv`: `[path, "--confirm-restore"]`). Prints the result and returns `:ok` or
  `{:error, message}`. See `ReviewRelay.Settings.ServerRecovery.restore/3`.
  """
  def restore_server(argv, opts \\ []) when is_list(argv) do
    result =
      with {:ok, path, _flags} <- parse(argv, "restore-server <kit.rvsrk> --confirm-restore"),
           {:ok, passphrase} <- passphrase("REVIEWRELAY_RECOVERY_PASSPHRASE", opts),
           {:ok, kit} <- read(path) do
        opts
        |> run(fn ->
          ReviewRelay.Settings.ServerRecovery.restore(kit, passphrase,
            data_dir: data_dir(opts),
            safety_dir: safety_dir(opts)
          )
        end)
        |> report_server(opts)
      end

    finish(result, opts)
  end

  defp report_server({:ok, result}, opts) do
    if result.safety_copy, do: say(opts, "Existing control data copied to #{result.safety_copy}")

    if result.session_env_managed?,
      do:
        say(
          opts,
          "SESSION_SECRET is environment-managed. Rotate it in the deployment configuration before restarting ReviewRelay."
        )

    key = if result.key_installed?, do: "The encryption key was installed. ", else: ""

    say(
      opts,
      "Server recovery restored from kit created #{result.created_at} (#{map_size(result.counts)} control tables). " <>
        key <> "Restore the tenant backups next (bin/restore-tenant), then start ReviewRelay and run bin/db-check."
    )

    :ok
  end

  defp report_server(error, _opts), do: failed(error)

  @doc """
  Restores a tenant backup (`argv`: `[path, "--confirm-restore"]`, optional `"--tenant", id`). Prints the result and
  returns `:ok` or `{:error, message}`. See `ReviewRelay.Settings.TenantRestore.restore/3`.
  """
  def restore_tenant(argv, opts \\ []) when is_list(argv) do
    result =
      with {:ok, path, flags} <- parse(argv, "restore-tenant <backup.rvbk> --confirm-restore [--tenant <tenant-id>]"),
           {:ok, passphrase} <- passphrase("REVIEWRELAY_BACKUP_PASSPHRASE", opts),
           {:ok, bundle} <- read(path) do
        opts
        |> run(fn ->
          ReviewRelay.Settings.TenantRestore.restore(bundle, passphrase,
            tenant_id: flags[:tenant],
            safety_dir: safety_dir(opts),
            warn: &say(opts, "Warning: " <> &1)
          )
        end)
        |> report_tenant(opts)
      end

    finish(result, opts)
  end

  defp report_tenant({:ok, result}, opts) do
    if result.safety_copy, do: say(opts, "Existing tenant data copied to #{result.safety_copy}")
    rows = result.counts |> Map.values() |> Enum.sum()

    say(
      opts,
      "Tenant #{result.tenant_id} restored (#{map_size(result.counts)} tables, #{rows} rows). " <>
        "Login directory rebuilt. Run bin/db-check before starting production traffic."
    )

    :ok
  end

  defp report_tenant(error, _opts), do: failed(error)

  @doc """
  Imports the SQLite data directory of the Node.js version (`argv`: `["--data-dir", path]`, optional
  `"--source-key", hex`; the key may also come from `REVIEWRELAY_IMPORT_SOURCE_KEY` or the data directory's
  `*encryption.key`). Prints the per-table row counts and returns `:ok` or `{:error, message}`. Idempotent; run the
  migrations first and keep ReviewRelay stopped. See `ReviewRelay.SQLiteImport`.
  """
  def import_sqlite(argv, opts \\ []) when is_list(argv) do
    usage = "Usage: import-sqlite --data-dir <path> [--source-key <64 hex characters>]"

    result =
      with {flags, [], []} <- OptionParser.parse(argv, strict: [data_dir: :string, source_key: :string]),
           data_dir when is_binary(data_dir) <- flags[:data_dir] do
        key = flags[:source_key] || System.get_env(ReviewRelay.SQLiteImport.key_env())
        # The import prints its own progress and counts; migration and query logs would bury them.
        level = Logger.level()
        Logger.configure(level: :warning)

        try do
          opts
          |> run(fn ->
            ReviewRelay.SQLiteImport.run(
              data_dir: data_dir,
              source_key: key,
              log: &say(opts, &1),
              warn: &say(opts, "Warning: " <> &1)
            )
          end)
          |> report_import(opts)
        after
          Logger.configure(level: level)
        end
      else
        _ -> {:error, usage}
      end

    finish(result, opts)
  end

  defp report_import({:ok, report}, opts) do
    rows = report.inserted |> Map.values() |> Enum.sum()

    say(
      opts,
      "Import finished: #{length(report.tenants)} tenant(s), #{length(report.counts)} tables, all row counts match " <>
        "(#{rows} rows inserted in this run). Start ReviewRelay and run bin/db-check."
    )

    :ok
  end

  defp report_import({:error, message}, _opts), do: {:error, message}

  @doc """
  Database check (`bin/db-check`): prints one JSON report per scope and returns `true` when everything is
  consistent (the script exits with 1 otherwise). See `ReviewRelay.Settings.DbCheck`.
  """
  def check(opts \\ []) do
    {ok?, reports} = run(opts, &ReviewRelay.Settings.DbCheck.run/0)
    Enum.each(reports, &say(opts, Jason.encode!(&1, pretty: true)))
    ok?
  end

  @doc """
  Entry point of the overlay scripts: reads the script arguments from `REVIEWRELAY_RELEASE_ARGV` (one per line, set
  by the script) and stops the VM with exit status 0 or 1.
  """
  def cli(command) when command in [:restore_server, :restore_tenant, :import_sqlite, :check] do
    argv = (System.get_env("REVIEWRELAY_RELEASE_ARGV") || "") |> String.split("\n", trim: true)

    ok? =
      case command do
        :restore_server -> restore_server(argv) == :ok
        :restore_tenant -> restore_tenant(argv) == :ok
        :import_sqlite -> import_sqlite(argv) == :ok
        :check -> check()
      end

    System.halt(if ok?, do: 0, else: 1)
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp parse(argv, usage) do
    {flags, args, invalid} = OptionParser.parse(argv, strict: [confirm_restore: :boolean, tenant: :string])

    cond do
      invalid != [] or length(args) != 1 ->
        {:error, "Usage: #{usage}"}

      flags[:confirm_restore] != true ->
        {:error, "Refusing restore without --confirm-restore. Stop ReviewRelay before running this command."}

      true ->
        {:ok, hd(args), flags}
    end
  end

  defp passphrase(env, opts) do
    case Keyword.get_lazy(opts, :passphrase, fn -> System.get_env(env) end) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, "#{env} is not set (the passphrase is never read from the command line)."}
    end
  end

  defp read(path) do
    # operator-given path of a backup file (release command argument)
    case :file.read_file(path) do
      {:ok, data} -> {:ok, data}
      {:error, reason} -> {:error, "Cannot read #{path}: #{:file.format_error(reason)}"}
    end
  end

  # Tests run inside the started application (sandbox); a release starts only the repository.
  defp run(opts, fun) do
    if opts[:started] do
      fun.()
    else
      load_app()
      {:ok, _} = Application.ensure_all_started([:crypto, :ssl, :postgrex, :ecto_sql, :ash_postgres])
      [repo | _] = repos()
      {:ok, result, _} = Ecto.Migrator.with_repo(repo, fn _repo -> fun.() end)
      result
    end
  end

  defp failed({:error, %ReviewRelay.UserError{en: message}}), do: {:error, message}
  defp failed({:error, message}) when is_binary(message), do: {:error, message}
  defp failed(other), do: {:error, "Restore failed: #{inspect(other)}"}

  defp finish(:ok, _opts), do: :ok

  defp finish({:error, message}, opts) do
    (opts[:log] || (&IO.puts(:stderr, &1))).(message)
    {:error, message}
  end

  defp say(opts, message), do: (opts[:log] || (&IO.puts/1)).(message)

  defp data_dir(opts), do: opts[:data_dir] || Application.get_env(@app, :data_dir)

  defp safety_dir(opts), do: opts[:safety_dir] || Path.join(data_dir(opts) || ".", "restore-safety")

  defp tenant_migrations_path(repo) do
    priv = :code.priv_dir(@app) |> to_string()
    _ = repo
    Path.join([priv, "repo", "tenant_migrations"])
  end

  defp repos, do: Application.fetch_env!(@app, :ecto_repos)

  defp load_app do
    Application.ensure_all_started(:ssl)
    Application.load(@app)
  end
end
