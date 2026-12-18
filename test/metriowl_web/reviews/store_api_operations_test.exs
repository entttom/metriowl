defmodule MetriOwlWeb.Reviews.StoreAPIOperationsTest do
  @moduledoc """
  Apps and store accounts over REST and MCP (`MetriOwl.Reviews.StoreAPIOperations`): reading apps with `apps:read`
  under the app access of the user, app settings, Google Play mapping, merging, Android-only apps, App Store Connect
  and Google Play accounts (create, change, test, sync, delete, discover and import apps) and starting a poll with
  `apps:manage`. Keys and service accounts are stored encrypted and never returned; tenant B never reaches tenant A.
  """
  use MetriOwlWeb.ConnCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  import MetriOwl.PublicFixtures
  import MetriOwl.ReviewsFixtures

  alias MetriOwl.Reviews.{App, AppStoreConnection, GooglePlayConnection, Repositories}

  setup do
    # The limits of config/test.exs (plus writes), set here as well: another test may have dropped them with
    # `delete_env`, and every request of this file counts against the shared per-IP limit. Restored afterwards, at
    # least to the values of config/test.exs.
    test_limits = [ip: 1_000_000, credential: 1_000_000, slack: 1_000_000]
    previous = Application.get_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit) || test_limits

    Application.put_env(
      :metriowl,
      MetriOwlWeb.Plugs.MachineRateLimit,
      Keyword.put(test_limits, :write_credential, 1_000_000)
    )

    on_exit(fn -> Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, previous) end)

    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    viewer = user_fixture(tenant, role: "viewer")
    editor = user_fixture(tenant, role: "editor")
    app = app_fixture(tenant, name: "Owl iOS", apple_id: "111", tone: "friendly")

    %{
      tenant: tenant,
      admin: admin,
      viewer: viewer,
      editor: editor,
      app: app,
      admin_token: full_token(tenant, admin)
    }
  end

  defp call(method, path, tenant, token, body \\ nil, headers \\ []) do
    conn = build_conn() |> api_headers(tenant, token) |> put_req_header("accept", "application/json")
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp mcp(tenant, token, name, arguments) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: arguments}})
    )
    |> json_response(200)
  end

  defp stub_apple(status, body) do
    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)
    end)
  end

  defp stub_google(status, body) do
    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      cond do
        conn.host == "oauth2.googleapis.com" -> Req.Test.json(conn, %{access_token: "tok", expires_in: 3600})
        conn.host == "androidpublisher.googleapis.com" -> conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)
        true -> Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  defp service_account do
    %{"type" => "service_account", "client_email" => "svc@example.test", "private_key" => rsa_private_key_pem()}
  end

  defp android_app(tenant, gp, attrs \\ %{}) do
    app_fixture(
      tenant,
      Map.merge(
        %{
          name: "Owl Android",
          bundle_id: nil,
          google_play_connection_id: gp.id,
          google_package_name: "com.example.owl#{unique()}",
          google_play_enabled: true
        },
        Map.new(attrs)
      )
    )
  end

  describe "reading apps (apps:read)" do
    test "viewers see their accessible apps without settings or account ids", %{tenant: t, viewer: v, app: app} do
      other = app_fixture(t, name: "Hidden App")
      restricted = user_fixture(t, role: "viewer", access_all_apps: false)
      grant_app(t, restricted, app)

      body = call(:get, "/v1/apps", t, api_token(t, v, ["apps:read"])) |> json_response(200)
      names = Enum.map(body["data"], & &1["name"])
      assert "Owl iOS" in names and "Hidden App" in names

      entry = Enum.find(body["data"], &(&1["id"] == app.id))
      assert entry["platforms"] == ["ios"]
      assert entry["sync"]["appStore"]["linked"] == false
      refute Map.has_key?(entry, "settings")
      refute Map.has_key?(entry, "connectionId")

      only = call(:get, "/v1/apps", t, api_token(t, restricted, ["apps:read"])) |> json_response(200)
      assert Enum.map(only["data"], & &1["id"]) == [app.id]

      assert call(:get, "/v1/apps/#{other.id}", t, api_token(t, restricted, ["apps:read"])) |> json_response(404)

      assert %{"data" => %{"name" => "Owl iOS", "bundleId" => _}} =
               call(:get, "/v1/apps/#{app.id}", t, api_token(t, v, ["apps:read"])) |> json_response(200)

      filtered = call(:get, "/v1/apps?platform=android", t, api_token(t, v, ["apps:read"])) |> json_response(200)
      refute Enum.any?(filtered["data"], &(&1["id"] == app.id))
    end

    test "admins with apps:manage also get settings and merge candidates", %{
      tenant: t,
      app: app,
      admin_token: token
    } do
      body = call(:get, "/v1/apps/#{app.id}", t, token) |> json_response(200)
      assert body["data"]["settings"]["tone"] == "friendly"
      assert body["data"]["settings"]["githubTokenConfigured"] == false
      assert body["data"]["merge"]["candidates"] == []
    end

    test "release notes of an app", %{tenant: t, viewer: v, app: app} do
      create!(t, MetriOwl.Reviews.ReleaseNote, %{
        app_id: app.id,
        source: "app_store",
        version: "2.1",
        locale: "de-DE",
        notes: "Neue Eule",
        synced_at: DateTime.utc_now()
      })

      assert %{"data" => [%{"version" => "2.1", "notes" => "Neue Eule", "locale" => "de-DE"}]} =
               call(:get, "/v1/apps/#{app.id}/versions", t, api_token(t, v, ["apps:read"])) |> json_response(200)
    end

    test "without apps:read 403, tenant B sees nothing of tenant A", %{tenant: t, viewer: v, app: app} do
      assert %{"error" => "missing_permission"} =
               call(:get, "/v1/apps", t, api_token(t, v, ["reviews:read"])) |> json_response(403)

      b = TestTenants.b()
      token_b = full_token(b, TestTenants.admin(b))
      body = call(:get, "/v1/apps", b, token_b) |> json_response(200)
      refute Enum.any?(body["data"], &(&1["id"] == app.id))
      assert call(:get, "/v1/apps/#{app.id}", b, token_b) |> json_response(404)
      assert call(:patch, "/v1/apps/#{app.id}", b, token_b, %{tone: "x"}) |> json_response(404)
    end
  end

  describe "app settings (apps:manage)" do
    test "PATCH changes only the fields sent and never returns the GitHub token", %{
      tenant: t,
      app: app,
      admin_token: token
    } do
      app_repository_fixture(t, app, %{repo: "acme/app", is_default: true})

      body =
        call(:patch, "/v1/apps/#{app.id}", t, token, %{
          supportEmail: "Help@Example.test",
          requiresAdminApproval: true,
          responseMaxChars: 800,
          githubToken: "ghp_secret_value"
        })
        |> json_response(200)

      assert body["data"]["settings"]["supportEmail"] == "help@example.test"
      assert body["data"]["settings"]["githubTokenConfigured"] == true
      refute Jason.encode!(body) =~ "ghp_secret_value"

      stored = reload(t, app)
      assert stored.requires_admin_approval and stored.response_max_chars == 800
      assert stored.tone == "friendly" and stored.enabled
      assert Repositories.personal_access_token(t.id, app.id, "acme/app") == "ghp_secret_value"
      assert audit_exists?(t, "app.settings_updated", app.id)

      # null clears a field, the stored token stays unless cleared.
      call(:patch, "/v1/apps/#{app.id}", t, token, %{tone: nil, responseMaxChars: nil}) |> json_response(200)
      stored = reload(t, app)
      assert is_nil(stored.tone) and is_nil(stored.response_max_chars)
      assert Repositories.personal_access_token(t.id, app.id, "acme/app") == "ghp_secret_value"
      call(:patch, "/v1/apps/#{app.id}", t, token, %{clearGithubToken: true}) |> json_response(200)
      assert is_nil(Repositories.personal_access_token(t.id, app.id, "acme/app"))
    end

    test "GitHub repositories: add, list, make default, remove; githubRepo stays the default; no token in answers",
         %{tenant: t, app: app, admin_token: token} do
      body =
        call(:post, "/v1/apps/#{app.id}/repositories", t, token, %{repo: "acme/app", token: "ghp_repo_secret"})
        |> json_response(201)

      assert [%{"repo" => "acme/app", "role" => "app", "isDefault" => true, "tokenStored" => true}] =
               body["data"]["githubRepositories"]

      assert body["data"]["githubRepo"] == "acme/app"
      refute Jason.encode!(body) =~ "ghp_repo_secret"

      body =
        call(:post, "/v1/apps/#{app.id}/repositories", t, token, %{repo: "acme/server", role: "server"})
        |> json_response(201)

      %{"id" => server_id} = Enum.find(body["data"]["githubRepositories"], &(&1["repo"] == "acme/server"))

      body =
        call(:patch, "/v1/apps/#{app.id}/repositories/#{server_id}", t, token, %{isDefault: true, label: "API"})
        |> json_response(200)

      assert body["data"]["githubRepo"] == "acme/server"
      assert body["data"]["settings"]["githubRepo"] == "acme/server"

      # The old field still works: an existing repository becomes the default again.
      body = call(:patch, "/v1/apps/#{app.id}", t, token, %{githubRepo: "acme/app"}) |> json_response(200)
      assert body["data"]["githubRepo"] == "acme/app"
      assert length(body["data"]["githubRepositories"]) == 2

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/apps/#{app.id}/repositories", t, token, %{repo: "acme/server"}) |> json_response(422)

      body = call(:delete, "/v1/apps/#{app.id}/repositories/#{server_id}", t, token) |> json_response(200)
      assert [%{"repo" => "acme/app"}] = body["data"]["githubRepositories"]
      assert audit_exists?(t, "app.repository_removed", app.id)

      b = TestTenants.b()
      token_b = full_token(b, TestTenants.admin(b))
      assert call(:post, "/v1/apps/#{app.id}/repositories", b, token_b, %{repo: "x/y"}) |> json_response(404)
    end

    test "domain validation answers 422 with the web's message", %{tenant: t, app: app, admin_token: token} do
      assert %{"error" => "unprocessable", "detail" => "Die Support-URL ist ungültig." <> _} =
               call(:patch, "/v1/apps/#{app.id}", t, token, %{supportUrl: "ftp://x"}, [{"accept-language", "de"}])
               |> json_response(422)

      assert %{"error" => "validation_failed", "fields" => %{"slaLowHours" => _}} =
               call(:patch, "/v1/apps/#{app.id}", t, token, %{slaLowHours: 0}) |> json_response(422)
    end

    test "editors and unconfirmed admin tokens cannot change apps", %{tenant: t, app: app, editor: e, admin: a} do
      open_matrix!(t)

      assert call(:patch, "/v1/apps/#{app.id}", t, api_token(t, e, ["apps:read", "apps:manage"]), %{tone: "x"})
             |> json_response(403)

      assert call(:patch, "/v1/apps/#{app.id}", t, api_token(t, a, ["apps:manage"]), %{tone: "x"})
             |> json_response(403)

      assert reload(t, app).tone == "friendly"
    end

    test "Google Play mapping and its test", %{tenant: t, app: app, admin_token: token} do
      gp = google_connection_fixture(t)

      body =
        call(:patch, "/v1/apps/#{app.id}/google-play", t, token, %{
          googleConnectionId: gp.id,
          packageName: "com.example.owl",
          enabled: true
        })
        |> json_response(200)

      assert body["data"]["googlePlayConnectionId"] == gp.id
      assert body["data"]["platforms"] == ["ios", "android"]
      stored = reload(t, app)
      assert stored.google_package_name == "com.example.owl" and stored.google_play_enabled

      assert %{"detail" => "The package name is invalid." <> _} =
               call(:patch, "/v1/apps/#{app.id}/google-play", t, token, %{packageName: "bad name"})
               |> json_response(422)

      stub_google(200, %{reviews: []})

      assert %{"data" => %{"ok" => true}} =
               call(:post, "/v1/apps/#{app.id}/google-play/test", t, token, %{}) |> json_response(200)

      stub_google(403, %{error: %{code: 403, message: "The caller does not have permission"}})

      assert %{"error" => "unprocessable", "detail" => detail} =
               call(:post, "/v1/apps/#{app.id}/google-play/test", t, token, %{}) |> json_response(422)

      assert detail =~ "The service account has no access to this app."
      refute detail =~ "caller does not have permission"
    end

    test "merging an Android-only app into the iOS app", %{tenant: t, app: app, admin_token: token} do
      gp = google_connection_fixture(t)
      source = android_app(t, gp, name: "Owl")
      review_fixture(t, source)

      body =
        call(:post, "/v1/apps/#{source.id}/merge", t, token, %{targetId: app.id}) |> json_response(200)

      assert body["data"]["app"]["id"] == app.id
      assert body["data"]["app"]["packageName"] == source.google_package_name
      refute Enum.any?(all(t, App), &(&1.id == source.id))

      assert call(:post, "/v1/apps/#{source.id}/merge", t, token, %{targetId: app.id}) |> json_response(404)
    end

    test "adding an Android-only app", %{tenant: t, admin_token: token} do
      gp = google_connection_fixture(t)

      body =
        call(:post, "/v1/apps/android", t, token, %{
          name: "Owl Droid",
          packageName: "com.example.droid",
          googleConnectionId: gp.id
        })
        |> json_response(201)

      assert body["data"]["androidOnly"] and body["data"]["platforms"] == ["android"]
      assert Enum.any?(all(t, App), &(&1.google_package_name == "com.example.droid"))

      assert %{"detail" => "The package name com.example.droid is already assigned" <> _} =
               call(:post, "/v1/apps/android", t, token, %{
                 name: "Again",
                 packageName: "com.example.droid",
                 googleConnectionId: gp.id
               })
               |> json_response(422)
    end
  end

  describe "App Store Connect accounts" do
    test "create with test and app sync; the key is stored encrypted and never returned", %{
      tenant: t,
      admin_token: token
    } do
      stub_apple(200, %{data: [%{id: "999", attributes: %{name: "Synced App", bundleId: "com.example.synced"}}]})
      pem = ec_private_key_pem()

      conn =
        call(:post, "/v1/stores/apple", t, token, %{
          name: "Firma",
          keyType: "team",
          issuerId: "ISS",
          keyId: "KEY1",
          privateKey: pem
        })

      body = json_response(conn, 201)
      refute conn.resp_body =~ "PRIVATE KEY"
      assert %{"keyId" => "KEY1", "issuerId" => "ISS", "privateKeyConfigured" => true} = body["data"]["connection"]
      assert body["data"]["test"]["ok"] and body["data"]["sync"]["ok"]
      assert [%{"name" => "Synced App"}] = body["data"]["connection"]["apps"]

      [stored] = all(t, AppStoreConnection)
      refute stored.private_key_encrypted =~ "PRIVATE KEY"
      assert {:ok, String.trim(pem)} == MetriOwl.Crypto.decrypt_secret(t.id, stored.private_key_encrypted)
    end

    test "a key Apple refuses is not stored; detail explains without the raw answer", %{
      tenant: t,
      admin_token: token
    } do
      stub_apple(401, %{errors: [%{detail: "raw apple secret detail"}]})

      conn =
        call(:post, "/v1/stores/apple", t, token, %{
          name: "Firma",
          issuerId: "ISS",
          keyId: "KEY1",
          privateKey: ec_private_key_pem()
        })

      assert %{"error" => "unprocessable", "detail" => detail} = json_response(conn, 422)
      assert detail =~ "The connection was not saved."
      refute conn.resp_body =~ "raw apple secret detail"
      assert all(t, AppStoreConnection) == []

      assert %{"fields" => %{"privateKey" => "is required"}} =
               call(:post, "/v1/stores/apple", t, token, %{name: "X", keyId: "K"}) |> json_response(422)
    end

    test "read, change, test, sync and delete", %{tenant: t, admin_token: token} do
      connection = asc_connection_fixture(t, name: "Alt")

      list = call(:get, "/v1/stores/accounts", t, token) |> json_response(200)
      assert [%{"store" => "apple", "keyId" => "KEY123"}] = list["data"]
      refute Jason.encode!(list) =~ "PRIVATE"

      assert %{"data" => %{"name" => "Alt"}} =
               call(:get, "/v1/stores/apple/#{connection.id}", t, token) |> json_response(200)

      body =
        call(:patch, "/v1/stores/apple/#{connection.id}", t, token, %{name: "Neu", enabled: false})
        |> json_response(200)

      assert body["data"]["connection"]["name"] == "Neu" and body["data"]["connection"]["enabled"] == false
      stored = reload(t, connection)
      assert stored.key_id == "KEY123" and stored.private_key_encrypted == connection.private_key_encrypted

      assert %{"detail" => "“Neu” is disabled." <> _} =
               call(:post, "/v1/stores/apple/#{connection.id}/test", t, token, %{}) |> json_response(422)

      call(:patch, "/v1/stores/apple/#{connection.id}", t, token, %{enabled: true}) |> json_response(200)
      stub_apple(200, %{data: []})

      assert %{"data" => %{"ok" => true}} =
               call(:post, "/v1/stores/apple/#{connection.id}/test", t, token, %{}) |> json_response(200)

      stub_apple(200, %{data: [%{id: "777", attributes: %{name: "From Sync", bundleId: "com.example.fromsync"}}]})

      assert %{"data" => %{"apps" => [%{"name" => "From Sync"}]}} =
               call(:post, "/v1/stores/apple/#{connection.id}/sync", t, token, %{}) |> json_response(200)

      assert %{"detail" => "“Neu” is still used by 1 app(s)" <> _} =
               call(:delete, "/v1/stores/apple/#{connection.id}", t, token) |> json_response(422)

      empty = asc_connection_fixture(t, name: "Leer")

      assert %{"data" => %{"deleted" => true}} =
               call(:delete, "/v1/stores/apple/#{empty.id}", t, token) |> json_response(200)

      assert audit_exists?(t, "appstore.connection_deleted", empty.id)
      assert call(:delete, "/v1/stores/apple/#{empty.id}", t, token) |> json_response(404)
    end

    test "tenant B cannot reach accounts of tenant A", %{tenant: t} do
      connection = asc_connection_fixture(t)
      b = TestTenants.b()
      token_b = full_token(b, TestTenants.admin(b))

      assert call(:get, "/v1/stores/apple/#{connection.id}", b, token_b) |> json_response(404)
      assert call(:delete, "/v1/stores/apple/#{connection.id}", b, token_b) |> json_response(404)
      body = call(:get, "/v1/stores/accounts", b, token_b) |> json_response(200)
      refute Enum.any?(body["data"], &(&1["id"] == connection.id))
      assert reload(t, connection)
    end
  end

  describe "Google Play accounts" do
    test "create with the key file as JSON object or text; stored encrypted, never returned", %{
      tenant: t,
      admin_token: token
    } do
      account = service_account()
      conn = call(:post, "/v1/stores/google", t, token, %{name: "Play", serviceAccountJson: account})
      body = json_response(conn, 201)
      refute conn.resp_body =~ "PRIVATE KEY"
      refute conn.resp_body =~ "svc@example.test"
      assert %{"name" => "Play", "serviceAccountConfigured" => true, "enabled" => true} = body["data"]

      [stored] = all(t, GooglePlayConnection)
      refute stored.service_account_encrypted =~ "PRIVATE KEY"
      assert {:ok, json} = MetriOwl.Crypto.decrypt_secret(t.id, stored.service_account_encrypted)
      assert Jason.decode!(json) == account

      assert call(:post, "/v1/stores/google", t, token, %{name: "Text", serviceAccountJson: Jason.encode!(account)})
             |> json_response(201)

      assert %{"detail" => "The Google service-account file is incomplete" <> _} =
               call(:post, "/v1/stores/google", t, token, %{
                 name: "Bad",
                 serviceAccountJson: %{"type" => "service_account"}
               })
               |> json_response(422)

      assert length(all(t, GooglePlayConnection)) == 2
    end

    test "change, delete while unused only", %{tenant: t, admin_token: token} do
      gp = google_connection_fixture(t)

      body =
        call(:patch, "/v1/stores/google/#{gp.id}", t, token, %{name: "Renamed", enabled: false}) |> json_response(200)

      assert body["data"]["connection"]["name"] == "Renamed"
      stored = reload(t, gp)
      assert not stored.enabled and stored.service_account_encrypted == gp.service_account_encrypted

      replacement = service_account()
      call(:patch, "/v1/stores/google/#{gp.id}", t, token, %{serviceAccountJson: replacement}) |> json_response(200)
      stored = reload(t, gp)
      assert {:ok, json} = MetriOwl.Crypto.decrypt_secret(t.id, stored.service_account_encrypted)
      assert Jason.decode!(json) == replacement
      assert stored.name == "Renamed" and not stored.enabled

      used = android_app(t, gp)

      assert %{"detail" => "“Renamed” is still assigned to 1 app(s)" <> _} =
               call(:delete, "/v1/stores/google/#{gp.id}", t, token) |> json_response(422)

      Ash.destroy!(used, sys(t))

      assert %{"data" => %{"deleted" => true}} =
               call(:delete, "/v1/stores/google/#{gp.id}", t, token) |> json_response(200)

      assert all(t, GooglePlayConnection) == []
    end

    test "discover and import the apps of an account", %{tenant: t, app: app, admin_token: token} do
      gp = google_connection_fixture(t)
      mappable = app_fixture(t, name: "Mapped", bundle_id: "com.example.mapped")

      stub_google_discovery(fn _ ->
        {200,
         %{
           apps: [
             play_app("com.example.fresh", "Fresh"),
             play_app("com.example.mapped", "Mapped on Play")
           ]
         }}
      end)

      body = call(:get, "/v1/stores/google/#{gp.id}/apps", t, token) |> json_response(200)

      assert [
               %{"packageName" => "com.example.fresh", "status" => "new", "app" => nil},
               %{"packageName" => "com.example.mapped", "status" => "map", "app" => %{"id" => mapped_id}}
             ] = body["data"]

      assert mapped_id == mappable.id

      assert %{"data" => %{"created" => 1, "mapped" => 1, "skipped" => 1}} =
               call(:post, "/v1/stores/google/#{gp.id}/apps/import", t, token, %{
                 packageNames: ["com.example.fresh", "com.example.mapped", "com.example.unknown"]
               })
               |> json_response(200)

      assert reload(t, mappable).google_package_name == "com.example.mapped"
      assert Enum.any?(all(t, App), &(&1.google_package_name == "com.example.fresh" and &1.name == "Fresh"))
      refute reload(t, app).google_package_name
    end
  end

  describe "duplicates and polling" do
    test "duplicate App Store apps are listed and merged", %{tenant: t, admin_token: token} do
      c1 = asc_connection_fixture(t)
      c2 = asc_connection_fixture(t)
      app_fixture(t, name: "Twin", apple_id: "555", connection_id: c1.id)
      app_fixture(t, name: "Twin", apple_id: "555", connection_id: c2.id)

      assert %{"data" => [%{"appleId" => "555", "apps" => [_, _]}]} =
               call(:get, "/v1/stores/duplicate-apps", t, token) |> json_response(200)

      assert %{"data" => %{"message" => %{"en" => "1 duplicate app(s) were merged." <> _}}} =
               call(:post, "/v1/stores/duplicate-apps/merge", t, token, %{}) |> json_response(200)

      assert t |> all(App) |> Enum.count(&(&1.apple_id == "555")) == 1
      assert %{"data" => []} = call(:get, "/v1/stores/duplicate-apps", t, token) |> json_response(200)
    end

    test "starting a poll queues a pass and answers 202", %{tenant: t, admin_token: token, viewer: v} do
      assert %{"data" => %{"queued" => true, "alreadyQueued" => false}} =
               call(:post, "/v1/stores/poll", t, token, %{}) |> json_response(202)

      assert_enqueued(worker: MetriOwl.Workers.StorePoll, args: %{tenant_id: t.id})

      assert %{"data" => %{"alreadyQueued" => true}} =
               call(:post, "/v1/stores/poll", t, token, %{}) |> json_response(202)

      assert Enum.any?(all(t, MetriOwl.Accounts.AuditLog), &(&1.event == "reviews.poll_requested"))

      assert call(:post, "/v1/stores/poll", t, api_token(t, v, ["apps:read"]), %{}) |> json_response(403)
    end
  end

  describe "MCP" do
    test "tools read and change apps and accounts without returning secrets", %{
      tenant: t,
      app: app,
      admin_token: token,
      viewer: v
    } do
      connection = asc_connection_fixture(t)

      listed = mcp(t, token, "stores_account_list", %{})
      assert [%{"id" => id, "keyId" => "KEY123"}] = listed["result"]["structuredContent"]["data"]
      assert id == connection.id
      refute Jason.encode!(listed) =~ "PRIVATE"

      app_repository_fixture(t, app, %{repo: "acme/app", is_default: true})
      changed = mcp(t, token, "apps_app_update", %{id: app.id, tone: "formal", githubToken: "ghp_mcp_secret"})
      assert changed["result"]["structuredContent"]["data"]["settings"]["tone"] == "formal"
      refute Jason.encode!(changed) =~ "ghp_mcp_secret"
      assert reload(t, app).tone == "formal"

      viewer_token = api_token(t, v, ["analytics:read", "apps:read"])
      assert [_ | _] = mcp(t, viewer_token, "apps_app_list", %{})["result"]["structuredContent"]["data"]
      denied = mcp(t, viewer_token, "stores_account_list", %{})
      assert denied["error"]["data"]["missingScopes"] == ["apps:manage"]
    end
  end
end
