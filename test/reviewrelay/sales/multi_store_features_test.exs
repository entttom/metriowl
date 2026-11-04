defmodule ReviewRelay.Sales.MultiStoreFeaturesTest do
  @moduledoc """
  Insights, alert texts, reports and CSV export over the two stores: rules run per store (Apple downloads vs. Google
  installs), keys and texts name the store, financial parts stay with financial actors, Google proceeds stay unknown.
  """
  use ReviewRelay.DataCase

  import ReviewRelay.SalesMultiFixtures

  alias ReviewRelay.Sales.{AlertText, Export, Insights, InsightText, Reports}
  alias ReviewRelay.{SalesFixtures, SalesIntelFixtures, TestTenants}

  @today ~D[2026-11-04]
  @as_of ~D[2026-11-03]
  @obs_from ~D[2026-10-28]
  @series_from ~D[2026-08-20]

  setup do
    tenant = TestTenants.a()
    ctx = setup_stores(tenant)

    Map.merge(ctx, %{
      tenant: tenant,
      admin: SalesFixtures.actor_for(tenant, "admin"),
      viewer: SalesFixtures.actor_for(tenant, "viewer")
    })
  end

  # weekday level, weekend half, small deterministic jitter; `factor` applies from the observation window on
  defp level(date, factor, base) do
    value = if Date.day_of_week(date) in [6, 7], do: base / 2, else: base
    jitter = rem(Date.to_gregorian_days(date) * 7919, 9) - 4
    scale = if Date.compare(date, @obs_from) != :lt, do: factor, else: 1.0
    round(value * scale + jitter)
  end

  defp apple_downloads(ctx, factor) do
    SalesIntelFixtures.download_series(ctx.tenant, ctx.apple, ctx.app, @series_from, @as_of, &level(&1, factor, 120))
  end

  defp google_installs_series(ctx, factor) do
    google_installs(ctx.tenant, ctx, @series_from, @as_of, installs: &level(&1, factor, 120))
  end

  defp run(ctx), do: Insights.run_tenant(ctx.tenant.id, today: @today)

  describe "insights per store" do
    test "a Google install drop is an installs insight of the Google store, the steady App Store has none", ctx do
      apple_downloads(ctx, 1.0)
      google_installs_series(ctx, 0.4)
      run(ctx)

      assert [insight] = Insights.list(ctx.admin)
      assert insight.kind == "downloads_drop"
      assert insight.metric == "installs"
      assert insight.store == "google_play"
      assert insight.insight_key =~ ~r/\|google_play$/
      assert insight.evidence["params"]["store"] == "google_play"
      refute insight.financial

      assert Insights.title(insight, "de") =~ "Installationen deutlich gesunken (Google Play)"
      assert Insights.title(insight, "en") =~ "Installs dropped noticeably (Google Play)"
      assert Insights.summary(insight, "de") =~ "Quelle: Google Play"
      assert Insights.summary(insight, "en") =~ "Source: Google Play"
    end

    test "an App Store drop keeps its legacy key and says nothing about Google", ctx do
      apple_downloads(ctx, 0.4)
      google_installs_series(ctx, 1.0)
      run(ctx)

      assert [insight] = Insights.list(ctx.admin)
      assert insight.kind == "downloads_drop" and insight.metric == "downloads"
      assert insight.store == "apple"
      assert insight.insight_key == "downloads_drop|#{ctx.app.id}|downloads||2026-11-02"
      refute Insights.summary(insight, "de") =~ "Google"
    end

    test "a store that is backfilling is skipped, the other one is still evaluated", ctx do
      apple_downloads(ctx, 0.4)
      google_installs_series(ctx, 0.4)

      ctx.google
      |> Ash.Changeset.for_update(:update, %{status: "backfilling"}, SalesFixtures.sys(ctx.tenant))
      |> Ash.update!(SalesFixtures.sys(ctx.tenant))

      run(ctx)

      assert [insight] = Insights.list(ctx.admin)
      assert insight.store == "apple"
    end

    test "customer billing drops on Google Play: units for everybody, the money insight only for financial actors",
         ctx do
      rows = fn factor ->
        for date <- Date.range(@series_from, @as_of) do
          units = level(date, factor, 14)

          %{
            report_date: date,
            platform: "android",
            kind: "download",
            units: units,
            gross_units: units,
            transactions: units,
            proceeds_currency: "",
            proceeds: nil,
            refund_proceeds: nil,
            customer_currency: "EUR",
            customer_total: Decimal.mult(Decimal.new("3.99"), units)
          }
        end
      end

      SalesIntelFixtures.insert_daily(ctx.tenant, ctx.google, ctx.app, rows.(0.4))
      run(ctx)

      admin_view = Insights.list(ctx.admin)
      assert Enum.any?(admin_view, &(&1.metric == "units_sold" and &1.store == "google_play"))

      billing = Enum.find(admin_view, &(&1.metric == "customer_billing"))
      assert billing.kind == "sales_drop" and billing.currency == "EUR" and billing.financial
      assert billing.store == "google_play"
      assert InsightText.title(billing).en =~ "Customer billing dropped noticeably (Google Play)"

      viewer_view = Insights.list(ctx.viewer)
      refute Enum.any?(viewer_view, & &1.financial)
      assert Enum.any?(viewer_view, &(&1.metric == "units_sold"))
    end

    test "customer billing of an app in both stores is evaluated across the stores", ctx do
      # Apple EUR proceeds / customer billing steady, Google EUR billing collapses: the combination looks at the sum
      SalesIntelFixtures.sales_series(ctx.tenant, ctx.apple, ctx.app, @series_from, @as_of, 20,
        kind: "iap",
        price: "3.00"
      )

      rows =
        for date <- Date.range(@series_from, @as_of) do
          units = level(date, 0.0, 20)

          %{
            report_date: date,
            platform: "android",
            kind: "iap",
            units: units,
            gross_units: units,
            transactions: units,
            proceeds_currency: "",
            proceeds: nil,
            refund_proceeds: nil,
            customer_currency: "EUR",
            customer_total: Decimal.mult(Decimal.new("4.20"), units)
          }
        end

      SalesIntelFixtures.insert_daily(ctx.tenant, ctx.google, ctx.app, rows)
      run(ctx)

      keys = ctx.admin |> Insights.list() |> Enum.map(&{&1.metric, &1.store})
      # the combined unit and the per-store Google unit exist, keys of the combination end with "all" or the store
      assert {"units_sold", "google_play"} in keys
      assert Enum.all?(keys, fn {_metric, store} -> store in ["apple", "google_play", "all"] end)
    end
  end

  describe "alert texts name the store" do
    defp insight(attrs) do
      Map.merge(
        %{
          kind: "downloads_drop",
          metric: "installs",
          financial: false,
          currency: nil,
          confidence: "high",
          observed_value: Decimal.new(70),
          baseline_value: Decimal.new(120),
          period_start: ~D[2026-10-28],
          period_end: ~D[2026-11-03],
          evidence_json: Jason.encode!(%{"params" => %{"store" => "google_play"}})
        },
        attrs
      )
    end

    test "Google Play: title and first line, German and English" do
      {title, body} = AlertText.insight(insight(%{}), "Duo App", "de")
      assert title == "Installationen gesunken: Duo App (Google Play)"
      assert body =~ "Store: Google Play."
      assert body =~ "70 statt 120"

      {title_en, body_en} = AlertText.insight(insight(%{}), "Duo App", "en")
      assert title_en == "Installs dropped: Duo App (Google Play)"
      assert body_en =~ "70 instead of 120"
    end

    test "App Store insights keep their title and get a store line; combinations say so" do
      apple = insight(%{metric: "downloads", evidence_json: Jason.encode!(%{"params" => %{"store" => "apple"}})})
      {title, body} = AlertText.insight(apple, "Duo App", "de")
      assert title == "Downloads gesunken: Duo App"
      assert body =~ "Store: App Store."

      legacy = insight(%{metric: "downloads", evidence_json: "{}"})
      assert elem(AlertText.insight(legacy, "Duo App", "de"), 0) == "Downloads gesunken: Duo App"

      all =
        insight(%{
          kind: "sales_drop",
          metric: "customer_billing",
          financial: true,
          currency: "EUR",
          evidence_json: Jason.encode!(%{"params" => %{"store" => "all"}})
        })

      {title_all, body_all} = AlertText.insight(all, "Duo App", "en")
      assert title_all == "Customer billing dropped: Duo App (App Store + Google Play)"
      assert body_all =~ "no conversion"
    end

    test "a failing Google source: store in the title, the code in the reader's language" do
      source = %{
        store: "google_play",
        name: "Google Play",
        status: "attention",
        last_error: "gp_forbidden: The service account lacks permission"
      }

      {title, body} = AlertText.source_failure(source, "de")
      assert title == "Verkaufsdaten-Abruf gestört: Google Play (Google Play)"
      assert body =~ "Berechtigung"
      assert body =~ "Zugriffsrechte oder die Verbindung brauchen Aufmerksamkeit"

      {_title_en, body_en} = AlertText.source_failure(source, "en")
      assert body_en =~ "lacks permission"
    end

    test "the sync failure insight names the Google source in both languages", ctx do
      Insights.report_sync_failure(ctx.tenant.id, ctx.google.id, "gp_forbidden: lacks permission")
      assert [failure] = Insights.list(ctx.admin, kind: "sync_failure")
      assert is_nil(failure.store)
      assert Insights.title(failure, "de") =~ "(Google Play)"
      assert Insights.summary(failure, "de") =~ "aus Google Play"
      assert Insights.summary(failure, "de") =~ "Berechtigung"
      assert Insights.summary(failure, "en") =~ "from Google Play"
    end
  end

  describe "reports" do
    setup ctx do
      apple_days(ctx.tenant, ctx, ~D[2026-09-01], ~D[2026-11-03])
      google_days(ctx.tenant, ctx, ~D[2026-09-01], ~D[2026-11-03])
      google_installs(ctx.tenant, ctx, ~D[2026-09-01], ~D[2026-11-03])
      Reports.generate_due(ctx.tenant.id, ~U[2026-11-04 12:00:00Z])
      :ok
    end

    test "the weekly report has a section per store; Google installs are not Apple downloads", ctx do
      report =
        ctx.admin
        |> Reports.list(kind: "weekly")
        |> Enum.find(&(&1.app_id == ctx.app.id))

      {:ok, report} = Reports.get(ctx.admin, report.id)

      assert Enum.map(report.body.stores, & &1.store) == ["apple", "google_play"]
      [apple, google] = report.body.stores
      assert apple.kpis.downloads == 70 and is_nil(apple.kpis.installs)
      assert google.kpis.installs == 280 and is_nil(google.kpis.downloads)

      assert report.summary.de =~ "70 Downloads"
      assert report.summary.de =~ "280 Installationen"
      assert report.summary.de =~ "nicht mit den Downloads im App Store gleichzusetzen"
      assert report.summary.en =~ "280 installs"

      # money only in the finance part: customer billing of both stores, proceeds for Apple only
      assert Enum.map(report.finance.stores, & &1.store) == ["apple", "google_play"]
      [fin_apple, fin_google] = report.finance.stores
      assert fin_apple.proceeds["EUR"]
      assert is_nil(fin_google.proceeds)
      assert fin_google.revenue["CHF"]
      assert report.finance.summary.de =~ "Kundenzahlungen"
      assert report.finance.summary.de =~ "Google Play meldet keinen Erlös je Verkauf"
    end

    test "a non-financial reader gets no finance part and no money in the stored body", ctx do
      list = Reports.list(ctx.viewer, kind: "weekly")
      report = Enum.find(list, &(&1.app_id == ctx.app.id))
      {:ok, report} = Reports.get(ctx.viewer, report.id)

      assert is_nil(report.finance)
      for store <- report.body.stores, key <- [:proceeds, :revenue], do: refute(Map.has_key?(store.kpis, key))
      refute inspect(report.body) =~ "CHF"
    end
  end

  describe "CSV export" do
    setup ctx do
      apple_days(ctx.tenant, ctx, ~D[2026-10-30], ~D[2026-10-31])
      google_days(ctx.tenant, ctx, ~D[2026-10-30], ~D[2026-10-31])
      google_installs(ctx.tenant, ctx, ~D[2026-10-30], ~D[2026-10-31])
      :ok
    end

    defp export(actor, kind, extra \\ %{}) do
      filters = SalesIntelFixtures.filters(Map.merge(%{from: ~D[2026-10-30], to: ~D[2026-10-31]}, extra))
      {:ok, stream, _name} = Export.csv_stream(actor, kind, filters, today: @today)
      stream |> Enum.to_list() |> IO.iodata_to_binary() |> String.split("\r\n", trim: true)
    end

    test "daily_detail has a store column; Google rows have no proceeds, only customer billing", ctx do
      [header | rows] = export(ctx.admin, :daily_detail)
      assert header =~ "platform,store,kind"

      google = Enum.filter(rows, &String.contains?(&1, ",android,google_play,"))
      assert length(google) == 4
      paid = Enum.find(google, &String.contains?(&1, ",download,"))
      # currency (proceeds) empty, proceeds empty, customer billing 3 x 3.99, refund proceeds empty
      assert paid =~ ",download,3,3,0,3,,,11.97,"

      assert Enum.all?(rows, &(String.contains?(&1, ",ios,apple,") or String.contains?(&1, ",android,google_play,")))
    end

    test "daily has the install columns, empty for Apple-only scopes; installs is a kind of its own", ctx do
      [header, first | _] = export(ctx.admin, :daily, %{store: "google_play"})
      assert header =~ "date,period_end,store,downloads"
      assert header =~ "installs,uninstalls,device_installs"
      assert first =~ ",google_play,,,,,,,40,10,"

      [installs_header | installs_rows] = export(ctx.admin, :installs)

      assert installs_header ==
               "date,period_end,store,installs,uninstalls,device_installs,device_uninstalls,device_updates"

      assert hd(installs_rows) == "2026-10-30,2026-10-30,google_play,40,10,,,"

      assert [_header_only] = export(ctx.admin, :installs, %{store: "apple"})
    end

    test "viewers: counts of both stores, never a money column", ctx do
      for kind <- [:daily, :daily_detail, :countries, :platforms, :products, :combined] do
        [header | rows] = export(ctx.viewer, kind)
        refute header =~ "proceeds", "#{kind}: #{header}"
        refute header =~ "revenue"
        refute header =~ "currency"
        refute Enum.any?(rows, &(&1 =~ "CHF" or &1 =~ "11.97")), "#{kind} leaks money"
      end

      assert {:error, _} = Export.csv_stream(ctx.viewer, :payouts, SalesIntelFixtures.filters(), today: @today)
    end

    test "payouts: Apple fiscal months and Google earnings lines, told apart by the store column", ctx do
      SalesFixtures.finance_line_fixture(ctx.tenant, ctx.apple, ctx.app, %{
        fiscal_month: "2026-10",
        region_code: "ZZ",
        quantity: 3,
        extended_partner_share: Decimal.new("2.10")
      })

      google_finance_line(ctx.tenant, ctx, "2026-10", "Charge", "100.00")
      google_finance_line(ctx.tenant, ctx, "2026-10", "Google fee", "-15.00")

      [header | rows] = export(ctx.admin, :payouts)
      assert header == "store,fiscal_month,currency,transaction_type,lines,earnings,returns,quantity,regions"
      assert "apple,2026-10,EUR,,,2.10,,3,ZZ" in rows
      assert "google_play,2026-10,EUR,Charge,1,100.00,,,GP" in rows
      assert "google_play,2026-10,EUR,Google fee,1,-15.00,,,GP" in rows
    end
  end
end
