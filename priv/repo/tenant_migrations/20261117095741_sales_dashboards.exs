defmodule ReviewRelay.Repo.TenantMigrations.SalesDashboards do
  @moduledoc """
  Saved dashboards of `/sales` (`ReviewRelay.Sales.SalesDashboard`): personal dashboards (`user_id` set) and team
  templates (`user_id` NULL) with their filters and block layout as JSON text. A new table without a counterpart in
  the SQLite schema of the Node.js version, so the SQLite import is not affected.

  Generated with `mix ash_postgres.generate_migrations --name sales_dashboards`.
  """

  use Ecto.Migration

  def up do
    create table(:sales_dashboards, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()"), primary_key: true

      add :user_id,
          references(:users,
            column: :id,
            name: "sales_dashboards_user_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          )

      add :name, :text, null: false
      add :position, :bigint, null: false, default: 0
      add :filters_json, :text, null: false, default: "{}"
      add :layout_json, :text, null: false, default: "[]"
      add :last_used_at, :utc_datetime_usec
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:sales_dashboards, ["user_id", "position"], name: "sales_dashboards_user_idx")
  end

  def down do
    drop_if_exists index(:sales_dashboards, ["user_id", "position"], name: "sales_dashboards_user_idx")

    drop constraint(:sales_dashboards, "sales_dashboards_user_id_fkey")

    drop table(:sales_dashboards, prefix: prefix())
  end
end
