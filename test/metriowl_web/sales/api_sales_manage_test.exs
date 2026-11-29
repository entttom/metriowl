defmodule MetriOwlWeb.Sales.APISalesManageTest do
  @moduledoc """
  Admin operations of the sales area over REST and MCP (`MetriOwl.Sales.APIOperations`, `sales:manage`): financial
  access grants (an editor gets access and then sees money), alert rules, goals, team currency and the sales data
  sources. Editors and unconfirmed credentials are refused; tenant B never reaches tenant A.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.SalesAPIFixtures
  import MetriOwl.SalesIntelFixtures

  alias MetriOwl.Sales.{Access, SalesSource}
  alias MetriOwl.SalesFixtures

  @week "from=2026-10-26&to=2026-11-01"

  setup do
    lift_rate_limits()
    tenant = TestTenants.a()
    open_matrix!(tenant)
    admin = TestTenants.admin(tenant)
    editor = SalesFixtures.user_with_role(tenant, "editor")
    app = app_fixture(tenant, %{name: "Ledger App", apple_id: "888"})

    %{
      tenant: tenant,
      admin: admin,
      editor: editor,
      app: app,
      token: full_token(tenant, admin),
      editor_token: full_token(tenant, editor)
    }
  end

  describe "financial access" do
    test "an admin token grants an editor access, the editor then sees money; revoke ends it", ctx do
      source = source!(ctx.tenant)
      sales_series(ctx.tenant, source, ctx.app, ~D[2026-10-26], ~D[2026-11-01], 2, price: "1.00")

      before = api_token(ctx.tenant, ctx.editor, ["sales:read", "sales:financial"])
      assert money_in(rest!(:get, "/v1/sales/overview?" <> @week, ctx.tenant, before, 200)) == []

      assert %{"data" => %{"granted" => true, "userId" => user_id}} =
               rest!(:put, "/v1/sales/financial-access/#{ctx.editor.id}", ctx.tenant, ctx.token, 200)

      assert user_id == ctx.editor.id
      assert Access.granted?(ctx.tenant.id, ctx.editor.id)
      assert audit?(ctx.tenant, "sales.financial_access_granted")
      assert audit?(ctx.tenant, "security.step_up_credential")

      assert [%{"userId" => ^user_id}] =
               rest!(:get, "/v1/sales/financial-access", ctx.tenant, ctx.token, 200)["data"]

      granted = api_token(ctx.tenant, ctx.editor, ["sales:read", "sales:financial"])
      data = rest!(:get, "/v1/sales/overview?" <> @week, ctx.tenant, granted, 200)["data"]
      assert data["kpis"]["current"]["proceeds"]["EUR"]

      assert %{"data" => %{"granted" => false}} =
               rest!(:delete, "/v1/sales/financial-access/#{ctx.editor.id}", ctx.tenant, ctx.token, 200)

      refute Access.granted?(ctx.tenant.id, ctx.editor.id)
    end

    test "editors, unconfirmed admin tokens and admins of tenant B cannot grant", ctx do
      assert %{"error" => "missing_permission"} =
               rest!(:put, "/v1/sales/financial-access/#{ctx.editor.id}", ctx.tenant, ctx.editor_token, 403)

      # without an expiry date the credential is not confirmed: manage permissions are not effective
      unconfirmed = api_token(ctx.tenant, ctx.admin, ["sales:read", "sales:manage"])

      assert %{"error" => "missing_permission"} =
               rest!(:put, "/v1/sales/financial-access/#{ctx.editor.id}", ctx.tenant, unconfirmed, 403)

      b = TestTenants.b()
      rest(:put, "/v1/sales/financial-access/#{ctx.editor.id}", b, full_token(b, TestTenants.admin(b)))
      refute Access.granted?(ctx.tenant.id, ctx.editor.id)
    end
  end

  describe "alert rules, goals, team currency" do
    test "alert rules are listed and saved by admins only", ctx do
      rules = rest!(:get, "/v1/sales/alert-rules", ctx.tenant, ctx.token, 200)["data"]
      assert Enum.any?(rules, &(&1["kind"] == "revenue_drop" and is_nil(&1["id"])))

      assert %{"data" => %{"kind" => "revenue_drop", "enabled" => false, "id" => id}} =
               rest!(:put, "/v1/sales/alert-rules", ctx.tenant, ctx.token, 200, %{
                 kind: "revenue_drop",
                 enabled: false,
                 threshold_pct: 25
               })

      assert is_binary(id)
      assert audit?(ctx.tenant, "sales.alert_rule_saved")

      assert %{"error" => "unprocessable"} =
               rest!(:put, "/v1/sales/alert-rules", ctx.tenant, ctx.token, 422, %{
                 kind: "revenue_drop",
                 threshold_pct: -5
               })

      assert %{"error" => "missing_permission"} =
               rest!(:put, "/v1/sales/alert-rules", ctx.tenant, ctx.editor_token, 403, %{kind: "revenue_drop"})
    end

    test "goals: set over MCP, read back with financial access", ctx do
      answer =
        mcp_call(ctx.tenant, ctx.token, "sales_goal_set", %{month: "2026-11", amount: 1500})

      assert %{"data" => %{"saved" => true, "amount" => 1500.0}} = answer["result"]["structuredContent"]

      # a goal stays valid for the later months
      assert %{"data" => %{"month" => "2026-12", "total" => %{"amount" => 1500.0, "since" => "2026-11"}}} =
               rest!(:get, "/v1/sales/goals?month=2026-12", ctx.tenant, ctx.token, 200)

      rest!(:put, "/v1/sales/goals", ctx.tenant, ctx.token, 200, %{
        month: "2026-11",
        app_id: ctx.app.id,
        amount: "99,50"
      })

      assert %{"data" => %{"apps" => [%{"appId" => app_id, "amount" => 99.5}]}} =
               rest!(:get, "/v1/sales/goals?month=2026-11", ctx.tenant, ctx.token, 200)

      assert app_id == ctx.app.id
      assert audit?(ctx.tenant, "sales.goal_updated")

      assert %{"fields" => %{"month" => _}} =
               rest!(:get, "/v1/sales/goals?month=2026-13", ctx.tenant, ctx.token, 422)

      b = TestTenants.b()
      b_goals = rest!(:get, "/v1/sales/goals?month=2026-11", b, full_token(b, TestTenants.admin(b)), 200)["data"]
      assert b_goals["total"] == nil
    end

    test "team currency", ctx do
      assert %{"data" => %{"currency" => nil, "effective" => "EUR", "available" => available}} =
               rest!(:get, "/v1/sales/team-currency", ctx.tenant, ctx.token, 200)

      assert "USD" in available

      assert %{"data" => %{"currency" => "USD"}} =
               rest!(:put, "/v1/sales/team-currency", ctx.tenant, ctx.token, 200, %{currency: "usd"})

      assert %{"data" => %{"currency" => "USD"}} = rest!(:get, "/v1/sales/team-currency", ctx.tenant, ctx.token, 200)

      assert %{"error" => "unprocessable"} =
               rest!(:put, "/v1/sales/team-currency", ctx.tenant, ctx.token, 422, %{currency: "XXX"})

      assert rest!(:put, "/v1/sales/team-currency", ctx.tenant, ctx.editor_token, 403, %{currency: "GBP"})
    end
  end

  describe "sources" do
    setup ctx do
      connection = MetriOwl.ReviewsFixtures.asc_connection_fixture(ctx.tenant)
      %{connection: connection}
    end

    test "connect, list, get and update an App Store source", ctx do
      assert %{"data" => %{"id" => id, "vendorNumber" => "88123456", "status" => "new"}} =
               rest!(:post, "/v1/sales/sources", ctx.tenant, ctx.token, 201, %{
                 connection_id: ctx.connection.id,
                 vendor_number: "88123456",
                 finance_enabled: true
               })

      assert audit?(ctx.tenant, "sales.source_connected")

      assert [%{"source" => %{"id" => ^id}, "freshness" => %{}}] =
               rest!(:get, "/v1/sales/sources", ctx.tenant, ctx.token, 200)["data"]

      assert %{"data" => %{"source" => %{"id" => ^id, "financeEnabled" => true}}} =
               rest!(:get, "/v1/sales/sources/#{id}", ctx.tenant, ctx.token, 200)

      assert %{"data" => %{"financeEnabled" => false, "name" => "Renamed"}} =
               rest!(:patch, "/v1/sales/sources/#{id}", ctx.tenant, ctx.token, 200, %{
                 finance_enabled: false,
                 name: "Renamed"
               })

      assert %{"error" => "unprocessable"} =
               rest!(:post, "/v1/sales/sources", ctx.tenant, ctx.token, 422, %{
                 connection_id: ctx.connection.id,
                 vendor_number: "12ab"
               })

      assert %{"error" => "missing_permission"} =
               rest!(:post, "/v1/sales/sources", ctx.tenant, ctx.editor_token, 403, %{vendor_number: "88123457"})
    end

    test "check access of a demo source, re-import, analytics refused for a demo source", ctx do
      demo = SalesFixtures.source_fixture(ctx.tenant, %{demo: true})
      live = SalesFixtures.source_fixture(ctx.tenant, %{connection_id: ctx.connection.id})

      assert %{"data" => %{"capabilities" => %{"sales" => "ok"}}} =
               rest!(:post, "/v1/sales/sources/#{demo.id}/check-access", ctx.tenant, ctx.token, 200)

      yesterday = Date.add(MetriOwl.Sales.Filters.pacific_today(), -1)

      assert %{"data" => %{"status" => "queued"}} =
               rest!(:post, "/v1/sales/sources/#{live.id}/resync", ctx.tenant, ctx.token, 202, %{
                 from: Date.to_iso8601(Date.add(yesterday, -6)),
                 to: Date.to_iso8601(yesterday)
               })

      assert audit?(ctx.tenant, "sales.resync_requested")

      assert %{"fields" => %{"from" => _}} =
               rest!(:post, "/v1/sales/sources/#{live.id}/resync", ctx.tenant, ctx.token, 422, %{from: "x", to: "y"})

      assert %{"error" => "unprocessable"} =
               rest!(:post, "/v1/sales/sources/#{demo.id}/analytics-requests", ctx.tenant, ctx.token, 422, %{
                 admin_key: %{issuer_id: "x", key_id: "y", private_key: "secret-pem"}
               })
    end

    test "disconnect keeps the data, purge deletes the source; both pass step-up", ctx do
      source = SalesFixtures.source_fixture(ctx.tenant, %{connection_id: ctx.connection.id})

      assert %{"data" => %{"status" => "disconnected"}} =
               rest!(:post, "/v1/sales/sources/#{source.id}/disconnect", ctx.tenant, ctx.token, 200)

      assert Ash.get!(SalesSource, source.id, SalesFixtures.sys(ctx.tenant)).status == "disconnected"
      assert audit?(ctx.tenant, "security.step_up_credential")

      assert %{"data" => %{"deleted" => true}} =
               rest!(:delete, "/v1/sales/sources/#{source.id}", ctx.tenant, ctx.token, 200)

      assert {:error, _} = Ash.get(SalesSource, source.id, SalesFixtures.sys(ctx.tenant))
      assert audit?(ctx.tenant, "sales.source_purged")
    end

    test "tenant B and editors never reach the sources of tenant A", ctx do
      source = SalesFixtures.source_fixture(ctx.tenant)
      b = TestTenants.b()
      b_token = full_token(b, TestTenants.admin(b))

      assert rest!(:get, "/v1/sales/sources/#{source.id}", b, b_token, 404)
      assert rest!(:delete, "/v1/sales/sources/#{source.id}", b, b_token, 404)
      refute rest(:get, "/v1/sales/sources", b, b_token).resp_body =~ source.id
      assert rest!(:get, "/v1/sales/sources", ctx.tenant, ctx.editor_token, 403)
      assert {:ok, _} = Ash.get(SalesSource, source.id, SalesFixtures.sys(ctx.tenant))
    end
  end

  defp audit?(tenant, event) do
    import Ecto.Query

    MetriOwl.Repo.exists?(from(a in "audit_logs", where: a.event == ^event), prefix: MetriOwl.Tenancy.prefix(tenant.id))
  end
end
