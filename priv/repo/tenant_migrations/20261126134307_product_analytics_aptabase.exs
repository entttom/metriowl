defmodule MetriOwl.Repo.TenantMigrations.ProductAnalyticsAptabase do
  @moduledoc """
  Product analytics, Aptabase feature parity: error reports (`pa_errors`), daily user hash salts (`pa_daily_salts`),
  rejection statistics (`pa_rejections_daily`), personal dashboard layouts (`pa_dashboard_layouts`); geo, browser and
  user hash columns on events and sessions, `users` on the daily rollups, new settings (geo, user hash, debug
  retention, error quota).

  Generated with `mix ash_postgres.generate_migrations --name product_analytics_aptabase`.
  """

  use Ecto.Migration

  def up do
    alter table(:pa_settings, prefix: prefix()) do
      add :geo_enabled, :boolean, null: false, default: false
      add :user_hash_enabled, :boolean, null: false, default: true
      add :debug_raw_retention_days, :bigint, null: false, default: 0
      add :max_errors_per_day, :bigint, null: false, default: 10000
    end

    create table(:pa_daily_salts, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_daily_salts_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :day, :date, null: false
    end

    create unique_index(:pa_daily_salts, [:app_id, :day], name: "pa_daily_salts_unique")

    alter table(:pa_daily_salts, prefix: prefix()) do
      add :salt, :binary, null: false
    end

    create table(:pa_dashboard_layouts, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true
      add :user_id, :text, null: false
      add :scope, :text, null: false, default: "overview"
      add :layout_json, :text, null: false, default: "[]"
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create unique_index(:pa_dashboard_layouts, [:user_id, :scope], name: "pa_dashboard_layouts_unique")

    alter table(:pa_daily_rollups, prefix: prefix()) do
      add :users, :bigint, null: false, default: 0
    end

    create table(:pa_rejections_daily, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true
      add :day, :date, null: false
      add :key_id, :text, null: false
      add :reason, :text, null: false
      add :count, :bigint, null: false, default: 0
    end

    create unique_index(:pa_rejections_daily, [:day, :key_id, :reason], name: "pa_rejections_daily_unique")

    alter table(:pa_daily_event_rollups, prefix: prefix()) do
      add :users, :bigint, null: false, default: 0
    end

    alter table(:pa_sessions, prefix: prefix()) do
      add :os_version, :text, null: false, default: ""
      add :device_model, :text, null: false, default: ""
      add :country_code, :text, null: false, default: ""
      add :region_name, :text, null: false, default: ""
      add :engine_name, :text, null: false, default: ""
      add :user_hash, :text
    end

    alter table(:pa_events, prefix: prefix()) do
      add :country_code, :text, null: false, default: ""
      add :region_name, :text, null: false, default: ""
      add :engine_name, :text, null: false, default: ""
      add :engine_version, :text, null: false, default: ""
      add :user_hash, :text
    end

    create table(:pa_errors, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_errors_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :key_id, :text
      add :occurred_at, :utc_datetime_usec, null: false
      add :received_at, :utc_datetime_usec, null: false
      add :day, :date, null: false
      add :error_type, :text, null: false
      add :message, :text, null: false
      add :stack_trace, :text, null: false, default: ""
      add :fingerprint, :text, null: false
      add :severity, :text, null: false, default: ""
      add :kind, :text, null: false, default: ""
      add :platform, :text, null: false, default: ""
      add :os_name, :text, null: false, default: ""
      add :os_version, :text, null: false, default: ""
      add :app_version, :text, null: false, default: ""
      add :app_build, :text, null: false, default: ""
      add :sdk_version, :text, null: false, default: ""
      add :session_id, :text, null: false, default: ""
      add :country_code, :text, null: false, default: ""
      add :is_debug, :boolean, null: false, default: false
    end

    create index(:pa_errors, ["app_id", "day"], name: "pa_errors_app_day_idx")

    create index(:pa_errors, ["app_id", "fingerprint", "day"], name: "pa_errors_app_fingerprint_idx")

    create index(:pa_errors, ["app_id", "session_id"], name: "pa_errors_app_session_idx")

    create index(:pa_errors, ["day"], name: "pa_errors_day_idx")
  end

  def down do
    drop_if_exists index(:pa_errors, ["day"], name: "pa_errors_day_idx")

    drop_if_exists index(:pa_errors, ["app_id", "session_id"], name: "pa_errors_app_session_idx")

    drop_if_exists index(:pa_errors, ["app_id", "fingerprint", "day"], name: "pa_errors_app_fingerprint_idx")

    drop_if_exists index(:pa_errors, ["app_id", "day"], name: "pa_errors_app_day_idx")

    drop constraint(:pa_errors, "pa_errors_app_id_fkey")

    drop table(:pa_errors, prefix: prefix())

    alter table(:pa_events, prefix: prefix()) do
      remove :user_hash
      remove :engine_version
      remove :engine_name
      remove :region_name
      remove :country_code
    end

    alter table(:pa_sessions, prefix: prefix()) do
      remove :user_hash
      remove :engine_name
      remove :region_name
      remove :country_code
      remove :device_model
      remove :os_version
    end

    alter table(:pa_daily_event_rollups, prefix: prefix()) do
      remove :users
    end

    drop_if_exists unique_index(:pa_rejections_daily, [:day, :key_id, :reason], name: "pa_rejections_daily_unique")

    drop table(:pa_rejections_daily, prefix: prefix())

    alter table(:pa_daily_rollups, prefix: prefix()) do
      remove :users
    end

    drop_if_exists unique_index(:pa_dashboard_layouts, [:user_id, :scope], name: "pa_dashboard_layouts_unique")

    drop table(:pa_dashboard_layouts, prefix: prefix())

    drop constraint(:pa_daily_salts, "pa_daily_salts_app_id_fkey")

    alter table(:pa_daily_salts, prefix: prefix()) do
      remove :salt
    end

    drop_if_exists unique_index(:pa_daily_salts, [:app_id, :day], name: "pa_daily_salts_unique")

    drop table(:pa_daily_salts, prefix: prefix())

    alter table(:pa_settings, prefix: prefix()) do
      remove :max_errors_per_day
      remove :debug_raw_retention_days
      remove :user_hash_enabled
      remove :geo_enabled
    end
  end
end
