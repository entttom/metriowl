defmodule MetriOwl.Settings.GithubHooksTest do
  # Change add-github-issues-inbox, groups 3 and 4: manifest with webhook, stored secrets, retrofitting an existing
  # app, the setup checklist and the user authorization (state, code exchange, renewal, removal).
  use MetriOwl.DataCase, async: false

  require Ash.Query
  import MetriOwl.SettingsFixtures

  alias MetriOwl.{Crypto, Tenancy}
  alias MetriOwl.Settings.{GithubApp, GithubAppConfig, GithubUserAuth, GithubUserConnection, GithubWebhookSetup}

  @origin "https://metriowl.example.com"

  setup do
    tenant = TestTenants.a()
    admin = user_fixture(tenant, %{role: "admin"})
    editor = user_fixture(tenant, %{role: "editor"})

    %{
      tenant: tenant,
      admin: admin,
      editor: editor,
      admin_actor: actor(tenant, admin),
      editor_actor: actor(tenant, editor)
    }
  end

  defp config(tenant), do: GithubApp.get_config(tenant.id)

  defp audits(tenant, event) do
    MetriOwl.Accounts.AuditLog
    |> Ash.Query.filter(event == ^event)
    |> Ash.read!(Tenancy.system_opts(tenant.id))
  end

  defp read_body(conn) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    {conn, body}
  end

  describe "manifest and conversion" do
    test "an https instance gets webhook, events and callback; plain http none", %{tenant: tenant} do
      manifest = GithubApp.manifest(tenant.id, @origin)
      assert manifest.hook_attributes.url == "#{@origin}/api/github-app/webhook/#{tenant.id}"
      assert manifest.hook_attributes.active
      assert manifest.default_events == ["issues", "issue_comment"]
      assert manifest.callback_urls == ["#{@origin}/api/github-app/oauth/callback"]
      assert manifest.default_permissions == %{issues: "write"}

      plain = GithubApp.manifest(tenant.id, "http://localhost:4000")
      refute Map.has_key?(plain, :hook_attributes)
      assert plain.default_events == []
    end

    test "the conversion keeps client secret and webhook secret encrypted", %{tenant: tenant} do
      pem = JOSE.JWK.generate_key({:rsa, 2048}) |> JOSE.JWK.to_pem() |> elem(1)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        Req.Test.json(conn, %{
          "id" => 99,
          "client_id" => "Iv1.new",
          "slug" => "metriowl-new",
          "pem" => pem,
          "client_secret" => "cs-from-github",
          "webhook_secret" => "whs-from-github",
          "owner" => %{"login" => "acme"}
        })
      end)

      assert {:ok, _} = GithubApp.convert_manifest(tenant.id, "code-1")
      config = config(tenant)
      assert {:ok, "cs-from-github"} = Crypto.decrypt_secret(tenant.id, config.client_secret_encrypted)
      assert GithubWebhookSetup.webhook_secret(tenant.id) == "whs-from-github"
      refute config.client_secret_encrypted =~ "cs-from-github"
    end
  end

  describe "retrofitting an existing app" do
    test "set up webhook: sends address and a new secret, stores the secret, audits the address", ctx do
      %{tenant: tenant, admin_actor: admin} = ctx
      github_app_fixture(tenant, webhook_secret: nil)
      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        {conn, body} = read_body(conn)

        send(
          test_pid,
          {:github, conn.method, conn.request_path, Jason.decode!(body),
           Plug.Conn.get_req_header(conn, "authorization")}
        )

        Req.Test.json(conn, %{"url" => "x"})
      end)

      assert {:ok, url} = GithubWebhookSetup.configure_webhook(admin, @origin)
      assert url == "#{@origin}/api/github-app/webhook/#{tenant.id}"
      assert_received {:github, "PATCH", "/app/hook/config", body, ["Bearer " <> _jwt]}
      assert body["url"] == url
      assert body["content_type"] == "json"
      secret = body["secret"]
      assert byte_size(secret) >= 32
      assert GithubWebhookSetup.webhook_secret(tenant.id) == secret

      assert [event] = audits(tenant, "settings.github_webhook_configured")
      refute inspect(event.detail) =~ secret
    end

    test "editors may not, and a GitHub error keeps the old secret", ctx do
      %{tenant: tenant} = ctx
      github_app_fixture(tenant)
      assert {:error, %MetriOwl.UserError{}} = GithubWebhookSetup.configure_webhook(ctx.editor_actor, @origin)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 403, "secret upstream text") end)
      assert {:error, error} = GithubWebhookSetup.configure_webhook(ctx.admin_actor, @origin)
      refute error.en =~ "secret upstream text"
      assert GithubWebhookSetup.webhook_secret(tenant.id) == "webhook-secret-1"

      # an app without an active webhook: GitHub answers 404, the hint says what to do on GitHub
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 404, "Not Found") end)
      assert {:error, error} = GithubWebhookSetup.configure_webhook(ctx.admin_actor, @origin)
      assert error.en =~ "Active"
      assert error.de =~ "Webhook-Adresse"

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 500, "boom") end)
      assert {:error, error} = GithubWebhookSetup.configure_webhook(ctx.admin_actor, @origin)
      assert error.en =~ "HTTP 500"
      refute error.en =~ "boom"
    end

    test "without an app nothing can be set up", ctx do
      assert {:error, %MetriOwl.UserError{}} = GithubWebhookSetup.configure_webhook(ctx.admin_actor, @origin)
      assert {:error, %MetriOwl.UserError{}} = GithubWebhookSetup.save_client_secret(ctx.admin_actor, "x")
    end

    test "client secret: admins only, format checked, stored encrypted, audited", ctx do
      %{tenant: tenant} = ctx
      github_app_fixture(tenant, client_secret: nil)
      secret = String.duplicate("a1", 20)

      assert {:error, _} = GithubWebhookSetup.save_client_secret(ctx.editor_actor, secret)
      assert {:error, _} = GithubWebhookSetup.save_client_secret(ctx.admin_actor, "short")
      assert {:error, _} = GithubWebhookSetup.save_client_secret(ctx.admin_actor, String.duplicate("a", 30) <> " x")
      assert {:error, _} = GithubUserAuth.authorize_url(ctx.admin_actor, "/security", @origin)

      assert :ok = GithubWebhookSetup.save_client_secret(ctx.admin_actor, "  " <> secret <> "\n")

      assert {:ok, %{client_secret: ^secret, client_id: "Iv1.testclient"}} =
               GithubWebhookSetup.client_credentials(tenant.id)

      assert [_] = audits(tenant, "settings.github_client_secret_saved")
    end

    test "status: webhook address, missing events, secrets and last event", %{tenant: tenant} do
      github_app_fixture(tenant)
      url = GithubWebhookSetup.webhook_url(tenant.id, @origin)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        case conn.request_path do
          "/app" -> Req.Test.json(conn, %{"events" => ["issues"]})
          "/app/hook/config" -> Req.Test.json(conn, %{"url" => url})
        end
      end)

      status = GithubWebhookSetup.status(tenant.id, @origin)
      assert status.hook == :ok
      assert status.events == {:missing, ["issue_comment"]}
      assert status.client_secret and status.webhook_secret
      assert is_nil(status.last_event_at)
      assert status.callback_url == "#{@origin}/api/github-app/oauth/callback"

      :ok = GithubWebhookSetup.record_event(tenant.id)
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 500, "") end)
      status = GithubWebhookSetup.status(tenant.id, @origin)
      assert %DateTime{} = status.last_event_at
      assert status.hook == :unknown and status.events == :unknown
    end

    test "status: another address is reported", %{tenant: tenant} do
      github_app_fixture(tenant)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        case conn.request_path do
          "/app" -> Req.Test.json(conn, %{"events" => ["issues", "issue_comment", "push"]})
          "/app/hook/config" -> Req.Test.json(conn, %{"url" => "https://elsewhere.example.com/hook"})
        end
      end)

      assert %{hook: :wrong_url, events: :ok} = GithubWebhookSetup.status(tenant.id, @origin)
    end
  end

  describe "user authorization" do
    test "authorize URL carries client id, callback and a signed state bound to tenant and user", ctx do
      %{tenant: tenant, editor: editor} = ctx
      github_app_fixture(tenant)

      assert {:ok, url} = GithubUserAuth.authorize_url(ctx.editor_actor, "/support/abc", @origin)
      uri = URI.parse(url)
      assert uri.host == "github.com" and uri.path == "/login/oauth/authorize"
      query = URI.decode_query(uri.query)
      assert query["client_id"] == "Iv1.testclient"
      assert query["redirect_uri"] == "#{@origin}/api/github-app/oauth/callback"

      state = query["state"]
      assert :error = GithubUserAuth.consume_state(state, tenant.id, ctx.admin.id)
      assert :error = GithubUserAuth.consume_state(state, TestTenants.b().id, editor.id)
      assert :error = GithubUserAuth.consume_state(state <> "x", tenant.id, editor.id)
      assert {:ok, "/support/abc"} = GithubUserAuth.consume_state(state, tenant.id, editor.id)
      # single use
      assert :error = GithubUserAuth.consume_state(state, tenant.id, editor.id)
    end

    test "the state expires after ten minutes and only local return paths survive", %{tenant: tenant, editor: editor} do
      old = System.system_time(:millisecond) - 11 * 60_000
      state = GithubUserAuth.create_state(tenant.id, editor.id, "/security", old)
      assert :error = GithubUserAuth.consume_state(state, tenant.id, editor.id)

      assert GithubUserAuth.safe_return("//evil.example.com") == "/security"
      assert GithubUserAuth.safe_return("https://evil.example.com") == "/security"
      assert GithubUserAuth.safe_return("/\\evil") == "/security"
      assert GithubUserAuth.safe_return("/support/1?x=2") == "/support/1?x=2"
    end

    test "completing stores the connection encrypted and audits the login", ctx do
      %{tenant: tenant, editor: editor} = ctx
      github_app_fixture(tenant)
      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        case conn.request_path do
          "/login/oauth/access_token" ->
            {conn, body} = read_body(conn)
            send(test_pid, {:exchange, URI.decode_query(body)})

            Req.Test.json(conn, %{
              "access_token" => "ghu_new",
              "expires_in" => 28_800,
              "refresh_token" => "ghr_new",
              "refresh_token_expires_in" => 15_811_200
            })

          "/user" ->
            Req.Test.json(conn, %{"id" => 4242, "login" => "editor-gh"})
        end
      end)

      # A comment of this account that was taken over before it was connected.
      app = app_fixture(tenant, %{github_repo: "acme/app-public"})
      conversation = MetriOwl.SupportFixtures.github_conversation_fixture(tenant, app)

      earlier =
        MetriOwl.Fixtures.create!(tenant, MetriOwl.Support.Message, %{
          conversation_id: conversation.id,
          app_id: app.id,
          author_kind: "user",
          body: "My answer",
          external_id: "comment:1",
          external_author: "editor-gh"
        })

      assert {:ok, _} = GithubUserAuth.complete(ctx.editor_actor, "the-code", @origin)

      assert %{author_kind: "team", author_user_id: author} =
               Ash.get!(MetriOwl.Support.Message, earlier.id, Tenancy.system_opts(tenant.id))

      assert author == editor.id
      assert_received {:exchange, params}
      assert params["code"] == "the-code"
      assert params["client_secret"] == "client-secret-1"

      assert %{github_login: "editor-gh", github_user_id: 4242} = GithubUserAuth.connection(tenant.id, editor.id)
      assert {:ok, %{token: "ghu_new", login: "editor-gh"}} = GithubUserAuth.token(tenant.id, editor.id)
      assert GithubUserAuth.team_accounts(tenant.id) == %{4242 => editor.id}

      [row] = Ash.read!(GithubUserConnection, Tenancy.system_opts(tenant.id))
      refute row.access_token_encrypted =~ "ghu_new"
      assert [event] = audits(tenant, "settings.github_account_connected")
      refute inspect(event.detail) =~ "ghu_new"
    end

    test "a refused code stores nothing and shows no GitHub wording", ctx do
      github_app_fixture(ctx.tenant)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        Req.Test.json(conn, %{"error" => "bad_verification_code", "error_description" => "upstream words"})
      end)

      assert {:error, error} = GithubUserAuth.complete(ctx.editor_actor, "bad", @origin)
      refute error.en =~ "upstream"
      assert is_nil(GithubUserAuth.connection(ctx.tenant.id, ctx.editor.id))
    end

    test "an expiring token is renewed once with the refresh token", ctx do
      %{tenant: tenant, editor: editor} = ctx
      github_app_fixture(tenant)
      github_connection_fixture(tenant, editor, access_expires_at: DateTime.add(DateTime.utc_now(), 30, :second))
      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        {conn, body} = read_body(conn)
        send(test_pid, {:refresh, URI.decode_query(body)})
        Req.Test.json(conn, %{"access_token" => "ghu_renewed", "expires_in" => 28_800, "refresh_token" => "ghr_2"})
      end)

      assert {:ok, %{token: "ghu_renewed"}} = GithubUserAuth.token(tenant.id, editor.id)
      assert_received {:refresh, %{"grant_type" => "refresh_token", "refresh_token" => "ghr_refresh"}}
      # fresh now: no second renewal
      assert {:ok, %{token: "ghu_renewed"}} = GithubUserAuth.token(tenant.id, editor.id)
      refute_received {:refresh, _}
    end

    test "two parallel calls renew only once", ctx do
      %{tenant: tenant, editor: editor} = ctx
      github_app_fixture(tenant)
      github_connection_fixture(tenant, editor, access_expires_at: DateTime.add(DateTime.utc_now(), -60, :second))
      {:ok, counter} = Agent.start_link(fn -> 0 end)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        n = Agent.get_and_update(counter, &{&1 + 1, &1 + 1})
        Process.sleep(50)
        Req.Test.json(conn, %{"access_token" => "ghu_r#{n}", "expires_in" => 28_800, "refresh_token" => "ghr_r#{n}"})
      end)

      results =
        1..2
        |> Enum.map(fn _ -> Task.async(fn -> GithubUserAuth.token(tenant.id, editor.id) end) end)
        |> Task.await_many(5_000)

      assert [{:ok, %{token: "ghu_r1"}}, {:ok, %{token: "ghu_r1"}}] = results
      assert Agent.get(counter, & &1) == 1
    end

    test "a refused renewal deletes the connection", ctx do
      %{tenant: tenant, editor: editor} = ctx
      github_app_fixture(tenant)
      github_connection_fixture(tenant, editor, access_expires_at: DateTime.add(DateTime.utc_now(), -60, :second))
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Req.Test.json(conn, %{"error" => "bad_refresh_token"}) end)

      assert {:error, :reconnect} = GithubUserAuth.token(tenant.id, editor.id)
      assert {:error, :not_connected} = GithubUserAuth.token(tenant.id, editor.id)
    end

    test "disconnect removes only the own connection and audits it", ctx do
      %{tenant: tenant, editor: editor, admin: admin} = ctx
      github_connection_fixture(tenant, editor)
      github_connection_fixture(tenant, admin, github_user_id: 7002, login: "admin-gh")

      assert :ok = GithubUserAuth.disconnect(ctx.editor_actor)
      assert is_nil(GithubUserAuth.connection(tenant.id, editor.id))
      assert %{github_login: "admin-gh"} = GithubUserAuth.connection(tenant.id, admin.id)
      assert [_] = audits(tenant, "settings.github_account_disconnected")
    end
  end

  test "removing the GitHub App deletes its secrets and every connection", ctx do
    %{tenant: tenant, editor: editor} = ctx
    github_app_fixture(tenant)
    github_connection_fixture(tenant, editor)

    assert :ok = GithubApp.remove_config(tenant.id, ctx.admin_actor)
    assert is_nil(config(tenant))
    assert [] = Ash.read!(GithubAppConfig, Tenancy.system_opts(tenant.id))
    assert [] = Ash.read!(GithubUserConnection, Tenancy.system_opts(tenant.id))
    assert is_nil(GithubWebhookSetup.webhook_secret(tenant.id))
  end
end
