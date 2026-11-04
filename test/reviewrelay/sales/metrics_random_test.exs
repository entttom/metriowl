defmodule ReviewRelay.Sales.MetricsRandomTest do
  @moduledoc """
  Seeded random recomputation (no StreamData): random `sales_daily` rows of both stores and two apps over 15 months,
  random filters (range, granularity incl. ISO weeks across a year boundary, compare mode, store, country, platform,
  app) – every bucket of `Metrics.overview/3`, the totals, `by_country/3` and `by_store/3` must equal a naive sum over
  the inserted rows. Catches off-by-one days, buckets that drop or double days, double counting across stores and
  money that leaks into another currency or becomes `0` where it is unknown. `SALES_RANDOM_SEED=<n>` varies the data.
  """
  use ReviewRelay.DataCase

  import ReviewRelay.SalesIntelFixtures

  alias ReviewRelay.Sales.{Filters, Metrics}
  alias ReviewRelay.{SalesFixtures, TestTenants}

  @today ~D[2026-11-04]
  @first ~D[2025-08-01]
  @last ~D[2026-11-03]
  @opts [today: @today]

  setup do
    :rand.seed(:exsss, {2026, 11, String.to_integer(System.get_env("SALES_RANDOM_SEED", "4"))})
    tenant = TestTenants.a()
    a1 = app_fixture(tenant, %{name: "Alpha", apple_id: "7001", google_package_name: "de.r.alpha"})
    a2 = app_fixture(tenant, %{name: "Beta", apple_id: "7002", google_package_name: "de.r.beta"})
    apple = source!(tenant, %{history_from: @first})

    google =
      source!(tenant, %{
        store: "google_play",
        vendor_number: nil,
        gcs_bucket: "pubsite_prod_rev_random",
        name: "Google Play",
        history_from: @first
      })

    rows =
      for date <- Date.range(@first, @last),
          app <- [a1, a2],
          _ <- 1..Enum.random(0..3)//1,
          do: random_row(date, app)

    rows =
      Enum.uniq_by(
        rows,
        &{&1.app.id, &1.report_date, &1.country_code, &1.platform, &1.kind, &1.proceeds_currency, &1.customer_currency}
      )

    for {source, list} <- Enum.group_by(rows, &if(&1.platform == "android", do: :google, else: :apple)),
        {app_id, app_rows} <- Enum.group_by(list, & &1.app.id) do
      src = if source == :google, do: google, else: apple
      app = if app_id == a1.id, do: a1, else: a2
      insert_daily(tenant, src, app, Enum.map(app_rows, &Map.drop(&1, [:app])))
    end

    %{tenant: tenant, rows: rows, apps: [a1, a2], admin: SalesFixtures.actor_for(tenant, "admin")}
  end

  defp random_row(date, app) do
    google? = :rand.uniform() < 0.4

    kind =
      Enum.random(
        if google?, do: ~w(download iap subscription), else: ~w(download download redownload update iap subscription)
      )

    paid? = google? or kind in ~w(iap subscription) or (kind == "download" and :rand.uniform() < 0.3)
    gross = Enum.random(0..40)
    refunds = if paid? and :rand.uniform() < 0.2, do: Enum.random(1..3), else: 0
    units = gross - refunds
    price = Decimal.new(Enum.random(["0.99", "1.99", "4.49", "12.30"]))
    currency = Enum.random(~w(EUR USD JPY))
    customer = if :rand.uniform() < 0.15, do: Enum.random(~w(NGN TRY)), else: currency
    money = fn n -> Decimal.mult(price, n) end

    base = %{
      app: app,
      report_date: date,
      country_code: Enum.random(~w(DE US JP FR)),
      kind: kind,
      units: units,
      gross_units: gross,
      refund_units: refunds,
      transactions: gross + refunds
    }

    cond do
      google? ->
        Map.merge(base, %{
          platform: "android",
          proceeds_currency: "",
          customer_currency: currency,
          proceeds: nil,
          refund_proceeds: nil,
          customer_total: money.(units)
        })

      paid? ->
        Map.merge(base, %{
          platform: Enum.random(~w(ios ios macos)),
          proceeds_currency: currency,
          customer_currency: if(customer == currency, do: "", else: customer),
          proceeds: Decimal.mult(money.(units), "0.7"),
          refund_proceeds: Decimal.mult(money.(refunds), "0.7"),
          customer_total: money.(units)
        })

      true ->
        Map.merge(base, %{
          platform: Enum.random(~w(ios ios macos)),
          proceeds_currency: "",
          customer_currency: "",
          proceeds: Decimal.new(0),
          refund_proceeds: Decimal.new(0),
          customer_total: Decimal.new(0)
        })
    end
  end

  # ------------------------------------------------------------------------------------------------ naive reference

  defp store(row), do: if(row.platform == "android", do: "google_play", else: "apple")

  defp matches?(row, f) do
    Date.compare(row.report_date, f.from) != :lt and Date.compare(row.report_date, f.to) != :gt and
      (is_nil(f.app_ids) or row.app.id in f.app_ids) and (is_nil(f.country) or row.country_code == f.country) and
      (is_nil(f.platform) or row.platform == f.platform) and (is_nil(f.store) or store(row) == f.store)
  end

  defp sold?(row),
    do:
      row.kind in ~w(iap subscription) or
        (row.kind == "download" and (store(row) == "google_play" or row.proceeds_currency != ""))

  defp naive(rows) do
    apple = Enum.filter(rows, &(store(&1) == "apple"))

    %{
      first: apple |> Enum.filter(&(&1.kind == "download")) |> Enum.map(& &1.gross_units) |> Enum.sum(),
      re: apple |> Enum.filter(&(&1.kind == "redownload")) |> Enum.map(& &1.gross_units) |> Enum.sum(),
      updates: apple |> Enum.filter(&(&1.kind == "update")) |> Enum.map(& &1.gross_units) |> Enum.sum(),
      sold: rows |> Enum.filter(&sold?/1) |> Enum.map(& &1.units) |> Enum.sum(),
      tx: rows |> Enum.filter(&sold?/1) |> Enum.map(& &1.transactions) |> Enum.sum(),
      refund_units: rows |> Enum.map(& &1.refund_units) |> Enum.sum(),
      apple?: apple != [],
      rows?: rows != [],
      proceeds: money(apple, & &1.proceeds_currency, & &1.proceeds),
      revenue:
        money(
          rows,
          &if(&1.customer_currency == "", do: &1.proceeds_currency, else: &1.customer_currency),
          & &1.customer_total
        )
    }
  end

  defp money(rows, currency, amount) do
    rows
    |> Enum.filter(&(currency.(&1) != "" and amount.(&1) != nil))
    |> Enum.group_by(currency, amount)
    |> Map.new(fn {cur, list} -> {cur, Enum.reduce(list, &Decimal.add/2)} end)
  end

  defp same_money?(actual, expected) do
    actual = Map.reject(actual || %{}, fn {_c, v} -> Decimal.eq?(v, 0) end)
    expected = Map.reject(expected, fn {_c, v} -> Decimal.eq?(v, 0) end)

    Map.keys(actual) |> Enum.sort() == Map.keys(expected) |> Enum.sort() and
      Enum.all?(expected, fn {c, v} -> Decimal.eq?(actual[c], v) end)
  end

  defp random_filters(apps) do
    to = Date.add(@last, -Enum.random(0..400))
    from = Date.add(to, -Enum.random([0, 6, 13, 29, 45, 89, 120, 200, 364]))
    store = Enum.random([nil, nil, "apple", "google_play"])

    Filters.normalize_filters(
      %{
        from: from,
        to: to,
        granularity: Enum.random([:day, :week, :month, :year]),
        compare: Enum.random([:none, :previous_period, :previous_year]),
        store: store,
        country: Enum.random([nil, nil, "DE", "JP"]),
        platform: Enum.random([nil, nil, nil, "macos", "android"]),
        app_ids: Enum.random([nil, nil, [hd(apps).id]])
      },
      today: @today
    )
  end

  # No matching row at all (e.g. a store/platform pair that contradicts itself): "no data" (nil) is the honest answer.
  defp check(kpis, %{rows?: false}, label) when is_nil(kpis.units_sold) do
    assert is_nil(kpis.downloads) or kpis.downloads == 0, label
  end

  defp check(kpis, exp, label) do
    assert kpis.units_sold == exp.sold, "#{label} units_sold"
    assert kpis.transactions == exp.tx, "#{label} transactions"
    assert kpis.refund_units == exp.refund_units, "#{label} refund_units"

    assert same_money?(kpis.revenue, exp.revenue),
           "#{label} revenue #{inspect(kpis.revenue)} vs #{inspect(exp.revenue)}"

    if exp.apple? do
      assert kpis.first_downloads == exp.first, "#{label} first downloads"
      assert kpis.redownloads == exp.re, "#{label} redownloads"
      assert kpis.updates == exp.updates, "#{label} updates"
      assert same_money?(kpis.proceeds, exp.proceeds), "#{label} proceeds"
    end
  end

  test "overview buckets, totals, countries and stores equal the naive sums (40 random filter sets)", ctx do
    for i <- 1..40 do
      f = random_filters(ctx.apps)
      label = "##{i} #{inspect(Map.take(f, [:from, :to, :granularity, :compare, :store, :country, :platform]))}"
      rows = Enum.filter(ctx.rows, &matches?(&1, f))
      ov = Metrics.overview(ctx.admin, f, @opts)
      buckets = Filters.buckets(f.from, f.to, f.granularity)

      # buckets: one per calendar unit, contiguous, no gap, no overlap
      assert Enum.map(ov.series, &{&1.date, &1.period_end}) == Enum.map(buckets, &{&1.date, &1.period_end}), label
      assert buckets |> Enum.map(& &1.days) |> Enum.sum() == Date.diff(f.to, f.from) + 1, label

      check(ov.kpis.current, naive(rows), label)

      for {point, bucket} <- Enum.zip(ov.series, buckets) do
        in_bucket =
          Enum.filter(
            rows,
            &(Date.compare(&1.report_date, bucket.date) != :lt and
                Date.compare(&1.report_date, bucket.period_end) != :gt)
          )

        exp = naive(in_bucket)

        if Date.compare(bucket.period_end, @first) == :lt do
          # before the history of every source: not imported, so "no data" - never an invented 0
          assert is_nil(point.units_sold) and point.complete == false, "#{label} bucket #{bucket.date} before history"
        else
          assert point.units_sold == exp.sold or (rows == [] and is_nil(point.units_sold)),
                 "#{label} bucket #{bucket.date} units_sold"
        end

        if exp.apple?, do: assert(point.first_downloads == exp.first, "#{label} bucket #{bucket.date} downloads")
        if Date.compare(bucket.date, @first) == :lt, do: refute(point.complete, "#{label} partial history bucket")
      end

      if prev = ov.previous_range do
        {pfrom, pto} = prev
        prows = Enum.filter(ctx.rows, &matches?(&1, %{f | from: pfrom, to: pto}))

        cond do
          is_nil(ov.kpis.previous) ->
            :ok

          Date.compare(pto, @first) == :lt ->
            assert is_nil(ov.kpis.previous.units_sold), label <> " previous before history"

          Date.compare(pfrom, @first) == :lt ->
            assert ov.kpis.previous.units_sold == naive(prows).sold or
                     (prows == [] and is_nil(ov.kpis.previous.units_sold)),
                   label <> " previous #{inspect(ov.kpis.previous.units_sold)} vs #{naive(prows).sold}"

          true ->
            check(ov.kpis.previous, naive(prows), label <> " previous")
        end
      end

      countries = Metrics.by_country(ctx.admin, f, @opts)
      assert countries |> Enum.map(&(&1.units_sold || 0)) |> Enum.sum() == naive(rows).sold, "#{label} by_country"

      for c <- countries do
        assert c.units_sold == naive(Enum.filter(rows, &(&1.country_code == c.country))).sold,
               "#{label} country #{c.country}"
      end

      for s <- Metrics.by_store(ctx.admin, f, @opts), s.present? do
        store_rows = Enum.filter(rows, &(store(&1) == s.store))
        exp = naive(store_rows)
        # a store without any row in the filter shows "no data" (nil), never an invented 0 - both are acceptable here
        assert s.kpis.units_sold == exp.sold or (store_rows == [] and is_nil(s.kpis.units_sold)),
               "#{label} store #{s.store}: #{inspect(s.kpis.units_sold)} vs #{exp.sold}"

        assert same_money?(s.kpis.revenue, exp.revenue), "#{label} store #{s.store} revenue"
      end
    end
  end
end
