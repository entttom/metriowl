defmodule MetriOwl.Repo.TenantMigrations.RemoveAppGithubColumns do
  @moduledoc """
  Change `add-multiple-github-repos`, step 2: the GitHub repository and token of an app live in `app_repositories`
  since `AppRepositories` copied them there, so the old columns on `apps` go. `down` brings them back with the
  default repository of each app. Backups that still carry the columns restore through
  `MetriOwl.Settings.TenantExport` (they become the default entry).

  Generated with `mix ash_postgres.generate_migrations`, `down` completed by hand.
  """

  use Ecto.Migration

  def up do
    alter table(:apps, prefix: prefix()) do
      remove :github_repo
      remove :github_token_encrypted
    end
  end

  def down do
    alter table(:apps, prefix: prefix()) do
      add :github_token_encrypted, :text
      add :github_repo, :text
    end

    execute("""
    UPDATE "#{prefix()}".apps a SET github_repo = r.repo, github_token_encrypted = r.token_encrypted
    FROM "#{prefix()}".app_repositories r
    WHERE r.app_id = a.id AND r.is_default
    """)
  end
end
