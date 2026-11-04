defmodule ReviewRelay.Sales.Security.MultiStoreSecurityTest do
  @moduledoc """
  Regression: Google Play customer billing and earnings are financial data exactly like Apple proceeds. An actor
  without financial access gets no amount (and no money key) from any read of the sales area, whatever store the data
  comes from; restricted actors only see their apps; another tenant sees nothing.
  """
  use ReviewRelay.DataCase

  import ReviewRelay.SalesMultiFixtures

  alias ReviewRelay.Sales.{AISummary, Combined, Export, Insights, Metrics, Reports}
  alias ReviewRelay.{SalesFixtures, SalesIntelFixtures, TestTenants}

  @today SalesIntelFixtures.today()
  @opts [today: @today]

  setup do
    tenant = TestTenants.a()
    ctx = setup_stores(tenant)
    apple_days(tenant, ctx, ~D[2026-09-01], ~D[2026-11-03])
    google_days(tenant, ctx, ~D[2026-09-01], ~D[2026-11-03])
    google_installs(tenant, ctx, ~D[2026-09-01], ~D[2026-11-03])
    google_finance_line(tenant, ctx, "2026-10", "Charge", "123.00")

    granted_user = SalesFixtures.user_with_role(tenant, "viewer")
    SalesFixtures.grant_financial_fixture(tenant, granted_user)

    Map.merge(ctx, %{
      tenant: tenant,
      admin: SalesFixtures.actor_for(tenant, "admin"),
      viewer: SalesFixtures.actor_for(tenant, "viewer"),
      granted: ReviewRelay.Auth.Access.actor_for_user(tenant, granted_user)
    })
  end

  defp filters(extra \\ %{}),
    do:
      SalesIntelFixtures.filters(
        Map.merge(%{from: ~D[2026-10-05], to: ~D[2026-11-03], compare: :previous_period}, extra)
      )

  @money_keys [:proceeds, :revenue, :refund_proceeds, :customer_billing, :earnings, :google]

  # True when a term carries an amount: a Decimal anywhere, or one of the money keys (except `google` of a funnel).
  defp money?(%Decimal{}), do: true
  defp money?(%{__struct__: _}), do: false

  defp money?(%{} = map),
    do: Enum.any?(map, fn {k, v} -> (k in (@money_keys -- [:google]) and not is_nil(v)) or money?(v) end)

  defp money?(list) when is_list(list), do: Enum.any?(list, &money?/1)
  defp money?(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> money?()
  defp money?(_), do: false

  test "no read of the metrics layer carries an amount for a non-financial actor", ctx do
    f = filters()

    results = [
      overview: Metrics.overview(ctx.viewer, f, @opts),
      by_store: Metrics.by_store(ctx.viewer, f, @opts),
      by_country: Metrics.by_country(ctx.viewer, f, @opts),
      by_platform: Metrics.by_platform(ctx.viewer, f, @opts),
      by_product: Metrics.by_product(ctx.viewer, f, @opts),
      apps: Metrics.apps_overview(ctx.viewer, f, @opts),
      funnel: Metrics.funnel(ctx.viewer, f, @opts),
      subscriptions: Metrics.subscriptions(ctx.viewer, f, @opts),
      availability: Metrics.availability(ctx.viewer, f, @opts),
      combined: Combined.series(ctx.viewer, f, @opts)
    ]

    for {name, result} <- results, do: refute(money?(result), "#{name} carries money for a non-financial actor")
    assert {:error, :forbidden} = Metrics.payouts(ctx.viewer, f, @opts)
  end

  test "a financial grant opens the Google amounts - and only a grant does", ctx do
    assert money?(Metrics.by_store(ctx.admin, filters(), @opts))
    assert money?(Metrics.by_store(ctx.granted, filters(), @opts))
    refute money?(Metrics.by_store(ctx.viewer, filters(), @opts))
  end

  test "exports: money columns and the payout export are financial only", ctx do
    f = filters()

    for kind <- Export.kinds() -- [:payouts, :insights] do
      {:ok, stream, _} = Export.csv_stream(ctx.viewer, kind, f, @opts)
      csv = stream |> Enum.to_list() |> IO.iodata_to_binary()
      refute csv =~ ~r/CHF|11\.97|5\.50|123\.00|proceeds|revenue|currency/, "#{kind} leaks"
    end

    assert {:error, _} = Export.csv_stream(ctx.viewer, :payouts, f, @opts)
    {:ok, stream, _} = Export.csv_stream(ctx.granted, :payouts, f, @opts)
    assert stream |> Enum.to_list() |> IO.iodata_to_binary() =~ "google_play,2026-10,EUR,Charge"
  end

  test "reports: the Google finance part and customer billing are never in what a viewer reads", ctx do
    Reports.generate_due(ctx.tenant.id, ~U[2026-11-04 12:00:00Z])
    [report | _] = Reports.list(ctx.viewer, kind: "weekly")
    {:ok, report} = Reports.get(ctx.viewer, report.id)

    assert is_nil(report.finance)
    refute inspect(report) =~ "CHF"
    refute inspect(report.summary) =~ "Kundenzahlungen"

    {:ok, admin_report} = Reports.get(ctx.admin, report.id)
    assert admin_report.finance
  end

  test "AI: facts of a report never contain money; a financial Google insight cannot be explained by a viewer", ctx do
    Reports.generate_due(ctx.tenant.id, ~U[2026-11-04 12:00:00Z])
    [report | _] = Reports.list(ctx.admin, kind: "weekly")
    {:ok, report} = Reports.get(ctx.admin, report.id)

    payload = AISummary.payload(:report, report, ctx.tenant.id, true)
    refute inspect(payload.facts) =~ "CHF"
    refute inspect(payload.facts) =~ "customer_billing"
    assert inspect(payload.facts) =~ "do not add them"

    insight =
      SalesFixtures.insight_fixture(ctx.tenant, ctx.app, %{
        kind: "sales_drop",
        metric: "customer_billing",
        financial: true,
        currency: "CHF",
        evidence_json: Jason.encode!(%{"params" => %{"store" => "google_play"}})
      })

    assert {:error, _} = AISummary.explain(ctx.viewer, {:insight, insight.id})
    assert Insights.list(ctx.viewer) == []
  end

  test "a restricted actor only sees the Google data of the apps granted to them", ctx do
    other = app_fixture(ctx.tenant, %{name: "Other", google_package_name: "de.other"})

    SalesIntelFixtures.insert_daily(ctx.tenant, ctx.google, other, [
      %{
        report_date: ~D[2026-11-01],
        platform: "android",
        kind: "iap",
        units: 99,
        gross_units: 99,
        transactions: 99,
        customer_currency: "EUR",
        customer_total: Decimal.new("999.00"),
        proceeds_currency: "",
        proceeds: nil,
        refund_proceeds: nil
      }
    ])

    restricted = SalesFixtures.actor_for(ctx.tenant, "viewer", apps: [ctx.app])
    %{kpis: %{current: all}} = Metrics.overview(ctx.admin, filters(%{compare: :none}), @opts)
    %{kpis: %{current: mine}} = Metrics.overview(restricted, filters(%{compare: :none}), @opts)

    assert all.units_sold == mine.units_sold + 99
    assert Metrics.apps_overview(restricted, filters(), @opts) |> Enum.map(& &1.app.id) == [ctx.app.id]
  end

  test "another tenant reads nothing of this workspace's stores" do
    other = TestTenants.b()
    admin = SalesFixtures.actor_for(other, "admin")

    assert Metrics.stores(admin) == []
    assert [] = Metrics.by_store(admin, filters(), @opts)
    %{kpis: %{current: kpis}, stores: stores} = Metrics.overview(admin, filters(), @opts)
    assert stores == [] and is_nil(kpis.installs) and is_nil(kpis.units_sold)
    assert {:ok, %{google: %{months: months}}} = Metrics.payouts(admin, filters(), @opts)
    assert Enum.all?(months, &(&1.lines == 0))
  end
end
