defmodule ReviewRelay.Public.TelemetryTest do
  @moduledoc "Telemetry integrations, Sentry/Crashlytics sync, review correlation (`src/lib/telemetry.ts`)."
  use ReviewRelay.DataCase, async: true

  require Ash.Query
  import ReviewRelay.Fixtures

  alias ReviewRelay.Public.{ReviewTelemetryCorrelation, Telemetry, TelemetryIntegration, TelemetrySignal}
  alias ReviewRelay.TestTenants

  setup do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant)

    %{
      tenant: tenant,
      admin: admin,
      app: app,
      admin_actor: actor(tenant, admin),
      opts: ReviewRelay.Tenancy.system_opts(tenant.id)
    }
  end

  describe "save_integration/2" do
    test "validates provider, app, name and base URL; encrypts the token; audits", %{
      tenant: tenant,
      admin_actor: admin,
      app: app,
      opts: opts
    } do
      assert {:error, %ReviewRelay.UserError{en: "Invalid telemetry provider."}} =
               Telemetry.save_integration(admin, %{app_id: app.id, provider: "datadog", name: "x"})

      assert {:error, %ReviewRelay.UserError{en: "App not found."}} =
               Telemetry.save_integration(admin, %{app_id: "missing", provider: "sentry", name: "x"})

      assert {:error, %ReviewRelay.UserError{en: "Please enter a name."}} =
               Telemetry.save_integration(admin, %{app_id: app.id, provider: "sentry", name: "  "})

      assert {:error, %ReviewRelay.UserError{}} =
               Telemetry.save_integration(admin, %{
                 app_id: app.id,
                 provider: "sentry",
                 name: "x",
                 base_url: "ftp://example.com"
               })

      assert {:ok, %{id: id, ingest_secret: nil}} =
               Telemetry.save_integration(admin, %{
                 app_id: app.id,
                 provider: "sentry",
                 name: "Sentry",
                 auth: "sntrys_token",
                 project_key: "org/proj"
               })

      integration = Ash.get!(TelemetryIntegration, id, opts)
      assert integration.auth_encrypted =~ "v2t."
      refute integration.auth_encrypted =~ "sntrys_token"
      assert ReviewRelay.Crypto.decrypt_secret(tenant.id, integration.auth_encrypted) == {:ok, "sntrys_token"}

      # A blank token on update keeps the stored one.
      assert {:ok, %{id: ^id}} =
               Telemetry.save_integration(admin, %{
                 id: id,
                 app_id: app.id,
                 provider: "sentry",
                 name: "Renamed",
                 auth: ""
               })

      assert Ash.get!(TelemetryIntegration, id, opts).auth_encrypted == integration.auth_encrypted

      assert ReviewRelay.Accounts.AuditLog
             |> Ash.Query.filter(event == "operations.telemetry_saved" and entity_id == ^id)
             |> Ash.read!(opts)
             |> length() == 2
    end

    test "generic integrations get a secret once; only its hash is stored", %{admin_actor: admin, app: app, opts: opts} do
      {:ok, %{id: id, ingest_secret: secret}} =
        Telemetry.save_integration(admin, %{app_id: app.id, provider: "generic", name: "G"})

      assert byte_size(secret) == 43
      assert Ash.get!(TelemetryIntegration, id, opts).ingest_secret_hash == ReviewRelay.Crypto.sha256_hex(secret)

      assert {:ok, %{ingest_secret: nil}} =
               Telemetry.save_integration(admin, %{id: id, app_id: app.id, provider: "generic", name: "G2"})
    end

    test "policies: only tenant admins manage integrations; no cross-tenant access", %{
      tenant: tenant,
      app: app,
      admin_actor: admin
    } do
      editor = user_fixture(tenant, role: "editor")

      assert {:error, %Ash.Error.Forbidden{}} =
               Telemetry.save_integration(actor(tenant, editor), %{app_id: app.id, provider: "generic", name: "G"})

      {:ok, _} = Telemetry.save_integration(admin, %{app_id: app.id, provider: "generic", name: "G"})
      assert [_] = Telemetry.list_integrations(admin)
      assert Telemetry.list_integrations(actor(tenant, editor)) == []

      tenant_b = TestTenants.b()
      admin_b = actor(tenant_b, TestTenants.admin(tenant_b))
      assert Telemetry.list_integrations(admin_b) == []

      # Admin of B pointed at the schema of A sees nothing: the policy compares the actor's tenant with the schema.
      assert Ash.read!(TelemetryIntegration, actor: admin_b, tenant: ReviewRelay.Tenancy.prefix(tenant.id)) == []
    end
  end

  describe "correlate/1" do
    test "links recent reviews with the same app version or similar text", %{
      tenant: tenant,
      app: app,
      admin_actor: admin,
      opts: opts
    } do
      {:ok, %{id: id}} = Telemetry.save_integration(admin, %{app_id: app.id, provider: "generic", name: "G"})
      integration = Ash.get!(TelemetryIntegration, id, opts)

      version_match = review_fixture(tenant, app, title: "Bad", body: "Nothing works", app_version: "3.1")
      text_match = review_fixture(tenant, app, title: "Checkout crashes", body: "Payment checkout crashes immediately")
      unrelated = review_fixture(tenant, app, title: "Love it", body: "Great design")

      Telemetry.upsert_signal(tenant.id, integration, %{
        external_id: "a",
        title: "Checkout crashes on payment",
        app_version: "3.1"
      })

      assert %{linked: 2} = Telemetry.correlate(tenant.id)
      correlations = ReviewTelemetryCorrelation |> Ash.read!(opts) |> Map.new(&{&1.review_id, &1})

      assert correlations[version_match.id].reason == "same app version"
      assert correlations[text_match.id].reason == "text similarity"
      refute Map.has_key?(correlations, unrelated.id)

      # Re-running updates instead of duplicating.
      assert %{linked: 0} = Telemetry.correlate(tenant.id)
      assert ReviewTelemetryCorrelation |> Ash.read!(opts) |> length() == 2

      editor = user_fixture(tenant, role: "editor")

      assert [%{title: "Checkout crashes on payment", reason: "same app version"}] =
               Telemetry.for_review(actor(tenant, editor), version_match.id)
    end

    test "words/1 drops short words and stop words" do
      assert Telemetry.words("Die App funktioniert nicht: Absturz beim Öffnen!") ==
               MapSet.new(["absturz", "beim", "öffnen"])
    end
  end

  describe "sync/1" do
    test "pulls Sentry and Crashlytics issues and records errors", %{
      tenant: tenant,
      app: app,
      admin_actor: admin,
      opts: opts
    } do
      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
        assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer secret-token"]

        case conn.request_path do
          "/api/0/projects/acme/ios/issues/" ->
            assert conn.query_string == "statsPeriod=24h&query=is%3Aunresolved"

            Req.Test.json(conn, [
              %{
                "id" => "1",
                "title" => "NullPointer",
                "level" => "fatal",
                "count" => "12",
                "userCount" => 4,
                "permalink" => "https://sentry.io/i/1",
                "lastSeen" => "2026-10-30T10:00:00Z"
              }
            ])

          "/v1alpha/projects/p1/apps/a1/issues" ->
            Req.Test.json(conn, %{
              "issues" => [%{"issueId" => "c1", "title" => "ANR", "eventCount" => 5, "lastSeenVersion" => "4.0"}]
            })

          _ ->
            conn
            |> Plug.Conn.put_resp_content_type("application/json")
            |> Plug.Conn.send_resp(403, ~s({"detail":"forbidden"}))
        end
      end)

      for attrs <- [
            %{provider: "sentry", name: "Sentry", project_key: "acme/ios"},
            %{provider: "crashlytics", name: "Crashlytics", project_key: "p1", app_key: "a1"},
            %{provider: "sentry", name: "Broken", project_key: "acme/forbidden"},
            %{provider: "sentry", name: "Bad key", project_key: "no-slash"}
          ] do
        {:ok, _} = Telemetry.save_integration(admin, Map.merge(%{app_id: app.id, auth: "secret-token"}, attrs))
      end

      assert %{checked: 2, signals: 2, failed: 2, linked: 0} = Telemetry.sync(tenant.id)

      signals = TelemetrySignal |> Ash.Query.sort(title: :asc) |> Ash.read!(opts)

      assert [
               %{title: "ANR", app_version: "4.0", kind: "crash"},
               %{title: "NullPointer", event_count: 12, affected_users: 4, severity: "fatal"}
             ] = signals

      errors = TelemetryIntegration |> Ash.read!(opts) |> Map.new(&{&1.name, &1.last_error})
      assert errors["Sentry"] == nil
      assert errors["Broken"] =~ "Sentry 403"
      assert errors["Bad key"] == "Sentry project must be org/project"

      assert {:ok, %{checked: 2}} = ReviewRelay.Public.Handoffs.sync_telemetry(tenant.id)
    end
  end

  test "signal and correlation reads follow app access", %{tenant: tenant, app: app, admin_actor: admin, opts: opts} do
    {:ok, %{id: id}} = Telemetry.save_integration(admin, %{app_id: app.id, provider: "generic", name: "G"})
    Telemetry.upsert_signal(tenant.id, Ash.get!(TelemetryIntegration, id, opts), %{external_id: "x", title: "Crash"})
    other_app = app_fixture(tenant)
    restricted = user_fixture(tenant, role: "editor", access_all_apps: false)
    create!(tenant, ReviewRelay.Accounts.UserAppAccess, %{user_id: restricted.id, app_id: other_app.id})

    assert [_] = Ash.read!(TelemetrySignal, as(tenant, TestTenants.admin(tenant)))
    assert [] = Ash.read!(TelemetrySignal, as(tenant, restricted))

    assert_raise Ash.Error.Forbidden, fn ->
      TelemetrySignal
      |> Ash.Changeset.for_create(:create, %{
        integration_id: id,
        app_id: app.id,
        kind: "x",
        title: "x",
        last_seen_at: DateTime.utc_now()
      })
      |> Ash.create!(as(tenant, TestTenants.admin(tenant)))
    end
  end
end
