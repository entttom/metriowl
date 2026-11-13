defmodule ReviewRelayWeb.Sales.Security.ForgedInputTest do
  @moduledoc """
  QA: forged ids, filters and event payloads in the sales and ASO LiveViews and the CSV endpoint must never crash a
  view, leak data of other tenants or hidden apps, run unbounded queries or inject headers.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.SalesFixtures
  import ReviewRelay.SalesIntelFixtures, only: [insert_daily: 4]

  alias ReviewRelay.Sales.Filters

  setup %{conn: conn} do
    tenant = TestTenants.a()
    other = TestTenants.b()
    alpha = app_fixture(tenant, %{name: "AlphaVisible"})
    beta = app_fixture(tenant, %{name: "BetaHiddenApp"})
    foreign = app_fixture(other, %{name: "ForeignTenantApp"})
    src = source_fixture(tenant)
    day = Date.add(Filters.pacific_today(), -2)

    for app <- [alpha, beta] do
      insert_daily(tenant, src, app, [%{report_date: day, kind: "download", units: 5}])
    end

    insight = insight_fixture(tenant, beta, %{insight_key: "beta-i"})
    foreign_insight = insight_fixture(other, foreign, %{insight_key: "foreign-i"})
    report = report_fixture(tenant, beta, %{})
    foreign_report = report_fixture(other, foreign, %{})

    %{
      conn: conn,
      tenant: tenant,
      other: other,
      alpha: alpha,
      beta: beta,
      foreign: foreign,
      insight: insight,
      foreign_insight: foreign_insight,
      report: report,
      foreign_report: foreign_report,
      viewer: user_with_role(tenant, "viewer", apps: [alpha]),
      admin: TestTenants.admin(tenant)
    }
  end

  defp leaks?(html, markers), do: Enum.any?(markers, &String.contains?(html, &1))

  describe "IDOR on detail pages" do
    test "hidden-app, foreign-tenant and nonsense ids are 404 for app, report and ASO pages", ctx do
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.viewer)

      for path <- [
            "/sales/apps/#{ctx.beta.id}",
            "/sales/apps/#{ctx.foreign.id}",
            "/sales/apps/nonsense",
            "/sales/apps/%27%3B%20DROP%20TABLE%20apps%3B--",
            "/sales/reports/#{ctx.report.id}",
            "/sales/reports/#{ctx.foreign_report.id}",
            "/aso/apps/#{ctx.beta.id}",
            "/aso/apps/#{ctx.foreign.id}",
            "/aso/apps/nonsense"
          ] do
        assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn -> live(conn, path) end
      end
    end

    test "workspace pages never list hidden or foreign data to a restricted viewer", ctx do
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.viewer)

      for path <- ["/sales", "/sales/insights", "/sales/reports", "/aso"] do
        {:ok, view, html} = live(conn, path)
        html = html <> render_async(view)
        refute leaks?(html, ["BetaHiddenApp", "ForeignTenantApp"]), "#{path} leaks an inaccessible app"
      end
    end

    test "forged apps= filters on a restricted view only ever show accessible apps", ctx do
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.viewer)
      query = "apps=#{ctx.beta.id},#{ctx.foreign.id},#{ctx.alpha.id}"
      {:ok, view, html} = live(conn, "/sales?" <> query)
      html = html <> render_async(view)
      refute leaks?(html, ["BetaHiddenApp", "ForeignTenantApp"])
      assert html =~ "AlphaVisible"
    end
  end

  describe "event forgery" do
    test "insight events with foreign or hidden ids change nothing", ctx do
      conn = log_in_user(ctx.conn, ctx.tenant, TestTenants.admin(ctx.tenant))
      {:ok, view, _} = live(conn, "/sales/insights")

      for id <- [ctx.foreign_insight.id, "nonsense", String.duplicate("x", 5000)],
          event <- ["acknowledge", "resolve", "explain"] do
        render_hook(view, event, %{"id" => id})
      end

      assert Ash.get!(ReviewRelay.Sales.SalesInsight, ctx.foreign_insight.id, sys(ctx.other)).state == "open"
      assert Process.alive?(view.pid)
    end

    test "a viewer cannot acknowledge or resolve even visible insights", ctx do
      visible = insight_fixture(ctx.tenant, ctx.alpha, %{insight_key: "alpha-i"})
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.viewer)
      {:ok, view, _} = live(conn, "/sales/insights")
      render_hook(view, "acknowledge", %{"id" => visible.id})
      render_hook(view, "resolve", %{"id" => visible.id})
      assert Ash.get!(ReviewRelay.Sales.SalesInsight, visible.id, sys(ctx.tenant)).state == "open"
    end

    test "malformed filter payloads do not crash the overview, app, payout or insight pages", ctx do
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.admin)

      payloads = [
        %{},
        %{"from" => ["2026-01-01"], "to" => %{"a" => "b"}, "country" => nil},
        %{"from" => "0000-00-00", "to" => "9999-99-99", "granularity" => "decade", "compare" => 7},
        %{"from" => "1900-01-01", "to" => "2999-12-31", "granularity" => "day"},
        %{"country" => String.duplicate("A", 100_000), "platform" => "<script>", "currency" => "NaN"},
        %{"apps" => ["a", %{"x" => 1}, 3]},
        %{"apps" => %{"0" => "x"}},
        %{"_target" => "from"}
      ]

      for path <- ["/sales", "/sales/payouts", "/sales/apps/#{ctx.alpha.id}", "/sales/insights"],
          payload <- payloads do
        {:ok, view, _} = live(conn, path)

        try do
          render_hook(view, "filter", payload)
        catch
          :exit, _ -> flunk("#{path} crashed on #{inspect(payload, limit: 5)}")
        end

        assert Process.alive?(view.pid), "#{path} died on #{inspect(payload, limit: 5)}"
      end
    end

    test "absurd date ranges in the URL are clamped, not executed", ctx do
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.admin)
      {micros, _} = :timer.tc(fn -> live(conn, "/sales?from=1900-01-01&to=2999-12-31&granularity=day") end)
      assert micros < 5_000_000
      filters = ReviewRelayWeb.SalesLive.State.parse(%{"from" => "1900-01-01", "to" => "2999-12-31"}, ctx_actor(ctx))
      assert Date.diff(filters.to, filters.from) + 1 <= Filters.max_range_days()
    end
  end

  describe "ASO app page" do
    test "forged event payloads and tabs never crash the page or touch hidden/foreign records", ctx do
      editor = user_with_role(ctx.tenant, "editor", apps: [ctx.alpha])
      foreign_s = suggestion_fixture(ctx.other, ctx.foreign, %{})
      hidden_s = suggestion_fixture(ctx.tenant, ctx.beta, %{})
      conn = log_in_user(ctx.conn, ctx.tenant, editor)

      for tab <- [
            "listing",
            "nonsense",
            "..%2F..",
            "analysis",
            "suggestions",
            "keywords",
            "localizations",
            "conversion"
          ] do
        {:ok, view, _} = live(conn, "/aso/apps/#{ctx.alpha.id}?tab=#{tab}")
        render_async(view)
      end

      {:ok, view, _} = live(conn, "/aso/apps/#{ctx.alpha.id}")

      payloads = [
        {"select", %{"tab" => %{"x" => 1}, "store" => ["a"], "locale" => 5}},
        {"filter", %{"from" => %{"a" => 1}, "country" => ["x"]}},
        {"keyword_filter", %{"category" => %{"a" => 1}, "status" => nil}},
        {"save_listing", %{"store" => %{"a" => 1}, "locale" => %{"b" => 2}, "listing" => "text"}},
        {"save_listing", %{"store" => "apple", "locale" => ["de-DE"], "listing" => ["x"]}},
        {"save_listing", %{"store" => "apple", "locale" => "de-DE", "listing" => %{"name" => %{"x" => 1}}}},
        {"generate", %{"store" => 5, "locale" => %{}, "fields" => %{"a" => "b"}}},
        {"localize", %{"from_locale" => 3, "to_locale" => %{"a" => 1}, "fields" => 7, "store" => []}},
        {"decide", %{"id" => hidden_s.id, "decision" => "accepted"}},
        {"decide", %{"id" => foreign_s.id, "decision" => "accepted"}},
        {"decide", %{"id" => %{"x" => 1}, "decision" => "accepted"}},
        {"keyword_status", %{"id" => ["x"], "status" => "accepted"}},
        {"unknown_event", %{}}
      ]

      for {event, payload} <- payloads do
        try do
          render_hook(view, event, payload)
        catch
          :exit, _ -> flunk("ASO page died on #{event} #{inspect(payload, limit: 6)}")
        end

        assert Process.alive?(view.pid), "ASO page died on #{event}"
      end

      assert Ash.get!(ReviewRelay.ASO.AsoSuggestion, hidden_s.id, sys(ctx.tenant)).status == "proposed"
      assert Ash.get!(ReviewRelay.ASO.AsoSuggestion, foreign_s.id, sys(ctx.other)).status == "proposed"
    end

    test "viewers cannot run editor actions", ctx do
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.viewer)
      {:ok, view, _} = live(conn, "/aso/apps/#{ctx.alpha.id}")
      s = suggestion_fixture(ctx.tenant, ctx.alpha, %{})
      render_hook(view, "decide", %{"id" => s.id, "decision" => "accepted"})
      render_hook(view, "save_listing", %{"store" => "apple", "locale" => "de-DE", "listing" => %{"name" => "Evil"}})
      render_hook(view, "sync", %{})
      assert Ash.get!(ReviewRelay.ASO.AsoSuggestion, s.id, sys(ctx.tenant)).status == "proposed"
      assert Ash.read!(ReviewRelay.ASO.AsoListing, sys(ctx.tenant)) == []
    end
  end

  describe "settings pages are admin only" do
    test "non-admins are redirected from the store account page, financial access and alert rules", ctx do
      editor = user_with_role(ctx.tenant, "editor")
      connection = ReviewRelay.ReviewsFixtures.asc_connection_fixture(ctx.tenant)

      for user <- [ctx.viewer, editor],
          path <- ["/stores/apple/#{connection.id}?tab=sales", "/settings/sales/access", "/settings/sales/alerts"] do
        conn = log_in_user(ctx.conn, ctx.tenant, user)
        assert {:error, {kind, _}} = live(conn, path)
        assert kind in [:redirect, :live_redirect]
      end

      # the former address only forwards to /stores, which is admin-only itself
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.viewer)
      assert conn |> get("/settings/sales") |> redirected_to(308) == "/stores"
    end

    test "forged settings events from an admin with garbage ids neither crash nor change anything", ctx do
      connection = ReviewRelay.ReviewsFixtures.asc_connection_fixture(ctx.tenant)
      src = source_fixture(ctx.tenant, %{connection_id: connection.id})
      foreign_src = source_fixture(ctx.other)
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.admin)
      {:ok, view, _} = live(conn, "/stores/apple/#{connection.id}?tab=sales")

      for event <- ["update_source", "resync", "disconnect", "purge", "request_analytics_one_off"],
          id <- ["nonsense", foreign_src.id] do
        render_hook(view, event, %{"source_id" => id, "from" => "x", "to" => "y"})
      end

      for event <- ["check_access", "request_analytics"],
          id <- ["nonsense", foreign_src.id] do
        render_hook(view, event, %{"id" => id})
      end

      render_hook(view, "connect", %{"vendor_number" => "12ab", "connection_id" => "nope", "history_from" => "garbage"})
      render_hook(view, "connect_google", %{"google_play_connection_id" => "nope", "gcs_bucket" => "<script>"})
      # the account of another tenant cannot be named in the hidden field either
      foreign_connection = ReviewRelay.ReviewsFixtures.asc_connection_fixture(ctx.other)
      render_hook(view, "connect", %{"vendor_number" => "12345678", "connection_id" => foreign_connection.id})

      assert Process.alive?(view.pid)
      assert has_element?(view, "#source-#{src.id}")

      {:ok, access, _} = live(conn, "/settings/sales/access")
      render_hook(access, "grant", %{"user_id" => "nonsense"})
      render_hook(access, "revoke", %{"user_id" => "nonsense"})
      assert Process.alive?(access.pid)

      assert Ash.get!(ReviewRelay.Sales.SalesSource, foreign_src.id, sys(ctx.other)).status == foreign_src.status
      assert Ash.get!(ReviewRelay.Sales.SalesSource, src.id, sys(ctx.tenant))
      assert length(Ash.read!(ReviewRelay.Sales.SalesSource, sys(ctx.tenant))) == 2
      assert [_] = Ash.read!(ReviewRelay.Sales.SalesSource, sys(ctx.other))
    end

    test "purge and disconnect require step-up: without it the data survives", ctx do
      connection = ReviewRelay.ReviewsFixtures.asc_connection_fixture(ctx.tenant)
      src = source_fixture(ctx.tenant, %{status: "ok", connection_id: connection.id})
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.admin)
      {:ok, view, _} = live(conn, "/stores/apple/#{connection.id}?tab=sales")

      render_hook(view, "purge", %{"source_id" => src.id})
      render_hook(view, "disconnect", %{"source_id" => src.id})

      {:ok, access, _} = live(conn, "/settings/sales/access")
      render_hook(access, "grant", %{"user_id" => ctx.viewer.id})

      assert Ash.get!(ReviewRelay.Sales.SalesSource, src.id, sys(ctx.tenant)).status == "ok"
      assert ReviewRelay.Sales.Access.list_grants(ReviewRelay.Fixtures.actor(ctx.tenant, ctx.admin)) == {:ok, []}
    end
  end

  describe "CSV endpoint" do
    test "forged parameters: unknown kind, injection in filters, hidden apps, wrong verbs", ctx do
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.viewer)

      assert conn |> get("/api/sales/export?kind=../../etc/passwd") |> response(400)
      assert conn |> get("/api/sales/export?kind=payouts") |> response(403)

      resp = get(conn, "/api/sales/export?kind=daily_detail&apps=#{ctx.beta.id}&country=%22%0D%0AX-Evil:1&from=garbage")
      assert resp.status == 200
      assert get_resp_header(resp, "x-evil") == []
      assert [disposition] = get_resp_header(resp, "content-disposition")
      refute disposition =~ "\r"
      refute resp.resp_body =~ ctx.beta.id

      assert_error_sent_or_status(fn -> post(conn, "/api/sales/export", %{}) end)
    end

    test "a huge range is clamped to the maximum", ctx do
      conn = log_in_user(ctx.conn, ctx.tenant, ctx.admin)
      resp = get(conn, "/api/sales/export?kind=daily&from=1900-01-01&to=2999-01-01&granularity=day")
      assert resp.status == 200
      assert length(String.split(resp.resp_body, "\r\n")) <= Filters.max_range_days() + 5
    end
  end

  defp ctx_actor(ctx), do: ReviewRelay.Fixtures.actor(ctx.tenant, ctx.admin)

  defp assert_error_sent_or_status(fun) do
    result =
      try do
        fun.()
      rescue
        Phoenix.Router.NoRouteError -> :no_route
      end

    case result do
      :no_route -> :ok
      %Plug.Conn{status: status} -> assert status in [404, 405]
    end
  end
end
