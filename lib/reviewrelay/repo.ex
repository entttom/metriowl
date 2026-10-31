defmodule ReviewRelay.Repo do
  use AshPostgres.Repo,
    otp_app: :reviewrelay

  @impl true
  def installed_extensions do
    ["ash-functions", "citext"]
  end

  # Don't open unnecessary transactions
  # will default to `false` in 4.0
  @impl true
  def prefer_transaction? do
    false
  end

  @impl true
  def min_pg_version do
    %Version{major: 17, minor: 0, patch: 0}
  end

  @doc "All tenant schemas (used by `mix ash_postgres.migrate --tenants`)."
  @impl true
  def all_tenants do
    %{rows: rows} =
      query!(
        "SELECT schema_name FROM information_schema.schemata WHERE schema_name LIKE 'tenant\\_%' ORDER BY schema_name"
      )

    Enum.map(rows, fn [name] -> name end)
  end
end
