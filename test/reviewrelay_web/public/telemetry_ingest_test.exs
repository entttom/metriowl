defmodule ReviewRelayWeb.Public.TelemetryIngestTest do
  @moduledoc "Generic telemetry ingest `POST /api/telemetry/ingest/:tenant/:integration_id` (no TS test existed)."
  use ReviewRelayWeb.ConnCase, async: true

  alias ReviewRelay.Public.{Telemetry, TelemetrySignal}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    admin = TestTenants.admin(tenant)

    {:ok, %{id: id, ingest_secret: secret}} =
      Telemetry.save_integration(actor(tenant, admin), %{app_id: app.id, provider: "generic", name: "Generic"})

    %{tenant: tenant, app: app, integration_id: id, secret: secret, path: "/api/telemetry/ingest/tenant-a/#{id}"}
  end

  # Requests without Content-Type are dispatched directly (Phoenix.ConnTest.post/3 insists on one for binaries).
  defp ingest(path, body, headers) do
    :post
    |> build_conn(path, body)
    |> then(&Enum.reduce(headers, &1, fn {k, v}, conn -> put_req_header(conn, k, v) end))
    |> ReviewRelayWeb.Endpoint.call([])
  end

  defp signals(tenant) do
    TelemetrySignal |> Ash.Query.sort(title: :asc) |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
  end

  test "accepts an array, {signals: [...]} or one object and upserts by external id", %{
    tenant: tenant,
    path: path,
    secret: secret,
    app: app
  } do
    auth = [{"authorization", "Bearer " <> secret}, {"content-type", "application/json"}]

    payload = [
      %{
        id: "s1",
        title: "Crash on start",
        appVersion: "2.0",
        count: 3,
        affectedUsers: 2,
        url: "https://sentry.example/1",
        lastSeenAt: "2026-10-30T10:00:00Z"
      },
      %{title: ""},
      %{externalId: "s2", title: "Login fails", url: "javascript:alert(1)"}
    ]

    conn = ingest(path, Jason.encode!(payload), auth)
    assert json_response(conn, 200) == %{"accepted" => 2}
    assert get_resp_header(conn, "cache-control") == ["no-store"]

    assert [crash, login] = signals(tenant)
    assert crash.external_id == "s1"
    assert crash.app_id == app.id
    assert crash.event_count == 3
    assert crash.affected_users == 2
    assert crash.app_version == "2.0"
    assert crash.kind == "issue"
    assert crash.raw_url == "https://sentry.example/1"
    assert login.raw_url == nil

    conn = ingest(path, Jason.encode!(%{signals: [%{id: "s1", title: "Crash on start v2", eventCount: 9}]}), auth)
    assert json_response(conn, 200) == %{"accepted" => 1}
    assert [updated, _] = signals(tenant)
    assert updated.id == crash.id
    assert updated.title == "Crash on start v2"
    assert updated.event_count == 9

    conn =
      ingest(path, Jason.encode!(%{id: "s3", title: "Single"}), [
        {"x-reviewrelay-secret", secret},
        {"content-type", "application/json"}
      ])

    assert json_response(conn, 200) == %{"accepted" => 1}
  end

  test "NUL and control characters in a signal are dropped instead of failing the request", %{
    tenant: tenant,
    path: path,
    secret: secret
  } do
    auth = [{"authorization", "Bearer " <> secret}, {"content-type", "application/json"}]
    payload = [%{id: "n\u00001", title: "Crash\u0000 on\u0007 start", fingerprint: "fp\u0000", appVersion: "2.0\u0000"}]

    conn = ingest(path, Jason.encode!(payload), auth)
    assert json_response(conn, 200) == %{"accepted" => 1}
    assert [signal] = signals(tenant)
    assert signal.title == "Crash on start"
    assert signal.external_id == "n1"
    assert signal.fingerprint == "fp"
    assert signal.app_version == "2.0"
  end

  test "plain-text errors of the Node.js route", %{path: path, secret: secret, integration_id: id} do
    json = {"content-type", "application/json"}
    auth = {"authorization", "Bearer " <> secret}

    assert ingest(path, "{}", [json]) |> text_response(401) == "Unauthorized"
    assert ingest(path, "{}", [json, {"authorization", "Bearer wrong"}]) |> text_response(401) == "Unauthorized"

    assert ingest(path, "{}", [json, {"authorization", "Bearer " <> String.duplicate("a", 513)}]) |> text_response(401) ==
             "Unauthorized"

    assert ingest("/api/telemetry/ingest/unknown/#{id}", "{}", [json, auth]) |> text_response(404) == "Not found"
    assert ingest(path, "{}", [{"content-type", "text/plain"}, auth]) |> text_response(415) == "Unsupported media type"

    assert ingest(path, "{}", [{"content-length", "#{2 * 1024 * 1024 + 1}"}, json, auth]) |> text_response(413) ==
             "Payload too large"

    many = Jason.encode!(for i <- 1..501, do: %{id: "#{i}", title: "t"})
    assert ingest(path, many, [json, auth]) |> text_response(413) == "Too many signals"

    # An empty content type is accepted (curl without -H), invalid JSON is a 400.
    assert ingest(path, "not json", [auth]) |> text_response(400) == "Bad request"
    assert ingest(path, ~s({"title":"no type"}), [auth]) |> json_response(200) == %{"accepted" => 1}
  end

  test "the secret of another integration, a disabled or a non-generic integration is rejected", %{
    tenant: tenant,
    app: app,
    secret: secret,
    path: path,
    integration_id: id
  } do
    admin = TestTenants.admin(tenant)

    {:ok, %{id: other_id, ingest_secret: other_secret}} =
      Telemetry.save_integration(actor(tenant, admin), %{app_id: app.id, provider: "generic", name: "Other"})

    json = {"content-type", "application/json"}

    assert ingest(path, "{}", [json, {"authorization", "Bearer " <> other_secret}]) |> text_response(401) ==
             "Unauthorized"

    {:ok, _} =
      Telemetry.save_integration(actor(tenant, admin), %{
        id: id,
        app_id: app.id,
        provider: "generic",
        name: "Generic",
        enabled: false
      })

    assert ingest(path, ~s({"title":"x"}), [json, {"authorization", "Bearer " <> secret}]) |> text_response(401) ==
             "Unauthorized"

    {:ok, %{id: sentry_id, ingest_secret: nil}} =
      Telemetry.save_integration(actor(tenant, admin), %{app_id: app.id, provider: "sentry", name: "Sentry"})

    assert ingest("/api/telemetry/ingest/tenant-a/#{sentry_id}", ~s({"title":"x"}), [
             json,
             {"authorization", "Bearer " <> secret}
           ])
           |> text_response(401)

    assert ingest("/api/telemetry/ingest/tenant-a/#{other_id}", ~s({"title":"x"}), [
             json,
             {"authorization", "Bearer " <> other_secret}
           ])
           |> json_response(200)
  end

  test "cross-tenant: the slug of tenant B does not reach the integration of tenant A", %{
    secret: secret,
    integration_id: id
  } do
    conn =
      ingest("/api/telemetry/ingest/tenant-b/#{id}", ~s({"title":"x"}), [
        {"content-type", "application/json"},
        {"authorization", "Bearer " <> secret}
      ])

    assert text_response(conn, 401) == "Unauthorized"
  end

  test "web-security: the ingest endpoint is exempt from the cross-site check", %{path: path, secret: secret} do
    conn =
      ingest(path, ~s({"title":"x"}), [
        {"content-type", "application/json"},
        {"authorization", "Bearer " <> secret},
        {"origin", "https://hooks.example.net"},
        {"sec-fetch-site", "cross-site"}
      ])

    assert json_response(conn, 200) == %{"accepted" => 1}
  end
end
