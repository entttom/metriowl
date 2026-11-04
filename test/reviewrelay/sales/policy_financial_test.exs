defmodule ReviewRelay.Sales.PolicyFinancialTest do
  @moduledoc "Financial data is protected separately: proceeds, finance lines, financial insights and report finance."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesFixtures

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{SalesDaily, SalesFact, SalesFinanceLine, SalesInsight, SalesReport}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    source = source_fixture(tenant)
    admin = actor(tenant, TestTenants.admin(tenant))

    granted_user = user_with_role(tenant, "viewer")
    grant_financial_fixture(tenant, granted_user)

    %{
      tenant: tenant,
      app: app,
      source: source,
      admin: admin,
      granted: actor(tenant, granted_user),
      editor: actor_for(tenant, "editor"),
      viewer: actor_for(tenant, "viewer")
    }
  end

  defp forbidden?(value), do: match?(%Ash.ForbiddenField{}, value)

  describe "money fields of facts and daily aggregates" do
    test "a non-financial viewer reads units but gets forbidden proceeds and prices", ctx do
      fact_fixture(ctx.tenant, ctx.source, ctx.app)

      for actor <- [ctx.viewer, ctx.editor] do
        assert {:ok, [fact]} = read_as(actor, SalesFact)
        assert fact.units == 2
        assert fact.proceeds_currency == "EUR"
        assert forbidden?(fact.developer_proceeds)
        assert forbidden?(fact.customer_price)
        assert forbidden?(fact.proceeds_total)
        assert forbidden?(fact.customer_total)
      end
    end

    test "an admin and a user with explicit financial access read the proceeds", ctx do
      fact_fixture(ctx.tenant, ctx.source, ctx.app)

      for actor <- [ctx.admin, ctx.granted] do
        assert {:ok, [fact]} = read_as(actor, SalesFact)
        assert Decimal.equal?(fact.developer_proceeds, "0.70")
        assert Decimal.equal?(fact.proceeds_total, "1.40")
        assert Decimal.equal?(fact.customer_total, "1.98")
      end
    end

    test "daily aggregates hide proceeds, refund proceeds and customer totals from non-financial actors", ctx do
      daily_fixture(ctx.tenant, ctx.source, ctx.app)

      assert {:ok, [day]} = read_as(ctx.viewer, SalesDaily)
      assert day.units == 3
      assert day.transactions == 2
      assert forbidden?(day.proceeds)
      assert forbidden?(day.refund_proceeds)
      assert forbidden?(day.customer_total)

      assert {:ok, [day]} = read_as(ctx.granted, SalesDaily)
      assert Decimal.equal?(day.proceeds, "2.10")
    end

    test "an API token never sees money, even when it belongs to an admin", ctx do
      fact_fixture(ctx.tenant, ctx.source, ctx.app)

      token_actor =
        ReviewRelay.Auth.Access.actor_for_user(ctx.tenant, TestTenants.admin(ctx.tenant),
          kind: :api_token,
          scopes: ["read"],
          token_id: "tok"
        )

      refute Actor.financial?(token_actor)
      assert {:ok, [fact]} = read_as(token_actor, SalesFact)
      assert forbidden?(fact.proceeds_total)
    end
  end

  describe "finance lines" do
    test "a non-financial editor cannot read finance lines", ctx do
      finance_line_fixture(ctx.tenant, ctx.source, ctx.app)
      assert nothing_visible?(read_as(ctx.editor, SalesFinanceLine))
      assert nothing_visible?(read_as(ctx.viewer, SalesFinanceLine))
    end

    test "an admin and a granted user with access to all apps can read finance lines", ctx do
      finance_line_fixture(ctx.tenant, ctx.source, ctx.app)
      assert {:ok, [_]} = read_as(ctx.admin, SalesFinanceLine)
      assert {:ok, [line]} = read_as(ctx.granted, SalesFinanceLine)
      assert Decimal.equal?(line.extended_partner_share, "7.00")
    end

    test "a granted user restricted to some apps still cannot read finance lines (payouts are not split by app)", ctx do
      finance_line_fixture(ctx.tenant, ctx.source, ctx.app)
      user = user_with_role(ctx.tenant, "viewer", apps: [ctx.app])
      grant_financial_fixture(ctx.tenant, user)
      restricted = actor(ctx.tenant, user)

      assert Actor.financial?(restricted)
      assert nothing_visible?(read_as(restricted, SalesFinanceLine))
    end
  end

  describe "insights" do
    test "financial insights are hidden from non-financial actors and shown to admins and granted users", ctx do
      plain = insight_fixture(ctx.tenant, ctx.app)

      money =
        insight_fixture(ctx.tenant, ctx.app, %{
          kind: "sales_drop",
          metric: "proceeds",
          currency: "EUR",
          financial: true
        })

      assert {:ok, [seen]} = read_as(ctx.viewer, SalesInsight)
      assert seen.id == plain.id
      assert {:ok, [_]} = read_as(ctx.editor, SalesInsight)

      for actor <- [ctx.admin, ctx.granted] do
        assert {:ok, rows} = read_as(actor, SalesInsight)
        assert rows |> Enum.map(& &1.id) |> Enum.sort() == Enum.sort([plain.id, money.id])
      end
    end
  end

  describe "reports" do
    test "finance_json is a financial field, the rest of the report stays readable", ctx do
      report_fixture(ctx.tenant, ctx.app)

      assert {:ok, [report]} = read_as(ctx.viewer, SalesReport)
      assert report.body_json =~ "downloads"
      assert forbidden?(report.finance_json)

      assert {:ok, [report]} = read_as(ctx.granted, SalesReport)
      assert report.finance_json =~ "EUR"
    end
  end

  describe "Actor.financial?/1" do
    test "is true for the system actor, admins and granted users only", ctx do
      assert Actor.financial?(Actor.system())
      assert Actor.financial?(ctx.admin)
      assert Actor.financial?(ctx.granted)
      refute Actor.financial?(ctx.editor)
      refute Actor.financial?(ctx.viewer)
      refute Actor.financial?(%Actor{kind: :server_admin, server_admin_id: "x"})
      refute Actor.financial?(nil)
    end
  end
end
