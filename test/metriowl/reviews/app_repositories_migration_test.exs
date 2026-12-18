defmodule MetriOwl.Reviews.AppRepositoriesMigrationTest do
  @moduledoc "Data step of the tenant migration `AppRepositories` (change `add-multiple-github-repos`)."
  use MetriOwl.DataCase, async: false

  import MetriOwl.IntelligenceFixtures, only: [known_issue_fixture: 3, incident_fixture: 3]

  alias MetriOwl.Intelligence.{Incident, KnownIssue}
  alias MetriOwl.Repo.TenantMigrations.AppRepositories
  alias MetriOwl.Reviews.{App, Repositories}
  alias MetriOwl.Settings.TenantExport

  defp run_copy(tenant) do
    for statement <- AppRepositories.copy_statements(MetriOwl.Tenancy.prefix(tenant.id)),
        do: MetriOwl.Repo.query!(statement)
  end

  # The state before the update: repository and token only on the app row. The later migration removed both
  # columns, so the test adds them back inside its sandbox transaction (rolled back with it).
  defp legacy_app(tenant, attrs) do
    schema = MetriOwl.Tenancy.prefix(tenant.id)

    MetriOwl.Repo.query!(
      ~s(ALTER TABLE "#{schema}".apps ADD COLUMN IF NOT EXISTS github_repo text, ) <>
        "ADD COLUMN IF NOT EXISTS github_token_encrypted text"
    )

    app = app_fixture(tenant)

    MetriOwl.Repo.query!(
      ~s(UPDATE "#{schema}".apps SET github_repo = $1, github_token_encrypted = $2 WHERE id = $3),
      [attrs[:github_repo], attrs[:github_token_encrypted], app.id]
    )

    app
  end

  test "copies each app's repository and token as the default and stores it on linked issues; runs twice safely" do
    tenant = TestTenants.a()
    opts = MetriOwl.Tenancy.system_opts(tenant.id)
    token = MetriOwl.Crypto.encrypt_secret(tenant.id, "ghp_legacy")

    with_pat = legacy_app(tenant, %{github_repo: " acme/app ", github_token_encrypted: token})
    without_pat = legacy_app(tenant, %{github_repo: "acme/web"})
    invalid = legacy_app(tenant, %{github_repo: "not a repo"})
    none = app_fixture(tenant)

    linked = known_issue_fixture(tenant, with_pat, %{github_issue_number: 4})
    unlinked = known_issue_fixture(tenant, with_pat, %{})
    incident = incident_fixture(tenant, without_pat, %{github_issue_number: 9})

    run_copy(tenant)
    run_copy(tenant)

    assert [%{repo: "acme/app", role: "app", is_default: true}] = Repositories.list(tenant.id, with_pat.id)
    assert Repositories.personal_access_token(tenant.id, with_pat.id, "acme/app") == "ghp_legacy"
    assert [%{repo: "acme/web", token_encrypted: nil}] = Repositories.list(tenant.id, without_pat.id)
    assert Repositories.list(tenant.id, invalid.id) == []
    assert Repositories.list(tenant.id, none.id) == []

    assert %{github_repo: "acme/app"} = Ash.get!(KnownIssue, linked.id, opts)
    assert %{github_repo: nil} = Ash.get!(KnownIssue, unlinked.id, opts)
    assert %{github_repo: "acme/web"} = Ash.get!(Incident, incident.id, opts)
    assert %App{} = Ash.get!(App, with_pat.id, opts)
  end

  test "no code uses the removed app columns; only the backup import still knows them" do
    assert Ash.Resource.Info.attribute(App, :github_repo) == nil
    assert Ash.Resource.Info.attribute(App, :github_token_encrypted) == nil

    users =
      for path <- Path.wildcard("lib/**/*.{ex,exs,heex}"),
          File.read!(path) =~ "github_token_encrypted",
          do: path

    assert users == ["lib/metriowl/settings/tenant_export.ex"]
  end

  describe "restoring a backup from before the change" do
    setup do
      MetriOwl.SettingsFixtures.warm_tenant_migrations!()
      tenant = TestTenants.a()
      app = app_fixture(tenant, %{name: "Old Backup"})
      plain = app_fixture(tenant, %{name: "No Repo"})
      token = MetriOwl.Crypto.encrypt_secret(tenant.id, "ghp_backup")

      {:ok, bundle} =
        TenantExport.encrypted_bundle(tenant.id, "backup-passphrase-1", iterations: 100_000)

      {:ok, %{tables: tables}} = TenantExport.open_bundle(bundle, "backup-passphrase-1")

      # The backup as an older version wrote it: repository and token on the app row.
      legacy = %{app.id => [" acme/old ", token], plain.id => [nil, nil]}
      %{tenant: tenant, app: app, plain: plain, tables: with_legacy_columns(tables, legacy)}
    end

    defp with_legacy_columns(tables, legacy) do
      Enum.map(tables, fn
        %{table: "apps", columns: columns, rows: rows} = apps ->
          id_index = Enum.find_index(columns, &(elem(&1, 0) == "id"))

          %{
            apps
            | columns: columns ++ [{"github_repo", "text"}, {"github_token_encrypted", "text"}],
              rows: Enum.map(rows, &(&1 ++ Map.get(legacy, Enum.at(&1, id_index), [nil, nil])))
          }

        other ->
          other
      end)
    end

    defp restore(tables) do
      scratch = Ash.UUID.generate()
      MetriOwl.Tenancy.create_schema!(scratch)
      assert {:ok, counts} = TenantExport.import_tables(scratch, tables)
      {scratch, counts}
    end

    test "without app_repositories the repository on the app row becomes the default entry", ctx do
      tables = Enum.reject(ctx.tables, &(&1.table == "app_repositories"))
      {scratch, counts} = restore(tables)

      assert counts["app_repositories"] == 1
      assert [%{repo: "acme/old", role: "app", is_default: true}] = Repositories.list(scratch, ctx.app.id)
      assert Repositories.list(scratch, ctx.plain.id) == []
      # The token is stored as it was (same server key), so it still decrypts.
      assert [%{token_encrypted: token}] = Repositories.list(scratch, ctx.app.id)
      assert MetriOwl.Crypto.decrypt_secret(ctx.tenant.id, token) == {:ok, "ghp_backup"}
    end

    test "a backup that already has app_repositories keeps them and ignores the old columns", ctx do
      app_repository_fixture(ctx.tenant, ctx.app, %{repo: "acme/new", is_default: true})

      {:ok, bundle} =
        TenantExport.encrypted_bundle(ctx.tenant.id, "backup-passphrase-1", iterations: 100_000)

      {:ok, %{tables: tables}} = TenantExport.open_bundle(bundle, "backup-passphrase-1")

      {scratch, _counts} = restore(with_legacy_columns(tables, %{ctx.app.id => ["acme/old", nil]}))
      assert [%{repo: "acme/new"}] = Repositories.list(scratch, ctx.app.id)
    end
  end
end
