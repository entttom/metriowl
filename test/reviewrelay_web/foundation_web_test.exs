defmodule ReviewRelayWeb.FoundationWebTest do
  # Port of the header/CSRF checks in src/scripts/web-security-test.ts that belong to the foundation.
  use ReviewRelayWeb.ConnCase, async: true

  alias ReviewRelay.Auth.ClientIP
  alias ReviewRelayWeb.Plugs.RequestOrigin
  alias ReviewRelayWeb.ReturnTo

  test "GET /api/health returns 200 with the expected shape", %{conn: conn} do
    conn = get(conn, "/api/health")
    assert %{"ok" => true, "service" => "reviewrelay", "controlDb" => "ok"} = json_response(conn, 200)
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "frame-ancestors 'none'"
    refute csp =~ "nonce-"
  end

  test "cross-site POSTs to session API routes are rejected", %{conn: conn} do
    blocked =
      %{conn | method: "POST", request_path: "/api/reviews/assign", host: "app.example"}
      |> put_req_header("origin", "https://evil.example")
      |> RequestOrigin.call([])

    assert blocked.halted
    assert blocked.status == 403

    sibling =
      %{conn | method: "POST", request_path: "/api/reviews/assign"}
      |> put_req_header("sec-fetch-site", "same-site")
      |> RequestOrigin.call([])

    assert sibling.status == 403

    same =
      %{conn | method: "POST", request_path: "/api/reviews/assign", host: "app.example"}
      |> put_req_header("origin", "http://app.example")
      |> RequestOrigin.call([])

    refute same.halted
    refute (%{conn | method: "GET", request_path: "/api/x"} |> RequestOrigin.call([])).halted
  end

  test "machine endpoints are exempt from the origin check" do
    refute RequestOrigin.exempt?("/api/auth/login")
    assert RequestOrigin.exempt?("/api/v1/reviews")
    assert RequestOrigin.exempt?("/api/mcp")
    assert RequestOrigin.exempt?("/api/telemetry/ingest/x/y")
    assert RequestOrigin.exempt?("/api/collaboration/slack/t/c")
    assert RequestOrigin.exempt?("/api/health")
    refute RequestOrigin.exempt?("/api/v1x")
  end

  test "return_to only accepts same-origin relative paths" do
    assert ReturnTo.safe("/reviews?x=1", "/") == "/reviews?x=1"
    assert ReturnTo.safe("//evil.example", "/") == "/"
    assert ReturnTo.safe("https://evil.example", "/") == "/"
    assert ReturnTo.safe("/\\evil", "/") == "/"
    assert ReturnTo.safe("/feedback?tab=x", "/f", ["/feedback"]) == "/feedback?tab=x"
    assert ReturnTo.safe("/settings", "/f", ["/feedback"]) == "/f"
  end

  test "client IP uses the trusted proxy hop and normalizes addresses" do
    assert ClientIP.from_headers([{"x-forwarded-for", "1.2.3.4, 5.6.7.8"}]) == "5.6.7.8"
    assert ClientIP.normalize("[2001:db8:1:2:3:4:5:6]:443") == "2001:db8:1:2::/64"
    assert ClientIP.normalize("::ffff:10.0.0.1") == "10.0.0.1"
    assert ClientIP.normalize("1.2.3.4:8080") == "1.2.3.4"
    assert ClientIP.normalize("nonsense") == nil
  end

  test "relative times use readable German units (no ambiguous \"M.\" for months and minutes)" do
    now = ~U[2026-11-16 12:00:00Z]
    ago = fn ms -> DateTime.add(now, -ms, :millisecond) end
    ahead = fn ms -> DateTime.add(now, ms, :millisecond) end
    day = 86_400_000

    assert ReviewRelayWeb.Format.relative(ago.(30_000), "de", now) == "gerade eben"
    assert ReviewRelayWeb.Format.relative(ago.(3 * 60_000), "de", now) == "vor 3 Min."
    assert ReviewRelayWeb.Format.relative(ago.(3 * 3_600_000), "de", now) == "vor 3 Std."
    assert ReviewRelayWeb.Format.relative(ago.(day), "de", now) == "gestern"
    assert ReviewRelayWeb.Format.relative(ago.(3 * day), "de", now) == "vor 3 Tagen"
    assert ReviewRelayWeb.Format.relative(ahead.(2 * day), "de", now) == "in 2 Tagen"
    assert ReviewRelayWeb.Format.relative(ago.(7 * day), "de", now) == "vor 1 Woche"
    assert ReviewRelayWeb.Format.relative(ago.(14 * day), "de", now) == "vor 2 Wochen"
    assert ReviewRelayWeb.Format.relative(ago.(30 * day), "de", now) == "vor 1 Monat"
    assert ReviewRelayWeb.Format.relative(ago.(90 * day), "de", now) == "vor 3 Monaten"
    assert ReviewRelayWeb.Format.relative(ago.(365 * day), "de", now) == "vor 1 Jahr"
    assert ReviewRelayWeb.Format.relative(ago.(730 * day), "de", now) == "vor 2 Jahren"

    assert ReviewRelayWeb.Format.relative(ago.(3 * day), "en", now) == "3 days ago"
    assert ReviewRelayWeb.Format.relative(ago.(90 * day), "en", now) == "3 mo. ago"
  end

  # The login page renders the preferences as <select data-pref>; a click on such a select carries no data-value, so
  # the click handler must only react to the segmented buttons (otherwise the cookie became "undefined" and the page
  # reloaded before an option could be chosen).
  test "the preferences hook handles clicks only on buttons and selects on change" do
    source = File.read!(Path.expand("../../assets/js/hooks/core.js", __DIR__))
    assert source =~ ~s|event.target.closest("button[data-pref]")|
    refute source =~ ~s|event.target.closest("[data-pref]")|
    assert source =~ ~s|event.target.closest("select[data-pref]")|
  end
end
