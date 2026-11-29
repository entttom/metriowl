defmodule MetriOwlWeb.Auth.ApiPermissionsLiveTest do
  @moduledoc "Permission matrix page `/settings/api/permissions` and the matrix-filtered token form."
  use MetriOwlWeb.ConnCase, async: false

  alias MetriOwl.Auth.Permissions

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, admin: TestTenants.admin(tenant)}
  end

  test "shows every permission per role, cells below the minimum role are disabled", %{tenant: t, admin: admin} do
    {:ok, view, html} = live(log_in_user(build_conn(), t, admin), "/settings/api/permissions")

    for name <- Permissions.names(), do: assert(html =~ name)
    assert has_element?(view, ~s(input[type=checkbox][name="cells[users:manage][admin]"]))
    refute has_element?(view, ~s(input[type=checkbox][name="cells[users:manage][editor]"]))
    assert has_element?(view, ~s(input[type=checkbox][name="cells[reviews:read][viewer]"][checked]))
    refute has_element?(view, ~s(input[type=checkbox][name="cells[users:manage][admin]"][checked]))
    assert html =~ "Mindestrolle" or html =~ "Needs at least"
  end

  test "saving needs a step-up, is audited and applies", %{tenant: t, admin: admin} do
    {:ok, view, _} = live(log_in_user(build_conn(), t, admin), "/settings/api/permissions")
    cells = %{"cells" => %{"users:manage" => %{"admin" => "true"}, "sales:read" => %{"viewer" => "false"}}}

    html = view |> element("#matrix-form") |> render_submit(cells)
    assert html =~ "Bitte bestätige diese Aktion"
    refute Permissions.allowed?(Permissions.matrix(t.id), "users:manage", "admin")

    html = view |> element("#matrix-form") |> render_submit(Map.put(cells, "stepUpPassword", TestTenants.password()))
    assert html =~ "Berechtigungen gespeichert."
    m = Permissions.matrix(t.id)
    assert Permissions.allowed?(m, "users:manage", "admin")
    refute Permissions.allowed?(m, "sales:read", "viewer")
    assert has_element?(view, ~s(input[type=checkbox][name="cells[users:manage][admin]"][checked]))

    html = view |> element("#matrix-form") |> render_submit(%{"reset" => "true"})
    assert html =~ "Berechtigungen gespeichert."
    refute Permissions.allowed?(Permissions.matrix(t.id), "users:manage", "admin")
  end

  test "a cell below the minimum role is refused even when sent", %{tenant: t, admin: admin} do
    {:ok, view, _} = live(log_in_user(build_conn(), t, admin) |> with_step_up(), "/settings/api/permissions")
    html = view |> element("#matrix-form") |> render_submit(%{"cells" => %{"users:manage" => %{"editor" => "true"}}})
    assert html =~ "Mindestrolle"
    refute Permissions.allowed?(Permissions.matrix(t.id), "users:manage", "editor")
  end

  test "editors and viewers cannot open it", %{tenant: t} do
    editor = user_fixture(t, %{role: "editor"})
    assert {:error, {:redirect, %{to: "/"}}} = live(log_in_user(build_conn(), t, editor), "/settings/api/permissions")
  end

  test "the overview links to the matrix", %{tenant: t, admin: admin} do
    {:ok, _view, html} = live(log_in_user(build_conn(), t, admin), "/settings/api")
    assert html =~ ~s(id="api-permissions-row")
  end

  test "the token form offers what the matrix allows for the chosen user's role", %{tenant: t, admin: admin} do
    viewer = user_fixture(t, %{role: "viewer", display_name: "Vera Viewer"})
    {:ok, view, _} = live(log_in_user(build_conn(), t, admin), "/settings/api/tokens")

    view |> form("#token-form") |> render_change(%{"userId" => viewer.id})
    assert has_element?(view, ~s(#token-scopes input[value="reviews:read"]))
    refute has_element?(view, ~s(#token-scopes input[value="reviews:write"]))
    refute has_element?(view, ~s(#token-scopes input[value="users:manage"]))

    MetriOwl.Fixtures.create!(t, MetriOwl.Auth.ApiPermission, %{
      permission: "users:manage",
      role: "admin",
      allowed: true
    })

    view |> form("#token-form") |> render_change(%{"userId" => admin.id})
    assert has_element?(view, ~s(#token-scopes input[value="users:manage"]))
    assert has_element?(view, ~s(#token-scopes input[value="reviews:write"]))
  end

  test "a manage token without expiry is refused, with expiry created", %{tenant: t, admin: admin} do
    MetriOwl.Fixtures.create!(t, MetriOwl.Auth.ApiPermission, %{permission: "apps:manage", role: "admin", allowed: true})

    {:ok, view, _} = live(log_in_user(build_conn(), t, admin) |> with_step_up(), "/settings/api/tokens")
    view |> form("#token-form") |> render_change(%{"userId" => admin.id})

    html =
      view
      |> element("#token-form")
      |> render_submit(%{"name" => "ops", "userId" => admin.id, "scopes" => ["apps:manage"]})

    assert html =~ "90 Tagen"

    expires = Date.utc_today() |> Date.add(30) |> Date.to_iso8601()

    html =
      view
      |> element("#token-form")
      |> render_submit(%{"name" => "ops", "userId" => admin.id, "scopes" => ["apps:manage"], "expiresAt" => expires})

    assert html =~ "Neuer MetriOwl API-Token"
  end
end
