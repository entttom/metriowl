defmodule ReviewRelayWeb.Public.WebSecurityTest do
  @moduledoc """
  Ports the public-endpoint checks of `src/scripts/web-security-test.ts` (CSRF exemption of machine endpoints),
  `GET /api/live`, the static PWA files and the lenient JSON parser proposed to the foundation.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.PublicFixtures
  alias ReviewRelay.Public.LiveRevision
  alias ReviewRelayWeb.Plugs.RequestOrigin

  defp origin_check(path, headers) do
    conn = %{Phoenix.ConnTest.build_conn(:post, path) | host: "reviews.example.com"}
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    RequestOrigin.call(conn, [])
  end

  describe "web-security: CSRF exemption of machine endpoints" do
    test "header-less and cross-site POSTs to machine endpoints pass the origin check" do
      for path <- [
            "/api/v1/reviews",
            "/api/collaboration/slack/x",
            "/api/mcp",
            "/api/telemetry/ingest/t/i",
            "/api/health"
          ] do
        refute origin_check(path, []).halted, "Header-less POST to #{path} was rejected"

        refute origin_check(path, [
                 {"origin", "https://hooks.example.net"},
                 {"sec-fetch-site", "cross-site"}
               ]).halted,
               "Machine endpoint #{path} is not exempt"
      end
    end

    test "the exemption prefix does not match non-machine paths" do
      assert origin_check("/api/v1x", [{"sec-fetch-site", "cross-site"}]).halted
      assert origin_check("/api/public/handoff/t/x", [{"sec-fetch-site", "cross-site"}]).halted
    end

    test "machine endpoints answer cross-site requests with their own auth, not a CSRF block" do
      put_contracts(%{})
      tenant = TestTenants.a()
      token = api_token(tenant, TestTenants.admin(tenant), ["analytics:read", "notes:write"])
      review = review_fixture(tenant, app_fixture(tenant))

      cross_site = fn conn ->
        conn
        |> put_req_header("origin", "https://hooks.example.net")
        |> put_req_header("sec-fetch-site", "cross-site")
        |> put_req_header("content-type", "application/json")
      end

      conn =
        build_conn()
        |> cross_site.()
        |> api_headers(tenant, token)
        |> post("/api/mcp", ~s({"jsonrpc":"2.0","id":7,"method":"initialize"}))

      assert json_response(conn, 200)["id"] == 7

      conn =
        build_conn()
        |> cross_site.()
        |> api_headers(tenant, token)
        |> post("/api/v1/reviews/#{review.id}/notes", ~s({"body":"x"}))

      assert json_response(conn, 201)

      conn = build_conn() |> cross_site.() |> post("/api/mcp", ~s({"jsonrpc":"2.0","id":1,"method":"initialize"}))
      assert json_response(conn, 401)["error"] == "unauthorized"
    end
  end

  describe "GET /api/live" do
    test "returns the revision for a signed-in user and changes with the data", %{conn: conn} do
      tenant = TestTenants.a()
      user = user_fixture(tenant)
      conn = log_in_user(conn, tenant, user) |> get("/api/live")
      assert %{"revision" => revision} = json_response(conn, 200)
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert [%{"count" => _, "updated" => _} | _] = Jason.decode!(revision)

      app_fixture(tenant)

      assert %{"revision" => changed} =
               build_conn() |> log_in_user(tenant, user) |> get("/api/live") |> json_response(200)

      refute changed == revision
    end

    test "401 without a session" do
      conn = build_conn() |> init_test_session(%{}) |> get("/api/live")
      assert json_response(conn, 401) == %{"error" => "Unauthorized"}
    end

    test "PubSub change notifications per tenant" do
      tenant = TestTenants.a()
      LiveRevision.subscribe(tenant.id)
      LiveRevision.broadcast(tenant.id, :reviews)
      assert_receive {:live_changed, :reviews}
      LiveRevision.broadcast(TestTenants.b().id, :reviews)
      refute_receive {:live_changed, _}, 50
    end
  end

  describe "PWA files" do
    test "service worker: own cache name, same-origin rules, push defaults" do
      sw = File.read!(Application.app_dir(:reviewrelay, "priv/static/sw.js"))
      assert sw =~ ~s(const STATIC_CACHE = "reviewrelay-static-v5")
      assert sw =~ "url.origin !== self.location.origin"
      assert sw =~ "target.origin === self.location.origin"
      assert sw =~ ~s(tag: "reviewrelay")
      refute sw =~ "revadra"

      conn = get(build_conn(), "/sw.js")
      assert conn.status == 200
    end

    test "offline page reads the reviewrelay_locale cookie" do
      assert File.read!(Application.app_dir(:reviewrelay, "priv/static/offline.js")) =~ "reviewrelay_locale="
      assert get(build_conn(), "/offline.html").status == 200
    end
  end

  describe "LenientJSON parser (proposed for the endpoint)" do
    defp parse(path, body) do
      opts = Plug.Parsers.init(parsers: [ReviewRelayWeb.Public.LenientJSON], json_decoder: Jason, pass: ["*/*"])

      Phoenix.ConnTest.build_conn(:post, path, body)
      |> put_req_header("content-type", "application/json")
      |> Plug.Parsers.call(opts)
    end

    test "machine paths get through with empty params and the controller answers -32700" do
      conn = parse("/api/mcp", "{broken")
      assert conn.body_params == %{}
      conn = ReviewRelayWeb.MCPController.call(conn, :handle)
      assert Jason.decode!(conn.resp_body)["error"]["code"] == -32_700
    end

    test "valid JSON is parsed and other paths still raise" do
      assert parse("/api/v1/reviews/x/notes", ~s({"body":"x"})).body_params == %{"body" => "x"}
      assert_raise Plug.Parsers.ParseError, fn -> parse("/api/auth/login", "{broken") end
      assert ReviewRelayWeb.Public.LenientJSON.lenient?("/api/telemetry/ingest/t/i")
      refute ReviewRelayWeb.Public.LenientJSON.lenient?("/api/v1x")
    end
  end
end
