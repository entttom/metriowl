defmodule MetriOwlWeb.AppRepositoriesLiveTest do
  @moduledoc """
  Change `add-multiple-github-repos` in the web: the GitHub repositories of an app on `/apps/:id`, and the target
  choice when an issue is created from an incident or a review escalation.
  """
  use MetriOwlWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import MetriOwl.IntelligenceFixtures, only: [incident_fixture: 3]

  alias MetriOwl.Reviews.Repositories

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant, %{name: "Owl"})
    {:ok, conn: log_in_user(conn, tenant, admin), tenant: tenant, admin: admin, app: app}
  end

  test "add, make default and remove repositories on the app page", %{conn: conn, tenant: tenant, app: app} do
    {:ok, view, html} = live(conn, ~p"/apps/#{app.id}")
    assert html =~ "Noch kein Repository"

    view
    |> form("#repo-add-form-#{app.id}", %{"repo" => "acme/app", "role" => "app"})
    |> render_submit()

    view
    |> form("#repo-add-form-#{app.id}", %{
      "repo" => "acme/server",
      "role" => "server",
      "label" => "API",
      "token" => "ghp_live"
    })
    |> render_submit()

    # After a successful add the browser empties the form (MetriOwlWeb.FormReset); the token never comes back.
    assert_push_event(view, "form-reset", %{id: form_id})
    assert form_id == "repo-add-form-#{app.id}"

    html = render(view)
    assert html =~ "acme/server wurde gespeichert."
    assert html =~ "Server · API · PAT hinterlegt"
    refute html =~ "ghp_live"

    [app_repo, server] = Repositories.list(tenant.id, app.id)
    assert app_repo.is_default and not server.is_default

    view |> form("#repo-form-#{server.id}") |> render_submit(%{"isDefault" => "1"})
    assert Repositories.default_repo(tenant.id, app.id) == "acme/server"

    # Invalid input keeps the entry and shows the message.
    html = view |> form("#repo-form-#{server.id}", %{"repo" => "acme/app"}) |> render_submit()
    assert html =~ "acme/app ist dieser App bereits zugeordnet."

    view |> element("#repo-#{server.id} button", "Entfernen") |> render_click()
    assert [%{repo: "acme/app", is_default: true}] = Repositories.list(tenant.id, app.id)
    refute has_element?(view, "#repo-#{server.id}")
    assert render(view) =~ "acme/server wurde entfernt."
  end

  test "with several repositories an incident offers one issue action per repository", %{
    conn: conn,
    tenant: tenant,
    app: app
  } do
    incident = incident_fixture(tenant, app, %{title: "API down"})
    app_repository_fixture(tenant, app, %{repo: "acme/app", is_default: true})

    {:ok, _view, html} = live(conn, "/intelligence")
    assert html =~ "GitHub-Issue erstellen"
    refute html =~ "GitHub-Issue in acme/app"

    app_repository_fixture(tenant, app, %{repo: "acme/server", role: "server", position: 1})
    {:ok, view, html} = live(conn, "/intelligence/incidents/#{incident.id}")
    assert html =~ "GitHub-Issue in acme/app"
    assert html =~ "GitHub-Issue in acme/server"
    assert has_element?(view, ~s{form input[name="repository"][value="acme/server"]})

    test_pid = self()

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      send(test_pid, {:github, conn.request_path})
      Req.Test.json(conn, %{number: 4, html_url: "https://github.com/acme/server/issues/4", state: "open"})
    end)

    # A PAT on the server repository lets the issue be created without a GitHub App.
    entry = Enum.find(Repositories.list(tenant.id, app.id), &(&1.repo == "acme/server"))

    entry
    |> Ash.Changeset.for_update(:update, %{token_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, "ghp_srv")})
    |> Ash.update!(MetriOwl.Tenancy.system_opts(tenant.id))

    html =
      view
      |> form(~s{form[phx-submit=intel]:has(input[name="repository"][value="acme/server"])})
      |> render_submit()

    assert_receive {:github, "/repos/acme/server/issues"}
    assert html =~ "acme/server#4"
  end

  test "the review escalation offers the repositories of the app", %{conn: conn, tenant: tenant, app: app} do
    review = review_fixture(tenant, app, %{rating: 1})
    app_repository_fixture(tenant, app, %{repo: "acme/app", is_default: true, token_encrypted: "x"})
    app_repository_fixture(tenant, app, %{repo: "acme/server", role: "server", position: 1})

    {:ok, _view, html} = live(conn, "/reviews/#{review.id}/tools")
    assert html =~ ~s(name="githubRepository")
    assert html =~ "Server · acme/server"
  end
end
