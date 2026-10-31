defmodule ReviewRelayWeb.SecurityReview.Finding01LiveRevocationTest do
  # Security review finding 1: open LiveViews must not keep a role, app access or tenant lost after mount.
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.Auth.{StepUp, Users}
  alias ReviewRelay.Tenancy

  setup do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    {admin_actor, _} = session_actor(tenant, admin)
    StepUp.start_window(admin_actor)
    %{tenant: tenant, admin: admin, admin_actor: admin_actor}
  end

  defp update_params(user, attrs) do
    Map.merge(
      %{
        "userId" => user.id,
        "displayName" => user.display_name,
        "email" => user.email,
        "role" => user.role,
        "enabled" => "true",
        "accessAllApps" => if(user.access_all_apps, do: "true", else: "false"),
        "appIds" => []
      },
      attrs
    )
  end

  test "finding 1: demoting an admin ends the admin's open LiveViews", %{tenant: tenant, admin_actor: actor} do
    other = user_fixture(tenant, %{role: "admin"})
    {:ok, view, _html} = live(log_in_user(build_conn(), tenant, other), "/users")

    assert {:ok, _} = Users.update(actor, update_params(other, %{"role" => "viewer"}), nil)
    assert_redirect(view, "/login")
  end

  test "finding 1: disabling a user ends the open LiveViews", %{tenant: tenant, admin_actor: actor} do
    user = user_fixture(tenant)
    {:ok, view, _html} = live(log_in_user(build_conn(), tenant, user), "/reviews")

    assert {:ok, _} = Users.update(actor, update_params(user, %{"enabled" => "false"}), nil)
    assert_redirect(view, "/login")
  end

  test "finding 1: an app-access change reloads the open LiveViews", %{tenant: tenant, admin_actor: actor} do
    app = app_fixture(tenant)
    user = user_fixture(tenant, %{access_all_apps: true})
    {:ok, view, _html} = live(log_in_user(build_conn(), tenant, user), "/reviews")

    assert {:ok, _} =
             Users.update(actor, update_params(user, %{"accessAllApps" => "false", "appIds" => [app.id]}), nil)

    assert_redirect(view, "/reviews")
  end

  test "finding 1: every event re-verifies the session (role changed without a broadcast)", %{tenant: tenant} do
    other = user_fixture(tenant, %{role: "admin"})
    {:ok, view, _html} = live(log_in_user(build_conn(), tenant, other), "/users")

    other
    |> Ash.Changeset.for_update(:update_account, %{role: "editor"})
    |> Ash.update!(Tenancy.system_opts(tenant.id))

    assert {:error, {:redirect, %{to: "/login"}}} = render_hook(view, "anything", %{})
  end

  test "finding 1: events refresh the actor's app access", %{tenant: tenant} do
    app = app_fixture(tenant)
    user = user_fixture(tenant, %{access_all_apps: true})
    {:ok, view, _html} = live(log_in_user(build_conn(), tenant, user), "/reviews")

    user
    |> Ash.Changeset.for_update(:update_account, %{access_all_apps: false})
    |> Ash.update!(Tenancy.system_opts(tenant.id))

    _ = render_hook(view, "filter", %{"q" => "x"})
    assert %{app_ids: []} = :sys.get_state(view.pid).socket.assigns.current_actor
    refute ReviewRelay.Actor.can_access_app?(:sys.get_state(view.pid).socket.assigns.current_actor, app.id)
  end

  test "finding 1: disabling the tenant ends its open LiveViews", %{tenant: tenant} do
    user = user_fixture(tenant)
    {:ok, view, _html} = live(log_in_user(build_conn(), tenant, user), "/reviews")

    assert {:ok, _} = ReviewRelay.Tenants.set_enabled(tenant, false)
    assert_redirect(view, "/login")
  end

  test "finding 1: step-up re-checks the stored role, also inside the window", %{tenant: tenant} do
    other = user_fixture(tenant, %{role: "admin"})
    {actor, _} = session_actor(tenant, other)
    assert :ok = StepUp.verify(actor, %{"stepUpPassword" => TestTenants.password()}, "203.0.113.1")

    other
    |> Ash.Changeset.for_update(:update_account, %{role: "editor"})
    |> Ash.update!(Tenancy.system_opts(tenant.id))

    assert StepUp.active?(actor)
    assert {:error, error} = StepUp.verify(actor, %{}, "203.0.113.1")
    assert error == StepUp.forbidden_error()

    assert {:error, ^error} =
             StepUp.verify(actor, %{"stepUpPassword" => TestTenants.password()}, "203.0.113.1")

    assert %User{role: "editor"} = Ash.get!(User, other.id, Tenancy.system_opts(tenant.id))
  end
end
