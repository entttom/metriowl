defmodule Mix.Tasks.Reviewrelay.ImportSqlite do
  @shortdoc "Imports the SQLite data directory of the Node.js version into PostgreSQL"
  @moduledoc """
  Imports the data of the Node.js version (control database, one SQLite file per tenant) into PostgreSQL.

      mix reviewrelay.import_sqlite --data-dir /path/to/node/data [--source-key <64 hex>]

  The master key of the Node.js installation is read from the data directory (`*encryption.key`), from
  `--source-key` or from `REVIEWRELAY_IMPORT_SOURCE_KEY` (prefer the variable: command-line arguments are visible
  in the process list). Secrets are re-encrypted with the current `APP_ENCRYPTION_KEY`.

  Run the migrations first and stop ReviewRelay while importing. The import is idempotent (a second run inserts
  nothing) and compares the row count of every table at the end; the task fails on any difference.
  In a release use `bin/import-sqlite` (`ReviewRelay.Release.import_sqlite/1`). Details: `ReviewRelay.SQLiteImport`.
  """
  use Mix.Task

  @impl true
  def run(argv) do
    # Only the configuration and the repository are needed: no endpoint, scheduler or Oban during the import.
    Mix.Task.run("app.config")

    case ReviewRelay.Release.import_sqlite(argv) do
      :ok -> :ok
      {:error, message} -> Mix.raise(message)
    end
  end
end
