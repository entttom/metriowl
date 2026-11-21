defmodule ReviewRelay.Repo.TenantMigrations.ProductAnalytics do
  @moduledoc """
  Product analytics (area `product_analytics`): app keys, settings, raw events, sessions, installations, feature
  definitions and the daily aggregates (`docs/PRODUCT_ANALYTICS.md`). New tables only; none has a counterpart in the
  SQLite schema of the Node.js version, so the SQLite import is not affected.

  Generated with `mix ash_postgres.generate_migrations --name product_analytics`.
  """

  use Ecto.Migration

  def up do
    create table(:pa_settings, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: "default", primary_key: true
      add :raw_retention_days, :bigint, null: false, default: 180
      add :aggregate_retention_days, :bigint, null: false, default: 0
      add :store_debug_events, :boolean, null: false, default: true
      add :daily_event_limit, :bigint, null: false, default: 1_000_000
      add :max_events_per_session, :bigint, null: false, default: 5000
      add :feature_state_max_age_days, :bigint, null: false, default: 30
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create constraint(:pa_settings, :pa_settings_raw_retention_check,
             check: """
               raw_retention_days BETWEEN 60 AND 730
             """
           )

    create constraint(:pa_settings, :pa_settings_aggregate_retention_check,
             check: """
               aggregate_retention_days = 0 OR aggregate_retention_days BETWEEN 365 AND 3650
             """
           )

    create table(:pa_app_keys, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_app_keys_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :key, :text, null: false
    end

    create unique_index(:pa_app_keys, [:key], name: "pa_app_keys_key_unique")

    alter table(:pa_app_keys, prefix: prefix()) do
      add :platform, :text, null: false
      add :label, :text
      add :status, :text, null: false, default: "active"
      add :telemetry_integration_id, :text
      add :replaced_by_id, :text
      add :created_by, :text
      add :expires_at, :utc_datetime_usec
      add :disabled_at, :utc_datetime_usec
      add :revoked_at, :utc_datetime_usec
      add :last_used_at, :utc_datetime_usec
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:pa_app_keys, ["app_id", "platform"], name: "pa_app_keys_app_idx")

    create table(:pa_retention_cohorts, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_retention_cohorts_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :cohort_day, :date, null: false
      add :platform, :text, null: false
    end

    create unique_index(:pa_retention_cohorts, [:app_id, :cohort_day, :platform], name: "pa_retention_cohorts_unique")

    alter table(:pa_retention_cohorts, prefix: prefix()) do
      add :size, :bigint, null: false, default: 0
      add :d1, :bigint, null: false, default: 0
      add :d7, :bigint, null: false, default: 0
      add :d30, :bigint, null: false, default: 0
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:pa_retention_cohorts, ["app_id", "cohort_day"], name: "pa_retention_cohorts_app_day_idx")

    create table(:pa_daily_rollups, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_daily_rollups_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :day, :date, null: false
      add :platform, :text, null: false
      add :app_version, :text, null: false
      add :os_name, :text, null: false
      add :is_debug, :boolean, null: false, default: false
    end

    create unique_index(:pa_daily_rollups, [:app_id, :day, :platform, :app_version, :os_name, :is_debug],
             name: "pa_daily_rollups_unique"
           )

    alter table(:pa_daily_rollups, prefix: prefix()) do
      add :events, :bigint, null: false, default: 0
      add :sessions, :bigint, null: false, default: 0
      add :active_installations, :bigint, null: false, default: 0
      add :new_installations, :bigint, null: false, default: 0
      add :events_with_installation, :bigint, null: false, default: 0
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:pa_daily_rollups, ["app_id", "day"], name: "pa_daily_rollups_app_day_idx")

    create table(:pa_daily_event_rollups, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_daily_event_rollups_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :day, :date, null: false
      add :event_name, :text, null: false
      add :platform, :text, null: false
      add :app_version, :text, null: false
      add :is_debug, :boolean, null: false, default: false
    end

    create unique_index(:pa_daily_event_rollups, [:app_id, :day, :event_name, :platform, :app_version, :is_debug],
             name: "pa_daily_event_rollups_unique"
           )

    alter table(:pa_daily_event_rollups, prefix: prefix()) do
      add :events, :bigint, null: false, default: 0
      add :sessions, :bigint, null: false, default: 0
      add :installations, :bigint, null: false, default: 0
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:pa_daily_event_rollups, ["app_id", "day"], name: "pa_daily_event_rollups_app_day_idx")

    create table(:pa_features, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_features_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          )

      add :key, :text, null: false
    end

    create unique_index(:pa_features, [:app_id, :key], name: "pa_features_unique", nulls_distinct: false)

    alter table(:pa_features, prefix: prefix()) do
      add :label, :text, null: false
      add :description, :text
      add :usage_events, {:array, :text}, null: false, default: []
      add :feature_request_id, :text
      add :position, :bigint, null: false, default: 0
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create table(:pa_sessions, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_sessions_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :session_id, :text, null: false
    end

    create unique_index(:pa_sessions, [:app_id, :session_id], name: "pa_sessions_unique")

    alter table(:pa_sessions, prefix: prefix()) do
      add :installation_id, :text
      add :platform, :text, null: false
      add :app_version, :text, null: false, default: ""
      add :os_name, :text, null: false, default: ""
      add :is_debug, :boolean, null: false, default: false
      add :started_at, :utc_datetime_usec, null: false
      add :last_event_at, :utc_datetime_usec, null: false
      add :event_count, :bigint, null: false, default: 0
    end

    create index(:pa_sessions, ["app_id", "started_at"], name: "pa_sessions_app_started_idx")

    create index(:pa_sessions, ["last_event_at"], name: "pa_sessions_last_event_idx")

    create table(:pa_installations, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_installations_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :installation_id, :text, null: false
    end

    create unique_index(:pa_installations, [:app_id, :installation_id], name: "pa_installations_unique")

    alter table(:pa_installations, prefix: prefix()) do
      add :platform, :text, null: false
      add :first_seen_at, :utc_datetime_usec, null: false
      add :last_seen_at, :utc_datetime_usec, null: false
      add :first_version, :text, null: false, default: ""
      add :current_version, :text, null: false, default: ""
      add :current_build, :text, null: false, default: ""
      add :os_name, :text, null: false, default: ""
      add :os_version, :text, null: false, default: ""
      add :is_debug, :boolean, null: false, default: false
      add :feature_state, :map, null: false, default: fragment("'{}'::jsonb")
      add :feature_state_at, :utc_datetime_usec
    end

    create index(:pa_installations, ["app_id", "first_seen_at"], name: "pa_installations_app_first_seen_idx")

    create index(:pa_installations, ["app_id", "last_seen_at"], name: "pa_installations_app_last_seen_idx")

    create table(:pa_events, primary_key: false, prefix: prefix()) do
      add :id, :bigserial, null: false, primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_events_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :key_id, :text
      add :platform, :text, null: false
      add :event_name, :text, null: false
      add :event_at, :utc_datetime_usec, null: false
      add :day, :date, null: false
      add :received_at, :utc_datetime_usec, null: false
      add :session_id, :text, null: false
      add :installation_id, :text
      add :is_debug, :boolean, null: false, default: false
      add :app_version, :text, null: false, default: ""
      add :app_build, :text, null: false, default: ""
      add :os_name, :text, null: false, default: ""
      add :os_version, :text, null: false, default: ""
      add :locale, :text, null: false, default: ""
      add :device_model, :text, null: false, default: ""
      add :sdk_version, :text, null: false, default: ""
      add :props, :map, null: false, default: fragment("'{}'::jsonb")
    end

    create index(:pa_events, ["app_id", "day"], name: "pa_events_app_day_idx")

    create index(:pa_events, ["app_id", "event_name", "day"], name: "pa_events_app_name_day_idx")

    create index(:pa_events, ["app_id", "session_id"], name: "pa_events_app_session_idx")

    create index(:pa_events, ["app_id", "installation_id", "day"],
             name: "pa_events_app_installation_idx",
             where: "installation_id IS NOT NULL"
           )

    create index(:pa_events, ["day"], name: "pa_events_day_idx")

    create table(:pa_feature_daily, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "pa_feature_daily_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :day, :date, null: false
      add :feature_key, :text, null: false
      add :app_version, :text, null: false
    end

    create unique_index(:pa_feature_daily, [:app_id, :day, :feature_key, :app_version], name: "pa_feature_daily_unique")

    alter table(:pa_feature_daily, prefix: prefix()) do
      add :reporting, :bigint, null: false, default: 0
      add :enabled, :bigint, null: false, default: 0
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:pa_feature_daily, ["app_id", "day"], name: "pa_feature_daily_app_day_idx")
  end

  def down do
    drop_if_exists index(:pa_feature_daily, ["app_id", "day"], name: "pa_feature_daily_app_day_idx")

    drop constraint(:pa_feature_daily, "pa_feature_daily_app_id_fkey")

    alter table(:pa_feature_daily, prefix: prefix()) do
      remove :updated_at
      remove :enabled
      remove :reporting
    end

    drop_if_exists unique_index(:pa_feature_daily, [:app_id, :day, :feature_key, :app_version],
                     name: "pa_feature_daily_unique"
                   )

    drop table(:pa_feature_daily, prefix: prefix())

    drop_if_exists index(:pa_events, ["day"], name: "pa_events_day_idx")

    drop_if_exists index(:pa_events, ["app_id", "installation_id", "day"], name: "pa_events_app_installation_idx")

    drop_if_exists index(:pa_events, ["app_id", "session_id"], name: "pa_events_app_session_idx")

    drop_if_exists index(:pa_events, ["app_id", "event_name", "day"], name: "pa_events_app_name_day_idx")

    drop_if_exists index(:pa_events, ["app_id", "day"], name: "pa_events_app_day_idx")

    drop constraint(:pa_events, "pa_events_app_id_fkey")

    drop table(:pa_events, prefix: prefix())

    drop_if_exists index(:pa_installations, ["app_id", "last_seen_at"], name: "pa_installations_app_last_seen_idx")

    drop_if_exists index(:pa_installations, ["app_id", "first_seen_at"], name: "pa_installations_app_first_seen_idx")

    drop constraint(:pa_installations, "pa_installations_app_id_fkey")

    alter table(:pa_installations, prefix: prefix()) do
      remove :feature_state_at
      remove :feature_state
      remove :is_debug
      remove :os_version
      remove :os_name
      remove :current_build
      remove :current_version
      remove :first_version
      remove :last_seen_at
      remove :first_seen_at
      remove :platform
    end

    drop_if_exists unique_index(:pa_installations, [:app_id, :installation_id], name: "pa_installations_unique")

    drop table(:pa_installations, prefix: prefix())

    drop_if_exists index(:pa_sessions, ["last_event_at"], name: "pa_sessions_last_event_idx")

    drop_if_exists index(:pa_sessions, ["app_id", "started_at"], name: "pa_sessions_app_started_idx")

    drop constraint(:pa_sessions, "pa_sessions_app_id_fkey")

    alter table(:pa_sessions, prefix: prefix()) do
      remove :event_count
      remove :last_event_at
      remove :started_at
      remove :is_debug
      remove :os_name
      remove :app_version
      remove :platform
      remove :installation_id
    end

    drop_if_exists unique_index(:pa_sessions, [:app_id, :session_id], name: "pa_sessions_unique")

    drop table(:pa_sessions, prefix: prefix())

    drop constraint(:pa_features, "pa_features_app_id_fkey")

    alter table(:pa_features, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :position
      remove :feature_request_id
      remove :usage_events
      remove :description
      remove :label
    end

    drop_if_exists unique_index(:pa_features, [:app_id, :key], name: "pa_features_unique")

    drop table(:pa_features, prefix: prefix())

    drop_if_exists index(:pa_daily_event_rollups, ["app_id", "day"], name: "pa_daily_event_rollups_app_day_idx")

    drop constraint(:pa_daily_event_rollups, "pa_daily_event_rollups_app_id_fkey")

    alter table(:pa_daily_event_rollups, prefix: prefix()) do
      remove :updated_at
      remove :installations
      remove :sessions
      remove :events
    end

    drop_if_exists unique_index(
                     :pa_daily_event_rollups,
                     [:app_id, :day, :event_name, :platform, :app_version, :is_debug],
                     name: "pa_daily_event_rollups_unique"
                   )

    drop table(:pa_daily_event_rollups, prefix: prefix())

    drop_if_exists index(:pa_daily_rollups, ["app_id", "day"], name: "pa_daily_rollups_app_day_idx")

    drop constraint(:pa_daily_rollups, "pa_daily_rollups_app_id_fkey")

    alter table(:pa_daily_rollups, prefix: prefix()) do
      remove :updated_at
      remove :events_with_installation
      remove :new_installations
      remove :active_installations
      remove :sessions
      remove :events
    end

    drop_if_exists unique_index(:pa_daily_rollups, [:app_id, :day, :platform, :app_version, :os_name, :is_debug],
                     name: "pa_daily_rollups_unique"
                   )

    drop table(:pa_daily_rollups, prefix: prefix())

    drop_if_exists index(:pa_retention_cohorts, ["app_id", "cohort_day"], name: "pa_retention_cohorts_app_day_idx")

    drop constraint(:pa_retention_cohorts, "pa_retention_cohorts_app_id_fkey")

    alter table(:pa_retention_cohorts, prefix: prefix()) do
      remove :updated_at
      remove :d30
      remove :d7
      remove :d1
      remove :size
    end

    drop_if_exists unique_index(:pa_retention_cohorts, [:app_id, :cohort_day, :platform],
                     name: "pa_retention_cohorts_unique"
                   )

    drop table(:pa_retention_cohorts, prefix: prefix())

    drop_if_exists index(:pa_app_keys, ["app_id", "platform"], name: "pa_app_keys_app_idx")

    drop constraint(:pa_app_keys, "pa_app_keys_app_id_fkey")

    alter table(:pa_app_keys, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :last_used_at
      remove :revoked_at
      remove :disabled_at
      remove :expires_at
      remove :created_by
      remove :replaced_by_id
      remove :telemetry_integration_id
      remove :status
      remove :label
      remove :platform
    end

    drop_if_exists unique_index(:pa_app_keys, [:key], name: "pa_app_keys_key_unique")

    drop table(:pa_app_keys, prefix: prefix())

    drop_if_exists constraint(:pa_settings, :pa_settings_aggregate_retention_check)

    drop_if_exists constraint(:pa_settings, :pa_settings_raw_retention_check)

    drop table(:pa_settings, prefix: prefix())
  end
end
