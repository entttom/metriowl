defmodule ReviewRelay.Repo.TenantMigrations.ProductAnalyticsFlags do
  @moduledoc """
  Product analytics feature flags (`pa_feature_flags`, `ReviewRelay.ProductAnalytics.FeatureFlag`): key/value per app
  and environment, read at `GET /api/v0/feature-flags`. New table only; not part of the SQLite import.

  Generated with `mix ash_postgres.generate_migrations --name product_analytics_flags`.
  """

  use Ecto.Migration

  def up do
    create table(:pa_feature_flags, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_feature_flags_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :key, :text, null: false
      add :value, :text, null: false, default: ""
      add :environment, :text, null: false, default: ""
    end

    create unique_index(:pa_feature_flags, [:app_id, :key, :environment], name: "pa_feature_flags_unique")

    alter table(:pa_feature_flags, prefix: prefix()) do
      add :description, :text
      add :enabled, :boolean, null: false, default: true
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end
  end

  def down do
    drop constraint(:pa_feature_flags, "pa_feature_flags_app_id_fkey")

    alter table(:pa_feature_flags, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :enabled
      remove :description
    end

    drop_if_exists unique_index(:pa_feature_flags, [:app_id, :key, :environment], name: "pa_feature_flags_unique")

    drop table(:pa_feature_flags, prefix: prefix())
  end
end
