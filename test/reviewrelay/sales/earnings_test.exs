defmodule ReviewRelay.Sales.EarningsTest do
  @moduledoc """
  Earnings of both stores (`ReviewRelay.Sales.Earnings`), the configurable charts (`ReviewRelay.Sales.Charts`) and the
  overview figures (`ReviewRelay.Sales.Home`), hand-computed.
  """
  use ReviewRelay.DataCase

  import ReviewRelay.Fixtures, only: [app_fixture: 2]

  alias ReviewRelay.Sales.{Charts, Earnings, ExchangeRate, Goals, Home, Query}
  alias ReviewRelay.{SalesFixtures, SalesIntelFixtures, TestTenants}

  @today SalesIntelFixtures.today()
  @from ~D[2026-10-05]
  @to ~D[2026-11-03]
  @opts [today: @today]

  setup do
    tenant = TestTenants.a()
    apple = SalesIntelFixtures.source!(tenant)

    google =
      SalesIntelFixtures.source!(tenant, %{
        store: "google_play",
        vendor_number: nil,
        gcs_bucket: "pubsite_prod_rev_01234567890987654322",
        name: "Google Play",
        finance_enabled: true
      })

    app = app_fixture(tenant, %{name: "Alpha", apple_id: "6450099101", google_package_name: "de.demo.alpha"})
    other = app_fixture(tenant, %{name: "Beta", apple_id: "6450099102"})

    %{
      tenant: tenant,
      apple: apple,
      google: google,
      app: app,
      other: other,
      admin: SalesFixtures.actor_for(tenant, "admin"),
      viewer: SalesFixtures.actor_for(tenant, "viewer")
    }
  end

  defp filters(extra \\ %{}), do: SalesIntelFixtures.filters(Map.merge(%{from: @from, to: @to}, extra))

  defp rows(actor, from, to, unit \\ :day, dim \\ "none") do
    ctx = Query.ctx(actor, @opts)
    q = Query.params(ctx, %{app_ids: nil})
    Query.run(ctx, fn -> Earnings.rows(ctx, q, from, to, unit, dim) end)
  end

  defp total(rows, field, currency) do
    rows
    |> Enum.filter(&(&1.currency == currency))
    |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, Map.fetch!(&1, field)))
  end

  defp apple_day(ctx, app, date, proceeds, refund \\ nil, extra \\ %{}) do
    SalesIntelFixtures.insert_daily(ctx.tenant, ctx.apple, app, [
      Map.merge(
        %{
          report_date: date,
          kind: "iap",
          units: 1,
          proceeds_currency: "EUR",
          proceeds: Decimal.new(proceeds),
          refund_proceeds: refund && Decimal.new(refund)
        },
        extra
      )
    ])
  end

  defp google_fact(ctx, date, amount, units \\ 1, extra \\ %{}) do
    SalesFixtures.fact_fixture(
      ctx.tenant,
      ctx.google,
      ctx.app,
      Map.merge(
        %{
          report_date: date,
          platform: "android",
          product_kind: "iap",
          units: units,
          developer_proceeds: nil,
          proceeds_total: nil,
          proceeds_currency: nil,
          customer_price: Decimal.abs(Decimal.new(amount)),
          customer_currency: "EUR",
          customer_total: Decimal.new(amount),
          country_code: "DE"
        },
        extra
      )
    )
  end

  defp google_line(ctx, date, type, amount, extra \\ %{}) do
    SalesFixtures.finance_line_fixture(
      ctx.tenant,
      ctx.google,
      ctx.app,
      Map.merge(
        %{
          store: "google_play",
          fiscal_month: date |> Date.to_iso8601() |> binary_part(0, 7),
          start_date: date,
          end_date: date,
          region_code: "GP",
          transaction_type: type,
          country_of_sale: "DE",
          quantity: 0,
          partner_share: nil,
          extended_partner_share: Decimal.new(amount),
          partner_share_currency: "EUR",
          customer_currency: "EUR",
          sale_or_return: if(String.contains?(String.downcase(type), "refund"), do: "R", else: "S")
        },
        extra
      )
    )
  end

  defp rates!(rows) do
    rows = Enum.map(rows, fn {date, currency, rate} -> %{date: date, currency: currency, rate: Decimal.new(rate)} end)

    %Ash.BulkResult{status: :success} =
      Ash.bulk_create(rows, ExchangeRate, :upsert, actor: ReviewRelay.Actor.system(), return_errors?: true)
  end

  describe "App Store earnings" do
    test "earnings are proceeds before refunds, refunds are kept apart", ctx do
      apple_day(ctx, ctx.app, ~D[2026-10-10], "10.00")
      # 12 sold, 3 refunded: net proceeds 9, refunds 3 -> earnings 12
      apple_day(ctx, ctx.app, ~D[2026-10-11], "9.00", "3.00")

      result = rows(ctx.admin, @from, @to)
      assert Decimal.equal?(total(result, :earnings, "EUR"), Decimal.new("22.00"))
      assert Decimal.equal?(total(result, :refunds, "EUR"), Decimal.new("3.00"))
    end

    test "non-financial actors get nothing", ctx do
      apple_day(ctx, ctx.app, ~D[2026-10-10], "10.00")
      assert rows(ctx.viewer, @from, @to) == []
    end
  end

  describe "Google Play estimate" do
    test "without a settled month the fixed quote 0.70 applies in the buyer's currency", ctx do
      google_fact(ctx, ~D[2026-10-12], "10.00")
      google_fact(ctx, ~D[2026-10-13], "-4.00", -1)

      result = rows(ctx.admin, @from, @to) |> Enum.filter(&(&1.store == "google_play"))
      assert Decimal.equal?(total(result, :earnings, "EUR"), Decimal.new("7.0000"))
      assert Decimal.equal?(total(result, :refunds, "EUR"), Decimal.new("2.8000"))
    end

    test "the quote of the settled months scales the billing of unsettled days", ctx do
      # September is settled: 100 charged, fee -15, tax -16 -> 69 net; the sales report charged 100.
      google_fact(ctx, ~D[2026-09-15], "100.00")
      google_line(ctx, ~D[2026-09-15], "Charge", "100.00")
      google_line(ctx, ~D[2026-09-15], "Google fee", "-15.00")
      google_line(ctx, ~D[2026-09-15], "Tax", "-16.00")
      # October is not settled.
      google_fact(ctx, ~D[2026-10-20], "10.00")

      result = rows(ctx.admin, ~D[2026-10-01], @to) |> Enum.filter(&(&1.store == "google_play"))
      assert Decimal.equal?(total(result, :earnings, "EUR"), Decimal.new("6.9000"))
    end

    test "a settled month uses the earnings report lines of the transaction day", ctx do
      google_fact(ctx, ~D[2026-09-15], "100.00")
      google_line(ctx, ~D[2026-09-15], "Charge", "100.00")
      google_line(ctx, ~D[2026-09-15], "Google fee", "-15.00")
      google_line(ctx, ~D[2026-09-16], "Charge refund", "-20.00")
      google_line(ctx, ~D[2026-09-16], "Google fee refund", "3.00")

      result = rows(ctx.admin, ~D[2026-09-01], ~D[2026-09-30]) |> Enum.filter(&(&1.store == "google_play"))
      assert Decimal.equal?(total(result, :earnings, "EUR"), Decimal.new("85.00"))
      assert Decimal.equal?(total(result, :refunds, "EUR"), Decimal.new("17.00"))
      assert Enum.all?(result, &(&1.date in [~D[2026-09-15], ~D[2026-09-16]]))
    end

    test "quote lookup falls back from country to app and currency to the fixed quote" do
      quotes = %{
        levels: [
          %{{"a", "DE", "EUR"} => {Decimal.new("0.6"), "EUR"}},
          %{{"a", "USD"} => {Decimal.new("0.5"), "EUR"}},
          %{"GBP" => {Decimal.new("0.4"), "EUR"}}
        ]
      }

      assert {%Decimal{} = q1, "EUR"} = Earnings.quote_for(quotes, "a", "DE", "EUR")
      assert Decimal.equal?(q1, Decimal.new("0.6"))
      assert {q2, "EUR"} = Earnings.quote_for(quotes, "a", "US", "USD")
      assert Decimal.equal?(q2, Decimal.new("0.5"))
      assert {q3, "EUR"} = Earnings.quote_for(quotes, "b", "GB", "GBP")
      assert Decimal.equal?(q3, Decimal.new("0.4"))
      assert {q4, "JPY"} = Earnings.quote_for(quotes, "b", "JP", "JPY")
      assert Decimal.equal?(q4, Decimal.new("0.70"))
    end
  end

  describe "charts" do
    test "earnings per day by app: stacked series, totals and refunds", ctx do
      apple_day(ctx, ctx.app, ~D[2026-11-01], "10.00")
      apple_day(ctx, ctx.other, ~D[2026-11-01], "4.00", "1.00")
      apple_day(ctx, ctx.other, ~D[2026-11-02], "2.00")

      chart =
        Charts.build(
          ctx.admin,
          filters(%{from: ~D[2026-11-01], to: ~D[2026-11-03]}),
          %{"metric" => "earnings", "split" => "app"},
          @opts
        )

      assert chart.currency == "EUR"
      assert [%{label: "Alpha", values: [10.0, nil, nil]}, %{label: "Beta", values: [5.0, 2.0, nil]}] = chart.series
      assert chart.totals == [15.0, 2.0, nil]
      assert chart.refunds == [1.0, nil, nil]
      assert chart.total == 17.0
    end

    test "hidden series leave the totals, top N folds the rest", ctx do
      apple_day(ctx, ctx.app, ~D[2026-11-01], "10.00")
      apple_day(ctx, ctx.other, ~D[2026-11-01], "4.00")

      f = filters(%{from: ~D[2026-11-01], to: ~D[2026-11-01]})

      hidden =
        Charts.build(
          ctx.admin,
          f,
          %{"metric" => "earnings", "split" => "app"},
          Keyword.put(@opts, :hidden, [ctx.app.id])
        )

      assert hidden.totals == [4.0]

      top = Charts.build(ctx.admin, f, %{"metric" => "earnings", "split" => "app", "top" => 3}, @opts)
      assert length(top.series) == 2

      [first | _] = Charts.build(ctx.admin, f, %{"metric" => "earnings", "split" => "app", "top" => 3}, @opts).series
      assert first.label == "Alpha"
    end

    test "per currency: the largest currency first, another one on request", ctx do
      apple_day(ctx, ctx.app, ~D[2026-11-01], "10.00")
      apple_day(ctx, ctx.app, ~D[2026-11-01], "3.00", nil, %{proceeds_currency: "USD", country_code: "US"})

      f = filters(%{from: ~D[2026-11-01], to: ~D[2026-11-01]})
      chart = Charts.build(ctx.admin, f, %{"metric" => "earnings", "split" => "none"}, @opts)
      assert chart.currencies == ["EUR", "USD"]
      assert chart.total == 10.0

      usd =
        Charts.build(ctx.admin, f, %{"metric" => "earnings", "split" => "none"}, Keyword.put(@opts, :currency, "USD"))

      assert usd.currency == "USD" and usd.total == 3.0
    end

    test "converted amounts use the rate of the day; a currency without rate stays apart", ctx do
      rates!([{~D[2026-11-01], "USD", "1.25"}])
      apple_day(ctx, ctx.app, ~D[2026-11-01], "10.00")
      apple_day(ctx, ctx.app, ~D[2026-11-01], "5.00", nil, %{proceeds_currency: "USD", country_code: "US"})
      apple_day(ctx, ctx.app, ~D[2026-11-01], "7.00", nil, %{proceeds_currency: "XYZ", country_code: "ZZ"})

      f = filters(%{from: ~D[2026-11-01], to: ~D[2026-11-01], amounts: "converted"})

      chart =
        Charts.build(ctx.admin, f, %{"metric" => "earnings", "split" => "none"}, Keyword.put(@opts, :target, "EUR"))

      assert chart.currency == "EUR"
      assert chart.total == 14.0
      assert %{"XYZ" => xyz} = chart.leftover
      assert Decimal.equal?(xyz, Decimal.new("7.00"))
    end

    test "viewers get count measures only", ctx do
      chart = Charts.build(ctx.viewer, filters(), %{"metric" => "earnings"}, @opts)
      assert chart.metric == "downloads"
      refute chart.money?
    end

    test "weekday pattern averages per weekday", ctx do
      # 2026-11-02 is a Monday; two Mondays in 2026-10-26..2026-11-08 would be needed for an average of two
      apple_day(ctx, ctx.app, ~D[2026-10-26], "10.00")
      apple_day(ctx, ctx.app, ~D[2026-11-02], "20.00")

      chart =
        Charts.build(
          ctx.admin,
          filters(%{from: ~D[2026-10-26], to: ~D[2026-11-03]}),
          %{"metric" => "earnings", "split" => "none", "display" => "weekday"},
          @opts
        )

      assert length(chart.buckets) == 7
      assert [%{values: [15.0 | _]}] = chart.series
    end

    test "every measure, split and display runs on mixed data", ctx do
      apple_day(ctx, ctx.app, ~D[2026-11-01], "10.00")
      google_fact(ctx, ~D[2026-11-01], "5.00")
      SalesIntelFixtures.download_series(ctx.tenant, ctx.apple, ctx.app, ~D[2026-11-01], ~D[2026-11-03], 4)

      SalesFixtures.fact_fixture(ctx.tenant, ctx.apple, ctx.app, %{
        report_date: ~D[2026-11-02],
        product_kind: "subscription",
        subscription: "new",
        period: "1 Month"
      })

      f = filters(%{from: ~D[2026-10-20], to: ~D[2026-11-03]})

      for metric <- Charts.metrics(),
          split <- Charts.splits_for(metric),
          display <- Charts.displays_for(metric),
          amounts <- [nil, "converted", "payouts"] do
        chart =
          Charts.build(
            ctx.admin,
            %{f | amounts: amounts},
            %{
              "metric" => metric,
              "split" => split,
              "display" => display,
              "compare" => "previous_period",
              "rating" => "on",
              "ones" => "on"
            },
            @opts
          )

        assert is_list(chart.series), "#{metric}/#{split}/#{display}/#{inspect(amounts)}"
      end

      downloads = Charts.build(ctx.admin, f, %{"metric" => "downloads", "split" => "none"}, @opts)
      assert downloads.total == 12

      detail =
        Charts.detail(
          ctx.admin,
          f,
          %{"metric" => "earnings"},
          %{date: ~D[2026-11-01], period_end: ~D[2026-11-01]},
          @opts
        )

      assert %{parts: %{"app" => %{rows: [_ | _]}}, reviews: %{count: 0}} = detail
    end

    test "values in the bars: on by default for bars, off for lines and on request" do
      assert Charts.spec(%{}, true).values
      refute Charts.spec(%{"display" => "lines"}, true).values
      refute Charts.spec(%{"values" => "off"}, true).values
    end

    test "period lengths of subscriptions" do
      assert Charts.period_length("1 Month") == {30, 1.0}
      assert Charts.period_length("3 Months") == {90, 3.0}
      assert {7, _} = Charts.period_length("1 Week")
    end
  end

  describe "overview figures and goal" do
    test "the summary has yesterday, 7 days and the month with refunds", ctx do
      apple_day(ctx, ctx.app, ~D[2026-11-03], "10.00", "2.00")
      apple_day(ctx, ctx.app, ~D[2026-10-30], "5.00")

      summary = Home.summary(ctx.admin, @opts)
      assert summary.last_day == ~D[2026-11-03]
      [day, week, month] = summary.tiles
      assert day.key == "day" and Decimal.equal?(day.earnings["EUR"], Decimal.new("12.00"))
      assert Decimal.equal?(day.refunds["EUR"], Decimal.new("2.00"))
      assert Decimal.equal?(week.earnings["EUR"], Decimal.new("17.00"))
      assert Decimal.equal?(month.earnings["EUR"], Decimal.new("12.00"))
      assert Home.summary(ctx.viewer, @opts) == nil
    end

    test "top apps rank by earnings of the last 30 days", ctx do
      apple_day(ctx, ctx.app, ~D[2026-11-01], "3.00")
      apple_day(ctx, ctx.other, ~D[2026-11-01], "9.00")

      assert %{rows: [%{name: "Beta"}, %{name: "Alpha"}]} = Home.top_apps(ctx.admin, @opts)
    end

    test "goals: set by admins, valid until changed, progress against converted earnings", ctx do
      assert {:error, _} = Goals.set(ctx.viewer, nil, "2026-11", "1000")
      assert {:ok, _} = Goals.set(ctx.admin, nil, "2026-10", "500")
      assert {:ok, _} = Goals.set(ctx.admin, nil, "2026-12", "800")

      assert Decimal.equal?(Goals.for_month(ctx.admin, "2026-11").total.amount, Decimal.new("500"))
      assert Decimal.equal?(Goals.for_month(ctx.admin, "2026-12").total.amount, Decimal.new("800"))
      assert Goals.for_month(ctx.admin, "2026-09").total == nil
      assert Goals.for_month(ctx.viewer, "2026-11") == %{total: nil, apps: %{}}

      apple_day(ctx, ctx.app, ~D[2026-11-02], "100.00")
      progress = Home.goal_progress(ctx.admin, @opts)
      assert progress.month == "2026-11"
      assert progress.total.goal == 500.0
      assert progress.total.achieved == 100.0
      assert_in_delta progress.total.share, 0.2, 0.0001
    end

    test "goal amounts parse German and English numbers" do
      assert Goals.parse_amount("1.500,50") == {:ok, Decimal.new("1500.50")}
      assert Goals.parse_amount("1,500.50") == {:ok, Decimal.new("1500.50")}
      assert {:error, _} = Goals.parse_amount("abc")
      assert {:error, _} = Goals.parse_amount("-5")
    end

    test "forecast needs 14 days of history" do
      daily = Map.new(0..27, &{Date.add(~D[2026-11-25], -&1), 10.0})
      assert Goals.forecast(250.0, daily, last_day: ~D[2026-11-25], history_from: ~D[2026-11-20]) == nil
      assert Goals.forecast(250.0, daily, last_day: ~D[2026-11-25], history_from: ~D[2026-01-01]) == 300.0
    end
  end

  describe "tenant isolation" do
    test "goals and earnings of tenant A are invisible to tenant B", ctx do
      {:ok, _} = Goals.set(ctx.admin, nil, "2026-11", "500")
      apple_day(ctx, ctx.app, ~D[2026-11-02], "100.00")

      other = SalesFixtures.actor_for(TestTenants.b(), "admin")
      assert Goals.for_month(other, "2026-11").total == nil
      assert rows(other, @from, @to) == []
      assert Home.top_apps(other, @opts).rows == []
    end
  end
end
