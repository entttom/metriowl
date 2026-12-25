defmodule MetriOwlWeb.ProductAnalytics.ErrorsSessionsTest do
  @moduledoc "Error reports and past sessions: domain reads, dashboard tabs, REST, MCP, tenant isolation."
  use MetriOwlWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import MetriOwl.ProductAnalyticsFixtures

  alias MetriOwl.ProductAnalytics.{Errors, Filters, Keys, Sessions, Tools}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app)
    {:ok, resolved} = Keys.resolve(key.key)
    session = swift_session_id()
    t = DateTime.add(DateTime.utc_now(), -120)

    ingest!(key, [
      swift_event("app_started", at: t, session_id: session),
      swift_event("paywall_shown", at: DateTime.add(t, 30), session_id: session)
    ])

    for i <- 1..3 do
      {:ok, _} =
        MetriOwl.ProductAnalytics.ErrorReports.ingest(resolved, %{
          "errorMessage" => "Decoding failed #{i}",
          "errorType" => "DecodingError",
          "stackTrace" => "0 MyApp 0x0001 main + 12",
          "sessionId" => session,
          "severity" => "fatal",
          "appVersion" => "2.4.0"
        })
    end

    {:ok, _} =
      MetriOwl.ProductAnalytics.ErrorReports.ingest(resolved, %{"errorMessage" => "Timeout", "errorType" => "URLError"})

    %{tenant: tenant, app: app, session: session, admin: admin_actor(tenant)}
  end

  defp filters(app), do: Filters.parse(%{"app" => app.id, "range" => "7d"})

  test "groups, reports, detail and the reports of a session", %{admin: admin, app: app, session: session} do
    %{groups: [top, _], total: 2} = Errors.groups(admin, filters(app))
    assert %{error_type: "DecodingError", count: 3, sessions: 1, severity: "fatal", versions: ["2.4.0"]} = top

    %{errors: reports, total: 3} = Errors.list(admin, filters(app), fingerprint: top.fingerprint)
    detail = Errors.get(admin, app.id, hd(reports).id)
    assert detail.stack_trace =~ "main"
    assert [%{error_type: "DecodingError", count: 3}, %{error_type: "URLError"}] = Errors.types(admin, filters(app))

    timeline = Sessions.timeline(admin, app.id, session)
    assert [%{name: "app_started", gap_s: nil}, %{name: "paywall_shown", gap_s: 30}] = timeline.events
    assert length(timeline.errors) == 3

    assert %{sessions: [%{session_id: ^session, event_count: 2, duration_s: 30}], total: 1} =
             Sessions.list(admin, filters(app))

    assert %{total: 1} = Sessions.list(admin, Filters.parse(%{"app" => app.id, "event_name" => "paywall_shown"}))
    assert %{total: 0} = Sessions.list(admin, Filters.parse(%{"app" => app.id, "event_name" => "purchase"}))
  end

  test "another tenant sees nothing", %{app: app, session: session} do
    other = admin_actor(TestTenants.b())
    assert %{groups: [], total: 0} = Errors.groups(other, filters(app))
    assert Sessions.timeline(other, app.id, session) == nil
  end

  test "dashboard tabs, REST and MCP", %{conn: conn, tenant: t, app: app, session: session} do
    conn = log_in_user(conn, t, TestTenants.admin(t))

    {:ok, view, _html} = live(conn, "/usage?tab=errors&app=#{app.id}")
    html = render_async(view, 10_000)
    assert html =~ "DecodingError" and html =~ "URLError"

    {:ok, view, _html} = live(conn, "/usage?tab=sessions&app=#{app.id}&session=#{session}&session_app=#{app.id}")
    html = render_async(view, 10_000)
    assert html =~ "paywall_shown" and html =~ "+30 s"

    MetriOwl.ProductAnalytics.Maintenance.run(t.id)
    {:ok, view, _html} = live(conn, "/usage?tab=export&app=#{app.id}")
    html = render_async(view, 10_000)
    assert html =~ "/api/usage/export/raw?" and html =~ "format=json"

    # with data of a second app the error list names the app of each row
    other = app_fixture(t, %{name: "Zweite App"})
    ingest!(key_fixture(t, other), [swift_event("app_started")])
    {:ok, view, _html} = live(conn, "/usage?tab=errors")
    render_async(view, 10_000)
    assert has_element?(view, "table td", app.name)

    # crafted parameters do not crash the LiveView
    {:ok, view, _html} = live(conn, "/usage?tab=sessions&page[a]=1&app=#{app.id}")
    assert render_async(view, 10_000) =~ "usage-sessions-head"
    {:ok, view, _html} = live(conn, "/usage?app=#{app.id}")
    render_async(view, 10_000)
    render_hook(view, "block_move", %{"id" => "x", "dir" => "down"})
    render_hook(view, "compare_events", %{"events" => %{"x" => "a", "0" => %{"y" => "1"}}})
    assert Process.alive?(view.pid)

    {:ok, result} = Tools.call("usage_errors", %{"appId" => app.id}, admin_actor(t))
    assert %{"groups" => [%{"errorType" => "DecodingError"} | _]} = result
    {:ok, result} = Tools.call("usage_sessions", %{"appId" => app.id, "sessionId" => session}, admin_actor(t))
    assert length(result["events"]) == 2
  end
end
