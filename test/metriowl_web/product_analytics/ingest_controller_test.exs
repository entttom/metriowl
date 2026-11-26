defmodule MetriOwlWeb.ProductAnalytics.IngestControllerTest do
  @moduledoc """
  The Aptabase wire protocol over HTTP, with request bodies byte-for-byte as the official SDKs produce them:
  Swift (`JSONEncoder`, array to `/api/v0/events`, headers `App-Key`, `Content-Type: application/json`,
  `User-Agent: iOS/26.1 de`) and Kotlin (`JSONObject.toString()`, one object to `/api/v0/event`, no User-Agent of its
  own).
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.ProductAnalytics.Keys
  alias MetriOwl.Repo

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app)
    %{tenant: tenant, app: app, key: key}
  end

  defp post_raw(conn, path, key, body, content_type \\ "application/json") do
    conn
    |> put_req_header("content-type", content_type)
    |> then(fn c -> if key, do: put_req_header(c, "app-key", key), else: c end)
    |> put_req_header("user-agent", "iOS/26.1 de")
    |> post(path, body)
  end

  defp count(tenant), do: SQL.run(tenant.id, fn -> Repo.query!("SELECT COUNT(*) FROM pa_events") |> SQL.scalar() end)

  test "Swift SDK batch to /api/v0/events", %{conn: conn, tenant: t, key: key} do
    now = ts(DateTime.utc_now())
    session = swift_session_id()

    # JSONEncoder output of [Event] (key order as declared in Event.swift, props as [String: AnyCodableValue])
    body =
      ~s([{"timestamp":"#{now}","sessionId":"#{session}","eventName":"app_started","systemProps":{"isDebug":false,"locale":"de","osName":"iOS","osVersion":"26.1","appVersion":"2.4.0","appBuildNumber":"240","sdkVersion":"aptabase-swift@0.4.0","deviceModel":"iPhone17,3"},"props":{"installation_id":"5C3E9A1B-2D4F-4E6A-8B7C-9D0E1F2A3B4C"}},) <>
        ~s({"timestamp":"#{now}","sessionId":"#{session}","eventName":"absence_created","systemProps":{"isDebug":false,"locale":"de","osName":"iOS","osVersion":"26.1","appVersion":"2.4.0","appBuildNumber":"240","sdkVersion":"aptabase-swift@0.4.0","deviceModel":"iPhone17,3"},"props":{"days":3,"half_day":false,"ratio":0.5}}])

    conn = post_raw(conn, "/api/v0/events", key.key, body)
    assert %{"accepted" => 2, "rejected" => 0} = json_response(conn, 200)
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert count(t) == 2
  end

  test "Kotlin SDK single event to /api/v0/event", %{conn: conn, tenant: t, key: key} do
    # JSONObject(mapOf(...)).toString(): keys in insertion order, props from Map<String, Any>
    body =
      ~s({"timestamp":"#{ts(DateTime.utc_now())}","sessionId":"#{Ecto.UUID.generate()}","eventName":"expense_created","systemProps":{"isDebug":false,"osName":"Android","osVersion":"16","locale":"en","appVersion":"2.4.0","appBuildNumber":"20400","sdkVersion":"aptabase-kotlin@0.1.0","deviceModel":"Pixel 9"},"props":{"installation_id":"0f8e2c1a-6b7d-4e9f-a1b2-c3d4e5f60718","amount":12,"currency":"EUR"}})

    conn = post_raw(conn, "/api/v0/event", key.key, body)
    assert %{"accepted" => 1} = json_response(conn, 200)
    assert count(t) == 1
  end

  test "status codes", %{conn: conn, tenant: t, key: key} do
    event = Jason.encode!(swift_event("x"))

    assert %{"error" => "missing_app_key"} = conn |> post_raw("/api/v0/event", nil, event) |> json_response(401)

    assert %{"error" => "invalid_app_key"} =
             build_conn() |> post_raw("/api/v0/event", "A-SH-0000000000", event) |> json_response(401)

    assert %{"error" => "unsupported_media_type"} =
             build_conn() |> post_raw("/api/v0/event", key.key, event, "text/plain") |> json_response(415)

    assert %{"error" => "invalid_json"} =
             build_conn() |> post_raw("/api/v0/event", key.key, "{not json") |> json_response(400)

    assert %{"error" => "invalid_event", "detail" => detail} =
             build_conn()
             |> post_raw("/api/v0/event", key.key, Jason.encode!(swift_event("")))
             |> json_response(400)

    assert detail =~ "eventName"

    assert %{"error" => "invalid_event"} =
             build_conn() |> post_raw("/api/v0/event", key.key, "[]") |> json_response(400)

    too_many = Jason.encode!(Enum.map(1..26, fn _ -> swift_event("x") end))

    assert %{"error" => "too_many_events"} =
             build_conn() |> post_raw("/api/v0/events", key.key, too_many) |> json_response(400)

    # a batch with one valid event is a success; the invalid one is listed
    mixed = Jason.encode!([swift_event("ok"), swift_event("")])

    assert %{"accepted" => 1, "rejected" => 1, "errors" => [%{"index" => 1, "error" => "invalid_event_name"}]} =
             build_conn() |> post_raw("/api/v0/events", key.key, mixed) |> json_response(200)

    {:ok, _} = Keys.disable(admin_actor(t), key.id)

    assert %{"error" => "app_key_disabled"} =
             build_conn() |> post_raw("/api/v0/event", key.key, event) |> json_response(403)

    {:ok, _} = Keys.revoke(admin_actor(t), key.id)

    assert %{"error" => "invalid_app_key"} =
             build_conn() |> post_raw("/api/v0/event", key.key, event) |> json_response(401)
  end

  test "oversized bodies are rejected before parsing", %{conn: conn, key: key} do
    big = String.duplicate("x", 130_000)
    conn = post_raw(conn, "/api/v0/events", key.key, ~s([{"eventName":"#{big}"}]))
    assert conn.status == 413
  end

  test "the app key is not accepted anywhere else", %{conn: conn, tenant: t, key: key} do
    for path <- ["/api/v1/usage/overview", "/api/v1/usage/apps", "/api/v1/reviews"] do
      conn =
        build_conn()
        |> put_req_header("app-key", key.key)
        |> put_req_header("authorization", "Bearer " <> key.key)
        |> put_req_header("x-metriowl-tenant", to_string(t.slug))
        |> get(path)

      assert conn.status == 401
    end

    assert conn |> put_req_header("app-key", key.key) |> get("/usage") |> redirected_to() =~ "/login"
  end

  test "rate limit per app key answers 429 with Retry-After", %{key: key} do
    previous = Application.get_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, [])
    Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, ingest_key: 2, window_ms: 60_000)
    on_exit(fn -> Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, previous) end)

    event = Jason.encode!(swift_event("x"))
    statuses = for _ <- 1..3, do: build_conn() |> post_raw("/api/v0/event", key.key, event) |> Map.fetch!(:status)
    assert statuses == [200, 200, 429]

    conn = build_conn() |> post_raw("/api/v0/event", key.key, event)
    assert [_] = get_resp_header(conn, "retry-after")
  end

  describe "/api/v0/error" do
    test "stored without a linked telemetry integration (202), cleaned and grouped", %{conn: conn, tenant: t, key: key} do
      body = %{
        "errorMessage" => "Fatal X: user jane@example.com at 10.1.2.3",
        "errorType" => "X",
        "stackTrace" => "0 MyApp 0x00ab12 main + 12",
        "sessionId" => 17_637_273_001_234_567,
        "kind" => "TASKEXCEPTION",
        "severity" => "weird"
      }

      assert %{"accepted" => 1} = conn |> post_raw("/api/v0/error", key.key, Jason.encode!(body)) |> json_response(202)

      [row] = SQL.run(t.id, fn -> Repo.query!("SELECT * FROM pa_errors") |> SQL.rows() end)
      assert row["message"] == "Fatal X: user [redacted] at [redacted]"
      assert row["kind"] == "taskException" and row["severity"] == ""
      assert row["session_id"] == "17637273001234567"
      assert row["fingerprint"] =~ "aptabase:"
      assert count(t) == 0
    end

    test "with a linked integration reports also become telemetry signals", %{conn: conn, tenant: t, app: app} do
      admin = admin_actor(t)

      {:ok, %{id: integration_id}} =
        MetriOwl.Public.Telemetry.save_integration(admin, %{
          app_id: app.id,
          provider: "generic",
          name: "SDK errors"
        })

      key = key_fixture(t, app, telemetry_integration_id: integration_id)

      report = %{
        "errorMessage" => "Fatal DecodingError: keyNotFound for jane@example.com",
        "errorType" => "DecodingError",
        "stackTrace" => "0 MyApp 0x0001 main + 12\n1 MyApp 0x0002 load + 8",
        "timestamp" => ts(DateTime.utc_now()),
        "sessionId" => swift_session_id(),
        "platform" => "Apple",
        "osName" => "iOS",
        "appVersion" => "2.4.0",
        "sdkVersion" => "aptabase-swift@0.4.0",
        "severity" => "fatal",
        "kind" => "crash",
        "isDebug" => false
      }

      for _ <- 1..2 do
        assert %{"accepted" => 1} =
                 build_conn() |> post_raw("/api/v0/error", key.key, Jason.encode!(report)) |> json_response(202)
      end

      [signal] =
        MetriOwl.Public.TelemetrySignal |> Ash.read!(MetriOwl.Tenancy.system_opts(t.id))

      assert signal.event_count == 2
      assert signal.kind == "crash"
      assert signal.app_id == app.id
      assert signal.title =~ "[redacted]"
      refute signal.title =~ "jane@example.com"
      assert count(t) == 0
      _ = conn
    end
  end
end
