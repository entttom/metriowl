defmodule MetriOwl.Reviews.AppRepositoriesMigrationTest do
  @moduledoc "Data step of the tenant migration `AppRepositories` (change `add-multiple-github-repos`)."
  use MetriOwl.DataCase, async: false

  import MetriOwl.IntelligenceFixtures, only: [known_issue_fixture: 3, incident_fixture: 3]

  alias MetriOwl.Intelligence.{Incident, KnownIssue}
  alias MetriOwl.Repo.TenantMigrations.AppRepositories
  alias MetriOwl.Reviews.{App, Repositories}

  defp run_copy(tenant) do
    for statement <- AppRepositories.copy_statements(MetriOwl.Tenancy.prefix(tenant.id)),
        do: MetriOwl.Repo.query!(statement)
  end

  # The state before the update: repository and token only on the app row.
  defp legacy_app(tenant, attrs) do
    tenant
    |> app_fixture()
    |> Ash.Changeset.for_update(:update, attrs)
    |> Ash.update!(MetriOwl.Tenancy.system_opts(tenant.id))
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
end
