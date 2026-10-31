defmodule ReviewRelayWeb.PushControllerTest do
  # Port of src/app/api/push/{public-key,subscribe,unsubscribe}/route.ts (+ push endpoint SSRF guard of security-test.ts).
  use ReviewRelayWeb.ConnCase, async: false

  alias ReviewRelay.Notifications.{Preferences, PushSubscription, WebPush}

  @keys %{"p256dh" => String.duplicate("a", 87), "auth" => String.duplicate("b", 22)}

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    user = user_fixture(tenant)
    on_exit(&ReviewRelay.TestDNS.reset/0)
    %{conn: log_in_user(conn, tenant, user), tenant: tenant, admin: admin, user: user}
  end

  defp enable_push(tenant, admin), do: {:ok, _} = WebPush.generate(actor(tenant, admin), "mailto:ops@example.com")

  defp subscriptions(tenant) do
    Ash.read!(PushSubscription, ReviewRelay.Tenancy.system_opts(tenant.id))
  end

  test "signed-out requests get 401 JSON" do
    conn = build_conn() |> init_test_session(%{})
    assert json_response(get(conn, "/api/push/public-key"), 401) == %{"error" => "Unauthorized"}
    assert json_response(post(conn, "/api/push/subscribe", %{}), 401)
    assert json_response(post(conn, "/api/push/unsubscribe", %{}), 401)
  end

  test "public key is only returned while push is enabled", %{conn: conn, tenant: tenant, admin: admin} do
    assert json_response(get(conn, "/api/push/public-key"), 200) == %{"enabled" => false, "publicKey" => nil}
    enable_push(tenant, admin)
    assert %{"enabled" => true, "publicKey" => key} = json_response(get(conn, "/api/push/public-key"), 200)
    assert key == WebPush.settings(tenant.id).public_key
  end

  test "subscribe: 409 while disabled, 413 when too large, 400 when incomplete", %{
    conn: conn,
    tenant: tenant,
    admin: admin
  } do
    body = %{"endpoint" => "https://push.example.com/a", "keys" => @keys}
    assert %{"error" => "Web Push ist nicht aktiviert."} = json_response(post(conn, "/api/push/subscribe", body), 409)

    enable_push(tenant, admin)

    big =
      conn
      |> put_req_header("content-type", "application/json")
      |> put_req_header("content-length", "40000")
      |> post("/api/push/subscribe", Jason.encode!(body))

    assert json_response(big, 413)

    assert %{"error" => "Push-Abonnement ist unvollständig."} =
             json_response(post(conn, "/api/push/subscribe", %{"endpoint" => "https://push.example.com/a"}), 400)
  end

  test "endpoint must be public HTTPS (push endpoint SSRF guard)", %{conn: conn, tenant: tenant, admin: admin} do
    enable_push(tenant, admin)
    ReviewRelay.TestDNS.put("push.internal.example", [{10, 0, 0, 7}])

    for endpoint <- ["http://push.example.com/a", "https://192.168.1.10/push", "https://push.internal.example/a"] do
      assert %{"error" => "Push-Benachrichtigungen konnten nicht aktiviert werden."} =
               json_response(post(conn, "/api/push/subscribe", %{"endpoint" => endpoint, "keys" => @keys}), 400)
    end

    assert subscriptions(tenant) == []
  end

  test "subscribe upserts by endpoint (moves it to the current user) and enables personal push", %{
    conn: conn,
    tenant: tenant,
    admin: admin,
    user: user
  } do
    enable_push(tenant, admin)
    body = %{"endpoint" => "https://push.example.com/shared", "keys" => @keys}
    admin_conn = log_in_user(build_conn(), tenant, admin)
    assert %{"ok" => true} = json_response(post(admin_conn, "/api/push/subscribe", body), 200)
    assert [%{user_id: admin_id}] = subscriptions(tenant)
    assert admin_id == admin.id

    assert %{"ok" => true} = json_response(post(conn, "/api/push/subscribe", body), 200)
    assert [%{user_id: user_id}] = subscriptions(tenant)
    assert user_id == user.id
    assert Preferences.for_user(tenant.id, user.id).push_enabled
  end

  test "unsubscribe returns the remaining count and turns push off at zero", %{
    conn: conn,
    tenant: tenant,
    admin: admin,
    user: user
  } do
    enable_push(tenant, admin)

    for path <- ["a", "b"] do
      post(conn, "/api/push/subscribe", %{"endpoint" => "https://push.example.com/#{path}", "keys" => @keys})
    end

    assert %{"ok" => true, "remaining" => 1} =
             json_response(post(conn, "/api/push/unsubscribe", %{"endpoint" => "https://push.example.com/a"}), 200)

    assert %{"remaining" => 0} = json_response(post(conn, "/api/push/unsubscribe", %{}), 200)
    refute Preferences.for_user(tenant.id, user.id).push_enabled
  end

  test "a user of tenant B cannot remove tenant A's subscriptions", %{conn: conn, tenant: tenant, admin: admin} do
    enable_push(tenant, admin)
    post(conn, "/api/push/subscribe", %{"endpoint" => "https://push.example.com/x", "keys" => @keys})
    other = TestTenants.b()
    conn_b = log_in_user(build_conn(), other, TestTenants.admin(other))
    assert %{"remaining" => 0} = json_response(post(conn_b, "/api/push/unsubscribe", %{}), 200)
    assert [_] = subscriptions(tenant)
  end
end
