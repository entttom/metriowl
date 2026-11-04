defmodule ReviewRelayWeb.Sales.ExportControllerTest do
  @moduledoc "`GET /api/sales/export`: authentication, headers, BOM, columns by financial access, filters, audit."
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.InsightsFixtures, only: [restricted_actor: 2]
  import ReviewRelay.SalesFixtures

  require Ash.Query

  alias ReviewRelay.Accounts.AuditLog
  alias ReviewRelay.Sales.Filters

  setup %{conn: conn} do
    tenant = TestTenants.a()
    %{conn: conn, tenant: tenant, admin: TestTenants.admin(tenant), app: app_fixture(tenant, %{name: "Pulse"})}
  end

  defp audit_rows(tenant, event) do
    AuditLog
    |> Ash.Query.filter(event == ^event)
    |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
  end

  defp header(conn) do
    conn.resp_body |> String.trim_leading("﻿") |> String.split("\r\n") |> List.first() |> String.split(",")
  end

  test "anonymous requests are refused", %{conn: conn} do
    assert conn |> get("/api/sales/export?kind=daily") |> response(401)
  end

  test "a cross-site navigation (SameSite=Lax cookie) neither exports nor writes an audit entry", %{
    conn: conn,
    tenant: tenant,
    admin: admin
  } do
    for headers <- [
          [{"sec-fetch-site", "cross-site"}],
          [{"sec-fetch-site", "same-site"}],
          [{"origin", "https://evil.example"}]
        ] do
      c =
        Enum.reduce(headers, build_conn() |> log_in_user(tenant, admin), fn {k, v}, c -> put_req_header(c, k, v) end)
        |> get("/api/sales/export?kind=daily")

      assert c.status == 403
      refute c.resp_body =~ "date,"
    end

    assert audit_rows(tenant, "sales.exported") == []

    # the page's own link (same origin) and a typed URL / bookmark (`none`) still work
    for site <- ["same-origin", "none"] do
      c = conn |> recycle() |> log_in_user(tenant, admin) |> put_req_header("sec-fetch-site", site)
      assert c |> get("/api/sales/export?kind=daily") |> response(200)
    end
  end

  test "a financial actor gets a BOM-prefixed CSV attachment that is never cached", %{
    conn: conn,
    tenant: tenant,
    admin: admin
  } do
    conn = conn |> log_in_user(tenant, admin) |> get("/api/sales/export?kind=daily")

    assert conn.status == 200
    assert [content_type] = get_resp_header(conn, "content-type")
    assert content_type =~ "text/csv"
    assert content_type =~ "utf-8"
    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ ~s(attachment; filename="sales-daily-)
    assert disposition =~ ".csv"
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert String.starts_with?(conn.resp_body, "﻿")
    assert String.ends_with?(conn.resp_body, "\r\n")

    columns = header(conn)
    assert "date" in columns
    assert "downloads" in columns
    assert "proceeds" in columns
    assert "currency" in columns
  end

  test "non-financial actors never receive money columns", %{conn: conn, tenant: tenant} do
    editor = user_with_role(tenant, "editor")
    conn = conn |> log_in_user(tenant, editor) |> get("/api/sales/export?kind=daily&currency=EUR")

    assert conn.status == 200
    columns = header(conn)
    assert "downloads" in columns
    for money <- ~w(currency proceeds revenue refund_proceeds), do: refute(money in columns)

    for kind <- ~w(countries platforms products combined funnel) do
      c = build_conn() |> log_in_user(tenant, editor) |> get("/api/sales/export?kind=#{kind}")
      assert c.status == 200
      refute "proceeds" in header(c)
    end
  end

  test "a granted editor gets the money columns", %{conn: conn, tenant: tenant} do
    editor = user_with_role(tenant, "editor")
    grant_financial_fixture(tenant, editor)
    conn = conn |> log_in_user(tenant, editor) |> get("/api/sales/export?kind=countries")
    assert "proceeds" in header(conn)
  end

  test "payouts are for financial actors only", %{conn: conn, tenant: tenant, admin: admin} do
    viewer = user_with_role(tenant, "viewer")
    assert conn |> log_in_user(tenant, viewer) |> get("/api/sales/export?kind=payouts") |> response(403)

    ok = build_conn() |> log_in_user(tenant, admin) |> get("/api/sales/export?kind=payouts")
    assert ok.status == 200
    assert "fiscal_month" in header(ok)
  end

  test "unknown kinds are a 400", %{conn: conn, tenant: tenant, admin: admin} do
    assert conn |> log_in_user(tenant, admin) |> get("/api/sales/export?kind=everything") |> response(400)
  end

  test "the filters are honoured in the file name and written to the audit log", %{
    conn: conn,
    tenant: tenant,
    admin: admin,
    app: app
  } do
    to = Date.add(Filters.pacific_today(), -3)
    from = Date.add(to, -9)

    path =
      "/api/sales/export?" <>
        URI.encode_query(%{
          "kind" => "countries",
          "from" => Date.to_iso8601(from),
          "to" => Date.to_iso8601(to),
          "apps" => app.id,
          "country" => "de",
          "platform" => "ios"
        })

    conn = conn |> log_in_user(tenant, admin) |> get(path)
    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "sales-countries-#{from}_#{to}.csv"

    assert [entry] = audit_rows(tenant, "sales.exported")
    assert entry.actor =~ "web:"
    assert entry.entity_type == "sales_export"
    detail = Jason.decode!(entry.detail)
    assert detail["kind"] == "countries"
    assert detail["from"] == Date.to_iso8601(from)
    assert detail["to"] == Date.to_iso8601(to)
    assert detail["apps"] == [app.id]
    assert detail["country"] == "DE"
    assert detail["platform"] == "ios"
    assert detail["financial"] == true
  end

  test "the app list is limited to the apps the user may access", %{conn: conn, tenant: tenant, app: app} do
    hidden = app_fixture(tenant, %{name: "Hidden"})
    {user, _actor} = restricted_actor(tenant, [app.id])

    conn |> log_in_user(tenant, user) |> get("/api/sales/export?kind=daily&apps=#{hidden.id},#{app.id}")

    assert [entry] = audit_rows(tenant, "sales.exported")
    assert Jason.decode!(entry.detail)["apps"] == [app.id]
    refute entry.detail =~ hidden.id
  end

  test "other tenants' app ids never reach the audit log", %{conn: conn, tenant: tenant, admin: admin} do
    foreign = app_fixture(TestTenants.b(), %{name: "Foreign"})
    conn |> log_in_user(tenant, admin) |> get("/api/sales/export?kind=daily&apps=#{foreign.id}")

    assert [entry] = audit_rows(tenant, "sales.exported")
    refute entry.detail =~ foreign.id
  end

  test "unauthenticated requests write no audit entry", %{conn: conn, tenant: tenant} do
    get(conn, "/api/sales/export?kind=daily")
    assert audit_rows(tenant, "sales.exported") == []
  end
end
