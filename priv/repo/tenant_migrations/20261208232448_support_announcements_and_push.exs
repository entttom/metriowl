defmodule MetriOwl.Repo.TenantMigrations.SupportAnnouncementsAndPush do
  @moduledoc """
  Area `support`, groups 7 and 8 (announcements, push to app users): `support_announcements`,
  `support_announcement_receipts`, `support_push_credentials`, `support_push_tokens` with indexes, identities and check
  constraints. No existing table is changed. Rollback drops the new tables.

  Generated with `mix ash.codegen support_announcements_and_push`.
  """

  use Ecto.Migration

  def up do
    create table(:support_push_tokens, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "support_push_tokens_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :installation_ref,
          references(:support_installations,
            column: :id,
            name: "support_push_tokens_installation_ref_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false
    end

    create unique_index(:support_push_tokens, [:installation_ref], name: "support_push_tokens_unique")

    alter table(:support_push_tokens, prefix: prefix()) do
      add :provider, :text, null: false
      add :environment, :text, null: false, default: "production"
      add :token_encrypted, :text, null: false
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create constraint(:support_push_tokens, :support_push_tokens_provider_check,
             check: """
               provider IN('apns','fcm')
             """
           )

    create constraint(:support_push_tokens, :support_push_tokens_environment_check,
             check: """
               environment IN('production','sandbox')
             """
           )

    create index(:support_push_tokens, ["app_id", "provider"], name: "support_push_tokens_app_idx")

    create table(:support_announcements, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "support_announcements_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :status, :text, null: false, default: "draft"
      add :translations, :map, null: false, default: fragment("'{}'::jsonb")
      add :image_path, :text
      add :cta_label, :text
      add :cta_url, :text
      add :targeting, :map, null: false, default: fragment("'{}'::jsonb")
      add :starts_at, :utc_datetime_usec
      add :ends_at, :utc_datetime_usec
      add :published_at, :utc_datetime_usec
      add :push, :boolean, null: false, default: false
      add :push_sent_at, :utc_datetime_usec

      add :created_by_id,
          references(:users,
            column: :id,
            name: "support_announcements_created_by_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :nilify_all
          )

      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create constraint(:support_announcements, :support_announcements_status_check,
             check: """
               status IN('draft','published','paused','ended')
             """
           )

    create index(:support_announcements, ["app_id", "status", "published_at"],
             name: "support_announcements_delivery_idx"
           )

    create table(:support_announcement_receipts, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "support_announcement_receipts_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :announcement_id,
          references(:support_announcements,
            column: :id,
            name: "support_announcement_receipts_announcement_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :installation_ref,
          references(:support_installations,
            column: :id,
            name: "support_announcement_receipts_installation_ref_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false
    end

    create unique_index(:support_announcement_receipts, [:announcement_id, :installation_ref],
             name: "support_announcement_receipts_unique"
           )

    alter table(:support_announcement_receipts, prefix: prefix()) do
      add :shown_at, :utc_datetime_usec
      add :dismissed_at, :utc_datetime_usec
      add :clicked_at, :utc_datetime_usec
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:support_announcement_receipts, ["installation_ref"],
             name: "support_announcement_receipts_installation_idx"
           )

    create table(:support_push_credentials, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "support_push_credentials_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :provider, :text, null: false
    end

    create unique_index(:support_push_credentials, [:app_id, :provider], name: "support_push_credentials_unique")

    alter table(:support_push_credentials, prefix: prefix()) do
      add :config, :map, null: false, default: fragment("'{}'::jsonb")
      add :secret_encrypted, :text, null: false
      add :last_error, :text
      add :verified_at, :utc_datetime_usec
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create constraint(:support_push_credentials, :support_push_credentials_provider_check,
             check: """
               provider IN('apns','fcm')
             """
           )
  end

  def down do
    drop_if_exists constraint(:support_push_credentials, :support_push_credentials_provider_check)

    drop constraint(:support_push_credentials, "support_push_credentials_app_id_fkey")

    alter table(:support_push_credentials, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :verified_at
      remove :last_error
      remove :secret_encrypted
      remove :config
    end

    drop_if_exists unique_index(:support_push_credentials, [:app_id, :provider],
                     name: "support_push_credentials_unique"
                   )

    drop table(:support_push_credentials, prefix: prefix())

    drop_if_exists index(:support_announcement_receipts, ["installation_ref"],
                     name: "support_announcement_receipts_installation_idx"
                   )

    drop constraint(:support_announcement_receipts, "support_announcement_receipts_installation_ref_fkey")

    drop constraint(:support_announcement_receipts, "support_announcement_receipts_announcement_id_fkey")

    drop constraint(:support_announcement_receipts, "support_announcement_receipts_app_id_fkey")

    alter table(:support_announcement_receipts, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :clicked_at
      remove :dismissed_at
      remove :shown_at
    end

    drop_if_exists unique_index(:support_announcement_receipts, [:announcement_id, :installation_ref],
                     name: "support_announcement_receipts_unique"
                   )

    drop table(:support_announcement_receipts, prefix: prefix())

    drop_if_exists index(:support_announcements, ["app_id", "status", "published_at"],
                     name: "support_announcements_delivery_idx"
                   )

    drop_if_exists constraint(:support_announcements, :support_announcements_status_check)

    drop constraint(:support_announcements, "support_announcements_created_by_id_fkey")

    drop constraint(:support_announcements, "support_announcements_app_id_fkey")

    drop table(:support_announcements, prefix: prefix())

    drop_if_exists index(:support_push_tokens, ["app_id", "provider"], name: "support_push_tokens_app_idx")

    drop_if_exists constraint(:support_push_tokens, :support_push_tokens_environment_check)

    drop_if_exists constraint(:support_push_tokens, :support_push_tokens_provider_check)

    drop constraint(:support_push_tokens, "support_push_tokens_installation_ref_fkey")

    drop constraint(:support_push_tokens, "support_push_tokens_app_id_fkey")

    alter table(:support_push_tokens, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :token_encrypted
      remove :environment
      remove :provider
    end

    drop_if_exists unique_index(:support_push_tokens, [:installation_ref], name: "support_push_tokens_unique")

    drop table(:support_push_tokens, prefix: prefix())
  end
end
