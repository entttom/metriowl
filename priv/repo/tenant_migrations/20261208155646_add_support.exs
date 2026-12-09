defmodule MetriOwl.Repo.TenantMigrations.AddSupport do
  @moduledoc """
  Area `support` (in-app conversations): `support_installations`, `support_conversations`, `support_messages`,
  `support_attachments`, `support_settings` with indexes, identities and check constraints. No existing table is
  changed. Rollback drops the tables (no other area depends on them).

  Generated with `mix ash.codegen add_support`.
  """

  use Ecto.Migration

  def up do
    create table(:support_settings, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "support_settings_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          )
    end

    create unique_index(:support_settings, [:app_id], name: "support_settings_unique", nulls_distinct: false)

    alter table(:support_settings, prefix: prefix()) do
      add :expected_response, :text, null: false, default: ""
      add :away_text, :map, null: false, default: fragment("'{}'::jsonb")
      add :retention_days, :bigint, null: false, default: 365
      add :shake_enabled, :boolean, null: false, default: true
      add :screenshot_enabled, :boolean, null: false, default: true
      add :crash_prompt_enabled, :boolean, null: false, default: true
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create constraint(:support_settings, :support_settings_retention_days_check,
             check: """
               retention_days BETWEEN 7 AND 3650
             """
           )

    create table(:support_conversations, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "support_conversations_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :installation_ref, :text, null: false
      add :category, :text, null: false
      add :subject, :text
      add :status, :text, null: false, default: "open"

      add :assignee_id,
          references(:users,
            column: :id,
            name: "support_conversations_assignee_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :nilify_all
          )

      add :hidden, :boolean, null: false, default: false
      add :last_message_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :last_team_message_at, :utc_datetime_usec
      add :user_read_at, :utc_datetime_usec
      add :rating, :text
      add :feedback_item_id, :text

      add :known_issue_id,
          references(:known_issues,
            column: :id,
            name: "support_conversations_known_issue_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :nilify_all
          )

      add :close_message_on_resolve, :boolean, null: false, default: false
      add :idempotency_key, :text
    end

    create unique_index(:support_conversations, [:installation_ref, :idempotency_key],
             name: "support_conversations_idempotency"
           )

    alter table(:support_conversations, prefix: prefix()) do
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:support_conversations, ["last_message_at"], name: "support_conversations_retention_idx")

    create table(:support_attachments, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "support_attachments_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :message_id, :text, null: false
      add :path, :text, null: false
      add :content_type, :text, null: false
      add :bytes, :bigint, null: false
      add :width, :bigint
      add :height, :bigint
      add :hidden, :boolean, null: false, default: false
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:support_attachments, ["message_id"], name: "support_attachments_message_idx")

    create index(:support_attachments, ["app_id"], name: "support_attachments_app_idx")

    create table(:support_installations, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true
    end

    alter table(:support_conversations, prefix: prefix()) do
      modify :installation_ref,
             references(:support_installations,
               column: :id,
               name: "support_conversations_installation_ref_fkey",
               type: :text,
               prefix: prefix(),
               on_delete: :delete_all
             )
    end

    create constraint(:support_conversations, :support_conversations_category_check,
             check: """
               category IN('problem','bug','idea','question')
             """
           )

    create constraint(:support_conversations, :support_conversations_status_check,
             check: """
               status IN('open','waiting_for_user','resolved')
             """
           )

    create constraint(:support_conversations, :support_conversations_rating_check,
             check: """
               rating IS NULL OR rating IN('helpful','not_helpful')
             """
           )

    create index(:support_conversations, ["app_id", "hidden", "last_message_at DESC"],
             name: "support_conversations_inbox_idx"
           )

    create index(:support_conversations, ["app_id", "status", "last_message_at DESC"],
             name: "support_conversations_status_idx"
           )

    create index(:support_conversations, ["installation_ref", "last_message_at DESC"],
             name: "support_conversations_installation_idx"
           )

    create index(:support_conversations, ["assignee_id"],
             name: "support_conversations_assignee_idx",
             where: "assignee_id IS NOT NULL"
           )

    create index(:support_conversations, ["known_issue_id"],
             name: "support_conversations_known_issue_idx",
             where: "known_issue_id IS NOT NULL"
           )

    alter table(:support_installations, prefix: prefix()) do
      add :app_id,
          references(:apps,
            column: :id,
            name: "support_installations_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :installation_id, :text, null: false
    end

    create unique_index(:support_installations, [:app_id, :installation_id], name: "support_installations_unique")

    alter table(:support_installations, prefix: prefix()) do
      add :secret_hash, :text, null: false
      add :platform, :text, null: false, default: ""
      add :locale, :text, null: false, default: ""
      add :blocked_at, :utc_datetime_usec
      add :blocked_by, :text
      add :announcement_push_opt_in, :boolean, null: false, default: false
      add :last_seen_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:support_installations, ["app_id", "last_seen_at"], name: "support_installations_app_seen_idx")

    create index(:support_installations, ["app_id", "blocked_at"],
             name: "support_installations_blocked_idx",
             where: "blocked_at IS NOT NULL"
           )

    create table(:support_messages, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true
    end

    alter table(:support_attachments, prefix: prefix()) do
      modify :message_id,
             references(:support_messages,
               column: :id,
               name: "support_attachments_message_id_fkey",
               type: :text,
               prefix: prefix(),
               on_delete: :delete_all
             )
    end

    alter table(:support_messages, prefix: prefix()) do
      add :app_id,
          references(:apps,
            column: :id,
            name: "support_messages_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :conversation_id,
          references(:support_conversations,
            column: :id,
            name: "support_messages_conversation_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :author_kind, :text, null: false

      add :author_user_id,
          references(:users,
            column: :id,
            name: "support_messages_author_user_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :nilify_all
          )

      add :body, :text, null: false, default: ""
      add :internal, :boolean, null: false, default: false
      add :hidden, :boolean, null: false, default: false
      add :idempotency_key, :text
    end

    create unique_index(:support_messages, [:conversation_id, :idempotency_key], name: "support_messages_idempotency")

    alter table(:support_messages, prefix: prefix()) do
      add :diagnostics, :map, null: false, default: fragment("'{}'::jsonb")
      add :app_state, :map, null: false, default: fragment("'{}'::jsonb")
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create constraint(:support_messages, :support_messages_author_kind_check,
             check: """
               author_kind IN('user','team','system')
             """
           )

    create index(:support_messages, ["conversation_id", "created_at"], name: "support_messages_conversation_idx")

    create index(:support_messages, ["app_id", "created_at"], name: "support_messages_app_idx")
  end

  def down do
    drop_if_exists index(:support_messages, ["app_id", "created_at"], name: "support_messages_app_idx")

    drop_if_exists index(:support_messages, ["conversation_id", "created_at"],
                     name: "support_messages_conversation_idx"
                   )

    drop_if_exists constraint(:support_messages, :support_messages_author_kind_check)

    drop constraint(:support_messages, "support_messages_author_user_id_fkey")

    drop constraint(:support_messages, "support_messages_conversation_id_fkey")

    drop constraint(:support_messages, "support_messages_app_id_fkey")

    alter table(:support_messages, prefix: prefix()) do
      remove :created_at
      remove :app_state
      remove :diagnostics
    end

    drop_if_exists unique_index(:support_messages, [:conversation_id, :idempotency_key],
                     name: "support_messages_idempotency"
                   )

    alter table(:support_messages, prefix: prefix()) do
      remove :idempotency_key
      remove :hidden
      remove :internal
      remove :body
      remove :author_user_id
      remove :author_kind
      remove :conversation_id
      remove :app_id
    end

    drop constraint(:support_attachments, "support_attachments_message_id_fkey")

    drop constraint(:support_attachments, "support_attachments_app_id_fkey")

    alter table(:support_attachments, prefix: prefix()) do
      modify :message_id, :text
    end

    drop table(:support_messages, prefix: prefix())

    drop_if_exists index(:support_installations, ["app_id", "blocked_at"], name: "support_installations_blocked_idx")

    drop_if_exists index(:support_installations, ["app_id", "last_seen_at"], name: "support_installations_app_seen_idx")

    drop constraint(:support_installations, "support_installations_app_id_fkey")

    alter table(:support_installations, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :last_seen_at
      remove :announcement_push_opt_in
      remove :blocked_by
      remove :blocked_at
      remove :locale
      remove :platform
      remove :secret_hash
    end

    drop_if_exists unique_index(:support_installations, [:app_id, :installation_id],
                     name: "support_installations_unique"
                   )

    alter table(:support_installations, prefix: prefix()) do
      remove :installation_id
      remove :app_id
    end

    drop_if_exists index(:support_conversations, ["known_issue_id"], name: "support_conversations_known_issue_idx")

    drop_if_exists index(:support_conversations, ["assignee_id"], name: "support_conversations_assignee_idx")

    drop_if_exists index(:support_conversations, ["installation_ref", "last_message_at DESC"],
                     name: "support_conversations_installation_idx"
                   )

    drop_if_exists index(:support_conversations, ["app_id", "status", "last_message_at DESC"],
                     name: "support_conversations_status_idx"
                   )

    drop_if_exists index(:support_conversations, ["app_id", "hidden", "last_message_at DESC"],
                     name: "support_conversations_inbox_idx"
                   )

    drop_if_exists constraint(:support_conversations, :support_conversations_rating_check)

    drop_if_exists constraint(:support_conversations, :support_conversations_status_check)

    drop_if_exists constraint(:support_conversations, :support_conversations_category_check)

    drop constraint(:support_conversations, "support_conversations_known_issue_id_fkey")

    drop constraint(:support_conversations, "support_conversations_assignee_id_fkey")

    drop constraint(:support_conversations, "support_conversations_installation_ref_fkey")

    drop constraint(:support_conversations, "support_conversations_app_id_fkey")

    alter table(:support_conversations, prefix: prefix()) do
      modify :installation_ref, :text
    end

    drop table(:support_installations, prefix: prefix())

    drop_if_exists index(:support_attachments, ["app_id"], name: "support_attachments_app_idx")

    drop_if_exists index(:support_attachments, ["message_id"], name: "support_attachments_message_idx")

    drop table(:support_attachments, prefix: prefix())

    drop_if_exists index(:support_conversations, ["last_message_at"], name: "support_conversations_retention_idx")

    alter table(:support_conversations, prefix: prefix()) do
      remove :updated_at
      remove :created_at
    end

    drop_if_exists unique_index(:support_conversations, [:installation_ref, :idempotency_key],
                     name: "support_conversations_idempotency"
                   )

    drop table(:support_conversations, prefix: prefix())

    drop_if_exists constraint(:support_settings, :support_settings_retention_days_check)

    drop constraint(:support_settings, "support_settings_app_id_fkey")

    alter table(:support_settings, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :crash_prompt_enabled
      remove :screenshot_enabled
      remove :shake_enabled
      remove :retention_days
      remove :away_text
      remove :expected_response
    end

    drop_if_exists unique_index(:support_settings, [:app_id], name: "support_settings_unique")

    drop table(:support_settings, prefix: prefix())
  end
end
