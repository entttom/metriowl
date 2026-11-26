defmodule ReviewRelay.Repo.TenantMigrations.SalesEarnings do
  @moduledoc """
  Earnings views (`docs/SALES_DASHBOARDS_CONCEPT.md`): the team's monthly earnings goals (`sales_goals`), the target
  currency of converted amounts per team and user (`sales_preferences`), and the scope (`sales` or `home`) plus the
  "default for new members" flag of saved dashboards. New tables and columns without a counterpart in the SQLite schema
  of the Node.js version, so the SQLite import is not affected.

  Generated with `mix ash_postgres.generate_migrations --name sales_earnings`.
  """

  use Ecto.Migration

  def up do
    create table(:sales_goals, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "sales_goals_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          )

      add :month, :text, null: false
    end

    create unique_index(:sales_goals, [:app_id, :month], name: "sales_goals_unique", nulls_distinct: false)

    alter table(:sales_goals, prefix: prefix()) do
      add :amount, :decimal, precision: 18, scale: 4
      add :currency, :text, null: false
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create table(:sales_preferences, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()"), primary_key: true

      add :user_id,
          references(:users,
            column: :id,
            name: "sales_preferences_user_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          )
    end

    create unique_index(:sales_preferences, [:user_id], name: "sales_preferences_user", nulls_distinct: false)

    alter table(:sales_preferences, prefix: prefix()) do
      add :target_currency, :text, null: false
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    alter table(:sales_dashboards, prefix: prefix()) do
      add :scope, :text, null: false, default: "sales"
      add :default_template, :boolean, null: false, default: false
    end

    create index(:sales_dashboards, ["scope", "user_id"], name: "sales_dashboards_scope_idx")
  end

  def down do
    drop_if_exists index(:sales_dashboards, ["scope", "user_id"], name: "sales_dashboards_scope_idx")

    alter table(:sales_dashboards, prefix: prefix()) do
      remove :default_template
      remove :scope
    end

    drop constraint(:sales_preferences, "sales_preferences_user_id_fkey")

    alter table(:sales_preferences, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :target_currency
    end

    drop_if_exists unique_index(:sales_preferences, [:user_id], name: "sales_preferences_user")

    drop table(:sales_preferences, prefix: prefix())

    drop constraint(:sales_goals, "sales_goals_app_id_fkey")

    alter table(:sales_goals, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :currency
      remove :amount
    end

    drop_if_exists unique_index(:sales_goals, [:app_id, :month], name: "sales_goals_unique")

    drop table(:sales_goals, prefix: prefix())
  end
end
