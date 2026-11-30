defmodule MetriOwlWeb.ProductAnalytics.AptabaseIngestTest do
  @moduledoc """
  Ingestion features added for Aptabase parity: CORS for the web SDK, web events completed from the User-Agent,
  daily user hash, GeoIP, PII cleaning and rejection statistics.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.ProductAnalytics.{Config, Geo, PII, Rejections, UserAgent}
  alias MetriOwl.Repo

  @chrome "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36"

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app, %{platform: "web"})
    %{tenant: tenant, app: app, key: key}
  end

  defp post_event(conn, key, event, ua \\ @chrome) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("app-key", key.key)
    |> put_req_header("origin", "https://app.example.com")
    |> put_req_header("user-agent", ua)
    |> post("/api/v0/event", Jason.encode!(event))
  end

  defp rows(tenant, sql), do: SQL.run(tenant.id, fn -> Repo.query!(sql) |> SQL.rows() end)

  test "CORS preflight and headers, also on rejections", %{conn: conn, key: key} do
    pre =
      conn
      |> put_req_header("origin", "https://app.example.com")
      |> put_req_header("access-control-request-method", "POST")
      |> put_req_header("access-control-request-headers", "app-key,content-type")
      |> options("/api/v0/event")

    assert pre.status == 204
    assert get_resp_header(pre, "access-control-allow-origin") == ["*"]
    assert [headers] = get_resp_header(pre, "access-control-allow-headers")
    assert headers =~ "App-Key"
    assert get_resp_header(pre, "access-control-allow-credentials") == []

    bad = build_conn() |> put_req_header("app-key", key.key) |> put_req_header("content-type", "text/plain")
    bad = post(bad, "/api/v0/event", "x")
    assert bad.status == 415
    assert get_resp_header(bad, "access-control-allow-origin") == ["*"]

    other = build_conn() |> get("/api/v1/usage/apps")
    assert get_resp_header(other, "access-control-allow-origin") == []
  end

  test "web SDK event: OS and browser from the User-Agent, daily user hash per session", %{
    conn: conn,
    tenant: t,
    key: key
  } do
    session = swift_session_id()

    assert %{"accepted" => 1} =
             conn |> post_event(key, web_event("page_view", session_id: session)) |> json_response(200)

    # same session from another network: the hash stays
    conn2 = build_conn() |> Map.put(:remote_ip, {10, 1, 2, 3})
    assert %{"accepted" => 1} = post_event(conn2, key, web_event("click", session_id: session)) |> json_response(200)

    [a, b] =
      rows(t, "SELECT platform, os_name, os_version, engine_name, engine_version, user_hash FROM pa_events ORDER BY id")

    assert %{"platform" => "web", "os_name" => "macOS", "os_version" => "10.15.7", "engine_name" => "Chrome"} = a
    assert a["engine_version"] == "142.0.0.0"
    assert is_binary(a["user_hash"]) and byte_size(a["user_hash"]) == 32
    assert b["user_hash"] == a["user_hash"]

    # the hash input never reaches the database
    refute rows(t, "SELECT * FROM pa_events") |> inspect() =~ "127.0.0.1"
    assert [%{"user_hash" => hash}] = rows(t, "SELECT user_hash FROM pa_sessions")
    assert hash == a["user_hash"]
  end

  test "user hash switched off: no hash, salts deleted", %{conn: conn, tenant: t, key: key} do
    post_event(conn, key, web_event("a"))
    assert [%{"n" => 1}] = rows(t, "SELECT COUNT(*) AS n FROM pa_daily_salts")

    {:ok, _} = Config.update(admin_actor(t), %{"user_hash_enabled" => "false"})
    assert [%{"n" => 0}] = rows(t, "SELECT COUNT(*) AS n FROM pa_daily_salts")

    post_event(build_conn(), key, web_event("b"))
    assert [%{"user_hash" => nil}] = rows(t, "SELECT user_hash FROM pa_events WHERE event_name = 'b'")
  end

  test "GeoIP only when enabled; CDN headers only from a trusted proxy", %{tenant: t, key: key} do
    :ok =
      Geolix.load_database(%{
        id: Geo.database(),
        adapter: Geolix.Adapter.Fake,
        data: %{{203, 0, 113, 7} => %{country: %{iso_code: "AT"}, subdivisions: [%{names: %{en: "Vienna"}}]}}
      })

    on_exit(fn -> Geolix.unload_database(Geo.database()) end)

    remote = fn -> build_conn() |> Map.put(:remote_ip, {203, 0, 113, 7}) end

    post_event(remote.(), key, web_event("before"))
    {:ok, _} = Config.update(admin_actor(t), %{"geo_enabled" => "true"})
    post_event(remote.(), key, web_event("after"))

    # a client cannot choose its country: the header of an untrusted peer is ignored
    remote.() |> put_req_header("cf-ipcountry", "US") |> post_event(key, web_event("spoofed"))

    # behind a trusted proxy the header counts only for the configured CDN
    build_conn()
    |> Map.put(:remote_ip, {127, 0, 0, 1})
    |> put_req_header("cf-ipcountry", "de")
    |> post_event(key, web_event("no_cdn"))

    Application.put_env(:metriowl, :geoip_headers, "cloudflare")
    on_exit(fn -> Application.delete_env(:metriowl, :geoip_headers) end)

    build_conn()
    |> Map.put(:remote_ip, {127, 0, 0, 1})
    |> put_req_header("cf-ipcountry", "de")
    |> post_event(key, web_event("cdn"))

    geo = rows(t, "SELECT event_name, country_code, region_name FROM pa_events") |> Map.new(&{&1["event_name"], &1})
    assert geo["before"]["country_code"] == ""
    assert %{"country_code" => "AT", "region_name" => "Vienna"} = geo["after"]
    assert geo["spoofed"]["country_code"] == "AT"
    assert geo["cdn"]["country_code"] == "DE"
    assert geo["no_cdn"]["country_code"] == ""

    live = MetriOwl.ProductAnalytics.Live.snapshot(admin_actor(t), MetriOwl.ProductAnalytics.Filters.parse(%{}))
    assert Enum.any?(live.geo, &(&1.country == "AT" and &1.region == "Vienna"))
  end

  test "personal data in properties is cleaned", %{conn: conn, tenant: t, key: key} do
    post_event(
      conn,
      key,
      web_event("x",
        props: %{
          "note" => "call +43 660 1234567 or mail a.b@example.com",
          "v" => "2.4.1.7",
          "order" => "1732615200000"
        }
      )
    )

    [%{"props" => props}] = rows(t, "SELECT props FROM pa_events")
    assert props["note"] == "call [redacted] or mail [redacted]"
    assert props["v"] == "2.4.1.7"
    assert props["order"] == "1732615200000"

    assert PII.clean("token=abcdefghijklmnop1234 at 10.0.0.12 card 4242 4242 4242 4242") ==
             "token=[redacted] at [redacted] card [redacted]"

    assert PII.clean("std::vector at 0x1f2e3d version 26.1.2 build 20400") ==
             "std::vector at 0x1f2e3d version 26.1.2 build 20400"
  end

  test "rejections are counted per key and reason", %{conn: conn, tenant: t, key: key} do
    conn |> post_event(key, %{"eventName" => ""}) |> json_response(400)
    post_event(build_conn(), key, web_event("ok"))
    Rejections.flush()

    # Die Zähler liegen in ETS und überleben den Sandbox-Rollback: `flush` schreibt auch Reste anderer Tests.
    assert [%{reason: "invalid_event", count: 1}] = Enum.filter(Rejections.summary(t.id), &(&1.key_id == key.id))
  end

  test "User-Agent parsing" do
    assert UserAgent.os("Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X)") == {"iOS", "26.1"}
    assert UserAgent.os("Mozilla/5.0 (Windows NT 10.0; Win64; x64)") == {"Windows", "10.0"}
    assert {"Edge", "142.0.0.0"} = UserAgent.browser(@chrome <> " Edg/142.0.0.0")

    assert {"Firefox", "145.0"} =
             UserAgent.browser("Mozilla/5.0 (X11; Linux x86_64; rv:145.0) Gecko/20100101 Firefox/145.0")

    assert {"Safari", "26.1"} =
             UserAgent.browser("Mozilla/5.0 (Macintosh) AppleWebKit/605.1.15 Version/26.1 Safari/605.1.15")
  end
end
