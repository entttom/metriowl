defmodule MetriOwl.ProductAnalytics.ReviewRound2Test do
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures
  import MetriOwl.ProductAnalyticsFixtures

  alias MetriOwl.ProductAnalytics.{Filters, GeoDB, Metrics, Payload}
  alias MetriOwl.TestTenants

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    %{tenant: tenant, app: app, key: key_fixture(tenant, app), admin: admin_actor(tenant)}
  end

  test "24h: previous period, windows and users use their own time window", %{admin: admin, app: app, key: key} do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    client = %{ip: "203.0.113.5", user_agent: nil}
    old = DateTime.add(now, -30 * 3600)
    ingest!(key, [swift_event("a", at: old, session_id: "1")], now: DateTime.add(old, 60), client: client)
    ingest!(key, [swift_event("a", at: DateTime.add(now, -3600), session_id: "2")], now: now, client: client)

    ov = Metrics.overview(admin, Filters.parse(%{"app" => app.id, "range" => "24h"}))
    assert ov.current.events == 1
    assert ov.previous.events == 1
    assert ov.current.users == 1.0
    assert ov.windows.d7 == ov.windows.d90
  end

  test "NUL characters are rejected or removed instead of failing in PostgreSQL" do
    assert {:error, :invalid_props} = Payload.normalize(swift_event("x", props: %{"a" => "b" <> <<0>>}), "ios")
    assert {:ok, %{os_version: "26.1"}} = Payload.normalize(swift_event("x", os_version: "26" <> <<0>> <> ".1"), "ios")
  end

  test "GeoIP download is inflated into a file and checked" do
    dir = Path.join(System.tmp_dir!(), "pa-geo-#{System.unique_integer([:positive])}")
    target = Path.join(dir, "db.mmdb.tmp")
    body = :zlib.gzip(:binary.copy("x", 300_000) <> "\xAB\xCD\xEFMaxMind.com" <> "meta")

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)
    assert :ok = GeoDB.download(:country, ~D[2026-11-26], target)
    assert File.stat!(target).size > 300_000

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 200, :zlib.gzip("not a database")) end)
    assert {:error, _} = GeoDB.download(:country, ~D[2026-11-26], target)
    File.rm_rf!(dir)
  end
end
