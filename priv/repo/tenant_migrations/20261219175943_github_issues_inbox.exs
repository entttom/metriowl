defmodule MetriOwl.Repo.TenantMigrations.GithubIssuesInbox do
  @moduledoc """
  Change `add-github-issues-inbox`: GitHub conversations in the support inbox (channel, issue columns, external ids of
  messages, `support_github_repos`), GitHub user connections, secrets of the GitHub App and the feedback source kind
  `support_github`. Existing conversations get `channel = 'in_app'`.

  Generated with `mix ash.codegen`; `down` deletes GitHub conversations first, because `installation_ref` becomes
  NOT NULL again.
  """

  use Ecto.Migration

  def up do
    create table(:github_user_connections, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :user_id,
          references(:users,
            column: :id,
            name: "github_user_connections_user_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false
    end

    create unique_index(:github_user_connections, [:user_id], name: "github_user_connections_user_unique")

    alter table(:github_user_connections, prefix: prefix()) do
      add :github_user_id, :bigint, null: false
      add :github_login, :text, null: false
      add :access_token_encrypted, :text, null: false
      add :access_expires_at, :utc_datetime_usec
      add :refresh_token_encrypted, :text
      add :refresh_expires_at, :utc_datetime_usec
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    alter table(:support_conversations, prefix: prefix()) do
      add :channel, :text, null: false, default: "in_app"
      add :github_repo, :text
      add :github_issue_id, :bigint
      add :github_issue_number, :bigint
      add :github_state, :text
      add :github_labels, {:array, :text}, null: false, default: []
      add :github_author, :text
      add :github_updated_at, :utc_datetime_usec
    end

    create unique_index(:support_conversations, [:github_issue_id], name: "support_conversations_github_issue")

    alter table(:support_conversations, prefix: prefix()) do
      modify :installation_ref, :text, null: true
    end

    create constraint(:support_conversations, :support_conversations_channel_check,
             check: """
               channel IN('in_app','github') AND (channel <> 'in_app' OR installation_ref IS NOT NULL) AND (channel <> 'github' OR (github_repo IS NOT NULL AND github_issue_id IS NOT NULL AND github_issue_number IS NOT NULL AND github_state IN('open','closed')))
             """
           )

    create index(:support_conversations, ["github_repo"],
             name: "support_conversations_github_repo_idx",
             where: "github_repo IS NOT NULL"
           )

    drop_if_exists constraint(:feedback_sources, :feedback_sources_kind_check_0)

    create constraint(:feedback_sources, :feedback_sources_kind_check_0,
             check: """
               kind IN('support','website','beta','testflight','github_discussions','in_app','support_github','other')
             """
           )

    alter table(:support_messages, prefix: prefix()) do
      add :external_id, :text
      add :external_author, :text
    end

    create unique_index(:support_messages, [:conversation_id, :external_id], name: "support_messages_external")

    alter table(:github_app_config, prefix: prefix()) do
      add :client_secret_encrypted, :text
      add :webhook_secret_encrypted, :text
      add :webhook_last_event_at, :utc_datetime_usec
    end

    create table(:support_github_repos, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "support_github_repos_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :repo, :text, null: false
    end

    create unique_index(:support_github_repos, [:repo], name: "support_github_repos_repo_unique")

    alter table(:support_github_repos, prefix: prefix()) do
      add :enabled, :boolean, null: false, default: true
      add :synced_at, :utc_datetime_usec
      add :backfill_complete, :boolean, null: false, default: false
      add :backfill_page, :bigint, null: false, default: 1
      add :last_error, :text
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:support_github_repos, ["app_id"], name: "support_github_repos_app_idx")
  end

  def down do
    drop_if_exists index(:support_github_repos, ["app_id"], name: "support_github_repos_app_idx")

    drop constraint(:support_github_repos, "support_github_repos_app_id_fkey")

    alter table(:support_github_repos, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :last_error
      remove :backfill_page
      remove :backfill_complete
      remove :synced_at
      remove :enabled
    end

    drop_if_exists unique_index(:support_github_repos, [:repo], name: "support_github_repos_repo_unique")

    drop table(:support_github_repos, prefix: prefix())

    alter table(:github_app_config, prefix: prefix()) do
      remove :webhook_last_event_at
      remove :webhook_secret_encrypted
      remove :client_secret_encrypted
    end

    drop_if_exists unique_index(:support_messages, [:conversation_id, :external_id], name: "support_messages_external")

    alter table(:support_messages, prefix: prefix()) do
      remove :external_author
      remove :external_id
    end

    drop_if_exists constraint(:feedback_sources, :feedback_sources_kind_check_0)

    create constraint(:feedback_sources, :feedback_sources_kind_check_0,
             check: """
               kind IN('support','website','beta','testflight','github_discussions','in_app','other')
             """
           )

    drop_if_exists index(:support_conversations, ["github_repo"], name: "support_conversations_github_repo_idx")

    drop_if_exists constraint(:support_conversations, :support_conversations_channel_check)

    execute("DELETE FROM #{prefix()}.support_conversations WHERE channel = 'github'")

    alter table(:support_conversations, prefix: prefix()) do
      modify :installation_ref, :text, null: false
    end

    drop_if_exists unique_index(:support_conversations, [:github_issue_id], name: "support_conversations_github_issue")

    alter table(:support_conversations, prefix: prefix()) do
      remove :github_updated_at
      remove :github_author
      remove :github_labels
      remove :github_state
      remove :github_issue_number
      remove :github_issue_id
      remove :github_repo
      remove :channel
    end

    drop constraint(:github_user_connections, "github_user_connections_user_id_fkey")

    alter table(:github_user_connections, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :refresh_expires_at
      remove :refresh_token_encrypted
      remove :access_expires_at
      remove :access_token_encrypted
      remove :github_login
      remove :github_user_id
    end

    drop_if_exists unique_index(:github_user_connections, [:user_id], name: "github_user_connections_user_unique")

    drop table(:github_user_connections, prefix: prefix())
  end
end
