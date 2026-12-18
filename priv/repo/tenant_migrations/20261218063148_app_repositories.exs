defmodule MetriOwl.Repo.TenantMigrations.AppRepositories do
  @moduledoc """
  Change `add-multiple-github-repos`: table `app_repositories` and the column `github_repo` on the issue tables.

  Generated with `mix ash_postgres.generate_migrations`; the data step at the end of `up/0` was added by hand. It
  copies each app's `github_repo` (with its Personal Access Token) as the default repository with the role `app`
  and stores that repository on every known issue, incident, feature request and escalation that already has an
  issue number. Running it again changes nothing (`ON CONFLICT DO NOTHING`, only rows without `github_repo`).
  The columns `apps.github_repo` and `apps.github_token_encrypted` stay for now and are removed later.
  """

  use Ecto.Migration

  def up do
    alter table(:review_escalations, prefix: prefix()) do
      add :github_repo, :text
    end

    alter table(:known_issues, prefix: prefix()) do
      add :github_repo, :text
    end

    create table(:app_repositories, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true

      add :app_id,
          references(:apps,
            column: :id,
            name: "app_repositories_app_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :delete_all
          ), null: false

      add :repo, :text, null: false
    end

    create unique_index(:app_repositories, [:app_id, :repo], name: "app_repositories_app_repo_unique")

    alter table(:app_repositories, prefix: prefix()) do
      add :role, :text, null: false, default: "app"
      add :label, :text
      add :token_encrypted, :text
      add :is_default, :boolean, null: false, default: false
      add :position, :bigint, null: false, default: 0
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create constraint(:app_repositories, :app_repositories_role_check,
             check: """
               role IN('app','server','database','website','other')
             """
           )

    create index(:app_repositories, ["app_id"],
             name: "app_repositories_default_unique",
             unique: true,
             where: "is_default"
           )

    alter table(:incidents, prefix: prefix()) do
      add :github_repo, :text
    end

    alter table(:feature_requests, prefix: prefix()) do
      add :github_repo, :text
    end

    for statement <- copy_statements(prefix()), do: execute(statement)
  end

  @repo_pattern "^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"

  @doc "The data step as SQL statements for one tenant schema (also run by the migration test)."
  def copy_statements(schema) do
    [
      """
      INSERT INTO "#{schema}".app_repositories (app_id, repo, role, token_encrypted, is_default, position)
      SELECT a.id, btrim(a.github_repo), 'app', NULLIF(a.github_token_encrypted, ''), true, 0
      FROM "#{schema}".apps a
      WHERE btrim(coalesce(a.github_repo, '')) ~ '#{@repo_pattern}'
      ON CONFLICT DO NOTHING
      """
    ] ++
      for table <- ~w(known_issues incidents feature_requests) do
        """
        UPDATE "#{schema}".#{table} t SET github_repo = btrim(a.github_repo)
        FROM "#{schema}".apps a
        WHERE t.app_id = a.id AND t.github_issue_number IS NOT NULL AND t.github_repo IS NULL
          AND btrim(coalesce(a.github_repo, '')) ~ '#{@repo_pattern}'
        """
      end ++
      [
        """
        UPDATE "#{schema}".review_escalations e SET github_repo = btrim(a.github_repo)
        FROM "#{schema}".reviews r JOIN "#{schema}".apps a ON a.id = r.app_id
        WHERE e.review_id = r.id AND e.github_issue_number IS NOT NULL AND e.github_repo IS NULL
          AND btrim(coalesce(a.github_repo, '')) ~ '#{@repo_pattern}'
        """
      ]
  end

  def down do
    alter table(:feature_requests, prefix: prefix()) do
      remove :github_repo
    end

    alter table(:incidents, prefix: prefix()) do
      remove :github_repo
    end

    drop_if_exists index(:app_repositories, ["app_id"], name: "app_repositories_default_unique")

    drop_if_exists constraint(:app_repositories, :app_repositories_role_check)

    drop constraint(:app_repositories, "app_repositories_app_id_fkey")

    alter table(:app_repositories, prefix: prefix()) do
      remove :updated_at
      remove :created_at
      remove :position
      remove :is_default
      remove :token_encrypted
      remove :label
      remove :role
    end

    drop_if_exists unique_index(:app_repositories, [:app_id, :repo], name: "app_repositories_app_repo_unique")

    drop table(:app_repositories, prefix: prefix())

    alter table(:known_issues, prefix: prefix()) do
      remove :github_repo
    end

    alter table(:review_escalations, prefix: prefix()) do
      remove :github_repo
    end
  end
end
