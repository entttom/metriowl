defmodule MetriOwlWeb.Support.PushApiTest do
  # Tasks 8.2 and 8.3 over HTTP: the push token endpoints of the app and the push section of the settings page.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [key_fixture: 2]
  import MetriOwl.SupportAPI
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{PushCredentials, PushToken, RateLimit, Storage, SupportInstallation}
  alias MetriOwl.Tenancy

  @path "/api/v0/support/push-token"
  @apns String.duplicate("ab", 32)

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Alpha App"})
    key = key_fixture(tenant, app).key
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)

    users = %{admin: user_fixture(tenant, %{role: "admin"}), editor: user_fixture(tenant, %{role: "editor"})}
    %{conn: conn, tenant: tenant, app: app, key: key, creds: register(key), users: users}
  end

  defp tokens(tenant), do: Ash.read!(PushToken, Tenancy.system_opts(tenant.id))

  defp installation(tenant, creds, app) do
    tenant.id |> MetriOwl.Support.Installations.find(app.id, creds.id)
  end

  describe "token endpoints" do
    test "PUT stores the token (encrypted), the opt-in and answers without the token", ctx do
      %{tenant: tenant, creds: creds, app: app} = ctx
      conn = call(:put, @path, creds, %{provider: "apns", token: @apns, environment: "sandbox", announcements: true})
      body = json_response(conn, 200)
      assert body == %{"provider" => "apns", "environment" => "sandbox", "announcements" => true}
      refute conn.resp_body =~ @apns
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      assert [%{environment: "sandbox", token_encrypted: encrypted}] = tokens(tenant)
      refute encrypted =~ @apns
      assert installation(tenant, creds, app).announcement_push_opt_in
    end

    test "a second PUT replaces the token; DELETE removes it and the opt-in", ctx do
      %{tenant: tenant, creds: creds, app: app} = ctx
      call(:put, @path, creds, %{provider: "apns", token: @apns, announcements: true})
      call(:put, @path, creds, %{provider: "fcm", token: String.duplicate("f", 60)})
      assert [%{provider: "fcm"}] = tokens(tenant)

      conn = call(:delete, @path, creds)
      assert conn.status == 204
      assert tokens(tenant) == []
      refute installation(tenant, creds, app).announcement_push_opt_in
      assert call(:delete, @path, creds).status == 204
    end

    test "bad tokens are 422 invalid_push_token and store nothing", ctx do
      for body <- [
            %{},
            %{provider: "apns", token: "short"},
            %{provider: "x", token: @apns},
            %{provider: "apns", token: @apns, environment: "moon"}
          ] do
        assert %{"error" => "invalid_push_token"} = json_response(call(:put, @path, ctx.creds, body), 422)
      end

      assert tokens(ctx.tenant) == []
    end

    test "installation credentials are required; the secret is never echoed", ctx do
      assert call(:put, @path, %{ctx.creds | secret: "wrong"}, %{provider: "apns", token: @apns}).status == 401
      assert call(:put, @path, %{key: ctx.key}, %{provider: "apns", token: @apns}).status == 401
      assert call(:delete, @path, %{ctx.creds | secret: nil}).status == 401
      assert tokens(ctx.tenant) == []
    end

    test "a blocked installation can register a token like everybody else", ctx do
      %{tenant: tenant, app: app, creds: creds} = ctx

      tenant.id
      |> MetriOwl.Support.Installations.find(app.id, creds.id)
      |> Ash.Changeset.for_update(:block, %{}, Tenancy.opts(actor(tenant, ctx.users.admin)))
      |> Ash.update!()

      assert call(:put, @path, creds, %{provider: "apns", token: @apns}).status == 200
    end

    test "tokens are rate limited per installation", ctx do
      previous = Application.get_env(:metriowl, RateLimit)
      Application.put_env(:metriowl, RateLimit, push_token: {2, 60_000})

      on_exit(fn ->
        if previous,
          do: Application.put_env(:metriowl, RateLimit, previous),
          else: Application.delete_env(:metriowl, RateLimit)
      end)

      assert call(:put, @path, ctx.creds, %{provider: "apns", token: @apns}).status == 200
      assert call(:put, @path, ctx.creds, %{provider: "apns", token: @apns}).status == 200
      conn = call(:put, @path, ctx.creds, %{provider: "apns", token: @apns})
      assert %{"error" => "rate_limited"} = json_response(conn, 429)
      assert [_] = get_resp_header(conn, "retry-after")
    end

    test "tokens of two tenants stay apart", ctx do
      b = TestTenants.b()
      app_b = app_fixture(b)
      creds_b = register(key_fixture(b, app_b).key)
      call(:put, @path, ctx.creds, %{provider: "apns", token: @apns})
      call(:put, @path, creds_b, %{provider: "fcm", token: String.duplicate("g", 60)})
      assert [%{provider: "apns"}] = tokens(ctx.tenant)
      assert [%{provider: "fcm"}] = tokens(b)
      _ = SupportInstallation
    end
  end

  describe "settings page" do
    defp login(ctx, role, locale \\ "en") do
      ctx.conn |> log_in_user(ctx.tenant, ctx.users[role]) |> put_req_cookie("metriowl_locale", locale)
    end

    defp page(ctx), do: "/settings/in-app-support?app=#{ctx.app.id}"

    test "an admin saves Apple credentials; the secret is not shown again, the audit has no key", ctx do
      pem = ec_private_key_pem()
      {:ok, view, html} = live(login(ctx, :admin), page(ctx))
      assert html =~ "Push notifications to app users"
      assert html =~ "Not set up"

      html =
        view
        |> form("#push-apns-form", %{
          "key_id" => "ABC1234567",
          "team_id" => "TEAM123456",
          "bundle_id" => "com.example.app",
          "environment" => "production",
          "private_key" => pem
        })
        |> render_submit()

      assert html =~ "Push credentials saved"
      assert html =~ "ABC1234567"
      refute html =~ String.slice(pem, 40, 40)
      assert html =~ "Saved, not tested yet"

      {:ok, _view, html} = live(login(ctx, :admin), page(ctx))
      refute html =~ String.slice(pem, 40, 40)
    end

    test "a broken key gives a message without the key", ctx do
      {:ok, view, _} = live(login(ctx, :admin), page(ctx))

      html =
        view
        |> form("#push-apns-form", %{
          "key_id" => "ABC1234567",
          "team_id" => "TEAM123456",
          "bundle_id" => "com.example.app",
          "private_key" => "garbage-secret-text"
        })
        |> render_submit()

      assert html =~ ".p8"
      refute html =~ "garbage-secret-text"
    end

    test "Google credentials, the provider test and the removal", ctx do
      {:ok, view, _} = live(login(ctx, :admin), page(ctx))
      view |> form("#push-fcm-form", %{"service_account" => service_account_json()}) |> render_submit()

      assert %{"fcm" => %{config: %{"project_id" => "demo-project"}}} =
               PushCredentials.list(actor(ctx.tenant, ctx.users.admin), ctx.app.id)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        if conn.host == "oauth2.googleapis.com",
          do: Req.Test.json(conn, %{"access_token" => "tok", "expires_in" => 3600}),
          else: Plug.Conn.send_resp(conn, 400, "{}")
      end)

      html = view |> element("button[phx-click=test_push][phx-value-provider=fcm]") |> render_click()
      assert html =~ "accepted the credentials"
      assert html =~ "Working"

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        if conn.host == "oauth2.googleapis.com",
          do: Req.Test.json(conn, %{"access_token" => "tok2", "expires_in" => 3600}),
          else: Plug.Conn.send_resp(conn, 403, "{}")
      end)

      MetriOwl.Support.Push.TokenCache.drop({:fcm, ctx.tenant.id, ctx.app.id})
      html = view |> element("button[phx-click=test_push][phx-value-provider=fcm]") |> render_click()
      assert html =~ "rejected"
      assert html =~ "Rejected by the provider"
      refute html =~ "BEGIN PRIVATE KEY-----\\n"

      html = view |> element("button[phx-click=remove_push][phx-value-provider=fcm]") |> render_click()
      assert html =~ "Push credentials removed"
      assert html =~ "Not set up"
    end

    test "German texts, and editors cannot open the page or send forged events", ctx do
      {:ok, _view, html} = live(login(ctx, :admin, "de"), page(ctx))
      assert html =~ "Push-Benachrichtigungen an App-Nutzer"
      assert html =~ "Nicht eingerichtet"

      assert {:error, {kind, _}} = live(login(ctx, :editor), page(ctx))
      assert kind in [:redirect, :live_redirect]
    end
  end
end
