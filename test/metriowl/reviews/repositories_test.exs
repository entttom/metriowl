defmodule MetriOwl.Reviews.RepositoriesTest do
  @moduledoc "Change `add-multiple-github-repos`: several GitHub repositories per app."
  use MetriOwl.DataCase, async: false

  alias MetriOwl.Reviews.{AppRepository, Repositories}
  alias MetriOwl.{TestTenants, UserError}

  setup do
    tenant = TestTenants.a()
    admin = actor(tenant, TestTenants.admin(tenant))
    %{tenant: tenant, admin: admin, app: app_fixture(tenant, %{name: "Alpha"})}
  end

  defp viewer(tenant) do
    user = user_fixture(tenant, %{role: "viewer"})
    actor(tenant, user)
  end

  describe "add/3" do
    test "first repository becomes the default, further ones are added in order", %{
      tenant: tenant,
      admin: admin,
      app: app
    } do
      assert {:ok, %AppRepository{repo: "acme/app", role: "app", is_default: true}} =
               Repositories.add(admin, app.id, %{"repo" => "acme/app"})

      assert {:ok, %AppRepository{repo: "acme/server", role: "server", label: "API", is_default: false}} =
               Repositories.add(admin, app.id, %{
                 "repo" => "https://github.com/acme/server.git",
                 "role" => "server",
                 "label" => "API"
               })

      assert ["acme/app", "acme/server"] = tenant.id |> Repositories.list(app.id) |> Enum.map(& &1.repo)
      assert Repositories.default_repo(tenant.id, app.id) == "acme/app"
    end

    test "duplicate (case-insensitive), invalid repository, role and the limit are rejected", %{
      tenant: tenant,
      admin: admin,
      app: app
    } do
      {:ok, _} = Repositories.add(admin, app.id, %{"repo" => "acme/server"})

      assert {:error, %UserError{en: "Acme/Server is already assigned to this app."}} =
               Repositories.add(admin, app.id, %{"repo" => "Acme/Server"})

      assert {:error, %UserError{en: "The GitHub repository is invalid."}} =
               Repositories.add(admin, app.id, %{"repo" => "not a repo"})

      assert {:error, %UserError{en: "The repository role is invalid."}} =
               Repositories.add(admin, app.id, %{"repo" => "acme/x", "role" => "cache"})

      for n <- 2..Repositories.max_per_app(), do: {:ok, _} = Repositories.add(admin, app.id, %{"repo" => "acme/r#{n}"})

      assert {:error, %UserError{en: "An app can have at most 20 repositories."}} =
               Repositories.add(admin, app.id, %{"repo" => "acme/one-more"})

      assert length(Repositories.list(tenant.id, app.id)) == Repositories.max_per_app()
    end

    test "a new default replaces the old one; the token is stored encrypted and audited without it", %{
      tenant: tenant,
      admin: admin,
      app: app
    } do
      {:ok, first} = Repositories.add(admin, app.id, %{"repo" => "acme/app"})

      {:ok, second} =
        Repositories.add(admin, app.id, %{"repo" => "acme/server", "token" => "ghp_secret", "isDefault" => true})

      assert second.is_default
      refute Ash.get!(AppRepository, first.id, MetriOwl.Tenancy.system_opts(tenant.id)).is_default
      assert second.token_encrypted != "ghp_secret"
      assert Repositories.personal_access_token(tenant.id, app.id, "acme/server") == "ghp_secret"

      details =
        MetriOwl.Accounts.AuditLog
        |> Ash.read!(MetriOwl.Tenancy.system_opts(tenant.id))
        |> Enum.filter(&(&1.event == "app.repository_added"))
        |> Enum.map(& &1.detail)

      assert length(details) == 2
      refute Enum.any?(details, &(inspect(&1) =~ "ghp_secret"))
    end
  end

  describe "update/3 and remove/2" do
    test "make default, change role and label, clear the token", %{tenant: tenant, admin: admin, app: app} do
      {:ok, _} = Repositories.add(admin, app.id, %{"repo" => "acme/app"})
      {:ok, server} = Repositories.add(admin, app.id, %{"repo" => "acme/server", "token" => "ghp_x"})

      assert {:ok, %{is_default: true, role: "database", label: "DB"}} =
               Repositories.update(admin, server.id, %{"isDefault" => "1", "role" => "database", "label" => "DB"})

      assert Repositories.default_repo(tenant.id, app.id) == "acme/server"
      assert {:ok, %{token_encrypted: nil}} = Repositories.update(admin, server.id, %{"clearToken" => "1"})
    end

    test "renaming to a repository the app already has is rejected", %{admin: admin, app: app} do
      {:ok, _} = Repositories.add(admin, app.id, %{"repo" => "acme/app"})
      {:ok, server} = Repositories.add(admin, app.id, %{"repo" => "acme/server"})

      assert {:error, %UserError{en: "acme/app is already assigned to this app."}} =
               Repositories.update(admin, server.id, %{"repo" => "acme/app"})
    end

    test "removing the default makes the next repository the default", %{tenant: tenant, admin: admin, app: app} do
      {:ok, first} = Repositories.add(admin, app.id, %{"repo" => "acme/app"})
      {:ok, _} = Repositories.add(admin, app.id, %{"repo" => "acme/server"})
      {:ok, _} = Repositories.add(admin, app.id, %{"repo" => "acme/db"})

      assert {:ok, _} = Repositories.remove(admin, first.id)
      assert Repositories.default_repo(tenant.id, app.id) == "acme/server"
      assert length(Repositories.list(tenant.id, app.id)) == 2
    end
  end

  describe "set_default_repo/4 (API field githubRepo)" do
    test "adds, switches and clears the default", %{tenant: tenant, admin: admin, app: app} do
      assert {:ok, _} = Repositories.set_default_repo(admin, app.id, "acme/app")
      assert {:ok, _} = Repositories.set_default_repo(admin, app.id, "acme/server", "ghp_s")
      assert Repositories.default_repo(tenant.id, app.id) == "acme/server"
      assert length(Repositories.list(tenant.id, app.id)) == 2
      assert Repositories.personal_access_token(tenant.id, app.id, "acme/server") == "ghp_s"

      assert {:ok, _} = Repositories.set_default_repo(admin, app.id, "acme/app")
      assert Repositories.default_repo(tenant.id, app.id) == "acme/app"

      assert {:ok, _} = Repositories.set_default_repo(admin, app.id, "")
      assert Repositories.default_repo(tenant.id, app.id) == "acme/server"
    end
  end

  describe "resolve/3" do
    test "default, a repository of the app, a foreign one and none", %{tenant: tenant, admin: admin, app: app} do
      assert {:error, %UserError{en: "No valid GitHub repository is configured for this app."}} =
               Repositories.resolve(tenant.id, app.id, nil)

      {:ok, _} = Repositories.add(admin, app.id, %{"repo" => "acme/app"})
      {:ok, _} = Repositories.add(admin, app.id, %{"repo" => "acme/server"})

      assert {:ok, "acme/app"} = Repositories.resolve(tenant.id, app.id, "")
      assert {:ok, "acme/server"} = Repositories.resolve(tenant.id, app.id, "ACME/server")

      assert {:error, %UserError{en: "The repository other/repo does not belong to this app."}} =
               Repositories.resolve(tenant.id, app.id, "other/repo")
    end
  end

  describe "policies" do
    test "viewers read but cannot write; the token column is admin-only", %{tenant: tenant, admin: admin, app: app} do
      {:ok, entry} = Repositories.add(admin, app.id, %{"repo" => "acme/app", "token" => "ghp_v"})
      viewer = viewer(tenant)

      assert [%AppRepository{repo: "acme/app", token_encrypted: %Ash.ForbiddenField{}}] =
               Repositories.list(viewer, app.id)

      assert {:error, %UserError{en: "Only admins may manage repositories."}} =
               Repositories.add(viewer, app.id, %{"repo" => "acme/x"})

      assert {:error, %UserError{}} = Repositories.update(viewer, entry.id, %{"label" => "x"})
      assert {:error, %UserError{}} = Repositories.remove(viewer, entry.id)

      assert_raise Ash.Error.Forbidden, fn ->
        AppRepository
        |> Ash.Changeset.for_create(:create, %{app_id: app.id, repo: "acme/y"})
        |> Ash.create!(MetriOwl.Tenancy.opts(viewer))
      end
    end

    test "an admin of another tenant neither sees nor changes the repositories", %{admin: admin, app: app} do
      {:ok, entry} = Repositories.add(admin, app.id, %{"repo" => "acme/app"})
      other = TestTenants.b()
      other_admin = actor(other, TestTenants.admin(other))

      assert Repositories.list(other_admin, app.id) == []

      assert {:error, %UserError{en: "The app was not found."}} =
               Repositories.add(other_admin, app.id, %{"repo" => "acme/x"})

      assert {:error, %UserError{en: "The repository was not found."}} = Repositories.remove(other_admin, entry.id)
    end
  end

  describe "fixtures and merge" do
    test "app_fixture with github_repo creates the default repository like the data migration", %{tenant: tenant} do
      app =
        app_fixture(tenant, %{
          github_repo: "acme/legacy",
          github_token_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, "ghp_legacy")
        })

      assert [%{repo: "acme/legacy", role: "app", is_default: true}] = Repositories.list(tenant.id, app.id)
      assert Repositories.personal_access_token(tenant.id, app.id, "acme/legacy") == "ghp_legacy"
    end

    test "prepare_merge keeps the target's default and moves the source repositories as further ones", %{
      tenant: tenant,
      admin: admin,
      app: target
    } do
      source = app_fixture(tenant, %{name: "Alpha Android"})
      {:ok, _} = Repositories.add(admin, target.id, %{"repo" => "acme/app"})
      {:ok, _} = Repositories.add(admin, source.id, %{"repo" => "acme/android"})
      {:ok, _} = Repositories.add(admin, source.id, %{"repo" => "acme/app"})

      MetriOwl.Repo.transaction(fn ->
        :ok = Repositories.prepare_merge(tenant.id, source.id, target.id)

        MetriOwl.Repo.query!("SELECT public.mo_merge_app_rows($1, $2, $3, $4)", [
          MetriOwl.Tenancy.prefix(tenant.id),
          source.id,
          target.id,
          []
        ])
      end)

      repos = Repositories.list(tenant.id, target.id)
      assert Enum.map(repos, &{&1.repo, &1.is_default}) == [{"acme/app", true}, {"acme/android", false}]
    end
  end
end
