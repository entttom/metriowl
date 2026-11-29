defmodule MetriOwlWeb.Settings.IntegrationAPIOperationsTest do
  @moduledoc """
  REST and MCP operations for integrations (`MetriOwl.Settings.IntegrationAPIOperations`,
  `MetriOwl.Settings.SourceAPIOperations`): webhooks and Slack/Teams channels with SSRF protection, support, issue,
  telemetry and status sources, the GitHub App; write-only secrets, `integrations:manage` and tenant isolation.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures

  alias MetriOwl.Notifications.{CollaborationChannel, CollaborationUserLink, WebhookEndpoint}
  alias MetriOwl.Public.TelemetryIntegration
  alias MetriOwl.Settings.{GithubAppConfig, IssueIntegration, ServiceStatusIntegration, SupportIntegration}
  alias MetriOwl.Tenancy

  setup do
    MetriOwl.TestDNS.reset()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant, name: "Integration App")
    %{tenant: tenant, admin: admin, app: app, token: full_token(tenant, admin)}
  end

  defp call(method, path, tenant, token, body \\ nil) do
    conn = build_conn() |> api_headers(tenant, token) |> put_req_header("accept", "application/json")

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp rows(tenant, resource), do: Ash.read!(resource, Tenancy.system_opts(tenant.id))

  describe "webhooks" do
    test "create shows the signing key once; list and get never return URL or secret", %{tenant: t, token: token} do
      conn =
        call(:post, "/v1/webhooks", t, token, %{
          name: "Ops",
          url: "https://hooks.example.com/metriowl?key=url-secret",
          events: ["review.created"]
        })

      assert %{"data" => %{"id" => id, "signingKey" => key, "events" => ["review.created"], "enabled" => true}} =
               json_response(conn, 201)

      assert is_binary(key) and byte_size(key) > 16
      refute conn.resp_body =~ "url-secret"

      list = call(:get, "/v1/webhooks", t, token)
      assert %{"data" => [%{"id" => ^id, "secretConfigured" => true} = item]} = json_response(list, 200)
      refute Map.has_key?(item, "signingKey")
      refute list.resp_body =~ key
      refute list.resp_body =~ "url-secret"

      get = call(:get, "/v1/webhooks/#{id}", t, token)
      assert %{"data" => %{"name" => "Ops"}} = json_response(get, 200)
      refute get.resp_body =~ key
    end

    test "private targets are refused like in the web", %{tenant: t, token: token} do
      for url <- ["https://10.0.0.5/hook", "https://localhost/hook", "https://metriowl.internal/hook"] do
        assert %{"error" => "unprocessable", "detail" => detail} =
                 call(:post, "/v1/webhooks", t, token, %{name: "Bad", url: url, events: ["*"]}) |> json_response(422)

        assert detail =~ "private"
      end

      assert rows(t, WebhookEndpoint) == []
    end

    test "update keeps the secret unless sent, delete removes it", %{tenant: t, token: token} do
      %{"data" => %{"id" => id}} =
        call(:post, "/v1/webhooks", t, token, %{name: "Ops", url: "https://hooks.example.com/a", events: ["*"]})
        |> json_response(201)

      [before] = rows(t, WebhookEndpoint)

      assert %{"data" => %{"name" => "Ops 2", "enabled" => false, "signingKeyChanged" => false} = data} =
               call(:put, "/v1/webhooks/#{id}", t, token, %{
                 name: "Ops 2",
                 url: "https://hooks.example.com/b",
                 events: ["incident.created"],
                 enabled: false
               })
               |> json_response(200)

      refute Map.has_key?(data, "signingKey")
      [after_update] = rows(t, WebhookEndpoint)
      assert after_update.secret_encrypted == before.secret_encrypted

      assert call(:put, "/v1/webhooks/unknown", t, token, %{name: "x", url: "https://a.example.com", events: ["*"]})
             |> json_response(404)

      assert call(:delete, "/v1/webhooks/#{id}", t, token) |> json_response(200)
      assert rows(t, WebhookEndpoint) == []
      assert call(:delete, "/v1/webhooks/#{id}", t, token) |> json_response(404)
    end

    test "editors, admins without manage and tenant B are refused", %{tenant: t, admin: admin, token: token} do
      %{"data" => %{"id" => id}} =
        call(:post, "/v1/webhooks", t, token, %{
          name: "Tenant A hook",
          url: "https://hooks.example.com/a",
          events: ["*"]
        })
        |> json_response(201)

      editor = user_fixture(t, role: "editor")
      assert call(:get, "/v1/webhooks", t, api_token(t, editor, ["integrations:manage"])) |> json_response(403)

      assert %{"error" => "missing_permission"} =
               call(:get, "/v1/webhooks", t, api_token(t, admin, ["notifications:manage"])) |> json_response(403)

      b = TestTenants.b()
      b_token = full_token(b, TestTenants.admin(b))
      refute call(:get, "/v1/webhooks", b, b_token).resp_body =~ "Tenant A hook"
      assert call(:get, "/v1/webhooks/#{id}", b, b_token) |> json_response(404)
      assert call(:delete, "/v1/webhooks/#{id}", b, b_token) |> json_response(404)
      assert length(rows(t, WebhookEndpoint)) == 1
    end

    test "MCP: create and list", %{tenant: t, token: token} do
      call = fn name, args ->
        build_conn()
        |> api_headers(t, token)
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/mcp",
          Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: args}})
        )
        |> json_response(200)
      end

      created =
        call.("integrations_webhook_create", %{name: "MCP", url: "https://hooks.example.com/m", events: ["*"]})

      assert %{"data" => %{"signingKey" => _}} = created["result"]["structuredContent"]
      assert [%{"name" => "MCP"}] = call.("integrations_webhooks_list", %{})["result"]["structuredContent"]["data"]

      denied = call.("integrations_webhook_create", %{name: "Bad", url: "https://192.168.1.2/x", events: ["*"]})
      assert denied["result"]["isError"] == true
    end
  end

  describe "Slack and Teams channels" do
    test "create, link a user, update, test send with SSRF check, delete", %{tenant: t, token: token, app: app} do
      user = user_fixture(t, role: "editor")

      conn =
        call(:post, "/v1/channels", t, token, %{
          kind: "slack",
          name: "Reviews",
          webhook: "https://hooks.slack.com/services/T000/B000/hook-secret",
          signingSecret: "slack-signing-secret"
        })

      assert %{"data" => %{"id" => id, "kind" => "slack", "signingSecretConfigured" => true}} =
               json_response(conn, 201)

      refute conn.resp_body =~ "hook-secret"
      refute conn.resp_body =~ "slack-signing-secret"

      assert %{"data" => %{"userLinks" => 1}} =
               call(:post, "/v1/channels/#{id}/links", t, token, %{externalUserId: "U123", userId: user.id})
               |> json_response(200)

      assert [%{external_user_id: "U123"}] = rows(t, CollaborationUserLink)

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/channels/#{id}/links", t, token, %{externalUserId: "U9", userId: "nobody"})
               |> json_response(422)

      # A webhook whose host resolves to a private address is refused when posting.
      MetriOwl.TestDNS.put("hooks.rebind.example", [{10, 1, 2, 3}])

      assert %{"data" => %{"name" => "Reviews 2", "signingSecretConfigured" => true}} =
               call(:put, "/v1/channels/#{id}", t, token, %{
                 name: "Reviews 2",
                 webhook: "https://hooks.rebind.example/x"
               })
               |> json_response(200)

      review = review_fixture(t, app)
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 200, "ok") end)

      assert %{"data" => %{"sent" => 0, "failed" => 1}} =
               call(:post, "/v1/channels/test-review", t, token, %{reviewId: review.id}) |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(:put, "/v1/channels/#{id}", t, token, %{name: "x", webhook: "https://127.0.0.1/hook"})
               |> json_response(422)

      assert call(:delete, "/v1/channels/#{id}", t, token) |> json_response(200)
      assert rows(t, CollaborationChannel) == []
    end
  end

  describe "ticket and signal sources" do
    test "support integrations: write-only endpoint and token, update keeps them", %{
      tenant: t,
      token: token,
      app: app
    } do
      conn =
        call(:post, "/v1/integrations/support", t, token, %{
          appId: app.id,
          name: "Helpdesk",
          endpoint: "https://support.example.com/tickets",
          token: "support-token-value"
        })

      assert %{"data" => %{"id" => id, "tokenConfigured" => true, "ticketCount" => 0}} = json_response(conn, 201)
      refute conn.resp_body =~ "support-token-value"
      refute conn.resp_body =~ "support.example.com"

      [row] = rows(t, SupportIntegration)

      assert %{"data" => %{"name" => "Helpdesk 2", "enabled" => false, "tokenConfigured" => true}} =
               call(:patch, "/v1/integrations/support/#{id}", t, token, %{name: "Helpdesk 2", enabled: false})
               |> json_response(200)

      [updated] = rows(t, SupportIntegration)
      assert updated.endpoint_encrypted == row.endpoint_encrypted

      assert %{"data" => %{"tokenConfigured" => false}} =
               call(:patch, "/v1/integrations/support/#{id}", t, token, %{clearToken: true}) |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/integrations/support", t, token, %{
                 appId: app.id,
                 name: "Bad",
                 endpoint: "https://192.168.0.10/tickets"
               })
               |> json_response(422)

      assert call(:delete, "/v1/integrations/support/#{id}", t, token) |> json_response(200)
      assert rows(t, SupportIntegration) == []
    end

    test "issue integrations and sync", %{tenant: t, token: token, app: app} do
      assert %{"data" => %{"id" => id, "provider" => "jira", "tokenConfigured" => true, "links" => 0}} =
               call(:post, "/v1/integrations/issues", t, token, %{
                 appId: app.id,
                 provider: "jira",
                 name: "Jira",
                 baseUrl: "https://acme.atlassian.net",
                 projectKey: "APP",
                 token: "jira-token"
               })
               |> json_response(201)

      assert %{"data" => %{"name" => "Jira 2", "projectKey" => "APP", "baseUrl" => "https://acme.atlassian.net"}} =
               call(:patch, "/v1/integrations/issues/#{id}", t, token, %{name: "Jira 2", provider: "linear"})
               |> json_response(200)

      assert [%{provider: "jira"}] = rows(t, IssueIntegration)

      assert %{"data" => %{"checked" => 0, "changed" => 0, "failed" => 0}} =
               call(:post, "/v1/integrations/issues/sync", t, token, %{}) |> json_response(200)

      assert call(:delete, "/v1/integrations/issues/#{id}", t, token) |> json_response(200)
      assert call(:patch, "/v1/integrations/issues/#{id}", t, token, %{name: "gone"}) |> json_response(404)
    end

    test "telemetry sources show the ingest key once", %{tenant: t, token: token, app: app} do
      conn =
        call(:post, "/v1/integrations/telemetry", t, token, %{appId: app.id, provider: "generic", name: "Crashes"})

      assert %{"data" => %{"id" => id, "ingestKey" => key, "ingestEndpoint" => endpoint, "ingestConfigured" => true}} =
               json_response(conn, 201)

      assert endpoint == "/api/telemetry/ingest/#{t.slug}/#{id}"
      [row] = rows(t, TelemetryIntegration)
      assert row.ingest_secret_hash == MetriOwl.Crypto.sha256_hex(key)

      list = call(:get, "/v1/integrations/telemetry", t, token)
      refute list.resp_body =~ key

      assert %{"data" => data} =
               call(:patch, "/v1/integrations/telemetry/#{id}", t, token, %{name: "Crashes 2"}) |> json_response(200)

      refute Map.has_key?(data, "ingestKey")

      assert %{"data" => %{"ingestKey" => new_key}} =
               call(:patch, "/v1/integrations/telemetry/#{id}", t, token, %{rotateIngestSecret: true})
               |> json_response(200)

      assert new_key != key

      assert %{"data" => %{"failed" => 0}} =
               call(:post, "/v1/integrations/telemetry/sync", t, token, %{}) |> json_response(200)

      assert call(:delete, "/v1/integrations/telemetry/#{id}", t, token) |> json_response(200)
      assert rows(t, TelemetryIntegration) == []
    end

    test "status sources", %{tenant: t, token: token} do
      assert %{"data" => %{"id" => id, "authConfigured" => true, "appId" => nil}} =
               call(:post, "/v1/integrations/status", t, token, %{
                 name: "Status",
                 provider: "statuspage",
                 url: "https://status.example.com",
                 auth: "Bearer status-secret"
               })
               |> json_response(201)

      assert %{"data" => %{"authConfigured" => false, "url" => "https://status.example.com"}} =
               call(:patch, "/v1/integrations/status/#{id}", t, token, %{clearAuth: true}) |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(:patch, "/v1/integrations/status/#{id}", t, token, %{url: "https://10.0.0.1/status"})
               |> json_response(422)

      assert call(:delete, "/v1/integrations/status/#{id}", t, token) |> json_response(200)
      assert rows(t, ServiceStatusIntegration) == []
    end

    test "tenant B sees and changes none of tenant A's sources", %{tenant: t, token: token, app: app} do
      %{"data" => %{"id" => id}} =
        call(:post, "/v1/integrations/support", t, token, %{
          appId: app.id,
          name: "Tenant A desk",
          endpoint: "https://support.example.com/tickets"
        })
        |> json_response(201)

      b = TestTenants.b()
      b_token = full_token(b, TestTenants.admin(b))
      refute call(:get, "/v1/integrations/support", b, b_token).resp_body =~ "Tenant A desk"
      assert call(:patch, "/v1/integrations/support/#{id}", b, b_token, %{name: "x"}) |> json_response(404)
      assert call(:delete, "/v1/integrations/support/#{id}", b, b_token) |> json_response(404)
      assert [%{name: "Tenant A desk"}] = rows(t, SupportIntegration)
    end
  end

  describe "GitHub App" do
    test "read without the private key, verify input, remove", %{tenant: t, token: token} do
      assert %{"data" => %{"configured" => false}} =
               call(:get, "/v1/integrations/github", t, token) |> json_response(200)

      create!(t, GithubAppConfig, %{
        id: 1,
        app_id: 4711,
        client_id: "Iv1.test",
        slug: "metriowl-test",
        name: "MetriOwl Test",
        private_key_encrypted: MetriOwl.Crypto.encrypt_secret(t.id, "-----BEGIN PRIVATE KEY-----")
      })

      conn = call(:get, "/v1/integrations/github", t, token)

      assert %{"data" => %{"configured" => true, "appId" => 4711, "installUrl" => install_url}} =
               json_response(conn, 200)

      assert install_url =~ "metriowl-test"
      refute conn.resp_body =~ "PRIVATE KEY"

      assert %{"error" => "validation_failed", "fields" => %{"repo" => _}} =
               call(:post, "/v1/integrations/github/verify", t, token, %{repo: "../etc"}) |> json_response(422)

      assert %{"data" => %{"configured" => false}} =
               call(:delete, "/v1/integrations/github", t, token) |> json_response(200)

      assert rows(t, GithubAppConfig) == []
    end
  end
end
