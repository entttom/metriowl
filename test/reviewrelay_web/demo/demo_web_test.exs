defmodule ReviewRelayWeb.DemoWebTest do
  # Web flow of the per-visitor demo: start page, start/switch/reset endpoints, banner with heartbeat and tracking,
  # server statistics page.
  use ReviewRelayWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.DemoMode.Sandbox
  alias ReviewRelay.Repo

  setup do
    Application.put_env(:reviewrelay, :demo_mode, true)
    Application.put_env(:reviewrelay, :demo_sandbox, pool_size: 0, max_active: 10, starts_per_ip_hour: 100)
    server_admin_fixture()

    on_exit(fn ->
      Application.put_env(:reviewrelay, :demo_mode, false)
      Application.delete_env(:reviewrelay, :demo_sandbox)
    end)
  end

  # A fresh client IP per test, so the per-IP start limit of one test does not leak into another.
  defp visitor do
    n = System.unique_integer([:positive])
    %{build_conn() | remote_ip: {10, rem(div(n, 65_536), 256), rem(div(n, 256), 256), rem(n, 256)}}
  end

  defp start(conn, params \\ %{}) do
    conn = post(conn, "/api/demo/start", params)
    assert redirected_to(conn, 303) == "/"
    session = get_session(conn, "rr_session")
    {recycle(conn) |> Map.put(:remote_ip, conn.remote_ip), session}
  end

  defp visit_row(tenant_id) do
    %{rows: [[id, pages, actions, active]]} =
      Repo.query!("SELECT id::text, page_views, actions, active_seconds FROM demo_visits WHERE tenant_id = $1", [
        tenant_id
      ])

    %{id: id, page_views: pages, actions: actions, active_seconds: active}
  end

  test "outside demo mode /demo goes to the login page and the endpoints do not exist" do
    Application.put_env(:reviewrelay, :demo_mode, false)
    assert {:error, {:redirect, %{to: "/login"}}} = live(build_conn(), "/demo")
    assert build_conn() |> post("/api/demo/start", %{}) |> response(404)
  end

  test "the start page and the login page offer the own demo, passing utm parameters on" do
    {:ok, _view, html} = live(build_conn(), "/demo?utm_source=website&utm_campaign=launch")
    assert html =~ "Eigene Demo starten"
    assert html =~ ~s(name="utm_source" value="website")
    assert html =~ ~s(phx-hook="DemoStart")

    login = build_conn() |> get("/login") |> html_response(200)
    assert login =~ "login-demo-start" and login =~ "/api/demo/start"
  end

  test "a visitor starts an own sandbox, sees the banner and is tracked" do
    {conn, session} = start(visitor(), %{"utm_source" => "website", "ref" => "https://news.example.org/post"})
    tenant_id = session["tenant_id"]
    assert Sandbox.active_visit(tenant_id)

    {:ok, view, html} = live(conn, "/")
    assert html =~ "demo-banner" and html =~ "Deine eigene Demo"
    assert html =~ ~s(phx-hook="DemoHeartbeat")

    visit = visit_row(tenant_id)
    assert visit.page_views == 1
    # demo_start is the first action
    assert visit.actions == 1

    Repo.query!("UPDATE demo_visits SET last_seen_at = now() - interval '30 seconds' WHERE id = $1::text::uuid", [
      visit.id
    ])

    render_hook(view, "demo:heartbeat", %{})
    assert visit_row(tenant_id).active_seconds in 29..31

    %{rows: [[source, referrer]]} =
      Repo.query!("SELECT utm_source, referrer_host FROM demo_visits WHERE tenant_id = $1", [tenant_id])

    assert {source, referrer} == {"website", "news.example.org"}
  end

  test "switching roles stays inside the own sandbox" do
    {conn, session} = start(visitor())
    tenant_id = session["tenant_id"]

    switched = post(conn, "/api/demo/switch", %{"role" => "editor"})
    assert redirected_to(switched, 303) == "/"
    editor_session = get_session(switched, "rr_session")
    assert editor_session["tenant_id"] == tenant_id
    assert editor_session["user_id"] == Sandbox.user_for_role(tenant_id, "editor")

    # A visitor without a sandbox (or a regular tenant user) cannot switch into anything.
    stranger = post(visitor(), "/api/demo/switch", %{"role" => "admin"})
    assert redirected_to(stranger, 303) == "/demo"
    refute get_session(stranger, "rr_session")
  end

  test "reset gives the visitor a fresh sandbox, the old one is gone" do
    {conn, session} = start(visitor())
    old = session["tenant_id"]

    reset = post(conn, "/api/demo/reset", %{})
    assert redirected_to(reset, 303) == "/"
    new = get_session(reset, "rr_session")["tenant_id"]
    refute new == old
    assert {:ok, nil} = ReviewRelay.Tenants.get(old)
    assert Sandbox.active_visit(new)
  end

  test "starts are limited per client IP" do
    Application.put_env(:reviewrelay, :demo_sandbox, pool_size: 0, max_active: 10, starts_per_ip_hour: 1)
    ip = visitor().remote_ip

    start(%{build_conn() | remote_ip: ip})
    limited = post(%{build_conn() | remote_ip: ip}, "/api/demo/start", %{})
    assert redirected_to(limited, 303) == "/demo"
    assert Phoenix.Flash.get(limited.assigns.flash, :error).message =~ "viele Demos"
  end

  test "the statistics page is for real server administrators only" do
    {_conn, _session} = start(visitor(), %{"utm_source" => "newsletter"})

    admin = server_admin_fixture()
    {:ok, view, html} = live(log_in_server_admin(build_conn(), admin), "/server/demo-stats")
    assert html =~ "Demo-Statistik"
    assert html =~ "newsletter"
    assert html =~ "demo_start"
    assert render_patch(view, "/server/demo-stats?days=7") =~ "Besucher"

    public = server_admin_fixture(%{email: ReviewRelay.DemoMode.server_account()})

    assert {:error, {:redirect, %{to: "/server/tenants"}}} =
             live(log_in_server_admin(build_conn(), public), "/server/demo-stats")
  end
end
