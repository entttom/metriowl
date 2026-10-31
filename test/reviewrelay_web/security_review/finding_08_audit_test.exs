defmodule ReviewRelayWeb.SecurityReview.Finding08AuditTest do
  # Security review finding 8: failed logins/MFA, step-up outcomes, logout and collaboration changes are audited.
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Auth.{Login, StepUp}
  alias ReviewRelay.Insights.CollaborationChannels

  defp tenant_events(tenant) do
    ReviewRelay.Accounts.AuditLog
    |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
    |> Enum.map(&{&1.event, &1.entity_id, &1.detail && Jason.decode!(&1.detail)})
  end

  defp control_actions do
    ReviewRelay.Control.ControlAuditLog |> Ash.read!(actor: ReviewRelay.Actor.system()) |> Enum.map(& &1.action)
  end

  test "finding 8: failed password and 2FA attempts of a known account are audited", %{conn: conn} do
    server_admin_fixture()
    tenant = TestTenants.a()
    user = user_fixture(tenant)

    post(conn, "/api/auth/login", %{"email" => user.email, "password" => "wrong-password"})
    assert {"user.login_failed", user.id, %{"failures" => 1, "locked" => false}} in tenant_events(tenant)

    enable_totp!({:tenant, tenant.id, user.id})
    assert {:error, :wrong_code} = Login.tenant_mfa(tenant.id, user.id, "abc", "203.0.113.5")
    assert Enum.any?(tenant_events(tenant), &match?({"user.mfa_failed", _, %{"failures" => 1}}, &1))
  end

  test "finding 8: server-admin login and MFA failures go to the control audit log" do
    admin = server_admin_fixture()
    assert {:error, :invalid} = Login.server(admin.email, "wrong-password", "203.0.113.6")
    enable_totp!({:server, admin.id})
    assert {:error, :wrong_code} = Login.server_mfa(admin.id, "abc", "203.0.113.6")
    assert "server_admin.login_failed" in control_actions()
    assert "server_admin.mfa_failed" in control_actions()
  end

  test "finding 8: step-up success, failure and lockout are audited" do
    tenant = TestTenants.a()
    user = user_fixture(tenant, %{role: "admin"})
    {actor, _} = session_actor(tenant, user)

    assert {:error, _} = StepUp.verify(actor, %{"stepUpPassword" => "wrong"}, "203.0.113.7")
    assert :ok = StepUp.verify(actor, %{"stepUpPassword" => TestTenants.password()}, "203.0.113.7")

    for _ <- 1..ReviewRelay.Auth.LoginThrottle.max_failures() do
      StepUp.verify_tenant(tenant.id, user.id, %{password: "wrong"}, "203.0.113.8")
    end

    StepUp.verify_tenant(tenant.id, user.id, %{password: TestTenants.password()}, "203.0.113.8")
    events = tenant_events(tenant)

    assert Enum.any?(events, &match?({"user.step_up_failed", _, %{"locked" => false}}, &1))
    assert Enum.any?(events, &match?({"user.step_up_succeeded", _, _}, &1))
    assert Enum.any?(events, &match?({"user.step_up_failed", _, %{"locked" => true}}, &1))
    assert Enum.any?(events, &match?({"user.step_up_blocked", _, _}, &1))
  end

  test "finding 8: logout is audited", %{conn: conn} do
    tenant = TestTenants.a()
    user = user_fixture(tenant)
    conn |> log_in_user(tenant, user) |> post("/api/auth/logout")
    assert Enum.any?(tenant_events(tenant), &match?({"user.logout", id, _} when id == user.id, &1))

    admin = server_admin_fixture()
    build_conn() |> log_in_server_admin(admin) |> post("/api/auth/logout")
    assert "server_admin.logout" in control_actions()
  end

  test "finding 8: linking a collaboration user and deleting a channel are audited" do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    actor = actor(tenant, admin)

    {:ok, id} =
      CollaborationChannels.save(actor, %{name: "Team", kind: "slack", webhook: "https://hooks.slack.example/x"})

    assert :ok = CollaborationChannels.link_user(actor, id, "U123", admin.id)
    assert :ok = CollaborationChannels.delete(actor, id)

    events = tenant_events(tenant)
    assert Enum.any?(events, &match?({"collaboration.user_linked", ^id, %{"externalUserId" => "U123"}}, &1))
    assert Enum.any?(events, &match?({"collaboration.channel_deleted", ^id, _}, &1))
  end
end
