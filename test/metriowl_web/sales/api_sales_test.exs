defmodule MetriOwlWeb.Sales.APISalesTest do
  @moduledoc """
  Sales reads and insight/report actions over REST and MCP (`MetriOwl.Sales.APIOperations`): the figures of the
  pages, no amount without an effective `sales:financial` (answers with and without it compared key by key), payouts
  only with it, editors for insight actions, and no data of another tenant.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.SalesAPIFixtures
  import MetriOwl.SalesIntelFixtures

  alias MetriOwl.SalesFixtures

  @week "from=2026-10-26&to=2026-11-01&compare=previous_period"

  defmodule FakeAI do
    @moduledoc false
    def configured?(_tenant_id), do: true

    def respond(_tenant_id, _operation, _params, _opts) do
      {:ok,
       %{
         text:
           ~s({"summary":"Die Downloads lagen bei 80 gegenüber 120; zeitgleich im selben Zeitraum, eine Korrelation und keine bewiesene Ursache.","evidence":["figures"]}),
         model: "fake-model"
       }}
    end
  end

  setup do
    lift_rate_limits()
    tenant = TestTenants.a()
    open_matrix!(tenant)
    app = app_fixture(tenant, %{name: "Pulse Sales", apple_id: "777"})
    source = source!(tenant)
    download_series(tenant, source, app, ~D[2026-10-26], ~D[2026-11-01], 10)
    sales_series(tenant, source, app, ~D[2026-10-26], ~D[2026-11-01], 2, price: "1.00")
    download_series(tenant, source, app, ~D[2026-10-19], ~D[2026-10-25], 5)

    admin = TestTenants.admin(tenant)
    viewer = SalesFixtures.user_with_role(tenant, "viewer")
    editor = SalesFixtures.user_with_role(tenant, "editor")

    %{
      tenant: tenant,
      app: app,
      source: source,
      admin: admin,
      viewer: viewer,
      editor: editor,
      # financial: an admin's confirmed token with every permission
      fin: full_token(tenant, admin),
      # not financial: a viewer that only reads sales data
      plain: api_token(tenant, viewer, ["sales:read"])
    }
  end

  describe "amounts only with sales:financial" do
    test "overview: counts for everybody, money only with financial access", ctx do
      fin = rest!(:get, "/v1/sales/overview?" <> @week, ctx.tenant, ctx.fin, 200)["data"]
      plain = rest!(:get, "/v1/sales/overview?" <> @week, ctx.tenant, ctx.plain, 200)["data"]

      assert fin["kpis"]["current"]["firstDownloads"] == 70
      assert plain["kpis"]["current"]["firstDownloads"] == 70
      assert plain["kpis"]["current"]["unitsSold"] == fin["kpis"]["current"]["unitsSold"]
      assert fin["kpis"]["current"]["proceeds"]["EUR"]
      assert fin["financial"] == true
      assert plain["financial"] == false
      assert plain["filters"]["from"] == "2026-10-26"

      assert "proceeds" in money_in(fin)
      assert money_in(plain) == []
    end

    test "every sales read compared: no money key without financial access", ctx do
      app = ctx.app.id

      paths = [
        "/v1/sales/overview?" <> @week,
        "/v1/sales/apps?" <> @week,
        "/v1/sales/apps/#{app}?" <> @week,
        "/v1/sales/apps/#{app}/releases",
        "/v1/sales/stores?" <> @week,
        "/v1/sales/countries?" <> @week,
        "/v1/sales/platforms?" <> @week,
        "/v1/sales/products?" <> @week,
        "/v1/sales/subscriptions?" <> @week,
        "/v1/sales/funnel?" <> @week,
        "/v1/sales/combined?" <> @week,
        "/v1/sales/chart?" <> @week <> "&settings[metric]=earnings&settings[split]=app",
        "/v1/sales/chart/detail?" <> @week <> "&bucket_from=2026-10-27&bucket_to=2026-10-27",
        "/v1/sales/insights",
        "/v1/sales/reports"
      ]

      for path <- paths do
        fin = rest!(:get, path, ctx.tenant, ctx.fin, 200)
        plain = rest!(:get, path, ctx.tenant, ctx.plain, 200)
        assert money_in(plain) == [], "#{path} returned money without sales:financial: #{inspect(money_in(plain))}"
        # the same request with financial access is not empty of money where the page shows money
        if path =~ ~r{/v1/sales/(overview|apps\?|chart\?)}, do: assert(money_in(fin) != [], "#{path} lost money")
      end
    end

    test "a chart of a money measure becomes downloads without financial access", ctx do
      path = "/v1/sales/chart?" <> @week <> "&settings[metric]=earnings"
      assert %{"metric" => "earnings", "money" => true} = rest!(:get, path, ctx.tenant, ctx.fin, 200)["data"]
      assert %{"metric" => "downloads", "money" => false} = rest!(:get, path, ctx.tenant, ctx.plain, 200)["data"]
    end

    test "an editor with a financial grant sees money, the same editor without it does not", ctx do
      without = api_token(ctx.tenant, ctx.editor, ["sales:read", "sales:financial"])
      data = rest!(:get, "/v1/sales/overview?" <> @week, ctx.tenant, without, 200)["data"]
      assert money_in(data) == []

      SalesFixtures.grant_financial_fixture(ctx.tenant, ctx.editor)
      with_grant = api_token(ctx.tenant, ctx.editor, ["sales:read", "sales:financial"])
      data = rest!(:get, "/v1/sales/overview?" <> @week, ctx.tenant, with_grant, 200)["data"]
      assert data["kpis"]["current"]["proceeds"]["EUR"]
    end

    test "payouts: 403 missing_permission naming sales:financial without it", ctx do
      SalesFixtures.finance_line_fixture(ctx.tenant, ctx.source, ctx.app, %{fiscal_month: "2026-10"})

      assert %{"error" => "missing_permission", "missingPermissions" => ["sales:financial"]} =
               rest!(:get, "/v1/sales/payouts", ctx.tenant, ctx.plain, 403)

      data = rest!(:get, "/v1/sales/payouts?from=2026-10-01&to=2026-10-31", ctx.tenant, ctx.fin, 200)["data"]
      assert [%{"fiscalMonth" => "2026-10", "earnings" => %{"EUR" => _}} | _] = data["months"]
    end

    test "the CSV export has money columns only with financial access; payouts export needs it", ctx do
      fin = rest(:get, "/v1/sales/export?" <> @week, ctx.tenant, ctx.fin)
      assert fin.status == 200
      assert [type | _] = Plug.Conn.get_resp_header(fin, "content-type")
      assert type =~ "text/csv"
      assert fin.resp_body =~ "proceeds"

      plain = rest(:get, "/v1/sales/export?" <> @week, ctx.tenant, ctx.plain)
      assert plain.status == 200
      refute plain.resp_body =~ "proceeds"
      assert plain.resp_body =~ "downloads"

      assert %{"error" => "missing_permission", "missingPermissions" => ["sales:financial"]} =
               rest!(:get, "/v1/sales/export?type=payouts", ctx.tenant, ctx.plain, 403)

      assert [_ | _] = audit_events(ctx.tenant, "sales.exported")
    end

    test "home earnings need sales:financial", ctx do
      assert %{"missingPermissions" => ["sales:financial"]} =
               rest!(:get, "/v1/home/sales", ctx.tenant, ctx.plain, 403)

      data = rest!(:get, "/v1/home/sales", ctx.tenant, ctx.fin, 200)["data"]
      assert Map.has_key?(data, "summary")
      assert Map.has_key?(data, "topApps")
    end
  end

  describe "filters and apps" do
    test "a restricted viewer only gets the apps they may see; unknown apps are 404", ctx do
      other = app_fixture(ctx.tenant, %{name: "Hidden App"})
      restricted = SalesFixtures.user_with_role(ctx.tenant, "viewer", apps: [ctx.app])
      token = api_token(ctx.tenant, restricted, ["sales:read"])

      apps = rest!(:get, "/v1/sales/apps?" <> @week, ctx.tenant, token, 200)["data"]
      assert Enum.map(apps, & &1["app"]["id"]) == [ctx.app.id]

      assert %{"error" => "not_found"} = rest!(:get, "/v1/sales/apps/#{other.id}", ctx.tenant, token, 404)

      assert %{"data" => %{"app" => %{"name" => "Pulse Sales"}}} =
               rest!(:get, "/v1/sales/apps/#{ctx.app.id}?" <> @week, ctx.tenant, token, 200)
    end

    test "invalid filter values are rejected, list answers page", ctx do
      assert %{"fields" => %{"granularity" => _}} =
               rest!(:get, "/v1/sales/overview?granularity=hourly", ctx.tenant, ctx.plain, 422)

      assert %{"data" => [_], "nextCursor" => nil} =
               rest!(:get, "/v1/sales/apps?limit=1&" <> @week, ctx.tenant, ctx.plain, 200)
    end

    test "tenant B sees nothing of tenant A", ctx do
      b = TestTenants.b()
      token = full_token(b, TestTenants.admin(b))

      body = rest(:get, "/v1/sales/apps?" <> @week, b, token).resp_body
      refute body =~ ctx.app.id
      assert %{"error" => "not_found"} = rest!(:get, "/v1/sales/apps/#{ctx.app.id}", b, token, 404)

      assert rest!(:get, "/v1/sales/overview?" <> @week, b, token, 200)["data"]["kpis"]["current"]["downloads"] in [
               nil,
               0
             ]
    end
  end

  describe "insights" do
    setup ctx do
      insight = SalesFixtures.insight_fixture(ctx.tenant, ctx.app)

      financial =
        SalesFixtures.insight_fixture(ctx.tenant, ctx.app, %{
          financial: true,
          currency: "EUR",
          metric: "proceeds",
          kind: "sales_drop"
        })

      %{insight: insight, financial: financial}
    end

    test "list and get; financial insights only with financial access", ctx do
      ids = rest!(:get, "/v1/sales/insights", ctx.tenant, ctx.plain, 200)["data"] |> Enum.map(& &1["id"])
      assert ctx.insight.id in ids
      refute ctx.financial.id in ids

      fin_ids = rest!(:get, "/v1/sales/insights", ctx.tenant, ctx.fin, 200)["data"] |> Enum.map(& &1["id"])
      assert ctx.financial.id in fin_ids

      assert %{"data" => %{"kind" => "downloads_drop", "insightKey" => _}} =
               rest!(:get, "/v1/sales/insights/#{ctx.insight.id}", ctx.tenant, ctx.plain, 200)

      assert rest!(:get, "/v1/sales/insights/#{ctx.financial.id}", ctx.tenant, ctx.plain, 404)

      assert %{"data" => [_], "nextCursor" => cursor} =
               rest!(:get, "/v1/sales/insights?limit=1", ctx.tenant, ctx.fin, 200)

      assert is_binary(cursor)

      assert %{"data" => [_], "nextCursor" => nil} =
               rest!(:get, "/v1/sales/insights?limit=1&cursor=#{cursor}", ctx.tenant, ctx.fin, 200)
    end

    test "acknowledge and resolve need sales:write and an editor; the state changes", ctx do
      viewer_token = api_token(ctx.tenant, ctx.viewer, ["sales:read", "sales:write"])

      assert %{"error" => "missing_permission"} =
               rest!(:post, "/v1/sales/insights/#{ctx.insight.id}/acknowledge", ctx.tenant, viewer_token, 403)

      editor_token = api_token(ctx.tenant, ctx.editor, ["sales:read", "sales:write"])

      assert %{"data" => %{"state" => "acknowledged"}} =
               rest!(:post, "/v1/sales/insights/#{ctx.insight.id}/acknowledge", ctx.tenant, editor_token, 200)

      assert %{"data" => %{"state" => "resolved"}} =
               rest!(:post, "/v1/sales/insights/#{ctx.insight.id}/resolve", ctx.tenant, editor_token, 200)

      assert Ash.get!(MetriOwl.Sales.SalesInsight, ctx.insight.id, SalesFixtures.sys(ctx.tenant)).state == "resolved"
      assert [_] = audit_events(ctx.tenant, "sales.insight_resolved")

      # a financial insight stays invisible to a non-financial editor
      assert rest!(:post, "/v1/sales/insights/#{ctx.financial.id}/resolve", ctx.tenant, editor_token, 404)
    end

    test "explain over MCP stores an evidence-bound text", ctx do
      Application.put_env(:metriowl, :sales_ai, FakeAI)
      on_exit(fn -> Application.delete_env(:metriowl, :sales_ai) end)
      # MCP needs analytics:read besides the permissions of the tool
      editor_token = api_token(ctx.tenant, ctx.editor, ["analytics:read", "sales:read", "sales:write"])

      answer = mcp_call(ctx.tenant, editor_token, "sales_insight_explain", %{id: ctx.insight.id})
      assert %{"data" => %{"aiSummary" => text}} = answer["result"]["structuredContent"]
      assert text =~ "Korrelation"

      assert Ash.get!(MetriOwl.Sales.SalesInsight, ctx.insight.id, SalesFixtures.sys(ctx.tenant)).ai_summary == text

      reader = api_token(ctx.tenant, ctx.viewer, ["analytics:read", "sales:read"])
      denied = mcp_call(ctx.tenant, reader, "sales_insight_explain", %{id: ctx.insight.id})
      assert denied["error"]["data"]["missingScopes"] == ["sales:write"]
    end

    test "tenant B cannot read or change insights of tenant A", ctx do
      b = TestTenants.b()
      token = full_token(b, TestTenants.admin(b))
      assert rest!(:get, "/v1/sales/insights/#{ctx.insight.id}", b, token, 404)
      assert rest!(:post, "/v1/sales/insights/#{ctx.insight.id}/acknowledge", b, token, 404)
      refute rest(:get, "/v1/sales/insights", b, token).resp_body =~ ctx.insight.id
    end
  end

  describe "reports" do
    test "the finance part only with financial access; explain with an editor", ctx do
      report = SalesFixtures.report_fixture(ctx.tenant, ctx.app, %{ai_summary: "Stored explanation"})

      plain = rest!(:get, "/v1/sales/reports/#{report.id}", ctx.tenant, ctx.plain, 200)["data"]
      refute Map.has_key?(plain, "finance")
      fin = rest!(:get, "/v1/sales/reports/#{report.id}", ctx.tenant, ctx.fin, 200)["data"]
      assert fin["finance"]

      assert [%{"id" => id}] = rest!(:get, "/v1/sales/reports", ctx.tenant, ctx.plain, 200)["data"]
      assert id == report.id

      editor_token = api_token(ctx.tenant, ctx.editor, ["sales:read", "sales:write"])

      assert %{"data" => %{"aiSummary" => "Stored explanation"}} =
               rest!(:post, "/v1/sales/reports/#{report.id}/explain", ctx.tenant, editor_token, 200)

      b = TestTenants.b()
      assert rest!(:get, "/v1/sales/reports/#{report.id}", b, full_token(b, TestTenants.admin(b)), 404)
    end
  end

  defp audit_events(tenant, event) do
    import Ecto.Query

    MetriOwl.Repo.all(from(a in "audit_logs", where: a.event == ^event, select: a.entity_id),
      prefix: MetriOwl.Tenancy.prefix(tenant.id)
    )
  end
end
