defmodule ReviewRelay.Repo.Migrations.ProductAnalytics do
  @moduledoc """
  Server-wide directory of product analytics app keys (`pa_key_directory`: sha256 of the key → tenant, key row), used
  by the Aptabase-compatible ingestion endpoint to find the tenant of an `App-Key`. New table only.

  Generated with `mix ash_postgres.generate_migrations --name product_analytics`.
  """

  use Ecto.Migration

  def up do
    create table(:pa_key_directory, primary_key: false) do
      add :key_hash, :text, null: false, primary_key: true

      add :tenant_id,
          references(:tenants,
            column: :id,
            name: "pa_key_directory_tenant_id_fkey",
            type: :text,
            prefix: "public",
            on_delete: :delete_all
          ),
          null: false

      add :key_id, :text, null: false

      add :created_at, :utc_datetime_usec,
        null: false,
        default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:pa_key_directory, [:tenant_id])
  end

  def down do
    drop_if_exists index(:pa_key_directory, [:tenant_id])

    drop constraint(:pa_key_directory, "pa_key_directory_tenant_id_fkey")

    drop table(:pa_key_directory)
  end
end
