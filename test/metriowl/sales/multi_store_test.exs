defmodule MetriOwl.Sales.MultiStoreTest do
  @moduledoc """
  Apple and Google Play data together: per-store values next to combined ones, hand-computed. Nothing is merged where
  the definitions differ (Apple downloads vs. Google installs), proceeds stay unknown for Google, install rows of the
  `overview` and `country` granularity are never added, snapshots are not summed, money stays per currency.
  """
  use MetriOwl.DataCase

  import MetriOwl.SalesMultiFixtures

  alias MetriOwl.Sales.{Combined, Export, Filters, Kpis, Metrics, Rollup}
  alias MetriOwl.{SalesFixtures, SalesIntelFixtures, TestTenants}

  @today SalesIntelFixtures.today()
  @from ~D[2026-10-05]
  @to ~D[2026-11-03]
  @opts [today: @today]

  setup do
    tenant = TestTenants.a()
    ctx = setup_stores(tenant)
    apple_days(tenant, ctx, @from, @to)
    google_days(tenant, ctx, @from, @to)
    google_installs(tenant, ctx, @from, @to)

    Map.merge(ctx, %{
      tenant: tenant,
      admin: SalesFixtures.actor_for(tenant, "admin"),
      viewer: SalesFixtures.actor_for(tenant, "viewer")
    })
  end

  defp filters(extra \\ %{}), do: SalesIntelFixtures.filters(Map.merge(%{from: @from, to: @to}, extra))

  describe "overview: combined figures with per-store values" do
    test "downloads stay Apple's, installs are Google's overview rows (never overview + country)", ctx do
      %{kpis: %{current: kpis}, stores: [apple, google]} = Metrics.overview(ctx.admin, filters(), @opts)

      # 30 days x 10 Apple downloads; 30 days x 40 Google user installs (overview), not 40 + 25 + 15
      assert kpis.downloads == 300
      assert kpis.installs == 1200
      assert kpis.uninstalls == 300

      assert apple.store == "apple" and google.store == "google_play"
      assert apple.kpis.current.downloads == 300
      assert is_nil(apple.kpis.current.installs)
      assert is_nil(google.kpis.current.downloads)
      assert is_nil(google.kpis.current.first_downloads)
      assert google.kpis.current.installs == 1200
    end

    test "units sold, transactions and refunds are combined; the store values add up to them", ctx do
      %{kpis: %{current: kpis}, stores: [apple, google]} = Metrics.overview(ctx.admin, filters(), @opts)

      # Apple: 2 IAP units a day; Google: 3 paid purchases + 1 IAP a day
      assert apple.kpis.current.units_sold == 60
      assert google.kpis.current.units_sold == 120
      assert kpis.units_sold == 180
      assert kpis.transactions == apple.kpis.current.transactions + google.kpis.current.transactions
    end

    test "customer billing is combined per currency, proceeds are Apple's and Google's stay unknown", ctx do
      %{kpis: %{current: kpis}, stores: [apple, google]} = Metrics.overview(ctx.admin, filters(), @opts)

      # EUR: Apple 5.60 x 30 + Google 11.97 x 30; CHF only Google; nothing converted
      assert kpis.revenue |> Map.keys() |> Enum.sort() == ["CHF", "EUR"]
      assert Decimal.equal?(kpis.revenue["EUR"], "527.10")
      assert Decimal.equal?(kpis.revenue["CHF"], "165.00")

      assert Decimal.equal?(apple.kpis.current.revenue["EUR"], "168.00")
      assert apple.kpis.current.revenue |> Map.keys() == ["EUR"]
      assert Decimal.equal?(google.kpis.current.revenue["EUR"], "359.10")

      # proceeds: only the Apple EUR amount; no CHF entry (unknown, not 0); Google: nil
      assert kpis.proceeds |> Map.keys() == ["EUR"]
      assert Decimal.equal?(kpis.proceeds["EUR"], "120.00")
      assert is_nil(google.kpis.current.proceeds)
      assert is_nil(google.kpis.current.refund_proceeds)
    end

    test "a Google-only scope has nil downloads and nil proceeds, not zero", ctx do
      %{kpis: %{current: kpis}, stores: stores} = Metrics.overview(ctx.admin, filters(%{store: "google_play"}), @opts)

      assert Enum.map(stores, & &1.store) == ["google_play"]
      assert is_nil(kpis.downloads) and is_nil(kpis.redownloads) and is_nil(kpis.updates)
      assert is_nil(kpis.proceeds)
      assert kpis.installs == 1200
      assert kpis.units_sold == 120
    end

    test "the App Store filter has no installs, the android platform belongs to Google Play", ctx do
      %{kpis: %{current: apple}} = Metrics.overview(ctx.admin, filters(%{store: "apple"}), @opts)
      assert apple.downloads == 300 and is_nil(apple.installs) and apple.units_sold == 60

      %{kpis: %{current: android}} = Metrics.overview(ctx.admin, filters(%{platform: "android"}), @opts)
      assert is_nil(android.downloads)
      assert android.units_sold == 120
      assert android.installs == 1200

      %{kpis: %{current: ios}} = Metrics.overview(ctx.admin, filters(%{platform: "ios"}), @opts)
      assert ios.downloads == 300
      assert is_nil(ios.installs)
    end

    test "a country filter reads the per-country install rows of that country only", ctx do
      %{kpis: %{current: de}} = Metrics.overview(ctx.admin, filters(%{country: "DE", store: "google_play"}), @opts)
      # DE is 25 of the 40 daily installs: 25 x 30
      assert de.installs == 750
    end

    test "series buckets carry the installs; the Google row of a day without install data is nil", ctx do
      %{series: series} = Metrics.overview(ctx.admin, filters(%{granularity: :week}), @opts)
      assert Enum.all?(series, &(is_integer(&1.installs) and &1.installs > 0))
      assert Enum.sum(Enum.map(series, & &1.installs)) == 1200
    end

    test "non-financial viewers get the counts of both stores and no money key at all", ctx do
      %{kpis: %{current: kpis}, stores: stores} = Metrics.overview(ctx.viewer, filters(), @opts)
      assert kpis.installs == 1200 and kpis.units_sold == 180
      refute Enum.any?([:proceeds, :revenue, :refund_proceeds], &Map.has_key?(kpis, &1))

      for store <- stores,
          key <- [:proceeds, :revenue, :refund_proceeds],
          do: refute(Map.has_key?(store.kpis.current, key))
    end
  end

  describe "by_store/3" do
    test "purchase counts and money per store, availability per store", ctx do
      [apple, google] = Metrics.by_store(ctx.admin, filters(), @opts)

      assert apple.store == "apple" and google.store == "google_play"
      assert apple.sales.iap_units == 60 and apple.sales.paid_app_units == 0
      assert google.sales.paid_app_units == 90 and google.sales.iap_units == 30
      assert google.sales.units_sold == 120
      # no subscription rows in these fixtures: unknown, not zero
      assert is_nil(google.sales.subscriptions_new)

      assert Decimal.equal?(google.customer_billing["CHF"], "165.00")
      assert is_nil(google.proceeds)
      assert Decimal.equal?(apple.proceeds["EUR"], "120.00")
      assert apple.availability.status == :ok and google.availability.status == :ok
    end

    test "a viewer's store rows carry no money", ctx do
      rows = Metrics.by_store(ctx.viewer, filters(), @opts)
      assert Enum.map(rows, & &1.store) == ["apple", "google_play"]

      for row <- rows,
          key <- [:customer_billing, :proceeds, :earnings],
          do: refute(Map.has_key?(row, key), "#{row.store} leaks #{key}")
    end

    test "Google earnings lines by transaction type, not netted, financial actors only", ctx do
      google_finance_line(ctx.tenant, ctx, "2026-10", "Charge", "100.00", %{start_date: ~D[2026-10-15]})
      google_finance_line(ctx.tenant, ctx, "2026-10", "Google fee", "-15.00", %{start_date: ~D[2026-10-15]})

      [_apple, google] = Metrics.by_store(ctx.admin, filters(), @opts)
      assert %{"EUR" => types} = google.earnings
      assert Decimal.equal?(types["Charge"], "100.00")
      assert Decimal.equal?(types["Google fee"], "-15.00")
      refute Map.has_key?(types, "net")

      [_apple, viewer_google] = Metrics.by_store(ctx.viewer, filters(), @opts)
      refute Map.has_key?(viewer_google, :earnings)
    end
  end

  describe "funnel: Google install statistics" do
    test "installs, uninstalls, country rows without double counting, the snapshot is not summed", ctx do
      funnel = Metrics.funnel(ctx.admin, filters(), @opts)
      google = funnel.google

      assert google.installs == 1200 and google.uninstalls == 300
      assert is_nil(google.impressions) and is_nil(google.page_views)
      # the snapshot of the newest day, not 5000 x 30
      assert %{count: 5000, as_of: ~D[2026-11-03]} = google.active_devices

      by_country = Map.new(google.by_country, &{&1.country, &1.installs})
      assert by_country == %{"DE" => 750, "AT" => 450}
      assert Enum.sum(Map.values(by_country)) == google.installs

      assert length(google.series) == 30
      assert funnel.stores == ["apple", "google_play"]
    end

    test "the Apple funnel is untouched by Google rows", ctx do
      funnel = Metrics.funnel(ctx.admin, filters(%{store: "apple"}), @opts)
      assert is_nil(funnel.google)
      assert is_nil(funnel.impressions)
    end
  end

  describe "coverage: a combined figure needs the days of every active store" do
    test "a lagging store limits the common days, the comparison uses them, availability names the store" do
      tenant = TestTenants.b()
      through = ~D[2026-10-31]
      ctx = setup_stores(tenant, google_through: through)
      admin = SalesFixtures.actor_for(tenant, "admin")

      # previous period (Sep 5 - Oct 4) and the current one: constant, except Apple doubles in the days Google lacks
      apple_days(tenant, ctx, ~D[2026-09-05], ~D[2026-10-31])
      apple_days(tenant, ctx, ~D[2026-11-01], ~D[2026-11-03], iap: 6)
      google_days(tenant, ctx, ~D[2026-09-05], through)

      %{kpis: kpis, comparison: comparison, availability: availability, stores: stores} =
        Metrics.overview(admin, filters(%{compare: :previous_period}), @opts)

      assert comparison.through == through
      assert availability.status == :partial
      assert availability.data_through == through
      assert availability.stores["apple"].status == :ok
      assert availability.stores["google_play"].status == :stale
      assert availability.stores["google_play"].note.de =~ ~r/bis \d{2}\.\d{2}\.\d{4} \(letzter Tag/
      assert [apple, google] = stores
      assert apple.availability.status == :ok and google.availability.status == :stale

      # the shown total contains Apple's three extra days ...
      assert kpis.current.units_sold == 30 * 2 + 3 * 4 + 27 * 4
      # ... the change does not: 27 days against 27 days, both with 2 + 4 units a day
      assert kpis.delta.units_sold.pct == 0.0
    end

    test "buckets that not every store covers are incomplete" do
      tenant = TestTenants.b()
      ctx = setup_stores(tenant, google_through: ~D[2026-10-31])
      admin = SalesFixtures.actor_for(tenant, "admin")
      apple_days(tenant, ctx, @from, @to)
      google_days(tenant, ctx, @from, ~D[2026-10-31])

      %{series: series} = Metrics.overview(admin, filters(%{compare: :none}), @opts)
      assert Enum.find(series, &(&1.date == ~D[2026-10-31])).complete
      refute Enum.find(series, &(&1.date == ~D[2026-11-02])).complete
    end

    test "covered_days/5 for Google counts only imported months, not the span between them" do
      sources = [
        %{sales_enabled: true, status: "ok", sales_synced_through: ~D[2026-10-20], history_from: ~D[2026-07-01]}
      ]

      months = [~D[2026-07-01], ~D[2026-10-01]]
      covered = Metrics.covered_days(sources, MapSet.new(), ~D[2026-07-01], ~D[2026-10-31], months)

      assert MapSet.member?(covered, ~D[2026-07-31])
      refute MapSet.member?(covered, ~D[2026-08-15])
      assert MapSet.member?(covered, ~D[2026-10-20])
      refute MapSet.member?(covered, ~D[2026-10-21])
    end
  end

  describe "rollup rules" do
    test "a Google download row is a purchase, never a download" do
      row = %{
        store: "google_play",
        kind: "download",
        currency: "",
        customer_currency: "EUR",
        units: 3,
        gross: 3,
        refund_units: 0,
        tx: 3,
        proceeds: nil,
        refund_proceeds: nil,
        customer_total: Decimal.new("11.97")
      }

      kpis = row |> then(&Rollup.from_rows([&1])) |> Rollup.kpis(nil, true)
      assert is_nil(kpis.downloads) and is_nil(kpis.first_downloads)
      assert kpis.units_sold == 3 and kpis.transactions == 3
      assert is_nil(kpis.proceeds)
      assert Decimal.equal?(kpis.revenue["EUR"], "11.97")
    end

    test "Google refunds are negative units in the combined refund count" do
      row = %{
        store: "google_play",
        kind: "iap",
        currency: "",
        customer_currency: "USD",
        units: 0,
        gross: 1,
        refund_units: 1,
        tx: 2,
        proceeds: nil,
        refund_proceeds: nil,
        customer_total: Decimal.new("0")
      }

      assert Rollup.from_rows([row]).refund_units == 1
    end

    test "Kpis know the Google keys and delta covers them" do
      assert :installs in Kpis.count_keys() and :device_updates in Kpis.count_keys()
      assert Kpis.delta(%{installs: 120}, %{installs: 100}).installs.pct == 0.2
    end
  end

  describe "combined series (reviews, sales and releases of both stores)" do
    test "buckets carry Apple downloads and Google installs side by side, markers name their store", ctx do
      SalesIntelFixtures.release!(ctx.tenant, ctx.app, "1.0", ~D[2026-10-12], %{source: "app_store", platform: "IOS"})

      SalesIntelFixtures.release!(ctx.tenant, ctx.app, "1.0.1", ~D[2026-10-13], %{
        source: "google_play",
        platform: "ANDROID"
      })

      SalesIntelFixtures.review!(ctx.tenant, ctx.app, ~D[2026-10-12], 5, %{source: "app_store"})

      SalesIntelFixtures.review!(ctx.tenant, ctx.app, ~D[2026-10-13], 1, %{
        source: "google_play",
        external_review_id: "g9"
      })

      result = Combined.series(ctx.admin, filters(%{granularity: :day}), @opts)

      bucket = Enum.find(result.buckets, &(&1.date == ~D[2026-10-12]))
      assert bucket.downloads == 10 and bucket.installs == 40

      assert result.releases |> Enum.map(&{&1.version, &1.store}) |> Enum.sort() ==
               [{"1.0", "apple"}, {"1.0.1", "google_play"}]

      day13 = Enum.find(result.buckets, &(&1.date == ~D[2026-10-13]))
      assert day13.reviews_by_store["google_play"] == %{count: 1, avg_rating: 1.0, negative: 1}
      refute Map.has_key?(day13.reviews_by_store, "app_store")
      assert result.totals.installs == 1200 and result.totals.downloads == 300
    end

    test "a store filter also restricts the reviews and release markers to that store", ctx do
      SalesIntelFixtures.release!(ctx.tenant, ctx.app, "1.0", ~D[2026-10-12], %{source: "app_store", platform: "IOS"})

      SalesIntelFixtures.release!(ctx.tenant, ctx.app, "1.0.1", ~D[2026-10-13], %{
        source: "google_play",
        platform: "ANDROID"
      })

      SalesIntelFixtures.review!(ctx.tenant, ctx.app, ~D[2026-10-12], 5, %{source: "app_store"})

      SalesIntelFixtures.review!(ctx.tenant, ctx.app, ~D[2026-10-13], 1, %{
        source: "google_play",
        external_review_id: "g10"
      })

      google = Combined.series(ctx.admin, filters(%{granularity: :day, store: "google_play"}), @opts)
      assert Enum.map(google.releases, & &1.version) == ["1.0.1"]
      assert google.totals.review_count == 1 and google.totals.avg_rating == 1.0
      assert Enum.find(google.buckets, &(&1.date == ~D[2026-10-12])).review_count == 0

      apple = Combined.series(ctx.admin, filters(%{granularity: :day, store: "apple"}), @opts)
      assert Enum.map(apple.releases, & &1.version) == ["1.0"]
      assert apple.totals.review_count == 1 and apple.totals.avg_rating == 5.0
      assert Enum.all?(apple.buckets, &(not Map.has_key?(&1.reviews_by_store, "google_play")))
    end

    test "with only App Store reviews the Google Play filter reads as not synced, not as zero", ctx do
      SalesIntelFixtures.review!(ctx.tenant, ctx.app, ~D[2026-10-12], 5, %{source: "app_store"})

      google = Combined.series(ctx.admin, filters(%{granularity: :day, store: "google_play"}), @opts)
      assert google.totals.review_count == nil
      assert Enum.all?(google.buckets, &is_nil(&1.review_count))
      assert google.review_availability.note.en == "No reviews have been synced yet."
    end

    test "the android platform filter restricts reviews and release markers to Google Play", ctx do
      SalesIntelFixtures.release!(ctx.tenant, ctx.app, "1.0", ~D[2026-10-12], %{source: "app_store", platform: "IOS"})

      SalesIntelFixtures.release!(ctx.tenant, ctx.app, "1.0.1", ~D[2026-10-13], %{
        source: "google_play",
        platform: "ANDROID"
      })

      SalesIntelFixtures.review!(ctx.tenant, ctx.app, ~D[2026-10-12], 5, %{source: "app_store"})

      SalesIntelFixtures.review!(ctx.tenant, ctx.app, ~D[2026-10-13], 1, %{
        source: "google_play",
        external_review_id: "g11"
      })

      android = Combined.series(ctx.admin, filters(%{granularity: :day, platform: "android"}), @opts)
      assert Enum.map(android.releases, & &1.version) == ["1.0.1"]
      assert android.totals.review_count == 1 and android.totals.avg_rating == 1.0
    end

    test "non-financial combined series has no money", ctx do
      result = Combined.series(ctx.viewer, filters(), @opts)
      refute Enum.any?(result.buckets, &(Map.has_key?(&1, :revenue) or Map.has_key?(&1, :proceeds)))
    end
  end

  describe "payouts: Google earnings beside, never mixed with, Apple's fiscal months" do
    test "financial actors get a separate Google section by calendar month and transaction type", ctx do
      SalesFixtures.finance_line_fixture(ctx.tenant, ctx.apple, ctx.app, %{
        fiscal_month: "2026-10",
        region_code: "ZZ",
        quantity: 4,
        extended_partner_share: Decimal.new("8.00")
      })

      google_finance_line(ctx.tenant, ctx, "2026-10", "Charge", "100.00")
      google_finance_line(ctx.tenant, ctx, "2026-10", "Charge refund", "-5.00", %{quantity: -1})
      google_finance_line(ctx.tenant, ctx, "2026-10", "Google fee", "-15.00")
      google_finance_line(ctx.tenant, ctx, "2026-10", "Tax", "-19.00")

      assert {:ok, payouts} = Metrics.payouts(ctx.admin, filters(), @opts)

      # Apple's fiscal month contains Apple's line only
      october = Enum.find(payouts.months, &(&1.fiscal_month == "2026-10"))
      assert Decimal.equal?(october.earnings["EUR"], "8.00")

      google = Enum.find(payouts.google.months, &(&1.month == "2026-10"))
      assert google.report_available
      assert [%{currency: "EUR", types: types, charges: charges, charge_refunds: refunds}] = google.currencies
      assert Enum.map(types, & &1.type) == ["Charge", "Charge refund", "Google fee", "Tax"]
      assert Decimal.equal?(charges, "100.00") and Decimal.equal?(refunds, "-5.00")
      # no net amount exists anywhere in the shape
      refute Map.has_key?(hd(google.currencies), :net)
      assert payouts.google.note.de =~ "kein Nettobetrag"
    end

    test "months without Google lines are 'not published', filters keep the stores apart", ctx do
      google_finance_line(ctx.tenant, ctx, "2026-10", "Charge", "100.00")

      {:ok, only_apple} = Metrics.payouts(ctx.admin, filters(%{store: "apple"}), @opts)
      assert Enum.all?(only_apple.google.months, &(&1.lines == 0 and not &1.report_available))

      {:ok, only_google} = Metrics.payouts(ctx.admin, filters(%{store: "google_play"}), @opts)
      assert Enum.all?(only_google.months, &(not &1.report_available))
      assert Enum.any?(only_google.google.months, & &1.report_available)
    end

    test "non-financial actors get nothing", ctx do
      google_finance_line(ctx.tenant, ctx, "2026-10", "Charge", "100.00")
      assert {:error, :forbidden} = Metrics.payouts(ctx.viewer, filters(), @opts)
      assert {:error, _} = Export.csv_stream(ctx.viewer, :payouts, filters(), @opts)
    end

    test "another tenant sees none of it" do
      other = TestTenants.b()
      admin = SalesFixtures.actor_for(other, "admin")
      assert {:ok, payouts} = Metrics.payouts(admin, filters(), @opts)
      assert Enum.all?(payouts.google.months, &(&1.lines == 0))
      assert [] = Metrics.by_store(admin, filters(), @opts)
    end
  end

  describe "filters" do
    test "store and the android platform round trip through the URL params" do
      f = Filters.normalize_filters(%{"store" => "google_play", "platform" => "android"}, today: @today)
      assert f.store == "google_play" and f.platform == "android"

      params = Filters.to_params(f)
      assert params["store"] == "google_play" and params["platform"] == "android"
      assert Filters.normalize_filters(params, today: @today) == f
    end

    test "an unknown store is ignored, platforms belong to a store" do
      assert Filters.normalize_filters(%{"store" => "huawei"}, today: @today).store == nil
      assert Filters.normalize_filters(%{"store" => " Apple "}, today: @today).store == "apple"
      assert Filters.store_of_platform("android") == "google_play"
      assert Filters.store_of_platform("tvos") == "apple"
      assert Filters.stores() == ["apple", "google_play"]
    end

    test "a store without any source is just empty" do
      tenant = TestTenants.b()
      admin = SalesFixtures.actor_for(tenant, "admin")
      assert Metrics.stores(admin) == []
      assert %{stores: [], availability: %{status: :no_source}} = Metrics.overview(admin, filters(), @opts)
    end
  end
end
